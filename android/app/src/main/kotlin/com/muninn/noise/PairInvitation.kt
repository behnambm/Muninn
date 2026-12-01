package com.muninn.noise

import java.security.SecureRandom

/**
 * A single-use pairing invitation, held only in memory on the Mac. Never advertised over BLE,
 * transmitted in plaintext, logged, or persisted.
 */
class PairInvitation(
    private val now: () -> Long,
    val lifetimeMs: Long = DEFAULT_LIFETIME_MS,
) {
    companion object {
        const val DEFAULT_LIFETIME_MS = 90_000L
        const val INVITATION_BYTES = QrPairPayload.INVITATION_BYTES
    }

    /** The active invitation, or null when none is open (cancelled, consumed, or expired). */
    var active: ByteArray? = null
        private set
    private var expiresAt = 0L
    private var consumed = false

    fun open(): ByteArray {
        val invitation = ByteArray(INVITATION_BYTES)
        SecureRandom().nextBytes(invitation)
        active = invitation
        consumed = false
        expiresAt = now() + lifetimeMs
        return invitation
    }

    fun cancel() {
        active = null
        consumed = false
        expiresAt = 0L
    }

    /** True only when [nonce] is the currently open, unexpired, unconsumed invitation. */
    fun verify(nonce: ByteArray): Boolean {
        val current = active ?: return false
        if (consumed || now() >= expiresAt) {
            active = null
            return false
        }
        return java.security.MessageDigest.isEqual(current, nonce)
    }

    /** Consume the open invitation exactly once on successful pairing. */
    fun consume() {
        consumed = true
        active = null
        expiresAt = 0L
    }

    fun isOpen(): Boolean = active != null && !consumed && now() < expiresAt

    /** Remove any expired invitation. */
    fun expire() {
        if (active != null && now() >= expiresAt) cancel()
    }
}
