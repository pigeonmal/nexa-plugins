package dev.nexa.music.manager

import android.util.Log
import androidx.core.net.toUri
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSink
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.cache.Cache
import androidx.media3.datasource.cache.CacheDataSink
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.ContentMetadata
import androidx.media3.datasource.cache.ContentMetadataMutations
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import dev.nexa.music.MusicEngine
import dev.nexa.music.store.YoutubeAuthStore
import dev.nexa.music.utils.FSUtils
import dev.nexa.music.youtube.AudioQuality
import dev.nexa.music.youtube.YoutubeExtractor
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

data class YoutubeUrlCache(
    val url: String,
    val expireAtElapsedRealtime: Long,
    val loudnessDb: Double?,
    val clientName: String,
    val authKey: String,
    val isMetered: Boolean,
    val requestHeaders: Map<String, String> = emptyMap(),
    val rangeChunkSizeBytes: Long = 0L,
    val isHls: Boolean = false,
    val isSabr: Boolean = false,
    val sabrUstreamerConfig: String? = null,
    val itag: Int = 0,
)

@UnstableApi
class DataSourceManager(
    internal val context: MusicEngine,
) {
    companion object {
        private const val MAX_CACHE_BYTES = 256L * 1024 * 1024
        private const val LOUDNESS_CACHE_KEY = ContentMetadata.KEY_CUSTOM_PREFIX + "loudness_db"
        private const val USER_AGENT_WEB =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        private const val TAG = "MusicPlayer"
        private const val PREFETCH_COUNT = 1
        private const val URL_EXPIRY_MARGIN_MS = 15_000L
        private const val DEFAULT_RANGE_CHUNK_SIZE_BYTES = 1L * 1024L * 1024L
    }

    private val songUrlCache = HashMap<String, YoutubeUrlCache>()
    private val inFlightExtractions = ConcurrentHashMap<ResolutionKey, Deferred<YoutubeUrlCache>>()
    private val prefetchMutex = Mutex()
    private val prefetchingTracks = mutableSetOf<String>()

    private val sharedOkHttpClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectionPool(ConnectionPool(10, 5, TimeUnit.MINUTES))
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .build()
    }

    private val playerCache: SimpleCache by lazy {
        val cacheDir = context.cacheDir.resolve("musicplayer").apply {
            if (!exists()) mkdirs()
        }
        val evictor = LeastRecentlyUsedCacheEvictor(MAX_CACHE_BYTES)
        val databaseProvider = StandaloneDatabaseProvider(context)
        SimpleCache(cacheDir, evictor, databaseProvider)
    }

    fun clearCacheForTrack(trackId: String, markClientFailure: Boolean = false) {
        val cached = synchronized(songUrlCache) { songUrlCache.remove(trackId) }
        inFlightExtractions.entries.removeIf { (key, deferred) ->
            if (key.mediaId == trackId) {
                deferred.cancel()
                true
            } else {
                false
            }
        }
        if (markClientFailure && cached != null) {
            val auth = YoutubeAuthStore.get()
            YoutubeExtractor.recordPlaybackFailure(
                videoId = trackId,
                clientName = cached.clientName,
                cookie = auth.cookie,
                visitorData = auth.visitorData,
            )
        } else {
            YoutubeExtractor.clearCachedPlayback(trackId)
        }
        runCatching { playerCache.removeResource(trackId) }
    }

    fun clearResolvedCache() {
        synchronized(songUrlCache) {
            songUrlCache.clear()
        }
        inFlightExtractions.values.forEach { it.cancel() }
        inFlightExtractions.clear()
        YoutubeExtractor.clearCachedPlayback()
    }

    fun prefetch(trackIds: List<String>) {
        trackIds
            .asSequence()
            .map(String::trim)
            .filter { it.isNotEmpty() }
            .distinct()
            .filter { mediaId ->
                val isLocal = FSUtils.localMusic(mediaId).exists()
                !isLocal
            }
            .filter { mediaId ->
                val alreadyResolved = getValidCachedUrl(mediaId) != null
                !alreadyResolved
            }
            .take(PREFETCH_COUNT)
            .forEach { mediaId ->
                val shouldPrefetch = synchronized(prefetchingTracks) {
                    prefetchingTracks.add(mediaId)
                }
                if (!shouldPrefetch) return@forEach

                context.scope.launch(Dispatchers.IO) {
                    try {
                        prefetchMutex.withLock {
                            resolveYoutubeUrlInternal(mediaId, setupAudioEffects = false)
                        }
                    } catch (throwable: Throwable) {
                        Log.w(TAG, "Prefetch skipped for $mediaId", throwable)
                    } finally {
                        synchronized(prefetchingTracks) {
                            prefetchingTracks.remove(mediaId)
                        }
                    }
                }
            }
    }

    fun createDataSourceFactory(): DataSource.Factory {
        val resolvingFactory = ResolvingDataSource.Factory(
            DefaultDataSource.Factory(
                context,
                RangeChunkDataSourceFactory(
                    sharedOkHttpClient,
                    USER_AGENT_WEB,
                    DEFAULT_RANGE_CHUNK_SIZE_BYTES,
                ),
            ),
        ) { dataSpec ->
            if (dataSpec.uri.scheme == "file") {
                return@Factory dataSpec
            }

            val mediaId = dataSpec.key ?: dataSpec.uri.toString()

            val local = FSUtils.localMusic(mediaId)
            if (local.exists()) {
                return@Factory dataSpec.buildUpon()
                    .setUri(local.toUri())
                    .setKey(null)
                    .build()
            }

            // Direct HTTP stream URL
            val uriString = dataSpec.uri.toString()
            if (uriString.startsWith("http://") || uriString.startsWith("https://")) {
                if (!uriString.contains("googlevideo.com") && !uriString.contains("youtube.com")) {
                    return@Factory dataSpec
                }
            }

            val cached = getValidCachedUrl(mediaId)
            val resolved = cached ?: resolveYoutubeUrlSync(mediaId, setupAudioEffects = true)
            return@Factory dataSpec.withResolvedStream(resolved)
        }

        return CacheDataSource.Factory()
            .setCache(playerCache)
            .setUpstreamDataSourceFactory(resolvingFactory)
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
            .setCacheKeyFactory { dataSpec ->
                if (dataSpec.uri.scheme == "file") {
                    dataSpec.uri.toString()
                } else {
                    dataSpec.key ?: dataSpec.uri.toString()
                }
            }
            .setCacheWriteDataSinkFactory(
                HybridCacheDataSinkFactory(playerCache) { dataSpec ->
                    dataSpec.uri.scheme != "file"
                },
            )
    }

    internal fun getValidCachedUrl(mediaId: String): YoutubeUrlCache? {
        val currentElapsedRealtime = monotonicNowMillis()
        val authKey = currentAuthKey()
        val isMetered = runCatching { FSUtils.connectivityManager.isActiveNetworkMetered }.getOrDefault(false)
        val cached = synchronized(songUrlCache) { songUrlCache[mediaId] }
        return cached?.takeIf {
            it.authKey == authKey &&
                it.isMetered == isMetered &&
                it.expireAtElapsedRealtime > currentElapsedRealtime + URL_EXPIRY_MARGIN_MS
        }
    }

    private suspend fun extractAndCache(
        mediaId: String,
        setupAudioEffects: Boolean,
    ): YoutubeUrlCache {
        val youtubeAuth = YoutubeAuthStore.get()
        val isMetered = runCatching { FSUtils.connectivityManager.isActiveNetworkMetered }.getOrDefault(false)
        val playbackData = try {
            YoutubeExtractor.extract(
                videoId = mediaId,
                playlistId = null,
                audioQuality = AudioQuality.AUTO,
                videoQuality = null,
                isMetered = isMetered,
                cookie = youtubeAuth.cookie,
                forceVisitorData = youtubeAuth.visitorData,
            )
        } catch (throwable: Throwable) {
            Log.e(TAG, "Throwable extracting stream for $mediaId", throwable)
            throw throwable
        }

        val audioStream = playbackData.audioStream
        val loudnessDb = audioStream.format.loudnessDb
        if (loudnessDb != null && loudnessDb != 0.0) {
            context.scope.launch(Dispatchers.IO) {
                putLoudnessDb(mediaId, loudnessDb)
            }
        }
        val resolved = YoutubeUrlCache(
            url = audioStream.streamUrl,
            expireAtElapsedRealtime = monotonicNowMillis() + playbackData.streamExpiresInSeconds * 1000L,
            loudnessDb = loudnessDb,
            clientName = playbackData.clientName,
            authKey = authKey(youtubeAuth.cookie, youtubeAuth.visitorData),
            isMetered = isMetered,
            requestHeaders = audioStream.requestHeaders,
            rangeChunkSizeBytes = audioStream.rangeChunkSizeBytes,
            isHls = audioStream.isHls,
            isSabr = audioStream.isSabr,
            sabrUstreamerConfig = audioStream.sabrUstreamerConfig,
            itag = audioStream.format.itag,
        )
        synchronized(songUrlCache) {
            songUrlCache[mediaId] = resolved
        }
        if (setupAudioEffects) {
            context.scope.launch {
                context.audioEffectManager.setupLoudnessEnhancer()
            }
        }
        return resolved
    }

    private suspend fun resolveYoutubeUrlInternal(
        mediaId: String,
        setupAudioEffects: Boolean,
    ): YoutubeUrlCache {
        getValidCachedUrl(mediaId)?.let { return it }

        val auth = YoutubeAuthStore.get()
        val isMetered = runCatching { FSUtils.connectivityManager.isActiveNetworkMetered }.getOrDefault(false)
        val key = ResolutionKey(
            mediaId = mediaId,
            authKey = authKey(auth.cookie, auth.visitorData),
            isMetered = isMetered,
        )
        val deferred = synchronized(inFlightExtractions) {
            getValidCachedUrl(mediaId)?.let { return it }
            inFlightExtractions.getOrPut(key) {
                context.scope.async(Dispatchers.IO) {
                    try {
                        extractAndCache(mediaId, setupAudioEffects)
                    } finally {
                        inFlightExtractions.remove(key)
                    }
                }
            }
        }
        return deferred.await()
    }

    internal suspend fun resolveYoutubeUrl(
        mediaId: String,
        setupAudioEffects: Boolean,
    ): YoutubeUrlCache {
        getValidCachedUrl(mediaId)?.let { return it }
        return resolveYoutubeUrlInternal(mediaId, setupAudioEffects)
    }

    fun resolveYoutubeUrlSync(
        mediaId: String,
        setupAudioEffects: Boolean,
    ): YoutubeUrlCache {
        getValidCachedUrl(mediaId)?.let { return it }
        return runBlocking(Dispatchers.IO) {
            resolveYoutubeUrlInternal(mediaId, setupAudioEffects)
        }
    }

    fun createMediaSourceFactory(): androidx.media3.exoplayer.source.MediaSource.Factory {
        val extractorsFactory = androidx.media3.extractor.ExtractorsFactory {
            arrayOf(
                androidx.media3.extractor.mkv.MatroskaExtractor(),
                androidx.media3.extractor.mp4.FragmentedMp4Extractor(),
                androidx.media3.extractor.mp4.Mp4Extractor(),
            )
        }
        val progressiveFactory = androidx.media3.exoplayer.source.ProgressiveMediaSource.Factory(
            createDataSourceFactory(),
            extractorsFactory,
        )

        val hlsDataSourceFactory = androidx.media3.datasource.okhttp.OkHttpDataSource.Factory(sharedOkHttpClient)
            .setUserAgent(USER_AGENT_WEB)

        val hlsFactory = androidx.media3.exoplayer.hls.HlsMediaSource.Factory(hlsDataSourceFactory)

        val sabrDataSourceFactory = SabrDataSource.Factory { mediaId ->
            getValidCachedUrl(mediaId)
        }

        val sabrProgressiveFactory = androidx.media3.exoplayer.source.ProgressiveMediaSource.Factory(
            sabrDataSourceFactory,
            extractorsFactory,
        )

        return LazyYoutubeMediaSourceFactory(
            dataSourceManager = this,
            progressiveFactory = progressiveFactory,
            hlsFactory = hlsFactory,
            sabrFactory = sabrProgressiveFactory,
        )
    }

    @UnstableApi
    private fun putLoudnessDb(mediaId: String, loudnessDb: Double) {
        val mutations = ContentMetadataMutations()
        mutations.set(LOUDNESS_CACHE_KEY, loudnessDb.toString())
        playerCache.applyContentMetadataMutations(mediaId, mutations)
    }

    @UnstableApi
    private fun getLoudnessDb(mediaId: String): Double? {
        val md = playerCache.getContentMetadata(mediaId)
        val s = md.get(LOUDNESS_CACHE_KEY, null as String?)
        return s?.toDoubleOrNull()
    }

    fun getCachedLoudness(mediaId: String): Double? {
        synchronized(songUrlCache) { songUrlCache[mediaId] }?.let {
            return it.loudnessDb
        }
        return getLoudnessDb(mediaId)
    }

    private fun currentAuthKey(): String {
        val auth = YoutubeAuthStore.get()
        return authKey(auth.cookie, auth.visitorData)
    }
}

