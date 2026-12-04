package com.tandem.app

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File

/** Recent files and clipboard text that crossed the link, kept in a small JSON file for the Transfers screen. */
object History {
    @Serializable
    data class FileEntry(
        val name: String,
        val size: Long,
        val time: Long,
        val sent: Boolean,
        val uri: String?,
        val mime: String,
        /** "done", "failed" (a send that didn't finish; [path] keeps a copy for Retry) or "cancelled". */
        val status: String = "done",
        val path: String? = null,
    )

    @Serializable
    data class ClipEntry(val text: String, val time: Long, val fromMac: Boolean, val imagePath: String? = null)

    @Serializable
    private data class Saved(val files: List<FileEntry> = emptyList(), val clips: List<ClipEntry> = emptyList())

    private const val KEEP = 40
    private val json = Json { ignoreUnknownKeys = true }
    private var file: File? = null

    private val _files = MutableStateFlow<List<FileEntry>>(emptyList())
    private val _clips = MutableStateFlow<List<ClipEntry>>(emptyList())
    val files: StateFlow<List<FileEntry>> = _files
    val clips: StateFlow<List<ClipEntry>> = _clips

    @Synchronized
    fun load(c: Context) {
        if (file != null) return
        val f = File(c.filesDir, "history.json")
        file = f
        runCatching { json.decodeFromString(Saved.serializer(), f.readText()) }.getOrNull()?.let {
            _files.value = it.files
            _clips.value = it.clips
        }
    }

    fun addFile(name: String, size: Long, sent: Boolean, uri: String?, mime: String, status: String = "done", path: String? = null) {
        val dropped = (listOf(FileEntry(name, size, System.currentTimeMillis(), sent, uri, mime, status, path)) + _files.value)
        _files.value = dropped.take(KEEP)
        dropped.drop(KEEP).forEach { it.path?.let { p -> File(p).delete() } }
        save()
    }

    /** A retried send finished (or failed again): update its row instead of adding one. */
    fun setStatus(time: Long, status: String) {
        _files.value = _files.value.map {
            if (it.time != time) it else {
                if (status != "failed") it.path?.let { p -> File(p).delete() }
                it.copy(status = status, path = if (status == "failed") it.path else null)
            }
        }
        save()
    }

    fun addClip(text: String, fromMac: Boolean, imagePath: String? = null) {
        if (imagePath == null && _clips.value.firstOrNull()?.let { it.imagePath == null && it.text == text } == true) return
        val filtered = if (imagePath != null) _clips.value.filter { it.imagePath != imagePath } else _clips.value.filter { it.imagePath != null || it.text != text }
        _clips.value = (listOf(ClipEntry(text.take(4000), System.currentTimeMillis(), fromMac, imagePath)) + filtered).take(KEEP)
        save()
    }

    fun clear() {
        _files.value.forEach { it.path?.let { p -> File(p).delete() } }
        _clips.value.forEach { it.imagePath?.let { p -> File(p).delete() } }
        _files.value = emptyList()
        _clips.value = emptyList()
        save()
    }

    private fun save() {
        val f = file ?: return
        val snapshot = Saved(_files.value, _clips.value)
        Link.scope.launch { synchronized(this@History) { runCatching { f.writeText(json.encodeToString(Saved.serializer(), snapshot)) } } }
    }
}
