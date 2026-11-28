package com.muninn

import com.muninn.storage.QueuePolicy
import com.muninn.storage.SmsRecord
import com.muninn.storage.SmsStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class QueuePolicyTest {
    private fun record(status: String = SmsStatus.QUEUED, body: String? = "hello", otp: String? = "123456", expires: Long? = null) =
        SmsRecord("id-1", "Bank", body, 1000L, otp != null, otp, status, 0, 1000L, expires, null)

    @Test fun markSendingIncrementsAttempts() {
        assertEquals(1, QueuePolicy.markSending(record()).attempts)
    }

    @Test fun acknowledgeScrubsBodyAndOtpButKeepsRow() {
        val acked = QueuePolicy.acknowledge(record(), 2000L)
        assertEquals(SmsStatus.ACKNOWLEDGED, acked.status)
        assertNull(acked.body); assertNull(acked.otpCode)
        assertEquals(2000L, acked.acknowledgedAt)
        assertEquals("id-1", acked.id) // row is kept, not deleted
    }

    @Test fun rejectIsPermanentAndScrubs() {
        val rejected = QueuePolicy.reject(record())
        assertEquals(SmsStatus.REJECTED, rejected.status)
        assertNull(rejected.body); assertNull(rejected.otpCode)
        assertFalse(QueuePolicy.isDeliverable(rejected))
    }

    @Test fun requeueReturnsSendingToQueued() {
        val r = QueuePolicy.requeue(QueuePolicy.markSending(record()))
        assertEquals(SmsStatus.QUEUED, r.status)
        assertTrue(QueuePolicy.isDeliverable(r))
    }

    @Test fun expiryUsesConfiguredWindow() {
        val r = record(expires = 1_000_000L)
        assertFalse(QueuePolicy.isExpired(r, 999_999L))
        assertTrue(QueuePolicy.isExpired(r, 1_000_000L))
        assertEquals(SmsStatus.EXPIRED, QueuePolicy.expire(r).status)
        assertNull(QueuePolicy.expire(r).body)
    }

    @Test fun indefiniteRetentionNeverExpires() {
        assertFalse(QueuePolicy.isExpired(record(expires = null), Long.MAX_VALUE))
    }

    @Test fun onlyQueuedIsDeliverable() {
        assertTrue(QueuePolicy.isDeliverable(record(SmsStatus.QUEUED)))
        assertFalse(QueuePolicy.isDeliverable(record(SmsStatus.SENDING)))
        assertFalse(QueuePolicy.isDeliverable(record(SmsStatus.ACKNOWLEDGED)))
        assertFalse(QueuePolicy.isDeliverable(record(SmsStatus.REJECTED)))
        assertFalse(QueuePolicy.isDeliverable(record(SmsStatus.EXPIRED)))
    }
}
