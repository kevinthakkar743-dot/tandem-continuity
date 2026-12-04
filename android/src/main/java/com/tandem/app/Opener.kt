package com.tandem.app

import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import java.io.File

/**
 * Opens a transferred file in the app for its type. Files saved to Download/Tandem have a
 * "downloads" address that viewers like Google Photos don't recognise, which left a generic
 * Google app as the only taker. So: photos, videos and music open by their media-library
 * address (what Photos and players expect); everything else through Tandem's own file link
 * with the right type (what PDF viewers, Docs, Sheets and the rest accept).
 */
object Opener {
    private const val AUTHORITY = "com.tandem.app.files"

    fun intent(c: Context, uri: Uri, mime: String?, name: String? = null): Intent {
        val type = typeOf(mime, name ?: uri.lastPathSegment)
        val target = when {
            uri.authority != MediaStore.AUTHORITY -> uri // Someone else's (e.g. the file you shared): keep it.
            type.startsWith("image/") -> ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, ContentUris.parseId(uri))
            type.startsWith("video/") -> ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, ContentUris.parseId(uri))
            type.startsWith("audio/") -> ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, ContentUris.parseId(uri))
            else -> path(c, uri)?.let { runCatching { FileProvider.getUriForFile(c, AUTHORITY, File(it)) }.getOrNull() } ?: uri
        }
        return Intent(Intent.ACTION_VIEW).setDataAndType(target, type)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    /** Opens it; if no app takes that type, offers every app that can. */
    fun open(c: Context, uri: Uri, mime: String?, name: String? = null): Boolean {
        val i = intent(c, uri, mime, name)
        return runCatching { c.startActivity(i) }.recoverCatching {
            c.startActivity(Intent.createChooser(i.setType("*/*").setData(i.data), null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }.isSuccess
    }

    /** The real type: what we were told, unless it's missing or generic; then from the name. */
    private fun typeOf(mime: String?, name: String?): String {
        if (!mime.isNullOrBlank() && mime != "application/octet-stream") return mime
        val ext = name?.substringAfterLast('.', "")?.lowercase().orEmpty()
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: mime?.ifBlank { null } ?: "application/octet-stream"
    }

    /** Where the file is on disk (readable with All files access). */
    private fun path(c: Context, uri: Uri): String? = runCatching {
        @Suppress("DEPRECATION")
        c.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DATA), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
    }.getOrNull()
}
