@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)

package com.tandem.app

import android.Manifest
import android.content.ComponentName
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.BatteryChargingFull
import androidx.compose.material.icons.rounded.Bluetooth
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.DeveloperMode
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.DoNotDisturbOn
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.material.icons.rounded.Layers
import androidx.compose.material.icons.rounded.LinkOff
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.NotificationsActive
import androidx.compose.material.icons.rounded.Photo
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Security
import androidx.compose.material.icons.rounded.TextFields
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material.icons.rounded.WifiTethering
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LargeFlexibleTopAppBar
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal enum class SettingsPage(val title: String) {
    Root("Settings"),
    Devices("Connected devices"),
    Notifications("Notifications"),
    Permissions("Permissions"),
    Connection("Connection & extras"),
    About("About Tandem"),
}

/**
 * Android Settings-style hierarchical settings: clean top-level categories (Connected devices,
 * Permissions, Connection & extras, About) with dedicated sub-pages and back navigation.
 */
@Composable
internal fun SettingsScreen(
    state: Link.State,
    devices: List<Pairing>,
    active: Pairing?,
    setup: SetupStatus,
    jumpTo: SettingsPage?,
    onJumpHandled: () -> Unit,
    actions: Actions,
    onChanged: () -> Unit,
) {
    var page by rememberSaveable { mutableStateOf(SettingsPage.Root) }
    LaunchedEffect(jumpTo) {
        if (jumpTo != null) {
            page = jumpTo
            onJumpHandled()
        }
    }
    BackHandler(enabled = page != SettingsPage.Root) { page = SettingsPage.Root }

    val motion = MaterialTheme.motionScheme
    AnimatedContent(
        targetState = page,
        transitionSpec = {
            val forward = targetState != SettingsPage.Root
            val enter = slideInHorizontally(motion.defaultSpatialSpec()) { if (forward) it / 4 else -it / 4 } +
                fadeIn(motion.defaultEffectsSpec())
            val exit = slideOutHorizontally(motion.fastSpatialSpec()) { if (forward) -it / 5 else it / 5 } +
                fadeOut(motion.fastEffectsSpec())
            enter togetherWith exit
        },
        label = "settings-page",
    ) { current ->
        when (current) {
            SettingsPage.Root -> SettingsRootPage(
                state = state,
                devices = devices,
                active = active,
                setup = setup,
                onOpen = { page = it },
            )
            SettingsPage.Devices -> DevicesSettingsPage(
                state = state,
                devices = devices,
                active = active,
                actions = actions,
                onChanged = onChanged,
                onBack = { page = SettingsPage.Root },
            )
            SettingsPage.Notifications -> NotificationsSettingsPage(
                setup = setup,
                onBack = { page = SettingsPage.Root },
            )
            SettingsPage.Permissions -> PermissionsSettingsPage(
                setup = setup,
                actions = actions,
                onAsked = onChanged,
                onBack = { page = SettingsPage.Root },
            )
            SettingsPage.Connection -> ConnectionSettingsPage(
                setup = setup,
                actions = actions,
                onBack = { page = SettingsPage.Root },
            )
            SettingsPage.About -> AboutSettingsPage(
                onBack = { page = SettingsPage.Root },
            )
        }
    }
}

@Composable
private fun SettingsScaffold(
    title: String,
    onBack: (() -> Unit)?,
    content: @Composable (PaddingValues) -> Unit,
) {
    val scrollBehavior = TopAppBarDefaults.exitUntilCollapsedScrollBehavior()
    Scaffold(
        modifier = Modifier.fillMaxSize().nestedScroll(scrollBehavior.nestedScrollConnection),
        topBar = {
            LargeFlexibleTopAppBar(
                title = { Text(title) },
                navigationIcon = {
                    if (onBack != null) {
                        IconButton(onClick = onBack) {
                            Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Back")
                        }
                    }
                },
                scrollBehavior = scrollBehavior,
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
            )
        },
        containerColor = MaterialTheme.colorScheme.surfaceContainer,
        contentWindowInsets = WindowInsets(0),
        content = content,
    )
}

