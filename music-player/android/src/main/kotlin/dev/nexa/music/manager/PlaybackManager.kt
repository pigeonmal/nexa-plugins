package dev.nexa.music.manager

import androidx.media3.common.PlaybackParameters
import androidx.media3.common.util.UnstableApi
import dev.nexa.music.MusicEngine
import dev.nexa.music.PlaybackProgress
import dev.nexa.music.PlaybackStatus
import dev.nexa.music.store.MusicConfigStore
import dev.nexa.music.utils.playbackStateFromExoPlayer

@UnstableApi
class PlaybackManager(
    private val engine: MusicEngine,
) {
    var wasPlayingBeforeVolumeMute = false
    var isPausedByVolumeMute = false

    fun play() = engine.player.play()

    fun pause() = engine.player.pause()

    fun seekTo(positionMs: Double, autoPlay: Boolean?) {
        val player = engine.player
        player.seekTo(positionMs.toLong().coerceAtLeast(0L))
        if (autoPlay == true) {
            player.play()
        }
    }

    fun skipToNext() {
        val p = engine.player
        if (p.hasNextMediaItem()) {
            p.seekToNextMediaItem()
        }
    }

    fun skipToPrevious() {
        val p = engine.player
        if (p.hasPreviousMediaItem()) {
            p.seekToPreviousMediaItem()
        } else {
            p.seekTo(0L)
        }
    }

    fun hasNextMediaItem(): Boolean = engine.player.hasNextMediaItem()

    fun hasPreviousMediaItem(): Boolean = engine.player.hasPreviousMediaItem()

    var playbackSpeed: Double
        get() = engine.player.playbackParameters.speed.toDouble()
        set(value) {
            val speed = value.takeIf(Double::isFinite)?.coerceIn(0.25, 3.0) ?: 1.0
            engine.player.playbackParameters = PlaybackParameters(speed.toFloat())
        }

    val progress: PlaybackProgress
        get() {
            val p = engine.player
            return PlaybackProgress(
                position = p.currentPosition.toDouble().coerceAtLeast(0.0),
                duration = (if (p.duration >= 0L) p.duration else 0L).toDouble(),
                buffered = p.bufferedPosition.toDouble().coerceAtLeast(0.0),
            )
        }

    var volume: Double = 1.0
        set(value) {
            val clamped = value.takeIf(Double::isFinite)?.coerceIn(0.0, 1.0) ?: 1.0
            field = clamped
            engine.player.volume = if (muted) 0f else clamped.toFloat()
        }

    var deviceVolume: Double
        get() = engine.player.deviceVolume.toDouble()
        set(value) {
            engine.player.setDeviceVolume(value.toInt().coerceIn(0, 100), 0)
        }

    var muted: Boolean = false
        set(value) {
            field = value
            engine.player.volume = if (value) 0f else volume.toFloat()
        }

    val playbackStatus: PlaybackStatus
        get() {
            val player = engine.player
            return PlaybackStatus(
                state = playbackStateFromExoPlayer(player.playbackState),
                isPlaying = player.isPlaying,
            )
        }

    fun onDeviceVolumeChanged(devolume: Int, deviceMuted: Boolean) {
        if (!MusicConfigStore.get().pauseOnMute) return
        val player = engine.player
        if (devolume == 0 || deviceMuted) {
            if (player.isPlaying) {
                wasPlayingBeforeVolumeMute = true
                isPausedByVolumeMute = true
                player.pause()
            }
        } else if (devolume > 0 && !deviceMuted) {
            if (wasPlayingBeforeVolumeMute && !player.isPlaying) {
                wasPlayingBeforeVolumeMute = false
                isPausedByVolumeMute = false
                player.play()
            }
        }
    }
}
