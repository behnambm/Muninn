package com.muninn

import com.muninn.otp.OtpDetector
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OtpDetectorTest {
    private val detector = OtpDetector()

    @Test fun classifiesEnglishOtp() {
        val r = detector.detect("Your verification code is 482913")
        assertTrue(r.isOtp); assertEquals("482913", r.code); assertTrue(r.confidence >= 0.9); assertNotNull(r.matchedRule)
    }

    @Test fun preservesLeadingZeros() {
        assertEquals("000123", detector.detect("Your security code is 000123").code)
    }

    @Test fun farsiPhraseClassifies() {
        assertTrue(detector.detect("رمز تایید شما 123456").isOtp)
    }

    @Test fun accountNumberIsNotOtp() {
        assertFalse(detector.detect("Your account number is 12345678").isOtp)
    }

    @Test fun phoneNumberIsNotOtp() {
        assertFalse(detector.detect("Call 09121234567").isOtp)
    }

    @Test fun transactionIdIsNotOtp() {
        assertFalse(detector.detect("Transaction ID: 483920115").isOtp)
    }

    @Test fun longDigitRunYieldsNoShortCode() {
        assertFalse(detector.detect("Your code is 1234567890").isOtp)
    }

    @Test fun phraseWithoutCodeIsNotOtp() {
        assertFalse(detector.detect("Enter your verification code").isOtp)
    }

    @Test fun acceptsFourToEightDigitCodes() {
        assertTrue(detector.detect("OTP 1234").isOtp)
        assertTrue(detector.detect("OTP 12345678").isOtp)
    }

    @Test fun confidenceHigherForSixDigits() {
        assertTrue(detector.detect("OTP 123456").confidence > detector.detect("OTP 1234").confidence)
    }

    @Test fun bareCodePhraseClassifies() {
        val r = detector.detect("the code is 223344")
        assertTrue(r.isOtp); assertEquals("223344", r.code); assertTrue(r.confidence >= 0.9)
    }

    @Test fun bareFarsiCodePhraseClassifies() {
        assertTrue(detector.detect("رمز: 223344").isOtp)
    }
}
