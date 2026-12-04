@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)

package com.tandem.app

import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.LaptopMac
import android.content.Intent
import android.os.SystemClock
import android.provider.Settings
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.Bedtime
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.BrightnessMedium
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.SettingsEthernet
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material.icons.rounded.WifiOff
import androidx.compose.material.icons.rounded.WifiTethering
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconToggleButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.SliderState
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.toShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import com.tandem.shared.Msg
import kotlinx.coroutines.delay
import kotlin.math.roundToInt

/**
 * "Your Mac" on the Mac tab, from `mac_state`: what it is, its battery and network,
 * brightness and volume, Lock and Sleep display, and Instant Hotspot.
 */
@Composable
internal fun MacPanel(mac: Msg.MacState) {
    val scheme = MaterialTheme.colorScheme
    val activity = LocalActivity.current!!
    val rows = buildList {
        if (mac.brightness != null) add("brightness")
        add("volume")
        add("hotspot")
    }
    @Composable fun shape(key: String) = ListItemDefaults.segmentedShapes(rows.indexOf(key), rows.size)
    fun cmd(cmd: String, value: Int? = null, on: Boolean? = null) = Link.send(Msg.MacCmd(cmd, value, on))

    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 20.dp)) {
        Text(
            "Controls",
            style = MaterialTheme.typography.titleSmallEmphasized,
            color = scheme.primary,
            modifier = Modifier.padding(start = 16.dp, bottom = 10.dp),
        )
        Column(verticalArrangement = Arrangement.spacedBy(ListItemDefaults.SegmentedGap)) {
            mac.brightness?.let { brightness ->
                SliderRow(shape("brightness").shape, Icons.Rounded.BrightnessMedium, "Brightness", brightness) { cmd("brightness", value = it) }
            }

            var muted by remember(mac.muted) { mutableStateOf(mac.muted) }
            SliderRow(
                shape("volume").shape,
                if (muted) Icons.AutoMirrored.Rounded.VolumeOff else Icons.AutoMirrored.Rounded.VolumeUp,
                "Volume",
                mac.volume,
                leading = {
                    FilledTonalIconToggleButton(
                        checked = muted,
                        onCheckedChange = {
                            muted = it
                            cmd("mute", on = it)
                        },
                        shapes = IconButtonDefaults.toggleableShapes(),
                    ) {
                        Icon(if (muted) Icons.AutoMirrored.Rounded.VolumeOff else Icons.AutoMirrored.Rounded.VolumeUp, if (muted) "Unmute" else "Mute")
                    }
                },
            ) { cmd("volume", value = it) }

            // What the Mac reports, with the tap shown at once until the Mac catches up.
            val reported = mac.hotspotState.takeIf { it != "off" } ?: if (mac.onHotspot) "on" else "off"
            var asked by remember { mutableStateOf<Boolean?>(null) }
            LaunchedEffect(reported) {
                if (reported == "on" || reported == "joining" || reported == "leaving") asked = null
                if (reported == "off" && asked == false) asked = null
            }
            // Give up on an unanswered tap after a while.
            LaunchedEffect(asked) {
                if (asked != null) {
                    kotlinx.coroutines.delay(45_000)
                    asked = null
                }
            }
            val phase = when {
                asked == true && reported == "off" -> "joining"
                asked == false && reported == "on" -> "leaving"
                else -> reported
            }
            val hotspot = phase == "on" || phase == "joining"
            fun toggle(on: Boolean) {
                if (phase == "joining" || phase == "leaving") return
                asked = on
                cmd("hotspot", on = on)
            }
            SegmentedListItem(
                onClick = {
                    if (mac.hotspotAvailable) toggle(!hotspot) else openHotspotSettings(activity)
                },
                shapes = shape("hotspot"),
                colors = ListItemDefaults.segmentedColors(containerColor = scheme.surfaceBright),
                leadingContent = {
                    Box(
                        Modifier.size(40.dp).clip(androidx.compose.foundation.shape.CircleShape)
                            .background(if (phase == "on") scheme.primaryContainer else scheme.secondaryContainer),
                        contentAlignment = Alignment.Center,
                    ) {
                        if (phase == "joining" || phase == "leaving") {
                            androidx.compose.material3.CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.5.dp, color = scheme.onSecondaryContainer)
                        } else {
                            Icon(Icons.Rounded.WifiTethering, null, Modifier.size(22.dp), tint = if (phase == "on") scheme.onPrimaryContainer else scheme.onSecondaryContainer)
                        }
                    }
                },
                supportingContent = {
                    Text(
                        when {
                            !mac.hotspotAvailable -> "Needs Wireless debugging. You can also turn on the hotspot here and join it from ${mac.name}."
                            phase == "joining" -> "Connecting ${mac.name}…"
                            phase == "leaving" -> "Turning off…"
                            phase == "on" -> "${mac.name} is using this phone's internet"
                            Controls.hotspotOn -> "Hotspot is on. Turn this on to connect ${mac.name}"
                            else -> "Use this phone's internet on ${mac.name}"
                        },
                    )
                },
                trailingContent = {
                    if (mac.hotspotAvailable) {
                        Switch(checked = hotspot, enabled = phase == "on" || phase == "off", onCheckedChange = { toggle(it) })
                    } else {
                        FilledTonalButton({ openHotspotSettings(activity) }, shapes = ButtonDefaults.shapes()) { Text("Open") }
                    }
                },
            ) { Text("Instant Hotspot") }
        }
    }
}

