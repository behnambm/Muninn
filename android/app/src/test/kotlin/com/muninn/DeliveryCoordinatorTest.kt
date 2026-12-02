package com.muninn

import com.muninn.delivery.DeliveryCoordinator
import com.muninn.ingestion.SmsPipeline
import com.muninn.filtering.DefaultMode
import com.muninn.filtering.FilterRule
import com.muninn.otp.OtpMode
import com.muninn.storage.QueuePolicy
import com.muninn.storage.SettingKeys
import com.muninn.storage.SmsRecord
import com.muninn.storage.SmsStats
import com.muninn.storage.SmsStatus
import com.muninn.storage.SmsStore
import com.muninn.transport.ble.SmsPayload
import com.muninn.transport.ble.Stage
import com.muninn.transport.ble.canTransmitQueuedSms
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DeliveryCoordinatorTest {
    private class MemoryStore : SmsStore {
        val rows = mutableListOf<SmsRecord>()
        var queueEnabled = true
        override fun insert(record: SmsRecord) { rows.add(record) }
        override fun nextQueued(now: Long): SmsRecord? =
            rows.filter { it.status == SmsStatus.QUEUED && !QueuePolicy.isExpired(it, now) }.minByOrNull { it.receivedAt }
        override fun markSending(id: String) { replace(id) { QueuePolicy.markSending(it) } }
        override fun acknowledge(id: String, now: Long) { replace(id) { QueuePolicy.acknowledge(it, now) } }
        override fun reject(id: String) { replace(id) { QueuePolicy.reject(it) } }
        override fun requeue(id: String) { replace(id) { QueuePolicy.requeue(it) } }
        override fun clearPendingQueue(): Int {
            val before = rows.size
            rows.removeAll { it.status == SmsStatus.QUEUED || it.status == SmsStatus.SENDING }
            return before - rows.size
        }
        override fun pendingCount() = rows.count { it.status == SmsStatus.QUEUED || it.status == SmsStatus.SENDING }
        override fun stats() = SmsStats(
            total = rows.size,
            queued = rows.count { it.status == SmsStatus.QUEUED || it.status == SmsStatus.SENDING },
            delivered = rows.count { it.status == SmsStatus.ACKNOWLEDGED },
            rejected = rows.count { it.status == SmsStatus.REJECTED || it.status == SmsStatus.EXPIRED },
            otp = rows.count { it.isOtp }
        )
        override fun recent(limit: Int) = rows.takeLast(limit).reversed()
        override fun rules() = emptyList<FilterRule>()
        override fun addRule(rule: FilterRule) {}
        override fun updateRule(rule: FilterRule) {}
        override fun deleteRule(id: String) {}
        override fun setting(key: String, default: String) =
            if (key == SettingKeys.SMS_QUEUE_ENABLED) queueEnabled.toString() else default
        override fun setSetting(key: String, value: String) {}
        override fun defaultMode() = DefaultMode.BLOCKLIST
        override fun otpMode() = OtpMode.HIGHLIGHT
        override fun retentionDays() = 7
        private fun replace(id: String, f: (SmsRecord) -> SmsRecord) {
            val i = rows.indexOfFirst { it.id == id }; if (i >= 0) rows[i] = f(rows[i])
        }
    }

    private fun record(id: String, receivedAt: Long) =
        SmsRecord(id, "Bank", "body-$id", receivedAt, false, null, SmsStatus.QUEUED, 0, receivedAt, null, null)

    @Test fun drainsNextQueuedRecordWhileCentralRemainsInSendingStage() {
        val store = MemoryStore().apply { insert(record("a", 1)); insert(record("b", 2)); insert(record("c", 3)) }
        val sent = mutableListOf<String>()
        var stage = Stage.READY
        val c = DeliveryCoordinator(store, clock = { 100L }, transmit = { line ->
            assertTrue("the active delivery stage must permit its next queued frame", canTransmitQueuedSms(stage, writesBusy = false))
            sent.add(line)
            stage = Stage.SENDING
        })
        c.start()
        assertEquals(1, sent.size); assertEquals("a", c.inFlightId)
        c.onAck("a")
        assertEquals(2, sent.size); assertEquals("b", c.inFlightId)
        c.onReject("b")
        assertEquals(3, sent.size); assertEquals("c", c.inFlightId)
        c.onAck("c")
        assertFalse(c.isBusy); assertEquals(3, sent.size)
        assertEquals(SmsStatus.ACKNOWLEDGED, store.rows.first { it.id == "a" }.status)
        assertFalse(store.rows.any { it.status == SmsStatus.QUEUED })
        assertFalse(canTransmitQueuedSms(Stage.SENDING, writesBusy = true))
        assertFalse(canTransmitQueuedSms(Stage.APPROVAL, writesBusy = false))
    }

    @Test fun rejectIsPermanentAndMovesOn() {
        val store = MemoryStore().apply { insert(record("a", 1)); insert(record("b", 2)) }
        val c = DeliveryCoordinator(store, clock = { 1L }, transmit = {})
        c.start(); c.onReject("a")
        assertEquals(SmsStatus.REJECTED, store.rows.first { it.id == "a" }.status)
        assertEquals("b", c.inFlightId)
    }

    @Test fun linkLossRequeuesInFlightMessage() {
        val store = MemoryStore().apply { insert(record("a", 1)) }
        val c = DeliveryCoordinator(store, clock = { 1L }, transmit = {})
        c.start(); assertEquals(SmsStatus.SENDING, store.rows[0].status)
        c.onLinkLost()
        assertEquals(SmsStatus.QUEUED, store.rows[0].status)
        assertFalse(c.isBusy)
    }

    @Test fun staleAckForDifferentIdIsIgnored() {
        val store = MemoryStore().apply { insert(record("a", 1)) }
        val c = DeliveryCoordinator(store, clock = { 1L }, transmit = {})
        c.start()
        c.onAck("wrong-id")
        assertEquals("a", c.inFlightId)
        assertEquals(SmsStatus.SENDING, store.rows[0].status)
    }

    @Test fun ingestionQueuesWhenEnabledAndReturnsLiveRecordWithoutPersistingWhenDisabled() {
        val queuedStore = MemoryStore()
        val queued = SmsPipeline(queuedStore, clock = { 200L }).ingest("Bank", "hello", 100L)
        assertTrue(queued?.queued == true)
        assertEquals(1, queuedStore.rows.size)

        val liveStore = MemoryStore().apply { queueEnabled = false }
        val live = SmsPipeline(liveStore, clock = { 200L }).ingest("Bank", "hello", 100L)
        assertTrue(live != null && !live.queued)
        assertTrue(liveStore.rows.isEmpty())
        assertEquals("hello", live?.record?.body)
    }

    @Test fun disabledQueuePausesBacklogUntilReenabled() {
        val store = MemoryStore().apply { insert(record("a", 1)); insert(record("b", 2)) }
        val sent = mutableListOf<String>()
        store.queueEnabled = false
        val c = DeliveryCoordinator(store, queueEnabled = { store.queueEnabled }, transmit = { sent.add(it) })

        c.start()
        assertTrue(sent.isEmpty())
        assertEquals(2, store.pendingCount())

        store.queueEnabled = true
        c.start()
        assertEquals(1, sent.size)
        assertEquals("a", c.inFlightId)

        store.queueEnabled = false
        c.onAck("a")
        assertEquals(1, sent.size)
        assertEquals(SmsStatus.QUEUED, store.rows.first { it.id == "b" }.status)

        store.queueEnabled = true
        c.start()
        assertEquals(2, sent.size)
        assertEquals("b", c.inFlightId)
    }

    @Test fun clearingQueueRemovesOnlyPendingRows() {
        val store = MemoryStore().apply {
            insert(record("queued", 1))
            insert(record("sending", 2).copy(status = SmsStatus.SENDING))
            insert(record("delivered", 3).copy(status = SmsStatus.ACKNOWLEDGED, body = null))
        }
        assertEquals(2, store.clearPendingQueue())
        assertEquals(listOf("delivered"), store.rows.map { it.id })
        assertEquals(0, store.pendingCount())
    }

    @Test fun liveOnlySmsIsNeverPersistedOrRequeued() {
        val store = MemoryStore()
        val sent = mutableListOf<String>()
        val c = DeliveryCoordinator(store, queueEnabled = { false }, transmit = { sent.add(it) })
        val payload = SmsPayload("live-id", "Bank", "code 123456", 10L, true, "123456")

        assertTrue(c.sendLive(payload))
        assertEquals("live-id", c.inFlightId)
        assertFalse(c.sendLive(payload))
        assertTrue(store.rows.isEmpty())
        c.onLinkLost()
        assertFalse(c.isBusy)
        assertTrue(store.rows.isEmpty())
        assertEquals(1, sent.size)
    }

    @Test fun expiredRowIsSkipped() {
        val store = MemoryStore().apply { insert(record("expired", 1).copy(expiresAt = 1L)); insert(record("fresh", 2)) }
        val c = DeliveryCoordinator(store, clock = { 100L }, transmit = {})
        c.start()
        assertEquals("fresh", c.inFlightId)
    }
}
