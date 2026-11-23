package dev.nexa.music

import android.content.Context
import java.io.IOException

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

object MusicPlayerBridge {
    @Volatile
    var customResolver: MusicStreamResolver? = null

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

        // Check if dev.nexa.youtube.YoutubeExtractor is on classpath
        val extractorClass = runCatching {
            Class.forName("dev.nexa.youtube.YoutubeExtractor")
        }.getOrNull()

        if (extractorClass != null) {
            return resolveViaYoutubeExtractor(context, trackId, isMetered)
        }

        throw IOException(
            "Track URL is missing. Provide track.url or install dev.nexa.youtube-downloader to resolve '$trackId' by ID."
        )
    }

    private fun resolveViaYoutubeExtractor(context: Context, trackId: String, isMetered: Boolean): MusicResolvedStream {
        val extractorClass = Class.forName("dev.nexa.youtube.YoutubeExtractor")

        runCatching {
            extractorClass.getMethod("configure", Context::class.java).invoke(null, context)
        }

        val qualityClass = Class.forName("dev.nexa.youtube.AudioQuality")
        val autoQuality = qualityClass.getField("AUTO").get(null)

        val extractMethod = extractorClass.getMethod(
            "extract",
            String::class.java,
            String::class.java,
            qualityClass,
            Class.forName("dev.nexa.youtube.VideoQuality"),
            Boolean::class.javaPrimitiveType,
            String::class.java,
            String::class.java,
            Boolean::class.javaPrimitiveType,
            Boolean::class.javaPrimitiveType,
            String::class.java,
        )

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

        val audioStream = playbackData.javaClass.getMethod("getAudioStream").invoke(playbackData)
            ?: throw IOException("No audio stream for $trackId")
        val streamUrl = audioStream.javaClass.getMethod("getStreamUrl").invoke(audioStream) as String
        val isHls = audioStream.javaClass.getMethod("isHls").invoke(audioStream) as Boolean
        val isSabr = audioStream.javaClass.getMethod("isSabr").invoke(audioStream) as Boolean
        @Suppress("UNCHECKED_CAST")
        val headers = (audioStream.javaClass.getMethod("getRequestHeaders").invoke(audioStream) as? Map<String, String>) ?: emptyMap()
        val rangeChunkSizeBytes = audioStream.javaClass.getMethod("getRangeChunkSizeBytes").invoke(audioStream) as Long

        val format = audioStream.javaClass.getMethod("getFormat").invoke(audioStream)
        val loudnessDb = format?.let { it.javaClass.getMethod("getLoudnessDb").invoke(it) as? Double }
        val itag = (format?.let { it.javaClass.getMethod("getItag").invoke(it) as? Int }) ?: 0

        val expiresInSec = playbackData.javaClass.getMethod("getStreamExpiresInSeconds").invoke(playbackData) as Long
        val clientName = playbackData.javaClass.getMethod("getClientName").invoke(playbackData) as String

        val videoDetails = playbackData.javaClass.getMethod("getVideoDetails").invoke(playbackData)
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
            val extractorClass = Class.forName("dev.nexa.youtube.YoutubeExtractor")
            extractorClass.getMethod(
                "recordPlaybackFailure",
                String::class.java,
                String::class.java,
                String::class.java,
                String::class.java,
            ).invoke(null, trackId, clientName, youtubeCookie, youtubeVisitorData)
        }
    }

    fun clearCachedPlayback(trackId: String? = null) {
        runCatching {
            val extractorClass = Class.forName("dev.nexa.youtube.YoutubeExtractor")
            if (trackId != null) {
                extractorClass.getMethod("clearCachedPlayback", String::class.java).invoke(null, trackId)
            } else {
                extractorClass.getMethod("clearCachedPlayback").invoke(null)
            }
        }
    }
}
