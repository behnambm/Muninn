package com.muninn.noise

/**
 * Android (initiator) side of QR-verified pairing. Drives the XK handshake and gates SMS delivery
 * until the Mac's approval arrives inside the encrypted channel.
 *
 * Lifecycle: idle -> handshake(msg1) -> handshake(msg2) -> transport(msg3, invitation on first
 * pair) -> awaiting_approval/ready -> confirmed/denied/failed.
 */
class PhonePairing(
    private val crypto: NoiseCrypto,
) {
    enum class State { IDLE, HANDSHAKE, AWAITING_APPROVAL, CONFIRMED, DENIED, FAILED }

    var state = State.IDLE
        private set
    private var session: NoiseCrypto.Session? = null
    private var handshakeFinished = false
    private var invitation: ByteArray? = null

    /** Authenticated peer identity; populated once the XK handshake finishes. */
    var authenticatedMacKey: ByteArray? = null
        private set

    val isConfirmed: Boolean get() = state == State.CONFIRMED

    fun reset() {
        session?.close()
        session = null
        handshakeFinished = false
        invitation = null
        authenticatedMacKey = null
        state = State.IDLE
    }

    /** First pair: the invitation is delivered as the (encrypted) XK message-3 payload. */
    fun beginFirstPair(ownIdentity: ByteArray, macPublicKey: ByteArray, invitation: ByteArray): ByteArray {
        reset()
        this.invitation = invitation.copyOf()
        return begin(ownIdentity, macPublicKey)
    }

    /** Reconnect to a previously saved peer; no invitation, no approval prompt. */
    fun beginReconnect(ownIdentity: ByteArray, macPublicKey: ByteArray): ByteArray {
        reset()
        return begin(ownIdentity, macPublicKey)
    }

    private fun begin(ownIdentity: ByteArray, macPublicKey: ByteArray): ByteArray {
        return try {
            val s = crypto.initiator(ownIdentity, macPublicKey, PairingProtocol.PROLOGUE_BYTES)
            session = s
            state = State.HANDSHAKE
            s.writeHandshake(ByteArray(0))
        } catch (_: Exception) {
            state = State.FAILED
            ByteArray(0)
        }
    }

    /**
     * Advance with one incoming Noise message. Returns an outgoing Noise message to transmit, or
     * null when none is needed. The returned state reflects the pairing outcome.
     */
    fun advance(incoming: ByteArray): ByteArray? {
        val s = session ?: run { state = State.FAILED; return null }
        return try {
            if (!handshakeFinished) {
                // XK message 2 from the Mac authenticates its ephemeral against the QR-pinned key.
                val payload = s.readHandshake(incoming)
                if (payload.isNotEmpty()) { state = State.FAILED; return null }
                val msg3 = s.writeHandshake(invitation ?: ByteArray(0))
                handshakeFinished = true
                if (!s.finish()) { state = State.FAILED; return null }
                authenticatedMacKey = s.remoteStatic()
                state = if (invitation != null) State.AWAITING_APPROVAL else State.CONFIRMED
                msg3
            } else {
                val plaintext = s.readTransport(incoming)
                when (String(plaintext, Charsets.US_ASCII)) {
                    PairingProtocol.APPROVE -> { state = State.CONFIRMED; null }
                    PairingProtocol.READY -> { if (state != State.AWAITING_APPROVAL) state = State.CONFIRMED; null }
                    PairingProtocol.DENY -> { state = State.DENIED; null }
                    else -> { state = State.FAILED; null }
                }
            }
        } catch (_: Exception) {
            state = State.FAILED
            null
        }
    }

    /** Encrypt one application record (only meaningful once the handshake finished). */
    fun encryptOutgoing(plaintext: ByteArray): ByteArray? =
        try { session?.takeIf { handshakeFinished }?.writeTransport(plaintext) } catch (_: Exception) { null }

    /** Decrypt one application record. */
    fun decryptIncoming(ciphertext: ByteArray): ByteArray? =
        try { session?.takeIf { handshakeFinished }?.readTransport(ciphertext) } catch (_: Exception) { null }

    fun close() = reset()
}
