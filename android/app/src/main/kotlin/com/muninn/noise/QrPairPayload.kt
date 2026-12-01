package com.muninn.noise

import java.util.Base64

/**
 * Content of a pairing QR, shared byte-for-byte with the macOS app.
 *
 * Layout (65 bytes): version(1) ‖ macStaticPublicKey(32) ‖ invitation(32).
 * Only a version, the Mac's long-term public identity, and a single-use random invitation are
 * encoded. No private key, shared key, or session key ever appears here.
 */
object QrPairPayload {
    const val VERSION = 1
    private const val PREFIX = "muninn1:"
    const val KEY_BYTES = 32
    const val INVITATION_BYTES = 32

    fun encode(macPublicKey: ByteArray, invitation: ByteArray): String {
        require(macPublicKey.size == KEY_BYTES) { "Mac public key must be 32 bytes" }
        require(invitation.size == INVITATION_BYTES) { "Invitation must be 32 bytes" }
        val buffer = ByteArray(1 + KEY_BYTES + INVITATION_BYTES)
        buffer[0] = VERSION.toByte()
        macPublicKey.copyInto(buffer, 1)
        invitation.copyInto(buffer, 1 + KEY_BYTES)
        return PREFIX + Base64.getUrlEncoder().withoutPadding().encodeToString(buffer)
    }

    /** Returns `(macPublicKey, invitation)` or null for a malformed, wrong-version, or wrong-size QR. */
    fun decode(text: String): Pair<ByteArray, ByteArray>? {
        if (!text.startsWith(PREFIX)) return null
        val raw = try {
            Base64.getUrlDecoder().decode(text.substring(PREFIX.length))
        } catch (_: IllegalArgumentException) {
            return null
        }
        if (raw.size != 1 + KEY_BYTES + INVITATION_BYTES || raw[0].toInt() != VERSION) return null
        return raw.copyOfRange(1, 1 + KEY_BYTES) to raw.copyOfRange(1 + KEY_BYTES, raw.size)
    }
}
