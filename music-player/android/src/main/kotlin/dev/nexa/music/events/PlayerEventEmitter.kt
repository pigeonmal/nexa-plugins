package dev.nexa.music.events

import dev.nexa.music.PlaybackState
import dev.nexa.music.TrackMetadata
import java.util.UUID

data class ListenerPair(
    val id: UUID,
    val eventName: String,
    val callback: Any,
)

object PlayerEventEmitter {
    private val lock = Any()
    private val listeners = mutableListOf<ListenerPair>()

    fun <T : Any> addListener(eventName: String, listener: T): () -> Unit {
        val id = UUID.randomUUID()
        synchronized(lock) {
            listeners.add(ListenerPair(id, eventName, listener))
        }
        return {
            synchronized(lock) {
                listeners.removeAll { it.id == id }
            }
        }
    }

    private inline fun <reified T> emitEvent(eventName: String, invokeCallback: (T) -> Unit) {
        val snapshot: List<ListenerPair> = synchronized(lock) {
            listeners.filter { it.eventName == eventName }
        }
        snapshot.forEach { pair ->
            try {
                @Suppress("UNCHECKED_CAST")
                val callback = pair.callback as? T ?: return@forEach
                invokeCallback(callback)
            } catch (_: Throwable) {
            }
        }
    }

    fun clearAllListeners() {
        synchronized(lock) {
            listeners.clear()
        }
    }

    fun onPlaybackStateChanged(state: PlaybackState, isPlaying: Boolean) {
        emitEvent<(PlaybackState, Boolean) -> Unit>(EVENT_PLAYBACK_STATE_CHANGED) {
            it(state, isPlaying)
        }
        emitEvent<(PlaybackState) -> Unit>(EVENT_STATE_CHANGED) {
            it(state)
        }
    }

    fun onTrackChanged(track: TrackMetadata?, duration: Double, position: Double) =
        emitEvent<(TrackMetadata?, Double, Double) -> Unit>(EVENT_TRACK_CHANGED) {
            it(track, duration, position)
        }

    fun onError(code: Double, message: String, errorCount: Double, trackId: String?) =
        emitEvent<(Double, String, Double, String?) -> Unit>(EVENT_ERROR) {
            it(code, message, errorCount, trackId)
        }

    fun onQueueChanged(queueSize: Double, currentIndex: Double) =
        emitEvent<(Double, Double) -> Unit>(EVENT_QUEUE_CHANGED) {
            it(queueSize, currentIndex)
        }

    fun onDeviceVolumeChanged(deviceMuted: Boolean, deviceVolume: Double) =
        emitEvent<(Boolean, Double) -> Unit>(EVENT_DEVICE_VOLUME_CHANGED) {
            it(deviceMuted, deviceVolume)
        }

    fun onAudioFocusChanged(focusState: String) =
        emitEvent<(String) -> Unit>(EVENT_AUDIO_FOCUS_CHANGED) {
            it(focusState)
        }

    fun onSleepTimerEnd() =
        emitEvent<() -> Unit>(EVENT_SLEEP_TIMER_END) {
            it()
        }

    fun onProgressChanged(position: Double, duration: Double, buffered: Double) =
        emitEvent<(Double, Double, Double) -> Unit>(EVENT_PROGRESS_CHANGED) {
            it(position, duration, buffered)
        }

    fun onEnded() =
        emitEvent<() -> Unit>(EVENT_ENDED) {
            it()
        }

    const val EVENT_STATE_CHANGED = "onStateChanged"
    const val EVENT_PLAYBACK_STATE_CHANGED = "onPlaybackStateChanged"
    const val EVENT_TRACK_CHANGED = "onTrackChanged"
    const val EVENT_ERROR = "onError"
    const val EVENT_QUEUE_CHANGED = "onQueueChanged"
    const val EVENT_DEVICE_VOLUME_CHANGED = "onDeviceVolumeChanged"
    const val EVENT_AUDIO_FOCUS_CHANGED = "onAudioFocusChanged"
    const val EVENT_SLEEP_TIMER_END = "onSleepTimerEnd"
    const val EVENT_PROGRESS_CHANGED = "onProgressChanged"
    const val EVENT_ENDED = "onEnded"
}
