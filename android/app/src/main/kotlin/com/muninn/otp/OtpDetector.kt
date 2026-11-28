package com.muninn.otp

enum class OtpMode { OFF, HIGHLIGHT, OTP_ONLY }

data class OtpResult(
    val isOtp: Boolean,
    val code: String?,
    val confidence: Double,
    val matchedRule: String?
)

/**
 * Local, rule-based OTP classification. No cloud, no LLM. Conservative: a numeric run alone is
 * never an OTP — an authentication phrase must also be present, so account numbers, phone numbers
 * and transaction IDs are not misclassified.
 */
class OtpDetector {
    private val phrases = listOf(
        // English
        "verification code", "verification", "one-time password", "one time password", "otp",
        "login code", "security code", "confirmation code", "access code", "activation code",
        "authentication code", "auth code", "passcode", "two-factor authentication", "2fa code",
        "code",
        // Farsi / Persian (normalized: Yeh U+06CC, Kaf U+06A9)
        "رمز تایید", "رمز تأیید", "کد تایید", "کد تأیید", "رمز یکبار مصرف", "رمز یکبارمصرف",
        "رمز عبور یکبار مصرف", "کد ورود", "کد امنیتی", "کد فعالسازی", "کد فعال سازی", "کد تائید",
        "رمز"
    )

    fun detect(body: String): OtpResult {
        val normalized = normalize(body)
        val code = CODE.find(normalized)?.value
        val phrase = phrases.firstOrNull { normalized.contains(it) }
        return if (code != null && phrase != null) {
            OtpResult(isOtp = true, code = code, confidence = if (code.length == 6) 0.96 else 0.85, matchedRule = phrase)
        } else {
            OtpResult(isOtp = false, code = null, confidence = 0.0, matchedRule = null)
        }
    }

    private fun normalize(s: String): String = s.lowercase()
        .replace('\u064A', '\u06CC') // Arabic Yeh -> Persian Yeh
        .replace('\u0643', '\u06A9') // Arabic Kaf -> Persian Kaf

    private companion object {
        // Standalone 4-8 digit run (leading zeros preserved), not part of a longer number.
        val CODE = Regex("(?<![0-9])[0-9]{4,8}(?![0-9])")
    }
}
