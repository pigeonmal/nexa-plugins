import Foundation

@MainActor
final class PlayerErrorManager {
    private weak var session: MusicPlaybackSession?
    private var retryTask: Task<Void, Never>?
    private var errorCount = 0
    private var consecutivePlaybackErrors = 0
    private var waitingForNetworkConnection = false

    init(session: MusicPlaybackSession) {
        self.session = session
    }

    func handle(_ error: Error) {
        guard !waitingForNetworkConnection else { return }
        guard let session, let track = session.getCurrentTrack() else { return }
        errorCount += 1
        let nextId = session.hasNextMediaItem() ? session.queue[Int(session.currentIndex + 1)].id : nil
        session.reportPlaybackError(
            code: ErrorsHelper.playbackErrorCode(error),
            message: error.localizedDescription,
            errorCount: Double(errorCount),
            nextTrackId: nextId
        )

        if ErrorsHelper.shouldInvalidateResolvedStream(error) {
            MusicPlayerBridge.shared.reportPlaybackFailure(trackId: track.id, clientName: session.currentStreamInfo?.clientName)
        }

        if Double(errorCount) <= session.config.maxRetry {
            scheduleRetry(trackId: track.id, position: session.currentTime, autoplay: session.isPlaying, error: error)
        } else {
            checkForSkip()
        }
    }

    func resetRetry() {
        errorCount = 0
        consecutivePlaybackErrors = 0
        waitingForNetworkConnection = false
        retryTask?.cancel()
        retryTask = nil
    }

    private func scheduleRetry(trackId: String, position: Double, autoplay: Bool, error: Error) {
        guard let session else { return }
        retryTask?.cancel()
        let config = session.config
        let waitForNetwork = ErrorsHelper.isNetworkRelated(error) || !NetworkConnectivityObserver.shared.isConnected
        waitingForNetworkConnection = waitForNetwork
        retryTask = Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            if waitForNetwork {
                await NetworkConnectivityObserver.shared.waitUntilConnected()
                guard !Task.isCancelled else { return }
                self.waitingForNetworkConnection = false
            } else {
                let delay = config.retryDelayMs.isFinite ? min(60_000, max(100, config.retryDelayMs)) : 1_000
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000))
                guard !Task.isCancelled else { return }
            }
            session.retryCurrentTrack(trackId: trackId, position: position, autoplay: autoplay)
        }
    }

    private func checkForSkip() {
        guard let session else { return }
        if session.config.autoSkipOnUnresolvableError,
           Double(consecutivePlaybackErrors) < session.config.maxPlaybackConsecutiveSkipError,
           session.hasNextMediaItem() {
            consecutivePlaybackErrors += 1
            session.skipToNext()
        } else {
            consecutivePlaybackErrors = 0
            session.pause()
        }
    }

}
