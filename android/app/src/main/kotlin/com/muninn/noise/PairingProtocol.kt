package com.muninn.noise

import java.util.Base64

/**
 * Framing and record vocabulary for QR-verified Noise pairing, shared with the macOS app.
 *
 * Noise messages are binary (up to 65535 bytes); they are carried over the existing LF-delimited
 * ASCII GATT channel as `N <standard-base64>`. Static keys are authenticated by the XK handshake,
 * so the underlying BLE link may remain unencrypted.
 */
object PairingProtocol {
    /** Framing prefix for a Noise handshake or transport message. */
    const val FRAME_PREFIX = "N "

    /** Bound into every handshake hash; must match the Rust bridge and the macOS app. */
    const val PROLOGUE = "muninn-pairing-v1"
    val PROLOGUE_BYTES: ByteArray get() = PROLOGUE.toByteArray(Charsets.UTF_8)

    /** First-pair approval confirmed over the encrypted channel (Mac -> Android). */
    const val APPROVE = "APPROVE"

    /** Pairing declined or peer unknown (Mac -> Android). */
    const val DENY = "DENY"

    /** Authenticated reconnect established without a new pairing (Mac -> Android). */
    const val READY = "READY"

    fun frame(noiseMessage: ByteArray): String =
        FRAME_PREFIX + Base64.getEncoder().encodeToString(noiseMessage)

    /** Returns the Noise message bytes, or null for a non-Noise or malformed frame. */
    fun unframe(record: String): ByteArray? {
        if (!record.startsWith(FRAME_PREFIX)) return null
        return try {
            Base64.getDecoder().decode(record.substring(FRAME_PREFIX.length))
        } catch (_: IllegalArgumentException) {
            null
        }
    }
}
