@file:OptIn(ExperimentalMaterial3ExpressiveApi::class)

package com.tandem.app

import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.clickable
import android.app.DownloadManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.WavyProgressIndicatorDefaults
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.collectAsState
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.LinkOff
import androidx.compose.material.icons.rounded.PriorityHigh
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.automirrored.rounded.InsertDriveFile
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ContainedLoadingIndicator
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearWavyProgressIndicator
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.toShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.pow
import kotlin.math.sin
import kotlin.random.Random

// ---------------------------------------------------------------------------------------
// "Mac connected" half sheet (Fast Pair style)
// ---------------------------------------------------------------------------------------

/**
 * Decides when the "Mac connected" sheet appears: the first connection after pairing,
 * or after app start, or after the link was down for at least a minute, and then at most
 * once per 10 minutes (pairing skips the cooldown), so Wi-Fi blips don't spam it.
 * Shown over other apps when Tandem may draw overlays, else in the app when it's in front.
 */
object ConnectedMoment {
    private const val MIN_GAP_MS = 60_000L
    private const val COOLDOWN_MS = 10 * 60_000L

    @Volatile var justPaired = false
    @Volatile var foreground = false

    /** Mac name for MainActivity's in-app sheet, when the overlay isn't allowed. */
    val inApp = MutableStateFlow<String?>(null)

    private var everConnected = false
    private var disconnectedAt = 0L

    fun watch(c: Context) {
        val app = c.applicationContext
        Link.scope.launch(Dispatchers.Main) {
            var previous = Link.state.value
            Link.state.collect { state ->
                if (state == Link.State.Connected && previous != Link.State.Connected) connected(app)
                if (state != Link.State.Connected && previous == Link.State.Connected) disconnectedAt = SystemClock.elapsedRealtime()
                previous = state
            }
        }
    }

    private fun connected(c: Context) {
        val paired = justPaired
        justPaired = false
        val worthIt = paired || !everConnected || SystemClock.elapsedRealtime() - disconnectedAt >= MIN_GAP_MS
        everConnected = true
        if (!worthIt) return
        val prefs = c.getSharedPreferences("tandem", 0)
        val now = System.currentTimeMillis()
        if (!paired && now - prefs.getLong("connected_sheet_at", 0) < COOLDOWN_MS) return
        val name = Pairing.load(c)?.name ?: "your Mac"
        when {
            // Only inside the app; over other apps it would interrupt (the status notification says it).
            foreground -> inApp.value = name
            else -> return // Not shown, so it doesn't count against the cooldown.
        }
        prefs.edit().putLong("connected_sheet_at", now).apply()
    }
}

private enum class Phase { Connecting, Connected }

/**
 * "Mac connected", as a card that slides down from the top: the Mac (with its wallpaper),
 * Connecting… with the morphing loader, then Connected (CONFIRM haptic). Leaves by itself
 * after a few seconds, or on a tap.
 */
@Composable
fun ConnectedCard(macName: String, onDone: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val view = LocalView.current
    val mac by Link.macState.collectAsState()
    val wallpaper by Wallpapers.mac.collectAsState()
    var phase by remember { mutableStateOf(Phase.Connecting) }
    LaunchedEffect(Unit) {
        delay(1200)
        phase = Phase.Connected
        view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
        delay(3000)
        onDone()
    }
    Row(
        Modifier.fillMaxWidth().clickable { onDone() }.padding(horizontal = 16.dp, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        MacArt(mac?.kind ?: "laptop", Modifier.width(76.dp).aspectRatio(1.5f), wallpaper)
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f)) {
            AnimatedContent(phase, label = "status") { p ->
                Text(if (p == Phase.Connecting) "Connecting…" else "Connected", style = MaterialTheme.typography.titleMedium)
            }
            Text(macName, style = MaterialTheme.typography.bodyMedium, color = scheme.onSurfaceVariant, maxLines = 1)
        }
        AnimatedVisibility(phase == Phase.Connecting, exit = fadeOut() + scaleOut()) {
            LoadingIndicator(Modifier.size(36.dp))
        }
    }
}

/** The Mac, drawn in Compose: a MacBook for "laptop", an iMac for "desktop". */
@Composable
fun MacArt(kind: String, modifier: Modifier = Modifier, wallpaper: ImageBitmap? = null, open: Float = 1f) {
    if (kind == "desktop") DesktopArt(modifier, wallpaper) else LaptopArt(modifier, wallpaper, open)
}

