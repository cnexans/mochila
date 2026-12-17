import Foundation

/// The default receiver estimate (RFC «Space reservation»). Download counts each missing hash once across plans, minus
/// the verified length already held. Peak adds the largest scratch, every extra final copy, the largest journal growth
/// (plans commit one at a time) and a fixed safety reserve. Any unknown bound makes the estimate unmeasured.
/// Kotlin twin: `SyncDefaultCapacityEstimator`.
public struct SyncDefaultCapacityEstimator: SyncCapacityEstimator {
    public var reserveBytes: Int

    public init(reserveBytes: Int = 0) {
        self.reserveBytes = reserveBytes
    }

    public func estimate(plans: [SyncPlanCost], held: (SHA256Hex) -> Int, freeBytes: Int) -> SyncCapacityEstimate {
        var sizes: [SHA256Hex: Int] = [:]
        var measured = true
        var scratch = 0, copies = 0, journal = 0
        for plan in plans {
            for object in plan.objects { sizes[object.hash] = max(sizes[object.hash] ?? 0, object.bytes) }
            guard let s = plan.apply.scratchBytes, let c = plan.apply.finalCopyBytes, let j = plan.apply.journalBytes else {
                measured = false
                continue
            }
            scratch = max(scratch, s)
            copies += c
            journal = max(journal, j)
        }
        let download = sizes.reduce(0) { $0 + max(0, $1.value - min(max(0, held($1.key)), $1.value)) }
        let peak = download + scratch + copies + journal + reserveBytes
        return SyncCapacityEstimate(downloadBytes: download, peakBytes: peak, freeBytes: freeBytes, measured: measured)
    }
}
