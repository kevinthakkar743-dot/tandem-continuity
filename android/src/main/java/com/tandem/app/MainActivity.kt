@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)

package com.tandem.app

import androidx.compose.material.icons.rounded.WifiOff
import androidx.compose.ui.platform.LocalContext
import androidx.compose.material.icons.rounded.BluetoothDisabled
import androidx.compose.foundation.layout.statusBarsPadding
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.SystemClock
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.material.icons.rounded.PhoneAndroid
import androidx.compose.material.icons.rounded.PriorityHigh
import androidx.compose.material3.Surface
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.material3.LoadingIndicator
import android.app.Activity
import android.app.NotificationManager
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Devices
import androidx.compose.material.icons.outlined.Mouse
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.SwapVert
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.DoNotDisturbOn
import androidx.compose.material.icons.rounded.Bluetooth
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Layers
import androidx.compose.material.icons.rounded.Mouse
import androidx.compose.material.icons.rounded.NotificationsActive
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.SwapVert
import androidx.compose.material.icons.rounded.TextFields
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ShortNavigationBar
import androidx.compose.material3.ShortNavigationBarItem
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import android.Manifest
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.HapticFeedbackConstants
import androidx.activity.ComponentActivity
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.BatteryChargingFull
import androidx.compose.material.icons.rounded.CastConnected
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.DeveloperMode
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.material.icons.rounded.LinkOff
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.Photo
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ButtonGroup
import androidx.compose.material3.ButtonGroupScope
import androidx.compose.material3.ContainedLoadingIndicator
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.IconButtonDefaults.IconButtonWidthOption
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.PlainTooltip
import androidx.compose.material3.TooltipAnchorPosition
import androidx.compose.material3.TooltipBox
import androidx.compose.material3.TooltipDefaults
import androidx.compose.material3.SheetValue
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.material3.rememberTooltipState
import androidx.compose.material3.Icon
import androidx.compose.material3.LargeFlexibleTopAppBar
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialExpressiveTheme
import androidx.compose.material3.MaterialShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MotionScheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.Typography
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.toShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.ExperimentalTextApi
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationManagerCompat
import androidx.graphics.shapes.RoundedPolygon
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import com.tandem.shared.Msg
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    companion object {
        /** Opens on a tab (from a notification): "transfers". */
        const val EXTRA_TAB = "tab"
        internal val openTransfers = kotlinx.coroutines.flow.MutableStateFlow(false)
    }

    private val resumes = mutableIntStateOf(0)

    /** A `tandem://pair` link opened from outside (e.g. the camera app): asks before pairing. */
    private var deepLink by mutableStateOf<Pairing?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        Link.start(this)
        LinkService.start(this)
        readDeepLink(intent)
        setContent {
            TandemTheme {
                App(resumes.intValue, deepLink, onDeepLinkHandled = { deepLink = null })
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        readDeepLink(intent)
    }

    private fun readDeepLink(intent: Intent?) {
        if (intent?.getStringExtra(EXTRA_TAB) == "transfers") openTransfers.value = true
        val data = intent?.data ?: return
        if (data.scheme == "tandem") deepLink = Pairing.parse(data.toString())
    }

    override fun onResume() {
        super.onResume()
        resumes.intValue++
        ConnectedMoment.foreground = true
        Ble.start(this) // Picks up permissions granted in Settings (or by the Mac over adb).
    }

    override fun onPause() {
        super.onPause()
        ConnectedMoment.foreground = false
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // Android only lets the focused app read the clipboard: send it now if it changed.
        if (hasFocus) Clip.sendCurrent(this, auto = true)
    }
}

private enum class Tab(val label: String, val icon: ImageVector, val selectedIcon: ImageVector) {
    Home("Home", Icons.Outlined.Devices, Icons.Rounded.Devices),
    Trackpad("Trackpad", Icons.Outlined.Mouse, Icons.Rounded.Mouse),
    Transfers("Transfers", Icons.Outlined.SwapVert, Icons.Rounded.SwapVert),
    Settings("Settings", Icons.Outlined.Settings, Icons.Rounded.Settings),
}

