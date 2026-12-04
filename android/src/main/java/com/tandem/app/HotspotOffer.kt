package com.tandem.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.provider.Settings
import androidx.core.app.NotificationCompat
import com.tandem.shared.Msg

/**
 * The hotspot, offered when the link runs over Bluetooth (much faster for files). Tandem
 * can't switch the hotspot on without Wireless debugging, so it takes one tap from you;
 * the Mac then joins it by itself and the link moves over.
 */
object HotspotOffer {
    private const val CHANNEL = "hotspot"
    private const val ID = 0x407

    private fun settings(c: Context): Intent {
        val tether = Intent("android.settings.TETHER_SETTINGS").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return if (tether.resolveActivity(c.packageManager) != null) tether
        else Intent(Settings.ACTION_WIRELESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }

    /** The Mac asked: a heads-up at the top, one tap from the hotspot switch. */
    fun prompt(c: Context) {
        if (Controls.hotspotOn) return
        val nm = c.getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Hotspot", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "When your Mac asks for the hotspot"
                setSound(null, null)
            })
        }
        val open = PendingIntent.getActivity(c, 0, settings(c), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val n = NotificationCompat.Builder(c, CHANNEL)
            .setSmallIcon(R.drawable.ic_handoff)
            .setContentTitle("Turn on hotspot")
            .setContentText("Your Mac joins it for a faster connection")
            .setContentIntent(open)
            .setAutoCancel(true)
            .setTimeoutAfter(90_000)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .addAction(0, "Turn on", open)
            .build()
        runCatching { nm.notify(ID, n) }
    }

    /** From the phone's own card: tell the Mac to join, then open the hotspot switch. */
    fun turnOn(c: Context) {
        Link.send(Msg.HotspotWanted)
        runCatching { c.startActivity(settings(c)) }
    }

    /** The hotspot is on: the prompt has done its job. */
    fun clear(c: Context) {
        c.getSystemService(NotificationManager::class.java).cancel(ID)
    }
}
