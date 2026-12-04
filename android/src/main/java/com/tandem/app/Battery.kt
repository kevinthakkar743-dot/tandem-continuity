package com.tandem.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.ExperimentalTextApi
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Bold, condensed Google Sans Flex for the digits inside the battery. */
@OptIn(ExperimentalTextApi::class)
private val BatteryDigits = FontFamily(
    Font(
        R.font.google_sans_flex,
        FontWeight.Bold,
        variationSettings = FontVariation.Settings(FontVariation.weight(760), FontVariation.width(78f)),
    ),
)

/**
 * The Android 16/17 status-bar battery, drawn in Compose: a rounded body with a terminal
 * nub, the level as the body's fill over a lighter grey, and the percentage inside in bold
 * condensed digits (inverted where the fill is behind them). Charging is a green fill with a
 * bolt just past the terminal; 20 % or less and not charging is red.
 *
 * [vertical] stands it upright with the terminal on top. Default size is a status icon,
 * 22×40 dp upright (40×22 lying down), plus room for the bolt while charging.
 */
@Composable
fun AndroidBattery(level: Int, charging: Boolean, vertical: Boolean, modifier: Modifier = Modifier, thickness: Dp = 22.dp) {
    val scheme = MaterialTheme.colorScheme
    val dark = scheme.surface.luminance() < 0.5f
    val pct = level.coerceIn(0, 100)
    val green = if (dark) Color(0xFF6DD58C) else Color(0xFF1E8E3E)
    val red = if (dark) Color(0xFFF28B82) else Color(0xFFD93025)
    val fill = when {
        charging -> green
        pct <= 20 -> red
        else -> scheme.onSurface
    }
    val empty = scheme.onSurface.copy(alpha = 0.22f)
    val textOnEmpty = scheme.onSurface
    val textOnFill = if (charging || pct <= 20) Color.White else scheme.surface
    val measurer = rememberTextMeasurer()
    val length = thickness * 40f / 22f
    val bolt = if (charging) thickness * 0.5f else 0.dp
    val sized = if (vertical) Modifier.size(thickness, length + bolt) else Modifier.size(length + bolt, thickness)

    Canvas(
        sized.then(modifier).semantics { contentDescription = "Battery $pct percent${if (charging) ", charging" else ""}" },
    ) {
        val boltPx = bolt.toPx()
        val nubLen = 2.5.dp.toPx()
        val short = thickness.toPx()
        val nubWide = short * 0.42f
        // Body rectangle along the main axis.
        val body = if (vertical) {
            RoundRect(0f, boltPx + nubLen, short, size.height, CornerRadius(short * 0.24f))
        } else {
            RoundRect(0f, 0f, size.width - boltPx - nubLen, short, CornerRadius(short * 0.24f))
        }
        val nubTl = if (vertical) Offset((short - nubWide) / 2, boltPx) else Offset(body.right, (short - nubWide) / 2)
        val nubSize = if (vertical) Size(nubWide, nubLen + 1f) else Size(nubLen + 1f, nubWide)
        drawRoundRect(if (pct == 100) fill else empty, nubTl, nubSize, CornerRadius(1.dp.toPx()))

        val bodyPath = Path().apply { addRoundRect(body) }
        // Where the fill ends: from the bottom when upright, from the left lying down.
        val fillEdge = if (vertical) body.bottom - body.height * pct / 100f else body.left + body.width * pct / 100f
        clipPath(bodyPath) {
            drawRect(empty, Offset(body.left, body.top), Size(body.width, body.height))
            if (vertical) {
                drawRect(fill, Offset(body.left, fillEdge), Size(body.width, body.bottom - fillEdge))
            } else {
                drawRect(fill, Offset(body.left, body.top), Size(fillEdge - body.left, body.height))
            }
        }

        // Digits, sized to the body and drawn twice so they read over both the fill and the grey.
        val label = "$pct"
        var fontPx = short * 0.56f
        var layout = measurer.measure(label, TextStyle(fontFamily = BatteryDigits, fontSize = (fontPx / density / fontScale).sp))
        val maxW = (if (vertical) body.width else body.width) * 0.86f
        if (layout.size.width > maxW) {
            fontPx *= maxW / layout.size.width
            layout = measurer.measure(label, TextStyle(fontFamily = BatteryDigits, fontSize = (fontPx / density / fontScale).sp))
        }
        val textTl = Offset(
            body.left + (body.width - layout.size.width) / 2,
            body.top + (body.height - layout.size.height) / 2,
        )
        if (vertical) {
            clipRect(body.left, body.top, body.right, fillEdge) { drawText(layout, textOnEmpty, textTl) }
            clipRect(body.left, fillEdge, body.right, body.bottom) { drawText(layout, textOnFill, textTl) }
        } else {
            clipRect(fillEdge, body.top, body.right, body.bottom) { drawText(layout, textOnEmpty, textTl) }
            clipRect(body.left, body.top, fillEdge, body.bottom) { drawText(layout, textOnFill, textTl) }
        }

        if (charging) {
            val box = if (vertical) {
                Size(short * 0.42f, boltPx * 0.9f) to Offset((short - short * 0.42f) / 2, 0f)
            } else {
                Size(boltPx * 0.9f, short * 0.62f) to Offset(size.width - boltPx * 0.9f, short * 0.19f)
            }
            drawBolt(box.second, box.first, green)
        }
    }
}

private fun DrawScope.drawBolt(at: Offset, size: Size, color: Color) {
    val p = Path().apply {
        fun pt(x: Float, y: Float) = Offset(at.x + size.width * x, at.y + size.height * y)
        pt(0.62f, 0f).let { moveTo(it.x, it.y) }
        pt(0.08f, 0.58f).let { lineTo(it.x, it.y) }
        pt(0.46f, 0.58f).let { lineTo(it.x, it.y) }
        pt(0.34f, 1f).let { lineTo(it.x, it.y) }
        pt(0.92f, 0.4f).let { lineTo(it.x, it.y) }
        pt(0.54f, 0.4f).let { lineTo(it.x, it.y) }
        close()
    }
    drawPath(p, color)
}
