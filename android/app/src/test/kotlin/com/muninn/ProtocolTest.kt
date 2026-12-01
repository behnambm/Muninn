package com.muninn

import com.muninn.transport.ble.*
import org.junit.Assert.*
import org.junit.Test
import java.util.Base64

class ProtocolTest {
    @Test fun freshTokensHaveExpectedEntropyEncoding() {
        val tokens = List(64) { Wire.newToken() }
        assertEquals(64, tokens.toSet().size)
        assertTrue(tokens.all { it.matches(Regex("[0-9a-f]{32}")) })
    }
    @Test fun pairUsesUnwrappedBase64Utf8AndSingleLf() {
        val token = "0123456789abcdef".repeat(2); val phone = "製造者 Model + / One"
        val line = Wire.pair(token,phone); val parts = line.split(' ')
        assertEquals(listOf("PAIR",token), parts.take(2)); assertEquals(phone, String(Base64.getDecoder().decode(parts[2]), Charsets.UTF_8))
        val chunks = Wire.chunks(line)
        assertTrue(chunks.size > 1); assertTrue(chunks.all { it.size in 1..20 })
        assertEquals(line + "\n", String(chunks.reduce(ByteArray::plus), Charsets.US_ASCII))
    }
    @Test fun serialWritesAdvanceOneChunkPerAck() {
        val queue = Outbox(); val line = "x".repeat(40); val first = queue.begin(line)
        assertEquals(20,first.size); assertThrows(IllegalStateException::class.java) { queue.begin("TEST") }
        assertEquals(20,queue.acknowledge()!!.size); assertArrayEquals(byteArrayOf(10),queue.acknowledge()); assertTrue(queue.busy)
        assertNull(queue.acknowledge()); assertFalse(queue.busy); assertThrows(IllegalStateException::class.java) { queue.acknowledge() }
    }
    @Test fun fragmentedAndCoalescedRepliesAreFramed() {
        val lines = Lines(); assertTrue(lines.feed("O".toByteArray()).isEmpty()); assertEquals(listOf("OK","DENY"),lines.feed("K\nDENY\nBUS".toByteArray())); assertEquals(listOf("BUSY"),lines.feed("Y\n".toByteArray()))
    }
    @Test fun invalidBytesAndOverlongRecordsAreRejected() {
        for (bytes in listOf(byteArrayOf(-1),"OK\r\n".toByteArray(),ByteArray(21),byteArrayOf(10))) assertThrows(IllegalArgumentException::class.java) { Lines().feed(bytes) }
        val lines = Lines(); repeat(1228) { lines.feed("x".repeat(20).toByteArray()) }; lines.feed("x".repeat(16).toByteArray())
        assertThrows(IllegalArgumentException::class.java) { lines.feed("x".toByteArray()) }
    }
    @Test fun onlyOkAllowsTestAndOneReceiptIsRequired() {
        val s = Session(); assertFalse(s.test()); assertEquals(Reply.ACCEPTED, s.reply("OK")); assertTrue(s.test()); assertFalse(s.test()); assertEquals(Reply.RECEIVED,s.reply("RECEIVED")); assertTrue(s.test())
        assertArrayEquals("TEST\n".toByteArray(),Wire.chunks("TEST").single())
    }
    @Test fun deniedBusyAndUnexpectedRepliesCannotEnableTests() {
        for ((record, expected) in mapOf("DENY" to Reply.DENIED,"BUSY" to Reply.BUSY,"RECEIVED" to Reply.INVALID,"OK!" to Reply.INVALID)) {
            val s = Session(); assertEquals(expected,s.reply(record)); assertFalse(s.test()); assertEquals(Reply.INVALID,s.reply("OK")); assertFalse(s.test())
        }
    }
    private val token="00112233445566778899aabbccddeeff"
    private val a="11".repeat(16); private val m="22".repeat(16)
    private val server="842624ae5855f4bc6d6a313e0a847bacfcc08e7288362d84a43fc6b2da17d7ff"
    private val client="4cc16578b53337009b625c6a8fddcfa5a17a1268a7a3ba97ba2425f99fa210b7"
    @Test fun verifiedResumeMatchesIndependentVector() {
        val s=ResumeHandshake(token,a); assertEquals("PROBE $a",s.probe()); assertEquals("RESUME $client",s.respond("CHALLENGE $m $server")); assertTrue(s.accept("OK")); assertFalse(s.accept("OK"))
    }
    @Test fun unverifiedPeerNeverGetsCredentialOrProof() {
        for(line in listOf("OK","UNPAIRED","BUSY","CHALLENGE $m $client","CHALLENGE $a $server","CHALLENGE $m ${server.uppercase()}","CHALLENGE $m $server ")) {
            val s=ResumeHandshake(token,a); assertFalse(s.probe().contains(token)); assertNull(s.respond(line)); assertFalse(s.accept("OK"))
        }
        val replay=ResumeHandshake(token,"33".repeat(16)); replay.probe(); assertNull(replay.respond("CHALLENGE $m $server"))
        assertFalse(ResumeHandshake(token,a).accept("OK")); assertNotEquals(ResumeHandshake(token).probe(),ResumeHandshake(token).probe())
    }
    @Test fun preBondHintIsKeyedAndStrict() {
        val raw="010102030405060708eeba023f982b8ded".chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        assertTrue(ResumeHint.match(token,raw)); assertFalse(ResumeHint.match("00".repeat(16),raw))
        for(bad in listOf(byteArrayOf(0),raw.copyOf(16),raw+0.toByte(),raw.clone().also { it[0]=2 })) assertFalse(ResumeHint.match(token,bad))
    }
    @Test fun challengeReassemblesAcrossNotifications() {
        val line="CHALLENGE $m $server"; val l=Lines(); assertEquals(listOf(line),Wire.chunks(line).flatMap(l::feed))
    }
    @Test fun earlyChallengeOkAndPongWaitForWriteCallback() {
        val out=Outbox()
        for((line,reply) in listOf("PROBE $a" to "CHALLENGE $m $server", "RESUME $client" to "OK", "PING" to "PONG")) {
            out.begin(line); repeat(Wire.chunks(line).size-1) { out.acknowledge() }; assertNull(out.receive(reply)); assertTrue(out.busy)
            assertThrows(IllegalArgumentException::class.java) { out.receive(reply) }; assertNull(out.acknowledge()); assertEquals(reply,out.takeReply())
        }
        out.begin("PROBE $a"); assertThrows(IllegalArgumentException::class.java) { out.receive("OK") }
    }
}