private val chevron: @Composable () -> Unit = {
    Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun SettingsRootPage(
    state: Link.State,
    devices: List<Pairing>,
    active: Pairing?,
    setup: SetupStatus,
    onOpen: (SettingsPage) -> Unit,
) {
    val devicesSummary = when {
        devices.isEmpty() -> "No devices paired"
        devices.size == 1 -> {
            val status = when (state) {
                Link.State.Connected -> "Connected"
                Link.State.Looking -> "Looking…"
                Link.State.Unpaired -> "Not connected"
            }
            "${active?.name ?: devices.first().name} · $status"
        }
        else -> {
            val status = if (state == Link.State.Connected) "Connected to ${active?.name}" else "${devices.size} paired devices"
            "$status · ${devices.size} total"
        }
    }

    val activity = LocalActivity.current as ComponentActivity
    val notifEnabled = NotifPrefs.isEnabled(activity)
    val mutedCount = NotifPrefs.mutedPackages(activity).size
    val notifSummary = when {
        !notifEnabled -> "Off"
        mutedCount == 0 -> "On · All apps"
        mutedCount == 1 -> "On · 1 app muted"
        else -> "On · $mutedCount apps muted"
    }

    val permSummary = if (setup.missing == 0) {
        "${setup.grantedCount} of ${setup.totalCount} granted"
    } else {
        "${setup.missing} need attention · ${setup.grantedCount} of ${setup.totalCount} allowed"
    }

    val connSummary = buildString {
        append(if (setup.adbOn || setup.secure) "Wireless debugging on" else "Wireless debugging off")
        append(" · Bluetooth backup")
    }

    SettingsScaffold(title = "Settings", onBack = null) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = 24.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item(key = "main") {
                Group(
                    "Continuity",
                    listOf(
                        Item(
                            icon = Icons.Rounded.Devices,
                            shape = MaterialShapes.Cookie12Sided,
                            title = "Connected devices",
                            subtitle = devicesSummary,
                            trailing = chevron,
                        ) { onOpen(SettingsPage.Devices) },
                        Item(
                            icon = Icons.Rounded.Notifications,
                            shape = MaterialShapes.Cookie4Sided,
                            title = "Notifications",
                            subtitle = notifSummary,
                            trailing = chevron,
                        ) { onOpen(SettingsPage.Notifications) },
                        Item(
                            icon = Icons.Rounded.Security,
                            shape = MaterialShapes.Cookie9Sided,
                            title = "Permissions",
                            subtitle = permSummary,
                            done = if (setup.missing > 0) false else null,
                            trailing = chevron,
                        ) { onOpen(SettingsPage.Permissions) },
                        Item(
                            icon = Icons.Rounded.Tune,
                            shape = MaterialShapes.SoftBurst,
                            title = "Connection & extras",
                            subtitle = connSummary,
                            trailing = chevron,
                        ) { onOpen(SettingsPage.Connection) },
                    ),
                )
            }
            item(key = "about") {
                Group(
                    "System",
                    listOf(
                        Item(
                            icon = Icons.Rounded.Info,
                            shape = MaterialShapes.Circle,
                            title = "About Tandem",
                            subtitle = "Version ${BuildInfo.VERSION} · Tandem Link",
                            trailing = chevron,
                        ) { onOpen(SettingsPage.About) },
                    ),
                )
            }
        }
    }
}

@Composable
private fun DevicesSettingsPage(
    state: Link.State,
    devices: List<Pairing>,
    active: Pairing?,
    actions: Actions,
    onChanged: () -> Unit,
    onBack: () -> Unit,
) {
    val activity = LocalActivity.current as ComponentActivity
    SettingsScaffold(title = SettingsPage.Devices.title, onBack = onBack) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = 24.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            if (devices.isNotEmpty()) {
                item(key = "paired") {
                    Group(
                        "Paired devices",
                        devices.map { d ->
                            val isActive = d.id == active?.id
                            val sub = when {
                                isActive && state == Link.State.Connected -> "Active · Connected"
                                isActive && state == Link.State.Looking -> "Active · Looking…"
                                else -> "Tap to switch · ${d.host}"
                            }
                            Item(
                                icon = Icons.Rounded.LaptopMac,
                                shape = MaterialShapes.Cookie12Sided,
                                title = d.name,
                                subtitle = sub,
                                trailing = {
                                    if (isActive) {
                                        Icon(Icons.Rounded.Check, "Active", tint = MaterialTheme.colorScheme.primary)
                                    }
                                },
                            ) {
                                if (!isActive) {
                                    Pairing.setActive(activity, d.id)
                                    Link.reconnect()
                                    onChanged()
                                    actions.say("Switched to ${d.name}")
                                }
                            }
                        },
                    )
                }
            }
            item(key = "actions") {
                Group(
                    "Manage",
                    listOfNotNull(
                        Item(
                            icon = Icons.Rounded.QrCodeScanner,
                            shape = MaterialShapes.Cookie9Sided,
                            title = if (devices.isEmpty()) "Pair with your Mac" else "Pair another device",
                            subtitle = "Scan the QR code shown in Tandem on your Mac",
                            trailing = chevron,
                            onClick = actions.scan,
                        ),
                        active?.let { cur ->
                            Item(
                                icon = Icons.Rounded.LinkOff,
                                shape = MaterialShapes.Cookie6Sided,
                                title = "Forget ${cur.name}",
                                subtitle = "Removes its pairing key from this phone",
                            ) {
                                Pairing.forget(activity, cur.id)
                                Link.reconnect()
                                onChanged()
                            }
                        },
                    ),
                )
            }
        }
    }
}

