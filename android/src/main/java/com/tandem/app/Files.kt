package com.tandem.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.media.MediaScannerConnection
import android.media.ThumbnailUtils
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.util.Base64
import android.util.Size
import android.webkit.MimeTypeMap
import com.tandem.shared.FsEntry
import com.tandem.shared.Msg
import com.tandem.shared.encode
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.OutputStream
import kotlin.math.roundToInt

/**
 * The Mac browsing this phone's shared storage (PLAN.md v1.3): list, thumbnails, get,
 * mkdir, delete, rename, and uploads into a chosen folder. Needs All files access. Every
 * path is confined to /storage/emulated/0, and all file IO runs off the main thread.
 */
object Files {
    private const val ROOT = "/storage/emulated/0"
    /** Keeps fs_list_result well under the 4 MiB frame limit. */
    private const val MAX_LIST_BYTES = 3_500_000

    private val requests = Semaphore(4)
    private val thumbs = Semaphore(3) // The Mac may ask for a whole folder of thumbnails at once.

    fun granted() = Environment.isExternalStorageManager()

    private val root: File by lazy { runCatching { File(ROOT).canonicalFile }.getOrDefault(File(ROOT)) }

    /**
     * Absolute path to a canonical File inside [root], or null. Rejects relative paths,
     * `..` segments and NULs, and anything whose real location (after symlinks) is outside.
     */
    fun resolve(path: String, root: File = this.root): File? {
        if (!path.startsWith("/") || '\u0000' in path || path.split('/').any { it == ".." }) return null
        val f = runCatching { File(path).canonicalFile }.getOrNull() ?: return null
        return if (f.path == root.path || f.path.startsWith(root.path + "/")) f else null
    }

    fun handle(c: Context, msg: Msg) {
        Link.scope.launch {
            when (msg) {
                is Msg.FsThumb -> thumbs.withPermit { Link.send(Msg.FsThumbResult(msg.req, runCatching { thumb(msg) }.getOrNull())) }
                is Msg.FsList -> requests.withPermit { Link.send(list(msg)) }
                is Msg.FsGet -> get(msg)
                is Msg.FsMkdir -> requests.withPermit { Link.send(op(c, msg.req) { mkdir(msg.path) }) }
                is Msg.FsDelete -> requests.withPermit { Link.send(op(c, msg.req) { delete(msg.path) }) }
                is Msg.FsRename -> requests.withPermit { Link.send(op(c, msg.req) { rename(msg.path, msg.to) }) }
                else -> Unit
            }
        }
    }

    private fun list(m: Msg.FsList): Msg.FsListResult {
        fun fail(error: String) = Msg.FsListResult(m.req, m.path, error = error)
        if (!granted()) return fail("no_access")
        val dir = resolve(m.path) ?: return fail("bad_path")
        if (!dir.exists()) return fail("not_found")
        if (!dir.isDirectory) return fail("not_a_directory")
        val files = dir.listFiles() ?: return fail("io")
        var entries = files.map {
            val isDir = it.isDirectory
            FsEntry(it.name, isDir, if (isDir) 0 else it.length(), it.lastModified(), if (isDir) null else mime(it.name))
        }.sortedWith(compareBy<FsEntry>({ !it.dir }, { it.name.lowercase() }, { it.name }))
        var result = Msg.FsListResult(m.req, m.path, entries)
        // A huge folder: send as many entries as fit in one frame, and say so.
        var size = result.encode().length
        while (size > MAX_LIST_BYTES && entries.isNotEmpty()) {
            entries = entries.take((entries.size * (MAX_LIST_BYTES / size.toDouble()) * 0.95).toInt())
            result = Msg.FsListResult(m.req, m.path, entries, error = "truncated")
            size = result.encode().length
        }
        return result
    }

    private suspend fun get(m: Msg.FsGet) {
        val error = when {
            !granted() -> "no_access"
            else -> null
        }
        val f = if (error == null) resolve(m.path) else null
        val why = error ?: when {
            f == null -> "bad_path"
            !f.exists() -> "not_found"
            f.isDirectory -> "is_directory"
            !f.canRead() -> "no_access"
            else -> null
        }
        if (why != null || f == null) {
            Link.send(Msg.FsResult(m.req, ok = false, error = why))
            return
        }
        // A normal transfer whose file_start carries req; kept out of the phone's history and moments.
        if (Link.sendFile(f, f.name, mime(f.name) ?: "application/octet-stream", req = m.req) == Link.SendResult.Failed) {
            Link.send(Msg.FsResult(m.req, ok = false, error = "failed"))
        }
    }

    private fun thumb(m: Msg.FsThumb): String? {
        if (!granted()) return null
        val f = resolve(m.path)?.takeIf { it.isFile } ?: return null
        val px = m.size.coerceIn(32, 1024)
        val mime = mime(f.name) ?: return null
        val bitmap = when {
            mime.startsWith("image/") -> ThumbnailUtils.createImageThumbnail(f, Size(px, px), null)
            mime.startsWith("video/") -> ThumbnailUtils.createVideoThumbnail(f, Size(px, px), null)
            mime.startsWith("audio/") -> ThumbnailUtils.createAudioThumbnail(f, Size(px, px), null)
            mime == "application/pdf" -> pdfPage(f, px)
            else -> return null
        }
        val scale = px.toFloat() / maxOf(bitmap.width, bitmap.height)
        val sized = if (scale < 1f) Bitmap.createScaledBitmap(bitmap, (bitmap.width * scale).roundToInt().coerceAtLeast(1), (bitmap.height * scale).roundToInt().coerceAtLeast(1), true) else bitmap
        val bytes = ByteArrayOutputStream().also { sized.compress(Bitmap.CompressFormat.JPEG, 80, it) }.toByteArray()
        return Base64.encodeToString(bytes, Base64.NO_WRAP)
    }