/** Draws [image] over the rectangle, cropped to fill it (like ContentScale.Crop). */
private fun DrawScope.drawCover(image: ImageBitmap, topLeft: Offset, size: Size) {
    val iw = image.width.toFloat()
    val ih = image.height.toFloat()
    val target = size.width / size.height
    val (sw, sh) = if (iw / ih > target) ih * target to ih else iw to iw / target
    drawImage(
        image,
        srcOffset = IntOffset(((iw - sw) / 2).toInt(), ((ih - sh) / 2).toInt()),
        srcSize = IntSize(sw.toInt().coerceAtLeast(1), sh.toInt().coerceAtLeast(1)),
        dstOffset = IntOffset(topLeft.x.toInt(), topLeft.y.toInt()),
        dstSize = IntSize(size.width.toInt() + 1, size.height.toInt() + 1),
        filterQuality = FilterQuality.High,
    )
}

/**
 * A MacBook, open, seen slightly from above: aluminium-rimmed lid with a thin black bezel
 * and notch, a wallpaper in the dynamic colours, the hinge, and a keyboard deck in
 * perspective with keys, trackpad and a front lip with the thumb notch.
 */
@Composable
fun LaptopArt(modifier: Modifier = Modifier, wallpaper: ImageBitmap? = null, open: Float = 1f) {
    val scheme = MaterialTheme.colorScheme
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        val lipH = h * 0.035f
        val deckTop = h * 0.79f
        val lidL = w * 0.1f
        val lidR = w * 0.9f
        val lidW = lidR - lidL

        // Soft contact shadow.
        drawOval(
            Brush.radialGradient(listOf(Color.Black.copy(alpha = 0.22f), Color.Transparent), Offset(w / 2, h - lipH * 0.2f), w * 0.5f),
            topLeft = Offset(0f, h - lipH * 2.2f), size = Size(w, lipH * 3.4f),
        )

        // Lid: aluminium rim, black bezel, screen. [open] < 1 folds it down onto the hinge
        // (foreshortened), so animating it to 1 reads as the lid opening.
        val rim = w * 0.006f
        val lidCorner = w * 0.035f
        scale(scaleX = 1f, scaleY = open.coerceIn(0.02f, 1f), pivot = Offset(w / 2, deckTop)) {
            drawRoundRect(Color(0xFF9EA1A8), Offset(lidL, 0f), Size(lidW, deckTop), CornerRadius(lidCorner))
            drawRoundRect(Color(0xFF111114), Offset(lidL + rim, rim), Size(lidW - 2 * rim, deckTop - rim), CornerRadius(lidCorner - rim))
            val bezel = w * 0.016f
            val sTl = Offset(lidL + rim + bezel, rim + bezel)
            val sSize = Size(lidW - 2 * (rim + bezel), deckTop - rim - bezel * 1.9f)
            val screen = Path().apply {
                addRoundRect(androidx.compose.ui.geometry.RoundRect(
                    sTl.x, sTl.y, sTl.x + sSize.width, sTl.y + sSize.height,
                    topLeftCornerRadius = CornerRadius(lidCorner * 0.55f), topRightCornerRadius = CornerRadius(lidCorner * 0.55f),
                ))
            }
            clipPath(screen) {
                if (wallpaper != null) {
                    drawCover(wallpaper, sTl, sSize)
                } else {
                    drawRect(Brush.linearGradient(listOf(scheme.primary, scheme.tertiary), sTl, sTl + Offset(sSize.width, sSize.height)), sTl, sSize)
                    fun blob(fx: Float, fy: Float, r: Float, color: Color) {
                        val c = Offset(sTl.x + sSize.width * fx, sTl.y + sSize.height * fy)
                        drawCircle(Brush.radialGradient(listOf(color, Color.Transparent), c, sSize.width * r), sSize.width * r, c)
                    }
                    blob(0.22f, 0.95f, 0.6f, scheme.primaryContainer)
                    blob(0.88f, 0.1f, 0.45f, scheme.tertiaryContainer.copy(alpha = 0.9f))
                    blob(0.6f, 0.55f, 0.3f, scheme.secondary.copy(alpha = 0.45f))
                }
                // Glass sheen.
                drawRect(
                    Brush.linearGradient(listOf(Color.White.copy(alpha = 0.16f), Color.Transparent), sTl, sTl + Offset(sSize.width * 0.6f, sSize.height)),
                    sTl, sSize,
                )
                // Menu bar.
                drawRect(Color.White.copy(alpha = 0.18f), sTl, Size(sSize.width, sSize.height * 0.045f))
            }
            val notchW = lidW * 0.12f
            drawRoundRect(Color(0xFF111114), Offset(w / 2 - notchW / 2, sTl.y - 1f), Size(notchW, sSize.height * 0.05f), CornerRadius(bezel * 0.8f))
            drawCircle(Color(0xFF2A2F3A), bezel * 0.22f, Offset(w / 2, sTl.y + sSize.height * 0.022f))
            // Dim while it's still closing up: the screen lights as the lid comes up.
            if (open < 1f) drawRect(Color.Black.copy(alpha = (1f - open) * 0.6f), sTl, sSize)
        }

        // Hinge.
        drawRect(
            Brush.verticalGradient(listOf(Color(0xFF3A3B40), Color(0xFF7D8087)), deckTop - h * 0.012f, deckTop),
            Offset(lidL + lidCorner, deckTop - h * 0.012f), Size(lidW - 2 * lidCorner, h * 0.012f),
        )

        // Keyboard deck in perspective: narrow at the hinge, full width at the front.
        val frontY = h - lipH
        val deck = Path().apply {
            moveTo(lidL, deckTop)
            lineTo(lidR, deckTop)
            lineTo(w, frontY)
            lineTo(0f, frontY)
            close()
        }
        drawPath(deck, Brush.verticalGradient(listOf(Color(0xFFDADCE0), Color(0xFFBFC2C8)), deckTop, frontY))
        fun lerpX(fromL: Float, fromR: Float, toL: Float, toR: Float, f: Float) = Pair(fromL + (toL - fromL) * f, fromR + (toR - fromR) * f)
        val deckH = frontY - deckTop
        // Keys: a darker well with row lines.
        val (k0l, k0r) = lerpX(lidL, lidR, 0f, w, 0.12f)
        val (k1l, k1r) = lerpX(lidL, lidR, 0f, w, 0.55f)
        val kInset0 = (k0r - k0l) * 0.06f
        val kInset1 = (k1r - k1l) * 0.06f
        val keys = Path().apply {
            moveTo(k0l + kInset0, deckTop + deckH * 0.12f)
            lineTo(k0r - kInset0, deckTop + deckH * 0.12f)
            lineTo(k1r - kInset1, deckTop + deckH * 0.55f)
            lineTo(k1l + kInset1, deckTop + deckH * 0.55f)
            close()
        }
        drawPath(keys, Color(0xFF2B2C31).copy(alpha = 0.82f))
        for (row in 1..4) {
            val f = 0.12f + (0.55f - 0.12f) * row / 5f
            val (l, r) = lerpX(lidL, lidR, 0f, w, f)
            val inset = (r - l) * 0.06f
            drawLine(Color(0xFFBFC2C8).copy(alpha = 0.5f), Offset(l + inset, deckTop + deckH * f), Offset(r - inset, deckTop + deckH * f), strokeWidth = h * 0.003f)
        }
        // Trackpad.
        val (t0l, t0r) = lerpX(lidL, lidR, 0f, w, 0.62f)
        val (t1l, t1r) = lerpX(lidL, lidR, 0f, w, 0.94f)
        val tw0 = (t0r - t0l) * 0.2f
        val tw1 = (t1r - t1l) * 0.2f
        val pad = Path().apply {
            moveTo((t0l + t0r) / 2 - tw0, deckTop + deckH * 0.62f)
            lineTo((t0l + t0r) / 2 + tw0, deckTop + deckH * 0.62f)
            lineTo((t1l + t1r) / 2 + tw1, deckTop + deckH * 0.94f)
            lineTo((t1l + t1r) / 2 - tw1, deckTop + deckH * 0.94f)
            close()
        }
        drawPath(pad, Color.Black.copy(alpha = 0.07f))
        drawPath(pad, Color.Black.copy(alpha = 0.12f), style = Stroke(width = h * 0.003f))

        // Front lip with the thumb notch.
        drawRoundRect(
            Brush.verticalGradient(listOf(Color(0xFFA7AAB0), Color(0xFF85888F)), frontY, h),
            Offset(0f, frontY), Size(w, lipH), CornerRadius(lipH * 0.5f, lipH * 0.9f),
        )
        drawRoundRect(Color(0xFF6F7279), Offset(w / 2 - w * 0.07f, frontY), Size(w * 0.14f, lipH * 0.45f), CornerRadius(lipH * 0.4f))
    }
}

