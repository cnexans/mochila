import CryptoKit
import MochilaSyncCore
@testable import MochilaSyncNet
import XCTest

/// Counts every network entry point of a real localhost TLS connector.
final class RecordingConnector: SyncConnector, @unchecked Sendable {
    let base: SyncNWConnector
    private let lock = NSLock()
    private var calls: [String: Int] = [:]

    init(identity: SyncLocalIdentity) { base = SyncNWConnector(identity: identity, listenHost: "127.0.0.1") }

    func count(_ call: String) -> Int { lock.withLock { calls[call] ?? 0 } }
    private func bump(_ call: String) { lock.withLock { calls[call, default: 0] += 1 } }

    func connect(to endpoint: SyncEndpoint, pin: SHA256Hex) async throws -> SyncTransport {
        bump("connect")
        return try await base.connect(to: endpoint, pin: pin)
    }

    func listen(port: UInt16, isAcceptable: @escaping @Sendable (SHA256Hex) -> Bool,
                accept: @escaping @Sendable (SyncTransport) -> Void) async throws -> UInt16 {
        bump("listen")
        return try await base.listen(port: port, isAcceptable: isAcceptable, accept: accept)
    }

    func stopListening() {
        bump("stopListening")
        base.stopListening()
    }
}

/// Counts identity creation: none may happen before consent.
final class CountingIdentity: SyncIdentityProvider {
    let base = SyncKeyStorageIdentityProvider(storage: SyncMemoryKeyStorage())
    var loads = 0
    func loadOrCreate(app: String) throws -> SyncLocalIdentity {
        loads += 1
        return try base.loadOrCreate(app: app)
    }
    func reset(app: String) throws { try base.reset(app: app) }
}

@MainActor
final class Device {
    let directory: URL
    let sql: SyncSQLiteConnection
    let adapter: SyncFakeAdapter
    let discovery: SyncMemoryDiscovery
    let identity = CountingIdentity()
    var connectors: [RecordingConnector] = []
    let controller: SyncController
    var committed: [WireUUID] = []

    init(name: String, network: SyncMemoryDiscoveryNetwork, library: WireUUID) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("sync-controller-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sql = try SyncSQLiteConnection(path: directory.appendingPathComponent("library.sqlite").path)
        self.sql = sql
        let adapter = try SyncFakeAdapter(sql: sql, library: library)
        self.adapter = adapter
        discovery = SyncMemoryDiscovery(network: network)
        var connectors: [RecordingConnector] = []
        let deps = SyncControllerDependencies(
            app: "fake", deviceName: name, platform: .mac,
            openStore: { SQLSyncStore(sql: sql) }, makeAdapter: { _ in adapter }, identity: identity,
            discovery: discovery, makeConnector: { id in
                let c = RecordingConnector(identity: id)
                connectors.append(c)
                return c
            },
            freeSpace: SyncFixedFreeSpace(bytes: 10_000_000_000), estimator: SyncDefaultCapacityEstimator(safetyReserveBytes: 0),
            stagingDirectory: directory.appendingPathComponent("staging"),
            lifecycle: SyncLifecycleConfiguration(app: "fake", debounce: 0.05),
            qrEndpoint: { SyncEndpoint(host: "127.0.0.1", port: $0) }, changePollInterval: 0.1)
        controller = SyncController(dependencies: deps)
        controller.onCommitted = { [weak self] in self?.committed += $0 }
        // The factory runs once, when consent starts the engine.
        self.connectorsBox = { connectors }
    }

    private var connectorsBox: () -> [RecordingConnector] = { [] }
    var connector: RecordingConnector? { connectorsBox().first }

    func stop() {
        controller.setActive(false)
        connectorsBox().forEach { $0.base.stopListening() }
        try? FileManager.default.removeItem(at: directory)
    }
}

struct TimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "timed out waiting for \(what)" }
}

