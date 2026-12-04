package com.tandem.app

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.provider.MediaStore
import android.util.Base64
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import com.tandem.shared.Msg
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.io.OutputStream

/**
 * Clipboard both ways. Mac → phone is automatic. Phone → Mac only when Tandem can read
 * the clipboard (it has window focus): when the app opens, from the Copy to Mac tile,
 * or from the share sheet. Android blocks background reads.
 */
object Clip {
    private const val MAX_IMAGE_BYTES = 1_800_000
    private const val MAX_BLE_IMAGE_BYTES = 400_000

    /** Last text or image hash that crossed the link either way, so nothing is echoed back. */
    @Volatile private var last: String? = null
    @Volatile private var lastImageHash: String? = null
    private val main = Handler(Looper.getMainLooper())

    fun fromMac(c: Context, text: String) {
        last = text
        History.addClip(text, fromMac = true)
        main.post {
            val clip = ClipData.newPlainText("From your Mac", text)
            if (Build.VERSION.SDK_INT >= 34) {
                // Tells System UI it came from another device (no "copied" confirmation).
                clip.description.extras = PersistableBundle().apply { putBoolean(ClipDescription.EXTRA_IS_REMOTE_DEVICE, true) }
            }
            c.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        }
    }

    fun fromMacImage(c: Context, base64: String, mime: String, hash: String) {
        Link.scope.launch(kotlinx.coroutines.Dispatchers.IO) {
            val bytes = runCatching { Base64.decode(base64, Base64.DEFAULT) }.getOrNull() ?: return@launch
            if (bytes.isEmpty() || bytes.size > 3_500_000) return@launch
            val digest = hash.ifEmpty { sha256(bytes) }
            if (digest == lastImageHash) return@launch
            lastImageHash = digest
            val ext = if (mime.contains("jpeg", ignoreCase = true) || mime.contains("jpg", ignoreCase = true)) "jpg" else "png"
            val dir = java.io.File(c.cacheDir, "clipboard").apply { mkdirs() }
            val out = java.io.File(dir, "clip_${System.currentTimeMillis()}.$ext")
            runCatching { out.writeBytes(bytes) }.onFailure { return@launch }
            pruneDir(dir, keep = 12)
            val uri = runCatching { androidx.core.content.FileProvider.getUriForFile(c, "${c.packageName}.files", out) }.getOrNull() ?: return@launch
            History.addClip("Image", fromMac = true, imagePath = out.path)
            main.post {
                val clip = ClipData.newUri(c.contentResolver, "From your Mac", uri)
                if (Build.VERSION.SDK_INT >= 34) {
                    clip.description.extras = PersistableBundle().apply { putBoolean(ClipDescription.EXTRA_IS_REMOTE_DEVICE, true) }
                }
                runCatching { c.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip) }
            }
        }
    }

    /**
     * Sends the clipboard if it changed since it last crossed the link. Call while an
     * activity has window focus. [auto] skips clips marked sensitive (passwords).
     * Supports both plain text and images.
     */
    fun sendCurrent(c: Context, auto: Boolean): Boolean {
        if (!Link.connected) return false
        val clip = c.getSystemService(ClipboardManager::class.java).primaryClip ?: return false
        if (auto && Build.VERSION.SDK_INT >= 33 &&
            clip.description.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE) == true
        ) return false
        val item = clip.getItemAt(0) ?: return false
        val uri = item.uri
        val mime = uri?.let { runCatching { c.contentResolver.getType(it) }.getOrNull() }
        if (uri != null && mime?.startsWith("image/") == true) {
            sendImageUri(c.applicationContext, uri, mime, auto)
            return true
        }
        val text = item.coerceToText(c)?.toString()?.takeIf { it.isNotEmpty() } ?: return false
        if (auto && text == last) return false
        last = text
        History.addClip(text, fromMac = false)
        Link.send(Msg.Clipboard(text))
        return true
    }

    private fun sendImageUri(c: Context, uri: Uri, rawMime: String, auto: Boolean) {
        Link.scope.launch(kotlinx.coroutines.Dispatchers.IO) {
            val encoded = encodeImage(c, uri, rawMime, maxBytes = if (Link.viaBluetooth.value) MAX_BLE_IMAGE_BYTES else MAX_IMAGE_BYTES) ?: return@launch
            val (bytes, mime) = encoded
            val digest = sha256(bytes)
            if (auto && digest == lastImageHash) return@launch
            lastImageHash = digest
            val dir = java.io.File(c.cacheDir, "clipboard").apply { mkdirs() }
            val ext = if (mime == "image/jpeg") "jpg" else "png"
            val copy = java.io.File(dir, "sent_${System.currentTimeMillis()}.$ext")
            runCatching { copy.writeBytes(bytes) }
            pruneDir(dir, keep = 12)
            History.addClip("Image", fromMac = false, imagePath = copy.path)
            Link.send(Msg.ClipboardImage(Base64.encodeToString(bytes, Base64.NO_WRAP), mime, digest))
        }
    }

    private fun encodeImage(c: Context, uri: Uri, rawMime: String, maxBytes: Int): Pair<ByteArray, String>? {
        val raw = runCatching { c.contentResolver.openInputStream(uri)?.use { it.readBytes() } }.getOrNull() ?: return null
        if (raw.isNotEmpty() && raw.size <= maxBytes && (rawMime == "image/png" || rawMime == "image/jpeg")) {
            return raw to rawMime
        }
        val bitmap = runCatching {
            val src = ImageDecoder.createSource(c.contentResolver, uri)
            ImageDecoder.decodeBitmap(src) { dec, info, _ ->
                val maxSide = if (maxBytes <= MAX_BLE_IMAGE_BYTES) 1024 else 2048
                val longest = maxOf(info.size.width, info.size.height)
                if (longest > maxSide) {
                    val scale = maxSide.toFloat() / longest
                    dec.setTargetSize((info.size.width * scale).toInt().coerceAtLeast(1), (info.size.height * scale).toInt().coerceAtLeast(1))
                }
            }
        }.getOrNull() ?: return null
        for (quality in listOf(88, 76, 60)) {
            val out = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.JPEG, quality, it) }.toByteArray()
            if (out.size <= maxBytes) return out to "image/jpeg"
        }
        return null
    }

    private fun sha256(bytes: ByteArray): String =
        java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun pruneDir(dir: java.io.File, keep: Int) {
        val list = dir.listFiles()?.sortedByDescending { it.lastModified() } ?: return
        list.drop(keep).forEach { runCatching { it.delete() } }
    }
}

