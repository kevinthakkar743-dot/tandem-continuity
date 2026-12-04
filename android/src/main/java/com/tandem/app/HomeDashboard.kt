package com.tandem.app

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Bedtime
import androidx.compose.material.icons.rounded.Bluetooth
import androidx.compose.material.icons.rounded.BluetoothDisabled
import androidx.compose.material.icons.rounded.CastConnected
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Security
import androidx.compose.material.icons.rounded.SignalCellularAlt
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.tandem.shared.Msg

/**
 * The Mac, as the Mac app shows the phone: a card with the Mac (its wallpaper), its name,
 * how it's connected and its battery, then a row of quick actions.
 */
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
internal fun MacHeroCard(onMirror: () -> Unit, onClipboard: () -> Unit, onFiles: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val ctx = LocalContext.current
    val mac by Link.macState.collectAsState()
    val wallpaper by Wallpapers.mac.collectAsState()
    val bt by Link.viaBluetooth.collectAsState()
    val approvals by AgentApprovals.pending.collectAsState()
    val m = mac
    Column {
        approvals.forEach { a ->
            Surface(
                shape = RoundedCornerShape(28.dp),
                color = scheme.tertiaryContainer,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
            ) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        if (a.agent.isNotBlank()) "${a.agent} needs approval" else "Approval needed",
                        style = MaterialTheme.typography.titleMedium,
                        color = scheme.onTertiaryContainer,
                    )
                    if (a.title.isNotBlank()) {
                        Text(a.title, style = MaterialTheme.typography.bodyMedium, color = scheme.onTertiaryContainer)
                    }
                    if (a.detail.isNotBlank() && a.detail != a.title) {
                        Text(
                            a.detail,
                            style = MaterialTheme.typography.bodySmall,
                            color = scheme.onTertiaryContainer.copy(alpha = 0.85f),
                            maxLines = 4,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(
                            onClick = { AgentApprovals.reply(ctx, a.id, approved = true) },
                            shapes = ButtonDefaults.shapes(),
                            modifier = Modifier.weight(1f),
                        ) { Text(a.allowLabel.ifBlank { "Approve" }) }
                        FilledTonalButton(
                            onClick = { AgentApprovals.reply(ctx, a.id, approved = false) },
                            shapes = ButtonDefaults.shapes(),
                            modifier = Modifier.weight(1f),
                        ) { Text(a.denyLabel.ifBlank { "Deny" }) }
                    }
                }
            }
        }
        Surface(
        shape = RoundedCornerShape(32.dp),
        color = scheme.surfaceBright,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        Column(Modifier.padding(18.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                // The lid opens when the card appears, like the Mac waking up.
                val lid = remember { Animatable(0f) }
                LaunchedEffect(Unit) {
                    kotlinx.coroutines.delay(120)
                    lid.animateTo(1f, spring(dampingRatio = 0.62f, stiffness = 140f))
                }
                MacArt(m?.kind ?: "laptop", Modifier.width(108.dp).aspectRatio(1.5f), wallpaper, open = lid.value)
                Spacer(Modifier.width(16.dp))
                Column(Modifier.weight(1f)) {
                    Text(m?.name ?: "Your Mac", style = MaterialTheme.typography.titleLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (bt) {
                        Spacer(Modifier.height(6.dp))
                        Icon(Icons.Rounded.Bluetooth, "Connected over Bluetooth", Modifier.size(18.dp), tint = scheme.onSurfaceVariant)
                    }
                }
                m?.battery?.let {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        AndroidBattery(it, m.charging, vertical = false, thickness = 20.dp)
                        Spacer(Modifier.height(4.dp))
                        Text(if (m.charging) "Charging" else "Battery", style = MaterialTheme.typography.labelSmall, color = scheme.onSurfaceVariant)
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                QuickTile(Icons.Rounded.CastConnected, "Mirror", Modifier.weight(1f), onMirror)
                QuickTile(Icons.Rounded.ContentPaste, "Clipboard", Modifier.weight(1f), onClipboard)
                QuickTile(Icons.Rounded.UploadFile, "Send files", Modifier.weight(1f), onFiles)
                QuickTile(Icons.Rounded.Lock, "Lock", Modifier.weight(1f)) { Link.send(Msg.MacCmd("lock", null, null)) }
                QuickTile(Icons.Rounded.Bedtime, "Sleep", Modifier.weight(1f)) { Link.send(Msg.MacCmd("sleep_display", null, null)) }
            }
        }
        }
    }
}

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun QuickTile(icon: ImageVector, label: String, modifier: Modifier, onClick: () -> Unit) {
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        FilledTonalButton(
            onClick,
            shapes = ButtonDefaults.shapes(),
            contentPadding = PaddingValues(0.dp),
            modifier = Modifier.fillMaxWidth().height(52.dp),
        ) { Icon(icon, label, Modifier.size(22.dp)) }
        Spacer(Modifier.height(6.dp))
        Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
    }
}

/** Where the connection stands, row by row, as on the Mac: the link, each device's network, Bluetooth. */
@Composable
internal fun ConnectivityCard() {
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val mac by Link.macState.collectAsState()
    val bt by Link.viaBluetooth.collectAsState()
    val phoneWifi = Ble.currentSsid()
    val bluetoothOn = Ble.enabled(context)
    val macNet = mac?.let { m ->
        when (m.netType) {
            "wifi" -> m.netName ?: "Wi‑Fi"
            "ethernet" -> "Ethernet"
            "hotspot" -> "This phone's hotspot"
            else -> "Not connected"
        }
    } ?: "Unknown"
    Surface(
        shape = RoundedCornerShape(28.dp),
        color = scheme.surfaceBright,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        Column(Modifier.padding(horizontal = 16.dp, vertical = 14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Connectivity", style = MaterialTheme.typography.labelLarge, color = scheme.onSurfaceVariant)
            ConnRow(if (bt) Icons.Rounded.Bluetooth else Icons.Rounded.Security, "Link", if (bt) "Bluetooth" else "Wi‑Fi · encrypted", true)
            ConnRow(Icons.Rounded.LaptopMac, "Mac network", macNet, mac?.netType == "wifi" || mac?.netType == "ethernet")
            ConnRow(
                if (phoneWifi != null) Icons.Rounded.Wifi else Icons.Rounded.SignalCellularAlt, "This phone",
                phoneWifi ?: "Mobile data", phoneWifi != null,
            )
            ConnRow(if (bluetoothOn) Icons.Rounded.Bluetooth else Icons.Rounded.BluetoothDisabled, "Bluetooth", if (bluetoothOn) "On" else "Off", bluetoothOn)
            // A link over Wi-Fi means the two share a network (the Mac may not report its name).
            val same = !bt || (phoneWifi != null && phoneWifi == mac?.netName)
            Text(
                if (same) "Same network: fastest connection" else "Different networks",
                style = MaterialTheme.typography.bodySmall,
                color = if (same) scheme.primary else scheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun ConnRow(icon: ImageVector, title: String, value: String, ok: Boolean) {
    val scheme = MaterialTheme.colorScheme
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.size(40.dp).clip(CircleShape).background(if (ok) scheme.primaryContainer else scheme.surfaceContainerHighest),
            contentAlignment = Alignment.Center,
        ) { Icon(icon, null, Modifier.size(20.dp), tint = if (ok) scheme.onPrimaryContainer else scheme.onSurfaceVariant) }
        Spacer(Modifier.width(12.dp))
        Column {
            Text(title, style = MaterialTheme.typography.labelMedium, color = scheme.onSurfaceVariant)
            Text(value, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

