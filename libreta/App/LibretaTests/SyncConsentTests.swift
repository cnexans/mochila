import Foundation
import LibretaCore
import LibretaSync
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

/// RFC «Consent and lifecycle» and docs/SPEC.md «Network policy for personal sync» on the real Libreta wiring
/// (SyncAppHost.dependencies over a throwaway library): nothing before consent, nothing in the background, a single
/// manual encounter while paused.
@MainActor
final class SyncConsentTests: XCTestCase {
    var library: TempLibrary!
    var discovery: SyncMemoryDiscovery!
    var connectors: [CountingConnector] = []

    override func setUp() async throws {
        library = try TempLibrary()
        discovery = SyncMemoryDiscovery(network: SyncMemoryDiscoveryNetwork())
        connectors = []
    }

    override func tearDown() async throws {
        library = nil
    }

    func controller() -> SyncController {
        var deps = SyncAppHost.dependencies(environment: ["LIBRETA_UI_TESTING": "1"], store: library.store,
                                            probe: SyncEditorProbe(), deviceName: "Mac", platform: .mac)
        deps.discovery = discovery
        deps.makeConnector = { [unowned self] _ in
            let c = CountingConnector()
            connectors.append(c)
            return c
        }
        return SyncController(dependencies: deps)
    }

    private func syncTables() throws -> [String] {
        try LibretaSyncSQL(store: library.store).query("SELECT name FROM sqlite_master WHERE name LIKE 'mochila_sync_%'", [])
            .map { $0.text("name") ?? "" }
    }

    func testNoListenerOrBrowserBeforeConsent() async throws {
        let c = controller()
        c.setActive(true)
        await c.perform(.startPairing(.showQR))
        await c.perform(.syncNow(peer: nil))
        await c.perform(.setPaused(false))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(c.state.consent, .off)
        XCTAssertEqual(c.activity, [])
        XCTAssertTrue(connectors.isEmpty, "no identity, no connector before consent")
        XCTAssertEqual(discovery.browseCalls + discovery.advertiseCalls, 0)
        XCTAssertEqual(try syncTables(), [], "the library gets no mochila_sync_* tables before consent")
    }

    func testConsentThenResignActiveStopsEverything() async throws {
        let c = controller()
        await c.perform(.setEnabled(true))
        XCTAssertEqual(c.state.consent, .on)
        XCTAssertFalse(try syncTables().isEmpty)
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

        // Consent is stored in the library: a relaunch is enabled but silent until the app is active.
        let relaunched = controller()
        XCTAssertEqual(relaunched.state.consent, .on)
        XCTAssertEqual(relaunched.activity, [])
    }

    func testPausedRunsOneManualEncounterWithTheNamedDevice() async throws {
        let c = controller()
        await c.perform(.setEnabled(true))
        let store = SQLSyncStore(sql: LibretaSyncSQL(store: library.store))
        let peer = SyncPeer(pin: SHA256Hex.digest(of: Data("peer".utf8)), installation: .random(), name: "iPad",
                            platform: .ipad, pairedAt: Date())
        try store.trust(peer)
        let relaunched = controller()  // reloads the trusted pins
        relaunched.setActive(true)
        await relaunched.perform(.setPaused(true))
        XCTAssertTrue(relaunched.state.paused)
        XCTAssertEqual(relaunched.activity, [], "paused: nothing runs")
        XCTAssertFalse(discovery.isBrowsing)

        await relaunched.perform(.syncNow(peer: peer.pin))
        XCTAssertEqual(relaunched.activity, [.browse, .listen, .exchange], "one encounter, no advertising")
        XCTAssertTrue(relaunched.state.paused, "pause stays on")
        XCTAssertFalse(discovery.isAdvertising)

        relaunched.setActive(false)
        XCTAssertEqual(relaunched.activity, [])
    }

    func testDisablingConsentStopsAndKeepsPairedDevicesStored() async throws {
        let c = controller()
        c.setActive(true)
        await c.perform(.setEnabled(true))
        await c.perform(.setEnabled(false))
        XCTAssertEqual(c.state.consent, .off)
        XCTAssertEqual(c.activity, [])
        XCTAssertFalse(discovery.isBrowsing)
    }
}
