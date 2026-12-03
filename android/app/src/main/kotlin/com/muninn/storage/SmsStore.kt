package com.muninn.storage

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import com.muninn.filtering.DefaultMode
import com.muninn.filtering.FilterRule
import com.muninn.filtering.MatchType
import com.muninn.filtering.RuleTarget
import com.muninn.filtering.RuleType
import com.muninn.otp.OtpMode
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit

object SmsStatus {
    const val QUEUED = "QUEUED"
    const val SENDING = "SENDING"
    const val ACKNOWLEDGED = "ACKNOWLEDGED"
    const val REJECTED = "REJECTED"
    const val EXPIRED = "EXPIRED"
}

object SettingKeys {
    const val DEFAULT_MODE = "default_mode"      // ALLOWLIST | BLOCKLIST
    const val OTP_MODE = "otp_mode"              // OFF | HIGHLIGHT | OTP_ONLY
    const val RETENTION_DAYS = "retention_days"  // integer; -1 = indefinite
    const val THEME = "theme"                    // SYSTEM | LIGHT | DARK
    const val AUTO_CONNECT = "auto_connect"      // "true" | "false"; default off
    const val SMS_QUEUE_ENABLED = "sms_queue_enabled" // "true" | "false"; default on
    const val KEEP_NOTIFICATION = "keep_notification" // "true" | "false"; default on
}

data class SmsStats(
    val total: Int,
    val queued: Int,
    val delivered: Int,
    val rejected: Int,
    val otp: Int
)

data class SmsRecord(
    val id: String,
    val sender: String,
    val body: String?,
    val receivedAt: Long,
    val isOtp: Boolean,
    val otpCode: String?,
    val status: String,
    val attempts: Int,
    val createdAt: Long,
    val expiresAt: Long?,
    val acknowledgedAt: Long?
)

/** Pure queue state transitions. The SQLite layer only persists what these return. */
object QueuePolicy {
    fun markSending(r: SmsRecord) = r.copy(status = SmsStatus.SENDING, attempts = r.attempts + 1)
    fun acknowledge(r: SmsRecord, now: Long) = r.copy(status = SmsStatus.ACKNOWLEDGED, body = null, otpCode = null, acknowledgedAt = now)
    fun reject(r: SmsRecord) = r.copy(status = SmsStatus.REJECTED, body = null, otpCode = null)
    fun requeue(r: SmsRecord) = r.copy(status = SmsStatus.QUEUED)
    fun expire(r: SmsRecord) = r.copy(status = SmsStatus.EXPIRED, body = null, otpCode = null)
    fun isExpired(r: SmsRecord, now: Long) = r.expiresAt != null && r.expiresAt <= now
    fun isDeliverable(r: SmsRecord) = r.status == SmsStatus.QUEUED
}

interface SmsStore {
    fun insert(record: SmsRecord)
    fun nextQueued(now: Long): SmsRecord?
    fun markSending(id: String)
    fun acknowledge(id: String, now: Long)
    fun reject(id: String)
    fun requeue(id: String)
    /** Delete only undelivered queue rows; acknowledged history metadata remains untouched. */
    fun clearPendingQueue(): Int
    fun pendingCount(): Int
    fun stats(): SmsStats
    fun recent(limit: Int): List<SmsRecord>
    fun rules(): List<FilterRule>
    fun addRule(rule: FilterRule)
    fun updateRule(rule: FilterRule)
    fun deleteRule(id: String)
    fun setting(key: String, default: String): String
    fun setSetting(key: String, value: String)
    fun defaultMode(): DefaultMode
    fun otpMode(): OtpMode
    fun retentionDays(): Int
}

/** SQLite persistence. No external dependencies; messages, rules and settings share one database. */
class SqliteSmsStore(context: Context) : SmsStore {
    private val db = SmsDatabase(context.applicationContext)

    override fun insert(record: SmsRecord) {
        db.writableDatabase.insertWithOnConflict(TABLE_MESSAGES, null, record.toValues(), SQLiteDatabase.CONFLICT_REPLACE)
    }

