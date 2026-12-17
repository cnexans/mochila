package dev.mochila.sync

import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

// Clocks, randomness and backoff for the lifecycle engine. Swift twin: Lifecycle/SyncScheduling.swift (seconds there,
// milliseconds here).

/** Cancels scheduled work. Idempotent. */
class SyncCancellable(action: () -> Unit) {
    @Volatile private var action: (() -> Unit)? = action

    fun cancel() {
        val a = synchronized(this) { action.also { action = null } }
        a?.invoke()
    }
}

/** Monotonic time and delayed work. */
interface SyncScheduler {
    val nowMillis: Long
    fun schedule(delayMillis: Long, work: () -> Unit): SyncCancellable
}

/** System uptime and a single scheduler thread. */
class SyncSystemScheduler(
    private val executor: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "mochila-sync-clock").apply { isDaemon = true }
    },
) : SyncScheduler {
    override val nowMillis: Long get() = System.nanoTime() / 1_000_000

    override fun schedule(delayMillis: Long, work: () -> Unit): SyncCancellable {
        val f = executor.schedule(work, maxOf(0, delayMillis), TimeUnit.MILLISECONDS)
        return SyncCancellable { f.cancel(false) }
    }
}

/** Virtual time for tests: work runs on the caller's thread inside [advance], in deadline order. */
class SyncManualScheduler(now: Long = 0) : SyncScheduler {
    private class Entry(val id: Long, val at: Long, val work: () -> Unit)

    private val lock = ReentrantLock()
    private var time = now
    private val entries = mutableListOf<Entry>()
    private var nextId = 0L

    override val nowMillis: Long get() = lock.withLock { time }
    val pending: Int get() = lock.withLock { entries.size }

    override fun schedule(delayMillis: Long, work: () -> Unit): SyncCancellable {
        val id = lock.withLock {
            nextId += 1
            entries += Entry(nextId, time + maxOf(0, delayMillis), work)
            nextId
        }
        return SyncCancellable { lock.withLock { entries.removeAll { it.id == id } } }
    }

    fun advance(millis: Long) {
        val target = lock.withLock { time + millis }
        while (true) {
            val next = lock.withLock {
                val e = entries.filter { it.at <= target }.minWithOrNull(compareBy<Entry>({ it.at }, { it.id }))
                if (e != null) {
                    entries.remove(e)
                    time = maxOf(time, e.at)
                }
                e
            } ?: break
            next.work()
        }
        lock.withLock { time = target }
    }
}

/** 64-bit randomness. */
interface SyncRandom {
    fun next(): Long

    /** [0, 1) with 53 bits. */
    fun unit(): Double = (next() ushr 11).toDouble() / 9_007_199_254_740_992.0

    /** [count] lowercase hex digits. */
    fun hex(count: Int): String {
        val sb = StringBuilder()
        while (sb.length < count) sb.append(java.lang.Long.toHexString(next()).padStart(16, '0'))
        return sb.substring(0, count)
    }
}

class SyncSystemRandom : SyncRandom {
    private val random = java.security.SecureRandom()
    override fun next() = random.nextLong()
}

/** SplitMix64: deterministic and identical in Swift and Kotlin, for tests. */
class SyncSeededRandom(seed: Long) : SyncRandom {
    private var state = seed

    @Synchronized
    override fun next(): Long {
        state += -0x61c8864680b583ebL
        var z = state
        z = (z xor (z ushr 30)) * -0x40a7b892e31b1a47L
        z = (z xor (z ushr 27)) * -0x6b2fb644ecceee15L
        return z xor (z ushr 31)
    }
}

/**
 * Bounded exponential backoff with jitter: attempt n waits within [ceiling·(1−jitter), ceiling], ceiling =
 * min(cap, base·2^(n−1)). Manual sync ignores it.
 */
data class SyncBackoff(val baseMillis: Long = 2_000, val capMillis: Long = 300_000, val jitter: Double = 0.5) {
    fun ceilingMillis(attempt: Int): Long {
        if (attempt <= 0) return 0
        val shift = minOf(attempt - 1, 62)
        val raw = if (baseMillis > (Long.MAX_VALUE shr shift)) Long.MAX_VALUE else baseMillis shl shift
        return minOf(capMillis, raw)
    }

    fun delayMillis(attempt: Int, unit: Double): Long {
        val c = ceilingMillis(attempt).toDouble()
        val j = jitter.coerceIn(0.0, 1.0)
        return (c * (1 - j) + c * j * unit.coerceIn(0.0, 1.0)).toLong()
    }
}