@Composable
private fun PermissionsSettingsPage(
    setup: SetupStatus,
    actions: Actions,
    onAsked: () -> Unit,
    onBack: () -> Unit,
) {
    val activity = LocalActivity.current as ComponentActivity
    fun open(intent: Intent) = runCatching { activity.startActivity(intent) }
    val appDetails = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${activity.packageName}"))

    fun request(permission: String) {
        if (activity.shouldShowRequestPermissionRationale(permission) ||
            activity.getSharedPreferences("tandem", 0).getBoolean("asked_$permission", false).not()
        ) {
            activity.getSharedPreferences("tandem", 0).edit().putBoolean("asked_$permission", true).apply()
            actions.request(arrayOf(permission))
            onAsked()
        } else {
            open(appDetails)
        }
    }

    SettingsScaffold(title = SettingsPage.Permissions.title, onBack = onBack) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = 24.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item(key = "required") {
                Group(
                    "Core",
                    listOfNotNull(
                        Item(
                            Icons.Rounded.Notifications, MaterialShapes.Cookie4Sided, "Notification access",
                            if (setup.notifAccess) "Allowed · notifications & security codes sync to Mac" else "Needed to mirror notifications & security codes",
                            done = setup.notifAccess,
                        ) {
                            open(
                                Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS).putExtra(
                                    Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                                    ComponentName(activity, NotificationListener::class.java).flattenToString(),
                                ),
                            )
                        },
                        if (Build.VERSION.SDK_INT >= 33) {
                            Item(
                                Icons.Rounded.NotificationsActive, MaterialShapes.Pill, "Notifications",
                                "Needed for connection status, approvals, and transfers",
                                done = setup.postNotifications,
                            ) { request(Manifest.permission.POST_NOTIFICATIONS) }
                        } else {
                            null
                        },
                        if (Build.VERSION.SDK_INT >= 37) {
                            Item(
                                Icons.Rounded.Wifi, MaterialShapes.Clover8Leaf, "Local network",
                                "Needed to reach your Mac on Wi‑Fi",
                                done = setup.localNetwork,
                            ) { request(LOCAL_NETWORK) }
                        } else {
                            null
                        },
                        Item(
                            Icons.Rounded.BatteryChargingFull, MaterialShapes.Sunny, "Battery",
                            if (setup.unrestricted) "Unrestricted" else "Needed to stay connected in the background",
                            done = setup.unrestricted,
                        ) { actions.askBattery() },
                    ),
                )
            }
            item(key = "features") {
                Group(
                    "Features & optional",
                    listOf(
                        Item(
                            Icons.Rounded.Photo, MaterialShapes.Clover4Leaf, "Photos",
                            "Shows your latest photo on your Mac",
                            done = setup.photos,
                        ) { request(Photos.permission) },
                        Item(
                            Icons.Rounded.FolderOpen, MaterialShapes.Cookie4Sided, "All files access",
                            "Lets your Mac browse this phone's files",
                            done = setup.allFiles,
                        ) {
                            open(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:${activity.packageName}")))
                        },
                        Item(
                            Icons.Rounded.Bluetooth, MaterialShapes.Cookie12Sided, "Bluetooth backup",
                            when {
                                setup.bleBasic && setup.bleBackground -> "Stays connected across different Wi‑Fi networks"
                                setup.bleBasic -> "Needs location set to Allow all the time"
                                else -> "Needs Nearby devices and location"
                            },
                            done = setup.bleBasic && setup.bleBackground,
                        ) {
                            when {
                                !setup.bleBasic -> { actions.request(Ble.permissions + Manifest.permission.ACCESS_COARSE_LOCATION); onAsked() }
                                !setup.bleBackground -> { actions.request(arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION)); onAsked() }
                                else -> open(appDetails)
                            }
                        },
                        Item(
                            Icons.Rounded.Layers, MaterialShapes.Gem, "Display over other apps",
                            "Lets your Mac open links & Continuity Camera immediately",
                            done = setup.overlay,
                        ) {
                            open(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${activity.packageName}")))
                        },
                        Item(
                            Icons.Rounded.DoNotDisturbOn, MaterialShapes.Flower, "Do Not Disturb access",
                            "Lets your Mac change ringer and Do Not Disturb",
                            done = setup.dndAccess,
                        ) { open(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS)) },
                    ),
                )
            }
        }
    }
}

