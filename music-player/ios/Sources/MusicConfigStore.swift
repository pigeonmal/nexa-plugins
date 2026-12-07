import Foundation

@MainActor
final class MusicConfigStore {
    static let shared = MusicConfigStore()

    var config = PlaybackConfig(
        skipSilence: false,
        audioNormalization: true,
        autoLoadMore: true,
        autoSkipOnUnresolvableError: false,
        maxPlaybackConsecutiveSkipError: 2.0,
        maxRetry: 2.0,
        retryDelayMs: 1_000.0,
        pauseOnMute: true,
        persistQueue: false
    )

    private init() {}
}
