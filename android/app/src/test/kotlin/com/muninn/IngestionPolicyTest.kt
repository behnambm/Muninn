package com.muninn

import com.muninn.filtering.FilterVerdict
import com.muninn.ingestion.IngestionPolicy
import com.muninn.otp.OtpMode
import com.muninn.otp.OtpResult
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class IngestionPolicyTest {
    private val otp = OtpResult(true, "123456", 0.96, "verification code")
    private val notOtp = OtpResult(false, null, 0.0, null)

    @Test fun explicitAllowAlwaysForwardsEvenInOtpOnly() {
        assertTrue(IngestionPolicy.shouldForward(FilterVerdict.ACCEPT_EXPLICIT_ALLOW, notOtp, OtpMode.OTP_ONLY))
    }

    @Test fun otpOnlyWithholdsNonOtpDefault() {
        assertFalse(IngestionPolicy.shouldForward(FilterVerdict.ACCEPT_DEFAULT, notOtp, OtpMode.OTP_ONLY))
        assertTrue(IngestionPolicy.shouldForward(FilterVerdict.ACCEPT_DEFAULT, otp, OtpMode.OTP_ONLY))
    }

    @Test fun highlightAndOffForwardAllDefault() {
        assertTrue(IngestionPolicy.shouldForward(FilterVerdict.ACCEPT_DEFAULT, notOtp, OtpMode.HIGHLIGHT))
        assertTrue(IngestionPolicy.shouldForward(FilterVerdict.ACCEPT_DEFAULT, notOtp, OtpMode.OFF))
    }

    @Test fun blockAndDefaultRejectNeverForward() {
        assertFalse(IngestionPolicy.shouldForward(FilterVerdict.REJECT_BLOCK, otp, OtpMode.HIGHLIGHT))
        assertFalse(IngestionPolicy.shouldForward(FilterVerdict.REJECT_DEFAULT, otp, OtpMode.HIGHLIGHT))
    }

    @Test fun retentionExpiryMath() {
        assertEquals(1000L + 7 * 86_400L, IngestionPolicy.expiry(1000L, 7))
        assertNull(IngestionPolicy.expiry(1000L, -1))
    }
}