/** An iMac: thin black bezel, wallpaper, a chin tinted with the dynamic colour, and the stand. */
@Composable
private fun DesktopArt(modifier: Modifier = Modifier, wallpaper: ImageBitmap? = null) {
    val scheme = MaterialTheme.colorScheme
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        val dispW = w * 0.82f
        val dispL = (w - dispW) / 2
        val dispH = h * 0.78f
        val chinH = dispH * 0.16f
        val corner = w * 0.025f
        drawOval(
            Brush.radialGradient(listOf(Color.Black.copy(alpha = 0.2f), Color.Transparent), Offset(w / 2, h), w * 0.3f),
            topLeft = Offset(w * 0.2f, h * 0.95f), size = Size(w * 0.6f, h * 0.06f),
        )
        // Stand.
        val stand = Path().apply {
            moveTo(w / 2 - w * 0.07f, dispH - 2f)
            lineTo(w / 2 + w * 0.07f, dispH - 2f)
            lineTo(w / 2 + w * 0.1f, h * 0.96f)
            lineTo(w / 2 - w * 0.1f, h * 0.96f)
            close()
        }
        drawPath(stand, Brush.verticalGradient(listOf(Color(0xFFB9BCC2), Color(0xFF9DA0A7)), dispH, h))
        drawRoundRect(Color(0xFF9DA0A7), Offset(w / 2 - w * 0.12f, h * 0.95f), Size(w * 0.24f, h * 0.025f), CornerRadius(h * 0.01f))
        // Body and chin.
        drawRoundRect(scheme.primaryContainer, Offset(dispL, 0f), Size(dispW, dispH), CornerRadius(corner))
        drawRoundRect(Color(0xFF111114), Offset(dispL, 0f), Size(dispW, dispH - chinH), CornerRadius(corner, corner))
        val bezel = w * 0.014f
        val sTl = Offset(dispL + bezel, bezel)
        val sSize = Size(dispW - 2 * bezel, dispH - chinH - 2 * bezel)
        if (wallpaper != null) {
            clipRect(sTl.x, sTl.y, sTl.x + sSize.width, sTl.y + sSize.height) { drawCover(wallpaper, sTl, sSize) }
        } else {
            drawRoundRect(Brush.linearGradient(listOf(scheme.primary, scheme.tertiary), sTl, sTl + Offset(sSize.width, sSize.height)), sTl, sSize, CornerRadius(corner * 0.4f))
            val c = Offset(sTl.x + sSize.width * 0.25f, sTl.y + sSize.height * 0.9f)
            clipRect(sTl.x, sTl.y, sTl.x + sSize.width, sTl.y + sSize.height) {
                drawCircle(Brush.radialGradient(listOf(scheme.primaryContainer, Color.Transparent), c, sSize.width * 0.55f), sSize.width * 0.55f, c)
            }
        }
    }
}

