package com.tandem.app

import android.app.ActivityOptions
import android.app.Notification
import android.app.NotificationManager
import android.app.RemoteInput
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Base64
import androidx.core.app.NotificationCompat
import com.tandem.shared.Msg
import com.tandem.shared.NotifAction
import java.io.ByteArrayOutputStream

/**
 * Mirrors the phone's notifications to the Mac and carries out replies, actions and
 * dismissals coming back. The system keeps this service bound while access is granted,
 * which also helps keep the app's process (and the [Link]) alive.
 */
class NotificationListener : NotificationListenerService() {

    companion object {
        @Volatile var instance: NotificationListener? = null
    }

    private val seen: MutableSet<String> = java.util.concurrent.ConcurrentHashMap.newKeySet()

    override fun onListenerConnected() {
        instance = this
        Link.start(applicationContext)
        LinkService.start(applicationContext)
        Controls.watchMedia()
        sendAll()
    }

    override fun onListenerDisconnected() {
        instance = null
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        WhatsAppCalls.posted(sbn) // Calls are ongoing notifications, so they're seen before the filter below.
        if (!relevant(sbn)) return
        val update = !seen.add(sbn.key)
        val alertOnce = sbn.notification.flags and Notification.FLAG_ONLY_ALERT_ONCE != 0
        send(sbn, silent = (update && alertOnce) || lowImportance(sbn))
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        WhatsAppCalls.removed(sbn)
        seen.remove(sbn.key)
        Link.send(Msg.NotifRemoved(sbn.key))
    }

    /** Sends every current notification silently, e.g. right after the Mac connects. */
    fun sendAll() {
        val active = runCatching { activeNotifications }.getOrNull() ?: return
        active.filter(::relevant).sortedBy { it.postTime }.forEach {
            seen.add(it.key)
            send(it, silent = true)
        }
    }

    /** Re-evaluates active notifications after the user toggles the master or per-app switches. */
    fun syncFilter() {
        val active = runCatching { activeNotifications }.getOrNull() ?: return
        if (!NotifPrefs.isEnabled(this)) {
            active.forEach { sbn ->
                if (seen.remove(sbn.key)) Link.send(Msg.NotifRemoved(sbn.key))
            }
            return
        }
        active.sortedBy { it.postTime }.forEach { sbn ->
            if (!relevant(sbn)) {
                if (seen.remove(sbn.key)) Link.send(Msg.NotifRemoved(sbn.key))
            } else if (seen.add(sbn.key)) {
                send(sbn, silent = true)
            }
        }
    }

    private fun relevant(sbn: StatusBarNotification): Boolean {
        val n = sbn.notification
        return sbn.packageName != packageName &&
            NotifPrefs.isAllowed(this, sbn.packageName) &&
            !sbn.isOngoing &&
            sbn.isClearable &&
            n.flags and Notification.FLAG_GROUP_SUMMARY == 0
    }

    private fun lowImportance(sbn: StatusBarNotification): Boolean {
        val ranking = Ranking()
        return currentRanking.getRanking(sbn.key, ranking) &&
            ranking.importance < NotificationManager.IMPORTANCE_DEFAULT
    }

