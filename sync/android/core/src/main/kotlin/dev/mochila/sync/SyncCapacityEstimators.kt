package dev.mochila.sync

import java.io.File

// Space reservation (RFC «Space reservation», WIRE «Planning and receipts» 1). Swift twin: Capacity/*.swift.
// Shared vectors: conformance/capacity/vectors.json.

/**
 * The default receiver estimate: download = missing bytes after deduplicating hashes across plans (largest announced
 * length wins) minus the verified local length; peak = download + the largest scratch of one plan + every final copy +
 * every journal growth + [safetyReserveBytes]. A null cost leaves the estimate unmeasured, which blocks the transfer.
 */
class SyncDefaultCapacityEstimator(val safetyReserveBytes: Long = DEFAULT_SAFETY_RESERVE_BYTES) : SyncCapacityEstimator {
    override fun estimate(plans: List<SyncPlanCost>, held: (Sha256Hex) -> Long, freeBytes: Long): SyncCapacityEstimate {
        val announced = LinkedHashMap<Sha256Hex, Long>()
        for (plan in plans) for (o in plan.objects) announced[o.hash] = maxOf(announced[o.hash] ?: 0, o.bytes)
        var download = 0L
        for ((hash, bytes) in announced) download = add(download, maxOf(0, bytes - maxOf(0, held(hash))))
        var measured = true
        var scratch = 0L
        var extra = 0L
        for (plan in plans) {
            val s = plan.apply.scratchBytes
            val f = plan.apply.finalCopyBytes
            val j = plan.apply.journalBytes
            if (s == null || f == null || j == null) {
                measured = false
                continue
            }
            scratch = maxOf(scratch, maxOf(0, s))
            extra = add(extra, add(maxOf(0, f), maxOf(0, j)))
        }
        val reserve = if (plans.isEmpty()) 0 else maxOf(0, safetyReserveBytes)
        val peak = add(add(download, scratch), add(extra, reserve))
        return SyncCapacityEstimate(download, peak, maxOf(0, freeBytes), measured)
    }

    companion object {
        const val DEFAULT_SAFETY_RESERVE_BYTES = 5_000_000L

        /** Saturating addition: an absurd announced length must not wrap into a small number. */
        internal fun add(a: Long, b: Long): Long {
            val r = a + b
            return if (((a xor r) and (b xor r)) < 0) Long.MAX_VALUE else r
        }
    }
}

/** Plans that fit, in offer order, and those deferred to a later round. */
data class SyncCapacityFit(val admitted: List<WireUuid>, val deferred: List<WireUuid>, val estimate: SyncCapacityEstimate) {
    companion object {
        /**
         * [held] is asked once per unique hash. With the default estimator the fit is incremental (each plan adds its own
         * delta), so its cost grows with the number of objects, not plans x admitted x objects (twin of the Swift fit).
         */
        fun fit(plans: List<SyncPlanCost>, estimator: SyncCapacityEstimator, held: (Sha256Hex) -> Long, freeBytes: Long): SyncCapacityFit {
            val memo = HashMap<Sha256Hex, Long>()
            val cached = { h: Sha256Hex -> memo.getOrPut(h) { held(h) } }
            val d = estimator as? SyncDefaultCapacityEstimator
            if (d == null) {
                val chosen = mutableListOf<SyncPlanCost>()
                val deferred = mutableListOf<WireUuid>()
                for (plan in plans) {
                    if (estimator.estimate(chosen + plan, cached, freeBytes).ready) chosen += plan else deferred += plan.plan
                }
                return SyncCapacityFit(chosen.map { it.plan }, deferred, estimator.estimate(chosen, cached, freeBytes))
            }
            val add = SyncDefaultCapacityEstimator.Companion::add
            fun missing(h: Sha256Hex, bytes: Long): Long = maxOf(0, bytes - maxOf(0, cached(h)))
            val announced = HashMap<Sha256Hex, Long>()
            var download = 0L
            var scratch = 0L
            var extra = 0L
            val admitted = mutableListOf<WireUuid>()
            val deferred = mutableListOf<WireUuid>()
            val free = maxOf(0, freeBytes)
            var current = SyncCapacityEstimate(0, 0, free, true)
            for (plan in plans) {
                val s = plan.apply.scratchBytes
                val f = plan.apply.finalCopyBytes
                val j = plan.apply.journalBytes
                if (s == null || f == null || j == null) {
                    deferred += plan.plan // An unmeasured plan makes any batch holding it unmeasured, never ready.
                    continue
                }
                val delta = LinkedHashMap<Sha256Hex, Long>()
                for (o in plan.objects) if (o.bytes > maxOf(delta[o.hash] ?: 0, announced[o.hash] ?: 0)) delta[o.hash] = o.bytes
                var tDownload = download
                for ((h, b) in delta) tDownload = add(tDownload, missing(h, b) - missing(h, announced[h] ?: 0))
                val tScratch = maxOf(scratch, maxOf(0, s))
                val tExtra = add(extra, add(maxOf(0, f), maxOf(0, j)))
                val peak = add(add(tDownload, tScratch), add(tExtra, maxOf(0, d.safetyReserveBytes)))
                val trial = SyncCapacityEstimate(tDownload, peak, free, true)
                if (trial.ready) {
                    announced.putAll(delta)
                    download = tDownload
                    scratch = tScratch
                    extra = tExtra
                    admitted += plan.plan
                    current = trial
                } else {
                    deferred += plan.plan
                }
            }
            return SyncCapacityFit(admitted, deferred, current)
        }
    }
}

