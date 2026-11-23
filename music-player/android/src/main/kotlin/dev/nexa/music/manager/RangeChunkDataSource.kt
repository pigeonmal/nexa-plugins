package dev.nexa.music.manager

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import okhttp3.Call
import okhttp3.Request
import okhttp3.Response
import java.io.IOException
import java.io.InputStream
import kotlin.math.min

internal data class RangeChunkConfig(
    val chunkSizeBytes: Long,
)

/**
 * Reads one logical ExoPlayer request as a sequence of explicit HTTP ranges.
 * This follows DownloadTask's bytes=start-end loop while keeping the complete
 * resource length visible to the progressive extractor for seeking.
 */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
internal class RangeChunkDataSource(
    private val callFactory: Call.Factory,
    private val defaultUserAgent: String,
    private val defaultChunkSizeBytes: Long,
) : BaseDataSource(/* isNetwork = */ true) {

    private var dataSpec: DataSpec? = null
    private var response: Response? = null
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

    override fun getUri(): Uri? = response?.request?.url?.let { Uri.parse(it.toString()) } ?: dataSpec?.uri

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
        val requestBuilder = Request.Builder().url(spec.uri.toString())
        spec.httpRequestHeaders.forEach { (name, value) ->
            requestBuilder.header(name, value)
        }
        if (spec.httpRequestHeaders.keys.none { it.equals("User-Agent", ignoreCase = true) }) {
            requestBuilder.header("User-Agent", defaultUserAgent)
        }
        requestBuilder
            .header("Accept-Encoding", "identity")
            .header("Range", "bytes=$rangeStart-$rangeEnd")

        val nextResponse = try {
            callFactory.newCall(requestBuilder.build()).execute()
        } catch (error: IOException) {
            throw error
        }
        response = nextResponse
        responseHeaders = nextResponse.headers.toMultimap()
        val body = nextResponse.body

        if (nextResponse.code == 206) {
            val contentRange = nextResponse.header("Content-Range")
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
            val actualBytes = body?.contentLength() ?: -1L
            if (actualBytes >= 0L && actualBytes != expectedBytes) {
                throw invalidRange("Unexpected response length $actualBytes for bytes=$rangeStart-$rangeEnd", spec)
            }
            responseBytesRemaining = expectedBytes
        } else if (nextResponse.code == 200 && rangeStart == 0L) {
            val actualBytes = body?.contentLength() ?: -1L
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
            throw invalidResponse(nextResponse, spec)
        }

        responseStream = body?.byteStream() ?: throw invalidRange("Empty body for bytes=$rangeStart-$rangeEnd", spec)
    }

    private fun closeCurrentRange() {
        runCatching { responseStream?.close() }
        responseStream = null
        response?.close()
        response = null
        responseBytesRemaining = 0L
    }

    private fun invalidResponse(response: Response, spec: DataSpec): HttpDataSource.InvalidResponseCodeException {
        val body = runCatching { response.peekBody(ERROR_BODY_LIMIT_BYTES).bytes() }.getOrDefault(ByteArray(0))
        response.close()
        return HttpDataSource.InvalidResponseCodeException(
            response.code,
            response.message,
            null,
            response.headers.toMultimap(),
            spec,
            body,
        )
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
        private const val ERROR_BODY_LIMIT_BYTES = 4L * 1024L
        private val CONTENT_RANGE_PATTERN = Regex("bytes (\\d+)-(\\d+)/(\\d+|\\*)")
    }
}

class RangeChunkDataSourceException(
    message: String,
    dataSpec: DataSpec,
    type: Int,
) : HttpDataSource.HttpDataSourceException(message, dataSpec, type)

class RangeChunkDataSourceFactory(
    private val callFactory: Call.Factory,
    private val userAgent: String,
    private val defaultChunkSizeBytes: Long,
) : DataSource.Factory {
    init {
        require(defaultChunkSizeBytes > 0L)
    }

    override fun createDataSource(): DataSource = RangeChunkDataSource(
        callFactory,
        userAgent,
        defaultChunkSizeBytes,
    )
}
