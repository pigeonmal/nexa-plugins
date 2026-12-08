package dev.nexa.music

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.core.graphics.createBitmap
import androidx.media3.common.util.BitmapLoader
import androidx.media3.common.util.UnstableApi
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.net.HttpURLConnection
import java.net.URL

@UnstableApi
class MusicBitmapLoader(
    private val context: Context,
    private val scope: CoroutineScope,
) : BitmapLoader {

    override fun supportsMimeType(mimeType: String): Boolean =
        mimeType.startsWith("image/", ignoreCase = true)

    private fun createFallbackBitmap(): Bitmap = createBitmap(64, 64)

    override fun decodeBitmap(data: ByteArray): ListenableFuture<Bitmap> {
        val future = SettableFuture.create<Bitmap>()
        scope.launch(Dispatchers.IO) {
            try {
                val bitmap = BitmapFactory.decodeByteArray(data, 0, data.size)
                future.set(bitmap ?: createFallbackBitmap())
            } catch (_: Exception) {
                future.set(createFallbackBitmap())
            }
        }
        return future
    }

    override fun loadBitmap(uri: Uri): ListenableFuture<Bitmap> {
        val future = SettableFuture.create<Bitmap>()
        scope.launch(Dispatchers.IO) {
            try {
                val scheme = uri.scheme?.lowercase()
                val bitmap = when (scheme) {
                    "content", "file" -> {
                        context.contentResolver.openInputStream(uri)?.use { stream ->
                            BitmapFactory.decodeStream(stream)
                        }
                    }
                    "http", "https" -> {
                        val connection = (URL(uri.toString()).openConnection() as HttpURLConnection).apply {
                            connectTimeout = 8_000
                            readTimeout = 8_000
                            instanceFollowRedirects = true
                        }
                        connection.inputStream.use { stream ->
                            BitmapFactory.decodeStream(stream)
                        }
                    }
                    else -> null
                }
                future.set(bitmap ?: createFallbackBitmap())
            } catch (_: Exception) {
                future.set(createFallbackBitmap())
            }
        }
        return future
    }
}