/** NO_SPACE on the local side; [deficitBytes] is exact and stays local (the peer only sees ERROR(NO_SPACE)). */
sealed class SyncCapacityException(message: String) : Exception(message) {
    class Unmeasured : SyncCapacityException("unmeasured")
    class NoSpace(val deficitBytes: Long) : SyncCapacityException("no_space")
}

/**
 * Local reservations for plans being received: reserve the peak, consume as staging writes, recheck before every write
 * and before the commit. A failed recheck releases that plan and throws [SyncCapacityException.NoSpace].
 */
class SyncSpaceReservations(private val provider: SyncFreeSpaceProvider) {
    private val reserved = HashMap<WireUuid, Long>()
    private val consumed = HashMap<WireUuid, Long>()

    val outstandingBytes: Long @Synchronized get() = outstanding()

    @Synchronized
    fun reservedPlans(): List<WireUuid> = reserved.keys.sorted()

    fun reserve(plan: WireUuid, bytes: Long) {
        val free = provider.freeBytes()
        synchronized(this) {
            val others = reserved.keys.filter { it != plan }.fold(0L) { acc, p -> SyncDefaultCapacityEstimator.add(acc, remaining(p)) }
            val need = SyncDefaultCapacityEstimator.add(others, maxOf(0, bytes))
            if (need > free) throw SyncCapacityException.NoSpace(need - free)
            reserved[plan] = maxOf(0, bytes)
            consumed[plan] = 0
        }
    }

    fun reserveBatch(plan: WireUuid, estimate: SyncCapacityEstimate) {
        if (!estimate.measured) throw SyncCapacityException.Unmeasured()
        if (!estimate.ready) throw SyncCapacityException.NoSpace(estimate.deficitBytes)
        reserve(plan, estimate.peakBytes)
    }

    @Synchronized
    fun consume(plan: WireUuid, bytes: Long) {
        if (plan !in reserved) return
        consumed[plan] = SyncDefaultCapacityEstimator.add(consumed[plan] ?: 0, maxOf(0, bytes))
    }

    fun recheck(plan: WireUuid, upcoming: Long = 0) {
        val free = provider.freeBytes()
        synchronized(this) {
            val need = SyncDefaultCapacityEstimator.add(outstanding(), maxOf(0, upcoming - remaining(plan)))
            if (need > free) {
                reserved.remove(plan)
                consumed.remove(plan)
                throw SyncCapacityException.NoSpace(need - free)
            }
        }
    }

    @Synchronized
    fun release(plan: WireUuid) {
        reserved.remove(plan)
        consumed.remove(plan)
    }

    @Synchronized
    fun releaseAll() {
        reserved.clear()
        consumed.clear()
    }

    private fun outstanding() = reserved.keys.fold(0L) { acc, p -> SyncDefaultCapacityEstimator.add(acc, remaining(p)) }

    private fun remaining(plan: WireUuid) = maxOf(0, (reserved[plan] ?: 0) - (consumed[plan] ?: 0))
}

/** Usable space on the volume holding [file] (JVM). Android uses StatFsFreeSpaceProvider in sync-android. */
class SyncFileFreeSpace(private val file: File) : SyncFreeSpaceProvider {
    override fun freeBytes(): Long {
        var probe: File? = file
        while (probe != null && !probe.exists()) probe = probe.parentFile
        return probe?.usableSpace ?: 0
    }
}

/** A fixed answer for tests, previews and fixtures. */
class SyncFixedFreeSpace(@Volatile var value: Long) : SyncFreeSpaceProvider {
    override fun freeBytes() = value
}

/** A real provider with an optional override (e2e harness, Debug and MOCHILA_SYNC_E2E=1 only; never product behavior). */
class SyncFreeSpaceOverride(private val base: SyncFreeSpaceProvider, @Volatile var override: Long? = null) : SyncFreeSpaceProvider {
    override fun freeBytes() = override ?: base.freeBytes()
}
