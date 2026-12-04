@file:OptIn(ExperimentalMaterial3ExpressiveApi::class)

package com.tandem.app

import android.annotation.SuppressLint
import android.app.KeyguardManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.pdf.PdfDocument
import android.media.ExifInterface
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.AddAPhoto
import androidx.compose.material.icons.rounded.AutoFixHigh
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.FileProvider
import com.tandem.shared.Msg
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Continuity Camera (PLAN.md v1.12): Mac asks the phone to take a photo or scan a document.
 * Launches the native Pixel camera when unlocked; posts a tap-to-open notification when locked.
 */
object ContinuityCamera {
    const val EXTRA_REQ = "req"
    const val EXTRA_MODE = "mode"
    private const val CHANNEL = "camera"
    private const val NOTIF_ID = 0x7a30
    private val main = Handler(Looper.getMainLooper())

    fun handleRequest(c: Context, msg: Msg.CameraRequest) {
        val intent = Intent(c, ContinuityCameraActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra(EXTRA_REQ, msg.req)
            putExtra(EXTRA_MODE, msg.mode)
        }
        main.post {
            val km = c.getSystemService(KeyguardManager::class.java)
            val pm = c.getSystemService(PowerManager::class.java)
            val unlocked = !km.isKeyguardLocked && pm.isInteractive
            if (unlocked && runCatching { c.startActivity(intent) }.isSuccess) {
                Link.send(Msg.CameraResult(msg.req, "opened"))
            } else {
                postPrompt(c, msg, intent)
                Link.send(Msg.CameraResult(msg.req, "opened"))
            }
        }
    }

    private fun postPrompt(c: Context, msg: Msg.CameraRequest, intent: Intent) {
        if (!NotificationManagerCompat.from(c).areNotificationsEnabled()) return
        val nm = c.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Continuity Camera", NotificationManager.IMPORTANCE_HIGH))
        val mac = Pairing.load(c)?.name ?: "your Mac"
        val title = if (msg.mode == "document") "Scan a document for $mac" else "Take a photo for $mac"
        val pi = PendingIntent.getActivity(c, msg.req, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        nm.notify(
            NOTIF_ID,
            NotificationCompat.Builder(c, CHANNEL)
                .setSmallIcon(R.drawable.ic_tandem)
                .setContentTitle(title)
                .setContentText("Tap to open the camera")
                .setContentIntent(pi)
                .setAutoCancel(true)
                .setTimeoutAfter(90_000)
                .build(),
        )
    }

    fun clearPrompt(c: Context) {
        c.getSystemService(NotificationManager::class.java).cancel(NOTIF_ID)
    }
}

/**
 * Captures a photo or multi-page document scan for the Mac using the phone's native camera.
 * - "photo": opens the camera and immediately streams the JPEG back to the Mac.
 * - "document": captures 1+ pages with an optional high-contrast document filter, then renders
 *   a PDF and streams it to the Mac.
 */
@SuppressLint("InvalidFragmentVersionForActivityResult")
class ContinuityCameraActivity : ComponentActivity() {
    private var req = 0
    private var mode = "photo"
    private var pendingFile: File? = null
    private var retakeIndex: Int? = null
    private var completed = false

    private val pages = mutableStateListOf<File>()
    private var selectedPage by mutableIntStateOf(0)
    private var enhance by mutableStateOf(true)
    private var sending by mutableStateOf(false)