/** What's set up on this phone, re-read whenever the app comes back to the front. */
internal class SetupStatus(
    val notifAccess: Boolean,
    val postNotifications: Boolean,
    val localNetwork: Boolean,
    val photos: Boolean,
    val unrestricted: Boolean,
    val overlay: Boolean,
    val dndAccess: Boolean,
    val allFiles: Boolean,
    val bleBasic: Boolean,
    val bleBackground: Boolean,
    val adbOn: Boolean,
    val secure: Boolean,
) {
    /** Things the link needs (photos too: it's a headline feature). Overlay, DND and adb are extras. */
    val missing get() = listOf(notifAccess, postNotifications, localNetwork, photos, unrestricted).count { !it }
    val allPermissions get() = listOf(notifAccess, postNotifications, localNetwork, photos, unrestricted, overlay, dndAccess, allFiles, bleBasic && bleBackground)
    val grantedCount get() = allPermissions.count { it }
    val totalCount get() = allPermissions.size

    companion object {
        fun read(a: Activity) = SetupStatus(
            notifAccess = NotificationManagerCompat.getEnabledListenerPackages(a).contains(a.packageName),
            postNotifications = NotificationManagerCompat.from(a).areNotificationsEnabled(),
            localNetwork = Build.VERSION.SDK_INT < 37 || a.checkSelfPermission(LOCAL_NETWORK) == PackageManager.PERMISSION_GRANTED,
            photos = Photos.granted(a),
            unrestricted = a.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(a.packageName),
            overlay = Overlay.allowed(a),
            dndAccess = a.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted,
            allFiles = Files.granted(),
            bleBasic = Ble.granted(a),
            bleBackground = Ble.backgroundLocation(a),
            adbOn = AdbWifi.isOn(a),
            secure = AdbWifi.canWrite(a),
        )
    }
}

private enum class ScanError { Invalid, Unavailable }

/** Things the screens can ask for; the activity result launchers live in [App]. */
internal class Actions(
    val scan: () -> Unit,
    val pickFiles: () -> Unit,
    val request: (Array<String>) -> Unit,
    val askBattery: () -> Unit,
    val say: (String) -> Unit,
    /** Starts the first intent that resolves. */
    val open: (Intent, Intent?) -> Unit,
)

