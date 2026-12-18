package dev.mochila.sync

/** Local costs of applying one plan beyond its download. Null means unknown, which blocks transfer until measured. */
data class SyncApplyCost(val scratchBytes: Long?, val finalCopyBytes: Long?, val journalBytes: Long?) {
    companion object {
        val ZERO = SyncApplyCost(0, 0, 0)
    }
}

/** One incoming plan as the estimator sees it. */
data class SyncPlanCost(val plan: WireUuid, val objects: List<SyncMessage.ObjectEntry>, val apply: SyncApplyCost)

/** The local decision for one batch. Exact bytes stay local; CAPACITY discloses only rounded MB and ready. */
data class SyncCapacityEstimate(val downloadBytes: Long, val peakBytes: Long, val freeBytes: Long, val measured: Boolean) {
    val ready get() = measured && peakBytes <= freeBytes
    val deficitBytes get() = if (measured) maxOf(0, peakBytes - freeBytes) else 0

    fun capacity(epoch: WireUuid) =
        SyncMessage.Capacity(epoch, megabytesUp(downloadBytes), megabytesUp(peakBytes), megabytesDown(freeBytes), ready)

    companion object {
        /** Costs round up, available space rounds down. MB = 10^6 bytes. */
        fun megabytesUp(bytes: Long): Long = if (bytes <= 0) 0 else (bytes - 1) / 1_000_000 + 1
        fun megabytesDown(bytes: Long): Long = maxOf(0, bytes) / 1_000_000

        /** The selection screen's «Necesita» before any plan (Swift twin documents it). */
        fun selectionPeak(downloadBytes: Long, reserveBytes: Long = SyncDefaultCapacityEstimator.DEFAULT_SAFETY_RESERVE_BYTES): Long =
            if (downloadBytes <= 0) 0 else downloadBytes * 2 + reserveBytes
    }
}

/** Free bytes on the volume holding the library (StatFs in :android). */
interface SyncFreeSpaceProvider {
    fun freeBytes(): Long
}

/** Computes the receiver's estimate for a batch of plans (owner: T1). [held] returns the verified local length. */
interface SyncCapacityEstimator {
    fun estimate(plans: List<SyncPlanCost>, held: (Sha256Hex) -> Long, freeBytes: Long): SyncCapacityEstimate
}
