@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)

package com.tandem.app

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import android.text.format.DateUtils
import android.text.format.Formatter
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.layout.size
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.PriorityHigh
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.DeleteSweep
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.material.icons.rounded.PhoneAndroid
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Upload
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LargeFlexibleTopAppBar
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.tandem.shared.Msg

/** Recent files both ways (open or share what arrived) and clipboard history (copy here, or send to the Mac). */
@Composable
internal fun TransfersScreen(connected: Boolean, macName: String, actions: Actions) {
    val activity = LocalActivity.current!!
    val files by History.files.collectAsState()
    val clips by History.clips.collectAsState()
    val scrollBehavior = TopAppBarDefaults.exitUntilCollapsedScrollBehavior()
    var showSent by rememberSaveable { mutableStateOf(false) }

    fun ago(time: Long) = DateUtils.getRelativeTimeSpanString(time, System.currentTimeMillis(), DateUtils.MINUTE_IN_MILLIS).toString()
    fun open(intent: Intent) = runCatching { activity.startActivity(intent) }.onFailure { actions.say("No app can open this") }

    Scaffold(
        modifier = Modifier.fillMaxSize().nestedScroll(scrollBehavior.nestedScrollConnection),
        topBar = {
            LargeFlexibleTopAppBar(
                title = { Text("Transfers") },
                actions = {
                    if (files.isNotEmpty() || clips.isNotEmpty()) {
                        IconButton({ History.clear() }, shapes = IconButtonDefaults.shapes()) { Icon(Icons.Rounded.DeleteSweep, "Clear history") }
                    }
                },
                scrollBehavior = scrollBehavior,
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
            )
        },
        containerColor = MaterialTheme.colorScheme.surfaceContainer,
        contentWindowInsets = WindowInsets(0),
    ) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = 24.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item(key = "send") {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    FilledTonalButton(actions.pickFiles, enabled = connected, shapes = ButtonDefaults.shapes(), modifier = Modifier.weight(1f)) {
                        Icon(Icons.Rounded.UploadFile, null)
                        Text("  Send files")
                    }
                    FilledTonalButton(
                        { actions.say(if (Clip.sendCurrent(activity, auto = false)) "Copied to $macName" else "Nothing to copy") },
                        enabled = connected,
                        shapes = ButtonDefaults.shapes(),
                        modifier = Modifier.weight(1f),
                    ) {
                        Icon(Icons.Rounded.ContentPaste, null)
                        Text("  Copy to Mac")
                    }
                }
            }
            item(key = "files") {
                val received = files.filter { !it.sent }
                val sent = files.filter { it.sent }
                // Received and Sent as a segmented button row with counts.
                SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 20.dp)) {
                    listOf("Received (${received.size})", "Sent (${sent.size})").forEachIndexed { i, label ->
                        SegmentedButton(
                            selected = showSent == (i == 1),
                            onClick = { showSent = i == 1 },
                            shape = SegmentedButtonDefaults.itemShape(i, 2),
                            icon = { Icon(if (i == 0) Icons.Rounded.Download else Icons.Rounded.Upload, null, Modifier.size(18.dp)) },
                        ) { Text(label) }
                    }
                }
                val shown = if (showSent) sent else received
                if (shown.isEmpty()) {
                    StatePanel(
                        Tone.Idle,
                        if (showSent) Icons.Rounded.Upload else Icons.Rounded.Download,
                        if (showSent) "Nothing sent yet" else "Nothing received yet",
                        body = if (showSent) "Share a file, or use Send files, to transfer to $macName" else "Files $macName sends to this phone land in Downloads",
                        modifier = Modifier.padding(top = 12.dp),
                    )
                } else {
                    Group(
                        if (showSent) "Sent" else "Received",
                        shown.map { f ->
                            val uri = f.uri?.let(Uri::parse)
                            val retryable = f.status == "failed" && f.path != null && java.io.File(f.path).exists()
                            Item(
                                when (f.status) {
                                    "failed" -> Icons.Rounded.PriorityHigh
                                    "cancelled" -> Icons.Rounded.Close
                                    else -> if (f.sent) Icons.Rounded.Upload else Icons.Rounded.Download
                                },
                                if (f.sent) MaterialShapes.Arch else MaterialShapes.Bun,
                                f.name,
                                when (f.status) {
                                    "failed" -> "Didn't finish · ${ago(f.time)}"
                                    "cancelled" -> "Cancelled · ${ago(f.time)}"
                                    else -> "${Formatter.formatShortFileSize(activity, f.size)} · ${ago(f.time)}"
                                },
                                tone = when (f.status) {
                                    "failed" -> Tone.Error
                                    "cancelled" -> Tone.Idle
                                    else -> null
                                },
                                trailing = if (retryable) {
                                    {
                                        FilledTonalButton({
                                            open(
                                                Intent(activity, ShareActivity::class.java).setAction(ShareActivity.ACTION_RETRY)
                                                    .putExtra(ShareActivity.EXTRA_PATH, f.path)
                                                    .putExtra(ShareActivity.EXTRA_NAME, f.name)
                                                    .putExtra(ShareActivity.EXTRA_MIME, f.mime)
                                                    .putExtra(ShareActivity.EXTRA_TIME, f.time),
                                            )
                                        }, shapes = ButtonDefaults.shapes()) { Text("Retry") }
                                    }
                                } else if (uri != null) {
                                    {
                                        Row {
                                            IconButton({
                                                if (!Opener.open(activity, uri, f.mime, f.name)) actions.say("No app can open this")
                                            }) { Icon(Icons.AutoMirrored.Rounded.OpenInNew, "Open") }
                                            IconButton({
                                                open(
                                                    Intent.createChooser(
                                                        Intent(Intent.ACTION_SEND).setType(f.mime).putExtra(Intent.EXTRA_STREAM, uri)
                                                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
                                                        null,
                                                    ),
                                                )
                                            }) { Icon(Icons.Rounded.Share, "Share") }
                                        }
                                    }
                                } else {
                                    null
                                },
                            ) {
                                if (uri != null) if (!Opener.open(activity, uri, f.mime, f.name)) actions.say("No app can open this")
                            }
                        },
                    )
                }
            }
            item(key = "clips") {
                if (clips.isEmpty()) {
                    StatePanel(
                        Tone.Idle, Icons.Rounded.ContentPaste, "Copy something on either device",
                        body = "Copy on one, paste on the other",
                        modifier = Modifier.padding(top = 12.dp),
                    )
                } else {
                    Group(
                        "Clipboard",
                        clips.map { c ->
                            Item(
                                if (c.fromMac) Icons.Rounded.LaptopMac else Icons.Rounded.PhoneAndroid,
                                if (c.fromMac) MaterialShapes.Cookie6Sided else MaterialShapes.Pill,
                                c.text.lineSequence().first().take(120),
                                "${if (c.fromMac) "From $macName" else "From this phone"} · ${ago(c.time)}",
                                trailing = {
                                    Row {
                                        IconButton({
                                            activity.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Tandem", c.text))
                                        }) { Icon(Icons.Rounded.ContentCopy, "Copy") }
                                        if (connected) {
                                            IconButton({
                                                Link.send(Msg.Clipboard(c.text))
                                                actions.say("Copied to $macName")
                                            }) { Icon(Icons.AutoMirrored.Rounded.Send, "Send to $macName") }
                                        }
                                    }
                                },
                            ) {
                                activity.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Tandem", c.text))
                            }
                        },
                    )
                }
            }
        }
    }
}
