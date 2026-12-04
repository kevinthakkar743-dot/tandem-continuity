package com.tandem.app

import android.annotation.SuppressLint
import android.app.Activity
import android.app.PendingIntent
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Patterns
import android.view.WindowManager
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import androidx.core.content.IntentCompat
import com.tandem.shared.Msg
import kotlinx.coroutines.launch
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * "Send to Mac" share target. Text goes to the Mac's clipboard and links open in its
 * browser. Files show nothing on screen: this invisible activity copies them out of the
 * share grant and closes, then they stream over the link with a quiet progress notification.
 */
class ShareActivity : ComponentActivity() {
    companion object {
        /** Retry a send from the Transfers tab: extras are the cached copy and its history row. */
        const val ACTION_RETRY = "com.tandem.app.RETRY_SEND"
        const val EXTRA_PATH = "path"
        const val EXTRA_NAME = "name"
        const val EXTRA_MIME = "mime"
        const val EXTRA_TIME = "time"
    }

    /** A file ready to stream: the cached copy, its name and type, and its history row if it's a retry. */
    private data class Outgoing(val file: File, val name: String, val mime: String, val historyTime: Long? = null)

    private val macName by lazy { Pairing.load(this)?.name ?: "your Mac" }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Link.start(this)
        val uris = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
            Intent.ACTION_SEND_MULTIPLE -> IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            else -> emptyList()
        }
        val retry = if (intent.action == ACTION_RETRY) {
            intent.getStringExtra(EXTRA_PATH)?.let(::File)?.takeIf { it.exists() }?.let {
                Outgoing(it, intent.getStringExtra(EXTRA_NAME) ?: it.name, intent.getStringExtra(EXTRA_MIME) ?: "application/octet-stream", intent.getLongExtra(EXTRA_TIME, 0))
            }
        } else {
            null
        }
        if (uris.isEmpty() && retry == null) {
            val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim()
            if (!text.isNullOrEmpty()) {
                if (!Link.connected) {
                    toast("Can't reach $macName")
                } else {
                    val link = Patterns.WEB_URL.matcher(text).matches() && text.startsWith("http")
                    Link.send(if (link) Msg.SharedText(text) else Msg.Clipboard(text))
                    toast(if (link) "Opening on $macName" else "Copied to $macName")
                }
            }
            finish()
            return
        }
        // Nothing on screen: the file is copied (the share grant ends with this activity), the
        // activity closes, and progress is a quiet notification. You carry on where you were.
        // Touches go to the app underneath while the copy runs (usually well under a second).
        window.addFlags(WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE)
        val transfer = Transfer(sending = true, macName = macName)
        SendProgress.track(applicationContext, transfer)
        if (!Link.connected) Link.retryNow()
        if (retry != null) {
            transfer.names = listOf(retry.name)
            finish()
            whenConnected { stream(listOf(retry), transfer) }
        } else {
            transfer.names = uris.map(::displayName)
            copyThenStream(uris, transfer)
        }
    }

    /**
     * Runs [go] once the Mac is reachable, waiting up to 15 s. If it never is, [go] runs
     * anyway: the send fails straight away and the files land in Transfers with Retry.
     */
    private fun whenConnected(go: () -> Unit) {
        Link.scope.launch {
            if (!Link.connected) withTimeoutOrNull(15_000) { Link.state.first { it == Link.State.Connected } }
            go()
        }
    }

    /** Copies on a background thread (the share grant ends with this activity), then streams. */
    private fun copyThenStream(uris: List<Uri>, t: Transfer) {
        val stop = AtomicBoolean(false)
        t.onCancel = { stop.set(true) }
        Thread {
            val dir = File(cacheDir, "outgoing").apply { mkdirs() }
            val files = uris.mapNotNull { uri ->
                if (stop.get()) null else runCatching { copyToCache(uri, dir, stop) }.onFailure { android.util.Log.w("Tandem", "copy: $it") }.getOrNull()
            }
            if (stop.get()) {
                files.forEach { it.file.delete() }
                t.cancelled = true
                return@Thread
            }
            if (files.isEmpty()) {
                t.failed = true
                runOnUiThread { finish() }
                return@Thread
            }
            runOnUiThread { finish() }
            whenConnected { stream(files, t) }
        }.start()
    }

    /**
     * Streams with byte progress. Sent files go into history; if the link fails, the rest
     * are kept in the cache, listed as "Didn't finish" in Transfers, and the card offers Retry.
     */
    private fun stream(files: List<Outgoing>, t: Transfer) {
        val current = AtomicInteger(-1)
        val stop = AtomicBoolean(false)
        t.onCancel = {
            stop.set(true)
            Link.cancelSend(current.get())
        }
        t.onRetry = null
        t.failed = false
        t.total = files.sumOf { it.file.length() }
        t.progress(0)
        Link.scope.launch {
            var base = 0L
            var result = Link.SendResult.Sent
            val left = ArrayList<Outgoing>()
            for (f in files) {
                val r = if (stop.get() || result == Link.SendResult.Failed) {
                    if (result == Link.SendResult.Failed) Link.SendResult.Failed else Link.SendResult.Cancelled
                } else {
                    Link.sendFile(f.file, f.name, f.mime, onStart = { current.set(it) }) { written -> t.progress(base + written) }
                }
                base += f.file.length()
                when (r) {
                    Link.SendResult.Sent -> {
                        if (f.historyTime != null) History.setStatus(f.historyTime, "done") else History.addFile(f.name, f.file.length(), sent = true, uri = null, mime = f.mime)
                        f.file.delete()
                    }
                    Link.SendResult.Cancelled -> {
                        stop.set(true) // Cancelled here or on the Mac: stop the batch.
                        if (f.historyTime != null) History.setStatus(f.historyTime, "cancelled") else History.addFile(f.name, f.file.length(), sent = true, uri = null, mime = f.mime, status = "cancelled")
                        f.file.delete()
                    }
                    Link.SendResult.Failed -> {
                        left += f
                        if (f.historyTime != null) History.setStatus(f.historyTime, "failed") else History.addFile(f.name, f.file.length(), sent = true, uri = null, mime = f.mime, status = "failed", path = f.file.path)
                    }
                }
                if (r != Link.SendResult.Sent && result == Link.SendResult.Sent) result = r
            }
            when (result) {
                Link.SendResult.Sent -> t.finished = true
                Link.SendResult.Cancelled -> t.cancelled = true
                Link.SendResult.Failed -> t.failed = true // Kept in Transfers with Retry.
            }
        }
    }

    private fun displayName(uri: Uri): String =
        runCatching {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }
        }.getOrNull() ?: uri.lastPathSegment ?: "file"

    /** Copies in 256 KiB steps so Cancel stops a big copy straight away. */
    private fun copyToCache(uri: Uri, dir: File, stop: AtomicBoolean): Outgoing {
        val mime = contentResolver.getType(uri) ?: "application/octet-stream"
        val target = File(dir, "${System.nanoTime()}")
        contentResolver.openInputStream(uri)!!.use { input ->
            target.outputStream().use { out ->
                val buf = ByteArray(256 * 1024)
                while (!stop.get()) {
                    val n = input.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n)
                }
            }
        }
        if (stop.get()) {
            target.delete()
            error("cancelled")
        }
        return Outgoing(target, displayName(uri).replace('/', '_'), mime)
    }
}

