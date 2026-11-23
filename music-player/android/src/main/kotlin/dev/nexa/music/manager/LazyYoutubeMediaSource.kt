package dev.nexa.music.manager

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.Timeline
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.TransferListener
import androidx.media3.exoplayer.drm.DrmSessionManagerProvider
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.source.CompositeMediaSource
import androidx.media3.exoplayer.source.MediaPeriod
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.upstream.Allocator
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy
import dev.nexa.music.utils.FSUtils
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * CompositeMediaSource that resolves media dynamically when ExoPlayer prepares it.
 * Dispatches to:
 * - Local file ProgressiveMediaSource if downloaded
 * - Direct HTTP progressive source if direct URL
 * - HlsMediaSource if the stream is an HLS playlist
 * - ProgressiveMediaSource backed by SabrDataSource if the stream is SABR UMP
 * - ProgressiveMediaSource backed by RangeChunkDataSource for progressive YouTube
 */
@UnstableApi
class LazyYoutubeMediaSource(
    private val mediaItem: MediaItem,
    private val dataSourceManager: DataSourceManager,
    private val progressiveFactory: ProgressiveMediaSource.Factory,
    private val hlsFactory: HlsMediaSource.Factory,
    private val sabrFactory: ProgressiveMediaSource.Factory,
) : CompositeMediaSource<Void?>() {

    private var activeMediaSource: MediaSource? = null

    override fun getMediaItem(): MediaItem = mediaItem

    override fun prepareSourceInternal(mediaTransferListener: TransferListener?) {
        super.prepareSourceInternal(mediaTransferListener)

        val mediaId = mediaItem.mediaId
        val local = FSUtils.localMusic(mediaId)
        if (local.exists()) {
            val localItem = mediaItem.buildUpon()
                .setUri(Uri.fromFile(local))
                .setCustomCacheKey(mediaId)
                .build()
            val source = progressiveFactory.createMediaSource(localItem)
            activeMediaSource = source
            prepareChildSource(null, source)
            return
        }

        val directUri = mediaItem.localConfiguration?.uri?.toString()
        if (directUri != null && (directUri.startsWith("http://") || directUri.startsWith("https://"))) {
            if (!directUri.contains("googlevideo.com") && !directUri.contains("youtube.com")) {
                val source = progressiveFactory.createMediaSource(mediaItem)
                activeMediaSource = source
                prepareChildSource(null, source)
                return
            }
        }

        dataSourceManager.context.scope.launch(Dispatchers.IO) {
            try {
                val resolved = dataSourceManager.resolveYoutubeUrl(mediaId, setupAudioEffects = true)
                withContext(Dispatchers.Main) {
                    val source = when {
                        resolved.isHls -> {
                            val hlsItem = mediaItem.buildUpon()
                                .setUri(resolved.url)
                                .setMimeType(MimeTypes.APPLICATION_M3U8)
                                .build()
                            hlsFactory.createMediaSource(hlsItem)
                        }
                        resolved.isSabr -> {
                            val sabrItem = mediaItem.buildUpon()
                                .setUri("sabr://$mediaId")
                                .build()
                            sabrFactory.createMediaSource(sabrItem)
                        }
                        else -> {
                            val directItem = mediaItem.buildUpon()
                                .setUri(resolved.url)
                                .setCustomCacheKey(mediaId)
                                .build()
                            progressiveFactory.createMediaSource(directItem)
                        }
                    }
                    activeMediaSource = source
                    prepareChildSource(null, source)
                }
            } catch (e: Throwable) {
                android.util.Log.e("LazyYoutubeMediaSource", "Failed to resolve stream for $mediaId", e)
            }
        }
    }

    override fun onChildSourceInfoRefreshed(id: Void?, mediaSource: MediaSource, newTimeline: Timeline) {
        refreshSourceInfo(
            object : androidx.media3.exoplayer.source.ForwardingTimeline(newTimeline) {
                override fun getWindow(
                    windowIndex: Int,
                    window: Timeline.Window,
                    defaultPositionProjectionUs: Long
                ): Timeline.Window {
                    val w = super.getWindow(windowIndex, window, defaultPositionProjectionUs)
                    w.mediaItem = w.mediaItem.buildUpon()
                        .setMediaMetadata(mediaItem.mediaMetadata)
                        .setTag(mediaItem.localConfiguration?.tag)
                        .build()
                    return w
                }
            }
        )
    }

    override fun createPeriod(
        id: MediaSource.MediaPeriodId,
        allocator: Allocator,
        startPositionUs: Long
    ): MediaPeriod {
        val source = activeMediaSource
            ?: throw IllegalStateException("MediaSource for ${mediaItem.mediaId} not prepared yet")
        return source.createPeriod(id, allocator, startPositionUs)
    }

    override fun releasePeriod(mediaPeriod: MediaPeriod) {
        activeMediaSource?.releasePeriod(mediaPeriod)
    }

    override fun releaseSourceInternal() {
        super.releaseSourceInternal()
        activeMediaSource = null
    }
}

@UnstableApi
class LazyYoutubeMediaSourceFactory(
    private val dataSourceManager: DataSourceManager,
    private val progressiveFactory: ProgressiveMediaSource.Factory,
    private val hlsFactory: HlsMediaSource.Factory,
    private val sabrFactory: ProgressiveMediaSource.Factory,
) : MediaSource.Factory {

    override fun setDrmSessionManagerProvider(drmSessionManagerProvider: DrmSessionManagerProvider) = this
    override fun setLoadErrorHandlingPolicy(loadErrorHandlingPolicy: LoadErrorHandlingPolicy) = this
    override fun getSupportedTypes(): IntArray = intArrayOf(C.CONTENT_TYPE_OTHER, C.CONTENT_TYPE_HLS)

    override fun createMediaSource(mediaItem: MediaItem): MediaSource {
        return LazyYoutubeMediaSource(
            mediaItem = mediaItem,
            dataSourceManager = dataSourceManager,
            progressiveFactory = progressiveFactory,
            hlsFactory = hlsFactory,
            sabrFactory = sabrFactory,
        )
    }
}
