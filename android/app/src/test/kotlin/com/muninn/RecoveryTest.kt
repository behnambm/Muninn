package com.muninn

import com.muninn.pairing.*
import com.muninn.transport.ble.*
import org.junit.Assert.*
import org.junit.Test
import java.io.*

class RecoveryTest {
    private val old="AA:BB:CC:00:00:01"
    private val moved="AA:BB:CC:00:00:02"
    private val token="ab".repeat(16)
    private class Memory(var record: Peer?=null): PeerStore {
        override fun get()=record
        override fun put(peer: Peer) { record=peer }
        override fun forget(){ record=null }
    }
    @Test fun crashAfterFirstWriteCanResumeWithoutRegeneratingSecret() {
        val store=Memory(); val pending=PairingRecovery(store).prepare(old,"Mac"){ token }
        assertTrue(pending.provisional); val recovered=PairingRecovery(store); assertEquals(pending,recovered.load())
        assertThrows(IllegalStateException::class.java) { recovered.prepare(moved,"Other") { error("must not generate") } }
        val accepted=recovered.confirm(pending,moved,"Renamed"); assertEquals(token,accepted.token); assertEquals(moved,accepted.address); assertFalse(accepted.provisional)
        assertThrows(IllegalStateException::class.java) { recovered.deniedFirstPair(pending) }; assertEquals(accepted,recovered.load())
    }
    @Test fun definitiveDenialReleasesOnlyOwnPendingRecord() {
        val r=PairingRecovery(Memory()); val peer=r.prepare(old,"first"){ token }
        assertThrows(IllegalStateException::class.java) { r.deniedFirstPair(peer.copy(token="00".repeat(16))) }; assertEquals(peer,r.load())
        r.deniedFirstPair(peer); assertNull(r.load()); assertEquals(moved,r.prepare(moved,"second") { "01".repeat(16) }.address)
    }
    @Test fun oldAcceptedRecordAndPendingFormatSurviveRestart() {
        val oldBytes=ByteArrayOutputStream().also { DataOutputStream(it).apply { writeUTF(old);writeUTF("Original");writeUTF(token) } }.toByteArray()
        fun decode(bytes:ByteArray)=PeerCodec.read(DataInputStream(ByteArrayInputStream(bytes)))
        assertEquals(Peer(old,"Original",token,false),decode(oldBytes)); val pending=decode(oldBytes).copy(provisional=true)
        val out=ByteArrayOutputStream(); PeerCodec.write(DataOutputStream(out),pending); assertEquals(pending,decode(out.toByteArray())); assertThrows(IllegalArgumentException::class.java){ decode(oldBytes+2.toByte()) }
    }
    @Test fun staleGattCacheCanProbeOnlyDirectBondedSavedAddress() {
        for(direct in listOf(true,false)) for(same in listOf(true,false)) for(bonded in listOf(true,false)) {
            assertEquals(direct && same && bonded, mayProbeCachedService(direct,same,bonded))
        }
    }
    @Test fun staleHintAndNearbyDecoysDoNotStarveMovedMac() {
        val plan=ReconnectPlan { 0 }; val scan=(1..7).map { Mac("decoy$it","Muninn") } + Mac(moved,"Muninn") + Mac(old,"Muninn")
        val checked=mutableListOf<String>(); repeat(3) {
            plan.begin(old); plan.collect(scan); val round=generateSequence(plan::next).map(Mac::address).toList(); assertTrue(round.size<=4); checked+=round
        }; assertTrue(moved in checked); assertTrue(old in checked.take(4)); assertEquals(9,checked.distinct().size)
    }
    @Test fun simulatedAddressRotationOnlyPromotesMacWithValidHintAndMutualProof() {
        val key="00112233445566778899aabbccddeeff"; val peer=Peer(old,"Remembered",key)
        val stored=Memory(peer); val recovery=PairingRecovery(stored); val plan=ReconnectPlan { 0 }
        val correct="010102030405060708eeba023f982b8ded".chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        val fakeServices=mapOf("unpaired" to byteArrayOf(0),"wrong-key" to correct.copyOf().also { it[10]=0 },"bad-proof" to correct, moved to correct)
        plan.begin(old); plan.collect(fakeServices.keys.map { Mac(it,"identical display name") })
        val emitted=mutableListOf<Pair<String,String>>()
        for(mac in generateSequence(plan::next)) {
            if(!ResumeHint.match(key,fakeServices.getValue(mac.address))) continue
            val flow=ResumeHandshake(key,"11".repeat(16)); emitted+=mac.address to flow.probe()
            val tag=if(mac.address==moved) "842624ae5855f4bc6d6a313e0a847bacfcc08e7288362d84a43fc6b2da17d7ff" else "ff".repeat(32)
            val reply=flow.respond("CHALLENGE ${"22".repeat(16)} $tag") ?: continue
            assertEquals(old,recovery.load()!!.address); emitted+=mac.address to reply
            if(flow.accept("OK")) recovery.confirm(peer,mac.address,mac.name)
        }
        assertEquals(listOf("bad-proof",moved,moved),emitted.map { it.first }); assertTrue(emitted.none { (_,line)->line.startsWith("PAIR") || key in line })
        assertEquals(peer.copy(address=moved,name="identical display name"),stored.record)
    }
    @Test fun scanBudgetLimitsManualAndAutoAttemptsTogether() {
        val gate=ScanBudget(); repeat(4){ gate.start(it.toLong()) }; assertEquals(30_996L,gate.delayAt(4)); assertThrows(IllegalStateException::class.java){ gate.start(5) }; assertEquals(0L,gate.delayAt(31_000)); gate.start(31_000)
    }
    @Test fun backoffIsBoundedAndResettable() {
        val plan=ReconnectPlan { it }; val times=(1..14).map { plan.backoffMs() }; assertEquals(2500L,times.first()); assertEquals(60_000L,times.last()); assertEquals(times.sorted(),times); plan.reset(); assertEquals(2500L,plan.backoffMs())
    }
}
