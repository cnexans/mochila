import Foundation

/// Pins of paired peers for one app (RFC «Connection lifecycle» 2 and 4). The TLS layer asks it whether a presented key
/// may open a session; only pairing adds pins. A changed key is never accepted silently: it is simply not trusted.
public protocol SyncTrustStore: AnyObject {
    func peer(pin: SHA256Hex) throws -> SyncPeer?
    func peers() throws -> [SyncPeer]
    /// Adds or replaces the peer with this pin (pairing only).
    func trust(_ peer: SyncPeer) throws
    /// Drops the pin and every grant, pending transfer and receipt cursor for it (RFC: «Olvidar dispositivo»).
    /// Received content and reviews stay.
    func forget(pin: SHA256Hex) throws
}

/// Persistence of the engine's `mochila_sync_*` tables (owner: track T1, CONTRACTS.md). All methods run on the host's
/// connection through `SyncSQL`; callers group them with `transaction` so that document data written by the adapter,
/// mappings, history and the receipt commit in one SQLite transaction (RFC «Incremental transfer and recovery»).
///
/// Tables are created idempotently by `enable()` when the user turns sync on, never by an app migration, so stores that
/// never enable sync (Lecturas) never get them. Kotlin twin: `SyncStore` in SyncStore.kt.
public protocol SyncStore: SyncTrustStore {
    /// The host connection; adapters write document rows through the same object inside `transaction`.
    var sql: SyncSQL { get }

    /// Creates the engine tables if missing and records this installation's UUID on first call.
    func enable() throws
    /// True once `enable()` ran on this database.
    func isEnabled() throws -> Bool
    /// This installation's UUID (revision author). Stable once created.
    func installation() throws -> WireUUID

    /// Runs `body` atomically, joining an open host transaction as a savepoint.
    func transaction<T>(_ body: () throws -> T) throws -> T

    // MARK: Consent (per app, default off: RFC «Consent and lifecycle»)

    func consent() throws -> Bool
    func setConsent(_ granted: Bool) throws
    func paused() throws -> Bool
    func setPaused(_ paused: Bool) throws

    // MARK: Peers

    func recordContact(pin: SHA256Hex, at: Date) throws

    // MARK: Grants and epochs

    /// The newest grant for the peer in any state, or nil before the first proposal.
    func grant(peer: SHA256Hex) throws -> SyncGrant?
    /// Saves a proposal or a state change. A new epoch replaces the previous one only when it becomes active; revoking
    /// takes effect immediately.
    func saveGrant(_ grant: SyncGrant) throws

    // MARK: Revisions and heads

    /// Records a revision (local export or received). Idempotent for the same (doc, rev, digest); a different digest
    /// for a known (doc, rev) throws.
    func saveRevision(_ revision: SyncStoredRevision) throws
    func revision(doc: WireUUID, rev: WireUUID) throws -> SyncStoredRevision?
    /// Revisions reachable from `rev` within `budget` records, for classification and HISTORY replies.
    func ancestry(doc: WireUUID, from rev: WireUUID, budget: Int) throws -> [SyncRevisionRecord]
    /// The applied head of each document this device holds (normally one; more only while a review is open).
    func heads(doc: WireUUID) throws -> [SyncStoredRevision]
    func setHead(doc: WireUUID, rev: WireUUID) throws
    /// The head the peer last acknowledged with COMMITTED (the applied cursor). STORED never advances it.
    func acknowledgedHead(peer: SHA256Hex, doc: WireUUID) throws -> WireUUID?
    func setAcknowledgedHead(peer: SHA256Hex, doc: WireUUID, rev: WireUUID) throws
    /// Canonical manifest bytes kept for revisions this device can still forward unchanged.
    func manifest(digest: SHA256Hex) throws -> Data?
    func saveManifest(_ bytes: Data, digest: SHA256Hex) throws

    // MARK: Receipts

    func receipt(plan: WireUUID) throws -> SyncStoredReceipt?
    func saveReceipt(_ receipt: SyncStoredReceipt) throws

    // MARK: Logical ID mappings (RFC: wire-to-local mappings independent of native IDs)

    /// `kind` is an adapter-chosen namespace such as "notebook" or "card".
    func logicalID(kind: String, local: String) throws -> WireUUID?
    func localID(kind: String, logical: WireUUID) throws -> String?
    func map(kind: String, local: String, logical: WireUUID) throws

    // MARK: Pending transfers

    func pendingTransfers(peer: SHA256Hex) throws -> [SyncPendingTransfer]
    func savePendingTransfer(_ transfer: SyncPendingTransfer) throws
    func removePendingTransfer(plan: WireUUID, hash: SHA256Hex) throws
    /// The peer's pending rows for one object, ordered by plan (one indexed lookup, not a scan of every row).
    func pendingTransfers(peer: SHA256Hex, hash: SHA256Hex) throws -> [SyncPendingTransfer]
    /// Removes the peer's rows of `plan` (when given) and every row of theirs for one of `hashes`.
    func removePendingTransfers(peer: SHA256Hex, plan: WireUUID?, hashes: Set<SHA256Hex>) throws

    // MARK: Reviews

    func reviews() throws -> [SyncReviewRecord]
    func review(id: WireUUID) throws -> SyncReviewRecord?
    func saveReview(_ review: SyncReviewRecord) throws

    // MARK: Trash markers

    func trashMarkers() throws -> [SyncTrashMarker]
    func saveTrashMarker(_ marker: SyncTrashMarker) throws
    /// Marks payloads older than the retention as not restorable and returns the affected documents. Markers stay.
    func expireTrash(now: Date) throws -> [WireUUID]

    // MARK: Engine bookkeeping (added by the engine track; defaulted so other conformers still compile)

    /// Every grant row for the peer, oldest first: at most one active agreement plus pending or revoked epochs.
    func grants(peer: SHA256Hex) throws -> [SyncGrant]
    /// The adapter generation up to which local changes were captured as revisions.
    func generationCursor() throws -> Int64
    func setGenerationCursor(_ generation: Int64) throws
    /// Records ancestry learned from HISTORY (no kind or author); `ancestry` walks these too.
    func saveHistory(doc: WireUUID, records: [SyncRevisionRecord]) throws
}

extension SyncStore {
    public func pendingTransfers(peer: SHA256Hex, hash: SHA256Hex) throws -> [SyncPendingTransfer] {
        try pendingTransfers(peer: peer).filter { $0.hash == hash }
    }

    public func removePendingTransfers(peer: SHA256Hex, plan: WireUUID?, hashes: Set<SHA256Hex>) throws {
        for t in try pendingTransfers(peer: peer) where t.plan == plan || hashes.contains(t.hash) {
            try removePendingTransfer(plan: t.plan, hash: t.hash)
        }
    }

    public func grants(peer: SHA256Hex) throws -> [SyncGrant] { try grant(peer: peer).map { [$0] } ?? [] }
    public func generationCursor() throws -> Int64 { throw SyncNotImplemented("generationCursor") }
    public func setGenerationCursor(_ generation: Int64) throws { throw SyncNotImplemented("setGenerationCursor") }
    public func saveHistory(doc: WireUUID, records: [SyncRevisionRecord]) throws {
        throw SyncNotImplemented("saveHistory")
    }
}
