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
    private val transmit: (String) -> Unit
) {
    var inFlightId: String? = null
        private set

    val isBusy get() = inFlightId != null

    fun start() {
        if (inFlightId != null) return
        val next = store.nextQueued(clock()) ?: return
        store.markSending(next.id)
        inFlightId = next.id
        trace(TraceEvent.SMS_SEND)
        transmit(Wire.sms(next.toPayload()))
    }

    fun onLinkLost() {
        inFlightId?.let { store.requeue(it); trace(TraceEvent.SMS_REQUEUE) }
        inFlightId = null
    }

    fun onAck(id: String) {
        if (inFlightId != id) return
        store.acknowledge(id, clock())
        inFlightId = null
        trace(TraceEvent.SMS_ACK)
        start()
    }

    fun onReject(id: String) {
        if (inFlightId != id) return
        store.reject(id)
        inFlightId = null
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
