package dev.nexa.music.filesystem

import dev.nexa.music.DownloadTaskResult
import dev.nexa.music.MusicEngine
import dev.nexa.music.store.YoutubeAuthStore
import dev.nexa.music.utils.FSUtils
import dev.nexa.music.utils.RequestUtil
import dev.nexa.music.youtube.AudioQuality
import dev.nexa.music.youtube.SabrBootstrap
import dev.nexa.music.youtube.SabrClient
import dev.nexa.music.youtube.StreamPlayback
import dev.nexa.music.youtube.YoutubeExtractor
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import okhttp3.Request
import java.io.File
import java.io.IOException

class DownloadTask(
    parentScope: CoroutineScope,
    private val mediaId: String,
) {
    private val job = Job(parentScope.coroutineContext[Job])
    private val scope = CoroutineScope(parentScope.coroutineContext + job)

    fun cancel() {
        job.cancel()
    }

    suspend fun download(): DownloadTaskResult {
        scope.ensureActive()
        val target = FSUtils.localMusic(mediaId)
        val temp = File(target.absolutePath + ".part")
        var lastError: Exception? = null

        for (attempt in 0 until MAX_ATTEMPTS) {
            try {
                scope.ensureActive()
                temp.delete()
                if (attempt > 0) {
                    YoutubeExtractor.clearCachedPlayback(mediaId)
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
                    return DownloadTaskResult(null, null)
                }

                val youtubeAuth = YoutubeAuthStore.get()
                val isMetered = runCatching { FSUtils.connectivityManager.isActiveNetworkMetered }.getOrDefault(false)
                val streamInfo = YoutubeExtractor.extract(
                    videoId = mediaId,
                    playlistId = null,
                    audioQuality = AudioQuality.HIGH,
                    videoQuality = null,
                    isMetered = isMetered,
                    cookie = youtubeAuth.cookie,
                    forceVisitorData = youtubeAuth.visitorData,
                    bypassCache = attempt > 0,
                )

                val audioStream = streamInfo.audioStream
                if (audioStream.isSabr) {
                    downloadSabrStream(audioStream, temp)
                } else if (audioStream.isHls) {
                    downloadHlsStream(audioStream.streamUrl, audioStream.requestHeaders, temp)
                } else {
                    val totalBytes = audioStream.format.contentLength
                        ?: RequestUtil.probeContentLength(audioStream.streamUrl, audioStream.requestHeaders)
                    downloadRanges(audioStream.streamUrl, audioStream.requestHeaders, totalBytes, temp)
                }

                if (target.exists() && !target.delete()) {
                    throw IOException("Unable to replace existing downloaded file")
                }
                if (!temp.renameTo(target)) {
                    throw IOException("Failed to rename temp file")
                }
                MusicEngine.instance?.dataSourceManager?.clearCacheForTrack(mediaId)
                return DownloadTaskResult(
                    lengthSeconds = streamInfo.videoDetails?.lengthSeconds?.toDoubleOrNull(),
                    loudnessDb = audioStream.format.loudnessDb,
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
                val request = Request.Builder()
                    .url(streamUrl)
                    .apply { requestHeaders.forEach { (name, value) -> header(name, value) } }
                    .header("Range", "bytes=$requestedRange")
                    .header("Accept-Encoding", "identity")
                    .get()
                    .build()

                RequestUtil.execute(request).use { response ->
                    val body = response.body ?: error("Empty body for $requestedRange")
                    val expectedBytes = if (response.code == 206) {
                        val contentRange = response.header("Content-Range")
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
                    } else {
                        if (response.code != 200 || downloaded != 0L) {
                            error("Server ignored byte range $requestedRange with HTTP ${response.code}")
                        }
                        val responseLength = body.contentLength()
                        if (responseLength != totalBytes) {
                            error("Unbounded response length $responseLength for $requestedRange")
                        }
                        totalBytes
                    }

                    val responseLength = body.contentLength()
                    if (responseLength >= 0L && responseLength != expectedBytes) {
                        error("Unexpected response length $responseLength for $requestedRange")
                    }
                    body.byteStream().use { input ->
                        val copied = input.copyTo(output, BUFFER_SIZE)
                        if (copied != expectedBytes) {
                            error("Incomplete byte range $requestedRange: received $copied bytes")
                        }
                        downloaded += copied
                    }
                }
            }
        }
    }

    private suspend fun downloadHlsStream(
        manifestUrl: String,
        requestHeaders: Map<String, String>,
        temp: File,
    ) {
        val request = Request.Builder()
            .url(manifestUrl)
            .apply { requestHeaders.forEach { (name, value) -> header(name, value) } }
            .get()
            .build()

        val manifestText = RequestUtil.execute(request).use { response ->
            if (!response.isSuccessful) throw IOException("Failed to fetch HLS manifest: HTTP ${response.code}")
            response.body?.string().orEmpty()
        }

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
            val mediaReq = Request.Builder()
                .url(mediaPlaylistUrl)
                .apply { requestHeaders.forEach { (name, value) -> header(name, value) } }
                .get()
                .build()
            RequestUtil.execute(mediaReq).use { response ->
                if (!response.isSuccessful) throw IOException("Failed to fetch HLS media playlist: HTTP ${response.code}")
                response.body?.string().orEmpty()
            }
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
                val segReq = Request.Builder()
                    .url(segUrl)
                    .apply { requestHeaders.forEach { (name, value) -> header(name, value) } }
                    .get()
                    .build()

                RequestUtil.execute(segReq).use { segResp ->
                    if (!segResp.isSuccessful) throw IOException("Failed to download HLS segment: HTTP ${segResp.code}")
                    segResp.body?.byteStream()?.use { input ->
                        input.copyTo(output, BUFFER_SIZE)
                    }
                }
            }
        }
    }

    private suspend fun downloadSabrStream(
        audioStream: StreamPlayback,
        temp: File,
    ) {
        val bootstrap = SabrBootstrap(
            serverAbrStreamingUrl = audioStream.streamUrl,
            videoPlaybackUstreamerConfig = audioStream.sabrUstreamerConfig,
            candidateItags = listOf(audioStream.format.itag),
            durationMs = null,
        )
        val userAgent = audioStream.requestHeaders["User-Agent"]
        temp.outputStream().buffered(BUFFER_SIZE).use { output ->
            SabrClient.streamMediaTo(
                bootstrap = bootstrap,
                selectedItag = audioStream.format.itag,
                output = output,
                poToken = null,
                userAgent = userAgent,
                onBytesWritten = {
                    scope.ensureActive()
                },
            )
        }
    }

    companion object {
        private const val CHUNK_SIZE = 10L * 1024L * 1024L
        private const val BUFFER_SIZE = 64 * 1024
        private const val MAX_ATTEMPTS = 2
        private val CONTENT_RANGE_PATTERN = Regex("bytes (\\d+)-(\\d+)/(\\d+|\\*)")
    }
}
