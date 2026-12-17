import Foundation
@_spi(Sync) import LibretaCore
import MochilaSyncCore

/// Session hooks of the Libreta service: a scope proposal is approved only when the user approved one from that peer
/// beforehand (`LibretaSyncService.approve(peer:)`, consumed by the next proposal), and events are kept for status
/// and tests. IDs only, never titles.
public final class LibretaSyncHooks: SyncSessionHooks, @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [SyncSessionEvent] = []
    weak var service: LibretaSyncService?
    /// Extra observer (CLI progress, tests).
    public var onEvent: ((SyncSessionEvent) -> Void)?

    public var events: [SyncSessionEvent] { lock.withLock { _events } }

    public func decide(_ proposal: SyncScopeProposal) async -> Bool {
        (try? service?.consumeApproval(peer: proposal.peer)) ?? false
    }

    public func event(_ event: SyncSessionEvent) {
        lock.withLock { _events.append(event) }
        onEvent?(event)
    }

    public func reset() { lock.withLock { _events = [] } }
}

public enum LibretaSyncServiceError: String, Error, Sendable {
    case notEnabled = "not_enabled"
    case unknownPeer = "unknown_peer"
}

/// One peer as `status` reports it.
public struct LibretaSyncPeerStatus: Equatable, Sendable {
    public var peer: SyncPeer
    public var grants: [SyncGrant]
    public var approvalPending: Bool
}

public struct LibretaSyncStatus: Equatable, Sendable {
    public var enabled: Bool
    public var installation: WireUUID?
    public var generation: Int64
    /// Documents with a sync head (exported or received).
    public var documents: Int
    public var pendingTransfers: Int
    public var peers: [LibretaSyncPeerStatus]
}

/// The Libreta sync service (RFC delivery step 2): binds the library, the `SyncStore` over the library's own SQLite
/// connection, the adapter and the session engine. Transport, identity and pairing are the caller's (the CLI uses
/// MochilaSyncNet; the apps their SyncController), so this target links no network code. Kotlin twin:
/// `LibretaSyncService` in dev.libreta:sync.
public final class LibretaSyncService {
    public static let app = LibretaSyncExporter.app

    public let store: LibretaStore
    public let sql: LibretaSyncSQL
    public let engine: SQLSyncStore
    public let adapter: LibretaSyncAdapter
    public let hooks = LibretaSyncHooks()
    public var freeSpace: SyncFreeSpaceProvider
    public var clock: SyncClock = SyncSystemClock()

    public init(store: LibretaStore, allocator: LibretaSyncIDAllocator = .random, probe: LibretaDirtyEditorProbe? = nil) {
        self.store = store
        sql = LibretaSyncSQL(store: store)
        engine = SQLSyncStore(sql: sql)
        adapter = LibretaSyncAdapter(store: store, sql: sql, ids: SyncStoreIDMap(store: engine), allocator: allocator, probe: probe)
        freeSpace = SyncVolumeFreeSpace(url: store.syncStagingURL.deletingLastPathComponent())
        hooks.service = self
        adapter.scope = { [weak self] in try self?.scopeDocuments() ?? [] }
    }

    /// Documents in the scope of any active grant with any peer, plus the library ID when one covers the whole library
    /// (then root placement is visible). Export widens visibility with it. A proposed or locally approved grant
    /// discloses nothing yet (PRD «App or scope unauthorized»); the engine captures again once it activates.
    /// Accepted exception (REVIEW.md): one revision serves every peer, so a parent active with peer C stays visible by
    /// ID in a manifest that peer B receives.
    public func scopeDocuments() throws -> Set<WireUUID> {
        var out = Set<WireUUID>()
        for peer in try engine.peers() {
            for g in try engine.grants(peer: peer.pin) where g.state == .active {
                let roots = g.outgoing + g.incoming
                if roots.contains(where: { $0.id == LibretaSyncExporter.libraryID }) { out.insert(LibretaSyncExporter.libraryID) }
                out.formUnion(try adapter.documents(in: roots))
            }
        }
        return out
    }

    /// Private, persistent staging for incoming objects (resume survives a restart).
    public var stagingDirectory: URL { store.syncStagingURL.appendingPathComponent("engine", isDirectory: true) }

    static let approvals = "CREATE TABLE IF NOT EXISTS libreta_sync_approvals (peer TEXT PRIMARY KEY NOT NULL)"

    // MARK: Enable

    public var isEnabled: Bool { ((try? engine.isEnabled()) ?? false) && ((try? store.isSyncTrackingEnabled) ?? false) }

    /// Creates the engine and adapter tables in the library database and turns change capture on. Idempotent.
    public func enable(installation: WireUUID? = nil) throws {
        try engine.enable(installation: installation)
        try adapter.enable()
        try sql.execute(Self.approvals, [])
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
    }

    func requireEnabled() throws {
        guard isEnabled else { throw LibretaSyncServiceError.notEnabled }
    }

    public func installation() throws -> WireUUID { try engine.installation() }

    // MARK: Peers

    public func trust(_ peer: SyncPeer) throws {
        try requireEnabled()
        try engine.trust(peer)
    }

    public func peers() throws -> [SyncPeer] { try engine.peers() }

