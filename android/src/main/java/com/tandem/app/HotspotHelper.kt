package com.tandem.app

import android.content.Context
import java.net.InetSocketAddress
import java.net.Socket

/**
 * The hotspot helper the Mac starts on this phone over adb (it runs as the shell user,
 * which may switch the hotspot). It keeps running when adb drops, e.g. the moment the Mac
 * moves onto the hotspot, so on/off keeps working: the Mac asks over the link, this app
 * asks the helper on loopback with the key the Mac gave it.
 */
object HotspotHelper {
    private const val PORT = 47809

    /** Lock, screenshot or mirror for the Mac (see [com.tandem.shared.Msg.PhoneCtl]). Blocking. */
    suspend fun phoneCtl(c: Context, action: String): String {
        if (action.startsWith("mirror ")) return mirror(c, action)
        if (action != "lock" && action != "screenshot") return "error unknown"
        val r = call(c, action)
        if (action != "screenshot" || !r.startsWith("png ")) return r
        val png = runCatching { android.util.Base64.decode(r.substring(4), android.util.Base64.DEFAULT) }.getOrNull() ?: return "error decode"
        val stamp = java.text.SimpleDateFormat("yyyy-MM-dd 'at' HH.mm.ss", java.util.Locale.US).format(java.util.Date())
        val f = java.io.File(c.cacheDir, "screenshot-${System.nanoTime()}.png").apply { writeBytes(png) }
        return try {
            if (Link.sendFile(f, "Phone Screenshot $stamp.png", "image/png") == Link.SendResult.Sent) "sent" else "error send"
        } finally {
            f.delete()
        }
    }

    /**
     * "mirror <scrcpy-version> <codec> <fps> <max-size> <audio 0|1>" from the Mac: the helper
     * starts the mirroring server and listens for the Mac on this link's address (only the
     * Mac's address may connect). The answer, "mirror <port> <key-hex>", goes back over the
     * encrypted link only.
     */
    private fun mirror(c: Context, action: String): String {
        val args = action.split(" ").drop(1)
        if (args.size != 5 || args.any { a -> a.isEmpty() || !a.all { it.isLetterOrDigit() || it == '.' } }) return "error args"
        val (local, mac) = Link.wifiAddresses() ?: return "error wifi"
        return call(c, "mirror $local $mac ${args.joinToString(" ")}")
    }

    /** Switch to the saved Wi-Fi network [ssid]: "ok", "error notsaved" or "unavailable". Blocking. */
    fun joinWifi(c: Context, ssid: String): String =
        call(c, "join:" + ssid.toByteArray().joinToString("") { "%02x".format(it) })

    /**
     * The full text of notification [key], for when Android hides a code from this app
     * (sensitive content). Null without the helper. Blocking.
     */
    fun notificationText(c: Context, key: String): String? {
        val r = call(c, "notif:" + key.toByteArray().joinToString("") { "%02x".format(it) })
        if (!r.startsWith("text ")) return null
        return runCatching { String(r.substring(5).chunked(2).map { it.toInt(16).toByte() }.toByteArray()) }.getOrNull()
    }

    fun setKey(c: Context, token: String) {
        c.getSharedPreferences("tandem", 0).edit().putString("hotspot_key", token).apply()
    }

    /** One request; "unavailable" when the helper isn't running (or there's no key yet). Blocking. */
    fun call(c: Context, action: String): String {
        if (action !in setOf("start", "stop", "status", "lock", "screenshot") && !action.startsWith("mirror ") && !action.startsWith("join:") &&
            !action.startsWith("notif:")) return "error unknown"
        val key = c.getSharedPreferences("tandem", 0).getString("hotspot_key", null) ?: return "unavailable"
        return runCatching {
            Socket().use { s ->
                s.connect(InetSocketAddress("127.0.0.1", PORT), 1500)
                s.soTimeout = 20_000
                s.getOutputStream().apply {
                    write("$key $action\n".toByteArray())
                    flush()
                }
                s.getInputStream().bufferedReader().readLine() ?: "unavailable"
            }
        }.getOrElse { "unavailable" }
    }
}
