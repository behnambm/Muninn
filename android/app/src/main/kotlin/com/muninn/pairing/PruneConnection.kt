package com.muninn.pairing

/** Durable fence: process death during a prune must not revive the old pairing on next launch. */
internal interface PruneJournal {
    fun pending(): Boolean
    fun begin()
    fun finish() // clear the fence and any persistent manual-pause flag together
}

internal class PruneConnection(private val store: PeerStore, private val journal: PruneJournal) {
    fun interrupted(): Boolean = journal.pending()

    /** Called only on explicit confirmation. No read/decode of old credentials is required. */
    fun run(stopAndClear: () -> Unit) {
        stopAndClear()
        journal.begin()
        store.forget()
        check(store.get() == null) { "Pairing removal could not be verified" }
        journal.finish()
    }
}
