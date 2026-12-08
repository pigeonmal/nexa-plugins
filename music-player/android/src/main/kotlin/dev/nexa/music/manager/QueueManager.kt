package dev.nexa.music.manager

import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import dev.nexa.music.MusicEngine
import dev.nexa.music.QueueState
import dev.nexa.music.RepeatMode
import dev.nexa.music.TrackMetadata
import dev.nexa.music.events.PlayerEventEmitter
import dev.nexa.music.utils.addNext
import dev.nexa.music.utils.currentTrackMetadata
import dev.nexa.music.utils.enqueue
import dev.nexa.music.utils.getNexaRepeatMode
import dev.nexa.music.utils.mediaItemsMutable
import dev.nexa.music.utils.setQueue
import dev.nexa.music.utils.toExoPlayer
import dev.nexa.music.utils.toMediaItem
import dev.nexa.music.utils.trackMetadataList

@UnstableApi
class QueueManager(
    private val engine: MusicEngine,
) {
    fun setQueue(tracks: List<TrackMetadata>, playWhenReady: Boolean, startIndex: Int) {
        val p = engine.player
        val mediaItems = tracks.map { it.toMediaItem() }
        p.setQueue(mediaItems, playWhenReady, startIndex)
        notifyQueueChanged()
        requestPrefetchIfReady()
    }

    fun setQueueWithShuffle(tracks: List<TrackMetadata>, playWhenReady: Boolean) {
        val shuffled = tracks.shuffled()
        setQueue(shuffled, playWhenReady, 0)
    }

    fun addTrack(track: TrackMetadata) {
        val p = engine.player
        p.enqueue(track.toMediaItem())
        notifyQueueChanged()
        requestPrefetchIfReady()
    }

    fun addTracks(tracks: List<TrackMetadata>) {
        val p = engine.player
        p.enqueue(tracks.map { it.toMediaItem() })
        notifyQueueChanged()
        requestPrefetchIfReady()
    }

    fun removeTrack(index: Int) {
        val p = engine.player
        if (index in 0 until p.mediaItemCount) {
            p.removeMediaItem(index)
            notifyQueueChanged()
            requestPrefetchIfReady()
        }
    }

    fun moveTrack(fromIndex: Int, toIndex: Int) {
        val p = engine.player
        if (fromIndex in 0 until p.mediaItemCount && toIndex in 0 until p.mediaItemCount) {
            p.moveMediaItem(fromIndex, toIndex)
            notifyQueueChanged()
            requestPrefetchIfReady()
        }
    }

    fun clearQueueAndStop() {
        val player = engine.player
        if (player.playbackState != Player.STATE_IDLE) {
            player.stop()
        }
        if (player.mediaItemCount > 0) {
            player.clearMediaItems()
            notifyQueueChanged()
        }
    }

    fun safeClearQueue() {
        val p = engine.player
        val i = p.currentMediaItemIndex
        if (i == C.INDEX_UNSET) {
            return clearQueueAndStop()
        }
        val count = p.mediaItemCount
        if (i !in 0 until count) return

        if (i + 1 < count) p.removeMediaItems(i + 1, count)
        if (i > 0) p.removeMediaItems(0, i)
        notifyQueueChanged()
    }

    fun shuffleQueue() {
        val p = engine.player
        if (p.mediaItemCount > 0) {
            val i = p.currentMediaItemIndex
            val mediaItems = p.currentTimeline
                .mediaItemsMutable()
                .apply {
                    if (i != C.INDEX_UNSET && i < size) {
                        removeAt(i)
                    }
                }
                .shuffled()

            safeClearQueue()
            if (mediaItems.isNotEmpty()) {
                p.addMediaItems(mediaItems)
            }
            notifyQueueChanged()
            requestPrefetchIfReady()
        }
    }

    fun addNextTrack(track: TrackMetadata) {
        val p = engine.player
        p.addNext(track.toMediaItem())
        notifyQueueChanged()
        requestPrefetchIfReady()
    }

    fun addNextTracks(tracks: List<TrackMetadata>) {
        val p = engine.player
        p.addNext(tracks.map { it.toMediaItem() })
        notifyQueueChanged()
        requestPrefetchIfReady()
    }

    fun skipToTrack(index: Int) {
        val p = engine.player
        if (index in 0 until p.mediaItemCount) {
            p.seekTo(index, 0L)
            requestPrefetchIfReady()
        }
    }

    val queueState: QueueState
        get() {
            val p = engine.player
            return QueueState(
                tracks = p.currentTimeline.trackMetadataList(),
                currentIndex = p.currentMediaItemIndex,
                repeatMode = p.getNexaRepeatMode(),
            )
        }

    val currentTrack: TrackMetadata?
        get() = engine.player.currentTrackMetadata

    var repeatMode: RepeatMode
        get() = engine.player.getNexaRepeatMode()
        set(value) {
            engine.player.repeatMode = value.toExoPlayer()
        }

    fun prefetchUpcoming() {
        val p = engine.player
        val currentIndex = p.currentMediaItemIndex
        val count = p.mediaItemCount
        if (currentIndex == C.INDEX_UNSET || count == 0) return

        val upcomingIds = ArrayList<String>()
        if (currentIndex + 1 < count) {
            for (i in (currentIndex + 1) until count) {
                upcomingIds.add(p.getMediaItemAt(i).mediaId)
            }
        } else if (repeatMode == RepeatMode.all && count > 0) {
            for (i in 0 until count) {
                upcomingIds.add(p.getMediaItemAt(i).mediaId)
            }
        }

        if (upcomingIds.isNotEmpty()) {
            engine.dataSourceManager.prefetch(upcomingIds)
        }
    }

    private fun notifyQueueChanged() {
        val p = engine.player
        PlayerEventEmitter.onQueueChanged(
            p.mediaItemCount.toDouble(),
            p.currentMediaItemIndex.toDouble(),
        )
    }

    private fun requestPrefetchIfReady() {
        val p = engine.player
        if (p.playbackState == Player.STATE_READY && p.playWhenReady) {
            prefetchUpcoming()
        }
    }
}
