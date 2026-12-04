package com.tandem.app

import android.app.Notification
import android.content.Context
import android.service.notification.StatusBarNotification
import com.tandem.shared.Msg
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json

/**
 * WhatsApp calls, for the Mac's call history and call card. WhatsApp has no call-log API,
 * so this follows its call notifications: incoming (ringing), ongoing (with a timer once
 * connected), outgoing ("Calling…"), and missed. Kept on the phone, newest first.
 */
object WhatsAppCalls {
    private val PACKAGES = setOf("com.whatsapp", "com.whatsapp.w4b")
    private const val KEEP = 100

    private class Live(val key: String, val name: String, val video: Boolean, val incoming: Boolean, val start: Long) {
        var connectedAt: Long? = null
    }

    private lateinit var app: Context
    private var live: Live? = null
    private val main = android.os.Handler(android.os.Looper.getMainLooper())
    private val watch = object : Runnable {
        override fun run() = check()
    }

    private fun debug(text: String) = Link.send(Msg.Debug("whatsapp: $text"))
    private val history = ArrayDeque<Msg.RecentCall>()
    private val json = Json { ignoreUnknownKeys = true }

    /** The live call's notification, to answer / decline / hang up through it. */
    val liveKey: String? get() = live?.key

    fun start(c: Context) {
        app = c.applicationContext
        val saved = app.getSharedPreferences("tandem", 0).getString("wa_calls", null) ?: return
        runCatching { history.addAll(json.decodeFromString(ListSerializer(Msg.RecentCall.serializer()), saved)) }
    }

    fun recents(): List<Msg.RecentCall> = history.toList()

    /** A notification was posted or updated. Returns true if it was a WhatsApp call event. */
    fun posted(sbn: StatusBarNotification): Boolean {
        if (sbn.packageName !in PACKAGES || !::app.isInitialized) return false
        val n = sbn.notification
        val title = n.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim() ?: return false
        val text = n.extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
        val video = text.contains("video", ignoreCase = true)
        val now = System.currentTimeMillis()

        if (n.category == Notification.CATEGORY_CALL) {
            val type = n.extras.getInt(Notification.EXTRA_CALL_TYPE, 0)
            debug("call notification type=$type ongoing=${n.flags and Notification.FLAG_ONGOING_EVENT != 0} timer=${n.extras.getBoolean(Notification.EXTRA_SHOW_CHRONOMETER)} same=${live?.key == sbn.key} video=$video")
            val incoming = type == Notification.CallStyle.CALL_TYPE_INCOMING ||
                (type == 0 && text.contains("incoming", ignoreCase = true))
            var l = live
            if (l == null || l.key != sbn.key) {
                l = Live(sbn.key, title, video, incoming, now)
                live = l
            }
            // Connected: the notification shows a running timer from when the call began.
            val timer = n.extras.getBoolean(Notification.EXTRA_SHOW_CHRONOMETER) ||
                (n.flags and Notification.FLAG_ONGOING_EVENT != 0 && !incoming && !text.contains("calling", true) && !text.contains("ringing", true))
            if (!incoming && timer && l.connectedAt == null) l.connectedAt = if (n.`when` in 1..now) n.`when` else now
            val state = when {
                incoming -> "ringing"
                l.connectedAt != null -> "active"
                l.incoming -> "active" // Answered: it became an ongoing call.
                else -> "dialing"
            }
            if (state == "active" && l.connectedAt == null) l.connectedAt = now
            Calls.thirdParty(Msg.CallState(state, null, l.name, l.connectedAt ?: l.start, app = "whatsapp", video = l.video))
            main.removeCallbacks(watch)
            main.postDelayed(watch, 3000)
            return true
        }
        if (live != null) debug("other notification while in a call: category=${n.category} ongoing=${n.flags and Notification.FLAG_ONGOING_EVENT != 0}")

        // "Missed voice call" / "Missed video call" (one per caller; summaries are skipped).
        if (text.startsWith("Missed", ignoreCase = true) && !title.equals("WhatsApp", ignoreCase = true)) {
            val dup = history.firstOrNull()?.let { it.name == title && it.type == "missed" && now - it.at < 120_000 } == true
            if (!dup) add(Msg.RecentCall("", title, "missed", n.`when`.takeIf { it > 0 } ?: now, 0, "whatsapp", video))
            return true
        }
        return false
    }

    /** A notification went away: if it was the live call's, the call ended. */
    fun removed(sbn: StatusBarNotification) {
        val l = live ?: return
        if (sbn.packageName in PACKAGES) debug("removed: same=${sbn.key == l.key}")
        if (sbn.key != l.key) return
        end(l)
    }

    /**
     * While a call is live, every 3 s: it's over once WhatsApp's call notification is gone
     * (or no longer a call), or, after it connected, once the phone's audio leaves call mode.
     */
    private fun check() {
        val l = live ?: return
        val sbn = runCatching { NotificationListener.instance?.activeNotifications?.firstOrNull { it.key == l.key } }.getOrNull()
        val stillCall = sbn?.notification?.category == Notification.CATEGORY_CALL
        val mode = app.getSystemService(android.media.AudioManager::class.java)?.mode
        val inCall = mode == android.media.AudioManager.MODE_IN_COMMUNICATION || mode == android.media.AudioManager.MODE_IN_CALL ||
            mode == android.media.AudioManager.MODE_RINGTONE
        val connected = l.connectedAt
        if (!stillCall || (connected != null && System.currentTimeMillis() - connected > 8000 && !inCall)) {
            debug("ended by check: notification=${sbn != null} call=$stillCall mode=$mode")
            end(l)
        } else {
            main.postDelayed(watch, 3000)
        }
    }

    private fun end(l: Live) {
        if (live !== l) return
        main.removeCallbacks(watch)
        live = null
        val now = System.currentTimeMillis()
        val connected = l.connectedAt
        val type = when {
            l.incoming && connected == null -> "missed"
            l.incoming -> "in"
            else -> "out"
        }
        add(Msg.RecentCall("", l.name, type, l.start, connected?.let { (now - it) / 1000 } ?: 0, "whatsapp", l.video))
        Calls.thirdParty(Msg.CallState("idle", app = "whatsapp"))
    }

    private fun add(r: Msg.RecentCall) {
        history.addFirst(r)
        while (history.size > KEEP) history.removeLast()
        app.getSharedPreferences("tandem", 0).edit()
            .putString("wa_calls", json.encodeToString(ListSerializer(Msg.RecentCall.serializer()), history.toList())).apply()
        Calls.recentsChanged()
    }
}
