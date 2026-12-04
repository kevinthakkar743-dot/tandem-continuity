package com.tandem.app

import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/** A frame that didn't decrypt: the other side holds a different key. */
class BadFrame(cause: Throwable) : IOException("Frame failed to decrypt", cause)

/** Tandem Link v1 transport: TDM1 handshake, HKDF-SHA256 keys, ChaCha20-Poly1305 frames. Plain JVM, unit tested. */
object LinkCrypto {
    val MAGIC = "TDM1".toByteArray(Charsets.US_ASCII)
    const val MAX_FRAME = 4 * 1024 * 1024
    const val MAX_CHUNK = 1024 * 1024
    const val CHUNK_TAG: Byte = 0x01
    /** A file piece with its position, for pieces spread over lanes: 0x02, u32 id, u64 offset, bytes. */
    const val CHUNK_AT_TAG: Byte = 0x02

    /** RFC 5869 HKDF-SHA256. */
    fun hkdf(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(salt.takeIf { it.isNotEmpty() } ?: ByteArray(32), "HmacSHA256"))
        val prk = mac.doFinal(ikm)
        mac.init(SecretKeySpec(prk, "HmacSHA256"))
        val out = ByteArray(length)
        var t = ByteArray(0)
        var done = 0
        var i = 1
        while (done < length) {
            mac.update(t)
            mac.update(info)
            mac.update(i.toByte())
            t = mac.doFinal()
            val n = minOf(t.size, length - done)
            System.arraycopy(t, 0, out, done, n)
            done += n
            i++
        }
        return out
    }

    /** Keys for both directions from the PSK and the two handshake nonces: (phone→Mac, Mac→phone). */
    fun sessionKeys(psk: ByteArray, nonceP: ByteArray, nonceM: ByteArray): Pair<ByteArray, ByteArray> {
        val salt = nonceP + nonceM
        return hkdf(psk, salt, "tandem p2m".toByteArray(), 32) to hkdf(psk, salt, "tandem m2p".toByteArray(), 32)
    }

    /**
     * Phone side of the handshake: sends TDM1 + nonceP, reads TDM1 + nonceM, and returns
     * the encrypted channel. Throws IOException if the peer isn't speaking Tandem Link v1.
     */
    fun clientHandshake(input: InputStream, output: OutputStream, psk: ByteArray): SecureChannel {
        val nonceP = ByteArray(16).also { SecureRandom().nextBytes(it) }
        output.write(MAGIC + nonceP)
        output.flush()
        val reply = ByteArray(20)
        DataInputStream(input).readFully(reply)
        if (!reply.copyOfRange(0, 4).contentEquals(MAGIC)) throw IOException("Not a Tandem Mac")
        val (kPM, kMP) = sessionKeys(psk, nonceP, reply.copyOfRange(4, 20))
        return SecureChannel(input, output, sendKey = kPM, recvKey = kMP)
    }

    /** One direction's AEAD: nonce = 4 zero bytes + u64 BE counter, starting at 0. */
    class FrameCipher(key: ByteArray, private val mode: Int) {
        private val key = SecretKeySpec(key, "ChaCha20")
        private val cipher = newCipher()
        private var counter = 0L

        fun apply(data: ByteArray): ByteArray {
            val nonce = ByteBuffer.allocate(12).putInt(0).putLong(counter++).array()
            cipher.init(mode, key, IvParameterSpec(nonce))
            return cipher.doFinal(data)
        }

        private fun newCipher(): Cipher = chacha()
    }

    fun chacha(): Cipher =
        runCatching { Cipher.getInstance("ChaCha20/Poly1305/NoPadding") } // Android (Conscrypt)
            .getOrElse { Cipher.getInstance("ChaCha20-Poly1305") } // JDK

    /** Encrypted frames: u32 BE length, then ciphertext || 16-byte tag. */
    class SecureChannel(input: InputStream, output: OutputStream, sendKey: ByteArray, recvKey: ByteArray) {
        private val input = DataInputStream(input)
        private val output = DataOutputStream(output)
        private val sealer = FrameCipher(sendKey, Cipher.ENCRYPT_MODE)
        private val opener = FrameCipher(recvKey, Cipher.DECRYPT_MODE)

        /** Not thread-safe: call from a single writer. */
        fun write(plaintext: ByteArray) {
            val frame = sealer.apply(plaintext)
            output.writeInt(frame.size)
            output.write(frame)
            output.flush()
        }

        /** Throws IOException on a bad length or a frame that fails to decrypt (= not paired). */
        fun read(): ByteArray {
            val t0 = System.nanoTime()
            val n = input.readInt()
            if (n < 16 || n > MAX_FRAME) throw IOException("Bad frame length $n")
            val frame = ByteArray(n)
            input.readFully(frame)
            val t1 = System.nanoTime()
            return try {
                opener.apply(frame).also {
                    LinkStats.net += t1 - t0
                    LinkStats.crypto += System.nanoTime() - t1
                }
            } catch (e: java.security.GeneralSecurityException) {
                throw BadFrame(e)
            }
        }
    }

    fun chunkAt(id: Int, offset: Long, data: ByteArray, from: Int, length: Int): ByteArray =
        ByteBuffer.allocate(13 + length).put(CHUNK_AT_TAG).putInt(id).putLong(offset).put(data, from, length).array()

    /** Plaintext of a file data chunk: 0x01, u32 BE transferId, bytes. */
    fun chunk(id: Int, data: ByteArray, offset: Int = 0, length: Int = data.size): ByteArray =
        ByteBuffer.allocate(5 + length).put(CHUNK_TAG).putInt(id).put(data, offset, length).array()
}

