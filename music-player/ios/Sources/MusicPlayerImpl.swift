import Foundation
import AVFoundation

@MainActor
public final class MusicPlayerImpl: MusicPlayerSpec {
    private let session = MusicPlaybackSession.shared

    public init() {
        bindEvents()
    }

    private func bindEvents() {
        session.onStateChanged = { [weak self] state in
            self?.onStateChanged?(state)
        }
        session.onPlaybackStateChanged = { [weak self] state, isPlaying in
            self?.onPlaybackStateChanged?(state, isPlaying)
        }
        session.onTrackChanged = { [weak self] track, index, total in
            self?.onTrackChanged?(track, index, total)
        }
        session.onPlaybackError = { [weak self] code, msg, consec, nextId in
            self?.onPlaybackError?(code, msg, consec, nextId)
        }
        session.onQueueChanged = { [weak self] index, total in
            self?.onQueueChanged?(index, total)
        }
        session.onDeviceVolumeChanged = { [weak self] muted, vol in
            self?.onDeviceVolumeChanged?(muted, vol)
        }
        session.onAudioFocusChanged = { [weak self] focus in
            self?.onAudioFocusChanged?(focus)
        }
        session.onSleepTimerEnded = { [weak self] in
            self?.onSleepTimerEnded?()
        }
        session.onProgressChanged = { [weak self] pos, dur, buf in
            self?.onProgressChanged?(pos, dur, buf)
        }
        session.onEnded = { [weak self] in
            self?.onEnded?()
        }
    }

    // MARK: - Properties

    public var state: PlaybackState {
        session.state
    }

    public var isPlaying: Bool {
        session.isPlaying
    }

    public var duration: Double {
        session.duration
    }

    public var currentTime: Double {
        session.currentTime
    }

    public var isSleepTimerActive: Bool {
        session.isSleepTimerActive
    }

    public var sleepTimerRemainingSeconds: Int64 {
        session.sleepTimerRemainingSeconds
    }

    public var sleepTimerPauseAtTrackEnd: Bool {
        session.sleepTimerPauseAtTrackEnd
    }

    public var volume: Double {
        get { session.volume }
        set { session.volume = newValue }
    }

    public var playbackSpeed: Double {
        get { session.playbackSpeed }
        set { session.playbackSpeed = newValue }
    }

    public var muted: Bool {
        get { session.muted }
        set { session.muted = newValue }
    }

    public var repeatMode: RepeatMode {
        get { session.repeatMode }
        set { session.repeatMode = newValue }
    }

    // MARK: - Playback Methods

    public func prepare(_ url: String) async throws(MusicPlayerError) {
        try await session.prepare(url)
    }

    public func play() {
        session.play()
    }

    public func pause() {
        session.pause()
    }

    public func seek(_ positionSeconds: Double) {
        session.seek(positionSeconds)
    }

    public func seekTo(_ positionMs: Double, _ autoPlay: Bool) {
        session.seekTo(positionMs, autoPlay)
    }

    public func hasNextMediaItem() -> Bool {
        session.hasNextMediaItem()
    }

    public func hasPreviousMediaItem() -> Bool {
        session.hasPreviousMediaItem()
    }

    public func skipToNext() {
        session.skipToNext()
    }

    public func skipToPrevious() {
        session.skipToPrevious()
    }

    public func getPlaybackSpeed() -> Double {
        session.playbackSpeed
    }

    public func setPlaybackSpeed(_ speed: Double) {
        session.playbackSpeed = speed
    }

    public func getPlaybackStatus() -> PlaybackStatus {
        PlaybackStatus(state: session.state, isPlaying: session.isPlaying)
    }

    public func getProgress() -> PlaybackProgress {
        PlaybackProgress(
            position: session.currentTime * 1000.0,
            duration: session.duration * 1000.0,
            buffered: session.bufferedTime * 1000.0
        )
    }

    public func getVolume() -> Double {
        session.volume
    }

    public func setVolume(_ volume: Double) {
        session.volume = volume
    }

    public func getMuted() -> Bool {
        session.muted
    }

    public func setMuted(_ muted: Bool) {
        session.muted = muted
    }

    // MARK: - Queue Methods

    public func setQueue(_ tracks: [TrackMetadata], _ playWhenReady: Bool, _ startIndex: Int32) {
        session.setQueue(tracks, playWhenReady, startIndex)
    }

    public func setQueueWithShuffle(_ tracks: [TrackMetadata], _ playWhenReady: Bool) {
        session.setQueueWithShuffle(tracks, playWhenReady)
    }

    public func addTrack(_ track: TrackMetadata) {
        session.addTrack(track)
    }

