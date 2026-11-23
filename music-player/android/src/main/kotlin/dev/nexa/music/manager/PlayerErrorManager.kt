package dev.nexa.music.manager

import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.common.util.UnstableApi
import dev.nexa.music.MusicEngine
import dev.nexa.music.PlaybackConfig
import dev.nexa.music.events.PlayerEventEmitter
import dev.nexa.music.store.MusicConfigStore
import dev.nexa.music.utils.isAudioRendererError
import dev.nexa.music.utils.isExpiredUrlError
import dev.nexa.music.utils.isIORelatedError
import dev.nexa.music.utils.isNetworkRelatedError
import dev.nexa.music.utils.isRangeDataSourceError
import dev.nexa.music.utils.isRangeNotSatisfiableError
import dev.nexa.music.utils.isTruncatedSourceError
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@UnstableApi
class PlayerErrorManager(private val engine: MusicEngine) {
    var waitingForNetworkConnection = false
    private var retryJob: Job? = null
    private var errorCount = 0
    private var consecutivePlaybackErr = 0

    fun triggerRetry() {
        waitingForNetworkConnection = false
        val player = engine.player
        val item = player.currentMediaItem
        if (item != null) {
            player.prepare()
        }
    }

    fun resetRetry() {
        errorCount = 0
        consecutivePlaybackErr = 0
        waitingForNetworkConnection = false
        retryJob?.cancel()
        retryJob = null
    }

    fun handleError(error: PlaybackException) {
        val p = engine.player
        val mediaId = p.currentMediaItem?.mediaId
        val errorCode = error.errorCode
        val message = error.message ?: "Unknown error"
        errorCount += 1
        PlayerEventEmitter.onError(errorCode.toDouble(), message, errorCount.toDouble(), mediaId)

        val isParserError = errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED ||
            errorCode == PlaybackException.ERROR_CODE_PARSING_MANIFEST_MALFORMED
        val isTruncatedSource = isTruncatedSourceError(error)
        val isRangeDataSource = isRangeDataSourceError(error)
        val shouldInvalidateClient = isRangeNotSatisfiableError(error) ||
            isExpiredUrlError(error) ||
            isRangeDataSource ||
            isParserError ||
            isTruncatedSource

        if (mediaId != null && shouldInvalidateClient) {
            engine.dataSourceManager.clearCacheForTrack(mediaId, markClientFailure = true)
        }

        val config = MusicConfigStore.get()
        if (errorCount > config.maxRetry.toInt()) {
            checkForSkip(config)
            return
        }

        val isRangeNotSatisfiable = isRangeNotSatisfiableError(error)
        if (isAudioRendererError(error) || isRangeNotSatisfiable || isExpiredUrlError(error) ||
            isRangeDataSource || isIORelatedError(error) || isParserError || isTruncatedSource
        ) {
            handleGenericError(config, mediaId, if (isRangeNotSatisfiable) 0L else null)
            return
        }

        if (!engine.isNetworkConnected || isNetworkRelatedError(error)) {
            handleNetworkError()
            return
        }
        checkForSkip(config)
    }

    private fun handleGenericError(config: PlaybackConfig, mediaId: String?, forcePosition: Long?) {
        if (mediaId == null) {
            checkForSkip(config)
            return
        }
        val wasPlaying = engine.player.playWhenReady
        retryJob?.cancel()
        retryJob = engine.scope.launch {
            try {
                val player = engine.player
                player.pause()
                delay(config.retryDelayMs.toLong().coerceAtLeast(100L))
                if (!MusicEngine.isRunning) return@launch
                val currentMediaItemID = player.currentMediaItem?.mediaId
                if (currentMediaItemID == mediaId && errorCount != 0) {
                    val currentPosition = forcePosition ?: player.currentPosition
                    player.seekTo(player.currentMediaItemIndex, currentPosition)
                    player.playWhenReady = wasPlaying
                    player.prepare()
                }
            } catch (_: Exception) {
                checkForSkip(config)
            }
        }
    }

    private fun handleNetworkError() {
        if (waitingForNetworkConnection) return
        waitingForNetworkConnection = true
    }

    private fun checkForSkip(config: PlaybackConfig = MusicConfigStore.get()) {
        if (config.autoSkipOnUnresolvableError) {
            val player = engine.player
            val nextWindowIndex = player.nextMediaItemIndex
            val currentItemIndex = player.currentMediaItemIndex
            if (consecutivePlaybackErr < config.maxPlaybackConsecutiveSkipError.toInt() &&
                nextWindowIndex != C.INDEX_UNSET && nextWindowIndex != currentItemIndex
            ) {
                consecutivePlaybackErr += 1
                player.seekTo(nextWindowIndex, C.TIME_UNSET)
                player.prepare()
            } else {
                consecutivePlaybackErr = 0
                player.pause()
            }
        }
    }
}
