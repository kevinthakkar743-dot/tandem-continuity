package com.tandem.app

import android.graphics.RuntimeShader
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.hypot
import kotlin.math.pow
import kotlin.math.sin

/** The send/receive burst: the charging-style shader ripple on API 33+, the Canvas ripples below. */
@Composable
fun Burst(onBlur: (Float) -> Unit, onEnd: () -> Unit) {
    // If the shader ever fails to compile on a device, fall back instead of crashing.
    val shader = remember { if (Build.VERSION.SDK_INT >= 33) runCatching { RuntimeShader(RIPPLE_AGSL) }.getOrNull() else null }
    if (shader != null && Build.VERSION.SDK_INT >= 33) ChargingRipple(shader, onBlur, onEnd) else Shockwave(onBlur, onEnd)
}

private const val RIPPLE_MS = 1500

/**
 * In the spirit of SystemUI's wired-charging ripple: from the bottom centre (where the
 * top edge, where the card drops in), three wavy wavefronts of twinkling glitter roll outward, each trailing
 * the last. Only glitter and a faint haze; no solid rings.
 * Coloured with the dynamic primary and tertiary.
 */
private const val RIPPLE_AGSL = """
uniform float2 uCenter;
uniform float uRadius;
uniform float uThickness;
uniform float uTime;
uniform float uFade;
uniform float uFillFade;
uniform float uDistort;
uniform float uDensity;
layout(color) uniform half4 uPrimary;
layout(color) uniform half4 uTertiary;

float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += float2(dot(p, p + 45.32));
    return fract(p.x * p.y);
}

// Sparkle noise: about one cell in seven holds a dot that twinkles at its own rate.
float sparkle(float2 frag, float t) {
    float cell = 3.0 * uDensity;
    float2 g = floor(frag / cell);
    float2 f = fract(frag / cell) - 0.5;
    float h = hash21(g);
    float h2 = hash21(g + 17.0);
    float tw = 0.5 + 0.5 * sin(t * (6.0 + 12.0 * h2) + h * 6.2831);
    float on = step(0.72, h);
    float dotShape = 1.0 - smoothstep(0.05, 0.45, length(f));
    return on * dotShape * tw * tw;
}

half4 main(float2 frag) {
    float2 d = frag - uCenter;
    float dist = length(d);
    float ang = atan(d.y, d.x);

    // The wavefront is wavy all the way out: two travelling sine waves bend the radius.
    float wobble = (sin(ang * 9.0 + uTime * 5.0) + 0.6 * sin(ang * 17.0 - uTime * 7.0)) * uDistort;
    float r = dist + wobble;

    // Three wavy bands of glitter, each trailing the one before it. No solid rings.
    float sp = 0.0;
    float haze = 0.0;
    for (int i = 0; i < 3; i++) {
        float fi = float(i);
        float rad = uRadius - fi * uThickness * 0.9;
        float w = (1.0 - fi * 0.3) * step(0.0, rad);
        float ri = r + sin(ang * (7.0 + fi * 4.0) - uTime * (4.0 + fi)) * uDistort * 0.6 * fi;
        float band = smoothstep(rad - uThickness, rad - uThickness * 0.2, ri) * (1.0 - smoothstep(rad - uThickness * 0.15, rad + uThickness * 0.1, ri));
        // Denser near the leading edge, thinning toward the back.
        float lead = smoothstep(rad - uThickness, rad, ri);
        sp += sparkle(frag + fi * 37.0, uTime + fi) * band * (0.35 + 0.65 * lead) * w;
        haze += band * lead * 0.06 * w * (0.5 + 0.5 * uFillFade);
    }

    float k = clamp(r / max(uRadius, 1.0), 0.0, 1.0);
    float3 col = mix(float3(uPrimary.rgb), float3(uTertiary.rgb), k);
    float3 c = col * haze + mix(col, float3(1.0), 0.6) * sp;
    float alpha = clamp(haze + sp, 0.0, 1.0) * uFade;
    return half4(float4(c * uFade, alpha));
}
"""

@RequiresApi(33)
@Composable
private fun ChargingRipple(shader: RuntimeShader, onBlur: (Float) -> Unit, onEnd: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val brush = remember(shader) { ShaderBrush(shader) }
    var t by remember { mutableFloatStateOf(0f) }
    LaunchedEffect(Unit) {
        val start = withFrameNanos { it }
        while (t < 1f) {
            val now = withFrameNanos { it }
            t = ((now - start) / 1_000_000f / RIPPLE_MS).coerceAtMost(1f)
            onBlur(sin(PI * t).toFloat().pow(0.7f))
        }
        onBlur(0f)
        onEnd()
    }
    Canvas(Modifier.fillMaxSize()) {
        val w = size.width
        val h = size.height
        val maxR = hypot(w / 2, h) * 1.08f
        val eased = 1 - (1 - t).pow(3)
        shader.setFloatUniform("uCenter", w / 2, 0f) // From the top edge, where the card drops in.
        shader.setFloatUniform("uRadius", maxR * eased)
        shader.setFloatUniform("uThickness", (60f + 120f * eased).dp.toPx())
        shader.setFloatUniform("uTime", t * RIPPLE_MS / 1000f)
        shader.setFloatUniform("uFade", 1f - ((t - 0.55f) / 0.45f).coerceIn(0f, 1f).let { it * it * (3 - 2 * it) })
        shader.setFloatUniform("uFillFade", 1f - t)
        shader.setFloatUniform("uDistort", 14.dp.toPx() * (1 - 0.5f * eased))
        shader.setFloatUniform("uDensity", density)
        shader.setColorUniform("uPrimary", scheme.primary.toArgb())
        shader.setColorUniform("uTertiary", scheme.tertiary.toArgb())
        drawRect(brush)
    }
}
