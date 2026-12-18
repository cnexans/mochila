import CryptoKit
import MochilaSyncCore
@testable import MochilaSyncNet
import XCTest

/// Counts every network entry point of a real localhost TLS connector.
final class RecordingConnector: SyncCodePairingConnector, SyncDisconnectingConnector, @unchecked Sendable {
    let base: SyncNWConnector
    private let lock = NSLock()
    private var calls: [String: Int] = [:]
    private var bound: UInt16?
    /// The port the last `listen` bound.
    var listeningPort: UInt16? { lock.withLock { bound } }

    init(identity: SyncLocalIdentity) { base = SyncNWConnector(identity: identity, listenHost: "127.0.0.1") }

    func count(_ call: String) -> Int { lock.withLock { calls[call] ?? 0 } }
    private func bump(_ call: String) { lock.withLock { calls[call, default: 0] += 1 } }

    func connect(to endpoint: SyncEndpoint, pin: SHA256Hex) async throws -> SyncTransport {
        bump("connect")
        return try await base.connect(to: endpoint, pin: pin)
    }

    private var dropped: [SHA256Hex] = []
    /// Pins whose connections the controller closed.
    var disconnected: [SHA256Hex] { lock.withLock { dropped } }

    func disconnect(pin: SHA256Hex) {
        lock.withLock { dropped.append(pin) }
        base.disconnect(pin: pin)
    }

    func connectForCodePairing(to endpoint: SyncEndpoint) async throws -> SyncTransport {
        bump("codeConnect")
        return try await base.connectForCodePairing(to: endpoint)
    }

