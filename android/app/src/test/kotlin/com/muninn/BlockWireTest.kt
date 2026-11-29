package com.muninn

import com.muninn.transport.ble.Wire
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BlockWireTest {
    @Test fun blockCommandsRoundTripUtf8Senders() {
        for (sender in listOf("09120000000", "Bank", "OTP-123", "رمز 123")) {
            assertEquals(sender, Wire.parseBlock(Wire.block(sender)))
            assertEquals(sender, Wire.parseBlocked(Wire.blocked(sender)))
            assertEquals(sender, Wire.parseBlockFailed(Wire.blockFailed(sender)))
        }
    }

    @Test fun blockCommandsAreAsciiAndChunkable() {
        for (line in listOf(Wire.block("09120000000"), Wire.blocked("Bank"), Wire.blockFailed("رمز"))) {
            assertTrue(line.all { it.code in 32..126 })
            assertTrue(Wire.chunks(line).isNotEmpty())
        }
    }

    @Test fun parseRejectsMalformedAndWrongVerb() {
        assertNull(Wire.parseBlock("BLOCK !!!"))       // invalid base64
        assertNull(Wire.parseBlock("BLOCK"))           // missing space
        assertNull(Wire.parseBlock("BLOCKED abc"))     // wrong verb
        assertNull(Wire.parseBlock("SMS abc"))
        assertNull(Wire.parseBlocked("BLOCK abc"))     // verb mismatch
        assertNull(Wire.parseBlockFailed("BLOCK abc"))
    }
}
