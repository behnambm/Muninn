package com.muninn

import com.muninn.transport.ble.SmsPayload
import com.muninn.transport.ble.SmsReject
import com.muninn.transport.ble.Wire
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

class SmsWireTest {
    private fun json(line: String): String {
        val b64 = line.removePrefix("SMS ")
        return String(Base64.getDecoder().decode(b64), Charsets.UTF_8)
    }

    @Test fun smsEncodesPaddedBase64WithFixedSchema() {
        val line = Wire.sms(SmsPayload("id-1", "Bank", "hi", 1000L, true, "123456"))
        assertTrue(line.startsWith("SMS "))
        assertEquals(
            """{"v":1,"id":"id-1","sender":"Bank","body":"hi","received_at":1000,"is_otp":true,"otp_code":"123456"}""",
            json(line)
        )
    }

    @Test fun nullOtpEncodesAsJsonNull() {
        val line = Wire.sms(SmsPayload("id-1", "S", "b", 1L, false, null))
        assertTrue(json(line).endsWith(",\"otp_code\":null}"))
    }

    @Test fun escapesQuotesBackslashesAndControlChars() {
        val line = Wire.sms(SmsPayload("id-1", "S", "a\"b\nc\\d", 1L, false, null))
        assertEquals(
            """{"v":1,"id":"id-1","sender":"S","body":"a\"b\nc\\d","received_at":1,"is_otp":false,"otp_code":null}""",
            json(line)
        )
    }

    @Test fun roundTripPreservesUnicodeBody() {
        val body = "رمز تایید 123456 — test"
        val line = Wire.sms(SmsPayload("id-x", "Bank", body, 5L, false, null))
        assertTrue(json(line).contains("\"body\":\"$body\""))
    }

    private val uuid = "00000000-0000-0000-0000-00000000000a"

    @Test fun parsesAckAndReject() {
        assertEquals(uuid, Wire.parseAck("ACK $uuid"))
        assertEquals(SmsReject(uuid, "INVALID"), Wire.parseReject("REJECT $uuid INVALID"))
        assertEquals(SmsReject(uuid, "VERSION"), Wire.parseReject("REJECT $uuid VERSION"))
        assertEquals(SmsReject(uuid, "OVERSIZE"), Wire.parseReject("REJECT $uuid OVERSIZE"))
        assertNull(Wire.parseAck("ACK nope"))
        assertNull(Wire.parseReject("REJECT $uuid UNKNOWN"))
        assertNull(Wire.parseReject("REJECT $uuid"))
    }

    @Test fun longSmsLineIsPrintableAndChunkable() {
        val line = Wire.sms(SmsPayload("id-1", "Bank", "x".repeat(200), 1L, false, null))
        assertTrue(line.all { it.code in 32..126 })
        assertTrue(Wire.chunks(line).size > 1)
    }
}