/**
 * Files from the Mac, written straight into Download/Tandem/ through MediaStore. Shows
 * the receive moment over whatever app is open when overlays are allowed, otherwise a
 * progress notification. Consecutive files share one card.
 */
object Incoming {
    /**
     * A file being received. Pieces may arrive out of order (spread over lanes), so each is
     * written at its position; the file is done once every byte is in and the Mac said so.
     */
    private class Rx(
        val uri: Uri,
        val pfd: android.os.ParcelFileDescriptor,
        val name: String,
        val mime: String,
        val size: Long,
    ) {
        val ch: java.nio.channels.FileChannel = java.io.FileOutputStream(pfd.fileDescriptor).channel
        val started = System.nanoTime().also { LinkStats.reset() }
        var appendAt = 0L
        var received = 0L
        var ended = false

        fun write(pos: Long, data: ByteArray, from: Int, length: Int) {
            val buf = java.nio.ByteBuffer.wrap(data, from, length)
            var p = pos
            while (buf.hasRemaining()) p += ch.write(buf, p)
            received += length
        }

        fun close() {
            runCatching { ch.close() }
            runCatching { pfd.close() }
        }
    }

    /** Pieces that beat their file's start message here (they came on a faster lane), briefly held. */
    private val early = HashMap<Int, MutableList<Triple<Long, ByteArray, Int>>>()
    private var earlyBytes = 0L

    private const val PROGRESS_ID = 0x7a11
    const val QUIET = "transfers"
    private const val RECEIVED_ID = 0x7a12
    // Reader thread for the link, main thread for the Cancel button: everything below is @Synchronized.
    private val open = HashMap<Int, Rx>()
    private var transfer: Transfer? = null
    private var inOverlay = false
    private var lastPercent = -1

    @Synchronized
    fun start(c: Context, m: Msg.FileStart) {
        drop(c, m.id)
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, m.name.replace('/', '_'))
            put(MediaStore.Downloads.MIME_TYPE, m.mime.ifBlank { "application/octet-stream" })
            put(MediaStore.Downloads.RELATIVE_PATH, "Download/Tandem/")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val cr = c.contentResolver
        val uri = cr.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return
        val pfd = runCatching { cr.openFileDescriptor(uri, "rw") }.getOrNull() ?: run { cr.delete(uri, null, null); return }
        val rx = Rx(uri, pfd, m.name, m.mime, m.size)
        open[m.id] = rx
        Link.busy(true)

