package dev.nexa.music.utils

import androidx.media3.common.PlaybackException
import androidx.media3.datasource.HttpDataSource
import dev.nexa.music.manager.RangeChunkDataSourceException

fun isAudioRendererError(error: PlaybackException): Boolean {
    return error.errorCode == PlaybackException.ERROR_CODE_AUDIO_TRACK_WRITE_FAILED ||
        error.errorCode == PlaybackException.ERROR_CODE_AUDIO_TRACK_INIT_FAILED ||
        (error.cause as? PlaybackException)?.errorCode == PlaybackException.ERROR_CODE_AUDIO_TRACK_WRITE_FAILED ||
        (error.cause as? PlaybackException)?.errorCode == PlaybackException.ERROR_CODE_AUDIO_TRACK_INIT_FAILED
}

private fun getHttpResponseCode(error: PlaybackException): Int? {
    var cause: Throwable? = error.cause
    while (cause != null) {
        if (cause is HttpDataSource.InvalidResponseCodeException) {
            return cause.responseCode
        }
        cause = cause.cause
    }
    return null
}

fun isExpiredUrlError(error: PlaybackException): Boolean {
    val responseCode = getHttpResponseCode(error)
    return responseCode == 403
}

fun isRangeNotSatisfiableError(error: PlaybackException): Boolean {
    val responseCode = getHttpResponseCode(error)
    return responseCode == 416
}

fun isRangeDataSourceError(error: PlaybackException): Boolean {
    var cause: Throwable? = error
    while (cause != null) {
        if (cause is RangeChunkDataSourceException) return true
        cause = cause.cause
    }
    return false
}

fun isNetworkRelatedError(error: PlaybackException): Boolean {
    return error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED ||
        error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT ||
        error.errorCode == PlaybackException.ERROR_CODE_IO_INVALID_HTTP_CONTENT_TYPE ||
        error.cause is java.net.ConnectException ||
        error.cause is java.net.UnknownHostException ||
        (error.cause as? PlaybackException)?.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED
}

fun isTruncatedSourceError(error: PlaybackException): Boolean {
    var cause: Throwable? = error
    while (cause != null) {
        if (cause is java.io.EOFException) {
            return true
        }
        cause = cause.cause
    }
    return false
}

fun isIORelatedError(error: PlaybackException): Boolean {
    return error.errorCode == PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS ||
        error.errorCode == PlaybackException.ERROR_CODE_IO_FILE_NOT_FOUND ||
        error.errorCode == PlaybackException.ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE
}