@Composable
private fun App(refresh: Int, deepLink: Pairing?, onDeepLinkHandled: () -> Unit) {
    val activity = LocalActivity.current as ComponentActivity
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val state by Link.state.collectAsState()
    var pairingRev by remember { mutableIntStateOf(0) }
    val devices = remember(refresh, state, pairingRev) { Pairing.loadAll(activity) }
    val pairing = remember(refresh, state, pairingRev) { Pairing.load(activity) }
    val macName = pairing?.name ?: "your Mac"
    var permissionsAsked by remember { mutableIntStateOf(0) }
    val setup = remember(refresh, state, permissionsAsked) { SetupStatus.read(activity) }

    var tab by rememberSaveable { mutableStateOf(Tab.Home) }
    var settingsJump by remember { mutableStateOf<SettingsPage?>(null) }
    val toTransfers by MainActivity.openTransfers.collectAsState()
    LaunchedEffect(toTransfers) {
        if (toTransfers) {
            tab = Tab.Transfers
            MainActivity.openTransfers.value = false
        }
    }
    var scanError by remember { mutableStateOf<ScanError?>(null) }
    val tabs = rememberSaveableStateHolder()
    BackHandler(enabled = tab != Tab.Home) { tab = Tab.Home }

    fun askBattery() {
        if (activity.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(activity.packageName)) return
        runCatching {
            activity.startActivity(
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:${activity.packageName}")),
            )
        }
    }

    val permissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        permissionsAsked++
        askBattery()
    }
    val pickFiles = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris ->
        if (uris.isNotEmpty()) {
            // Same send moment as the share sheet.
            activity.startActivity(
                Intent(activity, ShareActivity::class.java)
                    .setAction(Intent.ACTION_SEND_MULTIPLE)
                    .setType("*/*")
                    .putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
            )
        }
    }

    fun say(text: String) {
        scope.launch { snackbar.showSnackbar(text) }
    }

    fun pair(p: Pairing) {
        p.save(activity)
        pairingRev++
        ConnectedMoment.justPaired = true
        Link.reconnect()
        LinkService.start(activity)
        // Setup: local network (Android 17 blocks LAN access without it), notifications
        // for the link and received files, photos, then battery.
        val missing = (
            listOfNotNull(
                LOCAL_NETWORK.takeIf { Build.VERSION.SDK_INT >= 37 },
                Manifest.permission.POST_NOTIFICATIONS.takeIf { Build.VERSION.SDK_INT >= 33 },
                Photos.permission,
            ) + Calls.permissions
            )
            .filter { activity.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) askBattery() else permissions.launch(missing.toTypedArray())
    }

    fun scan() {
        scanError = null
        val options = GmsBarcodeScannerOptions.Builder()
            .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
            .enableAutoZoom()
            .build()
        GmsBarcodeScanning.getClient(activity, options).startScan()
            .addOnSuccessListener { code ->
                val p = code.rawValue?.let(Pairing::parse)
                if (p == null) scanError = ScanError.Invalid else pair(p)
            }
            .addOnFailureListener {
                android.util.Log.w("Tandem", "scanner: $it")
                // Cancelling the scanner isn't an error.
                if ((it as? com.google.mlkit.common.MlKitException)?.errorCode != com.google.mlkit.common.MlKitException.CODE_SCANNER_CANCELLED) {
                    scanError = ScanError.Unavailable
                }
            }
    }

    val actions = remember(activity) {
        Actions(
            scan = ::scan,
            pickFiles = { pickFiles.launch("*/*") },
            request = { permissions.launch(it) },
            askBattery = ::askBattery,
            say = ::say,
            open = { first, fallback ->
                runCatching { activity.startActivity(first) }.onFailure {
                    if (fallback != null) runCatching { activity.startActivity(fallback) }
                }
            },
        )
    }

    CallAudioPrompt()

    // "Mac connected" sheet, in the app, when Tandem may not draw over other apps.
    val sheetFor by ConnectedMoment.inApp.collectAsState()
    sheetFor?.let { name ->
        androidx.compose.ui.window.Popup(alignment = Alignment.TopCenter) {
            Box(Modifier.statusBarsPadding()) {
                SlideUp(onGone = { ConnectedMoment.inApp.value = null }, fromTop = true) { dismiss ->
                    FloatingCard(top = true) { ConnectedCard(name, dismiss) }
                }
            }
        }
    }

    // Pairing scan errors, as an error state in a sheet.
    scanError?.let { error ->
        val sheetState = rememberBottomSheetState(SheetValue.Hidden, enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded))
        ModalBottomSheet(onDismissRequest = { scanError = null }, sheetState = sheetState) {
            when (error) {
                ScanError.Invalid -> StatePanel(
                    Tone.Error, Icons.Rounded.QrCodeScanner, "That's not a Tandem code",
                    body = "Scan the code Tandem shows on your Mac.",
                    primary = "Scan again" to { scan() },
                    modifier = Modifier.padding(bottom = 24.dp),
                )
                ScanError.Unavailable -> StatePanel(
                    Tone.Error, Icons.Rounded.QrCodeScanner, "Can't open the scanner",
                    body = "Google Play services is still setting up the scanner. Try again in a moment.",
                    primary = "Try again" to { scan() },
                    modifier = Modifier.padding(bottom = 24.dp),
                )
            }
        }
    }

    if (deepLink != null) {
        AlertDialog(
            onDismissRequest = onDeepLinkHandled,
            icon = { Icon(Icons.Rounded.LaptopMac, null) },
            title = { Text("Pair with ${deepLink.name}?") },
            text = { Text("It will see your notifications, clipboard, photos and the files you send.") },
            confirmButton = { TextButton({ pair(deepLink); onDeepLinkHandled() }) { Text("Pair") } },
            dismissButton = { TextButton(onDeepLinkHandled) { Text("Cancel") } },
        )
    }

    Scaffold(
        bottomBar = {
            ShortNavigationBar {
                Tab.entries.forEach { t ->
                    ShortNavigationBarItem(
                        selected = tab == t,
                        onClick = { tab = t },
                        icon = { Icon(if (tab == t) t.selectedIcon else t.icon, null) },
                        label = { Text(t.label) },
                    )
                }
            }
        },
        snackbarHost = { SnackbarHost(snackbar) },
        containerColor = MaterialTheme.colorScheme.surfaceContainer,
        contentWindowInsets = WindowInsets(0),
    ) { padding ->
        val motion = MaterialTheme.motionScheme
        AnimatedContent(
            tab,
            transitionSpec = { fadeIn(motion.defaultEffectsSpec()) togetherWith fadeOut(motion.fastEffectsSpec()) },
            modifier = Modifier.padding(bottom = padding.calculateBottomPadding()),
            label = "tab",
        ) { t ->
            tabs.SaveableStateProvider(t.name) {
                when (t) {
                    Tab.Home -> HomeScreen(
                        state = state,
                        devices = devices,
                        active = pairing,
                        macName = macName,
                        setup = setup,
                        actions = actions,
                        onSelectDevice = { id ->
                            Pairing.setActive(activity, id)
                            pairingRev++
                            Link.reconnect()
                        },
                        openPermissions = {
                            settingsJump = SettingsPage.Permissions
                            tab = Tab.Settings
                        },
                    )
                    Tab.Trackpad -> TrackpadScreen(state == Link.State.Connected, macName)
                    Tab.Transfers -> TransfersScreen(state == Link.State.Connected, macName, actions)
                    Tab.Settings -> SettingsScreen(
                        state = state,
                        devices = devices,
                        active = pairing,
                        setup = setup,
                        jumpTo = settingsJump,
                        onJumpHandled = { settingsJump = null },
                        actions = actions,
                        onChanged = {
                            permissionsAsked++
                            pairingRev++
                        },
                    )
                }
            }
        }
    }
}

