package dev.nexa.music.store

import dev.nexa.music.PlaybackConfig

object MusicConfigStore {
    @Volatile
    private var config = PlaybackConfig(
        skipSilence = false,
        audioNormalization = true,
        autoLoadMore = true,
        autoSkipOnUnresolvableError = false,
        maxPlaybackConsecutiveSkipError = 2.0,
        maxRetry = 2.0,
        retryDelayMs = 1000.0,
        pauseOnMute = true,
        persistQueue = false,
    )

    fun get(): PlaybackConfig = config

    fun set(next: PlaybackConfig) {
        config = next
    }
}
