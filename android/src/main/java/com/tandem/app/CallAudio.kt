package com.tandem.app

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.core.content.ContextCompat
import com.tandem.shared.Msg
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * Pairing with the Mac over classic Bluetooth, so calls taken on the Mac use its mic and
 * speakers (the Mac acts as this phone's Hands-Free unit). Started from this phone, because
 * Android shows the Pair dialog right away for a request from the app you're in.
 */
@SuppressLint("MissingPermission") // BLUETOOTH_CONNECT is granted with the Bluetooth channel.
object CallAudio {
    /** The Mac asked to pair: its Bluetooth address, while the app's prompt is up. */
    val request = MutableStateFlow<String?>(null)

    private fun adapter(c: Context): BluetoothAdapter? = c.getSystemService(BluetoothManager::class.java)?.adapter

    fun bonded(c: Context, address: String?): Boolean =
        address != null && runCatching { adapter(c)?.bondedDevices?.any { it.address.equals(address, true) } }.getOrNull() == true

    /** The Mac's request: bring the app up with the prompt. */
    fun requested(c: Context, address: String) {
        request.value = address
        runCatching {
            c.startActivity(
                Intent(c, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            )
        }
    }

    /** Starts pairing; Android shows its Pair dialog, the Mac its Connect prompt. */
    fun pair(c: Context, address: String) {
        request.value = null
        val app = c.applicationContext
        val adapter = adapter(app) ?: return
        if (bonded(app, address)) return announce(app)
        ContextCompat.registerReceiver(app, object : BroadcastReceiver() {
            override fun onReceive(context: Context, i: Intent) {
                val d = i.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java) ?: return
                if (!d.address.equals(address, true)) return
                when (i.getIntExtra(BluetoothDevice.EXTRA_BOND_STATE, BluetoothDevice.BOND_NONE)) {
                    BluetoothDevice.BOND_BONDED -> {
                        announce(app)
                        runCatching { app.unregisterReceiver(this) }
                    }
                    BluetoothDevice.BOND_NONE -> runCatching { app.unregisterReceiver(this) }
                }
            }
        }, IntentFilter(BluetoothDevice.ACTION_BOND_STATE_CHANGED), ContextCompat.RECEIVER_EXPORTED)
        runCatching { adapter.getRemoteDevice(address.uppercase()).createBond() }
            .onFailure { android.util.Log.w("TandemCalls", "pair: $it") }
    }

    /** Tells the Mac we're paired, with this phone's Bluetooth name so it can find us. */
    fun announce(c: Context) {
        val name = runCatching { adapter(c)?.name }.getOrNull() ?: return
        Link.send(Msg.BtPaired(name))
    }
}