/** Where the connection is, in the state language's terms (DESIGN-STATES.md). */
internal enum class LinkPhase { NotSetUp, Looking, LookingLong, Reconnecting, CantReach, Mismatch, Connected }

@Composable
private fun rememberPhase(state: Link.State): LinkPhase {
    val downSince by Link.downSince.collectAsState()
    val dropped by Link.dropped.collectAsState()
    val mismatch by Link.mismatch.collectAsState()
    var now by remember { mutableLongStateOf(SystemClock.elapsedRealtime()) }
    LaunchedEffect(state, downSince) {
        while (true) {
            now = SystemClock.elapsedRealtime()
            if (state != Link.State.Looking) break
            delay(1000)
        }
    }
    val down = now - downSince
    return when {
        state == Link.State.Unpaired -> LinkPhase.NotSetUp
        state == Link.State.Connected -> LinkPhase.Connected
        mismatch -> LinkPhase.Mismatch
        dropped && down < 20_000 -> LinkPhase.Reconnecting
        down < 10_000 -> LinkPhase.Looking
        down < 30_000 -> LinkPhase.LookingLong
        else -> LinkPhase.CantReach
    }
}

@Composable
private fun HomeScreen(
    state: Link.State,
    devices: List<Pairing>,
    active: Pairing?,
    macName: String,
    setup: SetupStatus,
    actions: Actions,
    onSelectDevice: (String) -> Unit,
    openPermissions: () -> Unit,
) {
    val activity = LocalActivity.current as ComponentActivity
    val scrollBehavior = TopAppBarDefaults.exitUntilCollapsedScrollBehavior()
    val mac by Link.macState.collectAsState()
    val phase = rememberPhase(state)

    Scaffold(
        modifier = Modifier.fillMaxSize().nestedScroll(scrollBehavior.nestedScrollConnection),
        topBar = {
            LargeFlexibleTopAppBar(
                title = { Text("Tandem") },
                scrollBehavior = scrollBehavior,
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
            )
        },
        containerColor = MaterialTheme.colorScheme.surfaceContainer,
        contentWindowInsets = WindowInsets(0),
    ) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = 24.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            if (devices.size > 1) {
                item(key = "switcher") {
                    androidx.compose.foundation.lazy.LazyRow(
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        items(devices.size) { i ->
                            val d = devices[i]
                            androidx.compose.material3.FilterChip(
                                selected = d.id == active?.id,
                                onClick = { if (d.id != active?.id) onSelectDevice(d.id) },
                                label = { Text(d.name) },
                                leadingIcon = { Icon(Icons.Rounded.LaptopMac, null, Modifier.size(16.dp)) },
                            )
                        }
                    }
                }
            }
            if (phase != LinkPhase.Connected) item(key = "state") { Hero(phase, macName, actions) }
            if (phase == LinkPhase.Connected) {
                item(key = "hero") {
                    MacHeroCard(
                        onMirror = { Link.send(Msg.MirrorRequest); actions.say("Mirroring to $macName") },
                        onClipboard = {
                            actions.say(if (Clip.sendCurrent(activity, auto = false)) "Copied to $macName" else "Nothing to copy")
                        },
                        onFiles = actions.pickFiles,
                    )
                }
                item(key = "connectivity") { Box(Modifier.animateItem()) { ConnectivityCard() } }
                item(key = "bluetooth") { Box(Modifier.animateItem()) { BluetoothCard() } }
                item(key = "callaudio") { Box(Modifier.animateItem()) { CallAudioCard() } }
                item(key = "handoff") { Box(Modifier.animateItem()) { HandoffCard(macName) } }
            }
            val m = mac
            if (m != null && (phase == LinkPhase.Connected || phase == LinkPhase.Reconnecting)) {
                item(key = "mac") {
                    if (phase == LinkPhase.Connected) {
                        MacPanel(m)
                    } else {
                        // Stale while reconnecting: visible, dimmed, and not touchable.
                        Box(Modifier.alpha(0.45f)) {
                            MacPanel(m)
                            Box(
                                Modifier.matchParentSize().pointerInput(Unit) {
                                    awaitPointerEventScope { while (true) awaitPointerEvent().changes.forEach { it.consume() } }
                                },
                            )
                        }
                    }
                }
            }
            if (setup.missing > 0 && phase != LinkPhase.NotSetUp) {
                item(key = "setup") { SetupCard(setup.missing, openPermissions) }
            }
        }
    }
}

