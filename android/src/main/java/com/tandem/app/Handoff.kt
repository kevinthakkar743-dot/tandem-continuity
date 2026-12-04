package com.tandem.app

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.graphics.Rect
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.view.accessibility.AccessibilityNodeInfo
import java.net.URLEncoder
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.graphics.drawable.Icon
import android.os.Build
import androidx.compose.ui.graphics.asAndroidBitmap
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.view.HapticFeedbackConstants
import android.view.WindowInsets
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.toShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import com.tandem.shared.Msg
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import java.net.HttpURLConnection
import java.net.URL
import kotlin.math.roundToInt

/**
 * Handoff. Each device tells the other what page its frontmost browser shows and whether
 * someone is using it. The offer appears on the device you pick up, at the moment you
 * switch: when this phone is unlocked just as the Mac goes idle (or the other way round),
 * a pill drops out of the camera hole with the Mac's page. Tap it and it opens here.
 */
object Handoff {
    /** A page the other device has open. */
    data class Page(
        val url: String,
        val title: String?,
        val app: String?,
        val icon: ImageBitmap? = null,
        val quote: String? = null,
        val time: Int? = null,
    ) {
        /** The address to open: at the video time (YouTube) or scrolled to the quote (text fragment). */
        val placedUrl: String get() = placed(url, quote, time)
    }

    /** The Mac's current page (null: nothing to continue). */
    val fromMac = MutableStateFlow<Page?>(null)

    /**
     * The Mac is on a page in a private window. Only this is shown ("Private tab on your
     * Mac"); the address stays in [macPrivateUrl], never shown or logged.
     */
    val privateFromMac = MutableStateFlow(false)
    private var macPrivateUrl: String? = null
    /** The Mac browser the private page is in ("Chrome", "Brave"…), to open it in the same one here. */
    private var macPrivateApp: String? = null
    private var privateOffered: String? = null

    private lateinit var app: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val main = Handler(Looper.getMainLooper())

    // This phone.
    private var page: Msg.Handoff = Msg.Handoff()
    /** This phone's page when it's in an incognito tab (then [page] is empty). Never logged. */
    private var privatePage: String? = null
    private var privateApp: String? = null
    private var pagePkg: String? = null
    /** The browser is in front (as far as the accessibility service knows). */
    private var inBrowser = false
    /** When this phone was last on its page: unlocked, browser in front. */
    private var pageSeenAt = 0L
    private var active = false
    private var activeSince = 0L
    private val clearPage = Runnable {
        publish(Msg.Handoff())
        sendPrivate(null)
    }

    // The Mac.
    private var macActive = true
    private var macInactiveSince = 0L

    // The notification.
    private const val NOTIF_ID = 0x4A0D
    private const val CHANNEL = "handoff"
    private const val PRIVATE_NOTIF_ID = 0x4A0E
    private const val PRIVATE_CHANNEL = "handoff_private"
    private var postedUrl: String? = null
    private var promoted = false

    /** Pages already offered (or opened), so the same one never pops up twice. */
    private val offered = LinkedHashSet<String>()
    private var pill: Overlay.Window? = null

    private const val SWITCH_WINDOW_MS = 30_000L
    /** Only recent sessions are offered: a page goes this long after its device was put down. */
    private const val STALE_MS = 10 * 60_000L
    /** …and this long after leaving the browser while still using the device. */
    private const val LEFT_BROWSER_MS = 120_000L

