package dev.nexa.music

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import dev.nexa.core.NexaRuntimeCore
import dev.nexa.music.events.PlayerEventEmitter
import dev.nexa.music.filesystem.DownloadTask
import dev.nexa.music.store.MusicConfigStore
import dev.nexa.music.utils.FSUtils
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap

public class MusicPlayerImpl : MusicPlayerSpec {
    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    private val mainHandler = Handler(Looper.getMainLooper())
    private val context = NexaRuntimeCore.context().applicationContext
    private var musicService: MusicEngine? = null
    private var readyPromise = CompletableDeferred<Unit>()
    private var disposed = false
    private var progressRunnable: Runnable? = null
    private val activeDownloadTasks = ConcurrentHashMap<String, DownloadTask>()
    private val listenerUnsubscribers = mutableListOf<() -> Unit>()

    override var onStateChanged: ((PlaybackState) -> Unit)? = null
    override var onPlaybackStateChanged: ((PlaybackState, Boolean) -> Unit)? = null
    override var onTrackChanged: ((TrackMetadata?, Double, Double) -> Unit)? = null
    override var onPlaybackError: ((Double, String, Double, String?) -> Unit)? = null
    override var onQueueChanged: ((Double, Double) -> Unit)? = null
    override var onDeviceVolumeChanged: ((Boolean, Double) -> Unit)? = null
    override var onAudioFocusChanged: ((String) -> Unit)? = null
    override var onSleepTimerEnded: (() -> Unit)? = null
    override var onProgressChanged: ((Double, Double, Double) -> Unit)? = null
    override var onEnded: (() -> Unit)? = null
    override var onResolveStream: (suspend (String) -> String?)?
        get() = MusicPlayerBridge.onResolveStream
        set(value) {
            MusicPlayerBridge.onResolveStream = value
        }

    private val isServiceReady: Boolean
        get() = musicService != null && MusicEngine.isRunning

    private suspend fun engine(): MusicEngine {
        musicService?.let { return it }
        MusicEngine.instance?.let {
            musicService = it
            return it
        }
        readyPromise.await()
        return musicService ?: MusicEngine.instance ?: throw IllegalStateException("MusicEngine service unavailable")
    }

