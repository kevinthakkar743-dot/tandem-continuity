package com.tandem.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Settings
import androidx.core.app.NotificationCompat

/**
 * The Mac asked this phone to join its Wi-Fi (the link is on Bluetooth because they're on
 * different networks). Android lets an app switch networks only with the user's tap, so
 * this is a heads-up whose Connect switches to that network at once (the Mac's network is
 * one this phone already has saved, so the helper, as the shell user, picks it the way
 * Settings does). Without the helper, or if the phone doesn't have it, Connect opens
 * Android's Wi-Fi panel with the network a tap away.
 */
object WifiJoin {
    private const val CHANNEL = "wifi_join"
    private const val ID = 0x4F1
    private const val EXTRA_SSID = "ssid"

    fun offer(c: Context, ssid: String) {
        if (Ble.currentSsid() == ssid) return
        val app = c.applicationContext
        val helper = app.getSharedPreferences("tandem", 0).getString("hotspot_key", null) != null
        post(app, ssid, direct = helper)
    }

    /** [direct]: Connect switches networks itself; otherwise it opens the Wi-Fi panel. */
    private fun post(app: Context, ssid: String, direct: Boolean) {
        val nm = app.getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Join your Mac's Wi-Fi", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "When your Mac is on another network"
                setSound(null, null)
            })
        }
        val panel = PendingIntent.getActivity(
            app, 1, Intent(Settings.Panel.ACTION_WIFI).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val connect = if (!direct) panel else PendingIntent.getBroadcast(
            app, 2, Intent(app, Receiver::class.java).putExtra(EXTRA_SSID, ssid),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val mac = Link.macState.value?.name ?: "your Mac"
        val n = NotificationCompat.Builder(app, CHANNEL)
            .setSmallIcon(R.drawable.ic_handoff)
            .setContentTitle("Join $ssid")
            .setContentText(if (direct) "Same Wi‑Fi as $mac is much faster than Bluetooth" else "Choose $ssid to be on the same Wi‑Fi as $mac")
            .setContentIntent(panel)
            .setAutoCancel(true)
            .setTimeoutAfter(120_000)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setOnlyAlertOnce(true)
            .addAction(0, "Connect", connect)
            .build()
        runCatching { nm.notify(ID, n) }
    }

    fun clear(c: Context) = c.getSystemService(NotificationManager::class.java).cancel(ID)

    /** Connect, with the helper: switch now, or fall back to the panel. */
    class Receiver : BroadcastReceiver() {
        override fun onReceive(c: Context, intent: Intent) {
            val ssid = intent.getStringExtra(EXTRA_SSID) ?: return
            val app = c.applicationContext
            val pending = goAsync()
            Thread {
                try {
                    val r = HotspotHelper.joinWifi(app, ssid)
                    Link.send(com.tandem.shared.Msg.Debug("wifi join: $r"))
                    if (r == "ok") clear(app) else post(app, ssid, direct = false)
                } finally {
                    pending.finish()
                }
            }.start()
        }
    }
}
