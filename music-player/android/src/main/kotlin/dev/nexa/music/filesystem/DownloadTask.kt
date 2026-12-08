package dev.nexa.music.filesystem

import dev.nexa.music.DownloadTaskResult
import dev.nexa.music.MusicEngine
import dev.nexa.music.MusicPlayerBridge
import dev.nexa.music.utils.FSUtils
import dev.nexa.music.utils.RequestUtil
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

class DownloadTask(
    parentScope: CoroutineScope,
    private val mediaId: String,
) {
    private val job = Job(parentScope.coroutineContext[Job])
    private val scope = CoroutineScope(parentScope.coroutineContext + job)

    fun cancel() {
        job.cancel()
    }

    suspend fun download(): DownloadTaskResult = withContext(Dispatchers.IO) {
        scope.ensureActive()
        val target = FSUtils.localMusic(mediaId)
        val temp = File(target.absolutePath + ".part")
        var lastError: Exception? = null

        for (attempt in 0 until MAX_ATTEMPTS) {
            try {
                scope.ensureActive()
                temp.delete()
                if (attempt > 0) {
                    MusicPlayerBridge.clearCachedPlayback(mediaId)
                }

                // If mediaId is an HTTP/HTTPS URL
                if (mediaId.startsWith("http://") || mediaId.startsWith("https://")) {
                    val totalBytes = RequestUtil.probeContentLength(mediaId)
                    downloadRanges(mediaId, emptyMap(), totalBytes, temp)
                    if (target.exists() && !target.delete()) {
                        throw IOException("Unable to replace existing downloaded file")
                    }
                    if (!temp.renameTo(target)) {
                        throw IOException("Failed to rename temp file")
                    }
                    MusicEngine.instance?.dataSourceManager?.clearCacheForTrack(mediaId)
                    return@withContext DownloadTaskResult(null, null)
                }

                val context = MusicEngine.instance ?: throw IOException("MusicEngine not initialized")
                val isMetered = runCatching { FSUtils.connectivityManager.isActiveNetworkMetered }.getOrDefault(false)
                val streamInfo = MusicPlayerBridge.resolve(context, mediaId, isMetered)

                if (streamInfo.isHls) {
                    downloadHlsStream(streamInfo.url, streamInfo.requestHeaders, temp)
                } else {
                    val totalBytes = RequestUtil.probeContentLength(streamInfo.url, streamInfo.requestHeaders)
                    downloadRanges(streamInfo.url, streamInfo.requestHeaders, totalBytes, temp)
                }

                if (target.exists() && !target.delete()) {
                    throw IOException("Unable to replace existing downloaded file")
                }
                if (!temp.renameTo(target)) {
                    throw IOException("Failed to rename temp file")
                }
                MusicEngine.instance?.dataSourceManager?.clearCacheForTrack(mediaId)
                return@withContext DownloadTaskResult(
                    lengthSeconds = streamInfo.durationSeconds,
                    loudnessDb = streamInfo.loudnessDb,
                )
            } catch (cancelled: CancellationException) {
                temp.delete()
                throw cancelled
            } catch (error: Exception) {
                lastError = error
                temp.delete()
                if (attempt + 1 >= MAX_ATTEMPTS) throw error
            }
        }

        throw lastError ?: IOException("Download failed")
    }

    private suspend fun downloadRanges(
        streamUrl: String,
        requestHeaders: Map<String, String>,
        totalBytes: Long,
        temp: File,
    ) {
        require(totalBytes > 0L) { "Invalid stream length $totalBytes" }
        var downloaded = 0L

        temp.outputStream().buffered(BUFFER_SIZE).use { output ->
            while (downloaded < totalBytes) {
                scope.ensureActive()
                val requestedEnd = minOf(downloaded + CHUNK_SIZE - 1L, totalBytes - 1L)
                val requestedRange = "$downloaded-$requestedEnd"

                val connection = (URL(streamUrl).openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = 15_000
                    readTimeout = 20_000
                    instanceFollowRedirects = true
                    requestHeaders.forEach { (name, value) -> setRequestProperty(name, value) }
                    setRequestProperty("Range", "bytes=$requestedRange")
                    setRequestProperty("Accept-Encoding", "identity")
                }

                try {
                    val code = connection.responseCode
                    val expectedBytes = if (code == 206) {
                        val contentRange = connection.getHeaderField("Content-Range")
                            ?.trim()
                            ?.let(CONTENT_RANGE_PATTERN::matchEntire)
                            ?: error("Missing Content-Range for $requestedRange")
                        val responseStart = contentRange.groupValues[1].toLongOrNull()
                            ?: error("Invalid Content-Range ${contentRange.value}")
                        val responseEnd = contentRange.groupValues[2].toLongOrNull()
                            ?: error("Invalid Content-Range ${contentRange.value}")
                        val responseTotal = contentRange.groupValues[3].toLongOrNull()
                        if (responseStart != downloaded || responseEnd < responseStart || responseEnd > requestedEnd) {
                            error("Unexpected Content-Range ${contentRange.value} for $requestedRange")
                        }
                        if (responseTotal != null && responseTotal != totalBytes) {
                            error("Stream length changed from $totalBytes to $responseTotal")
                        }
                        responseEnd - responseStart + 1L
                    } else if (code == 200 && downloaded == 0L) {
                        val responseLength = connection.contentLengthLong
                        if (responseLength > 0L && responseLength != totalBytes) {
                            error("Unbounded response length $responseLength for $requestedRange")
                        }
                        totalBytes
                    } else {
                        error("Server returned HTTP $code for byte range $requestedRange")
                    }

                    connection.inputStream.use { input ->
                        val copied = input.copyTo(output, BUFFER_SIZE)
                        if (copied != expectedBytes) {
                            error("Incomplete byte range $requestedRange: received $copied bytes, expected $expectedBytes")
                        }
                        downloaded += copied
                    }
                } finally {
                    connection.disconnect()
                }
            }
        }
    }

    private suspend fun downloadHlsStream(
        manifestUrl: String,
        requestHeaders: Map<String, String>,
        temp: File,
    ) {
        val manifestText = fetchHttpText(manifestUrl, requestHeaders)

        val mediaPlaylistUrl = if (manifestText.contains("#EXT-X-STREAM-INF") || manifestText.contains("#EXT-X-MEDIA")) {
            val mediaUriMatch = Regex("""#EXT-X-MEDIA:TYPE=AUDIO.*?URI="([^"]+)"""").find(manifestText)
            val uri = mediaUriMatch?.groupValues?.get(1)
                ?: manifestText.lines().firstOrNull { it.isNotBlank() && !it.startsWith("#") }
                ?: throw IOException("No media URI in HLS master manifest")
            if (uri.startsWith("http://") || uri.startsWith("https://")) uri
            else manifestUrl.substringBeforeLast('/') + "/" + uri
        } else {
            manifestUrl
        }

        val mediaPlaylistText = if (mediaPlaylistUrl != manifestUrl) {
            fetchHttpText(mediaPlaylistUrl, requestHeaders)
        } else {
            manifestText
        }

        val segmentUrls = mediaPlaylistText.lines()
            .map { it.trim() }
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { uri ->
                if (uri.startsWith("http://") || uri.startsWith("https://")) uri
                else mediaPlaylistUrl.substringBeforeLast('/') + "/" + uri
            }

        if (segmentUrls.isEmpty()) {
            throw IOException("No segments found in HLS media playlist")
        }

        temp.outputStream().buffered(BUFFER_SIZE).use { output ->
            for (segUrl in segmentUrls) {
                scope.ensureActive()
                val conn = (URL(segUrl).openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = 15_000
                    readTimeout = 20_000
                    instanceFollowRedirects = true
                    requestHeaders.forEach { (name, value) -> setRequestProperty(name, value) }
                }
                try {
                    val code = conn.responseCode
                    if (code !in 200..299) {
                        throw IOException("Failed to download HLS segment: HTTP $code")
                    }
                    conn.inputStream.use { input ->
                        input.copyTo(output, BUFFER_SIZE)
                    }
                } finally {
                    conn.disconnect()
                }
            }
        }
    }

    private fun fetchHttpText(url: String, headers: Map<String, String>): String {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 15_000
            readTimeout = 20_000
            instanceFollowRedirects = true
            headers.forEach { (name, value) -> setRequestProperty(name, value) }
        }
        return try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IOException("HTTP $code fetching $url")
            }
            conn.inputStream.bufferedReader().use { it.readText() }
        } finally {
            conn.disconnect()
        }
    }

    companion object {
        private const val CHUNK_SIZE = 10L * 1024L * 1024L
        private const val BUFFER_SIZE = 64 * 1024
        private const val MAX_ATTEMPTS = 2
        private val CONTENT_RANGE_PATTERN = Regex("bytes (\\d+)-(\\d+)/(\\d+|\\*)")
    }
}