private data class ResolutionKey(
    val mediaId: String,
    val authKey: String,
    val isMetered: Boolean,
)

private fun authKey(cookie: String?, visitorData: String?): String =
    "${cookie.orEmpty().trim()}\u0000${visitorData.orEmpty().trim()}"

private fun monotonicNowMillis(): Long = System.nanoTime() / 1_000_000L

private fun DataSpec.withResolvedStream(stream: YoutubeUrlCache): DataSpec {
    val resolved = buildUpon()
        .setUri(stream.url.toUri())
        .setHttpRequestHeaders(stream.requestHeaders)
        .build()
    return if (stream.rangeChunkSizeBytes > 0L && !stream.isHls) {
        resolved.buildUpon()
            .setCustomData(RangeChunkConfig(stream.rangeChunkSizeBytes))
            .build()
    } else {
        resolved
    }
}

@UnstableApi
class HybridCacheDataSinkFactory(
    private val cache: Cache,
    private val shouldCache: (DataSpec) -> Boolean,
) : DataSink.Factory {
    override fun createDataSink(): DataSink {
        return object : DataSink {
            private var delegate: CacheDataSink? = null

            override fun open(dataSpec: DataSpec) {
                if (shouldCache(dataSpec)) {
                    delegate = CacheDataSink(cache, CacheDataSink.DEFAULT_FRAGMENT_SIZE)
                    delegate?.open(dataSpec)
                }
            }

            override fun write(buffer: ByteArray, offset: Int, length: Int) {
                delegate?.write(buffer, offset, length)
            }

            override fun close() {
                delegate?.close()
            }
        }
    }
}
