package com.tandem.app

import android.Manifest
import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.pm.ServiceInfo
import android.os.IBinder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.Ringtone
import android.media.RingtoneManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

class TandemApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Link.start(this)
        AdbWifi.ensure(this)
        LinkService.start(this)
        // Wireless Debugging switches itself off when the phone leaves Wi-Fi; turn it back on when Wi-Fi returns.
        getSystemService(ConnectivityManager::class.java).registerNetworkCallback(
            NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(),
            object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    AdbWifi.ensure(this@TandemApp)
                    Link.networkChanged()
                }
            },
        )
    }
}

/**
 * Keeps Wireless Debugging on. Works only after the Mac granted WRITE_SECURE_SETTINGS
 * over adb (it does that on first connect). Android still only enables it on Wi-Fi
 * networks the user has allowed it on.
 */
object AdbWifi {
    private const val KEY = "adb_wifi_enabled"
    private const val PREFS = "tandem"
    private const val PREF_KEEP_ON = "keep_adb_wifi"

    fun canWrite(c: Context) =
        c.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED

    fun keepOn(c: Context) = c.getSharedPreferences(PREFS, 0).getBoolean(PREF_KEEP_ON, true)

    fun setKeepOn(c: Context, on: Boolean) {
        c.getSharedPreferences(PREFS, 0).edit().putBoolean(PREF_KEEP_ON, on).apply()
        if (on) ensure(c)
    }

    fun isOn(c: Context) = Settings.Global.getInt(c.contentResolver, KEY, 0) == 1

    fun ensure(c: Context) {
        if (!canWrite(c) || !keepOn(c) || isOn(c)) return
        runCatching { Settings.Global.putInt(c.contentResolver, KEY, 1) }
    }
}

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        AdbWifi.ensure(context)
        Link.start(context)
        LinkService.start(context)
    }
}

/** "Find my phone": rings at alarm volume until stopped from the Mac, the notification, or after 45 s. */
object Ringer {
    private var ringtone: Ringtone? = null
    private val handler = Handler(Looper.getMainLooper())
    private val autoStop = Runnable { stop() }
    private lateinit var app: Context

    fun start(c: Context) {
        handler.post { play(c) }
    }

    private fun play(c: Context) {
        app = c.applicationContext
        if (ringtone?.isPlaying == true) return
        val uri = RingtoneManager.getActualDefaultRingtoneUri(app, RingtoneManager.TYPE_RINGTONE)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
        ringtone = RingtoneManager.getRingtone(app, uri)?.apply {
            audioAttributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build()
            isLooping = true
            play()
        }
        showNotification()
        handler.postDelayed(autoStop, 45_000)
    }

    fun stop() {
        handler.post {
            handler.removeCallbacks(autoStop)
            ringtone?.stop()
            ringtone = null
            if (::app.isInitialized) app.getSystemService(NotificationManager::class.java).cancel(RING_ID)
        }
    }

    private const val RING_ID = 7

    private fun showNotification() {
        if (!NotificationManagerCompat.from(app).areNotificationsEnabled()) return
        val nm = app.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel("ring", "Find my phone", NotificationManager.IMPORTANCE_HIGH))
        val stop = PendingIntent.getBroadcast(
            app, 0, Intent(app, StopRingReceiver::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        nm.notify(
            RING_ID,
            NotificationCompat.Builder(app, "ring")
                .setSmallIcon(R.drawable.ic_tandem)
                .setContentTitle("Your Mac is ringing this phone")
                .setContentText("Tap to stop")
                .setContentIntent(stop)
                .addAction(0, "Stop", stop)
                .setOngoing(true)
                .build(),
        )
    }
}

class StopRingReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        Ringer.stop()
    }
}

/**
 * Keeps the link alive in the background: a connectedDevice foreground service with a
 * quiet ongoing notification. Only runs while a Mac is paired.
 */
class LinkService : Service() {
    companion object {
        private const val ID = 1

        fun start(c: Context) {
            if (Pairing.load(c) == null) return
            // Throws when Android doesn't allow a foreground start from where we are; the link still runs.
            runCatching { c.startForegroundService(Intent(c, LinkService::class.java)) }
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel("link", "Connection to your Mac", NotificationManager.IMPORTANCE_LOW).apply {
                setShowBadge(false)
            },
        )
        runCatching {
            startForeground(ID, notification(Link.state.value), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        }.onFailure { stopSelf(); return }
        Link.start(this)
        Ble.start(this)
        scope.launch {
            Link.state.collect { state ->
                if (state == Link.State.Unpaired && Pairing.load(this@LinkService) == null) {
                    stopSelf()
                } else {
                    getSystemService(NotificationManager::class.java).notify(ID, notification(state))
                }
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int) = START_STICKY

    override fun onDestroy() {
        Ble.stop()
        scope.cancel()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun notification(state: Link.State) = NotificationCompat.Builder(this, "link")
        .setSmallIcon(R.drawable.ic_tandem)
        .setContentTitle(
            if (state == Link.State.Connected) "Connected to ${Pairing.load(this)?.name ?: "your Mac"}" else "Looking for your Mac…",
        )
        .setContentIntent(
            PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE),
        )
        .setOngoing(true)
        .setSilent(true)
        .setCategory(NotificationCompat.CATEGORY_SERVICE)
        .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        .build()
}
