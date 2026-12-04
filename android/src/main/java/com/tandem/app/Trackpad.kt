@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)

package com.tandem.app

import android.os.Build
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import android.view.View
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.rounded.KeyboardReturn
import androidx.compose.material.icons.automirrored.rounded.KeyboardTab
import androidx.compose.material.icons.automirrored.rounded.Backspace
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.Mouse
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.FilledTonalIconToggleButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.toShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.tandem.shared.Msg
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/**
 * The phone as the Mac's trackpad. One finger moves (with acceleration), tap clicks,
 * double-tap double-clicks, two-finger tap right-clicks, two fingers scroll with momentum,
 * hold then move drags, three-finger swipes do Mission Control, App Exposé and Spaces.
 */
@Composable
fun TrackpadScreen(connected: Boolean, macName: String) {
    val view = LocalView.current
    DisposableEffect(view) {
        view.keepScreenOn = true
        onDispose { view.keepScreenOn = false }
    }
    var typing by remember { mutableStateOf(false) }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Trackpad") },
                actions = {
                    if (connected) {
                        FilledTonalIconToggleButton(
                            checked = typing,
                            onCheckedChange = { typing = it },
                            shapes = IconButtonDefaults.toggleableShapes(),
                        ) { Icon(Icons.Rounded.Keyboard, "Keyboard") }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
            )
        },
        containerColor = MaterialTheme.colorScheme.surfaceContainer,
        contentWindowInsets = WindowInsets(0),
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize().imePadding()) {
            if (!connected) {
                NotConnected(macName)
                return@Column
            }
            Pad(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp))
            AnimatedVisibility(typing, enter = expandVertically() + fadeIn(), exit = shrinkVertically() + fadeOut()) {
                Keyboard(onClose = { typing = false })
            }
        }
    }
}

@Composable
private fun NotConnected(macName: String) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        StatePanel(
            Tone.Idle, Icons.Rounded.Mouse, "Connect to $macName to use the trackpad",
            body = "The trackpad is available while your Mac is connected.",
            orbSize = OrbSize.Hero,
        )
    }
}

// ---------------------------------------------------------------------------------------
// The touch surface
// ---------------------------------------------------------------------------------------

private const val HOLD_MS = 350L
private const val TAP_MS = 250L
private const val DOUBLE_TAP_MS = 320L
private const val FLUSH_MS = 8L // ≤ 120 messages a second

/** Coalesces moves and scrolls; buttons, clicks and gestures flush them first so order is kept. */
private class Sender {
    var mx = 0.0
    var my = 0.0
    var sx = 0.0
    var sy = 0.0

    fun flush() {
        if (mx != 0.0 || my != 0.0) Link.send(Msg.TpMove(mx, my))
        if (sx != 0.0 || sy != 0.0) Link.send(Msg.TpScroll(sx, sy))
        mx = 0.0; my = 0.0; sx = 0.0; sy = 0.0
    }

    fun now(msg: Msg) {
        flush()
        Link.send(msg)
    }
}

/** Finger trails and tap ripples, drawn behind the touch surface. */
private class Marks {
    class Point(val pos: Offset, val time: Long)
    class Ripple(val pos: Offset, val time: Long, val strong: Boolean)

    val trails = HashMap<PointerId, ArrayDeque<Point>>()
    val ripples = ArrayList<Ripple>()

    fun add(id: PointerId, pos: Offset, time: Long) {
        val trail = trails.getOrPut(id) { ArrayDeque() }
        trail.addLast(Point(pos, time))
        while (trail.size > 24) trail.removeFirst()
    }

    fun alive(now: Long): Boolean {
        trails.values.forEach { t -> while (t.isNotEmpty() && now - t.first().time > 280) t.removeFirst() }
        trails.entries.removeAll { it.value.isEmpty() }
        ripples.removeAll { now - it.time > 450 }
        return trails.isNotEmpty() || ripples.isNotEmpty()
    }
}

private enum class Mode { Undecided, Move, Drag, Scroll, Swipe }

