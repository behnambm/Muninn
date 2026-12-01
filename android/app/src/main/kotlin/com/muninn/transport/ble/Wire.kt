package com.muninn.transport.ble

import java.security.SecureRandom
import java.util.Base64
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.Mac as Hmac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

internal data class SmsPayload(
    val id: String,
    val sender: String,
    val body: String,
    val receivedAt: Long,
    val isOtp: Boolean,
    val otpCode: String?
)

internal data class SmsReject(val id: String, val code: String)

internal object Wire {
    private val UUID_PART = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
    private val ACK = Regex("ACK ($UUID_PART)")
    private val REJECT = Regex("REJECT ($UUID_PART) (INVALID|VERSION|OVERSIZE)")

    fun newToken(): String = ByteArray(16).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) }
    fun pair(token: String, phone: String): String {
        require(token.matches(Regex("[0-9a-f]{32}")))
        return "PAIR $token ${Base64.getEncoder().encodeToString(phone.toByteArray(Charsets.UTF_8))}"
    }
    fun chunks(line: String): List<ByteArray> {
        require(line.isNotEmpty() && line.all { it.code in 32..126 })
        return (line + "\n").toByteArray(Charsets.US_ASCII).asList().chunked(20).map { it.toByteArray() }
    }

    /**
     * One SMS envelope as `SMS <base64-padded JSON>` (ASCII, chunkable by the existing Outbox).
     * The JSON is built directly (not via org.json) so the encoder is also usable in offline JVM
     * unit tests, where the Android `org.json` classes are stubbed.
     */
    fun sms(p: SmsPayload): String {
        val sb = StringBuilder(64)
        sb.append("{\"v\":1")
        sb.append(",\"id\":\"").append(jsonEscape(p.id)).append('"')
        sb.append(",\"sender\":\"").append(jsonEscape(p.sender)).append('"')
        sb.append(",\"body\":\"").append(jsonEscape(p.body)).append('"')
        sb.append(",\"received_at\":").append(p.receivedAt)
        sb.append(",\"is_otp\":").append(p.isOtp)
        sb.append(",\"otp_code\":").append(if (p.otpCode == null) "null" else "\"" + jsonEscape(p.otpCode) + "\"")
        sb.append('}')
        return "SMS " + Base64.getEncoder().encodeToString(sb.toString().toByteArray(Charsets.UTF_8))
    }

    private fun jsonEscape(s: String): String {
        val out = StringBuilder(s.length)
        for (c in s) when (c) {
            '"' -> out.append("\\\"")
            '\\' -> out.append("\\\\")
            '\n' -> out.append("\\n")
            '\r' -> out.append("\\r")
            '\t' -> out.append("\\t")
            '\b' -> out.append("\\b")
            '\u000C' -> out.append("\\f")
            else -> if (c < ' ') out.append("\\u%04x".format(c.code)) else out.append(c)
        }
        return out.toString()
    }

    fun parseAck(line: String): String? = ACK.matchEntire(line)?.groupValues?.get(1)

    fun parseReject(line: String): SmsReject? = REJECT.matchEntire(line)?.let { SmsReject(it.groupValues[1], it.groupValues[2]) }

    /** `BLOCK <b64-sender>` — Mac asks Android to add an EXACT sender block rule. */
    fun block(sender: String): String = blockCommand("BLOCK", sender)

    /** `BLOCKED <b64-sender>` — Android confirms the sender was (already) blocked. */
    fun blocked(sender: String): String = blockCommand("BLOCKED", sender)

    /** `BLOCK_FAILED <b64-sender>` — Android could not add the block rule. */
    fun blockFailed(sender: String): String = blockCommand("BLOCK_FAILED", sender)

    fun parseBlock(line: String): String? = parseBlockCommand(line, "BLOCK")
    fun parseBlocked(line: String): String? = parseBlockCommand(line, "BLOCKED")
    fun parseBlockFailed(line: String): String? = parseBlockCommand(line, "BLOCK_FAILED")

    private fun blockCommand(verb: String, sender: String): String =
        "$verb " + Base64.getEncoder().encodeToString(sender.toByteArray(Charsets.UTF_8))

    private fun parseBlockCommand(line: String, verb: String): String? {
        if (!line.startsWith("$verb ")) return null
        return try { String(Base64.getDecoder().decode(line.substring(verb.length + 1)), Charsets.UTF_8) } catch (_: Exception) { null }
    }
}

