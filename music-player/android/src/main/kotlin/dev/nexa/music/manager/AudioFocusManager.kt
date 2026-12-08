package dev.nexa.music.manager

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import androidx.media3.common.util.UnstableApi
import dev.nexa.music.MusicEngine
import dev.nexa.music.events.PlayerEventEmitter
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@UnstableApi
class AudioFocusManager(
    private val engine: MusicEngine,
) {
    private val audioManager = engine.getSystemService(AudioManager::class.java)
    private val audioFocusRequest: AudioFocusRequest?
    private var hasAudioFocus = false
    private var wasPlayingBeforeAudioFocusLoss = false
    private var reentrantFocusGain = false

    private val focusChangeListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        val player = engine.player
        when (focusChange) {
            AudioManager.AUDIOFOCUS_GAIN,
            AudioManager.AUDIOFOCUS_GAIN_TRANSIENT -> {
                hasAudioFocus = true
                if (wasPlayingBeforeAudioFocusLoss && !player.isPlaying && !reentrantFocusGain) {
                    reentrantFocusGain = true
                    engine.scope.launch {
                        delay(300)
                        if (hasAudioFocus && wasPlayingBeforeAudioFocusLoss && !player.isPlaying) {
                            player.play()
                            wasPlayingBeforeAudioFocusLoss = false
                        }
                        reentrantFocusGain = false
                    }
                }

                val playbackManager = engine.playbackManager
                player.volume = if (playbackManager.muted) 0f else playbackManager.volume.toFloat()
                PlayerEventEmitter.onAudioFocusChanged("gain")
            }

            AudioManager.AUDIOFOCUS_LOSS -> {
                hasAudioFocus = false
                wasPlayingBeforeAudioFocusLoss = player.isPlaying
                if (player.isPlaying) {
                    player.pause()
                }
                abandonAudioFocus()
                PlayerEventEmitter.onAudioFocusChanged("loss")
            }

            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                hasAudioFocus = false
                wasPlayingBeforeAudioFocusLoss = player.isPlaying
                if (player.isPlaying) {
                    player.pause()
                }
                PlayerEventEmitter.onAudioFocusChanged("loss_transient")
            }

            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                hasAudioFocus = false
                wasPlayingBeforeAudioFocusLoss = player.isPlaying
                if (player.isPlaying) {
                    val playbackManager = engine.playbackManager
                    player.volume =
                        if (playbackManager.muted) 0f else (playbackManager.volume.toFloat() * 0.2f)
                }
                PlayerEventEmitter.onAudioFocusChanged("loss_duck")
            }

            AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK -> {
                hasAudioFocus = true
                val playbackManager = engine.playbackManager
                player.volume = if (playbackManager.muted) 0f else playbackManager.volume.toFloat()
                PlayerEventEmitter.onAudioFocusChanged("gain")
            }
        }
    }

    init {
        audioFocusRequest = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build()
                )
                .setOnAudioFocusChangeListener(focusChangeListener)
                .setAcceptsDelayedFocusGain(true)
                .build()
        } else {
            null
        }
    }

    @SuppressLint("NewApi")
    @Suppress("DEPRECATION")
    fun requestAudioFocus(): Boolean {
        if (hasAudioFocus) return true
        val result = if (audioFocusRequest != null) {
            audioManager.requestAudioFocus(audioFocusRequest)
        } else {
            audioManager.requestAudioFocus(
                focusChangeListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN,
            )
        }
        hasAudioFocus = result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return hasAudioFocus
    }

    @SuppressLint("NewApi")
    @Suppress("DEPRECATION")
    fun abandonAudioFocus() {
        if (hasAudioFocus) {
            if (audioFocusRequest != null) {
                audioManager.abandonAudioFocusRequest(audioFocusRequest)
            } else {
                audioManager.abandonAudioFocus(focusChangeListener)
            }
            hasAudioFocus = false
        }
    }
}
