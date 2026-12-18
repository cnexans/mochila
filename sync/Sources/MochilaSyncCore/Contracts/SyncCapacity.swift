import Foundation

/// Local costs of applying one plan beyond its download, reported by the adapter (RFC «Space reservation»).
/// Nil fields mean the bound is unknown, which blocks transfer until measured.
public struct SyncApplyCost: Equatable, Sendable {
    /// Peak scratch space while decoding or rebuilding.
    public var scratchBytes: Int?
    /// Extra final copies (for example a moved asset on another volume). Same-volume renames count zero.
    public var finalCopyBytes: Int?
    /// SQLite journal or WAL growth for the transaction.
    public var journalBytes: Int?

    public init(scratchBytes: Int?, finalCopyBytes: Int?, journalBytes: Int?) {
        self.scratchBytes = scratchBytes
        self.finalCopyBytes = finalCopyBytes
        self.journalBytes = journalBytes
    }

    public static let zero = SyncApplyCost(scratchBytes: 0, finalCopyBytes: 0, journalBytes: 0)
}

/// One incoming plan as the estimator sees it: authorized objects (hash, bytes), some already held locally.
public struct SyncPlanCost: Equatable, Sendable {
    public var plan: WireUUID
    public var objects: [SyncMessage.ObjectEntry]
    public var apply: SyncApplyCost

    public init(plan: WireUUID, objects: [SyncMessage.ObjectEntry], apply: SyncApplyCost) {
        self.plan = plan
        self.objects = objects
        self.apply = apply
    }
}

/// The local decision for one batch. Exact bytes stay local; CAPACITY discloses only rounded MB and `ready`.
public struct SyncCapacityEstimate: Equatable, Sendable {
    /// Missing bytes after deduplicating hashes across plans and subtracting objects already held.
    public var downloadBytes: Int
    /// Download plus the maximum concurrent scratch, extra copies, journal growth and the safety reserve.
    public var peakBytes: Int
    public var freeBytes: Int
    /// False when any bound is unknown.
    public var measured: Bool

    public init(downloadBytes: Int, peakBytes: Int, freeBytes: Int, measured: Bool) {
        self.downloadBytes = downloadBytes
        self.peakBytes = peakBytes
        self.freeBytes = freeBytes
        self.measured = measured
    }

    public var ready: Bool { measured && peakBytes <= freeBytes }
    /// Bytes missing to become ready (0 when ready or unmeasured).
    public var deficitBytes: Int { measured ? max(0, peakBytes - freeBytes) : 0 }

    /// Costs round up, available space rounds down (WIRE «Planning and receipts» 1). MB = 10^6 bytes.
    public static func megabytesUp(_ bytes: Int) -> Int { bytes <= 0 ? 0 : (bytes - 1) / 1_000_000 + 1 }
    public static func megabytesDown(_ bytes: Int) -> Int { max(0, bytes) / 1_000_000 }

    /// The selection screen's «Necesita» before any plan, identical on every platform: nothing for an empty
    /// selection, otherwise the staged download, its final copy and the safety reserve.
    public static func selectionPeak(downloadBytes: Int,
                                     reserveBytes: Int = SyncDefaultCapacityEstimator.defaultSafetyReserveBytes) -> Int {
        downloadBytes <= 0 ? 0 : downloadBytes * 2 + reserveBytes
    }

    public func capacity(epoch: WireUUID) -> SyncMessage.Capacity {
        SyncMessage.Capacity(epoch: epoch, downloadMB: Self.megabytesUp(downloadBytes),
                             peakMB: Self.megabytesUp(peakBytes), freeMB: Self.megabytesDown(freeBytes), ready: ready)
    }
}

/// Reports free bytes on the volume holding the library (statfs / StatFs). The e2e harness may override it in Debug.
public protocol SyncFreeSpaceProvider: AnyObject {
    func freeBytes() throws -> Int
}

/// Computes the receiver's estimate for a batch of plans (owner: T1). `held` answers whether a hash is already stored
/// locally (verified payload, asset or staged prefix counts only for its verified length).
public protocol SyncCapacityEstimator {
    func estimate(plans: [SyncPlanCost], held: (SHA256Hex) -> Int, freeBytes: Int) -> SyncCapacityEstimate
}
