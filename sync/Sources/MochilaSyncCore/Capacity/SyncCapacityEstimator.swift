import Foundation

// Space reservation (RFC «Space reservation», WIRE «Planning and receipts» 1, PRD «Before the first transfer»).
// Kotlin twin: android/core/.../SyncCapacityEstimators.kt. Shared vectors: conformance/capacity/vectors.json.

/// The default receiver estimate.
///
/// - download: missing bytes after deduplicating hashes across every plan of the batch (the largest announced length
///   wins when a hash repeats) and subtracting the verified local length `held` reports;
/// - peak: download (staging) + the largest scratch of any one plan (plans apply serially) + every extra final copy +
///   every journal growth + `safetyReserveBytes`. Same-volume renames are already zero in `SyncApplyCost`;
/// - an unknown bound (a nil cost) makes the estimate unmeasured, which blocks the transfer.
public struct SyncDefaultCapacityEstimator: SyncCapacityEstimator, Sendable {
    /// Kept free after the batch so the OS and the app's own writes do not run the volume dry.
    public static let defaultSafetyReserveBytes = 5_000_000

    public var safetyReserveBytes: Int

    public init(safetyReserveBytes: Int = SyncDefaultCapacityEstimator.defaultSafetyReserveBytes) {
        self.safetyReserveBytes = safetyReserveBytes
    }

    public func estimate(plans: [SyncPlanCost], held: (SHA256Hex) -> Int, freeBytes: Int) -> SyncCapacityEstimate {
        var announced: [SHA256Hex: Int] = [:]
        for plan in plans {
            for object in plan.objects {
                announced[object.hash] = max(announced[object.hash] ?? 0, object.bytes)
            }
        }
        var download = 0
        for (hash, bytes) in announced {
            download = Self.add(download, max(0, bytes - max(0, held(hash))))
        }
        var measured = true
        var scratch = 0
        var extra = 0
        for plan in plans {
            guard let s = plan.apply.scratchBytes, let f = plan.apply.finalCopyBytes, let j = plan.apply.journalBytes else {
                measured = false
                continue
            }
            scratch = max(scratch, max(0, s))
            extra = Self.add(extra, Self.add(max(0, f), max(0, j)))
        }
        let peak = Self.add(Self.add(download, scratch), Self.add(extra, plans.isEmpty ? 0 : max(0, safetyReserveBytes)))
        return SyncCapacityEstimate(downloadBytes: download, peakBytes: peak, freeBytes: max(0, freeBytes),
                                    measured: measured)
    }

    /// Saturating addition: an absurd announced length must not wrap into a small number.
    static func add(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? Int.max : sum
    }
}

/// Splits a batch into the plans that fit and those deferred to a later round, in offer order. A plan joins the batch
/// only when the estimate of everything admitted so far plus that plan is ready; the rest wait (RFC: «Later rounds may
/// defer individual plans. Never undo other durable commits»).
public struct SyncCapacityFit: Equatable, Sendable {
    public var admitted: [WireUUID]
    public var deferred: [WireUUID]
    /// The estimate of the admitted plans.
    public var estimate: SyncCapacityEstimate

    /// `held` is asked once per unique hash (it may be a database lookup and a file stat per call). With the default
    /// estimator the fit is incremental: each plan adds its own delta to the running totals, so the cost grows with the
    /// number of objects, not plans × admitted plans × objects (review round 3). Another estimator is re-run per plan
    /// over the admitted ones, still with the memoized `held`.
    public static func fit(plans: [SyncPlanCost], estimator: SyncCapacityEstimator, held: (SHA256Hex) -> Int,
                           freeBytes: Int) -> SyncCapacityFit {
        var memo: [SHA256Hex: Int] = [:]
        func cached(_ h: SHA256Hex) -> Int {
            if let v = memo[h] { return v }
            let v = held(h)
            memo[h] = v
            return v
        }
        guard let d = estimator as? SyncDefaultCapacityEstimator else {
            var chosen: [SyncPlanCost] = []
            var deferred: [WireUUID] = []
            for plan in plans {
                let trial = estimator.estimate(plans: chosen + [plan], held: cached, freeBytes: freeBytes)
                if trial.ready { chosen.append(plan) } else { deferred.append(plan.plan) }
            }
            return SyncCapacityFit(admitted: chosen.map(\.plan), deferred: deferred,
                                   estimate: estimator.estimate(plans: chosen, held: cached, freeBytes: freeBytes))
        }
        typealias Add = SyncDefaultCapacityEstimator
        func missing(_ hash: SHA256Hex, _ bytes: Int) -> Int { max(0, bytes - max(0, cached(hash))) }
        var announced: [SHA256Hex: Int] = [:]
        var download = 0, scratch = 0, extra = 0
        var admitted: [WireUUID] = [], deferred: [WireUUID] = []
        var current = SyncCapacityEstimate(downloadBytes: 0, peakBytes: 0, freeBytes: max(0, freeBytes), measured: true)
        for plan in plans {
            guard let s = plan.apply.scratchBytes, let f = plan.apply.finalCopyBytes, let j = plan.apply.journalBytes else {
                deferred.append(plan.plan) // An unmeasured plan makes any batch holding it unmeasured, never ready.
                continue
            }
            var delta: [SHA256Hex: Int] = [:]
            for o in plan.objects where o.bytes > max(delta[o.hash] ?? 0, announced[o.hash] ?? 0) { delta[o.hash] = o.bytes }
            var tDownload = download
            for (h, b) in delta { tDownload = Add.add(tDownload, missing(h, b) - missing(h, announced[h] ?? 0)) }
            let tScratch = max(scratch, max(0, s)), tExtra = Add.add(extra, Add.add(max(0, f), max(0, j)))
            let peak = Add.add(Add.add(tDownload, tScratch), Add.add(tExtra, max(0, d.safetyReserveBytes)))
            let trial = SyncCapacityEstimate(downloadBytes: tDownload, peakBytes: peak, freeBytes: max(0, freeBytes), measured: true)
            if trial.ready {
                for (h, b) in delta { announced[h] = b }
                download = tDownload
                scratch = tScratch
                extra = tExtra
                admitted.append(plan.plan)
                current = trial
            } else {
                deferred.append(plan.plan)
            }
        }
        return SyncCapacityFit(admitted: admitted, deferred: deferred, estimate: current)
    }
}

