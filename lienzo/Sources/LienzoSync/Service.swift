import Foundation
import LienzoCore
import MochilaSyncCore

/// Glue between one Lienzo library and the shared engine (Kotlin twin: `LienzoSyncService`): the adapter, the
/// `mochila_sync_*` store on the library's own connection (so board rows, mappings, history and receipts commit in one
/// transaction), trust, grants and one `SyncSession` per connection. Transport-agnostic: the CLI and the apps bring
/// the TLS connection (MochilaSyncNet), tests bring `SyncMemoryTransport`.
public final class LienzoSyncService {
    public let store: LienzoStore
    public let adapter: LienzoSyncAdapter
    public let engine: SQLSyncStore

    public init(store: LienzoStore) {
        self.store = store
        adapter = LienzoSyncAdapter(store: store)
        engine = SQLSyncStore(sql: LienzoSyncSQL(store: store))
        adapter.scope = { [weak self] in try self?.scopeDocuments() ?? [] }
    }

    /// Creates the adapter and engine tables (idempotent) and turns change capture on.
    public func enable() throws {
        try adapter.enable()
        try engine.enable()
    }

    /// Private directory for staged objects of incoming plans, inside the library (same volume as the assets).
    public var stagingDirectory: URL { store.location.root.appendingPathComponent(".sync/staging", isDirectory: true) }

    /// The library root's logical ID (what «Todo Lienzo» offers).
    public func library() throws -> WireUUID {
        try adapter.ids.logicalOrCreate(.board, LienzoSyncAdapter.libraryLocalID)
    }

    /// The logical ID of a board (allocated on first use).
    public func logicalBoard(_ boardId: String) throws -> WireUUID {
        try adapter.ids.logicalOrCreate(.board, boardId)
    }

    public func trust(pin: SHA256Hex, name: String, platform: SyncPlatform = .other, installation: WireUUID = .random(),
                      at: Date = Date()) throws {
        try engine.trust(SyncPeer(pin: pin, installation: installation, name: name, platform: platform, pairedAt: at))
    }

    /// Proposes offering `roots` to `peer`; the next session asks the peer to approve the exact selection. Returns the
    /// proposal epoch.
    @discardableResult
    public func propose(peer: SHA256Hex, roots: [SyncMessage.SubscribeRoot], epoch: WireUUID = .random(),
                        at: Date = Date()) throws -> WireUUID {
        guard try engine.peer(pin: peer) != nil else { throw LienzoError(.invalid, "unknown peer: pair or trust it first") }
        let incoming = try engine.grants(peer: peer).first { $0.state == .active }?.incoming ?? []
        try engine.saveGrant(SyncGrant(peer: peer, epoch: epoch, outgoing: roots, incoming: incoming, state: .proposed,
                                       updatedAt: at))
        return epoch
    }

    /// Revokes the active grant with `peer`: later edits stay local; the peer is told at the next encounter.
    public func revoke(peer: SHA256Hex, at: Date = Date()) throws {
        for var g in try engine.grants(peer: peer) where g.state == .active {
            g.state = .revoked
            g.updatedAt = at
            try engine.saveGrant(g)
        }
    }

    /// Documents in the scope of any live grant (active, proposed or approved here) with any peer.
    public func scopeDocuments() throws -> Set<WireUUID> {
        var out = Set<WireUUID>()
        for peer in try engine.peers() {
            for g in try engine.grants(peer: peer.pin) where g.state != .revoked {
                var byID: [WireUUID: Bool] = [:]
                for r in g.outgoing + g.incoming { byID[r.id] = (byID[r.id] ?? false) || r.recursive }
                let roots = byID.map { SyncMessage.SubscribeRoot(id: $0.key, recursive: $0.value) }
                out.formUnion(try adapter.documents(in: roots))
            }
        }
        return out
    }

    /// One session with the peer at the other end of the transport given to `run(over:)`.
    public func session(localPin: SHA256Hex?, hooks: SyncSessionHooks, freeSpace: SyncFreeSpaceProvider? = nil,
                        manual: Bool = false, clock: SyncClock = SyncSystemClock(),
                        ids: @escaping () -> WireUUID = { .random() }) -> SyncSession {
        let config = SyncSessionConfiguration(app: LienzoSyncAdapter.appID, adapterVersion: adapter.adapterVersion,
                                              manual: manual, localPin: localPin)
        let context = SyncSessionContext(configuration: config, store: engine, adapter: adapter,
                                         estimator: SyncDefaultCapacityEstimator(),
                                         freeSpace: freeSpace ?? SyncVolumeFreeSpace(url: store.location.root), hooks: hooks,
                                         stagingDirectory: stagingDirectory)
        return SyncSession(context: context, clock: clock, ids: ids)
    }

    /// A summary as one JSON object (CLI output and the Kotlin interop tests read it).
    public static func describe(_ s: SyncSessionSummary) -> [String: JSONValue] {
        let end: String
        switch s.end {
        case .done: end = "done"
        case .cancelled: end = "cancelled"
        case .timedOut: end = "timedOut"
        case .error(let code): end = code.rawValue
        case .transport(let e): end = "transport:\(e)"
        }
        func name(_ o: SyncReceiptOutcome) -> String {
            switch o {
            case .committed: return "committed"
            case .stored: return "stored"
            case .conflict: return "conflict"
            case .rejected(let code): return "rejected:\(code.rawValue)"
            }
        }
        func outcomes(_ m: [WireUUID: SyncReceiptOutcome]) -> JSONValue {
            .object(Dictionary(uniqueKeysWithValues: m.map { ($0.key.string, JSONValue.string(name($0.value))) }))
        }
        return ["end": .string(end), "sent": outcomes(s.sent), "received": outcomes(s.received),
                "bytesIn": .number(Double(s.bytesIn)), "bytesOut": .number(Double(s.bytesOut))]
    }
}

/// Session hooks for unattended runs (CLI, tests): approve or refuse every proposal, keep the events.
public final class LienzoSyncAutoHooks: SyncSessionHooks, @unchecked Sendable {
    private let lock = NSLock()
    public let approve: Bool
    private var log: [SyncSessionEvent] = []

    public init(approve: Bool) { self.approve = approve }

    public func decide(_ proposal: SyncScopeProposal) async -> Bool { approve }

    public func event(_ event: SyncSessionEvent) { lock.withLock { log.append(event) } }

    public var events: [SyncSessionEvent] { lock.withLock { log } }

    /// Receipt outcomes by document for one direction, in event order (the last one wins).
    public func outcomes(_ direction: SyncPlanDirection) -> [WireUUID: SyncReceiptOutcome] {
        var out: [WireUUID: SyncReceiptOutcome] = [:]
        for case .outcome(_, let doc, let d, let o) in events where d == direction { out[doc] = o }
        return out
    }

    /// Forgets the events seen so far (one hooks object per device across rounds).
    public func reset() { lock.withLock { log.removeAll() } }

    /// ERROR codes reported per plan (UNSUPPORTED_TYPE blocks one board only).
    public var planErrors: [SyncErrorCode] {
        events.compactMap { if case .error(let code, let plan) = $0, plan != nil { return code } else { return nil } }
    }
}