@Composable
private fun ConnectionSettingsPage(
    setup: SetupStatus,
    actions: Actions,
    onBack: () -> Unit,
) {
    val activity = LocalActivity.current as ComponentActivity
    var keepOn by remember { mutableStateOf(AdbWifi.keepOn(activity)) }
    fun open(intent: Intent) = runCatching { activity.startActivity(intent) }

    SettingsScaffold(title = SettingsPage.Connection.title, onBack = onBack) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = 24.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item(key = "adb") {
                Group(
                    "Wireless debugging",
                    listOf(
                        Item(
                            Icons.Rounded.DeveloperMode, MaterialShapes.SoftBurst, "Wireless debugging",
                            when {
                                setup.secure -> "On · kept enabled after restarts"
                                setup.adbOn -> "On · enables no-tap mirroring, lock & screenshots"
                                else -> "Off · optional extra for no-tap mirroring & helper"
                            },
                            done = setup.adbOn && !setup.secure,
                            trailing = if (setup.secure) {
                                { Switch(checked = keepOn, onCheckedChange = { keepOn = it; AdbWifi.setKeepOn(activity, it) }) }
                            } else {
                                null
                            },
                        ) { open(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)) },
                    ),
                )
            }
            item(key = "network") {
                Group(
                    "Network",
                    listOf(
                        Item(
                            Icons.Rounded.WifiTethering, MaterialShapes.Cookie7Sided, "Hotspot & tethering",
                            "Open Android hotspot settings",
                            trailing = chevron,
                        ) { actions.open(Intent("android.settings.TETHER_SETTINGS"), Intent(Settings.ACTION_WIRELESS_SETTINGS)) },
                    ),
                )
            }
        }
    }
}

@Composable
private fun AboutSettingsPage(onBack: () -> Unit) {
    val activity = LocalActivity.current as ComponentActivity
    val appDetails = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${activity.packageName}"))
    SettingsScaffold(title = SettingsPage.About.title, onBack = onBack) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = 24.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item(key = "info") {
                Group(
                    "App",
                    listOf(
                        Item(Icons.Rounded.Info, MaterialShapes.Circle, "Tandem ${BuildInfo.VERSION}", "Open Android app info", trailing = chevron) {
                            runCatching { activity.startActivity(appDetails) }
                        },
                        Item(Icons.Rounded.TextFields, MaterialShapes.Square, "Google Sans Flex", "SIL Open Font License 1.1") {},
                    ),
                )
            }
        }
    }
}

private data class InstalledApp(val pkg: String, val label: String, val icon: ImageBitmap?)

