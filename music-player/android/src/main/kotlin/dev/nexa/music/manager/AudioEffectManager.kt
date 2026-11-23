package dev.nexa.music.manager

import android.content.ActivityNotFoundException
import android.content.Intent
import android.media.audiofx.AudioEffect
import android.media.audiofx.LoudnessEnhancer
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import dev.nexa.core.NexaRuntimeCore
import dev.nexa.music.MusicEngine
import dev.nexa.music.TrackMetadata
import dev.nexa.music.store.MusicConfigStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@UnstableApi
class AudioEffectManager(
    private val engine: MusicEngine,
) {
    companion object {
        private const val MAX_GAIN_MB = 300 // Maximum gain in millibels (3 dB)
        private const val MIN_GAIN_MB = -1500 // Minimum gain in millibels (-15 dB)
    }

    private var isAudioEffectSessionOpened = false
    private var loudnessEnhancer: LoudnessEnhancer? = null

    fun openAudioEffectSession() {
        if (isAudioEffectSessionOpened) return
        isAudioEffectSessionOpened = true
        setupLoudnessEnhancer()
        engine.sendBroadcast(
            Intent(AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION).apply {
                putExtra(AudioEffect.EXTRA_AUDIO_SESSION, engine.player.audioSessionId)
                putExtra(AudioEffect.EXTRA_PACKAGE_NAME, engine.packageName)
                putExtra(AudioEffect.EXTRA_CONTENT_TYPE, AudioEffect.CONTENT_TYPE_MUSIC)
            },
        )
    }

    fun closeAudioEffectSession() {
        if (!isAudioEffectSessionOpened) return
        isAudioEffectSessionOpened = false
        releaseLoudnessEnhancer()
        engine.sendBroadcast(
            Intent(AudioEffect.ACTION_CLOSE_AUDIO_EFFECT_CONTROL_SESSION).apply {
                putExtra(AudioEffect.EXTRA_AUDIO_SESSION, engine.player.audioSessionId)
                putExtra(AudioEffect.EXTRA_PACKAGE_NAME, engine.packageName)
            },
        )
    }

    fun setupLoudnessEnhancer() {
        if (!MusicConfigStore.get().audioNormalization) {
            if (loudnessEnhancer != null) {
                releaseLoudnessEnhancer()
            }
            return
        }
        val audioSessionId = engine.player.audioSessionId

        if (audioSessionId == C.AUDIO_SESSION_ID_UNSET || audioSessionId <= 0) {
            return
        }

        if (loudnessEnhancer == null) {
            try {
                loudnessEnhancer = LoudnessEnhancer(audioSessionId)
            } catch (_: Exception) {
                loudnessEnhancer = null
                return
            }
        }

        engine.scope.launch {
            try {
                val currentLoudness: Double? = withContext(Dispatchers.Main) {
                    val currentMedia = engine.player.currentMediaItem ?: return@withContext null
                    (currentMedia.localConfiguration?.tag as? TrackMetadata)?.extra?.loudnessDb
                        ?: engine.dataSourceManager.getCachedLoudness(currentMedia.mediaId)
                }

                if (currentLoudness != null && currentLoudness != 0.0) {
                    val targetGain = (-currentLoudness * 100).toInt()
                    val clampedGain = targetGain.coerceIn(MIN_GAIN_MB, MAX_GAIN_MB)

                    try {
                        loudnessEnhancer?.setTargetGain(clampedGain)
                        loudnessEnhancer?.enabled = true
                    } catch (_: Exception) {
                        releaseLoudnessEnhancer()
                    }
                } else {
                    loudnessEnhancer?.enabled = false
                }
            } catch (_: Exception) {
                releaseLoudnessEnhancer()
            }
        }
    }

    fun releaseLoudnessEnhancer() {
        try {
            loudnessEnhancer?.release()
        } catch (_: Exception) {
        } finally {
            loudnessEnhancer = null
        }
    }

    fun openSystemEqualizer(): Boolean {
        val activity = NexaRuntimeCore.currentActivity() ?: return false
        val audioSessionId = engine.player.audioSessionId
        if (audioSessionId <= 0) return false

        val intent = Intent(AudioEffect.ACTION_DISPLAY_AUDIO_EFFECT_CONTROL_PANEL).apply {
            putExtra(AudioEffect.EXTRA_AUDIO_SESSION, audioSessionId)
            putExtra(AudioEffect.EXTRA_PACKAGE_NAME, activity.packageName)
            putExtra(AudioEffect.EXTRA_CONTENT_TYPE, AudioEffect.CONTENT_TYPE_MUSIC)
        }

        return try {
            activity.startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }
}