    public func addTracks(_ tracks: [TrackMetadata]) {
        session.addTracks(tracks)
    }

    public func removeTrack(_ index: Int32) {
        session.removeTrack(index)
    }

    public func moveTrack(_ fromIndex: Int32, _ toIndex: Int32) {
        session.moveTrack(fromIndex, toIndex)
    }

    public func clearQueueAndStop() {
        session.clearQueueAndStop()
    }

    public func safeClearQueue() {
        session.safeClearQueue()
    }

    public func shuffleQueue() {
        session.shuffleQueue()
    }

    public func addNextTrack(_ track: TrackMetadata) {
        session.addNextTrack(track)
    }

    public func addNextTracks(_ tracks: [TrackMetadata]) {
        session.addNextTracks(tracks)
    }

    public func skipToTrack(_ index: Int32) {
        session.skipToTrack(index)
    }

    public func getRepeatMode() -> RepeatMode {
        session.repeatMode
    }

    public func setRepeatMode(_ mode: RepeatMode) {
        session.repeatMode = mode
    }

    public func getCurrentTrack() -> TrackMetadata? {
        session.getCurrentTrack()
    }

    public func getQueueState() -> QueueState {
        session.getQueueState()
    }

    // MARK: - Configuration

    public func getConfig() -> PlaybackConfig {
        session.config
    }

    public func setConfig(_ config: PlaybackConfig) {
        session.config = config
    }

    public func configure(_ skipSilence: Bool, _ audioNormalization: Bool, _ pauseOnMute: Bool) {
        session.config = PlaybackConfig(
            skipSilence: skipSilence,
            audioNormalization: audioNormalization,
            autoLoadMore: session.config.autoLoadMore,
            autoSkipOnUnresolvableError: session.config.autoSkipOnUnresolvableError,
            maxPlaybackConsecutiveSkipError: session.config.maxPlaybackConsecutiveSkipError,
            maxRetry: session.config.maxRetry,
            retryDelayMs: session.config.retryDelayMs,
            pauseOnMute: pauseOnMute,
            persistQueue: session.config.persistQueue
        )
    }

    public func setYoutubeAuth(_ cookie: String?, _ visitorData: String?) {
        MusicPlayerBridge.shared.setYoutubeAuth(cookie: cookie, visitorData: visitorData)
    }

    // MARK: - Sleep Timer

    public func startSleepTimer(_ minutes: Double) {
        session.startSleepTimer(minutes)
    }

    public func startSleepTimerAtTrackEnd() {
        session.startSleepTimerAtTrackEnd()
    }

    public func clearSleepTimer() {
        session.clearSleepTimer()
    }

    public func getSleepTimerStatus() -> SleepTimerStatus {
        session.getSleepTimerStatus()
    }

    // MARK: - System Audio Controls

    public func openSystemEqualizer() -> Bool {
        // iOS does not expose an external equalizer control panel intent
        return false
    }

    public func getDeviceVolume() -> Double {
        Double(AVAudioSession.sharedInstance().outputVolume) * 100.0
    }

    public func setDeviceVolume(_ volume: Double) {
        // iOS exposes the hardware volume as a read-only value. Keep this method
        // side-effect free instead of changing app playback volume by mistake.
    }

    public func updateMetadata(_ title: String, _ artist: String?, _ album: String?) {
        session.updateMetadata(title, artist, album)
    }

    // MARK: - Downloads

    public func downloadTrack(_ trackId: String) async throws(MusicPlayerError) -> DownloadTaskResult {
        return try await MusicDownloader.shared.downloadTrack(trackId)
    }

    public func cancelDownload(_ trackId: String) {
        MusicDownloader.shared.cancelDownload(trackId)
    }

    public func deleteDownloadedTrack(_ trackId: String) async throws(MusicPlayerError) {
        try MusicDownloader.shared.deleteDownloadedTrack(trackId)
    }

    public func isTrackDownloaded(_ trackId: String) -> Bool {
        return MusicDownloader.shared.isTrackDownloaded(trackId)
    }

    public func getDownloadedTrackPath(_ trackId: String) -> String? {
        return MusicDownloader.shared.getDownloadedTrackPath(trackId)
    }

    public func sha1(_ input: String) -> String {
        return session.sha1(input)
    }

    public func dispose() {
        MusicDownloader.shared.cancelAll()
        session.dispose()
    }

    // MARK: - Events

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
    public var onResolveStream: (@Sendable (String) async -> String?)? {
        get { MusicPlayerBridge.shared.onResolveStream }
        set { MusicPlayerBridge.shared.onResolveStream = newValue }
    }
}
