import Foundation
import XCTest
@testable import MochilaSyncCore

final class RecordingHooks: SyncSessionHooks, @unchecked Sendable {
    private let lock = NSLock()
    var approve = true
    var proposals: [SyncScopeProposal] = []
    var events: [SyncSessionEvent] = []
    var onEvent: ((SyncSessionEvent) -> Void)?

    func decide(_ proposal: SyncScopeProposal) async -> Bool {
        lock.withLock {
            proposals.append(proposal)
            return approve
        }
    }

    func event(_ event: SyncSessionEvent) {
        lock.withLock { events.append(event) }
        onEvent?(event)
    }
}

final class FixedFreeSpace: SyncFreeSpaceProvider {
    var bytes: Int
    init(_ bytes: Int) { self.bytes = bytes }
    func freeBytes() throws -> Int { bytes }
}

/// One installation of the fake app: its own SQLite file, engine store, adapter, pin and staging directory.
final class TestPeer {
    let name: String
    let dir: URL
    let sql: SyncSQLiteConnection
    let store: SQLSyncStore
    let adapter: SyncFakeAdapter
    let pin: SHA256Hex
    let library: WireUUID
    let ids: SyncSequentialIDs
    let hooks = RecordingHooks()
    let free = FixedFreeSpace(1 << 40)
    var app = "fake"
    var adapterVersion = 1
    var maxObjectBytes = 1 << 31
    var maxManifestBytes = SyncSessionConfiguration.defaultMaxManifestBytes
    var maxPeerEntries = SyncSessionConfiguration.defaultMaxPeerEntries
    var historyBudget = SyncRevisionGraph.maxRevisionsPerRound

    init(_ name: String, root: URL) throws {
        self.name = name
        dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        sql = try SyncSQLiteConnection(path: dir.appendingPathComponent("lib.sqlite").path)
        store = SQLSyncStore(sql: sql)
        try store.enable(installation: SyncIDs.label("installation:" + name))
        library = SyncIDs.label("library:" + name)
        adapter = try SyncFakeAdapter(sql: sql, library: library)
        pin = SHA256Hex.digest(of: Data(("peer:" + name).utf8))
        ids = SyncSequentialIDs(prefix: "rev:" + name + ":")
    }

    var staging: URL { dir.appendingPathComponent("staging") }

    func session(clock: SyncClock = SyncSystemClock()) -> SyncSession {
        var config = SyncSessionConfiguration(app: app, adapterVersion: adapterVersion, maxObjectBytes: maxObjectBytes,
                                              maxManifestBytes: maxManifestBytes, localPin: pin, maxPeerEntries: maxPeerEntries)
        config.historyBudget = historyBudget
        let ctx = SyncSessionContext(configuration: config, store: store, adapter: adapter,
                                     estimator: SyncDefaultCapacityEstimator(safetyReserveBytes: 0), freeSpace: free, hooks: hooks,
                                     stagingDirectory: staging)
        return SyncSession(context: ctx, clock: clock, ids: ids.next)
    }

    func trust(_ other: TestPeer) throws {
        try store.trust(SyncPeer(pin: other.pin, installation: SyncIDs.label("installation:" + other.name), name: other.name,
                                 platform: .mac, pairedAt: Date(timeIntervalSince1970: 0)))
    }

    func activeGrant(_ other: TestPeer) throws -> SyncGrant? {
        try store.grants(peer: other.pin).first { $0.state == .active }
    }

    func doc(_ label: String) -> WireUUID { SyncIDs.label("doc:" + label) }

    /// Total bytes of every staged file (complete or partial).
    /// Bytes of every staged file, in any per-peer subdirectory (directory entries themselves are not counted).
    func stagedBytes() -> Int {
        guard let e = FileManager.default.enumerator(at: staging, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return 0 }
        var sum = 0
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if v?.isRegularFile == true { sum += v?.fileSize ?? 0 }
        }
        return sum
    }
}

enum Sessions {
    static let epoch = SyncIDs.label("epoch:1")

    static func tempRoot() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("mochila-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Pairs both and activates one grant where each offers its whole library.
    static func grantAll(_ a: TestPeer, _ b: TestPeer, epoch: WireUUID = Sessions.epoch, also: [WireUUID] = []) throws {
        try a.trust(b)
        try b.trust(a)
        let extra = also.map { SyncMessage.SubscribeRoot(id: $0, recursive: true) }
        let ra = [SyncMessage.SubscribeRoot(id: a.library, recursive: true)] + extra
        let rb = [SyncMessage.SubscribeRoot(id: b.library, recursive: true)]
        let at = Date(timeIntervalSince1970: 0)
        try a.store.saveGrant(SyncGrant(peer: b.pin, epoch: epoch, outgoing: ra, incoming: rb, state: .active, updatedAt: at))
        try b.store.saveGrant(SyncGrant(peer: a.pin, epoch: epoch, outgoing: rb, incoming: ra, state: .active, updatedAt: at))
    }

    struct Result {
        var a: SyncSessionSummary
        var b: SyncSessionSummary
        var aSent: [SyncFrame]
        var bSent: [SyncFrame]
        var aSession: SyncSession
        var bSession: SyncSession

        func messages(_ frames: [SyncFrame]) -> [SyncMessage] {
            frames.filter { $0.kind == .json }.compactMap { try? SyncMessageCodec.decode($0.body) }
        }

        var aMessages: [SyncMessage] { messages(aSent) }
        var bMessages: [SyncMessage] { messages(bSent) }
        var all: [SyncMessage] { aMessages + bMessages }
    }

    /// Runs one session, `a` as initiator.
    static func run(_ a: TestPeer, _ b: TestPeer, faultsA: SyncFaultTransport.Faults = .init(),
                    faultsB: SyncFaultTransport.Faults = .init(), clockA: SyncClock = SyncSystemClock(),
                    clockB: SyncClock = SyncSystemClock()) async -> Result {
        let (ta, tb) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        let fa = SyncFaultTransport(ta, faults: faultsA), fb = SyncFaultTransport(tb, faults: faultsB)
        let sa = a.session(clock: clockA), sb = b.session(clock: clockB)
        async let ra = sa.run(over: fa)
        async let rb = sb.run(over: fb)
        let (x, y) = await (ra, rb)
        return Result(a: x, b: y, aSent: fa.log, bSent: fb.log, aSession: sa, bSession: sb)
    }
}

extension SyncMessage {
    var isMetadata: Bool {
        switch self {
        case .hello, .error: false
        default: true
        }
    }
}
