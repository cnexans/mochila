import CryptoKit
import Foundation
import XCTest
@testable import MochilaSyncCore
@testable import MochilaSyncNet

/// Sessions over the real NWConnection TLS transport. Kotlin twin: `SessionOverTlsTest`.
final class SessionOverTLSTests: XCTestCase {
    private final class PhaseHooks: SyncSessionHooks, @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [SyncSessionPhase] = []
        func decide(_ proposal: SyncScopeProposal) async -> Bool { true }
        func event(_ event: SyncSessionEvent) {
            if case .phase(let p) = event { lock.withLock { seen.append(p) } }
        }
        var phases: [SyncSessionPhase] { lock.withLock { seen } }
    }

    private final class Unlimited: SyncFreeSpaceProvider { func freeBytes() throws -> Int { 1 << 40 } }

    private struct Peer {
        let store: SQLSyncStore
        let adapter: SyncFakeAdapter
        let library: WireUUID
        let dir: URL
        let identity: SyncLocalIdentity
        let hooks = PhaseHooks()

        func session() -> SyncSession {
            let ctx = SyncSessionContext(configuration: SyncSessionConfiguration(app: "fake", localPin: identity.pin), store: store,
                                         adapter: adapter, estimator: SyncDefaultCapacityEstimator(safetyReserveBytes: 0),
                                         freeSpace: Unlimited(), hooks: hooks, stagingDirectory: dir.appendingPathComponent("staging"))
            return SyncSession(context: ctx)
        }
    }

    private func peer(_ name: String, root: URL, docs: Int, notes: Int) throws -> Peer {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sql = try SyncSQLiteConnection(path: dir.appendingPathComponent("lib.sqlite").path)
        let store = SQLSyncStore(sql: sql)
        try store.enable(installation: SyncIDs.label("installation:" + name))
        let library = SyncIDs.label("library:" + name)
        let adapter = try SyncFakeAdapter(sql: sql, library: library)
        try sql.transaction {
            for d in 0..<docs {
                let doc = SyncIDs.label("doc:\(name):\(d)")
                try adapter.createDoc(doc, title: "d\(d)")
                for n in 0..<notes { try adapter.setNote(doc, note: SyncIDs.label("note:\(name):\(d):\(n)"), text: "t\(n)") }
            }
        }
        return Peer(store: store, adapter: adapter, library: library, dir: dir, identity: try newIdentity())
    }

    /// Both devices already hold libraries: each side's PLAN and OBJECTS pages far exceed the read-ahead and the socket
    /// buffers. Before the outbox both writers blocked forever in phase «plan»; now both reach the transfer.
    func testTwoLargeLibrariesPlanBothWaysOverTLS() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tls-plan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try peer("a", root: root, docs: 8, notes: 2000), b = try peer("b", root: root, docs: 8, notes: 2000)
        let at = Date(timeIntervalSince1970: 0)
        try a.store.trust(SyncPeer(pin: b.identity.pin, installation: SyncIDs.label("installation:b"), name: "b", platform: .mac, pairedAt: at))
        try b.store.trust(SyncPeer(pin: a.identity.pin, installation: SyncIDs.label("installation:a"), name: "a", platform: .mac, pairedAt: at))
        let ra = [SyncMessage.SubscribeRoot(id: a.library, recursive: true)]
        let rb = [SyncMessage.SubscribeRoot(id: b.library, recursive: true)]
        let epoch = SyncIDs.label("epoch:1")
        try a.store.saveGrant(SyncGrant(peer: b.identity.pin, epoch: epoch, outgoing: ra, incoming: rb, state: .active, updatedAt: at))
        try b.store.saveGrant(SyncGrant(peer: a.identity.pin, epoch: epoch, outgoing: rb, incoming: ra, state: .active, updatedAt: at))

        let inbox = Inbox()
        let server = SyncNWConnector(identity: b.identity, listenHost: "127.0.0.1")
        defer { server.stopListening() }
        let port = try await server.listen(port: 0, isAcceptable: { $0 == a.identity.pin }, accept: { inbox.add($0) })
        let client = try await SyncNWConnector(identity: a.identity).connect(to: SyncEndpoint(host: "127.0.0.1", port: port),
                                                                              pin: b.identity.pin)
        let serverSide = try await inbox.first()
        let sa = a.session(), sb = b.session()
        let ta = Task { await sa.run(over: client) }
        let tb = Task { await sb.run(over: serverSide) }
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline, !(a.hooks.phases.contains(.transfer) && b.hooks.phases.contains(.transfer)) {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let reached = a.hooks.phases.contains(.transfer) && b.hooks.phases.contains(.transfer)
        sa.cancel()
        sb.cancel()
        client.close()
        serverSide.close()
        _ = await (ta.value, tb.value)
        XCTAssertTrue(reached, "a=\(a.hooks.phases) b=\(b.hooks.phases)")
    }
}
