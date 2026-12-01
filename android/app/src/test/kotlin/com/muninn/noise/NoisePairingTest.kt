package com.muninn.noise

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NoisePairingTest {
    private val macKey = ByteArray(32) { it.toByte() }          // 0x00..0x1f
    private val invitation = ByteArray(32) { (it + 32).toByte() } // 0x20..0x3f
    private val identity = ByteArray(32) { (it + 0x40).toByte() }

    @Test fun qrPayloadRoundTripsAndRejectsMalformedInput() {
        val text = QrPairPayload.encode(macKey, invitation)
        assertEquals(
            "muninn1:AQABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4fICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8",
            text
        )
        val (key, inv) = QrPairPayload.decode(text)!!
        assertTrue(macKey.contentEquals(key))
        assertTrue(invitation.contentEquals(inv))
        // Wrong prefix, version, size, and garbage are all rejected.
        assertNull(QrPairPayload.decode("muninn0:" + text.substring("muninn1:".length)))
        assertNull(QrPairPayload.decode("other:" + text.substring("muninn1:".length)))
        assertNull(QrPairPayload.decode("muninn1:" + "AAAA"))
        assertNull(QrPairPayload.decode(""))
    }

    @Test fun invitationIsSingleUseExpiringAndCancellable() {
        var t = 0L
        val invite = PairInvitation(now = { t })
        val nonce = invite.open()
        assertTrue(invite.isOpen())
        assertTrue(invite.verify(nonce))
        assertFalse(invite.verify(ByteArray(32))) // wrong nonce
        invite.consume()
        assertFalse(invite.verify(nonce))
        assertFalse(invite.isOpen())

        val nonce2 = invite.open()
        t = PairInvitation.DEFAULT_LIFETIME_MS
        assertFalse(invite.verify(nonce2)) // expired
        invite.open()
        invite.cancel()
        assertFalse(invite.isOpen())

        // New invitation differs each open.
        val a = invite.open()
        val b = invite.open()
        assertNotEquals(a.toHex(), b.toHex())
    }

    @Test fun protocolFramesAndRejectsNonNoiseRecords() {
        val bytes = byteArrayOf(1, 2, 3, 4)
        val framed = PairingProtocol.frame(bytes)
        assertTrue(framed.startsWith("N "))
        assertTrue(PairingProtocol.unframe(framed)!!.contentEquals(bytes))
        assertNull(PairingProtocol.unframe("E AAAA"))
        assertNull(PairingProtocol.unframe("PAIR token"))
        assertNull(PairingProtocol.unframe("N !!!not-base64!!!"))
    }

    @Test fun firstPairGatesSmsOnApprovalAndDenies() {
        val pairing = PhonePairing(EchoCrypto)
        val msg1 = pairing.beginFirstPair(identity, macKey, invitation)
        assertTrue(msg1.isEmpty()) // XK message 1 has no payload
        assertEquals(PhonePairing.State.HANDSHAKE, pairing.state)

        // XK message 2 arrives with an empty payload.
        val msg3 = pairing.advance(ByteArray(0))!!
        assertTrue(msg3.contentEquals(invitation)) // invitation rides encrypted in message 3
        assertEquals(PhonePairing.State.AWAITING_APPROVAL, pairing.state)
        assertFalse(pairing.isConfirmed)

        // SMS remains gated until the encrypted approval arrives.
        pairing.advance(PairingProtocol.APPROVE.toByteArray(Charsets.US_ASCII))
        assertEquals(PhonePairing.State.CONFIRMED, pairing.state)
        assertTrue(pairing.isConfirmed)
    }

    @Test fun denyFailsPairingAndReconnectSkipsApproval() {
        val pairing = PhonePairing(EchoCrypto)
        pairing.beginFirstPair(identity, macKey, invitation)
        pairing.advance(ByteArray(0))
        pairing.advance(PairingProtocol.DENY.toByteArray(Charsets.US_ASCII))
        assertEquals(PhonePairing.State.DENIED, pairing.state)
        assertFalse(pairing.isConfirmed)

        // Reconnect carries no invitation and needs no approval.
        val reconnect = PhonePairing(EchoCrypto)
        reconnect.beginReconnect(identity, macKey)
        val msg3 = reconnect.advance(ByteArray(0))!!
        assertTrue(msg3.isEmpty())
        assertEquals(PhonePairing.State.CONFIRMED, reconnect.state)
    }

    /** A null-cipher fake: handshake echoes payloads; transport echoes ciphertext as plaintext. */
    private object EchoCrypto : NoiseCrypto {
        override fun initiator(localPrivate: ByteArray, remotePublic: ByteArray, prologue: ByteArray) = EchoSession()
        override fun responder(localPrivate: ByteArray, prologue: ByteArray) = EchoSession()
        private class EchoSession : NoiseCrypto.Session {
            var finished = false
            override fun writeHandshake(payload: ByteArray) = payload
            override fun readHandshake(message: ByteArray) = message
            override fun finish() = true
            override fun remoteStatic() = ByteArray(32) { 7 }
            override fun writeTransport(plaintext: ByteArray) = plaintext
            override fun readTransport(ciphertext: ByteArray) = ciphertext
            override fun close() {}
        }
    }

    private fun ByteArray.toHex() = joinToString("") { "%02x".format(it) }
}
