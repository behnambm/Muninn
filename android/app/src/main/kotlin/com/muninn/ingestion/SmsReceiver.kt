@file:Suppress("DEPRECATION")
package com.muninn.ingestion

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.Telephony
import android.telephony.SmsMessage
import com.muninn.filtering.FilteringEngine
import com.muninn.filtering.FilterVerdict
import com.muninn.otp.OtpDetector
import com.muninn.otp.OtpMode
import com.muninn.otp.OtpResult
import com.muninn.storage.SettingKeys
import com.muninn.storage.SmsRecord
import com.muninn.storage.SmsStatus
import com.muninn.storage.SmsStore
import com.muninn.storage.SqliteSmsStore
import java.util.UUID

const val ACTION_SMS_INGESTED = "com.muninn.SMS_INGESTED"
const val ACTION_SMS_LIVE_ONLY = "com.muninn.SMS_LIVE_ONLY"
internal const val EXTRA_SMS_ID = "com.muninn.extra.SMS_ID"
internal const val EXTRA_SMS_SENDER = "com.muninn.extra.SMS_SENDER"
internal const val EXTRA_SMS_BODY = "com.muninn.extra.SMS_BODY"
internal const val EXTRA_SMS_RECEIVED_AT = "com.muninn.extra.SMS_RECEIVED_AT"
internal const val EXTRA_SMS_IS_OTP = "com.muninn.extra.SMS_IS_OTP"
internal const val EXTRA_SMS_OTP_CODE = "com.muninn.extra.SMS_OTP_CODE"

/** A filtered SMS is either persisted for queueing or passed to the live-only transport path. */
data class SmsIngestionResult(val record: SmsRecord, val queued: Boolean)

/**
 * Receives incoming SMS, reassembles multipart, filters and classifies accepted messages. When
 * queueing is enabled, accepted messages persist before the receiver returns. With queueing off,
 * the accepted record is returned for an immediate-only send and is never written to the store.
 */
class SmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        if (context.checkSelfPermission(Manifest.permission.RECEIVE_SMS) != PackageManager.PERMISSION_GRANTED) return
        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
        if (messages.isEmpty()) return
        val result = SmsPipeline(SqliteSmsStore(context)).ingest(messages) ?: return
        val event = Intent(if (result.queued) ACTION_SMS_INGESTED else ACTION_SMS_LIVE_ONLY)
            .setPackage(context.packageName)
        if (!result.queued) {
            event.putExtra(EXTRA_SMS_ID, result.record.id)
            event.putExtra(EXTRA_SMS_SENDER, result.record.sender)
            event.putExtra(EXTRA_SMS_BODY, result.record.body)
            event.putExtra(EXTRA_SMS_RECEIVED_AT, result.record.receivedAt)
            event.putExtra(EXTRA_SMS_IS_OTP, result.record.isOtp)
            event.putExtra(EXTRA_SMS_OTP_CODE, result.record.otpCode)
        }
        context.sendBroadcast(event)
    }
}

/// Shared, deterministic decision + routing logic; platform code handles the live-only broadcast.
class SmsPipeline(
    private val store: SmsStore,
    private val detector: OtpDetector = OtpDetector(),
    private val clock: () -> Long = { System.currentTimeMillis() / 1000 }
) {
    fun ingest(messages: Array<SmsMessage>): SmsIngestionResult? {
        val ordered = messages.sortedBy { it.indexOnIcc }
        val body = ordered.joinToString("") { it.displayMessageBody }
        if (body.isBlank()) return null
        val sender = messages.first().originatingAddress
            ?: messages.first().displayOriginatingAddress
            ?: return null
        return ingest(sender, body, messages.first().timestampMillis / 1000)
    }

    /** Pure-input overload for the decision pipeline; a false queue setting never writes SMS data. */
    internal fun ingest(sender: String, body: String, receivedAt: Long): SmsIngestionResult? {
        if (sender.isBlank() || body.isBlank()) return null
        val verdict = FilteringEngine(store.rules(), store.defaultMode()).decide(sender, body)
        val otpMode = store.otpMode()
        val otp = if (otpMode == OtpMode.OFF) OtpResult(false, null, 0.0, null) else detector.detect(body)
        if (!IngestionPolicy.shouldForward(verdict, otp, otpMode)) return null

        val now = clock()
        val record = SmsRecord(
            id = UUID.randomUUID().toString(),
            sender = sender,
            body = body,
            receivedAt = receivedAt,
            isOtp = otp.isOtp,
            otpCode = otp.code,
            status = SmsStatus.QUEUED,
            attempts = 0,
            createdAt = now,
            expiresAt = IngestionPolicy.expiry(receivedAt, store.retentionDays()),
            acknowledgedAt = null
        )
        // Preserve historical behavior by default. With queueing off, the caller receives this
        // record only for an immediate transmission; it is never persisted or retried.
        val queued = store.setting(SettingKeys.SMS_QUEUE_ENABLED, "true") != "false"
        if (queued) store.insert(record)
        return SmsIngestionResult(record, queued)
    }
}

/** Pure cross-cutting policy between filtering and OTP-only mode, plus retention expiry. */
object IngestionPolicy {
    fun shouldForward(verdict: FilterVerdict, otp: OtpResult, otpMode: OtpMode): Boolean = when (verdict) {
        FilterVerdict.REJECT_BLOCK, FilterVerdict.REJECT_REQUIRE, FilterVerdict.REJECT_DEFAULT -> false
        FilterVerdict.ACCEPT_EXPLICIT_ALLOW -> true // explicit allow always forwards, even in OTP-only
        FilterVerdict.ACCEPT_DEFAULT -> !(otpMode == OtpMode.OTP_ONLY && !otp.isOtp)
    }

    fun expiry(receivedAt: Long, retentionDays: Int): Long? =
        if (retentionDays < 0) null else receivedAt + retentionDays * 86_400L
}