    private val takePicture = registerForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        val f = pendingFile
        pendingFile = null
        if (!ok || f == null || !f.exists() || f.length() == 0L) {
            f?.delete()
            retakeIndex = null
            if (pages.isEmpty()) {
                cancelAndFinish()
            }
            return@registerForActivityResult
        }
        if (mode != "document") {
            sendPhoto(f)
            return@registerForActivityResult
        }
        val idx = retakeIndex
        retakeIndex = null
        if (idx != null && idx in pages.indices) {
            pages[idx].delete()
            pages[idx] = f
            selectedPage = idx
        } else {
            pages.add(f)
            selectedPage = pages.lastIndex
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        Link.start(this)
        ContinuityCamera.clearPrompt(this)
        req = intent.getIntExtra(ContinuityCamera.EXTRA_REQ, 0)
        mode = intent.getStringExtra(ContinuityCamera.EXTRA_MODE) ?: "photo"
        val macName = Pairing.load(this)?.name ?: "your Mac"

        setContent {
            TandemTheme {
                DocumentScanScreen(
                    macName = macName,
                    isDocument = mode == "document",
                    pages = pages,
                    selected = selectedPage,
                    enhance = enhance,
                    sending = sending,
                    onSelect = { selectedPage = it },
                    onToggleEnhance = { enhance = !enhance },
                    onAddPage = { launchCamera(retake = null) },
                    onRetake = { launchCamera(retake = selectedPage) },
                    onSend = { sendDocumentPdf() },
                    onCancel = { cancelAndFinish() },
                )
            }
        }

        if (savedInstanceState == null) {
            launchCamera(retake = null)
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        if (isFinishing && !completed) {
            Link.send(Msg.CameraResult(req, "cancelled"))
            pages.forEach { runCatching { it.delete() } }
            pendingFile?.let { runCatching { it.delete() } }
        }
    }

    private fun launchCamera(retake: Int?) {
        val dir = File(cacheDir, "camera").apply { mkdirs() }
        val file = File(dir, "cap_${req}_${System.nanoTime()}.jpg")
        val uri: Uri = runCatching { FileProvider.getUriForFile(this, "$packageName.files", file) }.getOrNull() ?: run {
            Link.send(Msg.CameraResult(req, "error", "Couldn't prepare camera output"))
            completed = true
            finish()
            return
        }
        pendingFile = file
        retakeIndex = retake
        runCatching { takePicture.launch(uri) }.onFailure {
            file.delete()
            Link.send(Msg.CameraResult(req, "error", "No camera app available"))
            completed = true
            finish()
        }
    }

    private fun sendPhoto(file: File) {
        completed = true
        sending = true
        val stamp = SimpleDateFormat("yyyy-MM-dd HH.mm.ss", Locale.US).format(Date())
        val name = "Photo $stamp.jpg"
        Link.scope.launch(Dispatchers.IO) {
            val res = Link.sendFile(file, name, "image/jpeg", req = req)
            file.delete()
            if (res != Link.SendResult.Sent) {
                Link.send(Msg.CameraResult(req, "error", "Transfer failed"))
            }
            withContext(Dispatchers.Main) { finish() }
        }
    }

    private fun sendDocumentPdf() {
        if (pages.isEmpty() || sending) return
        completed = true
        sending = true
        val snapshot = pages.toList()
        val doEnhance = enhance
        val stamp = SimpleDateFormat("yyyy-MM-dd HH.mm.ss", Locale.US).format(Date())
        val name = "Scan $stamp.pdf"
        Link.scope.launch(Dispatchers.IO) {
            val pdfFile = File(cacheDir, "camera/scan_${req}_${System.nanoTime()}.pdf").apply { parentFile?.mkdirs() }
            val built = runCatching { buildPdf(snapshot, pdfFile, doEnhance) }.isSuccess
            snapshot.forEach { runCatching { it.delete() } }
            if (!built) {
                pdfFile.delete()
                Link.send(Msg.CameraResult(req, "error", "Couldn't build PDF"))
            } else {
                val res = Link.sendFile(pdfFile, name, "application/pdf", req = req)
                pdfFile.delete()
                if (res != Link.SendResult.Sent) {
                    Link.send(Msg.CameraResult(req, "error", "Transfer failed"))
                }
            }
            withContext(Dispatchers.Main) { finish() }
        }
    }

    private fun cancelAndFinish() {
        if (!completed) {
            completed = true
            Link.send(Msg.CameraResult(req, "cancelled"))
            pages.forEach { runCatching { it.delete() } }
            pendingFile?.let { runCatching { it.delete() } }
        }
        finish()
    }
}

/** Loads a camera JPEG upright (respecting EXIF orientation) and downscaled to [maxSide]. */
private fun decodeUpright(file: File, maxSide: Int): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.path, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    var sample = 1
    while (maxOf(bounds.outWidth / sample, bounds.outHeight / sample) > maxSide * 2) sample *= 2
    val raw = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
    val deg = when (runCatching { ExifInterface(file.path).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL) }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)) {
        ExifInterface.ORIENTATION_ROTATE_90 -> 90f
        ExifInterface.ORIENTATION_ROTATE_180 -> 180f
        ExifInterface.ORIENTATION_ROTATE_270 -> 270f
        else -> 0f
    }
    val longest = maxOf(raw.width, raw.height)
    val scale = if (longest > maxSide) maxSide.toFloat() / longest else 1f
    if (deg == 0f && scale == 1f) return raw
    val m = Matrix().apply {
        if (deg != 0f) postRotate(deg)
        if (scale < 1f) postScale(scale, scale)
    }
    val out = Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, m, true)
    if (out !== raw) raw.recycle()
    return out
}

/** High-contrast, clean-paper filter for scanned documents. */
private fun documentPaint(): Paint {
    val contrast = 1.38f
    val translate = (-0.5f * contrast + 0.5f) * 255f + 16f
    val cm = ColorMatrix().apply { setSaturation(0.18f) }
    val boost = ColorMatrix(
        floatArrayOf(
            contrast, 0f, 0f, 0f, translate,
            0f, contrast, 0f, 0f, translate,
            0f, 0f, contrast, 0f, translate,
            0f, 0f, 0f, 1f, 0f,
        ),
    )
    cm.postConcat(boost)
    return Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
        colorFilter = ColorMatrixColorFilter(cm)
    }
}

