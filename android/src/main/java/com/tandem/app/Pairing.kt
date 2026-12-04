package com.tandem.app

import android.content.Context
import com.tandem.shared.LINK_PORT
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import java.net.URI
import java.net.URLDecoder
import java.util.Base64

/**
 * Paired Mac(s), from QR code `tandem://pair?id=&k=&h=&p=&n=`.
 * Supports multiple paired devices (persisted in SharedPreferences as JSON, auto-migrating
 * legacy single-device prefs). [load] returns the active device; [loadAll] returns all of them.
 */
data class Pairing(val id: String, val key: ByteArray, val host: String, val port: Int, val name: String) {

    @Serializable
    private data class Stored(val id: String, val key: String, val host: String, val port: Int, val name: String)

    companion object {
        private const val PREFS = "tandem"
        private const val KEY_LIST = "paired_devices"
        private const val KEY_ACTIVE = "active_mac_id"
        private val json = Json { ignoreUnknownKeys = true }

        /** Parses and validates a pairing URI; null if it isn't one. */
        fun parse(text: String): Pairing? = runCatching {
            val uri = URI(text.trim())
            if (uri.scheme != "tandem" || uri.host != "pair") return null
            val q = uri.rawQuery.split('&').associate {
                val (k, v) = (it.split('=', limit = 2) + "").take(2)
                k to URLDecoder.decode(v, "UTF-8")
            }
            val id = q["id"]?.takeIf { it.matches(Regex("[0-9a-f]{8}")) } ?: return null
            val key = Base64.getUrlDecoder().decode(q["k"] ?: return null).takeIf { it.size == 32 } ?: return null
            Pairing(
                id = id,
                key = key,
                host = q["h"]?.takeIf { it.isNotBlank() } ?: return null,
                port = q["p"]?.toIntOrNull() ?: LINK_PORT,
                name = q["n"]?.takeIf { it.isNotBlank() } ?: "your Mac",
            )
        }.getOrNull()

        /** Every paired device (migrating any legacy single-Mac prefs automatically). */
        fun loadAll(c: Context): List<Pairing> {
            val p = c.getSharedPreferences(PREFS, 0)
            val raw = p.getString(KEY_LIST, null)
            if (raw != null) {
                val decoded = runCatching { json.decodeFromString(ListSerializer(Stored.serializer()), raw) }.getOrNull()
                if (decoded != null) {
                    return decoded.mapNotNull { s ->
                        val k = runCatching { Base64.getUrlDecoder().decode(s.key) }.getOrNull()?.takeIf { it.size == 32 } ?: return@mapNotNull null
                        Pairing(s.id, k, s.host, s.port, s.name)
                    }
                }
            }
            // Legacy single-Mac migration.
            val legacyId = p.getString("mac_id", null) ?: return emptyList()
            val legacyKey = runCatching { Base64.getUrlDecoder().decode(p.getString("mac_key", "")) }.getOrNull()?.takeIf { it.size == 32 } ?: return emptyList()
            val legacyHost = p.getString("mac_host", null) ?: return emptyList()
            val legacy = Pairing(
                id = legacyId,
                key = legacyKey,
                host = legacyHost,
                port = p.getInt("mac_port", LINK_PORT),
                name = p.getString("mac_name", null) ?: "your Mac",
            )
            saveAll(c, listOf(legacy), activeId = legacy.id)
            return listOf(legacy)
        }

        /** The active paired device (or the first paired device if none explicitly selected). */
        fun load(c: Context): Pairing? {
            val all = loadAll(c)
            if (all.isEmpty()) return null
            val active = c.getSharedPreferences(PREFS, 0).getString(KEY_ACTIVE, null)
            return all.firstOrNull { it.id == active } ?: all.first()
        }

        fun setActive(c: Context, id: String) {
            val all = loadAll(c)
            val target = all.firstOrNull { it.id == id } ?: return
            saveAll(c, all, activeId = target.id)
        }

        /** Remembers the address NSD found, so the fallback stays fresh when the Mac's IP changes. */
        fun updateAddress(c: Context, host: String, port: Int, id: String? = null) {
            val all = loadAll(c)
            val targetId = id ?: load(c)?.id ?: return
            val updated = all.map { if (it.id == targetId) it.copy(host = host, port = port) else it }
            saveAll(c, updated, activeId = load(c)?.id)
        }

        /** Forgets a specific device (or the active device when [id] is null). */
        fun forget(c: Context, id: String? = null) {
            val all = loadAll(c)
            val targetId = id ?: load(c)?.id
            val remaining = if (targetId == null) emptyList() else all.filter { it.id != targetId }
            val nextActive = remaining.firstOrNull()?.id
            saveAll(c, remaining, activeId = nextActive)
        }

        private fun saveAll(c: Context, list: List<Pairing>, activeId: String?) {
            val stored = list.map {
                Stored(it.id, Base64.getUrlEncoder().withoutPadding().encodeToString(it.key), it.host, it.port, it.name)
            }
            val encoded = json.encodeToString(ListSerializer(Stored.serializer()), stored)
            val active = list.firstOrNull { it.id == activeId } ?: list.firstOrNull()
            val ed = c.getSharedPreferences(PREFS, 0).edit()
                .putString(KEY_LIST, encoded)
            if (active != null) {
                ed.putString(KEY_ACTIVE, active.id)
                    .putString("mac_id", active.id)
                    .putString("mac_key", Base64.getUrlEncoder().withoutPadding().encodeToString(active.key))
                    .putString("mac_host", active.host)
                    .putInt("mac_port", active.port)
                    .putString("mac_name", active.name)
            } else {
                ed.remove(KEY_ACTIVE)
                    .remove("mac_id").remove("mac_key").remove("mac_host").remove("mac_port").remove("mac_name")
            }
            ed.apply()
        }
    }

    /** Adds or updates this device in the paired list and makes it active. */
    fun save(c: Context) {
        val updated = loadAll(c).filter { it.id != id } + this
        saveAll(c, updated, activeId = id)
    }

    override fun equals(other: Any?) = other is Pairing && id == other.id && key.contentEquals(other.key) &&
        host == other.host && port == other.port && name == other.name

    override fun hashCode() = id.hashCode()
}
