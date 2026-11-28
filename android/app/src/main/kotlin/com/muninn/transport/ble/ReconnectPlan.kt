package com.muninn.transport.ble

import kotlin.random.Random

internal data class Mac(val address: String, val name: String)

/** The OS's scan budget outlives any app pairing or user-requested reset. */
internal class DiscoveryState<Device>(val plan: ReconnectPlan = ReconnectPlan()) {
    val nearby = linkedMapOf<String, Mac>()
    val devices = mutableMapOf<String, Device>()
    val budget = ScanBudget()
    fun prune() { nearby.clear(); devices.clear(); plan.reset() }
}

/** Narrow schema-cache compatibility case. Never used for new pairing or a scanned candidate. */
internal fun mayProbeCachedService(isDirect: Boolean, sameSavedAddress: Boolean, alreadyBonded: Boolean) =
    isDirect && sameSavedAddress && alreadyBonded

/** Caps work per search and favors least-recently tried candidates over discovery order. */
internal class ReconnectPlan(private val jitter: (Long) -> Long = { Random.nextLong(it + 1) }) {
    private val tried = linkedMapOf<String, Long>()
    private var serial = 0L
    private var misses = 0
    private var direct: String? = null
    private val queue = ArrayDeque<Mac>()
    fun begin(hint: String) { direct = hint; queue.clear() }
    fun collect(discovered: Collection<Mac>) {
        queue.clear()
        val observed = discovered.distinctBy { it.address }
        val freshHint = observed.firstOrNull { it.address == direct }
        queue.addAll(observed.filter { it.address != direct }.sortedBy { tried[it.address] ?: -1 }.take(if (freshHint == null) 4 else 3))
        // Same text can represent a different LE address type; retry using the scanner's device.
        if (freshHint != null) queue.addLast(freshHint)
    }
    fun next(): Mac? = queue.removeFirstOrNull()?.also {
        tried.remove(it.address); tried[it.address] = ++serial
        if (tried.size > 128) tried.remove(tried.keys.first())
    }
    fun reset() { serial = 0; misses = 0; direct = null; queue.clear(); tried.clear() }
    fun backoffMs(): Long {
        val base = (2_000L shl misses.coerceAtMost(5)).coerceAtMost(48_000)
        misses = (misses + 1).coerceAtMost(5)
        return base + jitter(base / 4)
    }
}

/** Reserve at most four scanner starts per 31s, even when a user repeatedly taps retry. */
internal class ScanBudget {
    private val starts = ArrayDeque<Long>()
    fun delayAt(now: Long): Long {
        while (starts.isNotEmpty() && now - starts.first() >= 31_000) starts.removeFirst()
        return if (starts.size < 4) 0 else (31_000 - (now - starts.first())).coerceAtLeast(1)
    }
    fun start(now: Long) { check(delayAt(now) == 0L); starts.addLast(now) }
}
