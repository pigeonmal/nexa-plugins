import Foundation
import AVFoundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
#endif
import CommonCrypto

@MainActor
public final class MusicPlaybackSession: NSObject {
    public static let shared = MusicPlaybackSession()

    private var player: AVPlayer
    private var timeObserverToken: Any?
    private var currentItemObservers: [NSKeyValueObservation] = []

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
            player.volume = Float(max(0.0, min(1.0, volume)))
        }
    }

    public var playbackSpeed: Double = 1.0 {
        didSet {
            if isPlaying {
                player.rate = Float(playbackSpeed)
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

    public var config: PlaybackConfig = PlaybackConfig(
        skipSilence: false,
        audioNormalization: true,
        autoLoadMore: true,
        autoSkipOnUnresolvableError: true,
        maxPlaybackConsecutiveSkipError: 3.0,
        maxRetry: 3.0,
        retryDelayMs: 1000.0,
        pauseOnMute: true,
        persistQueue: true
    )

    // Sleep timer state
    private var sleepTimer: Timer?
    private var sleepTimerEndTime: Date?
    public var sleepTimerPauseAtTrackEnd: Bool = false

    public var isSleepTimerActive: Bool {
        return sleepTimer != nil || sleepTimerPauseAtTrackEnd
    }

    public var sleepTimerRemainingSeconds: Int64 {
        guard let end = sleepTimerEndTime else { return 0 }
        let diff = end.timeIntervalSinceNow
        return diff > 0 ? Int64(diff) : 0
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

    private var consecutiveErrors: Double = 0
    private var resourceLoader: AudioURLSessionResourceLoader?
    private var volumeObservation: NSKeyValueObservation?
    private let artworkCache = NSCache<NSURL, UIImage>()

    override private init() {
        self.player = AVPlayer()
        super.init()
        self.player.automaticallyWaitsToMinimizeStalling = true
        setupAudioSession()
        setupRemoteCommands()
        setupNotifications()
        setupTimeObserver()
    }

    private func setupAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setActive(true)
        } catch {
            // Audio session configuration warning
        }

        // Monitor volume changes
        volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] session, _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let vol = Double(session.outputVolume)
                self.onDeviceVolumeChanged?(vol <= 0.001, vol)
            }
        }
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleItemDidPlayToEnd(_:)),
            name: .AVPlayerItemDidPlayToEndTime,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleItemFailedToPlayToEnd(_:)),
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: nil
        )
    }

    @objc private func handleAudioInterruption(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }

        switch type {
        case .began:
            onAudioFocusChanged?("LOSS_TRANSIENT")
            pause()
        case .ended:
            if let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt {
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                if options.contains(.shouldResume) {
                    onAudioFocusChanged?("GAIN")
                    play()
                } else {
                    onAudioFocusChanged?("LOSS")
                }
            }
        @unknown default:
            break
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else {
            return
        }

        if reason == .oldDeviceUnavailable {
            // Headphones unplugged
            if config.pauseOnMute {
                pause()
            }
            onAudioFocusChanged?("LOSS_TRANSIENT")
        }
    }

    @objc private func handleItemDidPlayToEnd(_ notification: Notification) {
        if sleepTimerPauseAtTrackEnd {
            sleepTimerPauseAtTrackEnd = false
            pause()
            onSleepTimerEnded?()
            return
        }

        switch repeatMode {
        case .one:
            seek(0)
            play()
        case .all:
            if hasNextMediaItem() {
                skipToNext()
            } else if !queue.isEmpty {
                skipToTrack(0)
            } else {
                state = .ended
                isPlaying = false
                onEnded?()
            }
        case .off:
            if hasNextMediaItem() {
                skipToNext()
            } else {
                state = .ended
                isPlaying = false
                onEnded?()
            }
        }
    }

    @objc private func handleItemFailedToPlayToEnd(_ notification: Notification) {
        consecutiveErrors += 1
        let errDesc = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "Playback error"
        let nextId = hasNextMediaItem() ? queue[Int(currentIndex + 1)].id : nil

        onPlaybackError?(consecutiveErrors, errDesc, consecutiveErrors, nextId)

        if config.autoSkipOnUnresolvableError && consecutiveErrors <= config.maxPlaybackConsecutiveSkipError && hasNextMediaItem() {
            skipToNext()
        } else {
            state = .idle
            isPlaying = false
        }
    }

    private func setupTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0.0

                if let currentItem = self.player.currentItem {
                    let d = currentItem.duration.seconds
                    self.duration = d.isFinite ? d : 0.0

                    if let timeRange = currentItem.loadedTimeRanges.first?.timeRangeValue {
                        let buffered = CMTimeGetSeconds(CMTimeAdd(timeRange.start, timeRange.duration))
                        self.bufferedTime = buffered.isFinite ? buffered : 0.0
                    }
                }

                self.onProgressChanged?(self.currentTime, self.bufferedTime, self.duration)
            }
        }
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if self.isPlaying { self.pause() } else { self.play() }
            }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skipToNext() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skipToPrevious() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(posEvent.positionTime) }
            return .success
        }
    }

    // MARK: - Playback Control

    public func prepare(_ urlString: String) async throws(MusicPlayerError) {
        guard let url = URL(string: urlString) else {
            throw MusicPlayerError.invalidUrl
        }

        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30.0
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        observeItem(item)
        player.replaceCurrentItem(with: item)
        state = .buffering
    }

    public func play() {
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        if playbackSpeed != 1.0 {
            player.rate = Float(playbackSpeed)
        }
        isPlaying = true
        if state == .ready || state == .buffering {
            onPlaybackStateChanged?(state, isPlaying)
        }
        updateNowPlayingInfo()
    }

    public func pause() {
        player.pause()
        isPlaying = false
        onPlaybackStateChanged?(state, isPlaying)
        updateNowPlayingProgress()
    }

    public func seek(_ positionSeconds: Double) {
        let time = CMTime(seconds: positionSeconds, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = positionSeconds
        updateNowPlayingProgress()
    }

    public func seekTo(_ positionMs: Double, _ autoPlay: Bool) {
        seek(positionMs / 1000.0)
        if autoPlay {
            play()
        }
    }

    public func hasNextMediaItem() -> Bool {
        return currentIndex + 1 < queue.count
    }

    public func hasPreviousMediaItem() -> Bool {
        return currentIndex > 0
    }

    public func skipToNext() {
        if hasNextMediaItem() {
            skipToTrack(currentIndex + 1)
        } else if repeatMode == .all && !queue.isEmpty {
            skipToTrack(0)
        }
    }

    public func skipToPrevious() {
        if currentTime > 3.0 {
            seek(0)
        } else if hasPreviousMediaItem() {
            skipToTrack(currentIndex - 1)
        } else if repeatMode == .all && !queue.isEmpty {
            skipToTrack(Int32(queue.count - 1))
        } else {
            seek(0)
        }
    }

    public func skipToTrack(_ index: Int32) {
        guard index >= 0 && index < queue.count else { return }
        currentIndex = index
        let track = queue[Int(index)]
        loadAndPlayTrack(track)
        onTrackChanged?(track, Double(currentIndex), Double(queue.count))
        onQueueChanged?(Double(currentIndex), Double(queue.count))
    }

    private func loadAndPlayTrack(_ track: TrackMetadata) {
        consecutiveErrors = 0
        state = .buffering

        // Check if track is downloaded locally
        if let localPath = MusicDownloader.shared.getDownloadedTrackPath(track.id) {
            let localUrl = URL(fileURLWithPath: localPath)
            playItemWithUrl(localUrl, track: track)
            return
        }

        // Check if track has direct URL
        if let urlStr = track.url, let url = URL(string: urlStr), !urlStr.isEmpty {
            playItemWithUrl(url, track: track)
            return
        }

        // Dynamic track resolution (via optional bridge/resolver)
        Task {
            do {
                let streamInfo = try await MusicPlayerBridge.shared.resolve(trackId: track.id)
                guard let url = URL(string: streamInfo.streamURL) else {
                    throw MusicPlayerError.invalidUrl
                }
                self.playItemWithUrl(url, track: track)
            } catch {
                self.consecutiveErrors += 1
                let nextId = self.hasNextMediaItem() ? self.queue[Int(self.currentIndex + 1)].id : nil
                self.onPlaybackError?(self.consecutiveErrors, "Unable to resolve stream for track \(track.id): \(error.localizedDescription)", self.consecutiveErrors, nextId)
                if self.config.autoSkipOnUnresolvableError && self.hasNextMediaItem() {
                    self.skipToNext()
                }
            }
        }
    }

    private func playItemWithUrl(_ url: URL, track: TrackMetadata) {
        let asset: AVURLAsset
        if url.isFileURL {
            asset = AVURLAsset(url: url)
        } else {
            // Support custom chunked streaming if needed
            asset = AVURLAsset(url: url)
        }

        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30.0
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false

        // Audio normalization if configured
        if config.audioNormalization, let loudnessDb = track.extra?.loudnessDb {
            applyLoudnessNormalization(item: item, loudnessDb: loudnessDb)
        }

        observeItem(item)
        player.replaceCurrentItem(with: item)

        if isPlaying || state != .idle {
            play()
        }

        updateNowPlayingInfo()
    }

    private func applyLoudnessNormalization(item: AVPlayerItem, loudnessDb: Double) {
        // Target is -14.0 LUFS
        let targetLufs = -14.0
        let gainDb = targetLufs - loudnessDb
        let linearGain = Float(pow(10.0, gainDb / 20.0))
        let clampedGain = max(0.1, min(2.0, linearGain))

        let params = AVMutableAudioMixInputParameters()
        params.setVolume(clampedGain, at: .zero)
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = [params]
        item.audioMix = audioMix
    }

    private func observeItem(_ item: AVPlayerItem) {
        currentItemObservers.removeAll()

        let statusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                switch item.status {
                case .readyToPlay:
                    self.state = .ready
                    let d = item.duration.seconds
                    self.duration = d.isFinite ? d : 0.0
                    self.updateNowPlayingInfo()
                case .failed:
                    self.state = .idle
                    let err = item.error?.localizedDescription ?? "Playback failed"
                    self.onPlaybackError?(1.0, err, self.consecutiveErrors, nil)
                default:
                    break
                }
            }
        }
        currentItemObservers.append(statusObs)
    }

    // MARK: - Queue Management

    public func setQueue(_ tracks: [TrackMetadata], _ playWhenReady: Bool, _ startIndex: Int32) {
        self.queue = tracks
        self.originalQueue = tracks
        self.isShuffled = false
        let safeIndex = max(0, min(startIndex, Int32(tracks.count - 1)))
        self.currentIndex = safeIndex

        onQueueChanged?(Double(currentIndex), Double(queue.count))

        if !tracks.isEmpty {
            let track = tracks[Int(safeIndex)]
            onTrackChanged?(track, Double(currentIndex), Double(queue.count))
            if playWhenReady {
                self.isPlaying = true
            }
            loadAndPlayTrack(track)
        } else {
            clearQueueAndStop()
        }
    }

    public func setQueueWithShuffle(_ tracks: [TrackMetadata], _ playWhenReady: Bool) {
        self.originalQueue = tracks
        self.queue = tracks.shuffled()
        self.isShuffled = true
        self.currentIndex = 0

        onQueueChanged?(0, Double(queue.count))

        if !queue.isEmpty {
            let track = queue[0]
            onTrackChanged?(track, 0, Double(queue.count))
            if playWhenReady {
                self.isPlaying = true
            }
            loadAndPlayTrack(track)
        }
    }

    public func addTrack(_ track: TrackMetadata) {
        queue.append(track)
        originalQueue.append(track)
        onQueueChanged?(Double(currentIndex), Double(queue.count))
    }

    public func addTracks(_ tracks: [TrackMetadata]) {
        queue.append(contentsOf: tracks)
        originalQueue.append(contentsOf: tracks)
        onQueueChanged?(Double(currentIndex), Double(queue.count))
    }

    public func removeTrack(_ index: Int32) {
        guard index >= 0 && index < queue.count else { return }
        queue.remove(at: Int(index))
        if currentIndex >= queue.count {
            currentIndex = Int32(queue.count - 1)
        }
        onQueueChanged?(Double(currentIndex), Double(queue.count))
    }

    public func moveTrack(_ fromIndex: Int32, _ toIndex: Int32) {
        guard fromIndex >= 0 && fromIndex < queue.count,
              toIndex >= 0 && toIndex < queue.count else { return }
        let track = queue.remove(at: Int(fromIndex))
        queue.insert(track, at: Int(toIndex))
        if currentIndex == fromIndex {
            currentIndex = toIndex
        }
        onQueueChanged?(Double(currentIndex), Double(queue.count))
    }

    public func clearQueueAndStop() {
        queue.removeAll()
        originalQueue.removeAll()
        currentIndex = -1
        player.replaceCurrentItem(with: nil)
        state = .idle
        isPlaying = false
        currentTime = 0
        duration = 0
        bufferedTime = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        onTrackChanged?(nil, -1, 0)
        onQueueChanged?(-1, 0)
    }

    public func safeClearQueue() {
        if currentIndex >= 0 && currentIndex < queue.count {
            let current = queue[Int(currentIndex)]
            queue = [current]
            originalQueue = [current]
            currentIndex = 0
            onQueueChanged?(0, 1)
        } else {
            clearQueueAndStop()
        }
    }

    public func shuffleQueue() {
        guard !queue.isEmpty else { return }
        if isShuffled {
            // Restore original order
            let currentTrack = getCurrentTrack()
            queue = originalQueue
            isShuffled = false
            if let current = currentTrack, let idx = queue.firstIndex(where: { $0.id == current.id }) {
                currentIndex = Int32(idx)
            }
        } else {
            let currentTrack = getCurrentTrack()
            var remaining = queue
            if let current = currentTrack, let idx = remaining.firstIndex(where: { $0.id == current.id }) {
                remaining.remove(at: idx)
                queue = [current] + remaining.shuffled()
                currentIndex = 0
            } else {
                queue = queue.shuffled()
                currentIndex = 0
            }
            isShuffled = true
        }
        onQueueChanged?(Double(currentIndex), Double(queue.count))
    }

    public func addNextTrack(_ track: TrackMetadata) {
        let insertIndex = Int(currentIndex + 1)
        if insertIndex >= 0 && insertIndex <= queue.count {
            queue.insert(track, at: insertIndex)
            originalQueue.append(track)
            onQueueChanged?(Double(currentIndex), Double(queue.count))
        } else {
            addTrack(track)
        }
    }

    public func addNextTracks(_ tracks: [TrackMetadata]) {
        let insertIndex = Int(currentIndex + 1)
        if insertIndex >= 0 && insertIndex <= queue.count {
            queue.insert(contentsOf: tracks, at: insertIndex)
            originalQueue.append(contentsOf: tracks)
            onQueueChanged?(Double(currentIndex), Double(queue.count))
        } else {
            addTracks(tracks)
        }
    }

    public func getCurrentTrack() -> TrackMetadata? {
        guard currentIndex >= 0 && currentIndex < queue.count else { return nil }
        return queue[Int(currentIndex)]
    }

    public func getQueueState() -> QueueState {
        return QueueState(tracks: queue, currentIndex: currentIndex, repeatMode: repeatMode)
    }

    // MARK: - Sleep Timer

    public func startSleepTimer(_ minutes: Double) {
        clearSleepTimer()
        let seconds = minutes * 60.0
        sleepTimerEndTime = Date().addingTimeInterval(seconds)
        sleepTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.pause()
                self.clearSleepTimer()
                self.onSleepTimerEnded?()
            }
        }
    }

    public func startSleepTimerAtTrackEnd() {
        clearSleepTimer()
        sleepTimerPauseAtTrackEnd = true
    }

    public func clearSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerEndTime = nil
        sleepTimerPauseAtTrackEnd = false
    }

    public func getSleepTimerStatus() -> SleepTimerStatus {
        let triggerTime = sleepTimerEndTime?.timeIntervalSince1970 ?? 0.0
        return SleepTimerStatus(
            isActive: isSleepTimerActive,
            triggerTime: triggerTime,
            pauseWhenSongEnd: sleepTimerPauseAtTrackEnd
        )
    }

    // MARK: - Now Playing Info

    public func updateNowPlayingInfo() {
        guard let track = getCurrentTrack() else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artistsString,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? playbackSpeed : 0.0
        ]

        if let album = track.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        // Load artwork asynchronously with caching
        if let artUrl = URL(string: track.artworkUri), !track.artworkUri.isEmpty {
            if let cachedImage = artworkCache.object(forKey: artUrl as NSURL) {
                var currentInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                let artwork = MPMediaItemArtwork(boundsSize: cachedImage.size) { _ in cachedImage }
                currentInfo[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = currentInfo
            } else {
                Task {
                    if let (data, _) = try? await NexaNetwork.sharedURLSession.data(from: artUrl),
                       let image = UIImage(data: data) {
                        self.artworkCache.setObject(image, forKey: artUrl as NSURL)
                        var currentInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                        currentInfo[MPMediaItemPropertyArtwork] = artwork
                        MPNowPlayingInfoCenter.default().nowPlayingInfo = currentInfo
                    }
                }
            }
        }
    }

    private func updateNowPlayingProgress() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? playbackSpeed : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    public func updateMetadata(_ title: String, _ artist: String?, _ album: String?) {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPMediaItemPropertyTitle] = title
        if let a = artist { info[MPMediaItemPropertyArtist] = a }
        if let alb = album { info[MPMediaItemPropertyAlbumTitle] = alb }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - SHA1 Utility

    public func sha1(_ input: String) -> String {
        let data = Data(input.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes {
            _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func dispose() {
        clearSleepTimer()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        currentItemObservers.removeAll()
        volumeObservation?.invalidate()
        NotificationCenter.default.removeObserver(self)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
