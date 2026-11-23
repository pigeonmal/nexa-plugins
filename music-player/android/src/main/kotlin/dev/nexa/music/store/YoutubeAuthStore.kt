package dev.nexa.music.store

data class YoutubeAuth(
    val cookie: String?,
    val visitorData: String?,
)

object YoutubeAuthStore {
    @Volatile
    private var auth = YoutubeAuth(null, null)

    @Synchronized
    fun set(cookie: String?, visitorData: String?) {
        auth = YoutubeAuth(
            cookie?.trim()?.takeIf { it.isNotEmpty() },
            visitorData?.trim()?.takeIf { it.isNotEmpty() },
        )
    }

    @Synchronized
    fun get(): YoutubeAuth = auth
}
