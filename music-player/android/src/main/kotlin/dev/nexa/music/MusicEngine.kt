package dev.nexa.music

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Binder
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.audio.SilenceSkippingAudioProcessor
import androidx.media3.session.DefaultMediaNotificationProvider
import androidx.media3.session.MediaController
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaSession
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.MoreExecutors
import dev.nexa.music.events.PlayerEventEmitter
import dev.nexa.music.manager.AudioEffectManager
import dev.nexa.music.manager.AudioFocusManager
import dev.nexa.music.manager.DataSourceManager
import dev.nexa.music.manager.PlaybackManager
import dev.nexa.music.manager.PlayerErrorManager
import dev.nexa.music.manager.QueueManager
import dev.nexa.music.manager.SleepTimer
import dev.nexa.music.store.MusicConfigStore
import dev.nexa.music.utils.NetworkConnectivityObserver
import dev.nexa.music.utils.playbackStateFromExoPlayer
import dev.nexa.music.utils.toTrackMetadata
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

@UnstableApi
class MusicEngine : MediaLibraryService(), Player.Listener {
    val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    lateinit var player: ExoPlayer
    private lateinit var mediaSession: MediaLibrarySession
    private var connectivityJob: Job? = null
    var isNetworkConnected = false

    lateinit var dataSourceManager: DataSourceManager
    lateinit var queueManager: QueueManager
    lateinit var audioFocusManager: AudioFocusManager
    lateinit var sleepTimer: SleepTimer
    lateinit var playbackManager: PlaybackManager
    lateinit var audioEffectManager: AudioEffectManager
    lateinit var playerErrorManager: PlayerErrorManager

    private val binder = MusicBinder()

    inner class MusicBinder : Binder() {
        val service: MusicEngine
            get() = this@MusicEngine
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo) = mediaSession

