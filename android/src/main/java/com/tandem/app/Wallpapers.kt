package com.tandem.app

import android.app.WallpaperManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.util.Base64
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.core.graphics.drawable.toBitmap
import com.tandem.shared.Msg
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.roundToInt

/**
 * Each side shows the other's real wallpaper (PLAN.md v1.4). The Mac's arrives as
 * `mac_wallpaper` and is kept on disk, so the MacBook drawing has it before the link is up.
 * The phone's home screen wallpaper goes out as `phone_wallpaper` on connect and on change.
 */
object Wallpapers {
    private val _mac = MutableStateFlow<ImageBitmap?>(null)
    val mac: StateFlow<ImageBitmap?> = _mac

    private lateinit var app: Context
    private val file get() = File(app.filesDir, "mac_wallpaper.jpg")
    @Volatile private var sentId = -1

    fun start(c: Context) {
        app = c.applicationContext
        Link.scope.launch {
            val saved = runCatching { BitmapFactory.decodeFile(file.path)?.asImageBitmap() }.getOrNull()
            if (saved != null && _mac.value == null && file.exists()) _mac.value = saved
        }
        // ACTION_WALLPAPER_CHANGED is protected; a colours change means the wallpaper changed.
        runCatching {
            WallpaperManager.getInstance(app).addOnColorsChangedListener(
                { _, which -> if (which and WallpaperManager.FLAG_SYSTEM != 0) Link.scope.launch { sendPhone(force = false) } },
                Handler(Looper.getMainLooper()),
            )
        }
    }

    /** Decodes and keeps the Mac's wallpaper. Call off the main thread. */
    fun fromMac(m: Msg.MacWallpaper) {
        if (m.jpeg == null) {
            // The Mac has no real wallpaper to give: the saved one is wrong, so forget it.
            _mac.value = null
            runCatching { file.delete() }
            return
        }
        val bytes = runCatching { Base64.decode(m.jpeg, Base64.DEFAULT) }.getOrNull() ?: return
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return
        _mac.value = bitmap.asImageBitmap()
        runCatching { file.writeBytes(bytes) }
    }

    /**
     * Sends the home screen wallpaper as a JPEG ≤ 720 px. [force] on connect; otherwise only
     * when the wallpaper id changed. Reading it needs All files access on Android 13+; without
     * it nothing is sent.
     */
    fun sendPhone(force: Boolean) {
        if (!::app.isInitialized || !Link.connected && !force) return
        val wm = WallpaperManager.getInstance(app)
        val id = runCatching { wm.getWallpaperId(WallpaperManager.FLAG_SYSTEM) }.getOrDefault(0)
        if (!force && id == sentId) return
        val drawable = runCatching { wm.drawable }.getOrNull() ?: return
        val w = drawable.intrinsicWidth.takeIf { it > 0 } ?: 1080
        val h = drawable.intrinsicHeight.takeIf { it > 0 } ?: 2400
        val scale = minOf(1f, 720f / maxOf(w, h))
        val bitmap = runCatching { drawable.toBitmap((w * scale).roundToInt(), (h * scale).roundToInt(), Bitmap.Config.ARGB_8888) }.getOrNull() ?: return
        val bytes = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.JPEG, 82, it) }.toByteArray()
        sentId = id
        Link.send(Msg.PhoneWallpaper(Base64.encodeToString(bytes, Base64.NO_WRAP)))
    }
}