@Composable
private fun Pad(modifier: Modifier) {
    val scheme = MaterialTheme.colorScheme
    val view = LocalView.current
    val density = LocalDensity.current.density
    val sender = remember { Sender() }
    val marks = remember { Marks() }
    var tick by remember { mutableLongStateOf(0L) }
    var touched by remember { mutableStateOf(false) }
    // Momentum scroll velocity in px/ms, decayed every frame after the fingers lift.
    var momentum by remember { mutableStateOf(Offset.Zero) }

    LaunchedEffect(Unit) {
        while (isActive) {
            delay(FLUSH_MS)
            sender.flush()
        }
    }
    LaunchedEffect(Unit) {
        var last = SystemClock.uptimeMillis()
        while (isActive) {
            val now = SystemClock.uptimeMillis()
            val dt = (now - last).coerceIn(1, 32)
            last = now
            val v = momentum
            if (v != Offset.Zero) {
                sender.sx += v.x * dt / density * 2
                sender.sy += v.y * dt / density * 2
                val decayed = v * exp(-dt / 325f)
                momentum = if (decayed.getDistance() < 0.02f) Offset.Zero else decayed
            }
            if (marks.alive(now) || momentum != Offset.Zero) tick = now
            delay(if (momentum != Offset.Zero || marks.trails.isNotEmpty() || marks.ripples.isNotEmpty()) 8 else 48)
        }
    }

    var lastTapAt by remember { mutableLongStateOf(0L) }
    var lastTapPos by remember { mutableStateOf(Offset.Zero) }

    Surface(
        shape = RoundedCornerShape(36.dp),
        color = scheme.surfaceContainerHighest,
        modifier = modifier,
    ) {
        Box(
            Modifier.fillMaxSize().pointerInput(Unit) {
                val slop = viewConfiguration.touchSlop
                val swipeDistance = 56.dp.toPx()
                awaitEachGesture {
                    val first = awaitFirstDown(requireUnconsumed = false)
                    touched = true
                    momentum = Offset.Zero
                    val start = first.uptimeMillis
                    marks.add(first.id, first.position, SystemClock.uptimeMillis())
                    var mode = Mode.Undecided
                    var maxPointers = 1
                    var count = 1
                    var centroid = first.position
                    var lastTime = start
                    var travel = 0f
                    var swipe = Offset.Zero
                    var swiped = false
                    var velocity = Offset.Zero

                    while (true) {
                        val holdLeft = start + HOLD_MS - SystemClock.uptimeMillis()
                        val waitingForHold = mode == Mode.Undecided && maxPointers == 1
                        val event = if (waitingForHold && holdLeft > 0) {
                            withTimeoutOrNull(holdLeft) { awaitPointerEvent() }
                        } else if (waitingForHold) {
                            null
                        } else {
                            awaitPointerEvent()
                        }
                        if (event == null) {
                            // Held still: press the left button; moving now drags.
                            mode = Mode.Drag
                            sender.now(Msg.TpButton("left", down = true))
                            view.haptic(HapticFeedbackConstants.LONG_PRESS)
                            marks.ripples += Marks.Ripple(centroid, SystemClock.uptimeMillis(), strong = true)
                            continue
                        }
                        val pressed = event.changes.filter { it.pressed }
                        if (pressed.isEmpty()) break
                        maxPointers = max(maxPointers, pressed.size)
                        val now = pressed.maxOf { it.uptimeMillis }
                        pressed.forEach { marks.add(it.id, it.position, SystemClock.uptimeMillis()) }
                        val c = Offset(pressed.sumOf { it.position.x.toDouble() }.toFloat() / pressed.size, pressed.sumOf { it.position.y.toDouble() }.toFloat() / pressed.size)
                        if (pressed.size != count) {
                            // Fingers added or lifted: restart the delta from the new centroid.
                            count = pressed.size
                            centroid = c
                            lastTime = now
                            event.changes.forEach { it.consume() }
                            continue
                        }
                        val d = c - centroid
                        val dt = max(1L, now - lastTime)
                        centroid = c
                        lastTime = now
                        travel += d.getDistance()
                        when {
                            count >= 3 -> {
                                mode = Mode.Swipe
                                swipe += d
                                if (!swiped && swipe.getDistance() > swipeDistance) {
                                    swiped = true
                                    val name = if (abs(swipe.y) > abs(swipe.x)) {
                                        if (swipe.y < 0) "mission_control" else "app_expose"
                                    } else {
                                        if (swipe.x < 0) "space_left" else "space_right"
                                    }
                                    sender.now(Msg.TpGesture(name))
                                    view.haptic(if (Build.VERSION.SDK_INT >= 34) HapticFeedbackConstants.GESTURE_THRESHOLD_ACTIVATE else HapticFeedbackConstants.CONFIRM)
                                }
                            }
                            count == 2 && mode != Mode.Drag && mode != Mode.Swipe -> {
                                if (mode != Mode.Scroll && travel > slop) mode = Mode.Scroll
                                if (mode == Mode.Scroll) {
                                    sender.sx += d.x / density * 2
                                    sender.sy += d.y / density * 2
                                    velocity = velocity * 0.6f + (d / dt.toFloat()) * 0.4f
                                }
                            }
                            count == 1 && (mode == Mode.Undecided || mode == Mode.Move || mode == Mode.Drag) -> {
                                if (mode == Mode.Undecided && travel > slop) mode = Mode.Move
                                if (mode != Mode.Undecided) {
                                    // Acceleration: faster finger, more pointer travel per dp.
                                    val speed = d.getDistance() / density / dt // dp per ms
                                    val gain = 1.25f * (1f + 1.4f * min(speed, 2.5f))
                                    sender.mx += d.x / density * gain
                                    sender.my += d.y / density * gain
                                }
                            }
                        }
                        event.changes.forEach { it.consume() }
                    }

                    val upAt = SystemClock.uptimeMillis()
                    val duration = upAt - start
                    when {
                        mode == Mode.Drag -> sender.now(Msg.TpButton("left", down = false))
                        mode == Mode.Undecided && maxPointers == 1 && duration < TAP_MS -> {
                            val double = upAt - lastTapAt < DOUBLE_TAP_MS && (first.position - lastTapPos).getDistance() < 48.dp.toPx()
                            sender.now(Msg.TpClick("left", if (double) 2 else 1))
                            lastTapAt = if (double) 0L else upAt
                            lastTapPos = first.position
                            view.haptic(HapticFeedbackConstants.CONTEXT_CLICK)
                            marks.ripples += Marks.Ripple(first.position, upAt, strong = double)
                        }
                        mode == Mode.Undecided && maxPointers == 2 && duration < TAP_MS + 100 -> {
                            sender.now(Msg.TpClick("right", 1))
                            view.haptic(HapticFeedbackConstants.CONTEXT_CLICK)
                            marks.ripples += Marks.Ripple(centroid, upAt, strong = true)
                        }
                        mode == Mode.Scroll && velocity.getDistance() > 0.15f -> momentum = velocity
                    }
                    tick = upAt
                }
            },
        ) {
            Canvas(Modifier.fillMaxSize()) {
                val now = tick.let { SystemClock.uptimeMillis() }
                for (trail in marks.trails.values) {
                    var prev: Marks.Point? = null
                    for (p in trail) {
                        val age = ((now - p.time) / 280f).coerceIn(0f, 1f)
                        prev?.let { drawLine(scheme.primary.copy(alpha = 0.35f * (1 - age)), it.pos, p.pos, 10.dp.toPx() * (1 - age), StrokeCap.Round) }
                        prev = p
                    }
                    trail.lastOrNull()?.let { drawCircle(scheme.primary.copy(alpha = 0.18f), 28.dp.toPx(), it.pos) }
                }
                for (r in marks.ripples) {
                    val f = ((now - r.time) / 450f).coerceIn(0f, 1f)
                    drawCircle(scheme.primary.copy(alpha = (if (r.strong) 0.3f else 0.2f) * (1 - f)), (24 + 56 * f).dp.toPx(), r.pos)
                }
            }
            AnimatedVisibility(!touched, enter = fadeIn(), exit = fadeOut(), modifier = Modifier.align(Alignment.Center)) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(32.dp)) {
                    Icon(Icons.Rounded.Mouse, null, Modifier.size(40.dp), tint = scheme.onSurfaceVariant)
                    Spacer(Modifier.height(12.dp))
                    Text(
                        "One finger: move, and tap to click.\nTwo fingers: scroll, or tap to right-click.\nPress and hold, then move to drag. Three fingers: Mission Control and Spaces.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = scheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }
    }
}

private fun View.haptic(type: Int) {
    performHapticFeedback(type)
}

// ---------------------------------------------------------------------------------------
// Keyboard
// ---------------------------------------------------------------------------------------

private const val SENTINEL = " "

/**
 * Types on the Mac. A hidden field holds one sentinel character, so every insertion is
 * new text (`tp_text`) and every deletion is a Delete key (`tp_key`). Password input type
 * keeps the IME from composing words, so letters go across as they're typed.
 */
@Composable
private fun Keyboard(onClose: () -> Unit) {
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    var value by remember { mutableStateOf(TextFieldValue(SENTINEL, TextRange(SENTINEL.length))) }
    LaunchedEffect(Unit) {
        focus.requestFocus()
        keyboard?.show()
    }
    DisposableEffect(Unit) { onDispose { keyboard?.hide() } }

    Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp)) {
        BasicTextField(
            value = value,
            onValueChange = { next ->
                val text = next.text
                when {
                    text.length < SENTINEL.length -> repeat(SENTINEL.length - text.length) { Link.send(Msg.TpKey("delete")) }
                    text.startsWith(SENTINEL) -> typeOut(text.substring(SENTINEL.length))
                    else -> typeOut(text)
                }
                value = TextFieldValue(SENTINEL, TextRange(SENTINEL.length))
            },
            keyboardOptions = KeyboardOptions(
                keyboardType = KeyboardType.Password,
                autoCorrectEnabled = false,
                imeAction = ImeAction.Send,
            ),
            keyboardActions = KeyboardActions(onAny = { Link.send(Msg.TpKey("return")) }),
            singleLine = true,
            modifier = Modifier.size(1.dp).alpha(0f).focusRequester(focus),
        )
        Row(
            Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            KeyButton("Escape", null, "esc") { Link.send(Msg.TpKey("escape")) }
            KeyButton("Tab", Icons.AutoMirrored.Rounded.KeyboardTab) { Link.send(Msg.TpKey("tab")) }
            KeyButton("Left", Icons.AutoMirrored.Rounded.KeyboardArrowLeft) { Link.send(Msg.TpKey("left")) }
            KeyButton("Up", Icons.Rounded.KeyboardArrowUp) { Link.send(Msg.TpKey("up")) }
            KeyButton("Down", Icons.Rounded.KeyboardArrowDown) { Link.send(Msg.TpKey("down")) }
            KeyButton("Right", Icons.AutoMirrored.Rounded.KeyboardArrowRight) { Link.send(Msg.TpKey("right")) }
            KeyButton("Delete", Icons.AutoMirrored.Rounded.Backspace) { Link.send(Msg.TpKey("delete")) }
            KeyButton("Return", Icons.AutoMirrored.Rounded.KeyboardReturn) { Link.send(Msg.TpKey("return")) }
            KeyButton("Show keyboard", Icons.Rounded.Keyboard) {
                focus.requestFocus()
                keyboard?.show()
            }
        }
    }
}

/** Sends typed text; a newline is the Return key and a lone space is the Space key. */
private fun typeOut(text: String) {
    if (text.isEmpty()) return
    text.split('\n').forEachIndexed { i, part ->
        if (i > 0) Link.send(Msg.TpKey("return"))
        if (part.isNotEmpty()) Link.send(Msg.TpText(part))
    }
}

@Composable
private fun KeyButton(label: String, icon: ImageVector?, text: String? = null, onClick: () -> Unit) {
    val view = LocalView.current
    FilledTonalIconButton(
        onClick = {
            view.haptic(HapticFeedbackConstants.KEYBOARD_TAP)
            onClick()
        },
        shapes = IconButtonDefaults.shapes(),
        modifier = Modifier.size(IconButtonDefaults.smallContainerSize(IconButtonDefaults.IconButtonWidthOption.Wide)),
    ) {
        if (icon != null) Icon(icon, label) else Text(text ?: label, style = MaterialTheme.typography.labelLarge)
    }
}