    fun start(context: Context) {
        app = context.applicationContext
        enableService()
        val pm = app.getSystemService(PowerManager::class.java)
        val kg = app.getSystemService(KeyguardManager::class.java)
        setActive(pm.isInteractive && !kg.isKeyguardLocked)
        app.registerReceiver(object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                when (i.action) {
                    Intent.ACTION_SCREEN_OFF -> setActive(false)
                    Intent.ACTION_USER_PRESENT -> setActive(true)
                    Intent.ACTION_SCREEN_ON -> if (!kg.isKeyguardLocked) setActive(true)
                }
            }
        }, IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        })
    }

    /** On every new link: where this phone is, and what's on it. */
    fun sendAll() {
        Link.send(Msg.Presence(active))
        Link.send(page)
        privatePage?.let { Link.send(Msg.PrivateHandoff(it, privateApp)) }
    }

    fun linkDown() {
        fromMac.value = null
        notifyPage()
        onMacPrivate(Msg.PrivateHandoff())
        main.post { pill?.close() }
    }

    // ---- this phone ----

    /**
     * The accessibility service read a browser's address bar. An incognito tab's page goes
     * to the Mac only as a private offer: no title, no place, nothing logged.
     */
    fun browsing(url: String, appName: String, pkg: String, incognito: Boolean, title: String? = null, time: Int? = null) {
        main.removeCallbacks(clearPage)
        inBrowser = true
        pageSeenAt = SystemClock.elapsedRealtime()
        if (incognito) {
            if (page.url != null) publish(Msg.Handoff())
            sendPrivate(url, appName)
            return
        }
        sendPrivate(null)
        if (url == page.url) return
        android.util.Log.i("TandemHandoff", "page ${Uri.parse(url).host}")
        pagePkg = pkg
        publish(Msg.Handoff(url, title, appName, time = time))
    }

    /**
     * The YouTube (Music) app is in front: the video it's playing, from its media session,
     * goes to the Mac like a browser page, at youtube.com (or music.youtube.com) and at
     * the current time. Nothing playing: like leaving the browser.
     */
    fun watching(pkg: String, incognito: Boolean) {
        val music = pkg == YT_MUSIC
        val c = runCatching {
            app.getSystemService(MediaSessionManager::class.java)
                .getActiveSessions(ComponentName(app, NotificationListener::class.java))
                .firstOrNull { it.packageName == pkg }
        }.getOrNull()
        val meta = c?.metadata ?: return leftBrowser()
        val title = meta.getString(android.media.MediaMetadata.METADATA_KEY_TITLE)?.takeIf { it.isNotBlank() } ?: return leftBrowser()
        val artist = meta.getString(android.media.MediaMetadata.METADATA_KEY_ARTIST).orEmpty()
        val id = (meta.getString(android.media.MediaMetadata.METADATA_KEY_MEDIA_ID) ?: meta.description?.mediaId)
            ?.takeIf { VIDEO_ID.matches(it) }
        val url = when {
            id != null && music -> "https://music.youtube.com/watch?v=$id"
            id != null -> "https://www.youtube.com/watch?v=$id"
            // No id in the session: the Mac looks it up (first result for title + channel).
            music -> "https://music.youtube.com/search?q=" + Uri.encode("$title $artist".trim())
            else -> "https://www.youtube.com/results?search_query=" + Uri.encode("$title $artist".trim())
        }
        browsing(url, if (music) "YouTube Music" else "YouTube", pkg, incognito, title, videoTime(pkg))
    }

    /** Video apps whose page is handed off like a browser's (the media session says what's on). */
    const val YOUTUBE = "com.google.android.youtube"
    const val YT_MUSIC = "com.google.android.apps.youtube.music"
    private val VIDEO_ID = Regex("[A-Za-z0-9_-]{11}")

    /**
     * Opens [url] where it belongs: YouTube links in the YouTube app (YouTube Music for
     * music.youtube.com) when installed, everything else in the browser.
     */
    fun viewIntent(url: String): Intent {
        val i = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val host = Uri.parse(url).host.orEmpty().removePrefix("www.").removePrefix("m.")
        val pm = app.packageManager
        fun has(pkg: String) = runCatching { pm.getPackageInfo(pkg, 0) }.isSuccess
        when {
            host == "music.youtube.com" && has(YT_MUSIC) -> i.setPackage(YT_MUSIC)
            (host == "youtube.com" || host == "music.youtube.com" || host == "youtu.be") && has(YOUTUBE) -> i.setPackage(YOUTUBE)
        }
        return i
    }

    private fun sendPrivate(url: String?, appName: String? = null) {
        if (url == privatePage && (url == null || appName == privateApp)) return
        if ((url == null) != (privatePage == null)) {
            android.util.Log.i("TandemHandoff", if (url == null) "no private page" else "page in a private tab")
        }
        privatePage = url
        privateApp = if (url == null) null else appName
        Link.send(Msg.PrivateHandoff(url, privateApp))
    }

    /** Where you are on the page: the start of the line at the top of the screen. */
    fun reading(quote: String) {
        if (page.url == null || privatePage != null || quote == page.quote) return
        publish(page.copy(quote = quote))
    }

    /**
     * The user moved to an app that isn't a browser: keep the page offered for two minutes
     * from when they were last on it. After the screen was off, that was before it went off,
     * so unlocking into another app doesn't bring an old page back.
     */
    fun leftBrowser() {
        val t = SystemClock.elapsedRealtime()
        if (inBrowser && active && pageSeenAt >= activeSince) pageSeenAt = t
        inBrowser = false
        if (page.url == null && privatePage == null) return
        main.removeCallbacks(clearPage)
        main.postDelayed(clearPage, (pageSeenAt + LEFT_BROWSER_MS - t).coerceAtLeast(0))
    }

    private fun publish(p: Msg.Handoff) {
        page = p
        Link.send(p)
    }

    private fun setActive(now: Boolean) {
        if (now == active && activeSince != 0L) return
        active = now
        activeSince = SystemClock.elapsedRealtime()
        // Put down: note how far into the video you were, before saying so.
        if (!now && page.url != null && isYouTube(page.url!!)) {
            pagePkg?.let(::videoTime)?.let { if (it != page.time) publish(page.copy(time = it)) }
        }
        Link.send(Msg.Presence(now))
        if (!now && inBrowser && (page.url != null || privatePage != null)) {
            // Put down on the page: it stays on offer for a while, then goes. (Put down in
            // another app, the two minutes since leaving the browser still run.)
            pageSeenAt = activeSince
            main.removeCallbacks(clearPage)
            main.postDelayed(clearPage, STALE_MS)
        }
        if (now) consider() else main.post { pill?.close() }
    }

    // ---- the Mac ----

    fun onMac(msg: Msg.Handoff) {
        val url = msg.url
        if (url == null) {
            fromMac.value = null
            notifyPage()
            return
        }
        val keepIcon = fromMac.value?.takeIf { Uri.parse(it.url).host == Uri.parse(url).host }?.icon
        fromMac.value = Page(url, msg.title, msg.app, keepIcon, msg.quote, msg.time)
        notifyPage()
        if (keepIcon == null) scope.launch {
            val icon = favicon(url) ?: return@launch
            fromMac.value?.takeIf { it.url == url }?.let {
                fromMac.value = it.copy(icon = icon)
                notifyPage()
            }
        }
    }

    /** The Mac is on a page in a private window (url null: not any more). Never logged or shown. */
    fun onMacPrivate(msg: Msg.PrivateHandoff) {
        val url = msg.url?.takeIf { Uri.parse(it).scheme.let { s -> s == "http" || s == "https" } }
        if ((url == null) != (macPrivateUrl == null)) {
            android.util.Log.i("TandemHandoff", if (url == null) "Mac: no private page" else "Mac: page in a private window")
        }
        macPrivateUrl = url
        macPrivateApp = if (url == null) null else msg.app
        privateFromMac.value = url != null
        if (url == null) main.post { app.getSystemService(NotificationManager::class.java).cancel(PRIVATE_NOTIF_ID) }
    }

    /** Opens the Mac's private page in an incognito tab here. */
    fun openPrivate() {
        val url = macPrivateUrl ?: return
        privateOffered = url
        main.post {
            app.getSystemService(NotificationManager::class.java).cancel(PRIVATE_NOTIF_ID)
            val i = incognitoIntent(url)
            if (i == null) {
                android.widget.Toast.makeText(app, "Install Chrome or Brave to open private tabs", android.widget.Toast.LENGTH_LONG).show()
            } else {
                runCatching { app.startActivity(i) }.onFailure { android.util.Log.w("TandemHandoff", "can't open the private page", it) }
            }
        }
    }

    /**
     * [url] in an ephemeral Custom Tab of a Chromium browser: Chrome's incognito for other
     * apps (its own profile, no history, nothing kept when it closes). Null when there is no
     * browser that does it; opening it normally would put it in the history.
     */
    fun incognitoIntent(url: String): Intent? {
        val pkg = privateBrowser() ?: return null
        return Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
            setPackage(pkg)
            putExtras(android.os.Bundle().apply { putBinder("android.support.customtabs.extra.SESSION", null) })
            putExtra("androidx.browser.customtabs.extra.ENABLE_EPHEMERAL_BROWSING", true)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
    }

    /**
     * Where the Mac's private page opens: the browser it was in on the Mac when it's here
     * (Chrome → Chrome, Brave → Brave), else the default browser if it can, else any that can.
     */
    private fun privateBrowser(): String? {
        val pm = app.packageManager
        val installed = PRIVATE_BROWSERS.filter { runCatching { pm.getPackageInfo(it, 0) }.isSuccess }
        val name = macPrivateApp.orEmpty().lowercase()
        val same = when {
            name.startsWith("chrome") -> listOf("com.android.chrome", "com.chrome.beta", "com.chrome.dev")
            name.startsWith("brave") -> listOf("com.brave.browser", "com.brave.browser_beta", "com.brave.browser_nightly")
            name.startsWith("edge") -> listOf("com.microsoft.emmx")
            name.startsWith("vivaldi") -> listOf("com.vivaldi.browser")
            else -> emptyList()
        }
        same.firstOrNull { it in installed }?.let { return it }
        val default = pm.resolveActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://example.com")), PackageManager.MATCH_DEFAULT_ONLY)
            ?.activityInfo?.packageName
        return default?.takeIf { it in installed } ?: installed.firstOrNull()
    }

    /** The private offer's button, in the words of the browser it opens in. */
    fun privateAction(): String = privateBrowser().orEmpty().let {
        when {
            it.startsWith("com.brave") -> "Open in Private Tab"
            it == "com.microsoft.emmx" -> "Open InPrivate"
            else -> "Open in Incognito"
        }
    }

    /** Chromium browsers with ephemeral Custom Tabs, in order of preference. */
    private val PRIVATE_BROWSERS = listOf(
        "com.android.chrome", "com.brave.browser", "com.chrome.beta", "com.chrome.dev",
        "com.brave.browser_beta", "com.brave.browser_nightly", "com.microsoft.emmx", "com.vivaldi.browser",
    )

    /** The private notification was swiped away. */
    fun privateDismissed() {
        privateOffered = macPrivateUrl
    }

    fun onMacPresence(now: Boolean) {
        if (!now && macActive) macInactiveSince = SystemClock.elapsedRealtime()
        macActive = now
        if (!now) {
            consider()
        } else if (promoted) {
            // Back at the Mac: the page drops back to an ordinary notification.
            promoted = false
            notifyPage()
        }
    }

    /** You just switched from the Mac to this phone: offer what was on the Mac. */
    private fun consider() {
        val t = SystemClock.elapsedRealtime()
        val switched = active && !macActive && t - activeSince < SWITCH_WINDOW_MS && t - macInactiveSince < STALE_MS
        val priv = macPrivateUrl
        if (switched && fromMac.value == null && priv != null && priv != privateOffered) {
            privateOffered = priv
            notifyPrivate()
            return
        }
        val p = fromMac.value ?: return
        if (!switched || p.url in offered) return
        offered += p.url
        if (offered.size > 50) offered.remove(offered.first())
        promoted = true
        notifyPage()
        showPill()
    }

    fun open(page: Page) {
        offered += page.url
        val uri = Uri.parse(page.placedUrl)
        if (uri.scheme == "http" || uri.scheme == "https") main.post { runCatching { app.startActivity(viewIntent(page.placedUrl)) } }
        if (page.url == postedUrl) main.post { app.getSystemService(NotificationManager::class.java).cancel(NOTIF_ID) }
    }

    /** The notification was swiped away: leave this page alone. */
    fun dismissed() {
        promoted = false
    }

    /**
     * The Mac's page in the notification shade: quiet (no sound, no pop-up) while you're at
     * the Mac; at the switch it becomes a Live Update, pinned at the top of the shade with a
     * status bar chip, until you open it or go back to the Mac. Swiped or opened pages
     * aren't posted again.
     */
    private fun notifyPage() = main.post {
        val nm = app.getSystemService(NotificationManager::class.java)
        val p = fromMac.value
        if (p == null) {
            nm.cancel(NOTIF_ID)
            postedUrl = null
            promoted = false
            return@post
        }
        val showing = nm.activeNotifications.any { it.id == NOTIF_ID }
        if (p.url == postedUrl && !showing) return@post // Opened or swiped away.
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Handoff", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "The page open on your Mac, ready to continue here"
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
            })
        }
        val macName = Link.macState.value?.name ?: "your Mac"
        val host = Uri.parse(p.url).host.orEmpty().removePrefix("www.")
        val view = PendingIntent.getActivity(
            app, 0,
            viewIntent(p.placedUrl),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val swiped = PendingIntent.getBroadcast(
            app, 0, Intent(app, HandoffDismissed::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val b = Notification.Builder(app, CHANNEL)
            .setSmallIcon(R.drawable.ic_handoff)
            .setContentTitle(p.title ?: host)
            .setContentText("Continue from $macName")
            .setSubText(listOfNotNull(p.app, host).joinToString(" · "))
            .setContentIntent(view)
            .setDeleteIntent(swiped)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(true)
            .setCategory(Notification.CATEGORY_RECOMMENDATION)
            .addAction(Notification.Action.Builder(null, "Open here", view).build())
        p.icon?.asAndroidBitmap()?.let { b.setLargeIcon(Icon.createWithBitmap(it)) }
        if (promoted && Build.VERSION.SDK_INT >= 36) {
            b.setOngoing(true)
            b.setRequestPromotedOngoing(true)
            b.setShortCriticalText("Mac")
        }
        runCatching { nm.notify(NOTIF_ID, b.build()) }
        postedUrl = p.url
    }

    /**
     * The Mac's private page, offered at the switch without a word about it: a silent
     * notification, hidden on the lock screen, that opens it in an incognito tab.
     */
    private fun notifyPrivate() = main.post {
        val url = macPrivateUrl ?: return@post
        val nm = app.getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(PRIVATE_CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(PRIVATE_CHANNEL, "Private tabs", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Offers your Mac's private window without showing what's in it"
                lockscreenVisibility = Notification.VISIBILITY_SECRET
                setShowBadge(false)
            })
        }
        val i = incognitoIntent(url) ?: return@post
        val open = PendingIntent.getActivity(app, 1, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val swiped = PendingIntent.getBroadcast(
            app, 1, Intent(app, HandoffDismissed::class.java).putExtra("private", true),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val macName = Link.macState.value?.name ?: "your Mac"
        val b = Notification.Builder(app, PRIVATE_CHANNEL)
            .setSmallIcon(R.drawable.ic_handoff)
            .setContentTitle("Private tab on $macName")
            .setContentText(privateAction() + " here")
            .setVisibility(Notification.VISIBILITY_SECRET)
            .setContentIntent(open)
            .setDeleteIntent(swiped)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setLocalOnly(true)
            .addAction(Notification.Action.Builder(null, privateAction(), open).build())
        runCatching { nm.notify(PRIVATE_NOTIF_ID, b.build()) }
    }

    private fun showPill() = main.post {
        android.util.Log.i("TandemHandoff", "offering the Mac's page")
        if (pill?.closed == false) return@post
        val wm = app.getSystemService(WindowManager::class.java)
        val insets = wm.currentWindowMetrics.windowInsets
        val bounds = wm.currentWindowMetrics.bounds
        val cutout = insets.displayCutout?.boundingRectTop?.takeIf { !it.isEmpty }
        val statusTop = insets.getInsets(WindowInsets.Type.statusBars()).top
        val camX = cutout?.exactCenterX() ?: (bounds.width() / 2f)
        val camY = cutout?.exactCenterY() ?: (statusTop / 2f)
        val camSize = cutout?.height()?.toFloat() ?: (statusTop * 0.6f)
        Overlay.show(app, fullScreen = false, top = true) { w ->
            pill = w
            HandoffPill(camX, camY, camSize, statusTop, close = { w.close() })
        }
    }

    // ---- plumbing ----

    /** Turns Handoff's accessibility service on (Tandem holds WRITE_SECURE_SETTINGS), keeping the user's others. */
    private fun enableService() {
        if (app.checkSelfPermission("android.permission.WRITE_SECURE_SETTINGS") != PackageManager.PERMISSION_GRANTED) {
            android.util.Log.w("TandemHandoff", "no WRITE_SECURE_SETTINGS")
            return
        }
        val me = ComponentName(app, HandoffService::class.java).flattenToString()
        runCatching {
            val cr = app.contentResolver
            val list = Settings.Secure.getString(cr, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES).orEmpty()
            if (list.split(':').none { it.equals(me, ignoreCase = true) }) {
                Settings.Secure.putString(cr, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, if (list.isBlank()) me else "$list:$me")
            }
            Settings.Secure.putString(cr, Settings.Secure.ACCESSIBILITY_ENABLED, "1")
            android.util.Log.i("TandemHandoff", "service enabled: " + Settings.Secure.getString(cr, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES))
        }.onFailure { android.util.Log.w("TandemHandoff", "can't enable service", it) }
    }

    private fun isYouTube(url: String) = Uri.parse(url).host.orEmpty().let { it.endsWith("youtube.com") || it == "youtu.be" }

    /** Seconds into whatever the browser is playing, from its media session. */
    private fun videoTime(pkg: String): Int? = runCatching {
        val sessions = app.getSystemService(MediaSessionManager::class.java)
            .getActiveSessions(ComponentName(app, NotificationListener::class.java))
        val st = sessions.firstOrNull { it.packageName == pkg }?.playbackState ?: return null
        var ms = st.position
        if (st.state == PlaybackState.STATE_PLAYING) {
            ms += ((SystemClock.elapsedRealtime() - st.lastPositionUpdateTime) * st.playbackSpeed).toLong()
        }
        (ms / 1000).toInt().takeIf { it > 2 }
    }.getOrNull()

    /** [url] at the video time (YouTube's t=) or scrolled to [quote] (a text fragment, #:~:text=). */
    fun placed(url: String, quote: String?, time: Int?): String {
        val u = Uri.parse(url)
        if (isYouTube(url)) {
            if (time == null) return url
            val b = u.buildUpon().clearQuery()
            for (k in u.queryParameterNames) if (k != "t") u.getQueryParameters(k).forEach { b.appendQueryParameter(k, it) }
            return b.appendQueryParameter("t", "${time}s").build().toString()
        }
        if (quote.isNullOrBlank()) return url
        val enc = URLEncoder.encode(quote, "UTF-8").replace("+", "%20").replace("-", "%2D")
        return url.substringBefore('#') + "#:~:text=" + enc
    }

    /** The site's own /favicon.ico, if it has one. */
    private fun favicon(url: String): ImageBitmap? = runCatching {
        val u = Uri.parse(url)
        val c = URL("${u.scheme}://${u.host}/favicon.ico").openConnection() as HttpURLConnection
        c.connectTimeout = 3000
        c.readTimeout = 3000
        c.instanceFollowRedirects = true
        c.inputStream.use { BitmapFactory.decodeStream(it) }?.asImageBitmap()
    }.getOrNull()
}

/** The Handoff notification was swiped away. */
class HandoffDismissed : BroadcastReceiver() {
    override fun onReceive(c: Context, i: Intent) = if (i.getBooleanExtra("private", false)) Handoff.privateDismissed() else Handoff.dismissed()
}

/**
 * Reads only the address bar of known browsers (by view id), never page content. Events
 * are coalesced so a scrolling page costs one read every half second at most.
 */
class HandoffService : AccessibilityService() {
    private val main = Handler(Looper.getMainLooper())
    private var pending = false
    /** The page in front is (or may be, while it's being checked) in an incognito window. */
    private var incognito = false
    /** The last address checked for a secure (incognito) window, and the answer. */
    private var checkedUrl: String? = null
    private var checkedSecure = false
    private var checking: String? = null
    private var retries = 0
    private val readPlace = Runnable { place() }

    override fun onAccessibilityEvent(e: AccessibilityEvent) {
        val pkg = e.packageName?.toString() ?: return
        if (pkg == Handoff.YOUTUBE || pkg == Handoff.YT_MUSIC) {
            // A video app: what it's playing, once the screen has settled.
            if (pending) return
            pending = true
            main.postDelayed({
                pending = false
                val root = rootInActiveWindow
                if (root?.packageName == pkg) Handoff.watching(pkg, isIncognito(root))
            }, 800)
            return
        }
        if (e.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED && pkg !in BROWSERS) {
            if (pkg != packageName && pkg != "com.android.systemui" && !isKeyboard(pkg)) Handoff.leftBrowser()
            return
        }
        if (pkg !in BROWSERS) return
        // Where you are: read once scrolling has settled.
        main.removeCallbacks(readPlace)
        main.postDelayed(readPlace, 1200)
        if (pending) return
        pending = true
        main.postDelayed({
            pending = false
            read()
        }, 500)
    }

    private fun read() {
        val root = rootInActiveWindow ?: return
        val pkg = root.packageName?.toString() ?: return
        val (id, name) = BROWSERS[pkg] ?: return
        // Hidden while scrolling; the next event after it reappears reads it. Forks rename ids
        // now and then, so fall back to the other known address bar ids.
        val bar = (listOf(id) + BAR_IDS.filter { it != id }).firstNotNullOfOrNull {
            root.findAccessibilityNodeInfosByViewId("$pkg:id/$it").firstOrNull()
        } ?: return
        if (bar.isFocused) return // The user is typing in it.
        val text = bar.text?.toString()?.trim().orEmpty()
        if (text.isEmpty() || text.contains(' ') || !text.contains('.')) return
        val url = if (text.startsWith("http://") || text.startsWith("https://")) text else "https://$text"
        val marked = isIncognito(root)
        if (url == checkedUrl || Build.VERSION.SDK_INT < 34) {
            report(url, name, pkg, marked || (url == checkedUrl && checkedSecure))
            return
        }
        // A new address: is its window secure? Chrome (and its forks) make incognito windows
        // FLAG_SECURE, and a screenshot of one fails with exactly that error. Until the
        // answer, treat the page as private: nothing is sent and the place isn't read.
        incognito = true
        if (checking == url) return
        checking = url
        takeScreenshotOfWindow(root.windowId, mainExecutor, object : TakeScreenshotCallback {
            override fun onSuccess(r: ScreenshotResult) {
                r.hardwareBuffer.close()
                done(false)
            }

            override fun onFailure(code: Int) {
                if (code == ERROR_TAKE_SCREENSHOT_SECURE_WINDOW) return done(true)
                checking = null
                if (retries++ < 3) main.postDelayed({ read() }, 500) // Too soon after the last one: try again.
            }

            fun done(secure: Boolean) {
                checking = null
                retries = 0
                checkedUrl = url
                checkedSecure = secure
                report(url, name, pkg, marked || secure)
            }
        })
    }

    private fun report(url: String, name: String, pkg: String, private: Boolean) {
        incognito = private
        Handoff.browsing(url, name, pkg, private)
    }

    /**
     * An incognito/private tab, from the browser's own chrome (never the page): view ids or
     * labels that mention incognito (Chrome's incognito new tab page, Brave's "Private").
     * A backup for the secure-window check; a false positive only keeps a page private.
     */
    private fun isIncognito(root: AccessibilityNodeInfo): Boolean {
        val queue = ArrayDeque<AccessibilityNodeInfo>().apply { add(root) }
        var seen = 0
        while (queue.isNotEmpty() && seen++ < 400) {
            val n = queue.removeFirst()
            if (n.className == "android.webkit.WebView") continue // The page itself.
            val id = n.viewIdResourceName.orEmpty().substringAfter(":id/")
            if ("incognito" in id || id.startsWith("private_")) return true
            val label = listOfNotNull(n.contentDescription, n.text?.takeIf { n.className != "android.widget.EditText" })
                .joinToString(" ").lowercase()
            if ("incognito" in label || "private tab" in label || "private browsing" in label || "inprivate" in label) return true
            for (i in 0 until n.childCount) n.getChild(i)?.let(queue::add)
        }
        return false
    }

    /**
     * The first line of text whose top is on screen, in document order: its first few words
     * become a text fragment that scrolls the page there on the other device. Only this is
     * read, only in browsers.
     */
    private fun place() {
        if (incognito) return
        val root = rootInActiveWindow ?: return
        if (root.packageName?.toString() !in BROWSERS) return
        val web = find(root, 400) { it.className == "android.webkit.WebView" } ?: return
        val view = Rect().also { web.getBoundsInScreen(it) }
        val stack = ArrayDeque<AccessibilityNodeInfo>().apply { add(web) }
        var seen = 0
        val r = Rect()
        while (stack.isNotEmpty() && seen++ < 3000) {
            val n = stack.removeLast()
            n.getBoundsInScreen(r)
            if (r.bottom <= view.top || r.top >= view.bottom) continue // Off screen, and so is everything inside.
            val text = n.text?.toString()?.trim()
            if (text != null && text.length >= 30 && r.top >= view.top - 4) {
                Handoff.reading(phrase(text))
                return
            }
            for (i in n.childCount - 1 downTo 0) n.getChild(i)?.let(stack::add)
        }
    }

    private fun find(root: AccessibilityNodeInfo, limit: Int, match: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        val queue = ArrayDeque<AccessibilityNodeInfo>().apply { add(root) }
        var seen = 0
        while (queue.isNotEmpty() && seen++ < limit) {
            val n = queue.removeFirst()
            if (match(n)) return n
            for (i in 0 until n.childCount) n.getChild(i)?.let(queue::add)
        }
        return null
    }

    /** The first eight words, without trailing punctuation: enough to be unique, short enough to match. */
    private fun phrase(text: String) =
        text.split(Regex("\\s+")).take(8).joinToString(" ").trimEnd { !it.isLetterOrDigit() }

    private fun isKeyboard(pkg: String) =
        Settings.Secure.getString(contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)?.startsWith("$pkg/") == true

    override fun onInterrupt() = Unit

    companion object {
        private val BAR_IDS = listOf("url_bar", "location_bar_edit_text", "mozac_browser_toolbar_url_view", "omnibox_text", "url_field")

        /** Browser package → (address bar view id, name). */
        val BROWSERS = mapOf(
            "com.android.chrome" to ("url_bar" to "Chrome"),
            "com.chrome.beta" to ("url_bar" to "Chrome Beta"),
            "com.chrome.dev" to ("url_bar" to "Chrome Dev"),
            "com.brave.browser" to ("url_bar" to "Brave"),
            "com.brave.browser_beta" to ("url_bar" to "Brave Beta"),
            "com.brave.browser_nightly" to ("url_bar" to "Brave Nightly"),
            "com.microsoft.emmx" to ("url_bar" to "Edge"),
            "com.vivaldi.browser" to ("url_bar" to "Vivaldi"),
            "org.mozilla.firefox" to ("mozac_browser_toolbar_url_view" to "Firefox"),
            "com.sec.android.app.sbrowser" to ("location_bar_edit_text" to "Samsung Internet"),
        )
    }
}

/**
 * The offer: a pill that grows out of the camera hole, slides down under the status bar
 * and opens into the Mac's page. Tap to open, swipe up to put it back; it leaves by itself
 * after eight seconds.
 */
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun HandoffPill(camX: Float, camY: Float, camSize: Float, statusTop: Int, close: () -> Unit) {
    val page = Handoff.fromMac.value ?: return
    val scheme = MaterialTheme.colorScheme
    val view = LocalView.current
    val d = LocalDensity.current
    val scope = rememberCoroutineScope()
    val p = remember { Animatable(0f) }
    val macName = Link.macState.value?.name ?: "your Mac"

    fun leave() = scope.launch {
        p.animateTo(0f, spring(dampingRatio = 1f, stiffness = 500f))
        close()
    }
    LaunchedEffect(Unit) {
        view.performHapticFeedback(HapticFeedbackConstants.GESTURE_START)
        p.animateTo(1f, spring(dampingRatio = 0.68f, stiffness = 320f))
        delay(8000)
        leave()
    }

    val cardH = 76.dp
    val boxH = with(d) { statusTop.toDp() } + cardH + 12.dp
    BoxWithConstraints(Modifier.fillMaxWidth().height(boxH)) {
        val widthPx = constraints.maxWidth.toFloat()
        val t = p.value
        val fullW = widthPx - with(d) { 24.dp.toPx() }
        val fullH = with(d) { cardH.toPx() }
        val w = camSize + (fullW - camSize) * t
        val h = camSize + (fullH - camSize) * t
        val cx = camX + (widthPx / 2 - camX) * t
        val cy = camY + (statusTop + 4 * d.density + fullH / 2 - camY) * t
        val contentAlpha = ((t - 0.55f) / 0.45f).coerceIn(0f, 1f)
        Box(
            Modifier
                .offset { IntOffset((cx - w / 2).roundToInt(), (cy - h / 2).roundToInt()) }
                .requiredSize(with(d) { w.toDp() }, with(d) { h.toDp() })
                .clip(RoundedCornerShape(50))
                .background(lerp(Color.Black, scheme.surfaceContainerHigh, t.coerceIn(0f, 1f)))
                .clickable {
                    Handoff.open(page)
                    leave()
                }
                .pointerInput(Unit) {
                    var dy = 0f
                    detectVerticalDragGestures(onDragEnd = { if (dy < -24 * density) leave() }) { _, delta -> dy += delta }
                },
            contentAlignment = Alignment.CenterStart,
        ) {
            if (contentAlpha > 0f) {
                Row(
                    Modifier.alpha(contentAlpha).padding(start = 14.dp, end = 10.dp).fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    SiteIcon(page.icon, 44.dp)
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            "Continue from $macName",
                            style = MaterialTheme.typography.labelMedium,
                            color = scheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            page.title ?: Uri.parse(page.url).host.orEmpty(),
                            style = MaterialTheme.typography.titleMedium,
                            color = scheme.onSurface,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    FilledTonalIconButton(onClick = {
                        Handoff.open(page)
                        leave()
                    }) { Icon(Icons.AutoMirrored.Rounded.OpenInNew, "Open") }
                }
            }
        }
    }
}

/** The site's favicon in a cookie, or the Mac glyph when the site has none. */
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun SiteIcon(icon: ImageBitmap?, size: Dp) {
    val scheme = MaterialTheme.colorScheme
    Box(
        Modifier.size(size).clip(MaterialShapes.Cookie9Sided.toShape()).background(scheme.primaryContainer),
        contentAlignment = Alignment.Center,
    ) {
        if (icon != null) {
            Image(icon, null, Modifier.size(size * 0.55f), contentScale = ContentScale.Fit)
        } else {
            Icon(Icons.Rounded.LaptopMac, null, Modifier.size(size * 0.5f), tint = scheme.onPrimaryContainer)
        }
    }
}