/** One tonal card for everything that still needs a permission; it leads to Settings. */
@Composable
private fun SetupCard(missing: Int, onClick: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Card(
        onClick = onClick,
        shape = RoundedCornerShape(28.dp),
        colors = CardDefaults.cardColors(containerColor = scheme.tertiaryContainer, contentColor = scheme.onTertiaryContainer),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 16.dp),
    ) {
        Row(Modifier.padding(20.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(48.dp).clip(MaterialShapes.Cookie7Sided.toShape()).background(scheme.tertiary),
                contentAlignment = Alignment.Center,
            ) { Icon(Icons.Rounded.Tune, null, tint = scheme.onTertiary) }
            Spacer(Modifier.width(16.dp))
            Column(Modifier.weight(1f)) {
                Text("Finish setting up", style = MaterialTheme.typography.titleMediumEmphasized)
                Text(
                    if (missing == 1) "1 thing needs your attention" else "$missing things need your attention",
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
            Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null)
        }
    }
}

/**
 * The hero. Connected: the MacBook with the Mac's real wallpaper and its name. Looking or
 * reconnecting: no Mac at all, only the large morphing loader. Otherwise a state panel
 * with what the user can do.
 */
@Composable
private fun Hero(phase: LinkPhase, macName: String, actions: Actions) {
    val motion = MaterialTheme.motionScheme
    val mac by Link.macState.collectAsState()
    val wallpaper by Wallpapers.mac.collectAsState()
    AnimatedContent(
        phase,
        Modifier.fillMaxWidth().padding(vertical = 8.dp),
        transitionSpec = {
            (fadeIn(motion.defaultEffectsSpec()) + scaleIn(motion.defaultSpatialSpec(), initialScale = 0.92f)) togetherWith
                fadeOut(motion.fastEffectsSpec())
        },
        contentAlignment = Alignment.Center,
        // Looking → still looking (hint grows in) and looking ↔ reconnecting keep the same loader.
        contentKey = {
            when (it) {
                LinkPhase.Looking, LinkPhase.LookingLong, LinkPhase.Reconnecting -> LinkPhase.Looking
                else -> it
            }
        },
        label = "hero",
    ) { p ->
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            when (p) {
                LinkPhase.Connected -> {
                    MacArt(mac?.kind ?: "laptop", Modifier.fillMaxWidth(0.72f).aspectRatio(1.5f), wallpaper)
                    Spacer(Modifier.height(12.dp))
                    // The name is on the card below; here just the state.
                    val bt by Link.viaBluetooth.collectAsState()
                    Text(
                        if (bt) "Connected over Bluetooth" else "Connected",
                        style = MaterialTheme.typography.titleMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                LinkPhase.Looking, LinkPhase.LookingLong, LinkPhase.Reconnecting -> {
                    LoadingIndicator(Modifier.size(112.dp).padding(bottom = 8.dp))
                    HeroLabel(if (phase == LinkPhase.Reconnecting) "Reconnecting…" else "Connecting…")
                }
                LinkPhase.NotSetUp -> {
                    DeviceIcon(Icons.Rounded.LaptopMac, null)
                    HeroLabel("Connect your Mac")
                    HeroActions("Set up" to actions.scan)
                }
                LinkPhase.CantReach -> {
                    val context = LocalContext.current
                    DeviceIcon(Icons.Rounded.LaptopMac, if (Ble.enabled(context)) Icons.Rounded.WifiOff else Icons.Rounded.BluetoothDisabled)
                    HeroLabel("Not connected")
                    HeroActions("Try again" to { Link.retryNow() }, "Use hotspot" to { openHotspotSettings(actions) })
                }
                LinkPhase.Mismatch -> {
                    DeviceIcon(Icons.Rounded.LaptopMac, Icons.Rounded.PriorityHigh)
                    HeroLabel("Paired with another device")
                    HeroActions("Pair again" to actions.scan)
                }
            }
        }
    }
}

private fun openHotspotSettings(actions: Actions) {
    actions.open(Intent("android.settings.TETHER_SETTINGS"), Intent(Settings.ACTION_WIRELESS_SETTINGS))
}

/** A device in the same round container the rows use, with a small badge for what's wrong. */
@Composable
private fun DeviceIcon(icon: ImageVector, badge: ImageVector?, size: androidx.compose.ui.unit.Dp = 104.dp) {
    val scheme = MaterialTheme.colorScheme
    Box(Modifier.padding(bottom = 14.dp)) {
        Box(
            Modifier.size(size).clip(androidx.compose.foundation.shape.CircleShape).background(scheme.surfaceContainerHighest),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, null, Modifier.size(size * 0.42f), tint = scheme.onSurfaceVariant)
        }
        androidx.compose.animation.AnimatedVisibility(
            badge != null,
            Modifier.align(Alignment.BottomEnd),
            enter = scaleIn() + fadeIn(),
            exit = scaleOut() + fadeOut(),
        ) {
            Box(
                Modifier.size(size * 0.36f).clip(androidx.compose.foundation.shape.CircleShape)
                    .background(scheme.surface).padding(3.dp)
                    .clip(androidx.compose.foundation.shape.CircleShape).background(scheme.surfaceContainerHigh),
                contentAlignment = Alignment.Center,
            ) {
                badge?.let { Icon(it, null, Modifier.size(size * 0.18f), tint = scheme.onSurface) }
            }
        }
    }
}