    private val serviceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            val binder = service as? MusicEngine.MusicBinder
            if (binder != null) {
                musicService = binder.service
                if (!readyPromise.isCompleted) {
                    readyPromise.complete(Unit)
                }
            }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            musicService = null
            readyPromise = CompletableDeferred()
        }
    }

    init {
        try {
            val intent = Intent(context, MusicEngine::class.java)
            context.bindService(intent, serviceConnection, Context.BIND_AUTO_CREATE)
            MusicEngine.instance?.let {
                musicService = it
                if (!readyPromise.isCompleted) {
                    readyPromise.complete(Unit)
                }
            }
        } catch (_: Exception) {
        }

        setupEventListeners()
        scheduleProgressTimer()
    }

    private fun setupEventListeners() {
        listenerUnsubscribers += PlayerEventEmitter.addListener(PlayerEventEmitter.EVENT_STATE_CHANGED) { state: PlaybackState ->
            mainHandler.post { onStateChanged?.invoke(state) }
        }
        listenerUnsubscribers += PlayerEventEmitter.addListener(PlayerEventEmitter.EVENT_PLAYBACK_STATE_CHANGED) { state: PlaybackState, isPlaying: Boolean ->
            mainHandler.post { onPlaybackStateChanged?.invoke(state, isPlaying) }
        }
        listenerUnsubscribers += PlayerEventEmitter.addListener(PlayerEventEmitter.EVENT_TRACK_CHANGED) { track: TrackMetadata?, duration: Double, position: Double ->
            mainHandler.post { onTrackChanged?.invoke(track, duration, position) }
        }
        listenerUnsubscribers += PlayerEventEmitter.addListener(PlayerEventEmitter.EVENT_ERROR) { code: Double, message: String, errorCount: Double, trackId: String? ->
            mainHandler.post { onPlaybackError?.invoke(code, message, errorCount, trackId) }
        }
        listenerUnsubscribers += PlayerEventEmitter.addListener(PlayerEventEmitter.EVENT_QUEUE_CHANGED) { queueSize: Double, currentIndex: Double ->
            mainHandler.post { onQueueChanged?.invoke(queueSize, currentIndex) }
        }
        listenerUnsubscribers += PlayerEventEmitter.addListener(PlayerEventEmitter.EVENT_DEVICE_VOLUME_CHANGED) { deviceMuted: Boolean, deviceVolume: Double ->
            mainHandler.post { onDeviceVolumeChanged?.invoke(deviceMuted, deviceVolume) }
        }
        listenerUnsubscribers += PlayerEventEmitter.addListener(PlayerEventEmitter.EVENT_AUDIO_FOCUS_CHANGED) { focusState: String ->
            mainHandler.post { onAudioFocusChanged?.invoke(focusState) }
        }
        listenerUnsubscribers += PlayerEventEmitter.addListener(PlayerEventEmitter.EVENT_SLEEP_TIMER_END) {
            mainHandler.post { onSleepTimerEnded?.invoke() }
        }
        listenerUnsubscribers += PlayerEventEmitter.addListener(PlayerEventEmitter.EVENT_PROGRESS_CHANGED) { position: Double, duration: Double, buffered: Double ->
            mainHandler.post { onProgressChanged?.invoke(position, duration, buffered) }
        }
        listenerUnsubscribers += PlayerEventEmitter.addListener(PlayerEventEmitter.EVENT_ENDED) {
            mainHandler.post { onEnded?.invoke() }
        }
    }

    override val state: PlaybackState
        get() = musicService?.playbackManager?.playbackStatus?.state ?: PlaybackState.idle

    override val isPlaying: Boolean
        get() = musicService?.player?.isPlaying ?: false

    override val duration: Double
        get() {
            val d = musicService?.player?.duration ?: 0L
            return if (d >= 0L) d.toDouble() / 1000.0 else 0.0
        }

    override val currentTime: Double
        get() {
            val pos = musicService?.player?.currentPosition ?: 0L
            return pos.coerceAtLeast(0L).toDouble() / 1000.0
        }

    override val isSleepTimerActive: Boolean
        get() = musicService?.sleepTimer?.isActive ?: false

    override val sleepTimerRemainingSeconds: Long
        get() = musicService?.sleepTimer?.remainingSeconds ?: 0L

    override val sleepTimerPauseAtTrackEnd: Boolean
        get() = musicService?.sleepTimer?.pauseWhenSongEnd ?: false

    override var volume: Double
        get() = musicService?.playbackManager?.volume ?: 1.0
        set(value) {
            musicService?.playbackManager?.volume = value
        }

    override var playbackSpeed: Double
        get() = musicService?.playbackManager?.playbackSpeed ?: 1.0
        set(value) {
            musicService?.playbackManager?.playbackSpeed = value
        }

    override var muted: Boolean
        get() = musicService?.playbackManager?.muted ?: false
        set(value) {
            musicService?.playbackManager?.muted = value
        }

    override var repeatMode: RepeatMode
        get() = musicService?.queueManager?.repeatMode ?: RepeatMode.off
        set(value) {
            musicService?.queueManager?.repeatMode = value
        }

    override suspend fun prepare(url: String) {
        if (url.isBlank()) throw MusicPlayerError.invalidUrl
        val track = TrackMetadata(
            id = url,
            title = "",
            artistsString = "",
            album = null,
            artworkUri = "",
            url = url,
            extra = null,
        )
        setQueue(listOf(track), playWhenReady = false, startIndex = 0)
    }

    override fun play() {
        if (disposed) return
        scope.launch {
            try {
                engine().playbackManager.play()
            } catch (_: Exception) {}
        }
    }

    override fun pause() {
        if (disposed) return
        scope.launch {
            try {
                engine().playbackManager.pause()
            } catch (_: Exception) {}
        }
    }

    override fun seek(positionSeconds: Double) {
        seekTo(positionSeconds * 1000.0, autoPlay = false)
    }

    override fun seekTo(positionMs: Double, autoPlay: Boolean) {
        if (disposed) return
        scope.launch {
            try {
                engine().playbackManager.seekTo(positionMs, autoPlay)
            } catch (_: Exception) {}
        }
    }

    override fun hasNextMediaItem(): Boolean =
        musicService?.playbackManager?.hasNextMediaItem() ?: false

    override fun hasPreviousMediaItem(): Boolean =
        musicService?.playbackManager?.hasPreviousMediaItem() ?: false

    override fun skipToNext() {
        if (disposed) return
        scope.launch {
            try {
                engine().playbackManager.skipToNext()
            } catch (_: Exception) {}
        }
    }

    override fun skipToPrevious() {
        if (disposed) return
        scope.launch {
            try {
                engine().playbackManager.skipToPrevious()
            } catch (_: Exception) {}
        }
    }

    override fun getPlaybackSpeed(): Double = playbackSpeed

    override fun setPlaybackSpeed(speed: Double) {
        playbackSpeed = speed
    }

    override fun getPlaybackStatus(): PlaybackStatus =
        musicService?.playbackManager?.playbackStatus ?: PlaybackStatus(state, isPlaying)

    override fun getProgress(): PlaybackProgress =
        musicService?.playbackManager?.progress ?: PlaybackProgress(currentTime * 1000.0, duration * 1000.0, 0.0)

    override fun getVolume(): Double = volume

    override fun setVolume(volume: Double) {
        this.volume = volume
    }

    override fun getMuted(): Boolean = muted

    override fun setMuted(muted: Boolean) {
        this.muted = muted
    }

    override fun setQueue(tracks: List<TrackMetadata>, playWhenReady: Boolean, startIndex: Int) {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.setQueue(tracks, playWhenReady, startIndex)
            } catch (_: Exception) {}
        }
    }

    override fun setQueueWithShuffle(tracks: List<TrackMetadata>, playWhenReady: Boolean) {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.setQueueWithShuffle(tracks, playWhenReady)
            } catch (_: Exception) {}
        }
    }

    override fun addTrack(track: TrackMetadata) {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.addTrack(track)
            } catch (_: Exception) {}
        }
    }

    override fun addTracks(tracks: List<TrackMetadata>) {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.addTracks(tracks)
            } catch (_: Exception) {}
        }
    }

    override fun removeTrack(index: Int) {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.removeTrack(index)
            } catch (_: Exception) {}
        }
    }

    override fun moveTrack(fromIndex: Int, toIndex: Int) {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.moveTrack(fromIndex, toIndex)
            } catch (_: Exception) {}
        }
    }

    override fun clearQueueAndStop() {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.clearQueueAndStop()
            } catch (_: Exception) {}
        }
    }

    override fun safeClearQueue() {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.safeClearQueue()
            } catch (_: Exception) {}
        }
    }

    override fun shuffleQueue() {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.shuffleQueue()
            } catch (_: Exception) {}
        }
    }

    override fun addNextTrack(track: TrackMetadata) {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.addNextTrack(track)
            } catch (_: Exception) {}
        }
    }

    override fun addNextTracks(tracks: List<TrackMetadata>) {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.addNextTracks(tracks)
            } catch (_: Exception) {}
        }
    }

    override fun skipToTrack(index: Int) {
        if (disposed) return
        scope.launch {
            try {
                engine().queueManager.skipToTrack(index)
            } catch (_: Exception) {}
        }
    }

    override fun getRepeatMode(): RepeatMode = repeatMode

    override fun setRepeatMode(mode: RepeatMode) {
        this.repeatMode = mode
    }

    override fun getCurrentTrack(): TrackMetadata? =
        musicService?.queueManager?.currentTrack

    override fun getQueueState(): QueueState =
        musicService?.queueManager?.queueState ?: QueueState(emptyList(), -1, repeatMode)

    override fun getConfig(): PlaybackConfig = MusicConfigStore.get()

    override fun setConfig(config: PlaybackConfig) {
        val old = MusicConfigStore.get()
        MusicConfigStore.set(config)
        if (isServiceReady) {
            scope.launch {
                try {
                    engine().applyConfig(old, config)
                } catch (_: Exception) {}
            }
        }
    }

    override fun configure(skipSilence: Boolean, audioNormalization: Boolean, pauseOnMute: Boolean) {
        val current = MusicConfigStore.get()
        val updated = PlaybackConfig(
            skipSilence = skipSilence,
            audioNormalization = audioNormalization,
            autoLoadMore = current.autoLoadMore,
            autoSkipOnUnresolvableError = current.autoSkipOnUnresolvableError,
            maxPlaybackConsecutiveSkipError = current.maxPlaybackConsecutiveSkipError,
            maxRetry = current.maxRetry,
            retryDelayMs = current.retryDelayMs,
            pauseOnMute = pauseOnMute,
            persistQueue = current.persistQueue,
        )
        setConfig(updated)
    }

    override fun setYoutubeAuth(cookie: String?, visitorData: String?) {
        MusicPlayerBridge.setYoutubeAuth(cookie, visitorData)
        if (isServiceReady) {
            scope.launch {
                try {
                    engine().dataSourceManager.clearResolvedCache()
                } catch (_: Exception) {}
            }
        }
    }

    override fun startSleepTimer(minutes: Double) {
        if (disposed) return
        scope.launch {
            try {
                engine().sleepTimer.start(minutes)
            } catch (_: Exception) {}
        }
    }

    override fun startSleepTimerAtTrackEnd() {
        if (disposed) return
        scope.launch {
            try {
                engine().sleepTimer.startAtTrackEnd()
            } catch (_: Exception) {}
        }
    }

    override fun clearSleepTimer() {
        if (disposed) return
        scope.launch {
            try {
                engine().sleepTimer.clear()
            } catch (_: Exception) {}
        }
    }

    override fun getSleepTimerStatus(): SleepTimerStatus =
        musicService?.sleepTimer?.sleepTimerStatus ?: SleepTimerStatus(false, -1.0, false)

    override fun openSystemEqualizer(): Boolean =
        musicService?.audioEffectManager?.openSystemEqualizer() ?: false

    override fun getDeviceVolume(): Double =
        musicService?.playbackManager?.deviceVolume ?: 0.0

    override fun setDeviceVolume(volume: Double) {
        musicService?.playbackManager?.deviceVolume = volume
    }

    override fun updateMetadata(title: String, artist: String?, album: String?) {
        if (disposed) return
        scope.launch {
            try {
                val player = engine().player
                val current = player.currentMediaItem ?: return@launch
                val index = player.currentMediaItemIndex
                val updated = current.buildUpon()
                    .setMediaMetadata(
                        current.mediaMetadata.buildUpon()
                            .setTitle(title)
                            .setDisplayTitle(title)
                            .setArtist(artist)
                            .setAlbumTitle(album)
                            .build()
                    )
                    .build()
                player.replaceMediaItem(index, updated)
            } catch (_: Exception) {}
        }
    }

    override suspend fun downloadTrack(trackId: String): DownloadTaskResult = withContext(Dispatchers.IO) {
        if (trackId.isBlank()) throw MusicPlayerError.trackNotFound(trackId)
        val task = DownloadTask(scope, trackId)
        activeDownloadTasks[trackId] = task
        try {
            task.download()
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw MusicPlayerError.taskCancelled
        } catch (error: Exception) {
            throw MusicPlayerError.downloadFailed(error.message ?: "Download failed for $trackId")
        } finally {
            activeDownloadTasks.remove(trackId)
        }
    }

    override fun cancelDownload(trackId: String) {
        activeDownloadTasks.remove(trackId)?.cancel()
    }

    override suspend fun deleteDownloadedTrack(trackId: String): Unit = withContext(Dispatchers.IO) {
        FSUtils.deleteLocalMusic(trackId)
        musicService?.dataSourceManager?.clearCacheForTrack(trackId)
    }

    override fun isTrackDownloaded(trackId: String): Boolean =
        FSUtils.localMusic(trackId).exists()

    override fun getDownloadedTrackPath(trackId: String): String? =
        FSUtils.localMusic(trackId).takeIf { it.exists() }?.absolutePath

    override fun sha1(input: String): String =
        MessageDigest.getInstance("SHA-1").digest(input.toByteArray()).toHex()

    override fun dispose() {
        if (disposed) return
        disposed = true
        progressRunnable?.let(mainHandler::removeCallbacks)
        progressRunnable = null
        listenerUnsubscribers.forEach { it.invoke() }
        listenerUnsubscribers.clear()
        activeDownloadTasks.values.forEach { it.cancel() }
        activeDownloadTasks.clear()
        runCatching { context.unbindService(serviceConnection) }
        scope.cancel()
    }

    private fun scheduleProgressTimer() {
        val runnable = object : Runnable {
            override fun run() {
                if (disposed) return
                if (isPlaying) {
                    val progress = getProgress()
                    onProgressChanged?.invoke(progress.position, progress.duration, progress.buffered)
                }
                mainHandler.postDelayed(this, 1000L)
            }
        }
        progressRunnable = runnable
        mainHandler.postDelayed(runnable, 1000L)
    }
}