private val NONCE = Regex("[0-9a-f]{32}")
private val CHALLENGE = Regex("CHALLENGE ([0-9a-f]{32}) ([0-9a-f]{64})")
private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
private fun String.unhex() = chunked(2).map { it.toInt(16).toByte() }.toByteArray()
private fun authenticate(token: String, text: String): ByteArray {
    require(NONCE.matches(token))
    return Hmac.getInstance("HmacSHA256").run {
        init(SecretKeySpec(token.unhex(), "HmacSHA256")); doFinal(text.toByteArray(Charsets.UTF_8))
    }
}

/** Read before touching the write/notify characteristics. A hint never authenticates a session. */
internal object ResumeHint {
    fun match(token: String, value: ByteArray): Boolean {
        if (value.size != 17 || value.first() != 1.toByte()) return false
        val tag = authenticate(token, "muninn-hint-v1|" + value.copyOfRange(1, 9).hex())
        return MessageDigest.isEqual(tag.copyOf(8), value.copyOfRange(9, 17))
    }
}

/**
 * Application-layer AEAD for the post-authentication BLE session.
 *
 * AES-256-GCM (NIST SP 800-38D) with a fresh 96-bit nonce per record, and a per-session key derived
 * from the pairing token and resume nonces via HKDF-SHA256 (RFC 5869). The AAD binds a ciphertext to
 * its direction so a frame from one side can never be reflected back as a valid frame for the other.
 *
 * Wire form: `E <standard-base64( nonce12 || ciphertext || tag16 )>`. This is pure ASCII, so it flows
 * through the existing ≤20-byte chunking and LF record framing unchanged. It protects the link only;
 * message storage is not affected.
 */
internal object RecordCipher {
    const val PREFIX = "E "
    val AAD_ANDROID_TO_MAC = "muninn-record-v1|android->mac".toByteArray(Charsets.UTF_8)
    val AAD_MAC_TO_ANDROID = "muninn-record-v1|mac->android".toByteArray(Charsets.UTF_8)
    private val INFO = "muninn-session-v1".toByteArray(Charsets.UTF_8)

    /** Resume supplies both nonces; first pairing supplies neither (salt is 32 zero bytes). */
    fun deriveSessionKey(tokenHex: String, androidNonceHex: String?, macNonceHex: String?): ByteArray {
        val ikm = tokenHex.unhex()
        val salt = if (androidNonceHex != null && macNonceHex != null) {
            macNonceHex.unhex() + androidNonceHex.unhex()
        } else ByteArray(32)
        return hkdf(ikm, salt, INFO)
    }

    fun encrypt(key: ByteArray, aad: ByteArray, record: String): String {
        val nonce = ByteArray(12).also(SecureRandom()::nextBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad)
        val sealed = cipher.doFinal(record.toByteArray(Charsets.UTF_8))
        return PREFIX + Base64.getEncoder().encodeToString(nonce + sealed)
    }

    /** Returns null (never throws) on any malformed, oversized, or tampered input. */
    fun decrypt(key: ByteArray, aad: ByteArray, framed: String): String? {
        if (!framed.startsWith(PREFIX)) return null
        return try {
            val raw = Base64.getDecoder().decode(framed.substring(PREFIX.length))
            require(raw.size >= 28)
            val nonce = raw.copyOfRange(0, 12)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
            cipher.updateAAD(aad)
            String(cipher.doFinal(raw, 12, raw.size - 12), Charsets.UTF_8)
        } catch (_: Exception) { null }
    }

    /** Bootstrap records may be plaintext only before an authenticated session exists. */
    fun openInbound(key: ByteArray?, aad: ByteArray, framed: String): String? =
        if (framed.startsWith(PREFIX)) key?.let { decrypt(it, aad, framed) }
        else if (key == null) framed else null

