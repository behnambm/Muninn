package com.muninn.noise

/**
 * Crypto abstraction over the Rust bridge so pairing policy is unit-testable on the JVM.
 */
interface NoiseCrypto {
    fun initiator(localPrivate: ByteArray, remotePublic: ByteArray, prologue: ByteArray): Session
    fun responder(localPrivate: ByteArray, prologue: ByteArray): Session

    interface Session : AutoCloseable {
        fun writeHandshake(payload: ByteArray): ByteArray
        fun readHandshake(message: ByteArray): ByteArray
        fun finish(): Boolean
        fun remoteStatic(): ByteArray?
        fun writeTransport(plaintext: ByteArray): ByteArray
        fun readTransport(ciphertext: ByteArray): ByteArray
    }
}

/** Bridges [NoiseBridge] into [NoiseCrypto]. */
object RealNoiseCrypto : NoiseCrypto {
    override fun initiator(localPrivate: ByteArray, remotePublic: ByteArray, prologue: ByteArray): NoiseCrypto.Session =
        Adapter(NoiseBridge.newInitiator(localPrivate, remotePublic, prologue))

    override fun responder(localPrivate: ByteArray, prologue: ByteArray): NoiseCrypto.Session =
        Adapter(NoiseBridge.newResponder(localPrivate, prologue))

    private class Adapter(private val delegate: NoiseBridge.Session) : NoiseCrypto.Session {
        override fun writeHandshake(payload: ByteArray) = delegate.writeHandshake(payload)
        override fun readHandshake(message: ByteArray) = delegate.readHandshake(message)
        override fun finish() = delegate.finish()
        override fun remoteStatic() = delegate.remoteStatic()
        override fun writeTransport(plaintext: ByteArray) = delegate.writeTransport(plaintext)
        override fun readTransport(ciphertext: ByteArray) = delegate.readTransport(ciphertext)
        override fun close() = delegate.close()
    }
}
