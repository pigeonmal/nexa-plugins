package dev.nexa.music.utils

import android.net.Uri
import androidx.core.net.toUri
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MediaMetadata.MEDIA_TYPE_MUSIC
import androidx.media3.common.Player
import androidx.media3.common.Timeline
import androidx.media3.common.util.UnstableApi
import dev.nexa.music.ExtraTrackMetadata
import dev.nexa.music.PlaybackState
import dev.nexa.music.RepeatMode
import dev.nexa.music.TrackMetadata

@UnstableApi
fun TrackMetadata.toMediaItem(): MediaItem {
    val local = FSUtils.localMusic(id)
    val isDownloaded = local.exists()
    val sourceUri = when {
        isDownloaded -> Uri.fromFile(local)
        !url.isNullOrBlank() -> url.toUri()
        else -> id.toUri()
    }
    return MediaItem.Builder()
        .setMediaId(id)
        .setUri(sourceUri)
        .apply {
            if (!isDownloaded) {
                setCustomCacheKey(id)
            }
        }
        .setTag(this)
        .setMediaMetadata(
            MediaMetadata.Builder().apply {
                setTitle(title)
                setDisplayTitle(title)
                setSubtitle(artistsString)
                setArtist(artistsString)
                setMediaType(MEDIA_TYPE_MUSIC)
                album?.let {
                    setAlbumTitle(it)
                    setAlbumArtist(extra?.artist?.name ?: artistsString)
                }
                if (artworkUri.isNotBlank()) {
                    setArtworkUri(artworkUri.toUri())
                }
                setIsBrowsable(false)
                setIsPlayable(true)
            }.build()
        )
        .build()
}

fun MediaItem.toTrackMetadata(): TrackMetadata {
    val existing = localConfiguration?.tag as? TrackMetadata
    if (existing != null) return existing
    return TrackMetadata(
        id = mediaId,
        title = mediaMetadata.title?.toString().orEmpty(),
        artistsString = mediaMetadata.artist?.toString().orEmpty(),
        album = mediaMetadata.albumTitle?.toString(),
        artworkUri = mediaMetadata.artworkUri?.toString().orEmpty(),
        url = localConfiguration?.uri?.toString(),
        extra = null,
    )
}

fun Timeline.mediaItemsMutable(): ArrayList<MediaItem> {
    val window = Timeline.Window()
    return ArrayList<MediaItem>(windowCount).apply {
        for (i in 0 until windowCount) add(getWindow(i, window).mediaItem)
    }
}

fun Timeline.trackMetadataList(): List<TrackMetadata> {
    val window = Timeline.Window()
    return (0 until windowCount).map { i ->
        getWindow(i, window).mediaItem.toTrackMetadata()
    }
}

fun RepeatMode.toExoPlayer(): Int = when (this) {
    RepeatMode.off -> Player.REPEAT_MODE_OFF
    RepeatMode.one -> Player.REPEAT_MODE_ONE
    RepeatMode.all -> Player.REPEAT_MODE_ALL
}

fun Player.getNexaRepeatMode(): RepeatMode = when (repeatMode) {
    Player.REPEAT_MODE_ONE -> RepeatMode.one
    Player.REPEAT_MODE_ALL -> RepeatMode.all
    else -> RepeatMode.off
}

fun Player.setQueue(mediaItems: List<MediaItem>, playDirectly: Boolean, startIndex: Int) {
    setMediaItems(
        mediaItems,
        startIndex.coerceIn(0, (mediaItems.size - 1).coerceAtLeast(0)),
        C.TIME_UNSET
    )
    playWhenReady = playDirectly
    prepare()
}

fun Player.addNext(mediaItem: MediaItem) = when (playbackState) {
    Player.STATE_IDLE, Player.STATE_ENDED -> setQueue(listOf(mediaItem), true, 0)
    else -> addMediaItem(currentMediaItemIndex + 1, mediaItem)
}

fun Player.addNext(mediaItems: List<MediaItem>) = when (playbackState) {
    Player.STATE_IDLE, Player.STATE_ENDED -> setQueue(mediaItems, true, 0)
    else -> addMediaItems(currentMediaItemIndex + 1, mediaItems)
}

fun Player.enqueue(mediaItem: MediaItem) = when (playbackState) {
    Player.STATE_IDLE, Player.STATE_ENDED -> setQueue(listOf(mediaItem), true, 0)
    else -> addMediaItem(mediaItemCount, mediaItem)
}

fun Player.enqueue(mediaItems: List<MediaItem>) = when (playbackState) {
    Player.STATE_IDLE, Player.STATE_ENDED -> setQueue(mediaItems, true, 0)
    else -> addMediaItems(mediaItemCount, mediaItems)
}

val Player.currentTrackMetadata: TrackMetadata?
    get() = if (mediaItemCount == 0 || currentMediaItemIndex < 0 || currentMediaItemIndex >= mediaItemCount) {
        null
    } else {
        currentTimeline.getWindow(currentMediaItemIndex, Timeline.Window()).mediaItem.toTrackMetadata()
    }

fun playbackStateFromExoPlayer(playbackState: Int): PlaybackState = when (playbackState) {
    Player.STATE_IDLE -> PlaybackState.idle
    Player.STATE_BUFFERING -> PlaybackState.buffering
    Player.STATE_READY -> PlaybackState.ready
    Player.STATE_ENDED -> PlaybackState.ended
    else -> PlaybackState.idle
}

fun ByteArray.toHex(): String = joinToString(separator = "") { eachByte -> "%02x".format(eachByte) }