    private fun send(sbn: StatusBarNotification, silent: Boolean) {
        val n = sbn.notification
        val extras = n.extras
        val pkg = sbn.packageName

        if (pkg !in Link.sentIcons) {
            runCatching { packageManager.getApplicationIcon(pkg) }.getOrNull()?.let {
                Link.sentIcons.add(pkg)
                Link.send(Msg.AppIcon(pkg, it.toPngBase64(96)))
            }
        }

        val messaging = NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(n)
        val title: String
        val text: String
        val latest: String // the newest message alone, for security codes
        if (messaging != null && messaging.messages.isNotEmpty()) {
            val group = messaging.isGroupConversation
            title = (messaging.conversationTitle ?: extras.getCharSequence(Notification.EXTRA_TITLE) ?: "").toString()
            text = messaging.messages.takeLast(3).joinToString("\n") { m ->
                val who = m.person?.name
                if (group && who != null) "$who: ${m.text}" else m.text.toString()
            }
            latest = messaging.messages.last().text?.toString().orEmpty()
        } else {
            val rawTitle = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
            val bigTitle = extras.getCharSequence(Notification.EXTRA_TITLE_BIG)?.toString() ?: ""
            val rawText = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString() ?: ""
            val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString() ?: ""
            val inboxLines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
                ?.mapNotNull { it?.toString()?.takeIf(String::isNotBlank) }
                .orEmpty()
            title = rawTitle.ifBlank { bigTitle }
            text = when {
                bigText.isNotBlank() -> bigText
                rawText.isNotBlank() -> rawText
                inboxLines.isNotEmpty() -> inboxLines.take(3).joinToString("\n")
                else -> ""
            }
            // Combine subject, expanded snippet, and newest InboxStyle line so email OTPs
            // (Gmail, Outlook, Proton, etc.) are always caught even when subject and body split.
            latest = listOfNotNull(
                bigTitle.takeIf { it.isNotBlank() && it != title },
                rawText.takeIf { it.isNotBlank() && !bigText.contains(it) },
                bigText.takeIf { it.isNotBlank() },
                inboxLines.firstOrNull()?.takeIf { !bigText.contains(it) && it != rawText },
            ).joinToString("\n")
        }
        // A one-time code goes first, so the Mac shows its code card instead of a plain one.
        if (!silent) SecurityCodes.check(this, sbn, title, latest, appLabel(pkg))
        if (title.isBlank() && text.isBlank()) return

        val picture = n.getLargeIcon()?.loadDrawable(this)?.toPngBase64(128)
        val actions = n.actions.orEmpty().mapIndexedNotNull { i, a ->
            val label = a.title?.toString() ?: return@mapIndexedNotNull null
            NotifAction(i, label, reply = a.remoteInputs?.any { it.allowFreeFormInput } == true)
        }
        Link.send(
            Msg.Notif(
                key = sbn.key,
                pkg = pkg,
                app = appLabel(pkg),
                title = title,
                text = text,
                time = sbn.postTime,
                picture = picture,
                actions = actions,
                silent = silent,
                conversation = messaging != null,
            ),
        )
    }

    /** index -1 = the notification's own tap action. */
    fun act(key: String, index: Int, reply: String?) {
        val sbn = runCatching { activeNotifications }.getOrNull()?.firstOrNull { it.key == key } ?: return
        val n = sbn.notification
        val options = ActivityOptions.makeBasic().apply {
            if (Build.VERSION.SDK_INT >= 36) {
                setPendingIntentBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOW_ALWAYS)
            } else if (Build.VERSION.SDK_INT >= 34) {
                @Suppress("DEPRECATION")
                setPendingIntentBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
            }
        }.toBundle()
        runCatching {
            if (index < 0) {
                n.contentIntent?.send(this, 0, null, null, null, null, options)
                if (n.flags and Notification.FLAG_AUTO_CANCEL != 0) cancelNotification(key)
                return
            }
            val action = n.actions?.getOrNull(index) ?: return
            val inputs = action.remoteInputs
            if (reply != null && inputs != null && inputs.isNotEmpty()) {
                val results = Bundle().apply { inputs.forEach { putCharSequence(it.resultKey, reply) } }
                val fill = Intent().addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
                RemoteInput.addResultsToIntent(inputs, fill, results)
                action.actionIntent.send(this, 0, fill, null, null, null, options)
            } else {
                action.actionIntent.send(this, 0, null, null, null, null, options)
            }
        }
    }

    /**
     * Answers, declines or hangs up a call through its notification (CallStyle's intents,
     * else the action with that title). which: "answer", "decline", "hangup".
     */
    fun callIntent(key: String, which: String) {
        val n = runCatching { activeNotifications }.getOrNull()?.firstOrNull { it.key == key }?.notification ?: return
        val extra = when (which) {
            "answer" -> "android.answerIntent"
            "decline" -> "android.declineIntent"
            else -> "android.hangUpIntent"
        }
        @Suppress("DEPRECATION")
        val intent = n.extras.getParcelable<android.app.PendingIntent>(extra)
            ?: n.actions?.firstOrNull { a ->
                val t = a.title?.toString()?.lowercase().orEmpty()
                when (which) {
                    "answer" -> t.contains("answer") || t.contains("accept")
                    "decline" -> t.contains("decline") || t.contains("reject")
                    else -> t.contains("hang") || t.contains("end")
                }
            }?.actionIntent
            ?: return
        val options = ActivityOptions.makeBasic().apply {
            if (Build.VERSION.SDK_INT >= 36) {
                setPendingIntentBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOW_ALWAYS)
            }
        }.toBundle()
        runCatching { intent.send(this, 0, null, null, null, null, options) }
            .onFailure { android.util.Log.w("TandemCalls", "call $which: $it") }
    }

    private fun appLabel(pkg: String): String = runCatching {
        packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString()
    }.getOrDefault(pkg)
}

fun Drawable.toPngBase64(size: Int): String {
    val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bitmap)
    setBounds(0, 0, size, size)
    draw(canvas)
    val bytes = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
    bitmap.recycle()
    return Base64.encodeToString(bytes, Base64.NO_WRAP)
}
