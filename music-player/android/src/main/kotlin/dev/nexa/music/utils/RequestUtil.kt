package dev.nexa.music.utils

import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

object RequestUtil {
    internal val client: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .build()
    }

    suspend fun execute(request: Request): Response =
        suspendCancellableCoroutine { cont ->
            val call = client.newCall(request)

            cont.invokeOnCancellation {
                call.cancel()
            }

            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isActive) cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    if (!cont.isActive) {
                        response.close()
                        return
                    }

                    if (!response.isSuccessful) {
                        response.close()
                        cont.resumeWithException(
                            IOException("HTTP ${response.code}: ${response.message}")
                        )
                    } else {
                        cont.resume(response)
                    }
                }
            })
        }

    suspend fun probeContentLength(url: String, headers: Map<String, String> = emptyMap()): Long {
        val request = Request.Builder()
            .url(url)
            .apply { headers.forEach { (name, value) -> header(name, value) } }
            .header("Accept-Encoding", "identity")
            .header("Range", "bytes=0-0")
            .get()
            .build()

        return suspendCancellableCoroutine { cont ->
            val call = client.newCall(request)
            cont.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isActive) cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    if (!cont.isActive) {
                        response.close()
                        return
                    }

                    try {
                        val length = when (response.code) {
                            206 -> {
                                val contentRange = response.header("Content-Range")
                                    ?.trim()
                                    ?.let(CONTENT_RANGE_PATTERN::matchEntire)
                                    ?: throw IOException("Missing Content-Range while probing media length")
                                contentRange.groupValues[3].toLongOrNull()
                                    ?: throw IOException("Unknown media length in ${contentRange.value}")
                            }
                            200 -> response.body?.contentLength()
                            else -> throw IOException("HTTP ${response.code}: ${response.message}")
                        } ?: throw IOException("Missing media length")
                        if (length <= 0L) throw IOException("Invalid media length $length")
                        response.close()
                        cont.resume(length)
                    } catch (error: Throwable) {
                        response.close()
                        if (cont.isActive) cont.resumeWithException(error)
                    }
                }
            })
        }
    }

    private val CONTENT_RANGE_PATTERN = Regex("bytes (\\d+)-(\\d+)/(\\d+|\\*)")
}