// ---------------------------------------------------------------------------------------
// Shared bits
// ---------------------------------------------------------------------------------------

/** Rises from the bottom (or drops from the top) with the motion scheme's spring; `dismiss` sends it back, then [onGone]. */
@Composable
fun SlideUp(onGone: () -> Unit, fromTop: Boolean = false, content: @Composable (dismiss: () -> Unit) -> Unit) {
    val visible = remember { MutableTransitionState(false) }
    val motion = MaterialTheme.motionScheme
    LaunchedEffect(Unit) {
        visible.targetState = true
        snapshotFlow { visible.isIdle && !visible.currentState && !visible.targetState }.first { it }
        onGone()
    }
    AnimatedVisibility(
        visible,
        enter = slideInVertically(motion.defaultSpatialSpec()) { if (fromTop) -it else it } + fadeIn(motion.defaultEffectsSpec()),
        exit = slideOutVertically(motion.fastSpatialSpec()) { if (fromTop) -it else it } + fadeOut(motion.fastEffectsSpec()),
    ) {
        content { visible.targetState = false }
    }
}

/**
 * A floating rounded card. The padding leaves room for its shadow inside the window, and
 * [bottomInsetPx] lifts it above the navigation bar (overlay windows span the whole bottom edge).
 */
@Composable
fun FloatingCard(bottomInsetPx: Int = 0, topInsetPx: Int = 0, top: Boolean = false, content: @Composable () -> Unit) {
    val d = LocalDensity.current
    val bottom = with(d) { bottomInsetPx.toDp() }
    val topInset = with(d) { topInsetPx.toDp() }
    val pad = if (top) Modifier.padding(start = 12.dp, end = 12.dp, top = topInset + 6.dp, bottom = 20.dp)
        else Modifier.padding(start = 12.dp, end = 12.dp, top = 20.dp, bottom = 12.dp + bottom)
    Box(Modifier.fillMaxWidth().then(pad)) {
        Surface(
            shape = RoundedCornerShape(28.dp),
            color = MaterialTheme.colorScheme.surfaceContainerLow,
            shadowElevation = 6.dp,
            modifier = Modifier.fillMaxWidth(),
        ) { content() }
    }
}