    override fun nextQueued(now: Long): SmsRecord? {
        val w = db.writableDatabase
        w.execSQL(
            "UPDATE $TABLE_MESSAGES SET status='${SmsStatus.EXPIRED}', body=NULL, otp_code=NULL " +
                "WHERE status='${SmsStatus.QUEUED}' AND expires_at IS NOT NULL AND expires_at <= $now"
        )
        return queryOne(w, "SELECT * FROM $TABLE_MESSAGES WHERE status='${SmsStatus.QUEUED}' ORDER BY received_at ASC, created_at ASC LIMIT 1")
    }

    override fun markSending(id: String) {
        db.writableDatabase.execSQL(
            "UPDATE $TABLE_MESSAGES SET status='${SmsStatus.SENDING}', attempts=attempts+1 WHERE id=? AND status='${SmsStatus.QUEUED}'",
            arrayOf(id)
        )
    }

    override fun acknowledge(id: String, now: Long) {
        val v = ContentValues().apply { put("status", SmsStatus.ACKNOWLEDGED); putNull("body"); putNull("otp_code"); put("acknowledged_at", now) }
        db.writableDatabase.update(TABLE_MESSAGES, v, "id=?", arrayOf(id))
    }

    override fun reject(id: String) {
        val v = ContentValues().apply { put("status", SmsStatus.REJECTED); putNull("body"); putNull("otp_code") }
        db.writableDatabase.update(TABLE_MESSAGES, v, "id=?", arrayOf(id))
    }

    override fun requeue(id: String) {
        val v = ContentValues().apply { put("status", SmsStatus.QUEUED) }
        db.writableDatabase.update(TABLE_MESSAGES, v, "id=? AND status=?", arrayOf(id, SmsStatus.SENDING))
    }

    override fun clearPendingQueue(): Int = db.writableDatabase.delete(
        TABLE_MESSAGES,
        "status IN (?, ?)",
        arrayOf(SmsStatus.QUEUED, SmsStatus.SENDING)
    )

    override fun pendingCount(): Int =
        db.readableDatabase.rawQuery(
            "SELECT COUNT(*) FROM $TABLE_MESSAGES WHERE status IN ('${SmsStatus.QUEUED}','${SmsStatus.SENDING}')", null
        ).use { c -> if (c.moveToFirst()) c.getInt(0) else 0 }

    override fun stats(): SmsStats {
        val r = db.readableDatabase
        fun count(where: String): Int = r.rawQuery("SELECT COUNT(*) FROM $TABLE_MESSAGES WHERE $where", null).use { c ->
            if (c.moveToFirst()) c.getInt(0) else 0
        }
        return SmsStats(
            total = count("1"),
            queued = count("status IN ('${SmsStatus.QUEUED}','${SmsStatus.SENDING}')"),
            delivered = count("status='${SmsStatus.ACKNOWLEDGED}'"),
            rejected = count("status IN ('${SmsStatus.REJECTED}','${SmsStatus.EXPIRED}')"),
            otp = count("is_otp=1")
        )
    }

    /** Message counts per local calendar day for the last [days] days, oldest→newest, zero-filled. */
    fun dailyCounts(days: Int): IntArray {
        val n = DailyBuckets.clampDays(days)
        val zone = ZoneId.systemDefault()
        val now = System.currentTimeMillis() / 1000
        val start = DailyBuckets.windowStartEpochSecond(n, now, zone)
        val received = db.readableDatabase.rawQuery(
            "SELECT received_at FROM $TABLE_MESSAGES WHERE received_at >= $start", null
        ).use { c -> buildList { while (c.moveToNext()) add(c.getLong(0)) } }
        return DailyBuckets.counts(received.toLongArray(), n, now, zone)
    }

    override fun recent(limit: Int): List<SmsRecord> {
        val safe = limit.coerceIn(0, 200)
        return queryList(db.readableDatabase, "SELECT * FROM $TABLE_MESSAGES ORDER BY received_at DESC, created_at DESC LIMIT $safe")
    }