@Composable
private fun HeroLabel(text: String) {
    Text(text, style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
}

@Composable
private fun HeroActions(primary: Pair<String, () -> Unit>, secondary: Pair<String, () -> Unit>? = null) {
    Row(Modifier.padding(top = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Button(primary.second, shapes = ButtonDefaults.shapes()) { Text(primary.first) }
        secondary?.let { FilledTonalButton(it.second, shapes = ButtonDefaults.shapes()) { Text(it.first) } }
    }
}

/** Mirror, clipboard and files as expressive icon buttons: shapes morph on press, neighbours squish, long-press for a tooltip. */
@Composable
private fun QuickActions(onMirror: () -> Unit, onClipboard: () -> Unit, onFiles: () -> Unit) {
    ButtonGroup(
        overflowIndicator = { menu -> FilledIconButton(onClick = { menu.show() }) { Icon(Icons.Rounded.MoreVert, "More") } },
        horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        action("Mirror on Mac", Icons.Rounded.CastConnected, primary = true, onMirror)
        action("Copy clipboard to Mac", Icons.Rounded.ContentPaste, primary = false, onClipboard)
        action("Send files to Mac", Icons.Rounded.UploadFile, primary = false, onFiles)
    }
}

private fun ButtonGroupScope.action(label: String, icon: ImageVector, primary: Boolean, onClick: () -> Unit) {
    customItem(
        buttonGroupContent = {
            val interaction = remember { MutableInteractionSource() }
            TooltipBox(
                positionProvider = TooltipDefaults.rememberTooltipPositionProvider(TooltipAnchorPosition.Above),
                tooltip = { PlainTooltip { Text(label) } },
                state = rememberTooltipState(),
            ) {
                val modifier = Modifier
                    .animateWidth(interaction)
                    .size(IconButtonDefaults.mediumContainerSize(IconButtonWidthOption.Wide))
                val iconContent: @Composable () -> Unit = {
                    Icon(icon, contentDescription = label, Modifier.size(IconButtonDefaults.mediumIconSize))
                }
                if (primary) {
                    FilledIconButton(onClick, shapes = IconButtonDefaults.shapes(), modifier = modifier, interactionSource = interaction, content = iconContent)
                } else {
                    FilledTonalIconButton(onClick, shapes = IconButtonDefaults.shapes(), modifier = modifier, interactionSource = interaction, content = iconContent)
                }
            }
        },
        menuContent = { menu ->
            DropdownMenuItem(
                text = { Text(label) },
                leadingIcon = { Icon(icon, null) },
                onClick = { onClick(); menu.dismiss() },
            )
        },
    )
}

internal class Item(
    val icon: ImageVector,
    val shape: RoundedPolygon,
    val title: String,
    val subtitle: String,
    val done: Boolean? = null,
    val trailing: (@Composable () -> Unit)? = null,
    val fixLabel: String = "Allow",
    /** Overrides the leading container with a state orb (Error for a failed send, Idle for cancelled). */
    val tone: Tone? = null,
    val onClick: () -> Unit,
)

/** Android 16 Settings-style group: segmented list items with small gaps and big outer corners. */
@Composable
internal fun Group(title: String, rows: List<Item>) {
    val scheme = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 20.dp)) {
        Text(
            title,
            style = MaterialTheme.typography.titleSmallEmphasized,
            color = scheme.primary,
            modifier = Modifier.padding(start = 16.dp, bottom = 10.dp),
        )
        Column(verticalArrangement = Arrangement.spacedBy(ListItemDefaults.SegmentedGap)) {
            rows.forEachIndexed { i, row ->
                SegmentedListItem(
                    onClick = row.onClick,
                    shapes = ListItemDefaults.segmentedShapes(index = i, count = rows.size),
                    colors = ListItemDefaults.segmentedColors(containerColor = scheme.surfaceBright),
                    leadingContent = {
                        // One container for every row (as in the Mac app); state orbs only for transfer results.
                        if (row.tone != null) {
                            StateOrb(row.tone, row.icon, OrbSize.Inline)
                        } else {
                            Box(
                                Modifier.size(40.dp).clip(androidx.compose.foundation.shape.CircleShape)
                                    .background(if (row.done == false) scheme.surfaceContainerHighest else scheme.secondaryContainer),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(row.icon, null, Modifier.size(22.dp), tint = if (row.done == false) scheme.onSurfaceVariant else scheme.onSecondaryContainer)
                            }
                        }
                    },
                    supportingContent = { Text(row.subtitle) },
                    // Granted or not, as a switch; turning it on (or off) opens where it's changed.
                    trailingContent = row.trailing ?: row.done?.let { done -> { Switch(checked = done, onCheckedChange = { row.onClick() }) } },
                ) {
                    Text(row.title)
                }
            }
        }
    }
}

