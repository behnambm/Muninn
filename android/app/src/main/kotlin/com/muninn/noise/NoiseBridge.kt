package com.muninn.noise

/** Raised when the Rust bridge reports a failure; callers must fail closed, never crash. */
class NoiseException(message: String) : Exception(message)

/**
 * Kotlin facade over the shared Snow Noise bridge. The JNI methods are implemented by the Rust
 * crate `protocol/noise-bridge` and packaged as `libmuninn_noise_bridge.so`.
 *
 * Roles mirror the app's BLE roles: the phone is the initiator (0) and pins the Mac public key
 * read from the QR; the Mac is the responder (1).
 */
object NoiseBridge {
    init {
        System.loadLibrary("muninn_noise_bridge")
    }

    external fun nativeGenerateIdentity(): ByteArray?
    external fun nativeNew(role: Int, localPrivate: ByteArray, remotePublic: ByteArray, prologue: ByteArray): Long
    external fun nativeWriteHandshake(handle: Long, payload: ByteArray): ByteArray?
    external fun nativeReadHandshake(handle: Long, message: ByteArray): ByteArray?
    external fun nativeFinish(handle: Long): Int
    external fun nativeRemoteStatic(handle: Long): ByteArray?
    external fun nativeWriteTransport(handle: Long, plaintext: ByteArray): ByteArray?
    external fun nativeReadTransport(handle: Long, ciphertext: ByteArray): ByteArray?
    external fun nativeFree(handle: Long)

    fun generateIdentity(): Pair<ByteArray, ByteArray> {
        val pair = nativeGenerateIdentity() ?: throw NoiseException("identity generation failed")
        require(pair.size == 64) { "Identity must be 64 bytes (private‖public)" }
        return pair.copyOfRange(0, 32) to pair.copyOfRange(32, 64)
    }

    /** A live XK handshake/transport. Not thread-safe by contract; one BLE thread owns it. */
    class Session internal constructor(handle: Long) : AutoCloseable {
        @Volatile private var handle: Long = handle

        fun writeHandshake(payload: ByteArray = ByteArray(0)): ByteArray =
            nativeWriteHandshake(checkHandle(), payload) ?: throw NoiseException("writeHandshake failed")

        fun readHandshake(message: ByteArray): ByteArray =
            nativeReadHandshake(checkHandle(), message) ?: throw NoiseException("readHandshake failed")

        fun finish(): Boolean = nativeFinish(checkHandle()) == 0

        /** Authenticated peer static identity; null until the XK handshake has finished. */
        fun remoteStatic(): ByteArray? = nativeRemoteStatic(checkHandle())?.takeUnless { it.isEmpty() }

        fun writeTransport(plaintext: ByteArray): ByteArray =
            nativeWriteTransport(checkHandle(), plaintext) ?: throw NoiseException("writeTransport failed")

        fun readTransport(ciphertext: ByteArray): ByteArray =
            nativeReadTransport(checkHandle(), ciphertext) ?: throw NoiseException("readTransport failed")

        private fun checkHandle(): Long {
            val h = handle
            if (h == 0L) throw NoiseException("session closed")
            return h
        }

        override fun close() {
            val h = handle
            if (h != 0L) {
                handle = 0L
                nativeFree(h)
            }
        }
    }

    /** Initiator (Android). [remotePublic] must be the exact Mac public key from the QR. */
    fun newInitiator(localPrivate: ByteArray, remotePublic: ByteArray, prologue: ByteArray): Session {
        val handle = nativeNew(0, localPrivate, remotePublic, prologue)
        if (handle == 0L) throw NoiseException("initiator session creation failed")
        return Session(handle)
    }

    /** Responder (macOS). */
    fun newResponder(localPrivate: ByteArray, prologue: ByteArray): Session {
        val handle = nativeNew(1, localPrivate, ByteArray(0), prologue)
        if (handle == 0L) throw NoiseException("responder session creation failed")
        return Session(handle)
    }
}