/// NO_SPACE on the local side. `deficitBytes` is exact and stays local; the peer only learns ERROR(NO_SPACE).
public enum SyncCapacityError: Error, Equatable, Sendable {
    /// The estimate has an unknown bound.
    case unmeasured
    case noSpace(deficitBytes: Int)
}

/// Local reservations for the plans being received (RFC «Space reservation» 2).
///
/// `reserve` books a plan's peak when the batch starts; `consume` moves bytes from reserved to written as staging
/// proceeds; `recheck` runs before every write and before the commit and requires the volume to still hold every
/// outstanding reservation. A failed recheck releases that plan's reservation and throws `noSpace`; the caller deletes
/// the plan's unverified staging, keeps committed content and may replan with a smaller selection.
public final class SyncSpaceReservations: @unchecked Sendable {
    private let provider: SyncFreeSpaceProvider
    private let lock = NSLock()
    private var reserved: [WireUUID: Int] = [:]
    private var consumed: [WireUUID: Int] = [:]

    public init(provider: SyncFreeSpaceProvider) {
        self.provider = provider
    }

    /// Bytes still promised to plans and not yet written.
    public var outstandingBytes: Int {
        lock.withLock { reserved.keys.reduce(0) { SyncDefaultCapacityEstimator.add($0, remaining($1)) } }
    }

    public func reservedPlans() -> [WireUUID] { lock.withLock { reserved.keys.sorted() } }

    /// Reserves `bytes` for `plan` (replacing a previous reservation for it) if the volume holds them on top of the
    /// other outstanding reservations.
    public func reserve(plan: WireUUID, bytes: Int) throws {
        let free = try provider.freeBytes()
        try lock.withLock {
            let others = reserved.keys.filter { $0 != plan }.reduce(0) { SyncDefaultCapacityEstimator.add($0, remaining($1)) }
            let need = SyncDefaultCapacityEstimator.add(others, max(0, bytes))
            if need > free { throw SyncCapacityError.noSpace(deficitBytes: need - free) }
            reserved[plan] = max(0, bytes)
            consumed[plan] = 0
        }
    }

    /// Reserves the peak of a whole batch under one key (the first admitted plan stands for the batch) after checking
    /// that the estimate is ready.
    public func reserve(batch plan: WireUUID, estimate: SyncCapacityEstimate) throws {
        guard estimate.measured else { throw SyncCapacityError.unmeasured }
        guard estimate.ready else { throw SyncCapacityError.noSpace(deficitBytes: estimate.deficitBytes) }
        try reserve(plan: plan, bytes: estimate.peakBytes)
    }

    /// Records bytes written for `plan`; they no longer count as outstanding because the volume already lost them.
    public func consume(plan: WireUUID, bytes: Int) {
        lock.withLock {
            guard reserved[plan] != nil else { return }
            consumed[plan] = SyncDefaultCapacityEstimator.add(consumed[plan] ?? 0, max(0, bytes))
        }
    }

    /// Before a write of `upcoming` bytes or a commit: the volume must still hold every outstanding reservation. On
    /// failure `plan` is released and `noSpace` carries the exact local deficit.
    public func recheck(plan: WireUUID, upcoming: Int = 0) throws {
        let free = try provider.freeBytes()
        try lock.withLock {
            let outstanding = reserved.keys.reduce(0) { SyncDefaultCapacityEstimator.add($0, remaining($1)) }
            let ownRemaining = remaining(plan)
            let need = SyncDefaultCapacityEstimator.add(outstanding, max(0, upcoming - ownRemaining))
            if need > free {
                reserved[plan] = nil
                consumed[plan] = nil
                throw SyncCapacityError.noSpace(deficitBytes: need - free)
            }
        }
    }

    public func release(plan: WireUUID) {
        lock.withLock {
            reserved[plan] = nil
            consumed[plan] = nil
        }
    }

    public func releaseAll() {
        lock.withLock {
            reserved.removeAll()
            consumed.removeAll()
        }
    }

    private func remaining(_ plan: WireUUID) -> Int {
        max(0, (reserved[plan] ?? 0) - (consumed[plan] ?? 0))
    }
}