    /// Forgets the peer: its pin, grants, acknowledgements and pending transfers. Content already received stays.
    public func forget(peer: SHA256Hex) throws {
        try engine.forget(pin: peer)
        try sql.execute("DELETE FROM libreta_sync_approvals WHERE peer = ?", [.text(peer.string)])
    }

    // MARK: Selection

    public func libraryRoot() throws -> SyncMessage.SubscribeRoot {
        SyncMessage.SubscribeRoot(id: LibretaSyncExporter.libraryID, recursive: true)
    }

    public func root(notebook id: String) throws -> SyncMessage.SubscribeRoot {
        guard let n = try store.notebook(id), n.deletedAt == nil else { throw SyncAdapterError(.invalidObject, "notebook") }
        return SyncMessage.SubscribeRoot(id: try adapter.exporter.logical(LibretaSyncKind.notebook, n.id), recursive: false)
    }

    public func root(folder id: String) throws -> SyncMessage.SubscribeRoot {
        guard let f = try store.folder(id), f.deletedAt == nil else { throw SyncAdapterError(.invalidObject, "folder") }
        return SyncMessage.SubscribeRoot(id: try adapter.exporter.logical(LibretaSyncKind.folder, f.id), recursive: true)
    }

    /// Proposes `roots` (this device's offer) to a trusted peer; both screens confirm it in the next session.
    @discardableResult
    public func propose(peer: SHA256Hex, roots: [SyncMessage.SubscribeRoot], epoch: WireUUID = .random()) throws -> SyncGrant {
        try requireEnabled()
        guard try engine.peer(pin: peer) != nil else { throw LibretaSyncServiceError.unknownPeer }
        let grants = try engine.grants(peer: peer)
        for g in grants where g.state == .proposed || g.state == .approvedLocally { try engine.deleteGrant(peer: peer, epoch: g.epoch) }
        let active = grants.first { $0.state == .active }
        let g = SyncGrant(peer: peer, epoch: epoch, outgoing: roots.sorted { $0.id < $1.id }, incoming: active?.incoming ?? [],
                          state: .proposed, updatedAt: clock.now())
        try engine.saveGrant(g)
        return g
    }

    /// The user approves the next scope proposal from `peer` (the CLI's stand-in for the approval screen).
    public func approve(peer: SHA256Hex) throws {
        try requireEnabled()
        guard try engine.peer(pin: peer) != nil else { throw LibretaSyncServiceError.unknownPeer }
        try sql.execute("INSERT OR IGNORE INTO libreta_sync_approvals (peer) VALUES (?)", [.text(peer.string)])
    }

    func consumeApproval(peer: SHA256Hex) throws -> Bool {
        try sql.execute("DELETE FROM libreta_sync_approvals WHERE peer = ?", [.text(peer.string)]) > 0
    }

    /// Stops syncing with `peer`: the active grant becomes revoked (the peer learns it in the next session) and any
    /// pending proposal is dropped. Local content stays; further edits stay local.
    public func revoke(peer: SHA256Hex) throws {
        try requireEnabled()
        for var g in try engine.grants(peer: peer) {
            switch g.state {
            case .active:
                g.state = .revoked
                g.updatedAt = clock.now()
                try engine.saveGrant(g)
            case .proposed, .approvedLocally:
                try engine.deleteGrant(peer: peer, epoch: g.epoch)
            case .revoked:
                break
            }
        }
    }

    // MARK: Rounds

    public func session(localPin: SHA256Hex, manual: Bool = false, ids: (() -> WireUUID)? = nil) -> SyncSession {
        let config = SyncSessionConfiguration(app: Self.app, adapterVersion: adapter.adapterVersion, manual: manual, localPin: localPin)
        let ctx = SyncSessionContext(configuration: config, store: engine, adapter: adapter, estimator: SyncDefaultCapacityEstimator(),
                                     freeSpace: freeSpace, hooks: hooks, stagingDirectory: stagingDirectory)
        return SyncSession(context: ctx, clock: clock, ids: ids ?? WireUUID.random)
    }

    /// Runs one session (HELLO through DONE) with the peer behind `transport`.
    public func round(over transport: SyncTransport, localPin: SHA256Hex) async -> SyncSessionSummary {
        guard isEnabled else { transport.close(); return SyncSessionSummary(end: .error(.unauthorized)) }
        return await session(localPin: localPin).run(over: transport)
    }

    // MARK: Status

    public func status() throws -> LibretaSyncStatus {
        guard isEnabled else {
            return LibretaSyncStatus(enabled: false, installation: nil, generation: 0, documents: 0, pendingTransfers: 0, peers: [])
        }
        let docs = try sql.query("SELECT COUNT(DISTINCT doc) AS n FROM mochila_sync_heads", []).first?.int("n") ?? 0
        let pending = try engine.allPendingTransfers().count
        let approvals = Set(try sql.query("SELECT peer FROM libreta_sync_approvals", []).compactMap { $0.text("peer") })
        let peers = try engine.peers().sorted { $0.pin < $1.pin }.map {
            LibretaSyncPeerStatus(peer: $0, grants: try engine.grants(peer: $0.pin), approvalPending: approvals.contains($0.pin.string))
        }
        return LibretaSyncStatus(enabled: true, installation: try engine.installation(), generation: try store.syncGeneration(),
                                 documents: Int(docs), pendingTransfers: pending, peers: peers)
    }
}