    override fun rules(): List<FilterRule> = queryRules("SELECT * FROM $TABLE_RULES ORDER BY rowid ASC")

    override fun addRule(rule: FilterRule) {
        db.writableDatabase.insertWithOnConflict(TABLE_RULES, null, rule.toValues(), SQLiteDatabase.CONFLICT_REPLACE)
    }

    override fun updateRule(rule: FilterRule) {
        db.writableDatabase.update(TABLE_RULES, rule.toValues(), "id=?", arrayOf(rule.id))
    }

    override fun deleteRule(id: String) {
        db.writableDatabase.delete(TABLE_RULES, "id=?", arrayOf(id))
    }

    override fun setting(key: String, default: String): String =
        db.readableDatabase.rawQuery("SELECT value FROM $TABLE_SETTINGS WHERE key=?", arrayOf(key)).use { c ->
            if (c.moveToFirst()) c.getString(0) else default
        }

    override fun setSetting(key: String, value: String) {
        val v = ContentValues().apply { put("key", key); put("value", value) }
        db.writableDatabase.insertWithOnConflict(TABLE_SETTINGS, null, v, SQLiteDatabase.CONFLICT_REPLACE)
    }

    override fun defaultMode(): DefaultMode =
        if (setting(SettingKeys.DEFAULT_MODE, DefaultMode.BLOCKLIST.name) == DefaultMode.ALLOWLIST.name) DefaultMode.ALLOWLIST else DefaultMode.BLOCKLIST

    override fun otpMode(): OtpMode = when (setting(SettingKeys.OTP_MODE, OtpMode.HIGHLIGHT.name)) {
        OtpMode.OFF.name -> OtpMode.OFF
        OtpMode.OTP_ONLY.name -> OtpMode.OTP_ONLY
        else -> OtpMode.HIGHLIGHT
    }

    override fun retentionDays(): Int = setting(SettingKeys.RETENTION_DAYS, "7").toIntOrNull() ?: 7

    private fun queryOne(w: SQLiteDatabase, sql: String): SmsRecord? = w.rawQuery(sql, null).use { c ->
        if (c.moveToFirst()) c.toRecord() else null
    }

    private fun queryList(w: SQLiteDatabase, sql: String): List<SmsRecord> = w.rawQuery(sql, null).use { c ->
        buildList { while (c.moveToNext()) add(c.toRecord()) }
    }

    private fun queryRules(sql: String): List<FilterRule> = db.readableDatabase.rawQuery(sql, null).use { c ->
        buildList { while (c.moveToNext()) add(c.toRule()) }
    }

    private fun SmsRecord.toValues() = ContentValues().apply {
        put("id", id); put("sender", sender); put("body", body); put("received_at", receivedAt)
        put("is_otp", if (isOtp) 1 else 0); put("otp_code", otpCode); put("status", status)
        put("attempts", attempts); put("created_at", createdAt); put("expires_at", expiresAt); put("acknowledged_at", acknowledgedAt)
    }

    private fun FilterRule.toValues() = ContentValues().apply {
        put("id", id); put("type", type.name); put("target", target.name)
        if (sender == null) putNull("sender_scope") else put("sender_scope", sender)
        put("match_type", matchType.name); put("pattern", pattern); put("enabled", if (enabled) 1 else 0)
    }

    private fun Cursor.toRecord() = SmsRecord(
        id = getString(getColumnIndexOrThrow("id")),
        sender = getString(getColumnIndexOrThrow("sender")),
        body = getStringOrNull("body"),
        receivedAt = getLong(getColumnIndexOrThrow("received_at")),
        isOtp = getInt(getColumnIndexOrThrow("is_otp")) != 0,
        otpCode = getStringOrNull("otp_code"),
        status = getString(getColumnIndexOrThrow("status")),
        attempts = getInt(getColumnIndexOrThrow("attempts")),
        createdAt = getLong(getColumnIndexOrThrow("created_at")),
        expiresAt = getLongOrNull("expires_at"),
        acknowledgedAt = getLongOrNull("acknowledged_at")
    )

