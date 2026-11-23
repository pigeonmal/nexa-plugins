package dev.nexa.music.manager

import android.os.SystemClock
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import dev.nexa.music.MusicEngine
import dev.nexa.music.SleepTimerStatus
import dev.nexa.music.events.PlayerEventEmitter
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@UnstableApi
class SleepTimer(
    private val engine: MusicEngine,
) {
    private var sleepTimerJob: Job? = null
    private var triggerTime = -1L
    private var deadlineElapsedRealtime = 0L
    var pauseWhenSongEnd = false
        private set

    val isActive: Boolean
        get() = triggerTime != -1L || pauseWhenSongEnd

    val remainingSeconds: Long
        get() {
            if (!isActive || deadlineElapsedRealtime <= 0L) return 0L
            val remainingMs = (deadlineElapsedRealtime - SystemClock.elapsedRealtime()).coerceAtLeast(0L)
            return (remainingMs + 999L) / 1000L
        }

    val sleepTimerStatus: SleepTimerStatus
        get() = SleepTimerStatus(
            isActive = isActive,
            triggerTime = triggerTime.toDouble(),
            pauseWhenSongEnd = pauseWhenSongEnd,
        )

    fun start(minute: Double) {
        clear()
        if (minute <= 0.0) return
        val durationMs = (minute * 60_000.0).toLong()
        pauseWhenSongEnd = false
        triggerTime = System.currentTimeMillis() + durationMs
        deadlineElapsedRealtime = SystemClock.elapsedRealtime() + durationMs
        sleepTimerJob = engine.scope.launch {
            delay(durationMs)
            triggerTime = -1L
            deadlineElapsedRealtime = 0L
            PlayerEventEmitter.onSleepTimerEnd()
            if (MusicEngine.isRunning) {
                engine.player.pause()
            }
        }
    }

    fun startAtTrackEnd() {
        clear()
        pauseWhenSongEnd = true
    }

    fun clear() {
        sleepTimerJob?.cancel()
        sleepTimerJob = null
        pauseWhenSongEnd = false
        triggerTime = -1L
        deadlineElapsedRealtime = 0L
    }

    fun onMediaItemTransition() {
        if (pauseWhenSongEnd) {
            pauseWhenSongEnd = false
            engine.player.pause()
            PlayerEventEmitter.onSleepTimerEnd()
        }
    }

    fun onPlaybackStateChanged(playbackState: Int) {
        if (playbackState == Player.STATE_ENDED && pauseWhenSongEnd) {
            pauseWhenSongEnd = false
            engine.player.pause()
            PlayerEventEmitter.onSleepTimerEnd()
        }
    }
}