/**
 * The Bluetooth LE backup channel's crypto (PLAN.md v1.4): its own key from the PSK, the
 * rotating advertising token, and `12-byte nonce || ChaCha20-Poly1305(json)` messages.
 */
object BleCrypto {
    const val WINDOW_SECONDS = 600L
    const val MAX_MESSAGE = 500

    fun key(psk: ByteArray): ByteArray = LinkCrypto.hkdf(psk, "tandem".toByteArray(), "tandem ble".toByteArray(), 32)

    /** HMAC-SHA256(kBle, u64 BE floor(unixSeconds / 600)), first 8 bytes. */
    fun token(kBle: ByteArray, unixSeconds: Long): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(kBle, "HmacSHA256"))
        return mac.doFinal(ByteBuffer.allocate(8).putLong(Math.floorDiv(unixSeconds, WINDOW_SECONDS)).array()).copyOf(8)
    }

    fun seal(kBle: ByteArray, plain: ByteArray, nonce: ByteArray = ByteArray(12).also { SecureRandom().nextBytes(it) }): ByteArray {
        val c = LinkCrypto.chacha()
        c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(kBle, "ChaCha20"), IvParameterSpec(nonce))
        return nonce + c.doFinal(plain)
    }

    /** Null if it's too short, too long, or doesn't decrypt. */
    fun open(kBle: ByteArray, message: ByteArray): ByteArray? {
        if (message.size < 12 + 16 || message.size > MAX_MESSAGE) return null
        return runCatching {
            val c = LinkCrypto.chacha()
            c.init(Cipher.DECRYPT_MODE, SecretKeySpec(kBle, "ChaCha20"), IvParameterSpec(message.copyOf(12)))
            c.doFinal(message, 12, message.size - 12)
        }.getOrNull()
    }
}

/** Where receiving time goes (diagnostics): waiting on the network, decrypting, writing. */
object LinkStats {
    @Volatile var net = 0L
    @Volatile var crypto = 0L
    @Volatile var write = 0L

    fun reset() { net = 0; crypto = 0; write = 0 }

    fun summary(bytes: Long, wallNs: Long): String {
        fun ms(ns: Long) = ns / 1_000_000
        val mbps = if (wallNs > 0) bytes / 1e6 / (wallNs / 1e9) else 0.0
        return "rx ${bytes / 1_000_000} MB in ${ms(wallNs)} ms (%.1f MB/s): network ${ms(net)} ms, decrypt ${ms(crypto)} ms, write ${ms(write)} ms".format(mbps)
    }
}