    private fun Cursor.toRule() = FilterRule(
        id = getString(getColumnIndexOrThrow("id")),
        type = RuleType.valueOf(getString(getColumnIndexOrThrow("type"))),
        target = RuleTarget.valueOf(getString(getColumnIndexOrThrow("target"))),
        sender = getStringOrNull("sender_scope"),
        matchType = MatchType.valueOf(getString(getColumnIndexOrThrow("match_type"))),
        pattern = getString(getColumnIndexOrThrow("pattern")),
        enabled = getInt(getColumnIndexOrThrow("enabled")) != 0
    )

    private fun Cursor.getStringOrNull(col: String): String? {
        val i = getColumnIndexOrThrow(col); return if (isNull(i)) null else getString(i)
    }

    private fun Cursor.getLongOrNull(col: String): Long? {
        val i = getColumnIndexOrThrow(col); return if (isNull(i)) null else getLong(i)
    }

    private companion object {
        const val TABLE_MESSAGES = "sms_messages"
        const val TABLE_RULES = "filter_rules"
        const val TABLE_SETTINGS = "app_settings"
    }
}

private class SmsDatabase(context: Context) : SQLiteOpenHelper(context, "muninn.db", null, 2) {
    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            "CREATE TABLE sms_messages (" +
                "id TEXT PRIMARY KEY, sender TEXT NOT NULL, body TEXT, received_at INTEGER NOT NULL, " +
                "is_otp INTEGER NOT NULL, otp_code TEXT, status TEXT NOT NULL, attempts INTEGER NOT NULL, " +
                "created_at INTEGER NOT NULL, expires_at INTEGER, acknowledged_at INTEGER)"
        )
        db.execSQL(
            "CREATE TABLE filter_rules (" +
                "id TEXT PRIMARY KEY, type TEXT NOT NULL, target TEXT NOT NULL DEFAULT 'SENDER', sender_scope TEXT, " +
                "match_type TEXT NOT NULL, pattern TEXT NOT NULL, enabled INTEGER NOT NULL)"
        )
        db.execSQL("CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        if (oldVersion < 2) {
            db.execSQL("ALTER TABLE filter_rules ADD COLUMN target TEXT NOT NULL DEFAULT 'SENDER'")
            db.execSQL("ALTER TABLE filter_rules ADD COLUMN sender_scope TEXT")
        }
    }
}

/** Pure, deterministic daily bucketing (no Android APIs) — the unit-testable core of [SqliteSmsStore.dailyCounts]. */
object DailyBuckets {
    /** Coerce a window size to a sane range (1..30). */
    fun clampDays(days: Int): Int = days.coerceIn(1, 30)

    /** First epoch-second of the oldest local calendar day in the window. */
    fun windowStartEpochSecond(days: Int, nowEpochSecond: Long, zone: ZoneId): Long {
        val n = clampDays(days)
        return Instant.ofEpochSecond(nowEpochSecond).atZone(zone).toLocalDate()
            .minusDays((n - 1).toLong())
            .atStartOfDay(zone).toEpochSecond()
    }

    /** Counts per local calendar day, oldest→newest, zero-filled; ignores anything outside the window. */
    fun counts(receivedAtSeconds: LongArray, days: Int, nowEpochSecond: Long, zone: ZoneId): IntArray {
        val n = clampDays(days)
        val result = IntArray(n)
        val today = Instant.ofEpochSecond(nowEpochSecond).atZone(zone).toLocalDate()
        for (seconds in receivedAtSeconds) {
            val day = Instant.ofEpochSecond(seconds).atZone(zone).toLocalDate()
            val age = ChronoUnit.DAYS.between(day, today)
            if (age < 0) continue
            val index = n - 1 - age.toInt()
            if (index >= 0 && index < n) result[index]++
        }
        return result
    }
}
