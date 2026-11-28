package com.muninn

import com.muninn.storage.DailyBuckets
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId

class DailyBucketsTest {
    private val utc: ZoneId = ZoneId.of("UTC")

    private fun sec(date: LocalDate, hour: Int = 12): Long =
        date.atTime(hour, 0).atZone(utc).toEpochSecond()

    @Test fun zeroFillsLastSevenDaysOldestToNewest() {
        val now = sec(LocalDate.of(2026, 1, 10))
        val received = longArrayOf(
            sec(LocalDate.of(2026, 1, 4), 8),   // oldest day in window
            sec(LocalDate.of(2026, 1, 4), 20),
            sec(LocalDate.of(2026, 1, 4), 9),
            sec(LocalDate.of(2026, 1, 7), 11),  // middle day
            sec(LocalDate.of(2026, 1, 10), 9),  // today
            sec(LocalDate.of(2026, 1, 10), 21),
            sec(LocalDate.of(2026, 1, 3), 23),  // just before window -> ignored
            sec(LocalDate.of(2026, 1, 11), 1)   // future -> ignored
        )
        assertArrayEquals(intArrayOf(3, 0, 0, 1, 0, 0, 2), DailyBuckets.counts(received, 7, now, utc))
    }

    @Test fun clampsWindowToSaneRange() {
        assertEquals(1, DailyBuckets.clampDays(0))
        assertEquals(1, DailyBuckets.clampDays(-5))
        assertEquals(7, DailyBuckets.clampDays(7))
        assertEquals(30, DailyBuckets.clampDays(30))
        assertEquals(30, DailyBuckets.clampDays(99))
        assertEquals(30, DailyBuckets.counts(LongArray(0), 99, 0L, utc).size)
    }

    @Test fun emptyHistoryYieldsAllZeroBuckets() {
        val now = sec(LocalDate.of(2026, 6, 15))
        assertArrayEquals(IntArray(7), DailyBuckets.counts(LongArray(0), 7, now, utc))
    }

    @Test fun singleDayWindowCountsOnlyToday() {
        val now = sec(LocalDate.of(2026, 2, 20))
        val received = longArrayOf(
            sec(LocalDate.of(2026, 2, 20), 1),
            sec(LocalDate.of(2026, 2, 20), 23),
            sec(LocalDate.of(2026, 2, 19), 12)  // yesterday -> outside 1-day window
        )
        assertArrayEquals(intArrayOf(2), DailyBuckets.counts(received, 1, now, utc))
    }

    @Test fun sameDayDifferentHoursShareOneBucket() {
        val now = sec(LocalDate.of(2026, 3, 3))
        val received = longArrayOf(
            sec(LocalDate.of(2026, 3, 3), 0),
            sec(LocalDate.of(2026, 3, 3), 6),
            sec(LocalDate.of(2026, 3, 3), 18)
        )
        assertArrayEquals(intArrayOf(3), DailyBuckets.counts(received, 1, now, utc))
    }
}
