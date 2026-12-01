package com.muninn.transport.ble

import java.time.Instant

/** Deliberately no API for free text, exceptions, byte arrays, device addresses or protocol payloads. */
internal enum class PairTap { PROCEED, ENVIRONMENT_BLOCKED, ALREADY_PAIRED, LINK_IN_PROGRESS, STALE_SCAN_ROW }
internal fun pairTapDecision(available: Boolean, saved: Boolean, linked: Boolean, freshRow: Boolean) = when {
    !available -> PairTap.ENVIRONMENT_BLOCKED
    saved -> PairTap.ALREADY_PAIRED
    linked -> PairTap.LINK_IN_PROGRESS
    !freshRow -> PairTap.STALE_SCAN_ROW
    else -> PairTap.PROCEED
}
internal enum class TraceEvent {
    START, STORE_LOAD, VIEW_ATTACHED, FOREGROUND, ENVIRONMENT, PERMISSION_REQUEST, PERMISSION_RESULT,
    STAGE, TIMEOUT_ARMED, TIMEOUT, RETRY_SCHEDULED, SCAN_START, SCAN_ACCEPTED, SCAN_RESULT, SCAN_STOP,
    SCAN_FAILURE, PAIR_CLICK, PAIR_TAP, SELECT, CONNECT_GATT, CONNECT_RETURN, LINK_CALLBACK, SERVICES_START, SERVICES_CALLBACK,
    SERVICE_CHANGED, HINT_READ_START, HINT_READ_CALLBACK, HINT_RESULT, SCHEMA_FALLBACK, LOCAL_NOTIFY,
    CCCD_START, CCCD_CALLBACK, BOND_CHANGE, FRAME_TX, WRITE_START, WRITE_RESULT, WRITE_CALLBACK,
    NOTIFY_FRAGMENT, FRAME_RX, STORAGE_FAILURE, FAILURE, STALE_CALLBACK, CLEANUP, DISCONNECT, RETRY_NOW,
    PRUNE_REQUEST, PRUNE_DONE, PRUNE_INCOMPLETE, CLOSED, SMS_SEND, SMS_ACK, SMS_REJECT, SMS_REQUEUE,
    QR_PAIR_START
}
internal enum class Field {
    STAGE, FROM, TO, VISIBLE, SAVED, PENDING, READABLE, PAUSED, ATTACHED, SCAN_PERMISSION, CONNECT_PERMISSION,
    RADIO, RADIO_NAME, MODE, DELAY_MS, COUNT, RETURNED, STATUS, STATUS_NAME, STATE, STATE_NAME,
    SERVICE, RX_WRITE, TX_NOTIFY, HINT_READ, CCCD, CURRENT, PREVIOUS, BOND, OLD_BOND, BYTES,
    TYPE, CHUNK, EXPECTED, RESULT, CALLBACK, REASON, SCAN_ID, WAITING_WRITE_ACK
}
internal class TraceFields {
    private val fields = StringBuilder()
    private fun add(key: Field, value: String) { fields.append(' ').append(key.name.lowercase()).append('=').append(value) }
    fun n(key: Field, value: Number) = add(key, value.toLong().toString())
    fun b(key: Field, value: Boolean) = add(key, value.toString())
    fun e(key: Field, value: Enum<*>) = add(key, value.name)
    fun advertisedLabel(name: String?) { if (name != null && LABEL.matches(name)) fields.append(" advertised_label=").append(name.uppercase()) }
    override fun toString() = fields.toString()
    private companion object { val LABEL = Regex("M-[0-9A-Fa-f]{4}") }
}
internal enum class Fault {
    APPROVAL_INVALID, CCCD_NOT_STARTED, DISCOVERY_NOT_STARTED, HINT_CALLBACK_FAILED,
    HINT_MISMATCH, HINT_NOT_STARTED, ILLEGAL_STATE, INVALID_PONG,
    INVALID_RECEIPT, INVALID_RECORD, LEASE_EXPIRED, LINK_LOST,
    LOCAL_NOTIFY_FAILED, MISSING_HINT, MISSING_SERVICE_OR_CAPABILITIES, NO_CCCD,
    OPEN_FAILED, PAIR_DENIED, PEER_BUSY, PEER_NOT_AVAILABLE_FOR_FIRST_PAIR,
    PEER_UNPAIRED, PERMISSION, PROOF_MISMATCH, RADIO_ABSENT,
    RADIO_UNAVAILABLE, RESUME_DENIED, ROUTE_INVALID, SCANNER_ABSENT,
    SCANNER_STOPPED, SCAN_CALLBACK_FAILED, SECURITY_EXCEPTION, SERVICE_CHANGED,
    SUBSCRIBE_CALLBACK_FAILED, TIMEOUT, UNEXPECTED_RECORD, WRITE_CALLBACK_FAILED,
    WRITE_NOT_STARTED
}
internal enum class Symbol {
    UNKNOWN, SUCCESS, FAILURE, PERSONAL, RECOVERY, UNPAIRED, MATCH, MISMATCH, SKIPPED, BLOCKED,
    DISCONNECTED, CONNECTING, CONNECTED, DISCONNECTING, NONE, BONDING, BONDED, OFF, TURNING_ON, ON, TURNING_OFF,
    INVALID_HANDLE, READ_NOT_PERMITTED, WRITE_NOT_PERMITTED, INSUFFICIENT_AUTHENTICATION, REQUEST_NOT_SUPPORTED,
    INVALID_OFFSET, INSUFFICIENT_AUTHORIZATION, INVALID_ATTRIBUTE_LENGTH, INSUFFICIENT_ENCRYPTION,
    GATT_ERROR, CONNECTION_CONGESTED, GATT_FAILURE, CONNECTION_TIMEOUT, PEER_TERMINATED, LOCAL_HOST_TERMINATED,
    FAILED_TO_ESTABLISH, ALREADY_STARTED, REGISTRATION_FAILED, INTERNAL_ERROR, UNSUPPORTED, NO_RESOURCES, TOO_FREQUENT,
    BLUETOOTH_NOT_ENABLED, NOT_BONDED, NOT_CONNECTED, MISSING_CONNECT_PERMISSION, PROFILE_SERVICE_NOT_BOUND, NOT_ALLOWED, BUSY,
    PAIR, PROBE, RESUME, PING, TEST, OK, CHALLENGE, DENY, UNPAIRED_REPLY, EXPIRED, RECEIVED, PONG,
    SMS, ACK, REJECT, BLOCK, BLOCK_FAILED, NOISE
}
internal object TraceCodes {
    fun gatt(n: Int, link: Boolean = false): Symbol = when (n) {
        0 -> Symbol.SUCCESS; 1 -> Symbol.INVALID_HANDLE; 2 -> Symbol.READ_NOT_PERMITTED; 3 -> Symbol.WRITE_NOT_PERMITTED
        5 -> Symbol.INSUFFICIENT_AUTHENTICATION; 6 -> Symbol.REQUEST_NOT_SUPPORTED; 7 -> Symbol.INVALID_OFFSET
        8 -> if (link) Symbol.CONNECTION_TIMEOUT else Symbol.INSUFFICIENT_AUTHORIZATION
        13 -> Symbol.INVALID_ATTRIBUTE_LENGTH; 15 -> Symbol.INSUFFICIENT_ENCRYPTION
        19 -> Symbol.PEER_TERMINATED; 22 -> Symbol.LOCAL_HOST_TERMINATED; 62 -> Symbol.FAILED_TO_ESTABLISH
        133 -> Symbol.GATT_ERROR; 143 -> Symbol.CONNECTION_CONGESTED; 147 -> Symbol.CONNECTION_TIMEOUT; 257 -> Symbol.GATT_FAILURE; else -> Symbol.UNKNOWN
    }
    // BluetoothStatusCodes used synchronously by Android 13+; NOT GATT callback statuses.
    fun initiation(n: Int) = when(n) { 0 -> Symbol.SUCCESS; 1 -> Symbol.BLUETOOTH_NOT_ENABLED; 2 -> Symbol.NOT_ALLOWED; 3 -> Symbol.NOT_BONDED; 6 -> Symbol.MISSING_CONNECT_PERMISSION; 9 -> Symbol.PROFILE_SERVICE_NOT_BOUND; 200 -> Symbol.NOT_ALLOWED; 201 -> Symbol.BUSY; else -> Symbol.UNKNOWN }
    fun scan(n: Int) = when(n) { 1 -> Symbol.ALREADY_STARTED; 2 -> Symbol.REGISTRATION_FAILED; 3 -> Symbol.INTERNAL_ERROR; 4 -> Symbol.UNSUPPORTED; 5 -> Symbol.NO_RESOURCES; 6 -> Symbol.TOO_FREQUENT; else -> Symbol.UNKNOWN }
    fun bond(n: Int) = when(n) { 10 -> Symbol.NONE; 11 -> Symbol.BONDING; 12 -> Symbol.BONDED; else -> Symbol.UNKNOWN }
    fun radio(n: Int) = when(n) { 10 -> Symbol.OFF; 11 -> Symbol.TURNING_ON; 12 -> Symbol.ON; 13 -> Symbol.TURNING_OFF; else -> Symbol.UNKNOWN }
    fun link(n: Int) = when(n) { 0 -> Symbol.DISCONNECTED; 1 -> Symbol.CONNECTING; 2 -> Symbol.CONNECTED; 3 -> Symbol.DISCONNECTING; else -> Symbol.UNKNOWN }
    fun record(line: String) = when {
        line.startsWith("CHALLENGE ") -> Symbol.CHALLENGE
        line.startsWith("SMS ") -> Symbol.SMS
        line.startsWith("ACK ") -> Symbol.ACK
        line.startsWith("REJECT ") -> Symbol.REJECT
        line.startsWith("BLOCK_FAILED ") -> Symbol.BLOCK_FAILED
        line.startsWith("BLOCKED ") -> Symbol.BLOCKED
        line.startsWith("BLOCK ") -> Symbol.BLOCK
        else -> when(line) { "OK"->Symbol.OK; "DENY"->Symbol.DENY; "UNPAIRED"->Symbol.UNPAIRED_REPLY; "EXPIRED"->Symbol.EXPIRED; "BUSY"->Symbol.BUSY; "RECEIVED"->Symbol.RECEIVED; "PONG"->Symbol.PONG; else->Symbol.UNKNOWN }
    }
}
/** Bounded chronological tail plus one pinned failure window. Automatic retries cannot replace that window. */
internal class ConnectionTrace(private val wall: () -> Long, private val elapsed: () -> Long, private val capacity: Int = 512) {
    private data class Row(val seq: Long, val text: String)
    private val origin = elapsed(); private var seq = 0L; private var serial = 0L
    private val tail = ArrayDeque<Row>(); private var pinned = emptyList<Row>(); private var manual = false
    private var attempt = 0L
    init { require(capacity > 0) }
    fun begin(userSelected: Boolean): Long { attempt = ++serial; manual = userSelected; return attempt }
    fun add(event: TraceEvent, id: Long = attempt, details: TraceFields.() -> Unit = {}) {
        val fields = TraceFields().apply(details); val index = ++seq
        if(tail.size == capacity) tail.removeFirst()
        tail.addLast(Row(index,"${Instant.ofEpochMilli(wall())} +${(elapsed()-origin).coerceAtLeast(0)}ms seq=$index attempt=$id event=${event.name}$fields"))
    }
    fun pinFailure() { if (manual || pinned.isEmpty()) pinned = tail.takeLast(minOf(capacity,80)); manual = false }
    fun snapshot(version: String?, build: Long, api: Int): String = buildString {
        append("Muninn Android BLE diagnostics v1 | version=").append(version?.takeIf { Regex("[0-9]+(?:\\.[0-9]+){1,3}").matches(it) } ?: "unknown")
        append(" build=$build Android_API=$api | UTC + monotonic ms | RAM only\n")
        val rows = (pinned + tail).distinctBy { it.seq }.sortedBy { it.seq }
        append("events=$seq retained=${rows.size} omitted=${seq-rows.size} pinned_failure_end=${pinned.lastOrNull()?.seq ?: "none"}\n")
        var previous = 0L
        for(row in rows) { if(row.seq>previous+1) append("… ${row.seq-previous-1} older events omitted …\n"); append(row.text).append('\n'); previous=row.seq }
    }
}
