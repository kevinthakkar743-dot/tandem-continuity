package com.tandem.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.database.ContentObserver
import android.graphics.Bitmap
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Base64
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.tandem.shared.Msg
import java.io.ByteArrayOutputStream
import kotlin.math.roundToInt

/**
 * The phone side of the Mac's phone controls: reports `phone_state` (volume, ringer,
 * DND, torch) and `media` (the active media session), and carries out `media_cmd`,
 * `set_volume`, `set_ringer`, `set_dnd`, `set_torch` and `open_url`.
 */
object Controls {
    private val main = Handler(Looper.getMainLooper())
    private lateinit var app: Context
    private val audio get() = app.getSystemService(AudioManager::class.java)
    private val notifications get() = app.getSystemService(NotificationManager::class.java)

    @Volatile private var torchOn = false
    private var torchId: String? = null
    private var lastState: Msg.PhoneState? = null
    private var lastMedia: Msg.Media? = null

    private var controller: MediaController? = null
    private var artKey: Any? = null
    private var artJpeg: String? = null
    private var mediaWatched = false
    /** The phone's own hotspot state, observable from Compose. */
    var hotspotOn by androidx.compose.runtime.mutableStateOf(false)
        private set

    fun watch(c: Context) {
        app = c.applicationContext
        val changed = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) = sendState(force = false)
        }
        ContextCompat.registerReceiver(
            app, changed,
            IntentFilter().apply {
                addAction("android.media.VOLUME_CHANGED_ACTION")
                addAction(AudioManager.RINGER_MODE_CHANGED_ACTION)
                addAction(NotificationManager.ACTION_INTERRUPTION_FILTER_CHANGED)
                addAction(NotificationManager.ACTION_NOTIFICATION_POLICY_ACCESS_GRANTED_CHANGED)
            },
            ContextCompat.RECEIVER_EXPORTED, // Sent by the system; a spoof only makes us re-read state.
        )
        // Hotspot on/off: the system's sticky broadcast (WifiManager.WIFI_AP_STATE_CHANGED_ACTION).
        val ap = ContextCompat.registerReceiver(
            app,
            object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    hotspotOn = intent.getIntExtra("wifi_state", 11).let { it == 12 || it == 13 } // enabling, enabled
                    if (hotspotOn) HotspotOffer.clear(context)
                    sendState(force = false)
                    // The hotspot's address arrives a moment after it starts: report it then too.
                    main.postDelayed({ sendState(force = false) }, 1500)
                    main.postDelayed({ sendState(force = false) }, 4000)
                }
            },
            IntentFilter("android.net.wifi.WIFI_AP_STATE_CHANGED"),
            ContextCompat.RECEIVER_EXPORTED,
        )
        hotspotOn = ap?.getIntExtra("wifi_state", 11)?.let { it == 12 || it == 13 } ?: false
        // Volume changes also land in Settings.System.
        app.contentResolver.registerContentObserver(
            Settings.System.CONTENT_URI, true,
            object : ContentObserver(main) {
                override fun onChange(selfChange: Boolean) = sendState(force = false)
            },
        )
        val cameras = app.getSystemService(CameraManager::class.java)
        torchId = runCatching {
            cameras.cameraIdList.firstOrNull {
                cameras.getCameraCharacteristics(it).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            }
        }.getOrNull()
        cameras.registerTorchCallback(object : CameraManager.TorchCallback() {
            override fun onTorchModeChanged(cameraId: String, enabled: Boolean) {
                if (cameraId != torchId) return
                torchOn = enabled
                sendState(force = false)
            }
        }, main)
        watchMedia()
    }

    /** Needs notification access; NotificationListener calls this again once it's connected. */
    fun watchMedia() {
        if (!::app.isInitialized || mediaWatched) return
        val sessions = app.getSystemService(MediaSessionManager::class.java)
        val listener = ComponentName(app, NotificationListener::class.java)
        runCatching {
            sessions.addOnActiveSessionsChangedListener({ list -> pick(list.orEmpty()) }, listener, main)
            mediaWatched = true
            main.post { pick(sessions.getActiveSessions(listener)) }
        }
    }

    fun sendAll() {
        if (!::app.isInitialized) return
        main.post {
            sendState(force = true)
            sendMedia(force = true)
        }
    }

    // ---- phone_state ----

    private fun sendState(force: Boolean) {
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        val filter = notifications.currentInterruptionFilter
        val state = Msg.PhoneState(
            volume = audio.getStreamVolume(AudioManager.STREAM_MUSIC) * 100 / max,
            ringer = when (audio.ringerMode) {
                AudioManager.RINGER_MODE_SILENT -> "silent"
                AudioManager.RINGER_MODE_VIBRATE -> "vibrate"
                else -> "normal"
            },
            dnd = filter != NotificationManager.INTERRUPTION_FILTER_ALL && filter != NotificationManager.INTERRUPTION_FILTER_UNKNOWN,
            dndAccess = notifications.isNotificationPolicyAccessGranted,
            torch = torchOn,
            hotspot = hotspotOn,
            ips = ipv4s(),
        )
        if (force || state != lastState) {
            lastState = state
            Link.send(state)
        }
    }

    fun setVolume(value: Int) = main.post {
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        runCatching { audio.setStreamVolume(AudioManager.STREAM_MUSIC, (value.coerceIn(0, 100) * max / 100f).roundToInt(), 0) }
        sendState(force = false)
    }

    /** Silent (and leaving silent) needs DND access; without it, ask on the phone instead of failing quietly. */
    fun setRinger(mode: String) = main.post {
        val target = when (mode) {
            "silent" -> AudioManager.RINGER_MODE_SILENT
            "vibrate" -> AudioManager.RINGER_MODE_VIBRATE
            else -> AudioManager.RINGER_MODE_NORMAL
        }
        runCatching { audio.ringerMode = target }.onFailure { askForDndAccess() }
        sendState(force = false)
    }

    fun setDnd(on: Boolean) = main.post {
        if (!notifications.isNotificationPolicyAccessGranted) {
            askForDndAccess()
        } else {
            notifications.setInterruptionFilter(
                if (on) NotificationManager.INTERRUPTION_FILTER_PRIORITY else NotificationManager.INTERRUPTION_FILTER_ALL,
            )
        }
        sendState(force = false)
    }

    fun setTorch(on: Boolean) = main.post {
        val id = torchId ?: return@post
        runCatching { app.getSystemService(CameraManager::class.java).setTorchMode(id, on) }
    }

    /** Web links only. Starting an activity from the background is allowed because Tandem may draw overlays. */
    fun openUrl(url: String) = main.post {
        val uri = Uri.parse(url)
        if (uri.scheme != "http" && uri.scheme != "https") return@post
        runCatching { app.startActivity(Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    private var askedAt = 0L

    private fun askForDndAccess() {
        if (SystemClock.elapsedRealtime() - askedAt < 60_000 || !NotificationManagerCompat.from(app).areNotificationsEnabled()) return
        askedAt = SystemClock.elapsedRealtime()
        notifications.createNotificationChannel(NotificationChannel("setup", "Setup", NotificationManager.IMPORTANCE_DEFAULT))
        val open = PendingIntent.getActivity(
            app, 3,
            Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE,
        )
        notifications.notify(
            11,
            NotificationCompat.Builder(app, "setup")
                .setSmallIcon(R.drawable.ic_tandem)
                .setContentTitle("Let your Mac change sound settings")
                .setContentText("Allow Do Not Disturb access for Tandem, then try again from your Mac.")
                .setContentIntent(open)
                .setAutoCancel(true)
                .build(),
        )
    }

    // ---- media ----

    private val callback = object : MediaController.Callback() {
        override fun onPlaybackStateChanged(state: PlaybackState?) = sendMedia(force = false)
        override fun onMetadataChanged(metadata: MediaMetadata?) = sendMedia(force = false)
        override fun onSessionDestroyed() {
            controller = null
            sendMedia(force = false)
        }
    }

    /** Follows the playing session, else the most recent one. */
    private fun pick(list: List<MediaController>) {
        val next = list.firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING } ?: list.firstOrNull()
        if (next?.sessionToken != controller?.sessionToken) {
            controller?.unregisterCallback(callback)
            controller = next
            next?.registerCallback(callback, main)
        }
        sendMedia(force = false)
    }

    private fun sendMedia(force: Boolean) {
        val c = controller
        val meta = c?.metadata
        val playback = c?.playbackState
        val msg = if (c == null || meta == null) {
            Msg.Media(active = false)
        } else {
            val playing = playback?.state == PlaybackState.STATE_PLAYING
            val position = playback?.let {
                val elapsed = if (playing) ((SystemClock.elapsedRealtime() - it.lastPositionUpdateTime) * it.playbackSpeed).toLong() else 0L
                (it.position + elapsed).coerceAtLeast(0)
            } ?: 0L
            Msg.Media(
                active = true,
                pkg = c.packageName,
                app = runCatching {
                    app.packageManager.getApplicationLabel(app.packageManager.getApplicationInfo(c.packageName, 0)).toString()
                }.getOrDefault(c.packageName),
                title = meta.getString(MediaMetadata.METADATA_KEY_TITLE) ?: meta.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE) ?: "",
                artist = meta.getString(MediaMetadata.METADATA_KEY_ARTIST) ?: meta.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST) ?: "",
                art = art(meta),
                playing = playing,
                position = position,
                duration = meta.getLong(MediaMetadata.METADATA_KEY_DURATION).coerceAtLeast(0),
                time = System.currentTimeMillis(),
            )
        }
        val comparable = msg.copy(time = 0, position = msg.position / 1000)
        if (force || comparable != lastMedia) {
            lastMedia = comparable
            Link.send(msg)
        }
    }

    /** Album art as a JPEG ≤ 256 px, re-encoded only when the bitmap changes. */
    private fun art(meta: MediaMetadata): String? {
        val bitmap = meta.getBitmap(MediaMetadata.METADATA_KEY_ART)
            ?: meta.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
            ?: meta.getBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON)
            ?: return null
        val key = listOf(meta.getString(MediaMetadata.METADATA_KEY_TITLE), meta.getString(MediaMetadata.METADATA_KEY_ALBUM), bitmap.width, bitmap.height)
        if (key == artKey) return artJpeg
        val scale = 256f / maxOf(bitmap.width, bitmap.height)
        val sized = if (scale < 1f) {
            Bitmap.createScaledBitmap(bitmap, (bitmap.width * scale).roundToInt(), (bitmap.height * scale).roundToInt(), true)
        } else {
            bitmap
        }
        val bytes = ByteArrayOutputStream().also { sized.compress(Bitmap.CompressFormat.JPEG, 82, it) }.toByteArray()
        artKey = key
        artJpeg = Base64.encodeToString(bytes, Base64.NO_WRAP)
        return artJpeg
    }

    fun media(cmd: Msg.MediaCmd) = main.post {
        val c = controller ?: return@post
        val controls = c.transportControls
        when (cmd.cmd) {
            "toggle" -> if (c.playbackState?.state == PlaybackState.STATE_PLAYING) controls.pause() else controls.play()
            "play" -> controls.play()
            "pause" -> controls.pause()
            "next" -> controls.skipToNext()
            "prev" -> controls.skipToPrevious()
            "seek" -> controls.seekTo(cmd.position.coerceAtLeast(0))
        }
    }
}

/** This phone's IPv4 addresses on every interface that's up (Wi-Fi, hotspot), loopback aside. */
internal fun ipv4s(): List<String> = runCatching {
    java.net.NetworkInterface.getNetworkInterfaces().toList()
        .filter { it.isUp && !it.isLoopback }
        .flatMap { it.inetAddresses.toList() }
        .filterIsInstance<java.net.Inet4Address>()
        .map { it.hostAddress.orEmpty() }
        .filter { it.isNotEmpty() }
}.getOrDefault(emptyList())
