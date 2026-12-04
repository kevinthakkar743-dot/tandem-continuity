package com.tandem.app

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.IOException
import java.io.PipedInputStream
import java.io.PipedOutputStream
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.concurrent.thread

class LinkCryptoTest {
    private fun hex(s: String) = s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    @Test fun hkdfRfc5869Case1() {
        val okm = LinkCrypto.hkdf(
            ikm = ByteArray(22) { 0x0b },
            salt = hex("000102030405060708090a0b0c"),
            info = hex("f0f1f2f3f4f5f6f7f8f9"),
            length = 42,
        )
        assertArrayEquals(hex("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"), okm)
    }

    @Test fun framesRoundTripWithSpecNonces() {
        val key = ByteArray(32) { it.toByte() }
        val wire = ByteArrayOutputStream()
        val sender = LinkCrypto.SecureChannel(ByteArrayInputStream(ByteArray(0)), wire, sendKey = key, recvKey = key)
        val messages = listOf("""{"t":"ping"}""".toByteArray(), LinkCrypto.chunk(7, ByteArray(1000) { 3 }))
        messages.forEach(sender::write)

        // Frame format and nonce layout, checked with a raw cipher: u32 BE length, nonce = 0000 + u64 BE counter.
        val raw = DataInputStream(ByteArrayInputStream(wire.toByteArray()))
        messages.forEachIndexed { counter, plain ->
            val frame = ByteArray(raw.readInt()).also(raw::readFully)
            assertEquals(plain.size + 16, frame.size)
            val nonce = ByteArray(12).also { it[11] = counter.toByte() }
            val c = Cipher.getInstance("ChaCha20-Poly1305")
            c.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(nonce))
            assertArrayEquals(plain, c.doFinal(frame))
        }

        val receiver = LinkCrypto.SecureChannel(ByteArrayInputStream(wire.toByteArray()), ByteArrayOutputStream(), key, key)
        messages.forEach { assertArrayEquals(it, receiver.read()) }
    }

    @Test(expected = IOException::class) fun wrongKeyClosesTheLink() {
        val wire = ByteArrayOutputStream()
        LinkCrypto.SecureChannel(ByteArrayInputStream(ByteArray(0)), wire, ByteArray(32) { 1 }, ByteArray(32))
            .write("{}".toByteArray())
        LinkCrypto.SecureChannel(ByteArrayInputStream(wire.toByteArray()), ByteArrayOutputStream(), ByteArray(32), ByteArray(32) { 2 })
            .read()
    }

    @Test fun handshakeAgainstFakeMac() {
        val psk = ByteArray(32) { 9 }
        val toMac = PipedOutputStream(); val macIn = PipedInputStream(toMac, 1 shl 16)
        val toPhone = PipedOutputStream(); val phoneIn = PipedInputStream(toPhone, 1 shl 16)
        var macGot: ByteArray? = null
        val mac = thread {
            val hello = ByteArray(20).also { DataInputStream(macIn).readFully(it) }
            val nonceM = ByteArray(16) { 5 }
            toPhone.write(LinkCrypto.MAGIC + nonceM); toPhone.flush()
            val (kPM, kMP) = LinkCrypto.sessionKeys(psk, hello.copyOfRange(4, 20), nonceM)
            val ch = LinkCrypto.SecureChannel(macIn, toPhone, sendKey = kMP, recvKey = kPM)
            macGot = ch.read()
            ch.write("""{"t":"pong"}""".toByteArray())
        }
        val phone = LinkCrypto.clientHandshake(phoneIn, toMac, psk)
        phone.write("""{"t":"ping"}""".toByteArray())
        assertEquals("""{"t":"pong"}""", String(phone.read()))
        mac.join()
        assertEquals("""{"t":"ping"}""", String(macGot!!))
    }
}
