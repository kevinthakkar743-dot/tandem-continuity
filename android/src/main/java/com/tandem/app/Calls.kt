package com.tandem.app

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.CallLog
import android.provider.ContactsContract
import android.telecom.TelecomManager
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import com.tandem.shared.Msg

/**
 * Calls on the Mac (PLAN.md v1.7): the phone's contacts and recent calls for the Mac's
 * dialer, the call happening right now (ringing / dialing / active), and the Mac's
 * commands: place a call, answer, end, silence. The call itself stays on the phone.
 */
@SuppressLint("MissingPermission") // Each use checks [has] first.
object Calls {
    val permissions = listOf(
        Manifest.permission.READ_CONTACTS,
        Manifest.permission.READ_CALL_LOG,
        Manifest.permission.READ_PHONE_STATE,
        Manifest.permission.CALL_PHONE,
        Manifest.permission.ANSWER_PHONE_CALLS,
    )

    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())
    private var listening = false
    private var current = Msg.CallState("idle")
    /** The number this Mac just asked to dial, so the next off-hook reads as "dialing". */
    private var dialingNumber: String? = null

    private fun has(p: String) = app.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    fun start(c: Context) {
        app = c.applicationContext
        WhatsAppCalls.start(app)
        listen()
        val sendContacts = Runnable { if (Link.connected) sendContacts() }
        runCatching {
            app.contentResolver.registerContentObserver(ContactsContract.Contacts.CONTENT_URI, true, object : ContentObserver(main) {
                override fun onChange(selfChange: Boolean) {
                    main.removeCallbacks(sendContacts)
                    main.postDelayed(sendContacts, 3000) // Edits come in bursts.
                }
            })
        }
    }

    /** Call state changes, on the main thread. The caller comes from the Phone app's notification. */
    private fun listen() {
        if (listening || !has(Manifest.permission.READ_PHONE_STATE)) return
        val tm = app.getSystemService(TelephonyManager::class.java) ?: return
        runCatching {
            tm.registerTelephonyCallback(app.mainExecutor, object : TelephonyCallback(), TelephonyCallback.CallStateListener {
                override fun onCallStateChanged(state: Int) = changed(state, null)
            })
            listening = true
        }.onFailure { android.util.Log.w("TandemCalls", "listen: $it") }
    }

    /** Who's calling, from the Phone app's incoming / ongoing call notification. */
    private fun callerFromNotification(): String? = runCatching {
        NotificationListener.instance?.activeNotifications
            ?.filter { it.notification.category == android.app.Notification.CATEGORY_CALL }
            ?.maxByOrNull { it.postTime }
            ?.notification?.extras?.getCharSequence(android.app.Notification.EXTRA_TITLE)?.toString()
    }.getOrNull()

    private fun changed(state: Int, number: String?) {
        android.util.Log.i("TandemCalls", "call state $state")
        val now = System.currentTimeMillis()
        val num = number?.takeIf { it.isNotBlank() } ?: current.number ?: dialingNumber
        current = when (state) {
            TelephonyManager.CALL_STATE_RINGING -> {
                // The Phone app's notification shows the caller a moment after the ring starts.
                main.postDelayed({
                    val who = callerFromNotification()
                    if (current.state == "ringing" && who != null && who != current.name) {
                        current = current.copy(name = who)
                        Link.send(current)
                    }
                }, 700)
                Msg.CallState("ringing", num, nameFor(num) ?: callerFromNotification(), now)
            }
            TelephonyManager.CALL_STATE_OFFHOOK -> {
                val wasRinging = current.state == "ringing"
                val outgoing = !wasRinging && current.state != "active"
                // An answered call keeps its start; a dialed one becomes "active" when it connects (the Mac sees it as on call).
                Msg.CallState(if (outgoing && dialingNumber != null) "dialing" else "active", num, nameFor(num) ?: current.name ?: callerFromNotification(), now)
            }
            else -> {
                dialingNumber = null
                // The call log updates a moment after the call ends.
                main.postDelayed({ if (Link.connected) sendRecents() }, 2500)
                Msg.CallState("idle")
            }
        }
        Link.send(current)
    }

    /** On every new link. */
    fun sendAll() {
        if (!::app.isInitialized) return
        main.post {
            listen() // The listener needs the main looper.
            refresh()
        }
        Thread {
            sendContacts()
            sendRecents()
        }.start()
    }

    /** What the phone says now, in case an update was missed: no call means idle. */
    @SuppressLint("MissingPermission")
    private fun refresh() {
        val inCall = runCatching { app.getSystemService(TelecomManager::class.java)?.isInCall }.getOrNull()
        if (inCall == false && current.state != "idle") {
            current = Msg.CallState("idle")
            dialingNumber = null
        }
        Link.send(current)
    }

    /** A call from another app (WhatsApp), unless a phone call is going on. */
    fun thirdParty(state: Msg.CallState) = main.post {
        if (current.app == null && current.state != "idle") return@post
        current = if (state.state == "idle") Msg.CallState("idle") else state
        Link.send(current)
    }

    /** WhatsApp's history changed: send the merged recents. */
    fun recentsChanged() = main.post { if (Link.connected) Thread { sendRecents() }.start() }

    fun handle(cmd: Msg.CallCmd) = main.post {
        val telecom = app.getSystemService(TelecomManager::class.java) ?: return@post
        // A WhatsApp call is answered and ended through its notification.
        val waKey = WhatsAppCalls.liveKey
        if (current.app == "whatsapp" && waKey != null && cmd.action in setOf("answer", "end")) {
            val which = if (cmd.action == "answer") "answer" else if (current.state == "ringing") "decline" else "hangup"
            NotificationListener.instance?.callIntent(waKey, which)
            return@post
        }
        runCatching {
            when (cmd.action) {
                "wa_call" -> {
                    val id = cmd.dataId ?: return@post
                    val mime = "vnd.android.cursor.item/vnd.com.whatsapp." + if (cmd.video) "video.call" else "voip.call"
                    app.startActivity(
                        Intent(Intent.ACTION_VIEW).setDataAndType(Uri.parse("content://com.android.contacts/data/$id"), mime)
                            .setPackage("com.whatsapp").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                }
                "dial" -> {
                    val number = cmd.number?.filter { it.isDigit() || it == '+' || it == '*' || it == '#' } ?: return@post
                    if (!has(Manifest.permission.CALL_PHONE)) return@post
                    dialingNumber = number
                    telecom.placeCall(Uri.fromParts("tel", number, null), null)
                    // The phone may take a moment to go off-hook: show "Calling…" on the Mac now.
                    current = Msg.CallState("dialing", number, nameFor(number), System.currentTimeMillis())
                    Link.send(current)
                }
                "answer" -> if (has(Manifest.permission.ANSWER_PHONE_CALLS)) telecom.acceptRingingCall()
                "end" -> if (has(Manifest.permission.ANSWER_PHONE_CALLS)) {
                    @Suppress("DEPRECATION") telecom.endCall()
                }
                "silence" -> telecom.silenceRinger()
            }
        }.onFailure { android.util.Log.w("TandemCalls", "${cmd.action}: $it") }
        // Whatever happened, tell the Mac the real state shortly after.
        main.postDelayed({ refresh() }, 1500)
    }

    private fun sendContacts() {
        if (!has(Manifest.permission.READ_CONTACTS)) return
        val byContact = LinkedHashMap<Long, Triple<String, Boolean, MutableList<Msg.ContactNumber>>>()
        runCatching {
            app.contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                arrayOf(
                    ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
                    ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME_PRIMARY,
                    ContactsContract.CommonDataKinds.Phone.NUMBER,
                    ContactsContract.CommonDataKinds.Phone.TYPE,
                    ContactsContract.CommonDataKinds.Phone.LABEL,
                    ContactsContract.CommonDataKinds.Phone.STARRED,
                ),
                null, null, ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME_PRIMARY + " COLLATE LOCALIZED ASC",
            )?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getLong(0)
                    val name = c.getString(1) ?: continue
                    val number = c.getString(2) ?: continue
                    val label = ContactsContract.CommonDataKinds.Phone.getTypeLabel(app.resources, c.getInt(3), c.getString(4)).toString()
                    val entry = byContact.getOrPut(id) { Triple(name, c.getInt(5) == 1, mutableListOf()) }
                    // The same number saved twice (formatting differs) shows once.
                    val digits = number.filter { it.isDigit() }
                    if (entry.third.none { n -> n.number.filter { it.isDigit() } == digits }) entry.third += Msg.ContactNumber(number, label)
                }
            }
        }
        // WhatsApp's "Voice call" / "Video call" entries, per contact.
        val waVoice = HashMap<Long, Long>()
        val waVideo = HashMap<Long, Long>()
        runCatching {
            app.contentResolver.query(
                ContactsContract.Data.CONTENT_URI,
                arrayOf(ContactsContract.Data._ID, ContactsContract.Data.CONTACT_ID, ContactsContract.Data.MIMETYPE),
                ContactsContract.Data.MIMETYPE + " IN (?, ?)",
                arrayOf("vnd.android.cursor.item/vnd.com.whatsapp.voip.call", "vnd.android.cursor.item/vnd.com.whatsapp.video.call"),
                null,
            )?.use { c ->
                while (c.moveToNext()) {
                    val target = if (c.getString(2).endsWith("video.call")) waVideo else waVoice
                    target.putIfAbsent(c.getLong(1), c.getLong(0))
                }
            }
        }
        Link.send(Msg.Contacts(byContact.map { (id, v) -> Msg.Contact(v.first, v.third, v.second, waVoice[id], waVideo[id]) }))
    }

    private fun sendRecents() {
        if (!has(Manifest.permission.READ_CALL_LOG)) return
        val list = mutableListOf<Msg.RecentCall>()
        runCatching {
            app.contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                arrayOf(CallLog.Calls.NUMBER, CallLog.Calls.CACHED_NAME, CallLog.Calls.TYPE, CallLog.Calls.DATE, CallLog.Calls.DURATION),
                null, null, CallLog.Calls.DATE + " DESC",
            )?.use { c ->
                while (c.moveToNext() && list.size < 60) {
                    val type = when (c.getInt(2)) {
                        CallLog.Calls.INCOMING_TYPE -> "in"
                        CallLog.Calls.OUTGOING_TYPE -> "out"
                        CallLog.Calls.MISSED_TYPE -> "missed"
                        CallLog.Calls.REJECTED_TYPE, CallLog.Calls.BLOCKED_TYPE -> "rejected"
                        else -> "in"
                    }
                    list += Msg.RecentCall(c.getString(0) ?: "", c.getString(1)?.takeIf { it.isNotBlank() }, type, c.getLong(3), c.getLong(4))
                }
            }
        }
        Link.send(Msg.Recents((list + WhatsAppCalls.recents()).sortedByDescending { it.at }.take(100)))
    }

    private fun nameFor(number: String?): String? {
        if (number.isNullOrBlank() || !has(Manifest.permission.READ_CONTACTS)) return null
        return runCatching {
            app.contentResolver.query(
                Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(number)),
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME), null, null, null,
            )?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
        }.getOrNull()
    }
}
