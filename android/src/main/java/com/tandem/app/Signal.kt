package com.tandem.app

import android.annotation.SuppressLint
import android.content.Context
import android.telephony.SignalStrength
import android.telephony.TelephonyCallback
import android.telephony.TelephonyDisplayInfo
import android.telephony.TelephonyManager

/**
 * The mobile signal as the status bar shows it: bars (0-4) and the radio label ("5G",
 * "LTE"…), including 5G that rides on LTE (NSA), which only the display info reveals.
 */
@SuppressLint("MissingPermission") // READ_PHONE_STATE is checked before registering.
object Signal {
    @Volatile var bars: Int? = null
        private set
    @Volatile var radio: String? = null
        private set
    private var registered = false

    fun start(c: Context) {
        val app = c.applicationContext
        if (registered || app.checkSelfPermission(android.Manifest.permission.READ_PHONE_STATE) != android.content.pm.PackageManager.PERMISSION_GRANTED) return
        val tm = app.getSystemService(TelephonyManager::class.java) ?: return
        runCatching {
            tm.registerTelephonyCallback(app.mainExecutor, object : TelephonyCallback(),
                TelephonyCallback.SignalStrengthsListener, TelephonyCallback.DisplayInfoListener {
                override fun onSignalStrengthsChanged(s: SignalStrength) {
                    if (bars != s.level) {
                        bars = s.level
                        Link.statusChanged()
                    }
                }

                override fun onDisplayInfoChanged(d: TelephonyDisplayInfo) {
                    val label = label(d)
                    if (radio != label) {
                        radio = label
                        Link.statusChanged()
                    }
                }
            })
            registered = true
        }.onFailure { android.util.Log.w("TandemSignal", "listen: $it") }
    }

    private fun label(d: TelephonyDisplayInfo): String? = when (d.overrideNetworkType) {
        TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_NSA, TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_ADVANCED -> "5G"
        TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_ADVANCED_PRO, TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_CA -> "LTE+"
        else -> when (d.networkType) {
            TelephonyManager.NETWORK_TYPE_NR -> "5G"
            TelephonyManager.NETWORK_TYPE_LTE -> "LTE"
            TelephonyManager.NETWORK_TYPE_HSPAP, TelephonyManager.NETWORK_TYPE_HSPA, TelephonyManager.NETWORK_TYPE_HSDPA,
            TelephonyManager.NETWORK_TYPE_HSUPA, TelephonyManager.NETWORK_TYPE_UMTS -> "3G"
            TelephonyManager.NETWORK_TYPE_EDGE -> "E"
            TelephonyManager.NETWORK_TYPE_GPRS -> "G"
            TelephonyManager.NETWORK_TYPE_UNKNOWN -> null
            else -> null
        }
    }
}
