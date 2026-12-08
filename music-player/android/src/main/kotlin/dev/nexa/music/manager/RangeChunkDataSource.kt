package dev.nexa.music.manager

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import kotlin.math.min

internal data class RangeChunkConfig(
    val chunkSizeBytes: Long,
)

/**
 * Reads one logical ExoPlayer request as a sequence of explicit HTTP ranges.
 * This keeps the complete resource length visible to the progressive extractor for seeking.
 */
@UnstableApi
internal class RangeChunkDataSource(
    private val defaultUserAgent: String,
    private val defaultChunkSizeBytes: Long,
) : BaseDataSource(/* isNetwork = */ true) {

    private var dataSpec: DataSpec? = null
    private var connection: HttpURLConnection? = null
    private var responseStream: InputStream? = null
    private var responseBytesRemaining = 0L
    private var bytesRemaining = C.LENGTH_UNSET.toLong()
    private var currentPosition = 0L
    private var totalLength = C.LENGTH_UNSET.toLong()
    private var transferStarted = false
    private var responseHeaders: Map<String, List<String>> = emptyMap()

    override fun open(spec: DataSpec): Long {
        close()
        dataSpec = spec
        bytesRemaining = spec.length
        currentPosition = spec.position
        totalLength = C.LENGTH_UNSET.toLong()
        responseHeaders = emptyMap()
        transferInitializing(spec)

        try {
            openNextRange()
            transferStarted(spec)
            transferStarted = true
            return bytesRemaining
        } catch (error: HttpDataSource.HttpDataSourceException) {
            close()
            throw error
        } catch (error: IOException) {
            close()
            throw HttpDataSource.HttpDataSourceException.createForIOException(
                error,
                spec,
                HttpDataSource.HttpDataSourceException.TYPE_OPEN,
            )
        }
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0

        val spec = dataSpec ?: return C.RESULT_END_OF_INPUT
        while (true) {
            if (bytesRemaining == 0L) return C.RESULT_END_OF_INPUT

            if (responseStream == null || responseBytesRemaining == 0L) {
                closeCurrentRange()
                try {
                    openNextRange()
                } catch (error: HttpDataSource.HttpDataSourceException) {
                    throw error
                } catch (error: IOException) {
                    throw HttpDataSource.HttpDataSourceException.createForIOException(
                        error,
                        spec,
                        HttpDataSource.HttpDataSourceException.TYPE_READ,
                    )
                }
            }

            val readLength = min(length.toLong(), responseBytesRemaining).toInt().let { candidate ->
                if (bytesRemaining == C.LENGTH_UNSET.toLong()) candidate
                else min(candidate.toLong(), bytesRemaining).toInt()
            }
            try {
                val read = checkNotNull(responseStream).read(buffer, offset, readLength)
                if (read < 0) {
                    throw rangeIOException(
                        "Incomplete byte range at position $currentPosition",
                        spec,
                        HttpDataSource.HttpDataSourceException.TYPE_READ,
                    )
                }
                if (read == 0) return 0

                currentPosition += read
                responseBytesRemaining -= read
                if (bytesRemaining != C.LENGTH_UNSET.toLong()) {
                    bytesRemaining -= read
                }
                bytesTransferred(read)
                return read
            } catch (error: HttpDataSource.HttpDataSourceException) {
                throw error
            } catch (error: IOException) {
                throw HttpDataSource.HttpDataSourceException.createForIOException(
                    error,
                    spec,
                    HttpDataSource.HttpDataSourceException.TYPE_READ,
                )
            }
        }
    }

    override fun getUri(): Uri? = dataSpec?.uri

    override fun getResponseHeaders(): Map<String, List<String>> = responseHeaders

    override fun close() {
        closeCurrentRange()
        if (transferStarted) {
            transferEnded()
        }
        transferStarted = false
        dataSpec = null
        bytesRemaining = C.LENGTH_UNSET.toLong()
        currentPosition = 0L
        totalLength = C.LENGTH_UNSET.toLong()
        responseHeaders = emptyMap()
    }

    private fun openNextRange() {
        val spec = checkNotNull(dataSpec)
        if (bytesRemaining == 0L) return

        val chunkSize = (spec.customData as? RangeChunkConfig)?.chunkSizeBytes
            ?.takeIf { it > 0L }
            ?: defaultChunkSizeBytes
        val requestedLength = if (bytesRemaining == C.LENGTH_UNSET.toLong()) {
            chunkSize
        } else {
            min(bytesRemaining, chunkSize)
        }
        if (requestedLength <= 0L) return

        val rangeStart = currentPosition
        val rangeEnd = rangeStart + requestedLength - 1L

        val conn = (URL(spec.uri.toString()).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 15_000
            readTimeout = 20_000
            instanceFollowRedirects = true
            spec.httpRequestHeaders.forEach { (name, value) ->
                setRequestProperty(name, value)
            }
            if (spec.httpRequestHeaders.keys.none { it.equals("User-Agent", ignoreCase = true) }) {
                setRequestProperty("User-Agent", defaultUserAgent)
            }
            setRequestProperty("Accept-Encoding", "identity")
            setRequestProperty("Range", "bytes=$rangeStart-$rangeEnd")
        }

        connection = conn
        val responseCode = try {
            conn.responseCode
        } catch (error: IOException) {
            conn.disconnect()
            throw error
        }

        responseHeaders = conn.headerFields ?: emptyMap()

        if (responseCode == 206) {
            val contentRange = conn.getHeaderField("Content-Range")
                ?.trim()
                ?.let(CONTENT_RANGE_PATTERN::matchEntire)
                ?: throw invalidRange("Missing Content-Range for bytes=$rangeStart-$rangeEnd", spec)
            val responseStart = contentRange.groupValues[1].toLongOrNull()
            val responseEnd = contentRange.groupValues[2].toLongOrNull()
            val responseTotal = contentRange.groupValues[3].toLongOrNull()
            if (responseStart == null || responseEnd == null ||
                responseStart != rangeStart || responseEnd < responseStart || responseEnd > rangeEnd
            ) {
                throw invalidRange("Unexpected Content-Range ${contentRange.value}", spec)
            }
            if (responseTotal != null && responseTotal <= responseEnd) {
                throw invalidRange("Invalid total length in Content-Range ${contentRange.value}", spec)
            }
            if (responseTotal == null && spec.length == C.LENGTH_UNSET.toLong()) {
                throw invalidRange("Unknown total length in Content-Range ${contentRange.value}", spec)
            }
            totalLength = responseTotal ?: C.LENGTH_UNSET.toLong()
            if (totalLength != C.LENGTH_UNSET.toLong()) {
                val totalRemaining = (totalLength - rangeStart).coerceAtLeast(0L)
                bytesRemaining = if (bytesRemaining == C.LENGTH_UNSET.toLong()) {
                    totalRemaining
                } else {
                    min(bytesRemaining, totalRemaining)
                }
            }
            val expectedBytes = responseEnd - responseStart + 1L
            val actualBytes = conn.contentLengthLong
            if (actualBytes >= 0L && actualBytes != expectedBytes) {
                throw invalidRange("Unexpected response length $actualBytes for bytes=$rangeStart-$rangeEnd", spec)
            }
            responseBytesRemaining = expectedBytes
        } else if (responseCode == 200 && rangeStart == 0L) {
            val actualBytes = conn.contentLengthLong
            if (actualBytes < 0L || actualBytes > requestedLength) {
                throw invalidRange("Server ignored byte range bytes=$rangeStart-$rangeEnd", spec)
            }
            totalLength = actualBytes
            bytesRemaining = if (bytesRemaining == C.LENGTH_UNSET.toLong()) {
                actualBytes
            } else {
                min(bytesRemaining, actualBytes)
            }
            responseBytesRemaining = actualBytes
        } else {
            val message = conn.responseMessage.orEmpty()
            val errorBody = runCatching {
                conn.errorStream?.use { input ->
                    val buf = ByteArray(4096)
                    val count = input.read(buf)
                    if (count > 0) buf.copyOf(count) else ByteArray(0)
                }
            }.getOrNull() ?: ByteArray(0)
            conn.disconnect()
            throw HttpDataSource.InvalidResponseCodeException(
                responseCode,
                message,
                null,
                responseHeaders,
                spec,
                errorBody,
            )
        }

        responseStream = conn.inputStream ?: throw invalidRange("Empty body for bytes=$rangeStart-$rangeEnd", spec)
    }

    private fun closeCurrentRange() {
        runCatching { responseStream?.close() }
        responseStream = null
        connection?.disconnect()
        connection = null
        responseBytesRemaining = 0L
    }

    private fun invalidRange(
        message: String,
        spec: DataSpec,
    ): HttpDataSource.HttpDataSourceException {
        closeCurrentRange()
        return rangeIOException(
            message,
            spec,
            HttpDataSource.HttpDataSourceException.TYPE_OPEN,
        )
    }

    private fun rangeIOException(
        message: String,
        spec: DataSpec,
        type: Int,
    ): HttpDataSource.HttpDataSourceException = RangeChunkDataSourceException(message, spec, type)

    companion object {
        private val CONTENT_RANGE_PATTERN = Regex("bytes (\\d+)-(\\d+)/(\\d+|\\*)")
    }
}

class RangeChunkDataSourceException(
    message: String,
    dataSpec: DataSpec,
    type: Int,
) : HttpDataSource.HttpDataSourceException(message, dataSpec, type)

@UnstableApi
class RangeChunkDataSourceFactory(
    private val userAgent: String,
    private val defaultChunkSizeBytes: Long,
) : DataSource.Factory {
    init {
        require(defaultChunkSizeBytes > 0L)
    }

    override fun createDataSource(): DataSource = RangeChunkDataSource(
        userAgent,
        defaultChunkSizeBytes,
    )
}
