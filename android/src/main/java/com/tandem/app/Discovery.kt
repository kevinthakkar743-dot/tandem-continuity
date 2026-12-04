package com.tandem.app

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import com.tandem.shared.SERVICE_TYPE
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.util.concurrent.Executors

/**
 * Finds the paired Mac with NSD (`_tandem._tcp`, TXT `id` = its macId). Holds a
 * multicast lock only while discovering; the link stops discovery once connected.
 */
object Discovery {
    @Volatile var found: InetSocketAddress? = null
        private set

    private var nsd: NsdManager? = null
    private var listener: NsdManager.DiscoveryListener? = null
    private var lock: WifiManager.MulticastLock? = null
    private val infoCallbacks = mutableListOf<NsdManager.ServiceInfoCallback>()
    private val executor = Executors.newSingleThreadExecutor()

    @Synchronized
    fun start(c: Context, macId: String, onFound: (InetSocketAddress) -> Unit) {
        if (listener != null) return
        val app = c.applicationContext
        val manager = app.getSystemService(NsdManager::class.java)
        nsd = manager
        lock = app.getSystemService(WifiManager::class.java).createMulticastLock("tandem-nsd").apply {
            setReferenceCounted(false)
            acquire()
        }
        val l = object : NsdManager.DiscoveryListener {
            override fun onServiceFound(info: NsdServiceInfo) = resolve(manager, info, macId, onFound)
            override fun onServiceLost(info: NsdServiceInfo) = Unit
            override fun onDiscoveryStarted(serviceType: String) = Unit
            override fun onDiscoveryStopped(serviceType: String) = Unit
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) = stop()
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) = Unit
        }
        listener = l
        runCatching { manager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, l) }.onFailure { stop() }
    }

    @Synchronized
    fun stop() {
        val manager = nsd
        listener?.let { l -> runCatching { manager?.stopServiceDiscovery(l) } }
        listener = null
        if (Build.VERSION.SDK_INT >= 34) {
            infoCallbacks.forEach { cb -> runCatching { manager?.unregisterServiceInfoCallback(cb) } }
        }
        infoCallbacks.clear()
        runCatching { lock?.release() }
        lock = null
    }

    private fun resolve(manager: NsdManager, info: NsdServiceInfo, macId: String, onFound: (InetSocketAddress) -> Unit) {
        fun check(resolved: NsdServiceInfo): Boolean {
            val id = resolved.attributes["id"]?.let { String(it) }
            if (id != macId) return false
            val host = if (Build.VERSION.SDK_INT >= 34) {
                resolved.hostAddresses.firstOrNull { it is Inet4Address } ?: resolved.hostAddresses.firstOrNull()
            } else {
                @Suppress("DEPRECATION") resolved.host
            } ?: return false
            val address = InetSocketAddress(host, resolved.port)
            found = address
            onFound(address)
            return true
        }

        if (Build.VERSION.SDK_INT >= 34) {
            val cb = object : NsdManager.ServiceInfoCallback {
                override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) = Unit
                override fun onServiceUpdated(serviceInfo: NsdServiceInfo) { check(serviceInfo) }
                override fun onServiceLost() = Unit
                override fun onServiceInfoCallbackUnregistered() = Unit
            }
            synchronized(this) {
                if (listener == null) return
                infoCallbacks += cb
            }
            runCatching { manager.registerServiceInfoCallback(info, executor, cb) }
        } else {
            @Suppress("DEPRECATION")
            manager.resolveService(info, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) = Unit
                override fun onServiceResolved(serviceInfo: NsdServiceInfo) { check(serviceInfo) }
            })
        }
    }
}