private fun openHotspotSettings(activity: android.app.Activity) {
    runCatching { activity.startActivity(Intent("android.settings.TETHER_SETTINGS")) }
        .onFailure { runCatching { activity.startActivity(Intent(Settings.ACTION_WIRELESS_SETTINGS)) } }
}

/**
 * An Expressive slider (thick rounded track, bar handle) for a 0-100 Mac setting. Sends
 * at most ~10 times a second while dragging and once more on release; values from the
 * Mac don't yank the handle while the user is on it or just let go.
 */
@Composable
private fun SliderRow(
    shape: androidx.compose.ui.graphics.Shape,
    icon: ImageVector,
    label: String,
    value: Int,
    leading: (@Composable () -> Unit)? = null,
    onSend: (Int) -> Unit,
) {
    val scheme = MaterialTheme.colorScheme
    val state = remember { SliderState(value / 100f) }
    val interaction = remember { MutableInteractionSource() }
    val dragged by interaction.collectIsDraggedAsState()
    val pressed by interaction.collectIsPressedAsState()
    var touchedAt by remember { mutableLongStateOf(0L) }
    var pending by remember { mutableStateOf<Int?>(null) }

    LaunchedEffect(value) {
        if (!dragged && !pressed && SystemClock.uptimeMillis() - touchedAt > 2500) state.value = value / 100f
    }
    LaunchedEffect(Unit) {
        while (true) {
            delay(100)
            pending?.let {
                onSend(it)
                pending = null
            }
        }
    }

    Surface(shape = shape, color = scheme.surfaceBright, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            if (leading != null) {
                leading()
            } else {
                IconContainer(icon)
            }
            Spacer(Modifier.width(8.dp))
            Column(Modifier.weight(1f)) {
                Text(label, style = MaterialTheme.typography.labelLarge, color = scheme.onSurfaceVariant)
                Slider(
                    state = state,
                    onValueChange = {
                        state.value = it
                        touchedAt = SystemClock.uptimeMillis()
                        pending = (it * 100).roundToInt()
                    },
                    onValueChangeFinished = {
                        touchedAt = SystemClock.uptimeMillis()
                        pending = null
                        onSend((state.value * 100).roundToInt())
                    },
                    interactionSource = interaction,
                    thumb = {
                        SliderDefaults.Thumb(interactionSource = interaction, thumbSize = DpSize(4.dp, 44.dp))
                    },
                    track = {
                        SliderDefaults.Track(
                            sliderState = it,
                            trackCornerSize = 12.dp,
                            modifier = Modifier.height(32.dp),
                            drawStopIndicator = null,
                        )
                    },
                )
            }
        }
    }
}

/** The round icon container every row here uses (the same size and colour as Volume's mute button). */
@Composable
private fun IconContainer(icon: ImageVector) {
    Box(
        Modifier.size(48.dp).clip(androidx.compose.foundation.shape.CircleShape)
            .background(MaterialTheme.colorScheme.surfaceContainerHighest),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
