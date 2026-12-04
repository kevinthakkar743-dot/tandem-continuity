package com.tandem.app

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.os.SystemClock
import androidx.core.content.ContextCompat
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.net.Inet4Address
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Bluetooth LE backup channel (PLAN.md v1.4), phone = peripheral. Silent: advertises a
 * rotating token in low-power mode, and answers the Mac's encrypted `where` with the
 * phone's Wi-Fi name, Wi-Fi IPv4 and hotspot state, so the Mac can join the same network
 * when the Wi-Fi link is down. Runs while [LinkService] runs, whether or not the link is up.
 */
@SuppressLint("MissingPermission") // Every entry point checks [granted] first.
object Ble {
    val SERVICE: UUID = UUID.fromString("7a1d0e2c-5b3f-4c6e-9a2b-1f0e7d3c4b5a")
    val CHARACTERISTIC: UUID = UUID.fromString("7a1d0e2c-5b3f-4c6e-9a2b-1f0e7d3c4b5b")
    private val CCCD: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

    /** Filler registered before the service when its handles must move (see [checkReachable]). */
    private val PADDING: UUID = UUID.fromString("7a1d0e2c-5b3f-4c6e-9a2b-1f0e7d3c4b60")

    /** Runtime permissions this needs; the Mac grants them over adb, or Settings asks. */
    val permissions = arrayOf(
        Manifest.permission.BLUETOOTH_ADVERTISE,
        Manifest.permission.BLUETOOTH_CONNECT,
        Manifest.permission.ACCESS_FINE_LOCATION,
    )

    private val main = Handler(Looper.getMainLooper())
    private lateinit var app: Context
    private var watching = false
    private var advertising = false
    private var server: BluetoothGattServer? = null
    private var characteristic: BluetoothGattCharacteristic? = null
    private var kBle: ByteArray? = null
    private val mtu = ConcurrentHashMap<String, Int>()
    private val longWrites = ConcurrentHashMap<String, ByteArray>()
    private val replies = java.util.concurrent.ConcurrentHashMap<String, ByteArray>()

    @Volatile private var wifiSsid: String? = null
    @Volatile private var wifiIp: String? = null

    /** The Wi-Fi network this phone is on (null: none or unknown). */
    fun currentSsid(): String? = wifiSsid

    /** Its signal, 0-4 bars (null: not on Wi-Fi). */
    @Volatile var wifiLevel: Int? = null
        private set

    fun enabled(c: Context) = runCatching { c.getSystemService(BluetoothManager::class.java)?.adapter?.isEnabled == true }.getOrDefault(false)

