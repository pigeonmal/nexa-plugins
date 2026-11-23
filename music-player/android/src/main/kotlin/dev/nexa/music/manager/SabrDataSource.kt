package dev.nexa.music.manager

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import dev.nexa.music.youtube.SabrBootstrap
import dev.nexa.music.youtube.SabrClient
import java.io.IOException
import java.io.InputStream

@UnstableApi
class SabrDataSource(
    private val getCacheForMediaId: (String) -> YoutubeUrlCache?,
) : BaseDataSource(/* isNetwork = */ true) {

    private var currentInputStream: InputStream? = null
    private var currentDataSpec: DataSpec? = null
    private var uri: Uri? = null
    private var bytesRemaining: Long = C.LENGTH_UNSET.toLong()

    override fun open(dataSpec: DataSpec): Long {
        currentDataSpec = dataSpec
        uri = dataSpec.uri
        transferInitializing(dataSpec)

        val mediaId = dataSpec.uri.host?.takeIf { it.isNotBlank() }
            ?: dataSpec.uri.toString().substringAfter("sabr://").substringBefore('?').substringBefore('/')
        val cache = getCacheForMediaId(mediaId)
            ?: throw IOException("No active SABR metadata found for $mediaId")

        val bootstrap = SabrBootstrap(
            serverAbrStreamingUrl = cache.url,
            videoPlaybackUstreamerConfig = cache.sabrUstreamerConfig,
            candidateItags = if (cache.itag > 0) listOf(cache.itag) else listOf(251, 140),
            durationMs = null,
        )

        val userAgent = cache.requestHeaders["User-Agent"]
        val stream = SabrClient.createInputStream(
            bootstrap = bootstrap,
            selectedItag = if (cache.itag > 0) cache.itag else 251,
            poToken = null,
            userAgent = userAgent,
        )
        currentInputStream = stream

        if (dataSpec.position > 0L) {
            var skipped = 0L
            while (skipped < dataSpec.position) {
                val n = stream.skip(dataSpec.position - skipped)
                if (n <= 0L) {
                    val dummy = ByteArray(4096)
                    val toRead = minOf(dummy.size.toLong(), dataSpec.position - skipped).toInt()
                    val readCount = stream.read(dummy, 0, toRead)
                    if (readCount == -1) break
                    skipped += readCount
                } else {
                    skipped += n
                }
            }
        }

        bytesRemaining = if (dataSpec.length != C.LENGTH_UNSET.toLong()) {
            dataSpec.length
        } else {
            C.LENGTH_UNSET.toLong()
        }

        transferStarted(dataSpec)
        return bytesRemaining
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (bytesRemaining == 0L) return C.RESULT_END_OF_INPUT

        val stream = currentInputStream ?: return C.RESULT_END_OF_INPUT
        val bytesToRead = if (bytesRemaining == C.LENGTH_UNSET.toLong()) {
            length
        } else {
            minOf(bytesRemaining, length.toLong()).toInt()
        }

        val bytesRead = stream.read(buffer, offset, bytesToRead)
        if (bytesRead == -1) {
            return C.RESULT_END_OF_INPUT
        }

        if (bytesRemaining != C.LENGTH_UNSET.toLong()) {
            bytesRemaining -= bytesRead
        }

        bytesTransferred(bytesRead)
        return bytesRead
    }

    override fun getUri(): Uri? = uri

    override fun close() {
        uri = null
        try {
            currentInputStream?.close()
        } finally {
            currentInputStream = null
            if (currentDataSpec != null) {
                transferEnded()
                currentDataSpec = null
            }
        }
    }

    class Factory(
        private val getCacheForMediaId: (String) -> YoutubeUrlCache?,
    ) : DataSource.Factory {
        override fun createDataSource(): DataSource =
            SabrDataSource(getCacheForMediaId)
    }
}