    private fun hkdf(ikm: ByteArray, salt: ByteArray, info: ByteArray): ByteArray {
        val prk = hmac(salt, ikm)
        return hmac(prk, info + 1.toByte()) // L=32 needs only the first expansion block
    }

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
        Hmac.getInstance("HmacSHA256").run { init(SecretKeySpec(key, "HmacSHA256")); doFinal(data) }
}

/** Per-link proof. Nothing returned by this object contains the stored token. */
internal class ResumeHandshake(private val token: String, private val androidNonce: String = Wire.newToken()) {
    private enum class Step { NEW, PROBED, PROVED, USED }
    private var step = Step.NEW
    /** Derived once the server proof verifies; non-null exactly when the peer proved it holds the token. */
    var sessionKey: ByteArray? = null
        private set
    init { require(NONCE.matches(token) && NONCE.matches(androidNonce)) }
    fun probe(): String { check(step == Step.NEW); step = Step.PROBED; return "PROBE $androidNonce" }
    fun respond(challenge: String): String? {
        if (step != Step.PROBED) { step = Step.USED; return null }; step = Step.USED
        val match = CHALLENGE.matchEntire(challenge) ?: return null
        val (macNonce, supplied) = match.destructured
        val suffix = "|$androidNonce|$macNonce"
        if (!MessageDigest.isEqual(authenticate(token, "muninn-resume-v1|server$suffix"), supplied.unhex())) return null
        step = Step.PROVED
        sessionKey = RecordCipher.deriveSessionKey(token, androidNonce, macNonce)
        return "RESUME " + authenticate(token, "muninn-resume-v1|client$suffix").hex()
    }
    fun accept(line: String): Boolean {
        val ok = step == Step.PROVED && line == "OK"; step = Step.USED; return ok
    }
}

/** Notifications can split any ASCII record, including immediately before LF. */
internal class Lines {
    private val partial = StringBuilder()
    fun feed(chunk: ByteArray): List<String> = buildList {
        require(chunk.size in 1..20)
        for (b in chunk) when (val c = b.toInt()) {
            10 -> { require(partial.isNotEmpty()); add(partial.toString()); partial.clear() }
            in 32..126 -> { require(partial.length < 24576); partial.append(c.toChar()) }
            else -> throw IllegalArgumentException("Invalid record")
        }
    }
}

internal enum class Phase { PAIRING, READY, TESTING, CLOSED }
internal enum class Reply { ACCEPTED, DENIED, BUSY, RECEIVED, INVALID }
internal class Session {
    var phase = Phase.PAIRING
        private set
    fun test(): Boolean {
        if (phase != Phase.READY) return false
        phase = Phase.TESTING
        return true
    }
    fun reply(record: String): Reply {
        val result = when {
            phase == Phase.PAIRING && record == "OK" -> Reply.ACCEPTED
            phase == Phase.PAIRING && record == "DENY" -> Reply.DENIED
            phase == Phase.PAIRING && record == "BUSY" -> Reply.BUSY
            phase == Phase.TESTING && record == "RECEIVED" -> Reply.RECEIVED
            else -> Reply.INVALID
        }
        phase = if (result in setOf(Reply.ACCEPTED, Reply.RECEIVED)) Phase.READY else Phase.CLOSED
        return result
    }
}

/** Acknowledgement is the only operation that releases the next chunk. */
internal class Outbox {
    private val pending = ArrayDeque<ByteArray>()
    val busy get() = pending.isNotEmpty()
    private var early: String? = null
    /** Android can deliver the peer's reply before the final onCharacteristicWrite callback. */
    fun receive(record: String): String? {
        if (!busy) return record
        require(pending.size == 1 && early == null) { "Reply before final write or duplicate reply" }
        early = record; return null
    }
    fun takeReply(): String? { check(!busy); return early.also { early = null } }
    fun begin(line: String): ByteArray { check(!busy && early == null); pending.addAll(Wire.chunks(line)); return pending.first() }
    fun acknowledge(): ByteArray? { check(busy); pending.removeFirst(); return pending.firstOrNull() }
}
