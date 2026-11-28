package com.muninn

import com.muninn.transport.ble.*
import org.junit.Assert.*
import org.junit.Test

class TraceTest {
    @Test fun eachPairGuardHasADistinctCopyableReason() {
        assertEquals(PairTap.ENVIRONMENT_BLOCKED,pairTapDecision(false,false,false,true))
        assertEquals(PairTap.ALREADY_PAIRED,pairTapDecision(true,true,false,true))
        assertEquals(PairTap.LINK_IN_PROGRESS,pairTapDecision(true,false,true,true))
        assertEquals(PairTap.STALE_SCAN_ROW,pairTapDecision(true,false,false,false))
        assertEquals(PairTap.PROCEED,pairTapDecision(true,false,false,true))
    }
    @Test fun chronologicalUtcAndMonotonicEvenWhenWallClockMovesBack() {
        var wall=0L; var elapsed=100L
        val log=ConnectionTrace({wall},{elapsed}); log.add(TraceEvent.START)
        assertEquals(1L,log.begin(true)); wall=1_000; elapsed+=52
        log.add(TraceEvent.SELECT) { advertisedLabel("M-aB09") }; wall=0;elapsed+=5
        log.add(TraceEvent.CONNECT_GATT); val text=log.snapshot("0.2.2",4,36)
        assertTrue(text.contains("1970-01-01T00:00:01Z +52ms seq=2 attempt=1 event=SELECT advertised_label=M-AB09"))
        assertTrue(text.indexOf("seq=2") < text.indexOf("seq=3")); assertTrue(text.contains("+57ms seq=3 attempt=1")); assertTrue(text.contains("build=4 Android_API=36"))
    }
    @Test fun neverCopiesPacketsNamesUnknownTypesOrInjectedLabels() {
        val log=ConnectionTrace({0},{0}); val leak="Alice's phone 01:02:03:04:05:06 123456"
        listOf(leak,"M-CAFE\n$leak","M-CAFE X").forEach { invalid -> log.add(TraceEvent.SCAN_RESULT){ advertisedLabel(invalid) } }
        listOf("CHALLENGE $leak",leak,"OK $leak").forEach { line -> log.add(TraceEvent.FRAME_RX) { e(Field.TYPE,TraceCodes.record(line)) } }
        val text=log.snapshot(leak,4,36); assertFalse(text.contains("advertised_label")); assertFalse(text.contains(leak)); assertTrue(text.contains("version=unknown")); assertTrue(text.contains("type=UNKNOWN"));assertTrue(text.contains("type=CHALLENGE"))
    }
    @Test fun retriesCannotOverwritePinnedFailureAndTailRemainsBounded() {
        val log=ConnectionTrace({0},{0},8); val first=log.begin(true); log.add(TraceEvent.CCCD_START); log.add(TraceEvent.CCCD_CALLBACK){n(Field.STATUS,133); e(Field.STATUS_NAME,TraceCodes.gatt(133))};log.add(TraceEvent.FAILURE);log.pinFailure()
        repeat(50){ log.begin(false); log.add(TraceEvent.RETRY_SCHEDULED); log.add(TraceEvent.FAILURE); log.pinFailure() }
        val text=log.snapshot("0.2.2",4,35); assertTrue(text.contains("attempt=$first event=CCCD_CALLBACK status=133 status_name=GATT_ERROR"));assertTrue(text.contains("events=103 retained=11 omitted=92")); assertTrue(text.contains("seq=103")); assertTrue(text.contains("92 older events omitted"))
    }
    @Test fun callbackAndStartStatusAreDistinctNamespacesAndUnknownCodesArePreserved() {
        assertEquals(Symbol.CONNECTION_TIMEOUT,TraceCodes.gatt(8,true)); assertEquals(Symbol.INSUFFICIENT_AUTHORIZATION,TraceCodes.gatt(8)); assertEquals(Symbol.MISSING_CONNECT_PERMISSION,TraceCodes.initiation(6)); assertEquals(Symbol.TOO_FREQUENT,TraceCodes.scan(6)); assertEquals(Symbol.REQUEST_NOT_SUPPORTED,TraceCodes.gatt(6)); assertEquals(Symbol.BONDING,TraceCodes.bond(11)); assertEquals(Symbol.TURNING_ON,TraceCodes.radio(11))
        val log=ConnectionTrace({0},{0});log.add(TraceEvent.WRITE_CALLBACK) { n(Field.STATUS,991);e(Field.STATUS_NAME,TraceCodes.gatt(991)) };assertTrue(log.snapshot(null,4,35).contains("status=991 status_name=UNKNOWN"))
    }
}
