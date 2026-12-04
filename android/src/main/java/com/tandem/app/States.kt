@file:OptIn(ExperimentalMaterial3ExpressiveApi::class)

package com.tandem.app

import android.view.HapticFeedbackConstants
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.keyframes
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ContainedLoadingIndicator
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.toPath
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Matrix
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.graphics.shapes.Morph
import androidx.graphics.shapes.RoundedPolygon
import kotlinx.coroutines.launch

/**
 * Tandem's state language (DESIGN-STATES.md): one orb whose shape carries the meaning and
 * morphs from state to state, used in panels, banners and chips on every screen.
 */
enum class Tone { Idle, Working, Success, Attention, Error, Offline }

object OrbSize {
    val Hero = 120.dp
    val Panel = 88.dp
    val Inline = 40.dp
    val Chip = 20.dp
}

/** Shared timings, so every state moves the same way. */
private object StateMotion {
    const val BREATHE_MS = 3000
    const val WOBBLE_MS = 600
    const val SHAKE_MS = 450
    val morph = spring<Float>(dampingRatio = 0.7f, stiffness = Spring.StiffnessMediumLow)
    val pop = spring<Float>(dampingRatio = 0.42f, stiffness = Spring.StiffnessMedium) // 0.6 → ~1.08 → 1
}

private fun shapeOf(tone: Tone): RoundedPolygon = when (tone) {
    Tone.Success -> MaterialShapes.Cookie9Sided
    Tone.Attention -> MaterialShapes.Sunny
    Tone.Error -> MaterialShapes.SoftBurst
    else -> MaterialShapes.Circle
}

/**
 * The state orb. Idle: circle, slow breathe. Working: the LoadingIndicator's morphing
 * sequence. Success: Cookie 9, pop and a CONFIRM haptic. Attention: Sunny, one tilt wobble.
 * Error: soft burst, a damped shake and a REJECT haptic. Offline: dashed circle at 70 %.
 * Changing [tone] morphs the shape with a spring; the motion plays on the change only,
 * not when a screen opens already in that state.
 */