@Composable
private fun NotificationsSettingsPage(
    setup: SetupStatus,
    onBack: () -> Unit,
) {
    val activity = LocalActivity.current as ComponentActivity
    val scheme = MaterialTheme.colorScheme
    var masterOn by remember { mutableStateOf(NotifPrefs.isEnabled(activity)) }
    var muted by remember { mutableStateOf(NotifPrefs.mutedPackages(activity)) }
    var query by rememberSaveable { mutableStateOf("") }
    var apps by remember { mutableStateOf<List<InstalledApp>?>(null) }

    LaunchedEffect(Unit) {
        apps = withContext(Dispatchers.IO) {
            val pm = activity.packageManager
            val launcher = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            val resolved = pm.queryIntentActivities(launcher, 0)
            val seen = HashSet<String>()
            resolved.mapNotNull { ri ->
                val pkg = ri.activityInfo.packageName
                if (pkg == activity.packageName || !seen.add(pkg)) return@mapNotNull null
                val label = runCatching { ri.loadLabel(pm).toString() }.getOrDefault(pkg)
                val bmp = runCatching {
                    val d = ri.loadIcon(pm)
                    val sz = 96
                    val b = Bitmap.createBitmap(sz, sz, Bitmap.Config.ARGB_8888)
                    val canvas = Canvas(b)
                    d.setBounds(0, 0, sz, sz)
                    d.draw(canvas)
                    b.asImageBitmap()
                }.getOrNull()
                InstalledApp(pkg, label, bmp)
            }.sortedBy { it.label.lowercase() }
        }
    }

    val filtered = remember(apps, query) {
        val list = apps ?: return@remember emptyList()
        val q = query.trim().lowercase()
        if (q.isEmpty()) list else list.filter { it.label.lowercase().contains(q) || it.pkg.lowercase().contains(q) }
    }

    SettingsScaffold(title = SettingsPage.Notifications.title, onBack = onBack) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = 28.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item(key = "master") {
                Group(
                    "Mirroring",
                    listOfNotNull(
                        Item(
                            icon = Icons.Rounded.Notifications,
                            shape = MaterialShapes.Cookie4Sided,
                            title = "Mirror notifications to Mac",
                            subtitle = if (masterOn) "Notifications and security codes sync to your Mac" else "Paused for all apps",
                            trailing = {
                                Switch(
                                    checked = masterOn,
                                    onCheckedChange = {
                                        masterOn = it
                                        NotifPrefs.setEnabled(activity, it)
                                    },
                                )
                            },
                        ) {
                            masterOn = !masterOn
                            NotifPrefs.setEnabled(activity, masterOn)
                        },
                        if (!setup.notifAccess) {
                            Item(
                                icon = Icons.Rounded.NotificationsActive,
                                shape = MaterialShapes.Pill,
                                title = "Allow notification access",
                                subtitle = "Required by Android before Tandem can read notifications",
                                done = false,
                                trailing = chevron,
                            ) {
                                runCatching {
                                    activity.startActivity(
                                        Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS).putExtra(
                                            Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                                            ComponentName(activity, NotificationListener::class.java).flattenToString(),
                                        ),
                                    )
                                }
                            }
                        } else {
                            null
                        },
                    ),
                )
            }

            item(key = "search") {
                Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 20.dp, bottom = 10.dp)) {
                    Text(
                        "App notifications",
                        style = MaterialTheme.typography.titleSmallEmphasized,
                        color = scheme.primary,
                        modifier = Modifier.padding(start = 16.dp, bottom = 10.dp),
                    )
                    OutlinedTextField(
                        value = query,
                        onValueChange = { query = it },
                        placeholder = { Text("Search apps") },
                        leadingIcon = { Icon(Icons.Rounded.Search, null) },
                        singleLine = true,
                        shape = RoundedCornerShape(28.dp),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }

            if (apps == null) {
                item(key = "loading") {
                    Box(Modifier.fillMaxWidth().padding(vertical = 32.dp), contentAlignment = Alignment.Center) {
                        LoadingIndicator(Modifier.size(44.dp))
                    }
                }
            } else {
                itemsIndexed(filtered, key = { _, a -> a.pkg }) { i, app ->
                    val enabled = app.pkg !in muted
                    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = ListItemDefaults.SegmentedGap / 2)) {
                        SegmentedListItem(
                            onClick = {
                                if (!masterOn) return@SegmentedListItem
                                val next = !enabled
                                NotifPrefs.setAppEnabled(activity, app.pkg, next)
                                muted = NotifPrefs.mutedPackages(activity)
                            },
                            enabled = masterOn,
                            shapes = ListItemDefaults.segmentedShapes(index = i, count = filtered.size),
                            colors = ListItemDefaults.segmentedColors(containerColor = scheme.surfaceBright),
                            leadingContent = {
                                if (app.icon != null) {
                                    Image(
                                        bitmap = app.icon,
                                        contentDescription = null,
                                        modifier = Modifier.size(38.dp).clip(RoundedCornerShape(10.dp)),
                                    )
                                } else {
                                    Icon(Icons.Rounded.Notifications, null, Modifier.size(28.dp))
                                }
                            },
                            supportingContent = {
                                Text(if (!masterOn) "Paused" else if (enabled) "Allowed" else "Muted")
                            },
                            trailingContent = {
                                Switch(
                                    checked = masterOn && enabled,
                                    enabled = masterOn,
                                    onCheckedChange = { on ->
                                        NotifPrefs.setAppEnabled(activity, app.pkg, on)
                                        muted = NotifPrefs.mutedPackages(activity)
                                    },
                                )
                            },
                        ) {
                            Text(app.label)
                        }
                    }
                }
            }
        }
    }
}
