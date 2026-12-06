package com.tandem.app

import android.content.Context
import android.os.Build
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import com.tandem.shared.Msg
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

/**
 * One-time codes in new notifications (texts, emails, app messages), sent to the Mac as
 * `security_code` so it can offer Copy / Fill. Never logged.
 *
 * Android 15+ may hide a code from notification listeners like this one ("sensitive
 * content"); then the hotspot helper, which runs as the shell user, reads the notification's
 * full text instead.
 */
object SecurityCodes {
    /** Words that say a number is a code. A notification without one is never read for codes. */
    private val keyword = Regex(
        "(?i)(\\bcode\\b|\\bcodes\\b|\\botp\\b|\\bmfa\\b|one[- ]?time|single[- ]?use|verif|passcode|\\bpin\\b|security|log ?in|sign ?in|2fa|two[- ]?(factor|step)|" +
            "authenticat|confirm|password|temporary|access code|magic code|enter this|código|codice|kód|bestätigung|vérification|验证码|인증)",
    )

    /**
     * Code-like numbers: 4-8 digits, "123 456" / "123-456", or "G-123456" (prefix dropped).
     * Not part of a longer number, an amount, a time, a date or a link.
     */
    private val candidate = Regex(
        "(?<![\\p{L}\\d$€£₹¥.,:/#+-])(?:\\p{Lu}{1,3}-)?(\\d{3}[ -]\\d{3}|\\d{4,8})(?![\\d%]|[.,:/]\\d|[ -]\\d)",
    )

    private var lastSent: Pair<String, Long>? = null

    /** The code in [title] / [text], if they read like a code message; null otherwise. */
    fun find(title: String, text: String): String? {
        val body = "$text\n$title"
        val words = keyword.findAll(body).map { it.range.first }.toList()
        if (words.isEmpty()) return null
        val best = candidate.findAll(body).mapNotNull { m ->
            val digits = m.groupValues[1].filter(Char::isDigit)
            if (digits.length == 4 && digits.toInt() in 1900..2099 && !body.contains(Regex("(?i)(code|otp|pin)[^\\d]{0,20}$digits"))) return@mapNotNull null
            val distance = words.minOf { kotlin.math.abs(it - m.range.first) }
            if (distance > 220) return@mapNotNull null
            // Nearest a code word wins; six digits break ties (the common length).
            Triple(digits, distance, if (digits.length == 6) 0 else 1)
        }.minWithOrNull(compareBy({ it.second / 20 }, { it.third }, { it.second }))
        return best?.first
    }

    /** Called for each new notification the Mac will see (before it's sent). */
    fun check(listener: NotificationListenerService, sbn: StatusBarNotification, title: String, latest: String, app: String) {
        val code = find(title, latest)
        if (code != null) return send(code, sbn, title, app)
        if (!hidden(listener, sbn)) return
        // Android hid the text from Tandem: ask the helper for it (off the main thread).
        val c: Context = listener.applicationContext
        Link.scope.launch(Dispatchers.IO) {
            val full = HotspotHelper.notificationText(c, sbn.key) ?: return@launch
            find(title, full)?.let { send(it, sbn, title, app) }
        }
    }

    private fun hidden(listener: NotificationListenerService, sbn: StatusBarNotification): Boolean {
        if (Build.VERSION.SDK_INT < 35) return false
        val r = NotificationListenerService.Ranking()
        // Ranking.hasSensitiveContent() isn't in the public SDK stubs: look it up by name.
        return runCatching {
            listener.currentRanking.getRanking(sbn.key, r) &&
                NotificationListenerService.Ranking::class.java.getMethod("hasSensitiveContent").invoke(r) == true
        }.getOrDefault(false)
    }

    @Synchronized
    private fun send(code: String, sbn: StatusBarNotification, title: String, app: String) {
        val now = System.currentTimeMillis()
        val last = lastSent
        if (last != null && last.first == code && now - last.second < 180_000) return // an update of the same message
        lastSent = code to now
        Link.send(Msg.SecurityCode(code = code, key = sbn.key, pkg = sbn.packageName, app = app, title = title))
    }
}
