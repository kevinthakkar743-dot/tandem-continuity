package com.tandem.app

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BleCryptoTest {
    private fun hex(s: String) = s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    private val psk = ByteArray(32) { it.toByte() }

    // Vectors computed independently (Python hmac/hashlib) from PSK = 00..1f.
    @Test fun keyAndToken() {
        val k = BleCrypto.key(psk)
        assertArrayEquals(hex("5d01d414dbb319e791d32420dbb64ad847404c47b720379f5cdee2491fc27e99"), k)
        // 1764300000 s is window 2940500.
        assertArrayEquals(hex("6d5ae1fa5a5cde3f"), BleCrypto.token(k, 1_764_300_000))
        // Same window until the next multiple of 600 s.
        assertArrayEquals(BleCrypto.token(k, 1_764_300_000), BleCrypto.token(k, 2_940_500L * 600 + 599))
    }

    @Test fun messageRoundTrip() {
        val k = BleCrypto.key(psk)
        val json = """{"t":"where"}""".toByteArray()
        val nonce = ByteArray(12) { 7 }
        val msg = BleCrypto.seal(k, json, nonce)
        assertEquals(12 + json.size + 16, msg.size)
        assertArrayEquals(nonce, msg.copyOf(12))
        assertArrayEquals(json, BleCrypto.open(k, msg))
        assertArrayEquals(json, BleCrypto.open(k, BleCrypto.seal(k, json)))
        msg[20] = (msg[20].toInt() xor 1).toByte()
        assertNull(BleCrypto.open(k, msg))
        assertNull(BleCrypto.open(BleCrypto.key(ByteArray(32)), BleCrypto.seal(k, json)))
    }
}
