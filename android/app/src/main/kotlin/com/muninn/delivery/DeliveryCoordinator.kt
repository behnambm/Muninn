package com.muninn.delivery

import com.muninn.storage.SmsRecord
import com.muninn.storage.SmsStore
import com.muninn.transport.ble.SmsPayload
import com.muninn.transport.ble.TraceEvent
import com.muninn.transport.ble.Wire

/**
 * Drains the outbound queue one message at a time over an already-authenticated link.
 * Transport-agnostic: it only sees the store and a `transmit` hook. The link owner keeps the
 * one-in-flight invariant by only calling `transmit` when it can actually send, and by calling
 * `onLinkLost` whenever the link drops so an unacknowledged message returns to QUEUED.
 */
internal class DeliveryCoordinator(
    private val store: SmsStore,
    private val clock: () -> Long = { System.currentTimeMillis() / 1000 },
    private val trace: (TraceEvent) -> Unit = {},
    private val queueEnabled: () -> Boolean = { true },
    private val transmit: (String) -> Unit
) {
    var inFlightId: String? = null
        private set
    private var inFlightQueued = false

    val isBusy get() = inFlightId != null

    fun start() {
        if (inFlightId != null || !queueEnabled()) return
        val next = store.nextQueued(clock()) ?: return
        store.markSending(next.id)
        inFlightId = next.id
        inFlightQueued = true
        trace(TraceEvent.SMS_SEND)
        transmit(Wire.sms(next.toPayload()))
    }

    /** Send one newly arrived SMS without persisting it or retrying it if the link is unavailable. */
    fun sendLive(payload: SmsPayload): Boolean {
        if (inFlightId != null) return false
        inFlightId = payload.id
        inFlightQueued = false
        trace(TraceEvent.SMS_SEND)
        transmit(Wire.sms(payload))
        return true
    }

    fun onLinkLost() {
        val id = inFlightId
        if (id != null && inFlightQueued) {
            store.requeue(id)
            trace(TraceEvent.SMS_REQUEUE)
        }
        inFlightId = null
        inFlightQueued = false
    }

    fun onAck(id: String) {
        if (inFlightId != id) return
        if (inFlightQueued) store.acknowledge(id, clock())
        inFlightId = null
        inFlightQueued = false
        trace(TraceEvent.SMS_ACK)
        start()
    }

    fun onReject(id: String) {
        if (inFlightId != id) return
        if (inFlightQueued) store.reject(id)
        inFlightId = null
        inFlightQueued = false
        trace(TraceEvent.SMS_REJECT)
        start()
    }
}

internal fun SmsRecord.toPayload(): SmsPayload = SmsPayload(
    id = id,
    sender = sender,
    body = requireNotNull(body) { "Only QUEUED rows with a body are delivered" },
    receivedAt = receivedAt,
    isOtp = isOtp,
    otpCode = otpCode
)