@MainActor
func eventually(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { throw TimedOut(what: what) }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

@MainActor
final class SyncControllerTests: XCTestCase {
    var devices: [Device] = []

    override func tearDown() async throws {
        devices.forEach { $0.stop() }
        devices = []
    }

    func device(_ name: String, _ network: SyncMemoryDiscoveryNetwork) throws -> Device {
        let d = try Device(name: name, network: network, library: .random())
        devices.append(d)
        return d
    }

    /// RFC «Consent and lifecycle»: before consent no identity, no tables, no browse, advertise or listen, even in the
    /// foreground and even when the user opens pairing.
    func testNothingBeforeConsent() async throws {
        let d = try device("Mac", SyncMemoryDiscoveryNetwork())
        d.controller.setActive(true)
        await d.controller.perform(.startPairing(.showQR))
        await d.controller.perform(.syncNow(peer: nil))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(d.controller.state.consent, .off)
        XCTAssertEqual(d.identity.loads, 0)
        XCTAssertNil(d.connector)
        XCTAssertEqual(d.discovery.browseCalls + d.discovery.advertiseCalls, 0)
        XCTAssertFalse(try SQLSyncStore(sql: d.sql).isEnabled(), "no mochila_sync_* tables before consent")
        XCTAssertEqual(d.controller.activity, [])
        guard case .failed = d.controller.state.pairing else { return XCTFail("pairing must not start before consent") }
    }

    func testConsentStartsOnlyInTheForegroundAndBackgroundStopsEverything() async throws {
        let d = try device("Mac", SyncMemoryDiscoveryNetwork())
        await d.controller.perform(.setEnabled(true))
        XCTAssertEqual(d.controller.state.consent, .on)
        XCTAssertEqual(d.identity.loads, 1)
        XCTAssertEqual(d.discovery.browseCalls, 0, "not active yet: nothing runs")
        XCTAssertEqual(d.connector?.count("listen"), 0)

        d.controller.setActive(true)
        XCTAssertEqual(d.controller.activity, .all)
        try await eventually("listener") { d.controller.engine?.listeningPort != nil }
        XCTAssertTrue(d.discovery.isBrowsing)
        try await eventually("advertising") { d.discovery.isAdvertising }

        d.controller.setActive(false)
        XCTAssertEqual(d.controller.activity, [])
        XCTAssertFalse(d.discovery.isBrowsing)
        XCTAssertFalse(d.discovery.isAdvertising)
        XCTAssertGreaterThanOrEqual(d.connector?.count("stopListening") ?? 0, 1)

        // Consent persists in the library: a relaunch starts the engine again, still silent until foreground.
        await d.controller.perform(.setEnabled(false))
        XCTAssertEqual(d.controller.state.consent, .off)
        d.controller.setActive(true)
        XCTAssertEqual(d.controller.activity, [])
    }

    func testNetworkNotAllowedForcesSyncOff() async throws {
        let sql = try SyncSQLiteConnection(path: ":memory:")
        let identity = CountingIdentity()
        let discovery = SyncMemoryDiscovery(network: SyncMemoryDiscoveryNetwork())
        let controller = SyncController(dependencies: SyncControllerDependencies(
            app: "fake", deviceName: "Mac", platform: .mac, openStore: { SQLSyncStore(sql: sql) },
            makeAdapter: { _ in throw SyncNotImplemented("adapter") }, identity: identity, discovery: discovery,
            makeConnector: { RecordingConnector(identity: $0) }, freeSpace: SyncFixedFreeSpace(bytes: 0),
            stagingDirectory: FileManager.default.temporaryDirectory, networkAllowed: false))
        controller.setActive(true)
        await controller.perform(.setEnabled(true))
        XCTAssertEqual(controller.state.consent, .off)
        XCTAssertEqual(identity.loads, 0)
        XCTAssertEqual(discovery.browseCalls, 0)
    }

    /// QR pairing over real localhost TLS, the bilateral selection, one round, then pause with a manual round and
    /// forget.
    func testPairSelectSyncPauseAndForget() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let doc = WireUUID.random()
        try mac.adapter.createDoc(doc, title: "Notas")
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }

        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
        let payload = try SyncPairingURI.decode(text, app: "fake")
        await pad.controller.perform(.startPairing(.scannedQR(payload)))
        try await eventually("paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
        XCTAssertEqual(mac.controller.state.devices.map(\.name), ["iPad"])
        XCTAssertEqual(pad.controller.state.devices.map(\.name), ["Mac"])
        let padPin = mac.controller.state.devices[0].pin, macPin = pad.controller.state.devices[0].pin
        XCTAssertEqual(mac.controller.state.devices[0].status, .noSelection)

        // The Mac offers its document; the iPad sees the proposal and approves it.
        let draft = try XCTUnwrap(mac.controller.state.proposals.first { $0.peer == padPin })
        XCTAssertEqual(draft.outgoing.map(\.id), [doc])
        XCTAssertFalse(draft.outgoing[0].selected, "a new pair starts with nothing selected")
        await mac.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
        await mac.controller.perform(.approveSelection(peer: padPin))
        XCTAssertEqual(mac.controller.state.devices[0].status, .awaitingApproval)
        try await eventually("incoming proposal") { pad.controller.state.proposals.contains { $0.peer == macPin && !$0.incoming.isEmpty } }
        XCTAssertEqual(pad.controller.state.proposals.first?.incoming.map(\.title), ["Notas"])
        await pad.controller.perform(.approveSelection(peer: macPin))
        try await eventually("document received", timeout: 20) { (try? pad.adapter.allDocs()) == [doc] }
        try await eventually("commit reported") { pad.committed.contains(doc) }
        // The e2e harness reads the document bytes of each session from the redacted diagnostics.
        try await eventually("session diagnostics") {
            pad.controller.diagnosticsLines.contains { $0.hasPrefix("sync session peer=peer-") && $0.contains("end=done") }
        }
        let session = try XCTUnwrap(pad.controller.diagnosticsLines.last { $0.hasPrefix("sync session ") })
        let bytesIn = session.split(separator: " ").first { $0.hasPrefix("bytesIn=") }.flatMap { Int($0.dropFirst(8)) }
        XCTAssertGreaterThan(bytesIn ?? 0, 0, session)
        XCTAssertTrue(session.contains(" bytesOut="), session)
        XCTAssertFalse(session.contains(macPin.string.prefix(12)), "pins never reach diagnostics")

        // A local edit is noticed by the generation poll and synced without a manual request.
        let applied = try pad.adapter.totalApplies()
        try mac.adapter.setNote(doc, note: .random(), text: "primera línea")
        try await eventually("automatic round after a local edit", timeout: 20) { (try? pad.adapter.totalApplies()) ?? 0 > applied }

        // Pause: a manual round still runs once with the named device; pause stays on.
        await pad.controller.perform(.setPaused(true))
        XCTAssertTrue(pad.controller.state.paused)
        XCTAssertEqual(pad.controller.activity, [])
        try mac.adapter.setNote(doc, note: .random(), text: "otra línea")
        let before = try pad.adapter.totalApplies()
        await pad.controller.perform(.syncNow(peer: macPin))
        try await eventually("manual round", timeout: 20) { (try? pad.adapter.totalApplies()) ?? 0 > before }
        XCTAssertTrue(pad.controller.state.paused)
        try await eventually("manual encounter ends") { pad.controller.activity == [] }

        await pad.controller.perform(.forget(peer: macPin))
        XCTAssertTrue(pad.controller.state.devices.isEmpty)
        XCTAssertEqual(try pad.adapter.allDocs(), [doc], "forgetting keeps received content")
    }

    func testKeychainFreeErrorMapping() {
        XCTAssertEqual(SyncController.userError(.noSpace), .noSpace)
        XCTAssertEqual(SyncController.userError(.unauthorized), .accessRevoked)
        XCTAssertEqual(SyncController.userError(.incompatible), .incompatibleVersion)
        XCTAssertFalse(SyncLocalAddress.ipv4().contains("127.0.0.1"))
    }
}