// ---------------------------------------------------------------------------------------
// File send / receive moment
// ---------------------------------------------------------------------------------------

/** Progress of one batch of files, written from the link's threads and read by the card. */
class Transfer(val sending: Boolean, val macName: String) {
    var names by mutableStateOf(listOf<String>())
    var total by mutableLongStateOf(0L)
    var done by mutableLongStateOf(0L)
    var finished by mutableStateOf(false)
    var failed by mutableStateOf(false)
    var cancelled by mutableStateOf(false)
    /** Files saved so far (receiving). */
    var saved by mutableStateOf(listOf<Pair<Uri, String>>())
    /** Cancel button handler, set by whoever runs the transfer. */
    @Volatile var onCancel: (() -> Unit)? = null
    /** Retry, offered on the card when a send didn't finish or the Mac was unreachable. */
    var onRetry by mutableStateOf<(() -> Unit)?>(null)
    /** The Mac couldn't be reached at all (nothing was sent). */
    var unreachable by mutableStateOf(false)
    /** Retrying: waiting for the link to come up. */
    var waiting by mutableStateOf(false)
    @Volatile var closed = false
    /** Last time bytes moved (uptime ms), for the stall watchdog. */
    @Volatile var touchedAt = SystemClock.uptimeMillis()

    val running get() = !finished && !failed && !cancelled && !waiting
    val fraction get() = if (total > 0) (done.toFloat() / total).coerceIn(0f, 1f) else 0f
    val title get() = when (names.size) {
        0 -> "Files"
        1 -> names[0]
        else -> "${names.size} files"
    }

    fun progress(bytes: Long) {
        done = bytes
        touchedAt = SystemClock.uptimeMillis()
    }
}

private const val CARD_DELAY_MS = 450L
private const val WAVE_MS = 1700

/** Only one shockwave at a time, however many transfers start together. */
private var waveActive = false

/**
 * For incoming files: the shockwave over everything, then the card. Returns false if
 * overlays aren't allowed. Call once per [Transfer].
 */
fun showTransferOverlay(c: Context, t: Transfer): Boolean {
    if (!Overlay.allowed(c)) return false
    Handler(Looper.getMainLooper()).post {
        if (!waveActive) {
            waveActive = true
            Handler(Looper.getMainLooper()).postDelayed({ waveActive = false }, WAVE_MS + 1500L) // In case the window never showed.
            Overlay.show(c, fullScreen = true) { window ->
                Burst(
                    onBlur = { window.setBlur((it * 64).toInt()) },
                    onEnd = { waveActive = false; window.close() },
                )
            }
        }
        Overlay.show(c, fullScreen = false, top = true) { window ->
            var card by remember { mutableStateOf(false) }
            LaunchedEffect(Unit) {
                delay(CARD_DELAY_MS)
                card = true
            }
            if (card) {
                SlideUp(onGone = { t.closed = true; window.close() }, fromTop = true) { dismiss -> TransferCard(t, window.topInsetPx, dismiss) }
            }
        }
    }
    return true
}

/** In an activity (sending from the share sheet): the shockwave and the card in one composition. */
@Composable
fun TransferMoment(t: Transfer, onBlur: (Float) -> Unit, onClose: () -> Unit) {
    var wave by remember { mutableStateOf(true) }
    var card by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        delay(CARD_DELAY_MS)
        card = true
    }
    Box(Modifier.fillMaxSize()) {
        if (wave) Burst(onBlur = onBlur, onEnd = { wave = false })
        Box(Modifier.align(Alignment.TopCenter).statusBarsPadding()) {
            if (card) SlideUp(onGone = { t.closed = true; onClose() }, fromTop = true) { dismiss -> TransferCard(t, 0, dismiss) }
        }
    }
}

