package com.muninn

import com.muninn.pairing.*
import com.muninn.transport.ble.*
import org.junit.Assert.*
import org.junit.Test

class PruneTest {
    private class Journal : PruneJournal {
        var marker = false
        var paused = true
        override fun pending() = marker
        override fun begin() { marker = true }
        override fun finish() { marker = false; paused = false }
    }
    private class Store(var peer: Peer? = null) : PeerStore {
        var corrupt = false
        var ignoreDeletion = false
        override fun get(): Peer? { check(!corrupt); return peer }
        override fun put(peer: Peer) { this.peer = peer }
        override fun forget() { if (!ignoreDeletion) { peer = null; corrupt = false } }
    }
    private val peer = Peer("AA:11:22:33:44:55", "Mac", "aa".repeat(16))

    @Test fun credentialsAndPausePrunedForAllExistingPairStates() {
        for (initial in listOf(null, peer, peer.copy(provisional = true))) {
            val store = Store(initial); val journal = Journal(); val prune = PruneConnection(store, journal)
            var stops = 0
            repeat(2) { prune.run { stops++ } }
            assertEquals(2, stops); assertNull(store.get()); assertFalse(journal.paused); assertFalse(prune.interrupted())
        }
    }
    @Test fun unreadableOldRecordDoesNotNeedDecodingBeforeDeletion() {
        val store = Store(peer).apply { corrupt = true }; val prune = PruneConnection(store, Journal())
        assertThrows(IllegalStateException::class.java) { store.get() }
        prune.run {}; assertNull(store.get()); assertFalse(prune.interrupted())
    }
    @Test fun failedDeletionFencesReconnectAcrossRestartAndCanBeRetried() {
        val store = Store(peer).apply { ignoreDeletion = true }; val journal = Journal()
        var stopped = false
        assertThrows(IllegalStateException::class.java) { PruneConnection(store, journal).run { stopped = true } }
        assertTrue(stopped); assertEquals(peer, store.get()); val restarted = PruneConnection(store, journal)
        assertTrue(restarted.interrupted()); store.ignoreDeletion = false; restarted.run {}
        assertFalse(restarted.interrupted()); assertNull(store.get()); assertFalse(journal.paused)
    }
    @Test fun pruneDropsScannedDevicesAndRetryQueueButNotScanCooldown() {
        val state = DiscoveryState<String>(ReconnectPlan { 0L }); val mac = Mac(peer.address, peer.name)
        state.nearby[mac.address] = mac; state.devices[mac.address] = "stale handle"
        state.plan.begin(mac.address); state.plan.collect(state.nearby.values); repeat(4) { state.plan.backoffMs(); state.budget.start(it.toLong()) }
        state.prune()
        assertTrue(state.nearby.isEmpty()); assertTrue(state.devices.isEmpty()); assertNull(state.plan.next())
        assertEquals(2_000L, state.plan.backoffMs()); assertEquals(30_996L, state.budget.delayAt(4))
    }
}