    override fun onCreate() {
        super.onCreate()

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val nm = getSystemService(NotificationManager::class.java)
                nm?.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_ID,
                        "Music Playback",
                        NotificationManager.IMPORTANCE_LOW,
                    ),
                )
            }
            val pending = getSessionActivityIntent()
            val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
                .setContentTitle("Music Playback")
                .setContentText("")
                .setSmallIcon(android.R.drawable.ic_media_play)
                .setContentIntent(pending)
                .setOngoing(true)
                .build()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
        }

        setMediaNotificationProvider(
            DefaultMediaNotificationProvider(
                this,
                { NOTIFICATION_ID },
                CHANNEL_ID,
                android.R.string.untitled,
            ).apply {
                setSmallIcon(android.R.drawable.ic_media_play)
            },
        )

        instance = this
        dataSourceManager = DataSourceManager(this)

        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                /* minBufferMs = */ 30_000,
                /* maxBufferMs = */ 60_000,
                /* bufferForPlaybackMs = */ 1_500,
                /* bufferForPlaybackAfterRebufferMs = */ 3_000,
            )
            .setBackBuffer(
                /* backBufferDurationMs = */ 30_000,
                /* retainBackBufferFromKeyframe = */ true,
            )
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()

        player = ExoPlayer.Builder(this)
            .setLoadControl(loadControl)
            .setMediaSourceFactory(dataSourceManager.createMediaSourceFactory())
            .setRenderersFactory(object : DefaultRenderersFactory(this) {
                override fun buildAudioSink(
                    context: Context,
                    enableFloatOutput: Boolean,
                    enableAudioTrackPlaybackParams: Boolean,
                ) = DefaultAudioSink.Builder(context)
                    .setEnableFloatOutput(enableFloatOutput)
                    .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                    .setAudioProcessorChain(
                        DefaultAudioSink.DefaultAudioProcessorChain(
                            arrayOf(),
                            SilenceSkippingAudioProcessor(2_000_000, 0.01f, 2_000_000, 0, 256),
                            SonicAudioProcessor(),
                        ),
                    )
                    .build()
            })
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                    .build(),
                false,
            )
            .setSeekBackIncrementMs(5000)
            .setSeekForwardIncrementMs(5000)
            .setDeviceVolumeControlEnabled(true)
            .build().apply {
                skipSilenceEnabled = MusicConfigStore.get().skipSilence
            }

        player.addListener(this)
        audioFocusManager = AudioFocusManager(this)
        queueManager = QueueManager(this)
        sleepTimer = SleepTimer(this)
        audioEffectManager = AudioEffectManager(this)
        playbackManager = PlaybackManager(this)
        playerErrorManager = PlayerErrorManager(this)

        mediaSession = MediaLibrarySession.Builder(this, player, LibrarySessionCallback())
            .setBitmapLoader(MusicBitmapLoader(this, scope))
            .setSessionActivity(getSessionActivityIntent())
            .build()

        val sessionToken = SessionToken(this, ComponentName(this, MusicEngine::class.java))
        val controllerFuture = MediaController.Builder(this, sessionToken).buildAsync()
        controllerFuture.addListener({ controllerFuture.get() }, MoreExecutors.directExecutor())

        val networkObserver = NetworkConnectivityObserver()
        connectivityJob = scope.launch {
            networkObserver.networkStatus.collect { isConnected ->
                isNetworkConnected = isConnected
                if (isConnected && playerErrorManager.waitingForNetworkConnection) {
                    playerErrorManager.triggerRetry()
                }
            }
        }

        isRunning = true
    }

    override fun onDestroy() {
        isRunning = false
        if (instance === this) {
            instance = null
        }
        connectivityJob?.cancel()
        audioFocusManager.abandonAudioFocus()
        audioEffectManager.releaseLoudnessEnhancer()
        sleepTimer.clear()
        scope.cancel()
        playerErrorManager.resetRetry()
        mediaSession.release()
        player.removeListener(this)
        player.release()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?) = super.onBind(intent) ?: binder

    override fun onTaskRemoved(rootIntent: Intent?) {
        val isPlaying = player.playWhenReady && player.mediaItemCount > 0
        if (!isPlaying) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    private fun getSessionActivityIntent(): PendingIntent {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        return PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_IMMUTABLE,
        )
    }

    fun applyConfig(oldConfig: PlaybackConfig, newConfig: PlaybackConfig) {
        val newAudioNormalization = newConfig.audioNormalization
        if (oldConfig.audioNormalization != newAudioNormalization) {
            if (newAudioNormalization) {
                audioEffectManager.setupLoudnessEnhancer()
            } else {
                audioEffectManager.releaseLoudnessEnhancer()
            }
        }
        val newSkipSilence = newConfig.skipSilence
        if (oldConfig.skipSilence != newSkipSilence) {
            player.skipSilenceEnabled = newSkipSilence
        }
    }

    override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
        sleepTimer.onMediaItemTransition()
        audioEffectManager.setupLoudnessEnhancer()
        val mediaCount = player.mediaItemCount.toDouble()
        val currentMediaIndex = player.currentMediaItemIndex.toDouble()
        PlayerEventEmitter.onTrackChanged(
            mediaItem?.toTrackMetadata(),
            if (player.duration >= 0L) player.duration.toDouble() else 0.0,
            player.currentPosition.toDouble(),
        )
        PlayerEventEmitter.onQueueChanged(mediaCount, currentMediaIndex)
        if (::queueManager.isInitialized) {
            queueManager.prefetchUpcoming()
        }
    }

    override fun onIsPlayingChanged(isPlaying: Boolean) {
        val state = playbackStateFromExoPlayer(player.playbackState)
        PlayerEventEmitter.onPlaybackStateChanged(state, player.isPlaying)
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        val state = playbackStateFromExoPlayer(playbackState)
        PlayerEventEmitter.onPlaybackStateChanged(state, player.isPlaying)
        sleepTimer.onPlaybackStateChanged(playbackState)
        if (playbackState == Player.STATE_READY) {
            playerErrorManager.resetRetry()
            if (player.playWhenReady && ::queueManager.isInitialized) {
                queueManager.prefetchUpcoming()
            }
        } else if (playbackState == Player.STATE_ENDED) {
            PlayerEventEmitter.onEnded()
        }
    }

    override fun onEvents(player: Player, events: Player.Events) {
        if (events.containsAny(
                Player.EVENT_PLAYBACK_STATE_CHANGED,
                Player.EVENT_PLAY_WHEN_READY_CHANGED,
            )
        ) {
            val isBufferingOrReady =
                player.playbackState == Player.STATE_BUFFERING || player.playbackState == Player.STATE_READY
            if (isBufferingOrReady && player.playWhenReady) {
                val focusGranted = audioFocusManager.requestAudioFocus()
                if (focusGranted) {
                    audioEffectManager.openAudioEffectSession()
                }
            } else {
                audioEffectManager.closeAudioEffectSession()
            }
        }
    }

    override fun onPlayerError(error: PlaybackException) {
        playerErrorManager.handleError(error)
    }

    override fun onDeviceVolumeChanged(volume: Int, muted: Boolean) {
        playbackManager.onDeviceVolumeChanged(volume, muted)
        PlayerEventEmitter.onDeviceVolumeChanged(muted, volume.toDouble())
    }

    override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
        if (reason == Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST) {
            if (playWhenReady) {
                playbackManager.isPausedByVolumeMute = false
            } else if (!playbackManager.isPausedByVolumeMute) {
                playbackManager.wasPlayingBeforeVolumeMute = false
            }
        }
        if (playWhenReady && player.playbackState == Player.STATE_READY && ::queueManager.isInitialized) {
            queueManager.prefetchUpcoming()
        }
    }

    companion object {
        private const val NOTIFICATION_ID = 989
        private const val CHANNEL_ID = "nexa_music_channel"

        @Volatile
        var instance: MusicEngine? = null
            private set

        @Volatile
        var isRunning = false
            private set
    }
}