        val reuse = transfer?.takeIf { !it.closed && it.running || (inOverlay && !it.closed && it.finished) }
        val t = reuse ?: Transfer(sending = false, macName = Pairing.load(c)?.name ?: "your Mac").also {
            transfer = it
            lastPercent = -1
            it.onCancel = { cancelByUser(c) }
            inOverlay = false // A quiet notification only: nothing over what you're doing.
        }
        t.names = t.names + m.name
        t.total += m.size
        t.finished = false
        progressNotification(c, t)
        early.remove(m.id)?.let { held ->
            earlyBytes -= held.sumOf { it.second.size.toLong() }
            held.forEach { (pos, data, _) -> placed(c, m.id, rx, pos, data, 0, data.size) }
        }
    }

    /** A piece on the main link: in order, appended. */
    @Synchronized
    fun chunk(c: Context, id: Int, data: ByteArray, offset: Int, length: Int) {
        val rx = open[id] ?: return
        placed(c, id, rx, rx.appendAt, data, offset, length)
        rx.appendAt += length
    }

    /** A piece from a lane: written at its position (held if its file hasn't started yet). */
    @Synchronized
    fun chunkAt(c: Context, id: Int, pos: Long, data: ByteArray, offset: Int, length: Int) {
        val rx = open[id]
        if (rx == null) {
            if (earlyBytes + length > 64L shl 20) return
            early.getOrPut(id) { mutableListOf() } += Triple(pos, data.copyOfRange(offset, offset + length), length)
            earlyBytes += length
            return
        }
        placed(c, id, rx, pos, data, offset, length)
    }

    private fun placed(c: Context, id: Int, rx: Rx, pos: Long, data: ByteArray, offset: Int, length: Int) {
        val t0 = System.nanoTime()
        rx.write(pos, data, offset, length)
        LinkStats.write += System.nanoTime() - t0
        if (rx.ended && rx.received >= rx.size) finish(c, id)
        transfer?.let {
            it.progress(it.done + length)
            progressNotification(c, it)
        }
    }

    /** The Mac sent the last piece: done once they've all landed (lanes may still be delivering). */
    @Synchronized
    fun end(c: Context, id: Int) {
        val rx = open[id] ?: return
        rx.ended = true
        if (rx.received >= rx.size) finish(c, id)
    }

    private fun finish(c: Context, id: Int) {
        val rx = open.remove(id) ?: return
        rx.close()
        Link.busy(false)
        Link.send(com.tandem.shared.Msg.Debug(LinkStats.summary(rx.size, System.nanoTime() - rx.started)))
        c.contentResolver.update(rx.uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
        History.addFile(rx.name, rx.size, sent = false, uri = rx.uri.toString(), mime = rx.mime)
        val t = transfer
        if (t != null) {
            t.saved = t.saved + (rx.uri to rx.mime)
            if (open.isEmpty()) t.finished = true
        }
        // One notification for the batch, once it's all in (not one per file).
        if (open.isEmpty()) {
            c.getSystemService(NotificationManager::class.java).cancel(PROGRESS_ID)
            notifyReceived(c, t?.saved?.takeIf { it.isNotEmpty() } ?: listOf(rx.uri to rx.mime), rx.name)
        }
    }

    /** The Mac cancelled [id] (or the link dropped): delete the partial file and show it on the card. */
    @Synchronized
    fun cancel(c: Context, id: Int, fromMac: Boolean) {
        if (!drop(c, id)) return
        val t = transfer ?: return
        if (open.isEmpty()) {
            if (fromMac) t.cancelled = true else t.failed = true
            c.getSystemService(NotificationManager::class.java).cancel(PROGRESS_ID)
        }
    }

    /** Cancel on the phone: tell the Mac about every file still coming, and delete them. */
    @Synchronized
    private fun cancelByUser(c: Context) {
        open.keys.toList().forEach { id ->
            Link.send(Msg.FileCancel(id))
            drop(c, id)
        }
        transfer?.cancelled = true
        c.getSystemService(NotificationManager::class.java).cancel(PROGRESS_ID)
    }

    private fun drop(c: Context, id: Int): Boolean {
        val rx = open.remove(id) ?: return false
        rx.close()
        early.remove(id)
        Link.busy(false)
        runCatching { c.contentResolver.delete(rx.uri, null, null) }
        return true
    }

    @Synchronized
    fun abortAll(c: Context) = open.keys.toList().forEach { cancel(c, it, fromMac = false) }

    private fun channel(c: Context): NotificationManager {
        val nm = c.getSystemService(NotificationManager::class.java)
        // Low importance: in the shade and status bar, no sound, no pop-up over what you're doing.
        nm.createNotificationChannel(NotificationChannel(QUIET, "File transfers", NotificationManager.IMPORTANCE_LOW))
        return nm
    }

    /** Receiving progress, as a quiet notification. Updated once per percent. */
    private fun progressNotification(c: Context, t: Transfer) {
        if (inOverlay || !NotificationManagerCompat.from(c).areNotificationsEnabled()) return
        val percent = (t.fraction * 100).toInt()
        if (percent == lastPercent) return
        lastPercent = percent
        channel(c).notify(
            PROGRESS_ID,
            NotificationCompat.Builder(c, QUIET)
                .setSmallIcon(R.drawable.ic_tandem)
                .setContentTitle("Receiving from ${t.macName}")
                .setContentText(t.title)
                .setProgress(100, percent, t.total == 0L)
                .setOngoing(true)
                .setSilent(true)
                .setOnlyAlertOnce(true)
                .build(),
        )
    }

    /** One file opens in its app; several open Transfers. */
    private fun notifyReceived(c: Context, saved: List<Pair<Uri, String>>, lastName: String) {
        if (!NotificationManagerCompat.from(c).areNotificationsEnabled()) return
        val nm = channel(c)
        val one = saved.size == 1
        val view = if (one) {
            Opener.intent(c, saved[0].first, saved[0].second, lastName)
        } else {
            Intent(c, MainActivity::class.java).putExtra(MainActivity.EXTRA_TAB, "transfers").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val open = PendingIntent.getActivity(c, RECEIVED_ID, view, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        nm.notify(
            RECEIVED_ID,
            NotificationCompat.Builder(c, QUIET)
                .setSmallIcon(R.drawable.ic_tandem)
                .setContentTitle("Received from your Mac")
                .setContentText(if (one) lastName else "${saved.size} files")
                .setSubText("Download/Tandem")
                .setContentIntent(open)
                .setAutoCancel(true)
                .build(),
        )
    }
}

/** Sends the newest camera photo, on connect and whenever a new one is taken. Needs READ_MEDIA_IMAGES. */
object Photos {
    @Volatile private var lastSent = -1L
    private var pending: Job? = null

    val permission = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE

    fun granted(c: Context) = c.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    fun resetSession() {
        lastSent = -1L
    }

    fun watch(c: Context) {
        c.contentResolver.registerContentObserver(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true,
            object : ContentObserver(Handler(Looper.getMainLooper())) {
                override fun onChange(selfChange: Boolean) {
                    // The camera writes in steps; wait for it to settle.
                    pending?.cancel()
                    pending = Link.scope.launch {
                        delay(1500)
                        sendNewest(c)
                    }
                }
            },
        )
    }

    fun sendNewest(c: Context) {
        if (!granted(c)) return
        val cr = c.contentResolver
        val args = Bundle().apply {
            putString(ContentResolver.QUERY_ARG_SQL_SELECTION, "${MediaStore.Images.Media.RELATIVE_PATH} LIKE ?")
            putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, arrayOf("DCIM/Camera%"))
            putStringArray(ContentResolver.QUERY_ARG_SORT_COLUMNS, arrayOf(MediaStore.Images.Media.DATE_ADDED))
            putInt(ContentResolver.QUERY_ARG_SORT_DIRECTION, ContentResolver.QUERY_SORT_DIRECTION_DESCENDING)
            putInt(ContentResolver.QUERY_ARG_LIMIT, 1)
        }
        val projection = arrayOf(MediaStore.Images.Media._ID, MediaStore.Images.Media.DATE_TAKEN, MediaStore.Images.Media.DATE_ADDED)
        val (id, time) = runCatching {
            cr.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, projection, args, null)?.use {
                if (!it.moveToFirst()) null
                else it.getLong(0) to (it.getLong(1).takeIf { t -> t > 0 } ?: (it.getLong(2) * 1000))
            }
        }.getOrNull() ?: return
        if (id == lastSent) return
        val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
        val jpeg = runCatching {
            val bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(cr, uri)) { decoder, info, _ ->
                val (w, h) = info.size.width to info.size.height
                val scale = 720f / maxOf(w, h)
                if (scale < 1f) decoder.setTargetSize((w * scale).toInt(), (h * scale).toInt())
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            }
            ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.JPEG, 85, it); bitmap.recycle() }.toByteArray()
        }.getOrNull() ?: return
        lastSent = id
        Link.send(Msg.Photo(id = id, time = time, jpeg = Base64.encodeToString(jpeg, Base64.NO_WRAP)))
    }
}
