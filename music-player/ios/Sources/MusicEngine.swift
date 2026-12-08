import Foundation
import AVFoundation

@MainActor
public final class MusicPlaybackSession: NSObject {
    public static let shared = MusicPlaybackSession()

    var player: AVPlayer
    var timeObserverToken: Any?
    var currentItemObservers: [NSKeyValueObservation] = []
    lazy var errorManager = PlayerErrorManager(session: self)

    public var state: PlaybackState = .idle {
        didSet {
            if oldValue != state {
                onStateChanged?(state)
                onPlaybackStateChanged?(state, isPlaying)
            }
        }
    }

    public var isPlaying: Bool = false {
        didSet {
            if oldValue != isPlaying {
                onPlaybackStateChanged?(state, isPlaying)
            }
        }
    }

    public var duration: Double = 0.0
    public var currentTime: Double = 0.0
    public var bufferedTime: Double = 0.0

    public var volume: Double = 1.0 {
        didSet {
            let clamped = volume.isFinite ? max(0.0, min(1.0, volume)) : 1.0
            if volume != clamped { volume = clamped }
            player.volume = Float(clamped)
        }
    }

    public var playbackSpeed: Double = 1.0 {
        didSet {
            let clamped = playbackSpeed.isFinite ? max(0.25, min(3.0, playbackSpeed)) : 1.0
            if playbackSpeed != clamped { playbackSpeed = clamped }
            if isPlaying {
                player.rate = Float(clamped)
            }
        }
    }

    public var muted: Bool = false {
        didSet {
            player.isMuted = muted
        }
    }

    public var repeatMode: RepeatMode = .off
    public var queue: [TrackMetadata] = []
    public var originalQueue: [TrackMetadata] = []
    public var isShuffled: Bool = false
    public var currentIndex: Int32 = -1

    public var config: PlaybackConfig {
        get { MusicConfigStore.shared.config }
        set {
            let old = MusicConfigStore.shared.config
            MusicConfigStore.shared.config = newValue
            if old.audioNormalization != newValue.audioNormalization || old.skipSilence != newValue.skipSilence {
                refreshCurrentAudioNormalization()
            }
            if old.pauseOnMute && !newValue.pauseOnMute {
                clearDeviceMuteResume()
            }
        }
    }

    // Sleep timer state
    var sleepTimer: Timer?
    var sleepTimerEndTime: Date?
    public var sleepTimerPauseAtTrackEnd: Bool = false

    public var isSleepTimerActive: Bool {
        return sleepTimer != nil || sleepTimerPauseAtTrackEnd
    }

    public var sleepTimerRemainingSeconds: Int64 {
        guard let end = sleepTimerEndTime else { return 0 }
        let diff = end.timeIntervalSinceNow
        return diff > 0 ? Int64(ceil(diff)) : 0
    }

    // Callbacks
    public var onStateChanged: ((PlaybackState) -> Void)?
    public var onPlaybackStateChanged: ((PlaybackState, Bool) -> Void)?
    public var onTrackChanged: ((TrackMetadata?, Double, Double) -> Void)?
    public var onPlaybackError: ((Double, String, Double, String?) -> Void)?
    public var onQueueChanged: ((Double, Double) -> Void)?
    public var onDeviceVolumeChanged: ((Bool, Double) -> Void)?
    public var onAudioFocusChanged: ((String) -> Void)?
    public var onSleepTimerEnded: (() -> Void)?
    public var onProgressChanged: ((Double, Double, Double) -> Void)?
    public var onEnded: (() -> Void)?

    var resolutionGeneration: UInt64 = 0
    var resourceLoader: AudioURLSessionResourceLoader?
    var currentStreamInfo: MusicResolvedTrackStream?
    var silenceSkipAudioTap: SilenceSkipAudioTap?
    var audioEffectsGeneration: UInt64 = 0
    var pendingRetryPosition: Double?
    var volumeObservation: NSKeyValueObservation?
    var wasPlayingBeforeInterruption = false
    var wasPlayingBeforeDeviceMute = false
    var isPausedByDeviceMute = false

    override private init() {
        self.player = AVPlayer()
        super.init()
        self.player.automaticallyWaitsToMinimizeStalling = true
        setupAudioSession()
        setupRemoteCommands()
        setupNotifications()
        setupTimeObserver()
    }
}