/** Android 17's Local Network permission (Nearby devices group). Without it the link can't reach the Mac. */
const val LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"

/** "Continue from Mac": the page open on the Mac right now, one tap away. */
@Composable
private fun HandoffCard(macName: String) {
    val page by Handoff.fromMac.collectAsState()
    val private by Handoff.privateFromMac.collectAsState()
    // A private window on the Mac: say only that there is one, and offer it in Incognito.
    androidx.compose.animation.AnimatedVisibility(
        page == null && private,
        enter = androidx.compose.animation.expandVertically() + fadeIn(),
        exit = androidx.compose.animation.shrinkVertically() + fadeOut(),
    ) {
        Surface(
            shape = RoundedCornerShape(28.dp),
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        ) {
            Row(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier.size(44.dp).clip(androidx.compose.foundation.shape.CircleShape)
                        .background(MaterialTheme.colorScheme.surfaceContainerHighest),
                    contentAlignment = Alignment.Center,
                ) { Icon(Icons.Rounded.VisibilityOff, null, tint = MaterialTheme.colorScheme.onSurfaceVariant) }
                Spacer(Modifier.width(12.dp))
                Text(
                    "Private tab on $macName",
                    style = MaterialTheme.typography.titleMedium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                FilledTonalButton(onClick = { Handoff.openPrivate() }) { Text(Handoff.privateAction()) }
            }
        }
    }
    androidx.compose.animation.AnimatedVisibility(
        page != null,
        enter = androidx.compose.animation.expandVertically() + fadeIn(),
        exit = androidx.compose.animation.shrinkVertically() + fadeOut(),
    ) {
        val p = page ?: return@AnimatedVisibility
        Surface(
            onClick = { Handoff.open(p) },
            shape = RoundedCornerShape(28.dp),
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        ) {
            Row(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                SiteIcon(p.icon, 44.dp)
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(
                        "Continue from $macName" + (p.app?.let { " · $it" } ?: ""),
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        p.title ?: Uri.parse(p.url).host.orEmpty(),
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Icon(Icons.AutoMirrored.Rounded.OpenInNew, null, tint = MaterialTheme.colorScheme.primary)
            }
        }
    }
}

/** On Bluetooth (not on the same network): say so, and offer the hotspot, which is much faster for files. */
@Composable
private fun BluetoothCard() {
    val bt by Link.viaBluetooth.collectAsState()
    val context = LocalContext.current
    androidx.compose.animation.AnimatedVisibility(
        bt && !Controls.hotspotOn,
        enter = androidx.compose.animation.expandVertically() + fadeIn(),
        exit = androidx.compose.animation.shrinkVertically() + fadeOut(),
    ) {
        Surface(
            shape = RoundedCornerShape(28.dp),
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        ) {
            Row(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier.size(44.dp).clip(androidx.compose.foundation.shape.CircleShape)
                        .background(MaterialTheme.colorScheme.surfaceContainerHighest),
                    contentAlignment = Alignment.Center,
                ) { Icon(Icons.Rounded.Bluetooth, null, tint = MaterialTheme.colorScheme.onSurfaceVariant) }
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text("Over Bluetooth", style = MaterialTheme.typography.titleSmall)
                    Text(
                        "Hotspot is faster for files",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                FilledTonalButton({ HotspotOffer.turnOn(context) }, shapes = ButtonDefaults.shapes()) { Text("Use hotspot") }
            }
        }
    }
}

/** "Talk from your Mac": pair once over Bluetooth for call audio, until it's done. */
@Composable
private fun CallAudioCard() {
    val context = LocalContext.current
    val mac by Link.macState.collectAsState()
    val address = mac?.btAddress
    var bonded by remember(address) { mutableStateOf(CallAudio.bonded(context, address)) }
    val asked by CallAudio.request.collectAsState()
    androidx.compose.animation.AnimatedVisibility(address != null && !bonded) {
        Surface(
            shape = RoundedCornerShape(28.dp),
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        ) {
            Row(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier.size(44.dp).clip(androidx.compose.foundation.shape.CircleShape)
                        .background(MaterialTheme.colorScheme.surfaceContainerHighest),
                    contentAlignment = Alignment.Center,
                ) { Icon(Icons.Rounded.LaptopMac, null, tint = MaterialTheme.colorScheme.onSurfaceVariant) }
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text("Talk from your Mac", style = MaterialTheme.typography.titleSmall)
                    Text(
                        "Pair once over Bluetooth to use your Mac's mic and speakers for calls",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                FilledTonalButton({
                    address?.let { CallAudio.pair(context, it) }
                }, shapes = ButtonDefaults.shapes()) { Text("Pair") }
            }
        }
    }
    LaunchedEffect(address, asked) {
        // Notice the pairing finishing while this screen is up.
        while (address != null && !bonded) {
            kotlinx.coroutines.delay(2000)
            bonded = CallAudio.bonded(context, address)
        }
    }
}

/** The Mac asked to pair for call audio (Set up on its Calls page), from any screen of the app. */
@Composable
private fun CallAudioPrompt() {
    val context = LocalContext.current
    val asked by CallAudio.request.collectAsState()
    // The Mac asked (Set up on its Calls page): confirm here, then Android's Pair dialog follows.
    asked?.let { addr ->
        AlertDialog(
            onDismissRequest = { CallAudio.request.value = null },
            icon = { Icon(Icons.Rounded.LaptopMac, null) },
            title = { Text("Talk from your Mac") },
            text = { Text("Pair once over Bluetooth to use your Mac's mic and speakers for calls you take there. Calls you take on this phone stay here.") },
            confirmButton = { Button({ CallAudio.pair(context, addr) }) { Text("Pair") } },
            dismissButton = { TextButton({ CallAudio.request.value = null }) { Text("Not now") } },
        )
    }
}
