package dev.nexa.music

import android.content.Context
import java.io.IOException
import java.lang.reflect.Method

data class MusicResolvedStream(
    val url: String,
    val requestHeaders: Map<String, String> = emptyMap(),
    val isHls: Boolean = false,
    val isSabr: Boolean = false,
    val rangeChunkSizeBytes: Long = 0L,
    val loudnessDb: Double? = null,
    val durationSeconds: Double? = null,
    val expireAtElapsedRealtime: Long = 0L,
    val clientName: String = "",
    val itag: Int = 0,
    val sabrUstreamerConfig: String? = null,
)

interface MusicStreamResolver {
    suspend fun resolve(trackId: String): MusicResolvedStream
}

private object ExtractorBridgeHolder {
    val isAvailable: Boolean by lazy {
        runCatching { Class.forName("dev.nexa.youtube.YoutubeExtractor") }.isSuccess
    }

    val extractorClass: Class<*>? by lazy {
        runCatching { Class.forName("dev.nexa.youtube.YoutubeExtractor") }.getOrNull()
    }

    val audioQualityAuto: Any? by lazy {
        runCatching {
            Class.forName("dev.nexa.youtube.AudioQuality").getField("AUTO").get(null)
        }.getOrNull()
    }

    val videoQualityClass: Class<*>? by lazy {
        runCatching { Class.forName("dev.nexa.youtube.VideoQuality") }.getOrNull()
    }

    val configureMethod: Method? by lazy {
        runCatching {
            extractorClass?.getMethod("configure", Context::class.java)
        }.getOrNull()
    }

    val extractMethod: Method? by lazy {
        runCatching {
            val qualityClass = Class.forName("dev.nexa.youtube.AudioQuality")
            val vqClass = checkNotNull(videoQualityClass)
            extractorClass?.getMethod(
                "extract",
                String::class.java,
                String::class.java,
                qualityClass,
                vqClass,
                Boolean::class.javaPrimitiveType,
                String::class.java,
                String::class.java,
                Boolean::class.javaPrimitiveType,
                Boolean::class.javaPrimitiveType,
                String::class.java,
            )
        }.getOrNull()
    }

    val recordPlaybackFailureMethod: Method? by lazy {
        runCatching {
            extractorClass?.getMethod(
                "recordPlaybackFailure",
                String::class.java,
                String::class.java,
                String::class.java,
                String::class.java,
            )
        }.getOrNull()
    }

    val clearCachedPlaybackTrackMethod: Method? by lazy {
        runCatching {
            extractorClass?.getMethod("clearCachedPlayback", String::class.java)
        }.getOrNull()
    }

    val clearCachedPlaybackAllMethod: Method? by lazy {
        runCatching {
            extractorClass?.getMethod("clearCachedPlayback")
        }.getOrNull()
    }
}

object MusicPlayerBridge {
    @Volatile
    var customResolver: MusicStreamResolver? = null

    @Volatile
    var onResolveStream: (suspend (String) -> String?)? = null

    @Volatile
    var youtubeCookie: String? = null
        private set

    @Volatile
    var youtubeVisitorData: String? = null
        private set

    fun setYoutubeAuth(cookie: String?, visitorData: String?) {
        youtubeCookie = cookie
        youtubeVisitorData = visitorData
    }

    suspend fun resolve(context: Context, trackId: String, isMetered: Boolean = false): MusicResolvedStream {
        customResolver?.let { return it.resolve(trackId) }

        onResolveStream?.let { resolver ->
            val streamUrl = resolver(trackId)
            if (!streamUrl.isNullOrBlank()) {
                val isHls = streamUrl.contains(".m3u8") || streamUrl.contains("manifest/hls")
                return MusicResolvedStream(
                    url = streamUrl,
                    isHls = isHls,
                )
            }
        }

        if (ExtractorBridgeHolder.isAvailable) {
            return resolveViaYoutubeExtractor(context, trackId, isMetered)
        }

        throw IOException(
            "Track URL is missing. Provide track.url or install dev.nexa.youtube-downloader to resolve '$trackId' by ID."
        )
    }

    private fun resolveViaYoutubeExtractor(context: Context, trackId: String, isMetered: Boolean): MusicResolvedStream {
        val extractMethod = checkNotNull(ExtractorBridgeHolder.extractMethod) {
            "YoutubeExtractor.extract method not found"
        }
        val autoQuality = checkNotNull(ExtractorBridgeHolder.audioQualityAuto) {
            "AudioQuality.AUTO not found"
        }

        // Configure once
        runCatching {
            ExtractorBridgeHolder.configureMethod?.invoke(null, context)
        }

        val playbackData = extractMethod.invoke(
            null,
            trackId,
            null,
            autoQuality,
            null,
            isMetered,
            youtubeCookie,
            youtubeVisitorData,
            false,
            false,
            null,
        ) ?: throw IOException("Empty playback data for $trackId")

        val pClass = playbackData.javaClass
        val audioStream = pClass.getMethod("getAudioStream").invoke(playbackData)
            ?: throw IOException("No audio stream for $trackId")

        val aClass = audioStream.javaClass
        val streamUrl = aClass.getMethod("getStreamUrl").invoke(audioStream) as String
        val isHls = aClass.getMethod("isHls").invoke(audioStream) as Boolean
        val isSabr = aClass.getMethod("isSabr").invoke(audioStream) as Boolean
        @Suppress("UNCHECKED_CAST")
        val headers = (aClass.getMethod("getRequestHeaders").invoke(audioStream) as? Map<String, String>) ?: emptyMap()
        val rangeChunkSizeBytes = aClass.getMethod("getRangeChunkSizeBytes").invoke(audioStream) as Long

        val format = aClass.getMethod("getFormat").invoke(audioStream)
        val loudnessDb = format?.let { it.javaClass.getMethod("getLoudnessDb").invoke(it) as? Double }
        val itag = (format?.let { it.javaClass.getMethod("getItag").invoke(it) as? Int }) ?: 0

        val expiresInSec = pClass.getMethod("getStreamExpiresInSeconds").invoke(playbackData) as Long
        val clientName = pClass.getMethod("getClientName").invoke(playbackData) as String

        val videoDetails = pClass.getMethod("getVideoDetails").invoke(playbackData)
        val lengthSecondsStr = videoDetails?.let { it.javaClass.getMethod("getLengthSeconds").invoke(it) as? String }
        val durationSeconds = lengthSecondsStr?.toDoubleOrNull()

        return MusicResolvedStream(
            url = streamUrl,
            requestHeaders = headers,
            isHls = isHls,
            isSabr = isSabr,
            rangeChunkSizeBytes = rangeChunkSizeBytes,
            loudnessDb = loudnessDb,
            durationSeconds = durationSeconds,
            expireAtElapsedRealtime = (System.nanoTime() / 1_000_000L) + expiresInSec * 1000L,
            clientName = clientName,
            itag = itag,
        )
    }

    fun recordPlaybackFailure(trackId: String, clientName: String) {
        runCatching {
            ExtractorBridgeHolder.recordPlaybackFailureMethod?.invoke(
                null,
                trackId,
                clientName,
                youtubeCookie,
                youtubeVisitorData,
            )
        }
    }

    fun clearCachedPlayback(trackId: String? = null) {
        runCatching {
            if (trackId != null) {
                ExtractorBridgeHolder.clearCachedPlaybackTrackMethod?.invoke(null, trackId)
            } else {
                ExtractorBridgeHolder.clearCachedPlaybackAllMethod?.invoke(null)
            }
        }
    }
}
