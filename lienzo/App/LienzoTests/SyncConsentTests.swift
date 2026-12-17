import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
@testable import MochilaSyncNet
import XCTest

/// A connector that never touches the network: counts listen / connect / stop calls.
final class CountingConnector: SyncConnector, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String: Int] = [:]
    func count(_ call: String) -> Int { lock.withLock { calls[call] ?? 0 } }
    private func bump(_ call: String) { lock.withLock { calls[call, default: 0] += 1 } }
    var listening: Bool { count("listen") > count("stopListening") }

    func connect(to endpoint: SyncEndpoint, pin: SHA256Hex) async throws -> SyncTransport {
        bump("connect")
        throw SyncTransportError.failed(reason: "test")
    }

    func listen(port: UInt16, isAcceptable: @escaping @Sendable (SHA256Hex) -> Bool,
                accept: @escaping @Sendable (SyncTransport) -> Void) async throws -> UInt16 {
        bump("listen")
        return 40_000
    }

    func stopListening() { bump("stopListening") }
}

/// RFC «Consent and lifecycle» on the real Lienzo wiring (SyncAppHost.dependencies over a throwaway library): no
/// listener or browser before consent, nothing under LIENZO_NO_NETWORK=1, everything stops on resign-active, a single
/// manual encounter while paused, and edits on the open board defer received changes.
@MainActor
final class SyncConsentTests: XCTestCase {
    var h: AppHarness!
    var discovery: SyncMemoryDiscovery!
    var connectors: [CountingConnector] = []

    override func setUp() async throws {
        h = try AppHarness()
        discovery = SyncMemoryDiscovery(network: SyncMemoryDiscoveryNetwork())
        connectors = []
    }

    override func tearDown() async throws {
        h.tearDown()
    }

    func controller(_ env: [String: String] = ["LIENZO_UI_TESTING": "1"], probe: SyncBoardProbe = SyncBoardProbe()) -> SyncController {
        var deps = SyncAppHost.dependencies(environment: env, store: h.store, probe: probe, deviceName: "Mac", platform: .mac)
        deps.discovery = discovery
        deps.makeConnector = { [unowned self] _ in
            let c = CountingConnector()
            connectors.append(c)
            return c
        }
        return SyncController(dependencies: deps)
    }

    private func tables(_ pattern: String) throws -> [String] {
        try LienzoSyncSQL(store: h.store).query("SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE ?",
                                                [.text(pattern)]).map { $0.text("name") ?? "" }
    }

    func testNoListenerOrBrowserBeforeConsent() async throws {
        let c = controller()
        c.setActive(true)
        await c.perform(.startPairing(.showQR))
        await c.perform(.syncNow(peer: nil))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(c.state.consent, .off)
        XCTAssertEqual(c.activity, [])
        XCTAssertTrue(connectors.isEmpty, "no identity, no connector before consent")
        XCTAssertEqual(discovery.browseCalls + discovery.advertiseCalls, 0)
        XCTAssertEqual(try tables("mochila_sync_%"), [], "no engine tables before consent")
    }

    func testNoNetworkEnvironmentKeepsSyncOff() async throws {
        let c = controller(["LIENZO_UI_TESTING": "1", "LIENZO_NO_NETWORK": "1"])
        c.setActive(true)
        await c.perform(.setEnabled(true))
        XCTAssertEqual(c.state.consent, .off)
        XCTAssertTrue(connectors.isEmpty)
        XCTAssertEqual(discovery.browseCalls, 0)
    }

    func testConsentThenResignActiveStopsEverything() async throws {
        let c = controller()
        await c.perform(.setEnabled(true))
        XCTAssertEqual(c.state.consent, .on)
        XCTAssertFalse(try tables("mochila_sync_%").isEmpty)
        XCTAssertEqual(discovery.browseCalls, 0, "inactive: still silent")
        c.setActive(true)
        let connector = try XCTUnwrap(connectors.first)
        for _ in 0..<100 where !(discovery.isAdvertising && connector.listening) { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(discovery.isBrowsing)
        XCTAssertTrue(discovery.isAdvertising)
        XCTAssertTrue(connector.listening)

        c.setActive(false)
        XCTAssertEqual(c.activity, [])
        XCTAssertFalse(discovery.isBrowsing)
        XCTAssertFalse(discovery.isAdvertising)
        XCTAssertFalse(connector.listening)
    }

    func testPausedRunsOneManualEncounterWithTheNamedDevice() async throws {
        await controller().perform(.setEnabled(true))
        let peer = SyncPeer(pin: SHA256Hex.digest(of: Data("peer".utf8)), installation: .random(), name: "iPad",
                            platform: .ipad, pairedAt: Date())
        try SQLSyncStore(sql: LienzoSyncSQL(store: h.store)).trust(peer)
        let c = controller()
        c.setActive(true)
        await c.perform(.setPaused(true))
        XCTAssertEqual(c.activity, [])
        await c.perform(.syncNow(peer: peer.pin))
        XCTAssertEqual(c.activity, [.browse, .listen, .exchange], "one encounter, no advertising")
        XCTAssertTrue(c.state.paused, "pause stays on")
        c.setActive(false)
        XCTAssertEqual(c.activity, [])
    }

    /// The open board's interaction state reaches the adapter's probe (apply defers on it).
    func testEditingTheOpenBoardMarksItBusyForSync() throws {
        let board = try h.makeBoard("Tesis")
        h.start()
        h.open(board)
        let probe = try XCTUnwrap(h.app.sync?.probe)
        XCTAssertFalse(probe.isEditing(boardId: board.id))
        h.app.canvas.nudge = NudgeState(ids: [], offset: .zero)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(probe.isEditing(boardId: board.id))
        h.app.canvas.nudge = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(probe.isEditing(boardId: board.id))
    }
}
