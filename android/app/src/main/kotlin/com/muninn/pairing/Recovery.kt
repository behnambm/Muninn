package com.muninn.pairing

import java.io.DataInputStream
import java.io.DataOutputStream

internal data class Peer(val address: String, val name: String, val token: String, val provisional: Boolean = false)
internal interface PeerStore {
    fun get(): Peer?
    fun put(peer: Peer)
    fun forget()
}

/** Only an explicit first pair can create a credential. All retry paths read, never regenerate it. */
internal class PairingRecovery(private val store: PeerStore) {
    fun load(): Peer? = store.get()
    fun prepare(address: String, name: String, fresh: () -> String): Peer {
        check(load() == null) { "Pairing already exists" }
        return Peer(address, name, fresh(), provisional = true).also(store::put)
    }
    fun confirm(expected: Peer, verifiedAddress: String, label: String): Peer {
        val current = checkNotNull(load())
        check(current.token == expected.token) { "Pairing changed" }
        return current.copy(address = verifiedAddress, name = label, provisional = false).also { if (it != current) store.put(it) }
    }
    /** Only for a definitive DENY on the link that introduced this exact pending credential. */
    fun deniedFirstPair(expected: Peer) {
        check(expected.provisional && load() == expected)
        store.forget()
    }
    fun forget() = store.forget()
}

/** The 0.1 store had three UTF fields at EOF. No migration or repair ever drops a credential. */
internal object PeerCodec {
    fun read(input: DataInputStream): Peer {
        val addr = input.readUTF(); val name = input.readUTF(); val token = input.readUTF()
        require(Regex("[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}").matches(addr) && Regex("[a-f0-9]{32}").matches(token))
        val state = input.read(); require(state in -1..1 && input.read() == -1)
        return Peer(addr, name, token, state == 1)
    }
    fun write(out: DataOutputStream, p: Peer) {
        out.writeUTF(p.address); out.writeUTF(p.name); out.writeUTF(p.token); out.writeByte(if (p.provisional) 1 else 0); out.flush()
    }
}
