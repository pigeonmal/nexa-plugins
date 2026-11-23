package dev.nexa.music.utils

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

object RequestUtil {
    suspend fun probeContentLength(url: String, headers: Map<String, String> = emptyMap()): Long =
        withContext(Dispatchers.IO) {
            val connection = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 15_000
                readTimeout = 20_000
                instanceFollowRedirects = true
                headers.forEach { (name, value) -> setRequestProperty(name, value) }
                setRequestProperty("Accept-Encoding", "identity")
                setRequestProperty("Range", "bytes=0-0")
            }
            try {
                val code = connection.responseCode
                val length = when (code) {
                    206 -> {
                        val contentRange = connection.getHeaderField("Content-Range")
                            ?.trim()
                            ?.let(CONTENT_RANGE_PATTERN::matchEntire)
                            ?: throw IOException("Missing Content-Range while probing media length")
                        contentRange.groupValues[3].toLongOrNull()
                            ?: throw IOException("Unknown media length in ${contentRange.value}")
                    }
                    200 -> connection.contentLengthLong.takeIf { it > 0L }
                    else -> throw IOException("HTTP $code: ${connection.responseMessage}")
                } ?: throw IOException("Missing media length")
                if (length <= 0L) throw IOException("Invalid media length $length")
                length
            } finally {
                connection.disconnect()
            }
        }

    private val CONTENT_RANGE_PATTERN = Regex("bytes (\\d+)-(\\d+)/(\\d+|\\*)")
}