/** Toasts from any thread, including after the activity finished. */
private fun toast(text: String) = Handler(Looper.getMainLooper()).post {
    Toast.makeText(Link.app, text, Toast.LENGTH_SHORT).show()
}

/**
 * Reads the clipboard once it has window focus (Android only lets the focused app read
 * it), sends it to the Mac, and disappears. Started by the Copy to Mac tile.
 */
class ClipActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Link.start(this)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || isFinishing) return
        toast(
            when {
                !Link.connected -> "Not connected"
                Clip.sendCurrent(this, auto = false) -> "Copied to your Mac"
                else -> "Nothing to copy"
            },
        )
        finish()
    }
}

private fun TileService.refresh(label: String) {
    val tile = qsTile ?: return
    tile.state = if (Link.connected) Tile.STATE_INACTIVE else Tile.STATE_UNAVAILABLE
    tile.subtitle = if (Link.connected) Pairing.load(this)?.name ?: "Mac" else "Not connected"
    tile.label = label
    tile.updateTile()
}

/** Quick Settings tile: opens the phone's screen on the Mac. */
class MirrorTile : TileService() {
    override fun onStartListening() = refresh(getString(R.string.tile_label))

    override fun onClick() {
        Link.start(this)
        Link.send(Msg.MirrorRequest)
    }
}

/** Quick Settings tile: sends the phone's clipboard to the Mac (through [ClipActivity]). */
class CopyTile : TileService() {
    override fun onStartListening() = refresh(getString(R.string.copy_tile_label))

    @SuppressLint("StartActivityAndCollapseDeprecated")
    override fun onClick() {
        val intent = Intent(this, ClipActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}