@Composable
fun StateOrb(tone: Tone, icon: ImageVector?, size: Dp, modifier: Modifier = Modifier) {
    val scheme = MaterialTheme.colorScheme
    val view = LocalView.current
    val (containerTarget, contentTarget) = when (tone) {
        Tone.Idle -> scheme.surfaceContainerHigh to scheme.onSurfaceVariant
        Tone.Working -> scheme.primaryContainer to scheme.primary
        Tone.Success -> scheme.primary to scheme.onPrimary
        Tone.Attention -> scheme.tertiaryContainer to scheme.onTertiaryContainer
        Tone.Error -> scheme.errorContainer to scheme.onErrorContainer
        Tone.Offline -> Color.Transparent to scheme.onSurfaceVariant
    }
    val container by animateColorAsState(containerTarget, tween(300), label = "orbContainer")
    val content by animateColorAsState(contentTarget, tween(300), label = "orbContent")

    // Shape morph between the static tones.
    var from by remember { mutableStateOf(shapeOf(tone)) }
    var to by remember { mutableStateOf(shapeOf(tone)) }
    val progress = remember { Animatable(1f) }
    val scale = remember { Animatable(1f) }
    val rotation = remember { Animatable(0f) }
    val shift = remember { Animatable(0f) }
    var first by remember { mutableStateOf(true) }
    LaunchedEffect(tone) {
        val target = shapeOf(tone)
        if (target != to) {
            from = to
            to = target
            progress.snapTo(0f)
        }
        val initial = first
        first = false
        if (initial) return@LaunchedEffect
        when (tone) {
            Tone.Success -> {
                view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
                scale.snapTo(0.6f)
                kotlinx.coroutines.coroutineScope {
                    launch { progress.animateTo(1f, StateMotion.morph) }
                    launch { scale.animateTo(1f, StateMotion.pop) }
                }
            }
            Tone.Attention -> kotlinx.coroutines.coroutineScope {
                launch { progress.animateTo(1f, StateMotion.morph) }
                launch {
                    rotation.animateTo(0f, keyframes {
                        durationMillis = StateMotion.WOBBLE_MS
                        10f at 120
                        -7f at 270
                        4f at 420
                        0f at StateMotion.WOBBLE_MS
                    })
                }
            }
            Tone.Error -> {
                view.performHapticFeedback(HapticFeedbackConstants.REJECT)
                kotlinx.coroutines.coroutineScope {
                    launch { progress.animateTo(1f, StateMotion.morph) }
                    launch {
                        val d = size.value * 0.12f
                        shift.animateTo(0f, keyframes {
                            durationMillis = StateMotion.SHAKE_MS
                            d at 60
                            -d at 135
                            d * 0.6f at 210
                            -d * 0.6f at 285
                            d * 0.25f at 360
                            0f at StateMotion.SHAKE_MS
                        })
                    }
                }
            }
            else -> progress.animateTo(1f, StateMotion.morph)
        }
    }
    val breathe = if (tone == Tone.Idle) {
        rememberInfiniteTransition(label = "breathe").animateFloat(
            0.97f, 1f, infiniteRepeatable(tween(StateMotion.BREATHE_MS / 2, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "b",
        ).value
    } else {
        1f
    }
    val morph = remember(from, to) { Morph(from, to) }
    val path = remember { Path() }
    val matrix = remember { Matrix() }

    Box(
        modifier.size(size).graphicsLayer {
            val s = scale.value * breathe
            scaleX = s
            scaleY = s
            rotationZ = rotation.value
            translationX = shift.value * density
            alpha = if (tone == Tone.Offline) 0.7f else 1f
        },
        contentAlignment = Alignment.Center,
    ) {
        AnimatedContent(
            tone == Tone.Working,
            transitionSpec = { fadeIn(tween(200)) + scaleIn(initialScale = 0.8f) togetherWith fadeOut(tween(150)) },
            contentAlignment = Alignment.Center,
            label = "orbWorking",
        ) { working ->
            if (working) {
                ContainedLoadingIndicator(
                    Modifier.fillMaxSize(),
                    containerColor = scheme.primaryContainer,
                    indicatorColor = scheme.primary,
                )
            } else {
                Canvas(Modifier.fillMaxSize()) {
                    path.reset()
                    morph.toPath(progress.value, path)
                    matrix.reset()
                    matrix.scale(this.size.width, this.size.height)
                    path.transform(matrix)
                    if (tone == Tone.Offline) {
                        val w = (this.size.minDimension * 0.06f).coerceAtLeast(1.5f)
                        drawPath(
                            path, scheme.outline,
                            style = Stroke(width = w, pathEffect = PathEffect.dashPathEffect(floatArrayOf(w * 2.2f, w * 1.6f))),
                        )
                    } else {
                        drawPath(path, container)
                    }
                }
            }
        }
        if (icon != null && tone != Tone.Working) {
            AnimatedContent(icon, transitionSpec = { fadeIn(tween(200)) togetherWith fadeOut(tween(120)) }, label = "orbIcon") { i ->
                Icon(i, null, Modifier.size(size * 0.45f), tint = content)
            }
        }
    }
}

/** Full-page or card state: orb, title, body (≤ 2 lines), then a filled action and an optional tonal one. */
@Composable
fun StatePanel(
    tone: Tone,
    icon: ImageVector?,
    title: String,
    modifier: Modifier = Modifier,
    body: String? = null,
    orbSize: Dp = OrbSize.Panel,
    primary: Pair<String, () -> Unit>? = null,
    secondary: Pair<String, () -> Unit>? = null,
    extra: (@Composable () -> Unit)? = null,
) {
    Column(modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        StateOrb(tone, icon, orbSize)
        Spacer(Modifier.height(16.dp))
        Text(title, style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
        if (body != null) {
            Spacer(Modifier.height(8.dp))
            Text(
                body,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
        extra?.let {
            Spacer(Modifier.height(16.dp))
            it()
        }
        if (primary != null || secondary != null) {
            Spacer(Modifier.height(20.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                primary?.let { (label, onClick) -> Button(onClick, shapes = ButtonDefaults.shapes()) { Text(label) } }
                secondary?.let { (label, onClick) -> FilledTonalButton(onClick, shapes = ButtonDefaults.shapes()) { Text(label) } }
            }
        }
    }
}

/** Inline banner at the top of a page that still shows (dimmed) content, e.g. "Reconnecting…". */
@Composable
fun StateBanner(tone: Tone, icon: ImageVector?, title: String, modifier: Modifier = Modifier, action: Pair<String, () -> Unit>? = null) {
    Surface(
        shape = RoundedCornerShape(28.dp),
        color = MaterialTheme.colorScheme.secondaryContainer,
        contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
        modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        Row(Modifier.padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            StateOrb(tone, icon, OrbSize.Inline)
            Spacer(Modifier.width(12.dp))
            Text(title, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            action?.let { (label, onClick) -> TextButton(onClick, shapes = ButtonDefaults.shapes()) { Text(label) } }
        }
    }
}

/** Status rows and headers: a chip-size orb and a short label. */
@Composable
fun StateChip(tone: Tone, icon: ImageVector?, label: String, modifier: Modifier = Modifier, orbSize: Dp = OrbSize.Chip) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        StateOrb(tone, icon, orbSize)
        Spacer(Modifier.width(8.dp))
        Text(label, style = MaterialTheme.typography.labelLarge)
    }
}