/**
 * File icon in a MaterialShapes container, name, direction, wavy progress of bytes on
 * the wire, and Cancel. Stays at least 1.2 s and lets the bar reach 100 % before it
 * settles to a check; then closes itself.
 */
@Composable
fun TransferCard(t: Transfer, topInsetPx: Int, onClose: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val view = LocalView.current
    val shownAt = remember { SystemClock.uptimeMillis() }
    val progress by animateFloatAsState(if (t.finished) 1f else t.fraction, tween(450), label = "bytes")
    var settled by remember { mutableStateOf(false) }
    val openable = !t.sending && t.saved.isNotEmpty()
    val scope = rememberCoroutineScope()
    // Cancel is answered by the UI right away; the link and the copy catch up in the background.
    var cancelling by remember { mutableStateOf(false) }
    val wave by animateFloatAsState(if (cancelling || t.cancelled) 0f else 1f, tween(90), label = "wave")
    fun cancel() {
        if (cancelling) return
        cancelling = true
        view.performHapticFeedback(HapticFeedbackConstants.REJECT)
        Link.scope.launch { t.onCancel?.invoke() }
        scope.launch {
            delay(260)
            t.cancelled = true
        }
    }

    LaunchedEffect(t.finished) {
        settled = false
        if (!t.finished) return@LaunchedEffect
        delay((1200 - (SystemClock.uptimeMillis() - shownAt)).coerceAtLeast(0))
        snapshotFlow { progress }.first { it >= 0.999f }
        settled = true // The orb pops into a check, with the CONFIRM haptic.
    }
    LaunchedEffect(settled, t.failed, t.cancelled, t.onRetry) {
        if (!settled && !t.failed && !t.cancelled) return@LaunchedEffect
        delay(
            when {
                t.cancelled -> 700
                t.failed && t.onRetry != null -> 8000 // Long enough to tap Retry.
                settled && openable -> 5000
                else -> 2600
            },
        )
        onClose()
    }
    // Watchdog: a transfer that stops moving (Mac gone, link stuck) doesn't leave the card up.
    LaunchedEffect(Unit) {
        while (true) {
            delay(5000)
            if (t.running && SystemClock.uptimeMillis() - t.touchedAt > 30_000) t.failed = true
        }
    }

    FloatingCard(topInsetPx = topInsetPx, top = true) {
        Column(Modifier.padding(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                // The state orb: file (idle), working while reconnecting, check (success), error, cancelled.
                val (tone, icon) = when {
                    t.failed -> Tone.Error to (if (t.unreachable) Icons.Rounded.LinkOff else Icons.Rounded.PriorityHigh)
                    t.cancelled || cancelling -> Tone.Idle to Icons.Rounded.Close
                    settled -> Tone.Success to Icons.Rounded.Check
                    t.waiting -> Tone.Working to null
                    else -> Tone.Idle to Icons.AutoMirrored.Rounded.InsertDriveFile
                }
                StateOrb(tone, icon, 52.dp)
                Spacer(Modifier.width(16.dp))
                Column(Modifier.weight(1f)) {
                    Text(t.title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        when {
                            t.cancelled -> "Cancelled"
                            cancelling -> "Cancelling…"
                            t.failed && t.unreachable -> "Can't reach ${t.macName}"
                            t.failed -> "Didn't finish"
                            t.waiting -> "Connecting to ${t.macName}…"
                            settled -> if (t.sending) "Sent" else "Saved to Downloads"
                            t.sending -> "Sending to ${t.macName}"
                            else -> "Receiving from ${t.macName}"
                        },
                        style = MaterialTheme.typography.bodyMedium,
                        color = scheme.onSurfaceVariant,
                    )
                }
                Spacer(Modifier.width(8.dp))
                when {
                    settled && openable -> FilledTonalButton({ open(context, t); onClose() }, shapes = ButtonDefaults.shapes()) { Text("Open") }
                    t.failed && t.onRetry != null -> FilledTonalButton({ t.onRetry?.invoke() }, shapes = ButtonDefaults.shapes()) { Text("Retry") }
                    t.running || cancelling -> {
                        // Pressed shape and disabled from the tap onwards.
                        val shapes = ButtonDefaults.shapes()
                        TextButton(
                            ::cancel,
                            enabled = !cancelling,
                            shapes = if (cancelling) ButtonDefaults.shapes(shapes.pressedShape, shapes.pressedShape) else shapes,
                        ) { Text("Cancel") }
                    }
                }
            }
            AnimatedVisibility(!settled && !t.failed && !t.cancelled, enter = expandVertically() + fadeIn(), exit = shrinkVertically() + fadeOut()) {
                Column {
                    Spacer(Modifier.height(16.dp))
                    // On cancel the wave stops and flattens into a line within ~100 ms.
                    if (t.total > 0 || t.finished) {
                        LinearWavyProgressIndicator(
                            progress = { progress },
                            modifier = Modifier.fillMaxWidth(),
                            amplitude = { p -> WavyProgressIndicatorDefaults.indicatorAmplitude(p) * wave },
                            waveSpeed = if (cancelling) 0.dp else WavyProgressIndicatorDefaults.LinearDeterminateWavelength,
                        )
                    } else {
                        LinearWavyProgressIndicator(
                            Modifier.fillMaxWidth(),
                            amplitude = wave,
                            waveSpeed = if (cancelling) 0.dp else WavyProgressIndicatorDefaults.LinearIndeterminateWavelength,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun FileOrCheck(done: Boolean) {
    val scheme = MaterialTheme.colorScheme
    AnimatedContent(
        done,
        transitionSpec = {
            (fadeIn() + scaleIn(spring(Spring.DampingRatioMediumBouncy, Spring.StiffnessMediumLow), initialScale = 0.4f)) togetherWith
                (fadeOut() + scaleOut(targetScale = 0.6f))
        },
        contentAlignment = Alignment.Center,
        label = "fileCheck",
    ) { d ->
        Box(
            Modifier.fillMaxSize()
                .clip((if (d) MaterialShapes.Cookie9Sided else MaterialShapes.Clover4Leaf).toShape())
                .background(if (d) scheme.primary else scheme.primaryContainer),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                if (d) Icons.Rounded.Check else Icons.AutoMirrored.Rounded.InsertDriveFile, null,
                tint = if (d) scheme.onPrimary else scheme.onPrimaryContainer,
            )
        }
    }
}

private fun open(c: Context, t: Transfer) {
    val single = t.saved.singleOrNull()
    if (single != null) {
        Opener.open(c, single.first, single.second, t.names.singleOrNull())
    } else {
        runCatching { c.startActivity(Intent(DownloadManager.ACTION_VIEW_DOWNLOADS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }
}

/**
 * NameDrop-style burst: concentric liquid ripples roll out from below the bottom edge,
 * glitter rides the leading wavefront and twinkles out, and the screen edges glow as the
 * waves pass. [onBlur] gets 0→1→0 for the window's blur-behind radius. One Canvas driven
 * by frame time; paths are reused between frames.
 */
@Composable
fun Shockwave(onBlur: (Float) -> Unit, onEnd: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val primary = scheme.primary
    val tertiary = scheme.tertiary
    val sparkleColors = remember(scheme) { listOf(primary, tertiary, Color.White, scheme.primaryContainer) }
    val sparkles = remember { List(120) { Sparkle(Random(it * 7919)) } }
    val paths = remember { List(RIPPLES) { Path() } }
    var t by remember { mutableFloatStateOf(0f) }
    LaunchedEffect(Unit) {
        val start = withFrameNanos { it }
        while (t < 1f) {
            val now = withFrameNanos { it }
            t = ((now - start) / 1_000_000f / WAVE_MS).coerceAtMost(1f)
            onBlur(sin(PI * t).toFloat().pow(0.7f))
        }
        onBlur(0f)
        onEnd()
    }
    Canvas(Modifier.fillMaxSize()) {
        val w = size.width
        val h = size.height
        val center = Offset(w / 2, h + 32.dp.toPx())
        val maxR = hypot(w / 2, h + 32.dp.toPx()) * 1.08f

        // Soft wash, strongest as the waves cross the middle.
        drawRect(primary.copy(alpha = 0.10f * sin(PI * t).toFloat()))

        // Ripples: each starts a little later, rolls out with ease-out, wobbles like liquid and fades.
        var leadR = 0f
        for (i in 0 until RIPPLES) {
            val local = ((t - i * 0.13f) / 0.72f).coerceIn(0f, 1f)
            if (local <= 0f) continue
            val eased = 1 - (1 - local).pow(3)
            val r = maxR * eased
            if (i == 0) leadR = r
            val fade = (1 - local).pow(1.2f) * (1f - i * 0.16f)
            val wobble = 10.dp.toPx() * (1 - local)
            val path = paths[i]
            path.reset()
            val steps = 72
            for (k in 0..steps) {
                val a = (PI * 0.92 + PI * 1.16 * k / steps).toFloat()
                val rr = r + wobble * sin(a * 7 + t * 14 + i * 1.7f)
                val x = center.x + cos(a) * rr
                val y = center.y + sin(a) * rr
                if (k == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            val color = if (i % 2 == 0) primary else tertiary
            drawPath(path, color.copy(alpha = 0.14f * fade), style = Stroke(width = 44.dp.toPx(), cap = StrokeCap.Round))
            drawPath(path, color.copy(alpha = 0.30f * fade), style = Stroke(width = 16.dp.toPx(), cap = StrokeCap.Round))
            drawPath(path, Color.White.copy(alpha = 0.85f * fade), style = Stroke(width = 2.5.dp.toPx(), cap = StrokeCap.Round))
        }

        // Edges glow as the waves reach them: bottom first, then the sides, then the top.
        fun pulse(at: Float) = exp(-((t - at) / 0.2f).pow(2)) * 0.9f
        val edge = 36.dp.toPx()
        drawRect(Brush.verticalGradient(listOf(Color.Transparent, tertiary.copy(alpha = pulse(0.1f))), h - edge, h), Offset(0f, h - edge), Size(w, edge))
        drawRect(Brush.horizontalGradient(listOf(primary.copy(alpha = pulse(0.35f)), Color.Transparent), 0f, edge), Offset.Zero, Size(edge, h))
        drawRect(Brush.horizontalGradient(listOf(Color.Transparent, primary.copy(alpha = pulse(0.35f))), w - edge, w), Offset(w - edge, 0f), Size(edge, h))
        drawRect(Brush.verticalGradient(listOf(tertiary.copy(alpha = pulse(0.6f)), Color.Transparent), 0f, edge), Offset.Zero, Size(w, edge))

        // Glitter riding the leading wave, twinkling out.
        val band = 64.dp.toPx()
        for (s in sparkles) {
            val life = (t - s.delay) / s.span
            if (life < 0f || life > 1f) continue
            val pr = leadR * s.lag + s.jitter * band
            val pos = Offset(center.x + cos(s.angle) * pr, center.y + sin(s.angle) * pr)
            if (pos.x < -20 || pos.x > w + 20 || pos.y < -20 || pos.y > h + 20) continue
            val twinkle = 0.5f + 0.5f * sin(s.phase + t * s.speed)
            val a = (1 - life) * twinkle
            val radius = s.size.dp.toPx() * (0.6f + 0.6f * twinkle)
            drawCircle(sparkleColors[s.color].copy(alpha = a * 0.35f), radius * 2.4f, pos)
            if (s.star) {
                val arm = radius * 2.6f
                drawLine(Color.White.copy(alpha = a), Offset(pos.x - arm, pos.y), Offset(pos.x + arm, pos.y), radius * 0.35f, StrokeCap.Round)
                drawLine(Color.White.copy(alpha = a), Offset(pos.x, pos.y - arm), Offset(pos.x, pos.y + arm), radius * 0.35f, StrokeCap.Round)
            }
            drawCircle(Color.White.copy(alpha = a), radius * 0.6f, pos)
        }
    }
}

private const val RIPPLES = 4

private class Sparkle(rnd: Random) {
    val angle = (PI + rnd.nextDouble() * PI).toFloat() // Upper half: the waves start below the bottom edge.
    val lag = 0.86f + rnd.nextFloat() * 0.14f
    val jitter = rnd.nextFloat() * 0.6f - 0.3f
    val delay = rnd.nextFloat() * 0.15f
    val span = 0.45f + rnd.nextFloat() * 0.45f
    val phase = rnd.nextFloat() * 6.28f
    val speed = 10f + rnd.nextFloat() * 22f
    val size = 1.2f + rnd.nextFloat() * 2.2f
    val color = rnd.nextInt(4)
    val star = rnd.nextFloat() < 0.35f
}
