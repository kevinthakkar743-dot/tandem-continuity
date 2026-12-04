package com.tandem.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/**
 * Sending from this phone, as a quiet notification (no sound, no pop-up): progress with
 * Cancel while it runs, then "Sent to <Mac>" (or what went wrong), which clears itself.
 */
object SendProgress {
    private const val ID = 0x5e1d
    private val main = Handler(Looper.getMainLooper())
    private var current: Transfer? = null

    fun track(c: Context, t: Transfer) {
        val app = c.applicationContext
        current = t
        val nm = app.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(Incoming.QUIET, "File transfers", NotificationManager.IMPORTANCE_LOW))
        var lastPercent = -2
        val tick = object : Runnable {
            override fun run() {
                if (!NotificationManagerCompat.from(app).areNotificationsEnabled()) return
                val b = NotificationCompat.Builder(app, Incoming.QUIET).setSmallIcon(R.drawable.ic_tandem).setSilent(true)
                when {
                    t.finished -> nm.notify(ID, b.setContentTitle("Sent to ${t.macName}").setContentText(t.title).setAutoCancel(true).setTimeoutAfter(8000).build())
                    t.cancelled -> nm.notify(ID, b.setContentTitle("Cancelled").setContentText(t.title).setAutoCancel(true).setTimeoutAfter(5000).build())
                    t.failed -> nm.notify(ID, b.setContentTitle("Didn't finish").setContentText("${t.title} · Retry from Transfers").setAutoCancel(true).build())
                    else -> {
                        val percent = if (t.total > 0) (t.fraction * 100).toInt() else -1
                        if (percent != lastPercent) {
                            lastPercent = percent
                            val cancel = PendingIntent.getBroadcast(app, 0, Intent(app, CancelSend::class.java), PendingIntent.FLAG_IMMUTABLE)
                            nm.notify(
                                ID,
                                b.setContentTitle("Sending to ${t.macName}").setContentText(t.title)
                                    .setProgress(100, percent.coerceAtLeast(0), percent < 0)
                                    .setOngoing(true).setOnlyAlertOnce(true)
                                    .addAction(0, "Cancel", cancel).build(),
                            )
                        }
                        main.postDelayed(this, 400)
                    }
                }
            }
        }
        main.post(tick)
    }

    fun cancel() {
        current?.onCancel?.invoke()
    }
}

/** The Cancel button on the sending notification. */
class CancelSend : BroadcastReceiver() {
    override fun onReceive(c: Context, i: Intent) = SendProgress.cancel()
}