    func listen(port: UInt16, isAcceptable: @escaping @Sendable (SHA256Hex) -> Bool,
                accept: @escaping @Sendable (SyncTransport) -> Void) async throws -> UInt16 {
        bump("listen")
        let p = try await base.listen(port: port, isAcceptable: isAcceptable, accept: accept)
        lock.withLock { bound = p }
        return p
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
    let free = SyncFixedFreeSpace(bytes: 10_000_000_000)
    /// `free` behind an optional delay per check (the receiver checks before every WANT): slows a transfer down.
    let slow: SlowFreeSpace
    var connectors: [RecordingConnector] = []
    let controller: SyncController
    var committed: [WireUUID] = []

    init(name: String, network: SyncMemoryDiscoveryNetwork, library: WireUUID, peerEndpoint: SyncEndpoint? = nil,
         decisionTimeout: TimeInterval = 100, awaitingRoundInterval: TimeInterval = 0) throws {
        slow = SlowFreeSpace(base: free)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("sync-controller-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sql = try SyncSQLiteConnection(path: directory.appendingPathComponent("library.sqlite").path)
        self.sql = sql
        let adapter = try SyncFakeAdapter(sql: sql, library: library)
        self.adapter = adapter
        discovery = SyncMemoryDiscovery(network: network)
        var connectors: [RecordingConnector] = []
        var deps = SyncControllerDependencies(
            app: "fake", deviceName: name, platform: .mac,
            openStore: { SQLSyncStore(sql: sql) }, makeAdapter: { _ in adapter }, identity: identity,
            discovery: discovery, makeConnector: { id in
                let c = RecordingConnector(identity: id)
                connectors.append(c)
                return c
            },
            freeSpace: slow, estimator: SyncDefaultCapacityEstimator(safetyReserveBytes: 0),
            stagingDirectory: directory.appendingPathComponent("staging"),
            lifecycle: SyncLifecycleConfiguration(app: "fake", debounce: 0.05),
            qrEndpoint: { SyncEndpoint(host: "127.0.0.1", port: $0) }, changePollInterval: 0.1)
        deps.peerEndpoint = peerEndpoint
        deps.decisionTimeout = decisionTimeout
        deps.awaitingRoundInterval = awaitingRoundInterval
        deps.codeConnect = { c, e in try await (c as! RecordingConnector).base.connectForCodePairing(to: e) }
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

final class SlowFreeSpace: SyncFreeSpaceProvider, @unchecked Sendable {
    let base: SyncFixedFreeSpace
    private let lock = NSLock()
    private var pause: TimeInterval = 0
    init(base: SyncFixedFreeSpace) { self.base = base }
    var delay: TimeInterval {
        get { lock.withLock { pause } }
        set { lock.withLock { pause = newValue } }
    }
    func freeBytes() throws -> Int {
        let d = delay
        if d > 0 { Thread.sleep(forTimeInterval: d) }
        return try base.freeBytes()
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

    /// Security round 1: a re-pair that replaces an installation's key also closes what still runs under the old key
    /// (Kotlin already disconnected it), not only its rows.
    func testARePairThatReplacesAKeyClosesTheOldKeysConnections() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        func pair(_ scanner: Device) async throws {
            await mac.controller.perform(.startPairing(.showQR))
            try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
            guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
            await scanner.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
            for d in [mac, scanner] {
                try await eventually("device approval") { if case .approvingPeer = d.controller.state.pairing { true } else { false } }
            }
            await mac.controller.perform(.confirmCode(true))
            await scanner.controller.perform(.confirmCode(true))
            try await eventually("paired") { if case .paired = mac.controller.state.pairing { true } else { false } }
        }
        try await pair(pad)
        let old = try XCTUnwrap(mac.controller.state.devices.first?.pin)
        let installation = try SQLSyncStore(sql: pad.sql).installation()
        pad.stop()
        // The same installation comes back with a new key (a reinstall that kept the library).
        let again = try device("iPad", network)
        try SQLSyncStore(sql: again.sql).enable(installation: installation)
        again.controller.setActive(true)
        await again.controller.perform(.setEnabled(true))
        try await pair(again)
        XCTAssertEqual(mac.controller.state.devices.count, 1)
        XCTAssertNotEqual(mac.controller.state.devices.first?.pin, old)
        XCTAssertTrue(mac.connector?.disconnected.contains(old) ?? false, "the old key's connections are closed")
        XCTAssertTrue(mac.controller.state.errors.contains { $0.code == .keyChanged })
    }

    /// Security round 1: an entitled build that finds no identity in the data-protection keychain never adopts a
    /// login-keychain item (one another local process could plant); only a missing entitlement falls back.
    func testOnlyAMissingEntitlementFallsBackToTheLoginKeychain() {
        XCTAssertFalse(SyncKeychainKeyStorage.fallsBackToLoginKeychain(after: errSecItemNotFound))
        XCTAssertTrue(SyncKeychainKeyStorage.fallsBackToLoginKeychain(after: errSecMissingEntitlement))
        XCTAssertFalse(SyncKeychainKeyStorage.fallsBackToLoginKeychain(after: errSecSuccess))
    }

    /// Security round: a peer's title and kind never describe content of this device. The library ID labelled as a
    /// folder is refused; under its real kind it reads «Toda la biblioteca»; a local document keeps its own title.
    func testAPeerCannotRelabelLocalContentInItsProposal() {
        let library = WireUUID.random(), doc = WireUUID.random(), remote = WireUUID.random()
        let local = [SyncRoot(id: library, kind: .library, title: "Biblioteca", parent: nil, bytes: 0),
                     SyncRoot(id: doc, kind: .document, title: "Diario", parent: library, bytes: 10)]
        XCTAssertNil(SyncController.incomingItems([.init(id: library, kind: .folder, title: "Fotos del viaje")], local: local))
        XCTAssertNil(SyncController.incomingItems([.init(id: doc, kind: .folder, title: "Fotos")], local: local))
        let items = SyncController.incomingItems([.init(id: library, kind: .library, title: "Fotos del viaje"),
                                                  .init(id: doc, kind: .document, title: "Fotos"),
                                                  .init(id: remote, kind: .document, title: "Recetas", bytes: 5)], local: local)
        XCTAssertEqual(items?.map(\.title), ["Toda la biblioteca", "Diario (\(SyncController.alsoHere))", "Recetas"])
        XCTAssertEqual(items?.map(\.kind), [.library, .document, .document])
        XCTAssertFalse(items?.contains { $0.title.contains("Fotos") } ?? true)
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

    /// Fix round 2: with Local Network access denied, «Mostrar código QR», code pairing and a scan all fail with the
    /// Ajustes hint (not «No se encontró el dispositivo…» after a wait), and a paired device is not «En la red local».
    func testDeniedLocalNetworkAccessExplainsTheRemedyAndNeverClaimsThePeerIsReachable() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        try await approveBoth(mac, pad)
        try await eventually("paired") { if case .paired = mac.controller.state.pairing { true } else { false } }
        await mac.controller.perform(.cancelPairing)

        network.denyPermission()
        network.drain()
        try await eventually("permission denied") { mac.controller.state.consent == .permissionDenied }
        let peer = try XCTUnwrap(mac.controller.state.devices.first)
        // An error status: the sidebar reads «Requiere atención» and the device page shows the Ajustes hint.
        guard case .error(let status) = peer.status else { return XCTFail("\(peer.status)") }
        XCTAssertEqual(status.code, .permissionDenied)
        XCTAssertTrue(status.message.contains("Ajustes"))

        for method in [SyncPairingMethod.showQR, .code, .scannedQR(try SyncPairingURI.decode(text, app: "fake"))] {
            await mac.controller.perform(.startPairing(method))
            guard case .failed(let error) = mac.controller.state.pairing else {
                return XCTFail("\(method): \(mac.controller.state.pairing)")
            }
            XCTAssertEqual(error.code, .permissionDenied, "\(method)")
            XCTAssertTrue(error.message.contains("Ajustes"))
            await mac.controller.perform(.cancelPairing)
        }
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
        try await approveBoth(mac, pad)
        try await eventually("paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
        XCTAssertEqual(mac.controller.state.devices.map(\.name), ["iPad"])
        XCTAssertEqual(pad.controller.state.devices.map(\.name), ["Mac"])
        let padPin = mac.controller.state.devices[0].pin, macPin = pad.controller.state.devices[0].pin
        XCTAssertEqual(mac.controller.state.devices[0].status, .noSelection)

        // The Mac offers its document; the iPad sees the proposal and approves it.
        let draft = try XCTUnwrap(mac.controller.state.proposals.first { $0.peer == padPin })
        XCTAssertEqual(draft.outgoing.filter { $0.kind != .library }.map(\.id), [doc])
        XCTAssertFalse(draft.outgoing.contains(where: \.selected), "a new pair starts with nothing selected")
        await mac.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
        await mac.controller.perform(.approveSelection(peer: padPin))
        XCTAssertEqual(mac.controller.state.devices[0].status, .awaitingApproval)
        try await eventually("incoming proposal") { pad.controller.state.proposals.contains { $0.peer == macPin && !$0.incoming.isEmpty } }
        XCTAssertEqual(pad.controller.state.proposals.first?.incoming.map(\.title), ["Notas"])
        await pad.controller.perform(.approveSelection(peer: macPin))
        try await eventually("document received", timeout: 20) { (try? pad.adapter.allDocs()) == [doc] }
        try await eventually("commit reported") { pad.committed.contains(doc) }
        // The e2e harness reads the document bytes of each session from the redacted diagnostics. Automatic rounds
        // with nothing to move may follow (bytesIn=0), so look for the round that carried the document, not the last.
        func bytesIn(_ line: String) -> Int {
            line.split(separator: " ").first { $0.hasPrefix("bytesIn=") }.flatMap { Int($0.dropFirst(8)) } ?? 0
        }
        func carrier() -> String? {
            pad.controller.diagnosticsLines.first {
                $0.hasPrefix("sync session peer=peer-") && $0.contains("end=done") && bytesIn($0) > 0
            }
        }
        try await eventually("session diagnostics", timeout: 20) { carrier() != nil }
        let session = try XCTUnwrap(carrier())
        XCTAssertGreaterThan(bytesIn(session), 0, session)
        XCTAssertTrue(session.contains(" bytesOut="), session)
        XCTAssertFalse(session.contains(macPin.string.prefix(12)), "pins never reach diagnostics")

        // A local edit is noticed by the generation poll and synced without a manual request.
        let applied = try pad.adapter.totalApplies()
        try mac.adapter.setNote(doc, note: .random(), text: "primera línea")
        do {
            try await eventually("automatic round after a local edit", timeout: 20) { (try? pad.adapter.totalApplies()) ?? 0 > applied }
        } catch {
            // Which round was skipped: the redacted lifecycle diagnostics of both sides.
            print("MAC DIAGNOSTICS\n" + mac.controller.diagnosticsLines.joined(separator: "\n"))
            print("PAD DIAGNOSTICS\n" + pad.controller.diagnosticsLines.joined(separator: "\n"))
            throw error
        }

        // Pause: a manual round still runs once with the named device; pause stays on.
        await pad.controller.perform(.setPaused(true))
        XCTAssertTrue(pad.controller.state.paused)
        XCTAssertEqual(pad.controller.activity, [])
        try mac.adapter.setNote(doc, note: .random(), text: "otra línea")
        let before = try pad.adapter.totalApplies()
        await pad.controller.perform(.syncNow(peer: macPin))
        do {
            try await eventually("manual round", timeout: 20) { (try? pad.adapter.totalApplies()) ?? 0 > before }
        } catch {
            print("MAC DIAGNOSTICS\n" + mac.controller.diagnosticsLines.joined(separator: "\n"))
            print("PAD DIAGNOSTICS\n" + pad.controller.diagnosticsLines.joined(separator: "\n"))
            throw error
        }
        XCTAssertTrue(pad.controller.state.paused)
        try await eventually("manual encounter ends") { pad.controller.activity == [] }

        await pad.controller.perform(.forget(peer: macPin))
        XCTAssertTrue(pad.controller.state.devices.isEmpty)
        XCTAssertEqual(try pad.adapter.allDocs(), [doc], "forgetting keeps received content")
    }

    /// Review round 3 (PRD «Cancellation…»): «Cancelar» on the real controller during DATA ends the round cancelled,
    /// commits nothing on the receiver, and the next round completes the document exactly once.
    func testCancelSyncMidTransferCommitsNothingAndTheRetryCompletesOnce() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let doc = WireUUID.random()
        try mac.adapter.createDoc(doc, title: "Fotos")
        for i in 0..<12 { try mac.adapter.addImage(doc, image: .random(), bytes: Data(repeating: UInt8(i), count: 1_000_000)) }
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        try await approveBoth(mac, pad)
        try await eventually("paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
        let padPin = mac.controller.state.devices[0].pin, macPin = pad.controller.state.devices[0].pin
        // Each WANT on the iPad waits 150 ms for its free-space check: the transfer takes about two seconds.
        pad.slow.delay = 0.15
        await mac.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
        await mac.controller.perform(.approveSelection(peer: padPin))
        try await eventually("incoming proposal") { pad.controller.state.proposals.contains { $0.peer == macPin && !$0.incoming.isEmpty } }
        await pad.controller.perform(.approveSelection(peer: macPin))
        var seen: [String] = []
        do {
            try await eventually("transfer under way", timeout: 20) {
                let status = pad.controller.state.devices.first?.status
                if seen.last != "\(String(describing: status))" { seen.append("\(String(describing: status))") }
                if case .syncing(let bytes, _) = status { return bytes > 0 } else { return false }
            }
        } catch {
            print("PAD STATUSES \(seen)\nPAD\n" + pad.controller.diagnosticsLines.joined(separator: "\n")
                  + "\nMAC\n" + mac.controller.diagnosticsLines.joined(separator: "\n"))
            throw error
        }
        await pad.controller.perform(.cancelSync(peer: macPin))
        try await eventually("cancelled round", timeout: 20) {
            pad.controller.diagnosticsLines.contains { $0.hasPrefix("sync session peer=") && $0.contains("end=cancelled") }
        }
        XCTAssertFalse(try pad.adapter.allDocs().contains(doc), "no partial commit")
        XCTAssertEqual(try pad.adapter.totalApplies(), 0)
        XCTAssertFalse(pad.committed.contains(doc))
        // No automatic retry undoes the user's cancel: the changes wait for the next trigger.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertFalse(try pad.adapter.allDocs().contains(doc), "no automatic retry after «Cancelar»")

        pad.slow.delay = 0
        await pad.controller.perform(.syncNow(peer: macPin))
        try await eventually("document after the retry", timeout: 30) { (try? pad.adapter.allDocs().contains(doc)) == true }
        let head = try XCTUnwrap(try SQLSyncStore(sql: mac.sql).heads(doc: doc).first)
        XCTAssertEqual(try pad.adapter.applyCount(doc: doc, rev: head.rev), 1, "one copy, applied once")
        XCTAssertEqual(try pad.adapter.allDocs(), [doc])
    }

    /// e2e harness substitute: with no discovery between the two (separate mDNS networks, like emulators behind NAT),
    /// the side that showed the QR reaches the scanner only through the Debug peer endpoint hint.
    func testTheQRSideReachesTheScannerThroughThePeerEndpointHint() async throws {
        // (hint, the scanner's own rounds while it waits for the proposal, expected)
        for (hinted, polls) in [(true, false), (false, false), (false, true)] {
            let pad = try Device(name: "iPad", network: SyncMemoryDiscoveryNetwork(), library: .random(),
                                 awaitingRoundInterval: polls ? 0.2 : 0)
            devices.append(pad)
            pad.controller.setActive(true)
            await pad.controller.perform(.setEnabled(true))
            try await eventually("iPad listening") { pad.connector?.listeningPort != nil }
            let hint = hinted ? SyncEndpoint(host: "127.0.0.1", port: pad.connector!.listeningPort!) : nil
            let mac = try Device(name: "Mac", network: SyncMemoryDiscoveryNetwork(), library: .random(), peerEndpoint: hint)
            devices.append(mac)
            let doc = WireUUID.random()
            try mac.adapter.createDoc(doc, title: "Notas")
            mac.controller.setActive(true)
            await mac.controller.perform(.setEnabled(true))
            await mac.controller.perform(.startPairing(.showQR))
            try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
            guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
            await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
            try await approveBoth(mac, pad)
            try await eventually("paired") { if case .paired = mac.controller.state.pairing { true } else { false } }
            let padPin = mac.controller.state.devices[0].pin
            await mac.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
            await mac.controller.perform(.approveSelection(peer: padPin))
            let reached: Bool
            do {
                try await eventually("the proposal reaches the iPad", timeout: hinted || polls ? 15 : 5) {
                    pad.controller.state.proposals.contains { !$0.incoming.isEmpty }
                }
                reached = true
            } catch { reached = false }
            XCTAssertEqual(reached, hinted || polls, hinted ? "the hint lets the QR side dial the scanner"
                           : polls ? "the waiting scanner dials the QR endpoint itself" : "no discovery, no hint: unreachable")
        }
    }

    /// Both screens ask their user to approve the other device; nothing is trusted before both say yes.
    func approveBoth(_ x: Device, _ y: Device) async throws {
        for d in [x, y] {
            do {
                try await eventually("device approval on \(d.controller.dependencies.deviceName)") {
                    if case .approvingPeer = d.controller.state.pairing { true } else { false }
                }
            } catch {
                for e in [x, y] {
                    print("PAIRING \(e.controller.dependencies.deviceName): \(e.controller.state.pairing)\n"
                          + e.controller.diagnosticsLines.joined(separator: "\n"))
                }
                throw error
            }
        }
        XCTAssertEqual(x.controller.state.devices, [], "no device is trusted before the approvals")
        guard case .approvingPeer(let name, let platform) = x.controller.state.pairing else { return XCTFail() }
        XCTAssertEqual(name, y.controller.dependencies.deviceName)
        XCTAssertEqual(platform, .mac)
        await x.controller.perform(.confirmCode(true))
        await y.controller.perform(.confirmCode(true))
    }

    /// Carlos 2026-12-17: code (SAS) pairing is on. Two devices without a camera (Mac ↔ Mac) find each other, show the
    /// same code, and pair once both users confirm it; a mismatch on either screen pairs nobody.
    func testCodePairingPairsTwoDevicesWithoutACamera() async throws {
        for confirmed in [true, false] {
            let network = SyncMemoryDiscoveryNetwork()
            let mac = try device("Mac", network), other = try device("Mac de estudio", network)
            for d in [mac, other] {
                d.controller.setActive(true)
                await d.controller.perform(.setEnabled(true))
            }
            // The lower pin dials; it opens its screen first, so its first attempt finds the other screen closed and
            // must try again once the other user opens it.
            let (first, second) = try mac.identity.loadOrCreate(app: "fake").pin < other.identity.loadOrCreate(app: "fake").pin
                ? (mac, other) : (other, mac)
            await first.controller.perform(.startPairing(.code))
            try await Task.sleep(nanoseconds: 1_500_000_000)
            await second.controller.perform(.startPairing(.code))
            for d in [mac, other] {
                try await eventually("code on \(d.controller.dependencies.deviceName)", timeout: 20) {
                    if case .comparingCode = d.controller.state.pairing { true } else { false }
                }
            }
            guard case .comparingCode(let a, let aPeer) = mac.controller.state.pairing,
                  case .comparingCode(let b, let bPeer) = other.controller.state.pairing else { return XCTFail() }
            XCTAssertEqual(a, b, "both screens show the same code")
            // Security round 1: device names travel only after both confirmations; the comparison shows the platform.
            XCTAssertEqual(aPeer, SyncPairingSession.genericName(.mac))
            XCTAssertEqual(bPeer, SyncPairingSession.genericName(.mac))
            XCTAssertEqual(try SQLSyncStore(sql: mac.sql).peers(), [], "nothing is trusted before both confirm")
            await mac.controller.perform(.confirmCode(true))
            await other.controller.perform(.confirmCode(confirmed))
            if confirmed {
                try await eventually("paired") {
                    if case .paired = mac.controller.state.pairing, case .paired = other.controller.state.pairing { true } else { false }
                }
                XCTAssertEqual(mac.controller.state.devices.map(\.name), ["Mac de estudio"])
                XCTAssertEqual(other.controller.state.devices.map(\.name), ["Mac"])
            } else {
                try await eventually("both fail") {
                    if case .failed = mac.controller.state.pairing, case .failed = other.controller.state.pairing { true } else { false }
                }
                XCTAssertEqual(try SQLSyncStore(sql: mac.sql).peers(), [])
                XCTAssertEqual(try SQLSyncStore(sql: other.sql).peers(), [])
            }
            devices.forEach { $0.stop() }
            devices = []
        }
    }

    /// Security review round 1: scanning or showing the QR is not an approval. Rejecting on one screen pairs nobody.
    func testRejectingTheDeviceOnOneScreenPairsNobody() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        for d in [mac, pad] {
            try await eventually("device approval") { if case .approvingPeer = d.controller.state.pairing { true } else { false } }
        }
        await pad.controller.perform(.confirmCode(true))
        await mac.controller.perform(.confirmCode(false))
        try await eventually("both fail") {
            if case .failed = mac.controller.state.pairing, case .failed = pad.controller.state.pairing { true } else { false }
        }
        XCTAssertEqual(mac.controller.state.devices, [])
        XCTAssertEqual(pad.controller.state.devices, [])
        XCTAssertEqual(try SQLSyncStore(sql: mac.sql).peers(), [])
        XCTAssertEqual(try SQLSyncStore(sql: pad.sql).peers(), [])
    }

    /// Carlos, 2026-12-17: code (SAS) pairing is enabled on Apple too. Both screens choose «Comparar código», find
    /// each other through discovery, show the same six digits, and pair only when both users confirm them.
    func testCodePairingShowsTheSameCodeOnBothScreensAndPairsOnlyWhenBothConfirm() async throws {
        for accept in [false, true] {
            let network = SyncMemoryDiscoveryNetwork()
            let mac = try device("Mac", network), pad = try device("iPad", network)
            for d in [mac, pad] {
                d.controller.setActive(true)
                await d.controller.perform(.setEnabled(true))
            }
            try await eventually("listening") { mac.connector?.listeningPort != nil && pad.connector?.listeningPort != nil }
            await mac.controller.perform(.startPairing(.code))
            await pad.controller.perform(.startPairing(.code))
            for d in [mac, pad] {
                try await eventually("code on \(d.controller.dependencies.deviceName)", timeout: 15) {
                    if case .comparingCode = d.controller.state.pairing { true } else { false }
                }
            }
            guard case .comparingCode(let a, let nameA) = mac.controller.state.pairing,
                  case .comparingCode(let b, let nameB) = pad.controller.state.pairing else { return XCTFail() }
            XCTAssertEqual(a, b, "both screens show the same code")
            // Both fakes run on platform .mac; the real names arrive only after both confirmations (checked below).
            XCTAssertEqual(nameA, SyncPairingSession.genericName(.mac))
            XCTAssertEqual(nameB, SyncPairingSession.genericName(.mac))
            XCTAssertEqual(mac.controller.state.devices, [], "nothing is trusted before both confirm")
            await mac.controller.perform(.confirmCode(true))
            await pad.controller.perform(.confirmCode(accept))
            if accept {
                try await eventually("paired") {
                    if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
                }
                XCTAssertEqual(mac.controller.state.devices.map(\.name), ["iPad"])
                XCTAssertEqual(pad.controller.state.devices.map(\.name), ["Mac"])
            } else {
                try await eventually("both fail") {
                    if case .failed = mac.controller.state.pairing, case .failed = pad.controller.state.pairing { true } else { false }
                }
                XCTAssertEqual(try SQLSyncStore(sql: mac.sql).peers(), [])
                XCTAssertEqual(try SQLSyncStore(sql: pad.sql).peers(), [])
            }
            XCTAssertFalse(mac.controller.engine?.state.pairing ?? true, "the pairing window closes")
            mac.stop(); pad.stop()
            devices.removeAll()
        }
    }

    /// Security review round 2: a QR scanned on the device that shows it never pairs it with itself, and never dials.
    func testScanningThisDevicesOwnQRFailsWithoutConnecting() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network)
        mac.controller.setActive(true)
        await mac.controller.perform(.setEnabled(true))
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
        await mac.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        guard case .failed(let error) = mac.controller.state.pairing else { return XCTFail("\(mac.controller.state.pairing)") }
        XCTAssertEqual(error.message, SyncController.selfPairingMessage)
        XCTAssertEqual(mac.connector?.count("connect") ?? 0, 0)
        XCTAssertEqual(try SQLSyncStore(sql: mac.sql).peers(), [])
    }

    /// Security review round 2: one bad connection (a wrong challenge) closes only that transport; the QR stays up and
    /// the right device can still pair in the same window.
    func testAWrongChallengeKeepsTheQRWindowOpen() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network), other = try device("Otro", network)
        for d in [mac, pad, other] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
        var forged = try SyncPairingURI.decode(text, app: "fake")
        forged.challenge = String(repeating: "0", count: 64)
        await other.controller.perform(.startPairing(.scannedQR(forged)))
        try await eventually("the forged attempt fails") { if case .failed = other.controller.state.pairing { true } else { false } }
        try await eventually("QR back on screen") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        for d in [mac, pad] {
            try await eventually("device approval") { if case .approvingPeer = d.controller.state.pairing { true } else { false } }
        }
        await pad.controller.perform(.confirmCode(true))
        await mac.controller.perform(.confirmCode(true))
        try await eventually("both paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
    }

    /// Review round 2 (fix2-lienzo): a Lienzo board that gains a sub-board becomes a folder root, but it is still a
    /// document with its own cards; the device page keeps listing it (with its pending or «Al día» state) instead of
    /// dropping it. The library and plain folders stay out of the document list.
    func testAFolderThatIsAlsoADocumentStaysOnTheDevicePage() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network)
        let tesis = WireUUID.random(), notas = WireUUID.random()
        try mac.adapter.createDoc(tesis, title: "E2E Tesis")
        try mac.adapter.createDoc(notas, title: "Notas")
        mac.adapter.containerDocuments = [tesis]
        mac.controller.setActive(true)
        await mac.controller.perform(.setEnabled(true))
        let store = SQLSyncStore(sql: mac.sql)
        let peer = SHA256Hex.digest(of: Data("peer".utf8))
        try store.trust(SyncPeer(pin: peer, installation: .random(), name: "iPad", platform: .ipad, pairedAt: Date()))
        try store.saveGrant(SyncGrant(peer: peer, epoch: .random(),
                                      outgoing: [SyncMessage.SubscribeRoot(id: mac.adapter.library, recursive: true)],
                                      incoming: [], state: .active, updatedAt: Date()))
        mac.controller.refresh()
        let lines = try XCTUnwrap(mac.controller.state.devices.first).synchronized
        XCTAssertEqual(Set(lines.map(\.title)), ["E2E Tesis", "Notas"])
        XCTAssertFalse(lines.contains { $0.id == mac.adapter.library }, "the library is not a document line")
        mac.adapter.containerDocuments = []
        XCTAssertTrue(try mac.adapter.roots().allSatisfy { $0.kind != .folder })
        XCTAssertFalse(SyncRoot(id: .random(), kind: .folder, title: "Carpeta", parent: nil, bytes: 0).listsAsDocument,
                       "a plain folder stays out")
    }

    /// Security review round 1: «Dejar de sincronizar todo» with an expansion proposal pending after the active grant
    /// revokes both, so no epoch stays active behind a «sin selección» row.
    func testRevokeAllRevokesTheActiveGrantEvenWithAPendingProposal() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network)
        mac.controller.setActive(true)
        await mac.controller.perform(.setEnabled(true))
        let store = SQLSyncStore(sql: mac.sql)
        let peer = SHA256Hex.digest(of: Data("peer".utf8))
        try store.trust(SyncPeer(pin: peer, installation: .random(), name: "iPad", platform: .ipad, pairedAt: Date()))
        let root = [SyncMessage.SubscribeRoot(id: .random(), recursive: false)]
        try store.saveGrant(SyncGrant(peer: peer, epoch: .random(), outgoing: root, incoming: [], state: .active, updatedAt: Date()))
        try store.saveGrant(SyncGrant(peer: peer, epoch: .random(), outgoing: root + [SyncMessage.SubscribeRoot(id: .random(), recursive: false)],
                                      incoming: [], state: .proposed, updatedAt: Date()))
        await mac.controller.perform(.revokeAll(peer: peer))
        XCTAssertEqual(try store.grants(peer: peer).filter { $0.state != .revoked }, [], "no live grant is left")
        XCTAssertEqual(mac.controller.state.devices.first?.status, .noSelection)
    }

    /// Carlos 2026-12-17 (real Android ↔ iPad): after pairing only one screen chooses what to sync. The device that
    /// showed the QR proposes; the scanner waits («Esperando a que … elija qué sincronizar»), then approves the exact
    /// selection read-only, and the round that follows syncs without another tap.
    func testOnlyTheQRSideProposesAndTheScannerApprovesTheExactSelection() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let doc = WireUUID.random(), other = WireUUID.random()
        try mac.adapter.createDoc(doc, title: "Notas")
        try mac.adapter.createDoc(other, title: "Otras")
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        try await approveBoth(mac, pad)
        try await eventually("paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
        let padPin = mac.controller.state.devices[0].pin, macPin = pad.controller.state.devices[0].pin
        XCTAssertTrue(SyncController.proposesAfterPairing(.showQR))
        XCTAssertFalse(SyncController.proposesAfterPairing(.code))

        // Exactly one editable draft: on the Mac. The iPad waits and cannot start its own.
        XCTAssertEqual(mac.controller.state.proposals.map(\.peer), [padPin])
        XCTAssertEqual(mac.controller.state.awaitingProposal, [])
        XCTAssertEqual(pad.controller.state.proposals, [])
        XCTAssertEqual(pad.controller.state.awaitingProposal, [macPin])

        await mac.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
        await mac.controller.perform(.approveSelection(peer: padPin))
        XCTAssertEqual(mac.controller.state.devices[0].status, .awaitingApproval)
        try await eventually("the proposal reaches the iPad", timeout: 20) {
            pad.controller.state.proposals.contains { $0.peer == macPin && !$0.incoming.isEmpty }
        }
        let offer = try XCTUnwrap(pad.controller.state.proposals.first)
        XCTAssertTrue(offer.approvedRemotely && !offer.approvedLocally, "read-only approval of the peer's proposal")
        XCTAssertEqual(offer.incoming.map(\.title), ["Notas"])
        XCTAssertEqual(pad.controller.state.awaitingProposal, [], "the wait ends with the proposal")
        XCTAssertNotNil(offer.local, "this device's space is shown before approving")
        // The exact selection is approved as a whole: toggles and «Editar» change nothing.
        await pad.controller.perform(.toggleSelection(peer: macPin, item: doc, incoming: true))
        await pad.controller.perform(.editSelection(peer: macPin))
        XCTAssertEqual(pad.controller.state.proposals, [offer])

        await pad.controller.perform(.approveSelection(peer: macPin))
        XCTAssertEqual(pad.controller.state.proposals, [])
        try await eventually("document received", timeout: 20) { (try? pad.adapter.allDocs()) == [doc] }
        try await eventually("both up to date", timeout: 20) {
            mac.controller.state.devices.first?.status == .upToDate && pad.controller.state.devices.first?.status == .upToDate
        }
        XCTAssertEqual(mac.controller.state.devices.first?.documents, 1)
    }

    /// Code pairing: the screen the lower pin dials (the responder) proposes; the dialing one waits.
    func testCodePairingTheDialedScreenProposes() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let a = try device("Mac", network), b = try device("iPad", network)
        for d in [a, b] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        try await eventually("listening") { a.connector?.listeningPort != nil && b.connector?.listeningPort != nil }
        await a.controller.perform(.startPairing(.code))
        await b.controller.perform(.startPairing(.code))
        for d in [a, b] {
            try await eventually("code", timeout: 15) { if case .comparingCode = d.controller.state.pairing { true } else { false } }
        }
        await a.controller.perform(.confirmCode(true))
        await b.controller.perform(.confirmCode(true))
        try await eventually("paired") {
            if case .paired = a.controller.state.pairing, case .paired = b.controller.state.pairing { true } else { false }
        }
        let aPin = try a.identity.loadOrCreate(app: "fake").pin, bPin = try b.identity.loadOrCreate(app: "fake").pin
        let (lower, higher, higherPin) = aPin < bPin ? (a, b, bPin) : (b, a, aPin)
        XCTAssertEqual(higher.controller.state.proposals.count, 1, "the dialed (higher pin) screen chooses")
        XCTAssertEqual(higher.controller.state.awaitingProposal, [])
        XCTAssertEqual(lower.controller.state.proposals, [])
        XCTAssertEqual(lower.controller.state.awaitingProposal, [higherPin])
    }

    /// No dead end when the approving user is slow: the round ends before the idle timer without declining, the
    /// proposal stays on screen, and a later «Aprobar» syncs; a later «Rechazar» declines it at the next round.
    func testALateAnswerToAProposalIsKeptForTheNextRound() async throws {
        for approve in [true, false] {
            let network = SyncMemoryDiscoveryNetwork()
            let mac = try device("Mac", network)
            let pad = try Device(name: "iPad", network: network, library: .random(), decisionTimeout: 0.3)
            devices.append(pad)
            let doc = WireUUID.random()
            try mac.adapter.createDoc(doc, title: "Notas")
            for d in [mac, pad] {
                d.controller.setActive(true)
                await d.controller.perform(.setEnabled(true))
            }
            await mac.controller.perform(.startPairing(.showQR))
            try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
            guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
            await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
            try await approveBoth(mac, pad)
            try await eventually("paired") {
                if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
            }
            let padPin = mac.controller.state.devices[0].pin, macPin = pad.controller.state.devices[0].pin
            await mac.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
            await mac.controller.perform(.approveSelection(peer: padPin))
            try await eventually("parked", timeout: 20) {
                pad.controller.diagnosticsLines.contains { $0.hasPrefix("sync decision ") && $0.contains("parked") }
            }
            XCTAssertEqual(pad.controller.state.proposals.map(\.peer), [macPin], "the proposal stays on screen")
            XCTAssertFalse(mac.controller.state.errors.contains { $0.code == .accessRevoked }, "nothing was declined")
            if approve {
                await pad.controller.perform(.approveSelection(peer: macPin))
                try await eventually("document received", timeout: 30) { (try? pad.adapter.allDocs()) == [doc] }
            } else {
                await pad.controller.perform(.cancelSelection(peer: macPin))
                try await eventually("declined on the Mac", timeout: 30) {
                    mac.controller.state.errors.contains { $0.code == .accessRevoked }
                }
                let live = try SQLSyncStore(sql: mac.sql).grants(peer: padPin).filter { $0.state != .revoked }
                XCTAssertEqual(live, [])
                XCTAssertEqual(try pad.adapter.allDocs(), [])
            }
            devices.forEach { $0.stop() }
            devices = []
        }
    }

    /// A session that did not end done names the protocol state it stopped in; a done one does not (Kotlin twin).
    func testSessionLineNamesTheStateOfAFailedSession() {
        let pin = SHA256Hex.digest(of: Data("peer".utf8))
        let d = SyncDiagnostics()
        d.record("session", SyncController.sessionFields(peer: pin, summary: SyncSessionSummary(end: .error(.unauthorized)), last: .plans))
        d.record("session", SyncController.sessionFields(peer: pin, summary: SyncSessionSummary(end: .done), last: .done))
        let lines = d.recent.suffix(2)
        XCTAssertTrue(lines.first!.hasSuffix(" end=error.UNAUTHORIZED sent=0 received=0 bytesIn=0 bytesOut=0 state=plans"), lines.first!)
        XCTAssertTrue(lines.last!.hasSuffix(" end=done sent=0 received=0 bytesIn=0 bytesOut=0"), lines.last!)
        XCTAssertFalse(lines.first!.contains(pin.string.prefix(12)))
    }

    func testKeychainFreeErrorMapping() {
        XCTAssertEqual(SyncController.userError(.noSpace), .noSpace)
        XCTAssertEqual(SyncController.userError(.unauthorized), .accessRevoked)
        XCTAssertEqual(SyncController.userError(.incompatible), .incompatibleVersion)
        XCTAssertFalse(SyncLocalAddress.ipv4().contains("127.0.0.1"))
    }

    /// Pairs `mac` and `pad` over QR, then the Mac offers `doc` and the iPad approves; returns (padPin, macPin) once
    /// the iPad holds the document.
    func pairAndShare(_ mac: Device, _ pad: Device, doc: WireUUID) async throws -> (SHA256Hex, SHA256Hex) {
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { throw TimedOut(what: "QR") }
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        try await approveBoth(mac, pad)
        try await eventually("paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
        let padPin = mac.controller.state.devices[0].pin, macPin = pad.controller.state.devices[0].pin
        await mac.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
        await mac.controller.perform(.approveSelection(peer: padPin))
        try await eventually("incoming proposal") { pad.controller.state.proposals.contains { $0.peer == macPin && !$0.incoming.isEmpty } }
        await pad.controller.perform(.approveSelection(peer: macPin))
        try await eventually("document received", timeout: 20) { (try? pad.adapter.allDocs()) == [doc] }
        return (padPin, macPin)
    }

    /// F-148 (fix round 2): narrowing a shared library or folder to one of its documents takes effect at once, as a
    /// narrowing (no proposal waiting for the peer while it keeps the whole folder), and the peer adopts it.
    func testNarrowingAFolderToOneOfItsDocumentsTakesEffectImmediately() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let kept = WireUUID.random(), dropped = WireUUID.random()
        try mac.adapter.createDoc(kept, title: "Queda")
        try mac.adapter.createDoc(dropped, title: "Sale")
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        try await approveBoth(mac, pad)
        try await eventually("paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
        let padPin = mac.controller.state.devices[0].pin, macPin = pad.controller.state.devices[0].pin
        let library = try XCTUnwrap(mac.controller.state.proposals.first?.outgoing.first { $0.kind == .library })
        await mac.controller.perform(.toggleSelection(peer: padPin, item: library.id, incoming: false))
        await mac.controller.perform(.approveSelection(peer: padPin))
        try await eventually("incoming proposal") { pad.controller.state.proposals.contains { $0.peer == macPin && !$0.incoming.isEmpty } }
        await pad.controller.perform(.approveSelection(peer: macPin))
        try await eventually("documents received", timeout: 20) { (try? pad.adapter.allDocs()) == [kept, dropped].sorted() }

        await mac.controller.perform(.editSelection(peer: padPin))
        // «Editar» ticks the library and its documents: untick the library and «Sale», keep «Queda».
        await mac.controller.perform(.toggleSelection(peer: padPin, item: library.id, incoming: false))
        await mac.controller.perform(.toggleSelection(peer: padPin, item: dropped, incoming: false))
        XCTAssertEqual(mac.controller.state.proposals.first?.outgoing.filter(\.selected).map(\.id), [kept])
        await mac.controller.perform(.approveSelection(peer: padPin))
        let macStore = SQLSyncStore(sql: mac.sql), padStore = SQLSyncStore(sql: pad.sql)
        let active = try XCTUnwrap(macStore.grants(peer: padPin).first { $0.state == .active })
        XCTAssertEqual(active.outgoing, [SyncMessage.SubscribeRoot(id: kept, recursive: false)], "in effect at once")
        XCTAssertFalse(try macStore.grants(peer: padPin).contains { $0.state == .proposed }, "no approval is awaited")
        try await eventually("the peer adopts the narrowing", timeout: 20) {
            (try? padStore.grants(peer: macPin).first { $0.state == .active }?.epoch) == active.epoch
        }
        XCTAssertTrue(mac.controller.state.errors.isEmpty)
    }

    /// Fix round 2: the 30-day retention runs from the controller. An expired synchronized deletion leaves the
    /// Papelera at once (never listed at 0 days) and the maintenance pass purges it; a fresh one stays restorable.
    func testExpiredTrashIsPurgedByTheControllerAndLeavesThePapelera() async throws {
        let d = try device("Mac", SyncMemoryDiscoveryNetwork())
        await d.controller.perform(.setEnabled(true))
        let store = SQLSyncStore(sql: d.sql)
        let old = WireUUID.random(), fresh = WireUUID.random()
        try d.adapter.createDoc(old, title: "Vieja")
        try d.adapter.createDoc(fresh, title: "Nueva")
        let day: TimeInterval = 86_400
        for (doc, age) in [(old, 31.0), (fresh, 1.0)] {
            let deletion = WireUUID.random()
            try store.saveRevision(SyncStoredRevision(doc: doc, rev: deletion, parents: [], digest: SHA256Hex.digest(of: Data(doc.string.utf8)),
                                                      kind: .delete, author: .random()))
            try store.setHead(doc: doc, rev: deletion)
            try store.saveTrashMarker(SyncTrashMarker(doc: doc, deletion: deletion, affected: [doc],
                                                      receivedAt: Date().addingTimeInterval(-age * day), restorable: true))
        }
        d.controller.refresh()
        XCTAssertEqual(d.controller.state.trash.map(\.doc), [fresh], "an expired payload is never offered for «Restaurar»")
        await d.controller.maintainTrash()
        XCTAssertEqual(try store.trashMarkers().first { $0.doc == old }?.restorable, false, "purged, the marker stays")
        XCTAssertEqual(try store.trashMarkers().first { $0.doc == fresh }?.restorable, true)
        XCTAssertEqual(d.controller.state.trash.map(\.doc), [fresh])
        XCTAssertTrue(d.controller.state.errors.isEmpty)
    }

    /// Review fix 3: «Restaurar» on a synchronized deletion whose document is already gone here (deleted for good
    /// before the sync retention ended) drops the row and says why, instead of «La sincronización se interrumpió…».
    func testRestoringADocumentGoneHereDropsItsRowAndSaysWhy() async throws {
        let d = try device("Mac", SyncMemoryDiscoveryNetwork())
        await d.controller.perform(.setEnabled(true))
        let store = SQLSyncStore(sql: d.sql)
        let gone = WireUUID.random(), deletion = WireUUID.random()
        try store.saveRevision(SyncStoredRevision(doc: gone, rev: deletion, parents: [], digest: SHA256Hex.digest(of: Data(gone.string.utf8)),
                                                  kind: .delete, author: .random()))
        try store.setHead(doc: gone, rev: deletion)
        try store.saveTrashMarker(SyncTrashMarker(doc: gone, deletion: deletion, affected: [gone], receivedAt: Date(), restorable: true))
        d.controller.refresh()
        let title = try XCTUnwrap(d.controller.state.trash.first { $0.doc == gone }?.title)
        await d.controller.perform(.restore(doc: gone))
        XCTAssertFalse(d.controller.state.trash.contains { $0.doc == gone }, "nothing left to restore: the row goes")
        XCTAssertEqual(try store.trashMarkers().first { $0.doc == gone }?.restorable, false, "the marker stays")
        XCTAssertEqual(d.controller.state.errors.map(\.message), [SyncController.goneMessage(title)])
    }

    /// The real controller (not FakeSyncService) fills «Papelera», «Revisar versiones» and the synced set, and
    /// «Restaurar» and «Aplicar decisión» act on the engine ledgers.
    func testTrashReviewsAndSyncedComeFromTheLedgers() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let doc = WireUUID.random()
        try mac.adapter.createDoc(doc, title: "Notas")
        let (padPin, macPin) = try await pairAndShare(mac, pad, doc: doc)
        try await eventually("synced set") { pad.controller.state.synced.contains(doc) && mac.controller.state.synced.contains(doc) }

        // A deletion received from the Mac lands in the iPad's synchronized Papelera, attributed to the Mac.
        try await eventually("commit reported") { pad.committed.contains(doc) }
        try mac.adapter.deleteDoc(doc)
        await mac.controller.perform(.syncNow(peer: padPin))
        try await eventually("trash", timeout: 20) { pad.controller.state.trash.contains { $0.doc == doc } }
        let item = try XCTUnwrap(pad.controller.state.trash.first { $0.doc == doc })
        XCTAssertEqual(item.deletedBy, "Mac")
        XCTAssertEqual(item.title, "Notas")
        await pad.controller.perform(.restore(doc: doc))
        XCTAssertFalse(pad.controller.state.trash.contains { $0.doc == doc }, "restored documents leave the Papelera")
        XCTAssertEqual(try pad.adapter.snapshot(doc)?.count, 1, "the document is back in the library")
        XCTAssertTrue(pad.controller.state.errors.isEmpty)

        // A ready review shows in «Revisar versiones»; «Aplicar decisión» resolves it through the review ledger.
        let store = SQLSyncStore(sql: pad.sql)
        let head = try XCTUnwrap(store.heads(doc: doc).first)
        let review = SyncReviewRecord(id: .random(), doc: doc, localHead: head.rev, remoteHead: head.parents[0],
                                      peer: macPin, state: .ready, openedAt: Date())
        try store.saveReview(review)
        pad.controller.refresh()
        XCTAssertEqual(pad.controller.state.reviews.map(\.id), [review.id])
        XCTAssertEqual(pad.controller.state.reviews.first?.peerName, "Mac")
        XCTAssertEqual(pad.controller.state.reviews.first?.peer, macPin, "reviews are matched to devices by pin")
        await pad.controller.perform(.resolveReview(id: review.id, .keepLocal))
        XCTAssertTrue(pad.controller.state.reviews.isEmpty)
        XCTAssertEqual(try store.review(id: review.id)?.state, .resolved)
        XCTAssertTrue(pad.controller.state.errors.isEmpty)
    }

    /// PRD «Offline conflict»: concurrent edits from a real round become a ready review in «Revisar versiones» on
    /// both devices (review-mode plans, STORED), never a silent report-only conflict.
    func testADivergentRoundOpensReviewsOnBothDevices() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let doc = WireUUID.random()
        try mac.adapter.createDoc(doc, title: "Notas")
        let (padPin, _) = try await pairAndShare(mac, pad, doc: doc)
        try await eventually("commit reported") { pad.committed.contains(doc) }
        // The Mac pauses (its listener closes), so neither edit syncs before the manual round below.
        await mac.controller.perform(.setPaused(true))
        let note = WireUUID.random()
        try mac.adapter.setNote(doc, note: note, text: "desde el Mac")
        try pad.adapter.setNote(doc, note: note, text: "desde el iPad")
        await mac.controller.perform(.syncNow(peer: padPin))
        for d in [mac, pad] {
            do {
                try await eventually("review on \(d.controller.dependencies.deviceName)", timeout: 20) {
                    d.controller.state.reviews.contains { $0.doc == doc && !$0.waiting }
                }
            } catch {
                print("MAC DIAGNOSTICS\n" + mac.controller.diagnosticsLines.joined(separator: "\n"))
                print("PAD DIAGNOSTICS\n" + pad.controller.diagnosticsLines.joined(separator: "\n"))
                throw error
            }
        }
        XCTAssertEqual(pad.controller.state.reviews.first?.peerName, "Mac")
        XCTAssertEqual(try pad.adapter.snapshot(doc)?.contains { $0.contains("desde el iPad") }, true, "heads stay")
        // Fix round 2: the document waits on the user's decision, not on the next encounter.
        let macPin = try XCTUnwrap(pad.controller.state.devices.first?.pin)
        try await eventually("review line") {
            pad.controller.state.devices.first?.synchronized.first { $0.id == doc }?.inReview == true
        }
        let line = try XCTUnwrap(pad.controller.state.devices.first?.synchronized.first { $0.id == doc })
        XCTAssertFalse(line.pending)
        XCTAssertFalse(SyncController.pendingSet([doc], peer: macPin, store: SQLSyncStore(sql: pad.sql),
                                                 adapter: pad.adapter).contains(doc))
    }

    /// PRD «First use» 4: never claim a device is current. Up to date only after a completed round with nothing left;
    /// a device that cannot be reached shows «Sin conexión» with its last contact.
    func testStatusIsPendingOrUnreachableUnlessARoundConfirmedIt() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let doc = WireUUID.random()
        try mac.adapter.createDoc(doc, title: "Notas")
        let (padPin, _) = try await pairAndShare(mac, pad, doc: doc)
        try await eventually("up to date after the round") { mac.controller.state.devices.first?.status == .upToDate }

        // The iPad leaves (background closes its listener); a local edit cannot reach it.
        pad.controller.setActive(false)
        try mac.adapter.setNote(doc, note: .random(), text: "sin red")
        await mac.controller.perform(.syncNow(peer: padPin))
        try await eventually("unreachable", timeout: 20) { mac.controller.state.devices.first?.status == .unreachable }
        XCTAssertNotNil(mac.controller.state.devices.first?.lastContact, "the last contact stays visible")
    }

    /// PRD «Compatibility»: a document the peer cannot read is rejected per plan and the round still ends DONE. Both
    /// devices name the blocked document («Actualizá la app…») instead of «Al día», until an update lets it through.
    func testAnUnsupportedDocumentIsNamedOnBothDevicesAndTheDeviceIsNotUpToDate() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let doc = WireUUID.random()
        try mac.adapter.createDoc(doc, title: "Notas")
        let (padPin, _) = try await pairAndShare(mac, pad, doc: doc)
        try await eventually("up to date") { mac.controller.state.devices.first?.status == .upToDate }

        // The iPad's app is older: its HELLO leaves the image type out. The Mac adds an image to «Notas».
        pad.adapter.supportedTypes = ["fake.note.v1", "fake.root.v1"]
        try mac.adapter.addImage(doc, image: .random(), bytes: Data([1, 2, 3]))
        await mac.controller.perform(.syncNow(peer: padPin))
        func blocked(_ d: Device) -> SyncUserError? {
            if case .error(let e) = d.controller.state.devices.first?.status, e.code == .unsupportedType { return e }
            return nil
        }
        for d in [mac, pad] {
            try await eventually("unsupported on \(d.controller.dependencies.deviceName)", timeout: 20) { blocked(d) != nil }
            XCTAssertEqual(blocked(d)?.document, "Notas")
            XCTAssertEqual(blocked(d)?.message, SyncUserError.Code.unsupportedType.defaultMessage)
            XCTAssertNotEqual(d.controller.state.devices.first?.status, .upToDate)
        }

        // Updated: the next round delivers it and the notice goes away.
        pad.adapter.supportedTypes = SyncFakeAdapter.allTypes
        await mac.controller.perform(.syncNow(peer: padPin))
        try await eventually("up to date after the update", timeout: 20) {
            mac.controller.state.devices.first?.status == .upToDate && blocked(pad) == nil
        }
    }

    /// PRD «All current and future notebooks/boards»: the library root is offered for what this device sends, is
    /// granted as one recursive root, and the peer's free space stays unknown until it reports it.
    func testLibraryRootIsSelectableAndPeerSpaceStaysUnknown() async throws {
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
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        try await approveBoth(mac, pad)
        try await eventually("paired") { if case .paired = mac.controller.state.pairing { true } else { false } }
        let padPin = mac.controller.state.devices[0].pin
        let draft = try XCTUnwrap(mac.controller.state.proposals.first)
        let library = try XCTUnwrap(draft.outgoing.first { $0.kind == .library })
        XCTAssertEqual(draft.outgoing.first { $0.id == doc }?.parent, library.id)
        XCTAssertNil(draft.remote?.freeMB, "the peer has not reported its space yet")

        await mac.controller.perform(.toggleSelection(peer: padPin, item: library.id, incoming: false))
        await mac.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
        let sizes = try XCTUnwrap(mac.controller.state.proposals.first)
        XCTAssertNil(sizes.remote?.freeMB)
        await mac.controller.perform(.approveSelection(peer: padPin))
        let grant = try XCTUnwrap(SQLSyncStore(sql: mac.sql).grant(peer: padPin))
        XCTAssertEqual(grant.outgoing, [SyncMessage.SubscribeRoot(id: library.id, recursive: true)],
                       "the library covers its documents and future ones")

        // «Editar» reopens the draft with the library and everything under it ticked.
        await mac.controller.perform(.editSelection(peer: padPin))
        let edit = try XCTUnwrap(mac.controller.state.proposals.first)
        XCTAssertTrue(edit.outgoing.allSatisfy(\.selected))
    }

    /// PRD «Temporary storage» (60 MB free, a 50 MB download): ROOTS discloses each root's size, so the approving
    /// device shows «Sin espacio» and cannot approve; declining and offering less lets the smaller selection through.
    func testADownloadThatDoesNotFitCannotBeApprovedUntilTheSelectionShrinks() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let big = WireUUID.random(), small = WireUUID.random()
        try mac.adapter.createDoc(big, title: "Física")
        try mac.adapter.createDoc(small, title: "Notas")
        mac.adapter.rootBytes = [big: 50_000_000, small: 1_000_000]
        pad.free.value = 60_000_000
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        try await approveBoth(mac, pad)
        try await eventually("paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
        let padPin = mac.controller.state.devices[0].pin, macPin = pad.controller.state.devices[0].pin
        await pad.controller.perform(.cancelSelection(peer: macPin))

        await mac.controller.perform(.toggleSelection(peer: padPin, item: big, incoming: false))
        XCTAssertEqual(mac.controller.state.proposals.first?.remote?.downloadMB, 50, "the peer's download")
        await mac.controller.perform(.approveSelection(peer: padPin))
        try await eventually("incoming proposal") { pad.controller.state.proposals.contains { $0.peer == macPin && !$0.incoming.isEmpty } }
        let offer = try XCTUnwrap(pad.controller.state.proposals.first { $0.peer == macPin })
        XCTAssertEqual(offer.incoming.map(\.bytes), [50_000_000])
        XCTAssertEqual(offer.local?.downloadMB, 50)
        XCTAssertEqual(offer.local?.ready, false)
        XCTAssertGreaterThan(offer.local?.deficitMB ?? 0, 0)
        XCTAssertFalse(offer.canApprove, "«Sin espacio» blocks the approval")
        await pad.controller.perform(.approveSelection(peer: macPin))
        XCTAssertTrue(pad.controller.state.proposals.contains { $0.peer == macPin }, "approving is refused, the offer stays")
        XCTAssertNil(try SQLSyncStore(sql: pad.sql).grants(peer: macPin).first { $0.state == .active })

        // Reduce the selection and retry: the iPad declines, the Mac offers less, and that fits.
        await pad.controller.perform(.cancelSelection(peer: macPin))
        try await eventually("the Mac's proposal is declined", timeout: 20) {
            (try? SQLSyncStore(sql: mac.sql).grants(peer: padPin).contains { $0.state == .proposed }) == false
        }
        await mac.controller.perform(.editSelection(peer: padPin))
        if mac.controller.state.proposals.first?.outgoing.first(where: { $0.id == big })?.selected == true {
            await mac.controller.perform(.toggleSelection(peer: padPin, item: big, incoming: false))
        }
        await mac.controller.perform(.toggleSelection(peer: padPin, item: small, incoming: false))
        await mac.controller.perform(.approveSelection(peer: padPin))
        try await eventually("smaller proposal", timeout: 20) {
            pad.controller.state.proposals.contains { $0.peer == macPin && $0.incoming.map(\.id) == [small] }
        }
        XCTAssertTrue(try XCTUnwrap(pad.controller.state.proposals.first { $0.peer == macPin }).canApprove)
        await pad.controller.perform(.approveSelection(peer: macPin))
        try await eventually("document received", timeout: 20) { (try? pad.adapter.allDocs()) == [small] }

        // Space that runs out after approval: the round's CAPACITY blocks the transfer and both devices say why
        // instead of staying «Cambios pendientes».
        pad.free.value = 0
        try mac.adapter.setNote(small, note: .random(), text: "no entra")
        await mac.controller.perform(.syncNow(peer: padPin))
        try await eventually("no space on both", timeout: 20) {
            pad.controller.state.errors.contains { $0.code == .noSpace && $0.peer == macPin }
                && mac.controller.state.errors.contains { $0.code == .noSpace && $0.peer == padPin }
        }
        XCTAssertEqual(mac.controller.state.errors.first { $0.code == .noSpace }?.message,
                       "Sin espacio en iPad. Reducí la selección o liberá espacio en iPad.")
        guard case .error(let e) = mac.controller.state.devices.first?.status else { return XCTFail("status") }
        XCTAssertEqual(e.code, .noSpace)
    }

    /// The status page lists what was offered while it waits, then the granted scope and each document; a revocation
    /// on the other device is told here instead of silently falling back to «Elegí contenido».
    func testStatusShowsTheOfferTheScopeAndARemoteRevocation() async throws {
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
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        try await approveBoth(mac, pad)
        try await eventually("paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
        let padPin = mac.controller.state.devices[0].pin, macPin = pad.controller.state.devices[0].pin
        await mac.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
        await mac.controller.perform(.approveSelection(peer: padPin))
        XCTAssertEqual(mac.controller.state.devices[0].proposed.map(\.title), ["Notas"], "the offer while it waits")
        XCTAssertEqual(mac.controller.state.devices[0].scope, [])
        try await eventually("incoming proposal") { pad.controller.state.proposals.contains { $0.peer == macPin && !$0.incoming.isEmpty } }
        await pad.controller.perform(.approveSelection(peer: macPin))
        try await eventually("document received", timeout: 20) { (try? pad.adapter.allDocs()) == [doc] }
        try await eventually("scope") { mac.controller.state.devices[0].scope.map(\.id) == [doc] }
        XCTAssertEqual(mac.controller.state.devices[0].proposed, [])
        XCTAssertEqual(mac.controller.state.devices[0].synchronized.map(\.title), ["Notas"])
        try await eventually("pad scope") { pad.controller.state.devices[0].synchronized.map(\.id) == [doc] }

        await pad.controller.perform(.revokeAll(peer: macPin))
        try await eventually("remote revocation notice", timeout: 20) {
            mac.controller.state.errors.contains { $0.message == SyncController.remoteRevoked("iPad") }
        }
        XCTAssertEqual(mac.controller.state.devices[0].status, .noSelection)
    }

    /// PRD «Existing libraries»: a same-title document on both devices is previewed with the proposal and kept
    /// separate unless the user links it; «Vincular» gives the local copy the offered ID under a parentless revision
    /// (SyncDuplicates.link), so the two are one document with two histories instead of two documents.
    func testPossibleDuplicatesArePreviewedAndLinkedOnlyWhenChosen() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let remote = WireUUID.random(), local = WireUUID.random(), other = WireUUID.random()
        try mac.adapter.createDoc(remote, title: "Física I")
        try mac.adapter.createDoc(other, title: "Diario")
        try pad.adapter.createDoc(local, title: "física  i")
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { return XCTFail() }
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        try await approveBoth(mac, pad)
        try await eventually("paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
        let padPin = mac.controller.state.devices[0].pin, macPin = pad.controller.state.devices[0].pin
        await pad.controller.perform(.cancelSelection(peer: macPin))
        await mac.controller.perform(.toggleSelection(peer: padPin, item: remote, incoming: false))
        await mac.controller.perform(.toggleSelection(peer: padPin, item: other, incoming: false))
        await mac.controller.perform(.approveSelection(peer: padPin))
        try await eventually("incoming proposal") { pad.controller.state.proposals.contains { $0.peer == macPin && !$0.incoming.isEmpty } }
        let offer = try XCTUnwrap(pad.controller.state.proposals.first { $0.peer == macPin })
        XCTAssertEqual(offer.duplicates.map { [$0.local, $0.remote] }, [[local, remote]], "previewed before approving")
        XCTAssertEqual(offer.linked, [], "kept separate unless the user links them")
        await pad.controller.perform(.setDuplicateLink(peer: macPin, remote: remote, link: true))
        XCTAssertEqual(pad.controller.state.proposals.first?.linked, [remote])
        await pad.controller.perform(.approveSelection(peer: macPin))
        try await eventually("documents received", timeout: 20) { Set((try? pad.adapter.allDocs()) ?? []).isSuperset(of: [remote, other]) }
        XCTAssertFalse(try pad.adapter.allDocs().contains(local), "the local copy took the offered ID")
        XCTAssertEqual(try SyncDuplicates.linkedRemote(of: local, store: SQLSyncStore(sql: pad.sql)), remote)
        // Never a silent merge: the linked copy keeps its own content under a parentless revision.
        XCTAssertEqual(try pad.adapter.snapshot(remote)?.first { $0.hasPrefix("fake.root.v1") }?.contains("física  i"), true)
        XCTAssertEqual(try SQLSyncStore(sql: pad.sql).heads(doc: remote).first?.parents, [])
        // The next round finds two disjoint histories (unknown base) and opens «Revisar versiones» on both devices;
        // both histories are kept and the local content stays until the user decides (MANUAL-DEVICE-TESTS 9).
        await mac.controller.perform(.syncNow(peer: padPin))
        try await eventually("linked histories reviewed", timeout: 20) {
            pad.controller.state.reviews.contains { $0.doc == remote } && mac.controller.state.reviews.contains { $0.doc == remote }
        }
        XCTAssertEqual(try pad.adapter.snapshot(remote)?.first { $0.hasPrefix("fake.root.v1") }?.contains("física  i"), true)
    }

    // MARK: Fix round 3 (ui)

    /// Pairs `mac` (shows the QR, proposes) with `pad` (scans, waits); returns (pad's pin on the Mac, Mac's pin on the iPad).
    func pairByQR(_ mac: Device, _ pad: Device) async throws -> (SHA256Hex, SHA256Hex) {
        for d in [mac, pad] {
            d.controller.setActive(true)
            await d.controller.perform(.setEnabled(true))
        }
        await mac.controller.perform(.startPairing(.showQR))
        try await eventually("QR") { if case .showingQR = mac.controller.state.pairing { true } else { false } }
        guard case .showingQR(let text, _) = mac.controller.state.pairing else { throw TimedOut(what: "QR text") }
        await pad.controller.perform(.startPairing(.scannedQR(try SyncPairingURI.decode(text, app: "fake"))))
        try await approveBoth(mac, pad)
        try await eventually("paired") {
            if case .paired = mac.controller.state.pairing, case .paired = pad.controller.state.pairing { true } else { false }
        }
        return (mac.controller.state.devices[0].pin, pad.controller.state.devices[0].pin)
    }

    /// An open draft is not a snapshot: a document created while it is open joins it (unticked) and the user's ticks
    /// stay; a tick is never dropped while a round runs; a refused action is named in diagnostics.
    func testAnOpenDraftTakesNewRootsAndKeepsTicks() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let doc = WireUUID.random(), later = WireUUID.random()
        try mac.adapter.createDoc(doc, title: "Notas")
        let (padPin, _) = try await pairByQR(mac, pad)
        await mac.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
        try mac.adapter.createDoc(later, title: "Nueva")
        mac.controller.localWrite()
        let draft = try XCTUnwrap(mac.controller.state.proposals.first)
        XCTAssertEqual(draft.outgoing.first { $0.id == doc }?.selected, true, "the tick stays")
        XCTAssertEqual(draft.outgoing.first { $0.id == later }?.selected, false, "the new document joins unticked")
        await mac.controller.perform(.toggleSelection(peer: padPin, item: later, incoming: false))
        XCTAssertEqual(mac.controller.state.proposals.first?.outgoing.first { $0.id == later }?.selected, true)
        // A peer's proposal is answered as a whole: the refused tick is named, not silent.
        await pad.controller.perform(.toggleSelection(peer: padPin, item: doc, incoming: false))
        XCTAssertTrue(pad.controller.diagnosticsLines.contains { $0.hasPrefix("sync selection ") && $0.contains("refused=noDraft") })
    }

    func testMergeRootsKeepsTicksCoversChildrenOfTickedFoldersAndDropsDeleted() {
        let lib = WireUUID.random(), folder = WireUUID.random(), gone = WireUUID.random(), child = WireUUID.random()
        let other = WireUUID.random()
        let draft = [
            SyncSelectionItem(id: lib, kind: .library, title: "Biblioteca", parent: nil, bytes: 0, selected: false),
            SyncSelectionItem(id: folder, kind: .folder, title: "Carpeta", parent: lib, bytes: 0, selected: true),
            SyncSelectionItem(id: gone, kind: .document, title: "Borrado", parent: lib, bytes: 0, selected: true),
        ]
        let roots = [
            SyncRoot(id: lib, kind: .library, title: "Biblioteca", parent: nil, bytes: 0),
            SyncRoot(id: folder, kind: .folder, title: "Carpeta renombrada", parent: lib, bytes: 0),
            SyncRoot(id: child, kind: .document, title: "Nuevo en la carpeta", parent: folder, bytes: 5),
            SyncRoot(id: other, kind: .document, title: "Nuevo suelto", parent: lib, bytes: 5),
        ]
        let merged = SyncController.mergeRoots(draft, roots: roots)
        XCTAssertEqual(merged.map(\.id), [lib, folder, child, other])
        XCTAssertEqual(merged.map(\.selected), [false, true, true, false])
        XCTAssertEqual(merged[1].title, "Carpeta renombrada")
        XCTAssertEqual(SyncController.mergeRoots(draft, roots: []), draft, "a failed read keeps the draft")
    }

    /// A peer proposal approved after its round ended says only a round is missing, and its draft cannot be saved on
    /// top of the approved epoch.
    func testAProposalApprovedHereWaitsOnlyForARound() async throws {
        let network = SyncMemoryDiscoveryNetwork()
        let mac = try device("Mac", network), pad = try device("iPad", network)
        let doc = WireUUID.random()
        try mac.adapter.createDoc(doc, title: "Notas")
        let (_, macPin) = try await pairByQR(mac, pad)
        await pad.controller.perform(.setPaused(true))
        try SQLSyncStore(sql: pad.sql).saveGrant(SyncGrant(peer: macPin, epoch: .random(), outgoing: [],
                                                            incoming: [.init(id: doc, recursive: false)],
                                                            state: .approvedLocally, updatedAt: Date()))
        pad.controller.refresh()
        let d = try XCTUnwrap(pad.controller.state.devices.first)
        XCTAssertEqual(d.status, .awaitingApproval)
        XCTAssertTrue(d.approvedHere)
        await pad.controller.perform(.editSelection(peer: macPin))
        XCTAssertEqual(pad.controller.state.proposals.first?.approvedLocally, true)
    }
}