private fun buildPdf(pageFiles: List<File>, out: File, enhance: Boolean) {
    val doc = PdfDocument()
    val paint = if (enhance) documentPaint() else Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    try {
        pageFiles.forEachIndexed { idx, file ->
            val bmp = decodeUpright(file, maxSide = 2200) ?: return@forEachIndexed
            // Scale to standard 595 pt width (A4 width at 72 dpi) preserving aspect ratio.
            val pageW = 595
            val pageH = (pageW.toFloat() * bmp.height / bmp.width).toInt().coerceIn(300, 1400)
            val info = PdfDocument.PageInfo.Builder(pageW, pageH, idx + 1).create()
            val page = doc.startPage(info)
            page.canvas.drawColor(Color.WHITE)
            val dst = android.graphics.Rect(0, 0, pageW, pageH)
            page.canvas.drawBitmap(bmp, null, dst, paint)
            doc.finishPage(page)
            bmp.recycle()
        }
        out.outputStream().use { doc.writeTo(it) }
    } finally {
        doc.close()
    }
}

@Composable
private fun DocumentScanScreen(
    macName: String,
    isDocument: Boolean,
    pages: List<File>,
    selected: Int,
    enhance: Boolean,
    sending: Boolean,
    onSelect: (Int) -> Unit,
    onToggleEnhance: () -> Unit,
    onAddPage: () -> Unit,
    onRetake: () -> Unit,
    onSend: () -> Unit,
    onCancel: () -> Unit,
) {
    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.surfaceContainer,
    ) {
        if (sending || !isDocument || pages.isEmpty()) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    LoadingIndicator(modifier = Modifier.size(56.dp))
                    Text(
                        if (sending) "Sending to $macName…" else "Opening camera…",
                        style = MaterialTheme.typography.titleMedium,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                }
            }
            return@Surface
        }

        val currentFile = pages.getOrNull(selected) ?: pages.first()
        val preview = remember(currentFile.path, enhance) {
            val bmp = decodeUpright(currentFile, maxSide = 1400) ?: return@remember null
            if (!enhance) bmp else {
                val out = Bitmap.createBitmap(bmp.width, bmp.height, Bitmap.Config.ARGB_8888)
                Canvas(out).drawBitmap(bmp, 0f, 0f, documentPaint())
                bmp.recycle()
                out
            }
        }

        Column(
            modifier = Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding().padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onCancel) { Icon(Icons.Rounded.Close, "Cancel") }
                Column(Modifier.weight(1f).padding(start = 4.dp)) {
                    Text("Scan for $macName", style = MaterialTheme.typography.titleMedium)
                    Text(
                        if (pages.size == 1) "1 page" else "${pages.size} pages · Page ${selected + 1}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                FilterChip(
                    selected = enhance,
                    onClick = onToggleEnhance,
                    label = { Text("Enhance") },
                    leadingIcon = { Icon(Icons.Rounded.AutoFixHigh, null, Modifier.size(16.dp)) },
                )
            }

            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(24.dp))
                    .background(MaterialTheme.colorScheme.surfaceContainerHighest),
                contentAlignment = Alignment.Center,
            ) {
                if (preview != null) {
                    Image(
                        bitmap = preview.asImageBitmap(),
                        contentDescription = "Scanned page",
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.fillMaxSize().padding(8.dp),
                    )
                }
            }

            if (pages.size > 1) {
                LazyRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    contentPadding = PaddingValues(horizontal = 4.dp),
                ) {
                    itemsIndexed(pages) { i, f ->
                        val thumb = remember(f.path) { decodeUpright(f, maxSide = 160) }
                        Box(
                            modifier = Modifier
                                .size(56.dp, 72.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .background(
                                    if (i == selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surfaceContainerHigh,
                                )
                                .padding(if (i == selected) 3.dp else 0.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .clickable { onSelect(i) },
                        ) {
                            if (thumb != null) {
                                Image(thumb.asImageBitmap(), null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                            }
                        }
                    }
                }
            }

            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilledTonalButton(onClick = onRetake, shapes = ButtonDefaults.shapes()) {
                    Icon(Icons.Rounded.Refresh, null, Modifier.size(18.dp))
                    Spacer(Modifier.size(6.dp))
                    Text("Retake")
                }
                FilledTonalButton(onClick = onAddPage, shapes = ButtonDefaults.shapes()) {
                    Icon(Icons.Rounded.AddAPhoto, null, Modifier.size(18.dp))
                    Spacer(Modifier.size(6.dp))
                    Text("Add page")
                }
                Spacer(Modifier.weight(1f))
                Button(onClick = onSend, shapes = ButtonDefaults.shapes()) {
                    Icon(Icons.AutoMirrored.Rounded.Send, null, Modifier.size(18.dp))
                    Spacer(Modifier.size(6.dp))
                    Text("Send PDF")
                }
            }
            Spacer(Modifier.height(4.dp))
        }
    }
}
