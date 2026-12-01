package com.muninn

import com.muninn.transport.ble.RecordCipher
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class RecordCipherTest {
    private val token = "000102030405060708090a0b0c0d0e0f"
    private val androidNonce = "101112131415161718191a1b1c1d1e1f"
    private val macNonce = "202122232425262728292a2b2c2d2e2f"

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }

    @Test fun sessionKeyMatchesIndependentVector() {
        assertEquals(
            "3347abdbd4d09581e241029bf809e523929d15d52504fcfe08a27ef60a635321",
            hex(RecordCipher.deriveSessionKey(token, androidNonce, macNonce))
        )
        assertEquals(
            "8149e79df2d923e2ebb4e1eb4cf12728b48db67e26ea8264ac2a0ae3b55195c0",
            hex(RecordCipher.deriveSessionKey(token, null, null))
        )
    }

    @Test fun aesGcmMatchesIndependentVector() {
        val key = RecordCipher.deriveSessionKey(token, androidNonce, macNonce)
        val nonce = ByteArray(12) { it.toByte() } // 000102030405060708090a0b
        val aad = "muninn-record-v1|android->mac".toByteArray(Charsets.UTF_8)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad)
        val sealed = cipher.doFinal("PING".toByteArray(Charsets.UTF_8))
        assertEquals("57ad842573f567696778852350ea7accab4a269d", hex(sealed))
    }

    @Test fun authenticatedDecoderRejectsPlaintextDowngradeAndPreAuthCiphertext() {
        val key = RecordCipher.deriveSessionKey(token, androidNonce, macNonce)
        val framed = RecordCipher.encrypt(key, RecordCipher.AAD_MAC_TO_ANDROID, "ACK 00000000-0000-0000-0000-000000000001")
        assertEquals("ACK 00000000-0000-0000-0000-000000000001", RecordCipher.openInbound(key, RecordCipher.AAD_MAC_TO_ANDROID, framed))
        assertNull(RecordCipher.openInbound(key, RecordCipher.AAD_MAC_TO_ANDROID, "ACK 00000000-0000-0000-0000-000000000001"))
        assertEquals("OK", RecordCipher.openInbound(null, RecordCipher.AAD_MAC_TO_ANDROID, "OK"))
        assertNull(RecordCipher.openInbound(null, RecordCipher.AAD_MAC_TO_ANDROID, framed))
    }

    @Test fun roundTripAndTamperFailClosed() {
        val key = RecordCipher.deriveSessionKey(token, androidNonce, macNonce)
        val framed = RecordCipher.encrypt(key, RecordCipher.AAD_ANDROID_TO_MAC, "SMS secret payload")
        assertTrue(framed.startsWith("E "))
        assertEquals("SMS secret payload", RecordCipher.decrypt(key, RecordCipher.AAD_ANDROID_TO_MAC, framed))
        // Wrong direction AAD and wrong key both fail closed.
        assertNull(RecordCipher.decrypt(key, RecordCipher.AAD_MAC_TO_ANDROID, framed))
        assertNull(RecordCipher.decrypt(RecordCipher.deriveSessionKey(token, null, null), RecordCipher.AAD_ANDROID_TO_MAC, framed))
        // Flip one ciphertext byte (index 20 is inside the ciphertext, after the 12-byte nonce).
        val raw = Base64.getDecoder().decode(framed.substring(2))
        raw[20] = (raw[20].toInt() xor 0xFF).toByte()
        assertNull(RecordCipher.decrypt(key, RecordCipher.AAD_ANDROID_TO_MAC, "E " + Base64.getEncoder().encodeToString(raw)))
    }
}
