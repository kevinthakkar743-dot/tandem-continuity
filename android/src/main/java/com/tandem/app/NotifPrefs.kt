package com.tandem.app

import android.content.Context

/**
 * Notification mirroring preferences: a master switch plus per-app opt-out granularity.
 * All apps are allowed by default; muting an app stops its notifications (and security codes)
 * from syncing to the Mac.
 */
object NotifPrefs {
    private const val PREFS = "tandem"
    private const val KEY_ENABLED = "notif_mirror_enabled"
    private const val KEY_MUTED = "notif_mirror_muted_pkgs"

    fun isEnabled(c: Context): Boolean =
        c.getSharedPreferences(PREFS, 0).getBoolean(KEY_ENABLED, true)

    fun setEnabled(c: Context, on: Boolean) {
        c.getSharedPreferences(PREFS, 0).edit().putBoolean(KEY_ENABLED, on).apply()
        NotificationListener.instance?.syncFilter()
    }

    fun mutedPackages(c: Context): Set<String> =
        c.getSharedPreferences(PREFS, 0).getStringSet(KEY_MUTED, emptySet())?.toSet() ?: emptySet()

    fun isAppEnabled(c: Context, pkg: String): Boolean = pkg !in mutedPackages(c)

    fun setAppEnabled(c: Context, pkg: String, on: Boolean) {
        val next = mutedPackages(c).toMutableSet()
        if (on) next.remove(pkg) else next.add(pkg)
        c.getSharedPreferences(PREFS, 0).edit().putStringSet(KEY_MUTED, next).apply()
        NotificationListener.instance?.syncFilter()
    }

    fun isAllowed(c: Context, pkg: String): Boolean = isEnabled(c) && pkg !in mutedPackages(c)
}