    private fun pdfPage(f: File, px: Int): Bitmap =
        PdfRenderer(ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY)).use { pdf ->
            pdf.openPage(0).use { page ->
                val scale = px.toFloat() / maxOf(page.width, page.height)
                val bitmap = Bitmap.createBitmap((page.width * scale).roundToInt().coerceAtLeast(1), (page.height * scale).roundToInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888)
                bitmap.eraseColor(Color.WHITE)
                page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                bitmap
            }
        }

    /** Runs a change; null means ok, otherwise the error string. Tells MediaStore about the paths it touched. */
    private fun op(c: Context, req: Int, change: () -> Pair<String?, List<File>>): Msg.FsResult {
        if (!granted()) return Msg.FsResult(req, ok = false, error = "no_access")
        val (error, touched) = runCatching(change).getOrElse { "io" to emptyList() }
        if (touched.isNotEmpty()) MediaScannerConnection.scanFile(c, touched.map { it.path }.toTypedArray(), null, null)
        return Msg.FsResult(req, ok = error == null, error = error)
    }

    private fun mkdir(path: String): Pair<String?, List<File>> {
        val f = resolve(path) ?: return "bad_path" to emptyList()
        if (f.exists()) return "exists" to emptyList()
        return (if (f.mkdirs()) null else "failed") to listOf(f)
    }

    private fun delete(path: String): Pair<String?, List<File>> {
        val f = resolve(path) ?: return "bad_path" to emptyList()
        if (f == root) return "bad_path" to emptyList()
        if (!f.exists()) return "not_found" to emptyList()
        return (if (deleteTree(f)) null else "failed") to listOf(f)
    }

    /** Recursive delete that removes a symlink itself, never what it points to. */
    private fun deleteTree(f: File): Boolean {
        if (!java.nio.file.Files.isSymbolicLink(f.toPath()) && f.isDirectory) {
            f.listFiles()?.forEach { if (!deleteTree(it)) return false }
        }
        return f.delete() || !f.exists()
    }

    private fun rename(path: String, to: String): Pair<String?, List<File>> {
        val from = resolve(path) ?: return "bad_path" to emptyList()
        val target = resolve(to) ?: return "bad_path" to emptyList()
        if (from == root || target == root) return "bad_path" to emptyList()
        if (!from.exists()) return "not_found" to emptyList()
        if (target.exists()) return "exists" to emptyList()
        if (target.parentFile?.isDirectory != true) return "not_found" to emptyList()
        return (if (from.renameTo(target)) null else "failed") to listOf(from, target)
    }

    fun mime(name: String): String? =
        MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase().ifEmpty { return null })

    // ---- uploads into a folder (file_start with dir) ----

    private class Upload(val file: File, val out: OutputStream, val req: Int)

    private val uploads = HashMap<Int, Upload>() // Link reader thread.

    /** A browsed upload: written straight into the chosen folder; replies fs_result. No moment, no history. */
    @Synchronized
    fun uploadStart(c: Context, m: Msg.FileStart) {
        val req = m.req ?: m.id
        fun fail(error: String) {
            Link.send(Msg.FileCancel(m.id))
            Link.send(Msg.FsResult(req, ok = false, error = error))
        }
        if (!granted()) return fail("no_access")
        val dir = resolve(m.dir ?: return fail("bad_path")) ?: return fail("bad_path")
        if (!dir.isDirectory) return fail("not_found")
        val name = m.name.replace('/', '_').trim().takeIf { it.isNotEmpty() && it != "." && it != ".." } ?: return fail("bad_path")
        val target = unique(dir, name)
        val out = runCatching { FileOutputStream(target).buffered() }.getOrNull() ?: return fail("io")
        uploads[m.id] = Upload(target, out, req)
    }

    /** Returns false when [id] isn't a browsed upload. */
    @Synchronized
    fun chunk(id: Int, data: ByteArray, offset: Int, length: Int): Boolean {
        val u = uploads[id] ?: return false
        u.out.write(data, offset, length)
        return true
    }

    @Synchronized
    fun end(c: Context, id: Int): Boolean {
        val u = uploads.remove(id) ?: return false
        val ok = runCatching { u.out.close() }.isSuccess
        MediaScannerConnection.scanFile(c, arrayOf(u.file.path), null, null)
        Link.send(Msg.FsResult(u.req, ok = ok, error = if (ok) null else "io"))
        return true
    }

    @Synchronized
    fun cancel(id: Int): Boolean {
        val u = uploads.remove(id) ?: return false
        runCatching { u.out.close() }
        u.file.delete()
        return true
    }

    /** The link dropped: delete half-written uploads. */
    @Synchronized
    fun abortAll() = uploads.keys.toList().forEach { cancel(it) }

    private fun unique(dir: File, name: String): File {
        var f = File(dir, name)
        if (!f.exists()) return f
        val base = name.substringBeforeLast('.', name)
        val ext = name.substringAfterLast('.', "").let { if (it.isEmpty() || it == name) "" else ".$it" }
        var n = 2
        while (f.exists()) f = File(dir, "$base ($n)$ext").also { n++ }
        return f
    }
}
