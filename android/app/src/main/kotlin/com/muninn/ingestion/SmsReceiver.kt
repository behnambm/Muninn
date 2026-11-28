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
import com.muninn.storage.SmsRecord
import com.muninn.storage.SmsStatus
import com.muninn.storage.SmsStore
import com.muninn.storage.SqliteSmsStore
import java.util.UUID

const val ACTION_SMS_INGESTED = "com.muninn.SMS_INGESTED"

/**
 * Receives incoming SMS, reassembles multipart, filters, classifies OTP, and persists accepted
 * messages to SQLite — synchronously, with no Bluetooth I/O. Rejected messages are left untouched
 * on the phone (Muninn is not the default SMS app).
 */
class SmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        if (context.checkSelfPermission(Manifest.permission.RECEIVE_SMS) != PackageManager.PERMISSION_GRANTED) return
        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
        if (messages.isEmpty()) return
        val accepted = SmsPipeline(SqliteSmsStore(context)).ingest(messages)
        if (accepted) context.sendBroadcast(Intent(ACTION_SMS_INGESTED).setPackage(context.packageName))
    }
}

/** Shared, deterministic decision + persistence logic; the platform bits are the thin receiver. */
class SmsPipeline(
    private val store: SmsStore,
    private val detector: OtpDetector = OtpDetector(),
    private val clock: () -> Long = { System.currentTimeMillis() / 1000 }
) {
    fun ingest(messages: Array<SmsMessage>): Boolean {
        val ordered = messages.sortedBy { it.indexOnIcc }
        val body = ordered.joinToString("") { it.displayMessageBody }
        if (body.isBlank()) return false
        val sender = messages.first().originatingAddress
            ?: messages.first().displayOriginatingAddress
            ?: return false
        val receivedAt = messages.first().timestampMillis / 1000

        val verdict = FilteringEngine(store.rules(), store.defaultMode()).decide(sender, body)
        val otpMode = store.otpMode()
        val otp = if (otpMode == OtpMode.OFF) OtpResult(false, null, 0.0, null) else detector.detect(body)

        if (!IngestionPolicy.shouldForward(verdict, otp, otpMode)) return false

        val now = clock()
        store.insert(
            SmsRecord(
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
        )
        return true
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
