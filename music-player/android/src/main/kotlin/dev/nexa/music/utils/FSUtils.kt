package dev.nexa.music.utils

import android.content.Context
import android.net.ConnectivityManager
import dev.nexa.core.NexaRuntimeCore
import java.io.File

object FSUtils {
    private val context: Context by lazy {
        NexaRuntimeCore.context().applicationContext
    }

    val connectivityManager: ConnectivityManager by lazy {
        context.getSystemService(ConnectivityManager::class.java)
    }

    val musicDir: File by lazy {
        File(context.filesDir, "music").apply {
            if (!exists() && !mkdirs()) {
                error("Failed to create music directory: $absolutePath")
            }
        }
    }

    fun localMusic(mediaId: String): File =
        File(musicDir, "$mediaId.mp3")

    fun deleteLocalMusic(mediaId: String) {
        val file = localMusic(mediaId)
        if (file.exists()) {
            file.delete()
        }
    }
}