    fun granted(c: Context) = permissions.all { c.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    /** The SSID needs location in the background too. */
    fun backgroundLocation(c: Context) =
        c.checkSelfPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED

    /** Starts (or restarts) the channel if it can run. Safe to call often, from the main thread. */
    fun start(c: Context, restart: Boolean = false) {
        main.post { up(c, restart) }
    }

    private fun up(c: Context, restart: Boolean) {
        app = c.applicationContext
        if (restart) teardown()
        if (!watching) {
            watching = true
            ContextCompat.registerReceiver(app, object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    when (intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)) {
                        BluetoothAdapter.STATE_ON -> start(context).also { Link.statusChanged() }
                        BluetoothAdapter.STATE_TURNING_OFF, BluetoothAdapter.STATE_OFF -> teardown().also { Link.statusChanged() }
                    }
                }
            }, IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED), ContextCompat.RECEIVER_NOT_EXPORTED)
            watchWifi()
        }
        runCatching { bringUp() }.onFailure { android.util.Log.w("TandemBle", "start: $it") }
    }

    fun stop() {
        main.post { teardown() }
    }

    private fun bringUp() {
        val pairing = Pairing.load(app) ?: return teardown()
        if (!granted(app)) return
        val adapter = app.getSystemService(BluetoothManager::class.java)?.adapter ?: return
        if (!adapter.isEnabled) return
        kBle = BleCrypto.key(pairing.key)
        if (server == null) openServer()
        if (l2cap == null) openL2cap(adapter)
        if (!advertising) advertise()
    }

    private fun teardown() {
        main.removeCallbacks(rotate)
        main.removeCallbacks(retry)
        val manager = if (::app.isInitialized) app.getSystemService(BluetoothManager::class.java) else null
        if (advertising) runCatching { manager?.adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertiseCallback) }
        advertising = false
        runCatching { server?.close() }
        server = null
        runCatching { l2cap?.close() }
        l2cap = null
        characteristic = null
        mtu.clear()
        longWrites.clear()
    }

    /** The link went up or down: re-advertise at the matching pace. */
    fun linkChanged() = main.post {
        if (!advertising || !::app.isInitialized) return@post
        runCatching { app.getSystemService(BluetoothManager::class.java)?.adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertiseCallback) }
        advertising = false
        runCatching { bringUp() }
    }

    // ---- the link over Bluetooth ----

    @Volatile private var l2cap: android.bluetooth.BluetoothServerSocket? = null

    /**
     * An L2CAP channel the Mac opens when the two aren't on the same network: a reliable
     * byte stream that carries the whole Tandem link (same handshake, same encryption).
     * Its PSM goes to the Mac inside the sealed `here` answer. Insecure at the Bluetooth
     * level on purpose (no system pairing dialog); the link's own encryption protects it.
     */
    private fun openL2cap(adapter: BluetoothAdapter) {
        val ss = runCatching { adapter.listenUsingInsecureL2capChannel() }
            .onFailure { android.util.Log.w("TandemBle", "l2cap: $it") }.getOrNull() ?: return
        l2cap = ss
        Thread({
            try {
                while (true) Link.acceptBluetooth(ss.accept())
            } catch (e: java.io.IOException) {
                android.util.Log.i("TandemBle", "l2cap closed: $e")
            } finally {
                if (l2cap === ss) {
                    l2cap = null
                    main.postDelayed({ runCatching { bringUp() } }, 3000)
                }
            }
        }, "tandem-l2cap").start()
    }

    // ---- advertising ----

    private val rotate = Runnable {
        // New 10-minute window: restart with the new token.
        val adv = app.getSystemService(BluetoothManager::class.java)?.adapter?.bluetoothLeAdvertiser
        runCatching { adv?.stopAdvertising(advertiseCallback) }
        advertising = false
        runCatching { bringUp() }
    }

    private val retry = Runnable { runCatching { bringUp() } }

    private val advertiseCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settingsInEffect: AdvertiseSettings) = Unit
        override fun onStartFailure(errorCode: Int) {
            if (errorCode == ADVERTISE_FAILED_ALREADY_STARTED) return
            android.util.Log.w("TandemBle", "advertise failed: $errorCode")
            advertising = false
            main.removeCallbacks(retry)
            main.postDelayed(retry, 60_000)
        }
    }

    private fun advertise() {
        val key = kBle ?: return
        val adv = app.getSystemService(BluetoothManager::class.java)?.adapter?.bluetoothLeAdvertiser ?: return
        val now = System.currentTimeMillis() / 1000
        val settings = AdvertiseSettings.Builder()
            // Faster while the link is down, so the Mac finds the phone in a second or two.
            .setAdvertiseMode(if (Link.connected) AdvertiseSettings.ADVERTISE_MODE_LOW_POWER else AdvertiseSettings.ADVERTISE_MODE_BALANCED)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .setConnectable(true)
            .setTimeout(0)
            .build()
        // One AD structure (plus the flags Android adds for connectable ads): 128-bit service data with
        // the token, then one byte: 1 = this phone has no link right now (the Mac drops a dead one at once).
        val data = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .setIncludeTxPowerLevel(false)
            .addServiceData(ParcelUuid(SERVICE), BleCrypto.token(key, now) + byteArrayOf(if (Link.connected) 0 else 1))
            .build()
        adv.startAdvertising(settings, data, advertiseCallback)
        advertising = true
        val untilNext = (BleCrypto.WINDOW_SECONDS - now % BleCrypto.WINDOW_SECONDS) * 1000 + 500
        main.removeCallbacks(rotate)
        main.postDelayed(rotate, untilNext)
    }

    // ---- GATT ----

    private fun openServer() {
        val manager = app.getSystemService(BluetoothManager::class.java) ?: return
        val gatt = manager.openGattServer(app, gattCallback) ?: return
        val c = BluetoothGattCharacteristic(
            CHARACTERISTIC,
            BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_NOTIFY or
                BluetoothGattCharacteristic.PROPERTY_READ,
            BluetoothGattCharacteristic.PERMISSION_WRITE or BluetoothGattCharacteristic.PERMISSION_READ,
        )
        c.addDescriptor(BluetoothGattDescriptor(CCCD, BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE))
        val service = BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        service.addCharacteristic(c)
        server = gatt
        characteristic = c
        if (padding == 0) {
            gatt.addService(service)
            return
        }
        // The filler takes the next handles, so the service lands past them (added once the filler is in).
        val pad = BluetoothGattService(PADDING, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        repeat(padding / 2) {
            pad.addCharacteristic(BluetoothGattCharacteristic(
                UUID(PADDING.mostSignificantBits, PADDING.leastSignificantBits + it + 1),
                BluetoothGattCharacteristic.PROPERTY_READ, BluetoothGattCharacteristic.PERMISSION_READ,
            ))
        }
        afterPadding = service
        gatt.addService(pad)
    }

    /** Handles to skip before the service; grows each time the Mac's requests go missing. */
    private var padding = 0
    @Volatile private var afterPadding: BluetoothGattService? = null
    private val lastWrite = ConcurrentHashMap<String, Long>()

    /**
     * Android's Bluetooth service can keep a dead entry from another app's GATT server (one that
     * died without closing it) while it hands that server's freed handles to the next one. When
     * this service gets those handles, the Mac's requests go to the dead entry and are dropped:
     * the Mac connects, writes, and never hears back, so the Bluetooth backup never works (until
     * Bluetooth restarts). So when a Mac that used this before connects and nothing arrives,
     * register the service again behind a filler, at handles the dead entry doesn't cover.
     */
    private fun checkReachable(address: String, connectedAt: Long) {
        if ((lastWrite[address] ?: 0) >= connectedAt || server == null) return
        padding = if (padding >= 128) 16 else padding + 16
        android.util.Log.w("TandemBle", "no request from the Mac after connecting: moving the service (filler $padding)")
        runCatching { server?.close() }
        server = null
        characteristic = null
        runCatching { openServer() }
    }

    private fun knownMacs(): Set<String> = app.getSharedPreferences("tandem", 0).getStringSet("ble_macs", null) ?: emptySet()

    private val gattCallback = object : BluetoothGattServerCallback() {
        override fun onPhyUpdate(device: BluetoothDevice, txPhy: Int, rxPhy: Int, status: Int) {
            android.util.Log.i("TandemBle", "phy tx $txPhy rx $rxPhy (status $status)")
        }

        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            if (newState == android.bluetooth.BluetoothProfile.STATE_CONNECTED) {
                // Ask for the 2M radio: about twice the speed when the link runs over Bluetooth.
                runCatching {
                    server?.setPreferredPhy(device, BluetoothDevice.PHY_LE_2M_MASK, BluetoothDevice.PHY_LE_2M_MASK, BluetoothDevice.PHY_OPTION_NO_PREFERRED)
                }
                val address = device.address
                if (address in knownMacs()) {
                    val at = SystemClock.elapsedRealtime()
                    main.postDelayed({ checkReachable(address, at) }, 5000)
                }
            }
            if (newState == android.bluetooth.BluetoothProfile.STATE_DISCONNECTED) {
                mtu.remove(device.address)
                longWrites.remove(device.address)
                replies.remove(device.address)
            }
        }

        // The sealed answer is read back (long reads span several packets at any MTU).
        override fun onCharacteristicReadRequest(
            device: BluetoothDevice, requestId: Int, offset: Int, characteristic: BluetoothGattCharacteristic,
        ) {
            val reply = replies[device.address] ?: ByteArray(0)
            if (offset > reply.size) {
                server?.sendResponse(device, requestId, BluetoothGatt.GATT_INVALID_OFFSET, offset, null)
                return
            }
            server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, reply.copyOfRange(offset, reply.size))
        }

        override fun onServiceAdded(status: Int, service: BluetoothGattService) {
            if (service.uuid != PADDING) return
            val next = afterPadding ?: return
            afterPadding = null
            runCatching { server?.addService(next) }
        }

        override fun onMtuChanged(device: BluetoothDevice, mtu: Int) {
            this@Ble.mtu[device.address] = mtu
        }

        override fun onDescriptorWriteRequest(
            device: BluetoothDevice, requestId: Int, descriptor: BluetoothGattDescriptor,
            preparedWrite: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray?,
        ) {
            if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, value)
        }

        override fun onCharacteristicWriteRequest(
            device: BluetoothDevice, requestId: Int, characteristic: BluetoothGattCharacteristic,
            preparedWrite: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray?,
        ) {
            val bytes = value ?: ByteArray(0)
            lastWrite[device.address] = SystemClock.elapsedRealtime()
            if (characteristic.uuid != CHARACTERISTIC || offset + bytes.size > BleCrypto.MAX_MESSAGE) {
                if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_INVALID_ATTRIBUTE_LENGTH, offset, null)
                return
            }
            if (preparedWrite) {
                // Long write (message bigger than the MTU): collect by offset until execute.
                val prev = longWrites[device.address] ?: ByteArray(0)
                val merged = if (prev.size >= offset + bytes.size) prev else prev.copyOf(offset + bytes.size)
                bytes.copyInto(merged, offset)
                longWrites[device.address] = merged
            }
            // Prepare the answer before acknowledging, so it's ready when the Mac reads it.
            if (!preparedWrite) answer(device, bytes)
            if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, bytes)
        }

        override fun onExecuteWrite(device: BluetoothDevice, requestId: Int, execute: Boolean) {
            val bytes = longWrites.remove(device.address)
            server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
            if (execute && bytes != null) answer(device, bytes)
        }
    }

    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true // So "t":"here" is sent, as the spec says.
    }

    /** When the Mac last asked `where` (epoch ms): it's nearby. For the diagnostics checklist. */
    @Volatile var macSeenAt = 0L
        private set

    @Serializable
    private data class Here(val t: String = "here", val wifi: String?, val ip: String?, val hotspot: Boolean, val psm: Int? = null)

    /** Decrypts a request and notifies the answer. Anything that doesn't decrypt is ignored. */
    private fun answer(device: BluetoothDevice, message: ByteArray) {
        val key = kBle ?: return
        val plain = BleCrypto.open(key, message) ?: return
        val t = runCatching { json.parseToJsonElement(String(plain)).jsonObject["t"]?.jsonPrimitive?.content }.getOrNull()
        if (t != "where") return
        macSeenAt = System.currentTimeMillis()
        // A Mac (it sealed this with the pairing key): watch its later connections (see [checkReachable]).
        val macs = knownMacs()
        if (device.address !in macs) app.getSharedPreferences("tandem", 0).edit().putStringSet("ble_macs", macs + device.address).apply()
        val reply = json.encodeToString(Here.serializer(), Here(wifi = wifiSsid, ip = wifiIp, hotspot = Controls.hotspotOn, psm = l2cap?.psm))
        val sealed = BleCrypto.seal(key, reply.toByteArray())
        replies[device.address] = sealed
        val c = characteristic ?: return
        val gatt = server ?: return
        // A one-byte "ready" notification; the Mac then reads the full answer.
        val ready = byteArrayOf(1)
        runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                gatt.notifyCharacteristicChanged(device, c, false, ready)
            } else {
                @Suppress("DEPRECATION")
                c.value = ready
                @Suppress("DEPRECATION")
                gatt.notifyCharacteristicChanged(device, c, false)
            }
        }
    }

    // ---- Wi-Fi name and address ----

    /**
     * The SSID from the Wi-Fi network's WifiInfo (a callback with FLAG_INCLUDE_LOCATION_INFO,
     * which needs fine + background location), and its IPv4 from the link properties.
     */
    private fun watchWifi() {
        val cm = app.getSystemService(ConnectivityManager::class.java)
        val request = NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build()
        runCatching {
            cm.registerNetworkCallback(request, object : ConnectivityManager.NetworkCallback(FLAG_INCLUDE_LOCATION_INFO) {
                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                    val info = caps.transportInfo as? WifiInfo
                    val ssid = info?.ssid
                    wifiSsid = ssid?.removeSurrounding("\"")?.takeIf { it.isNotBlank() && it != WifiManager.UNKNOWN_SSID && it != "<unknown ssid>" }
                    info?.rssi?.let { rssi ->
                        val wm = app.getSystemService(WifiManager::class.java)
                        wifiLevel = (wm.calculateSignalLevel(rssi) * 4 / wm.maxSignalLevel.coerceAtLeast(1)).coerceIn(0, 4)
                    }
                    Link.statusChanged()
                }

                override fun onLinkPropertiesChanged(network: Network, lp: LinkProperties) {
                    wifiIp = lp.linkAddresses.map { it.address }.firstOrNull { it is Inet4Address }?.hostAddress
                }

                override fun onLost(network: Network) {
                    wifiSsid = null
                    wifiLevel = null
                    wifiIp = null
                }
            })
        }
    }
}
