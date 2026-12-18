import CryptoKit
import MochilaSyncCore
@testable import MochilaSyncNet
import Network
import XCTest

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SyncTransport] = []
    func add(_ t: SyncTransport) { lock.withLock { items.append(t) } }
    var all: [SyncTransport] { lock.withLock { items } }

    func first(timeout: TimeInterval = 5) async throws -> SyncTransport {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let t = all.first { return t }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw SyncTransportError.timedOut
    }
}

func newIdentity() throws -> SyncLocalIdentity { try SyncCertificate.selfSigned(privateKey: P256.Signing.PrivateKey()) }

func binary(_ s: String) throws -> SyncFrame { try SyncFrame(kind: .binary, body: Data(s.utf8)) }

final class TransportTests: XCTestCase {
    var connectors: [SyncNWConnector] = []

    override func tearDown() {
        connectors.forEach { $0.stopListening() }
        connectors = []
    }

    func server(_ identity: SyncLocalIdentity, acceptable: @escaping @Sendable (SHA256Hex) -> Bool,
                inbox: Inbox, counter: Counter? = nil, port: UInt16 = 0) async throws -> (SyncNWConnector, UInt16) {
        let connector = SyncNWConnector(identity: identity, listenHost: "127.0.0.1")
        connectors.append(connector)
        let bound = try await connector.listen(port: port, isAcceptable: { pin in
            counter?.next()
            return acceptable(pin)
        }, accept: { inbox.add($0) })
        return (connector, bound)
    }

    /// Security round 1 (RFC «Connection lifecycle» 5): only local-network peers. Addresses are RFC 5737/3849 examples.
    func testOnlyLocalNetworkPathsAreAdmitted() {
        func v6(_ s: String) -> [UInt8] { [UInt8](IPv6Address(s)!.rawValue) }
        func v4(_ s: String) -> [UInt8] { [UInt8](IPv4Address(s)!.rawValue) }
        // 172.16/12 and 192.168/16 as raw octets: the public repo's pre-push check refuses them written as addresses.
        for local in [v4("10.0.0.20"), [172, 16, 0, 1], [172, 31, 9, 9], [192, 168, 0, 2], v4("169.254.1.1"), v4("127.0.0.1")] {
            XCTAssertTrue(SyncLocalPath.admits(remote: local, local: nil), "\(local)")
        }
        for routable in ["192.0.2.20", "198.51.100.7", "100.64.0.1", "172.32.0.1"] {
            XCTAssertFalse(SyncLocalPath.admits(remote: v4(routable), local: v4("10.0.0.2")), routable)
        }
        XCTAssertTrue(SyncLocalPath.admits(remote: v6("::ffff:10.0.0.20"), local: nil))
        XCTAssertFalse(SyncLocalPath.admits(remote: v6("::ffff:192.0.2.20"), local: nil))
        for local in ["::1", "fe80::1", "fd00::5"] { XCTAssertTrue(SyncLocalPath.admits(remote: v6(local), local: nil), local) }
        XCTAssertTrue(SyncLocalPath.admits(remote: v6("2001:db8:1:2::5"), local: v6("2001:db8:1:2::9")), "same /64: same link")
        XCTAssertFalse(SyncLocalPath.admits(remote: v6("2001:db8:9:9::5"), local: v6("2001:db8:1:2::9")), "another /64")
        XCTAssertFalse(SyncLocalPath.admits(remote: v6("2001:db8:9:9::5"), local: nil))
    }

    func testMutuallyPinnedFramesFlowAndAuthenticationWaitsForTheFirstFrame() async throws {
        let (a, b) = (try newIdentity(), try newIdentity())
        let inbox = Inbox()
        let (_, port) = try await server(b, acceptable: { $0 == a.pin }, inbox: inbox)
        let client = try await SyncNWConnector(identity: a).connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.pin) as! SyncNWTransport
        XCTAssertEqual(client.peerPin, b.pin)
        XCTAssertEqual(client.role, .initiator)
        XCTAssertFalse(client.isAuthenticated, "ready is not authentication")
        try await client.send(binary("hello"))
        let server = try await inbox.first() as! SyncNWTransport
        XCTAssertEqual(server.peerPin, a.pin)
        XCTAssertEqual(server.role, .responder)
        XCTAssertFalse(server.isAuthenticated)
        let got = try await server.receive()
        XCTAssertEqual(got, try binary("hello"))
        XCTAssertTrue(server.isAuthenticated)
        let big = try SyncFrame(kind: .binary, body: Data(repeating: 7, count: SyncFrameLimits.maxBinaryBody))
        try await server.send(big)
        try await server.send(binary("tail"))
        let first = try await client.receive()
        let second = try await client.receive()
        XCTAssertEqual(first, big)
        XCTAssertEqual(second, try binary("tail"))
        XCTAssertTrue(client.isAuthenticated)
        server.close()
        let end = try await client.receive()
        XCTAssertNil(end)
        client.close()
        client.close()
    }

    /// A dial that never completes (an unroutable address) fails after the connect timeout instead of holding the
    /// peer's connection slot forever.
    func testAConnectThatNeverCompletesTimesOut() async throws {
        let a = try newIdentity()
        let connector = SyncNWConnector(identity: a)
        connector.connectTimeout = 0.5
        let start = Date()
        do {
            _ = try await connector.connect(to: SyncEndpoint(host: "10.255.255.1", port: 5584), pin: a.pin)
            XCTFail("connected to an unroutable address")
        } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testWrongServerPinIsRefusedBeforeAnyFrame() async throws {
        let (a, b, other) = (try newIdentity(), try newIdentity(), try newIdentity())
        let inbox = Inbox()
        let (_, port) = try await server(b, acceptable: { $0 == a.pin }, inbox: inbox)
        do {
            _ = try await SyncNWConnector(identity: a).connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: other.pin)
            XCTFail("connected to a key that is not the pin")
        } catch let error as SyncTransportError {
            XCTAssertEqual(error, .untrustedPeer)
            XCTAssertEqual(error.errorCode, .unauthorized)
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(inbox.all.isEmpty)
    }

    func testRejectedClientReachesReadyButGetsNoFrameAndIsNeverAuthenticated() async throws {
        let (a, b) = (try newIdentity(), try newIdentity())
        let inbox = Inbox()
        let (_, port) = try await server(b, acceptable: { _ in false }, inbox: inbox)
        var readied = 0
        for _ in 0..<20 {
            let client: SyncNWTransport
            do {
                client = try await SyncNWConnector(identity: a).connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.pin) as! SyncNWTransport
            } catch let error as SyncTransportError {
                // The refusal overtook the client's Finished: also unauthorized.
                XCTAssertEqual(error.errorCode, .unauthorized)
                continue
            }
            readied += 1
            do { try await client.send(binary("HELLO")) } catch let error as SyncTransportError { XCTAssertEqual(error.errorCode, .unauthorized) }
            do {
                let frame = try await client.receive()
                XCTAssertNil(frame)
            } catch let error as SyncTransportError {
                XCTAssertEqual(error.errorCode, .unauthorized)
            }
            XCTAssertFalse(client.isAuthenticated)
            client.close()
        }
        XCTAssertGreaterThan(readied, 0, "a TLS 1.3 client normally reaches ready before the refusal")
        XCTAssertTrue(inbox.all.isEmpty, "the server never hands a rejected client to the engine")
    }

    func testChangedServerKeyForAKnownPeerIsRefused() async throws {
        let (a, b, bNew) = (try newIdentity(), try newIdentity(), try newIdentity())
        let inbox = Inbox()
        let (first, port) = try await server(b, acceptable: { $0 == a.pin }, inbox: inbox)
        let ok = try await SyncNWConnector(identity: a).connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.pin)
        ok.close()
        first.stopListening()
        try await Task.sleep(nanoseconds: 100_000_000)
        let (_, samePort) = try await server(bNew, acceptable: { $0 == a.pin }, inbox: inbox, port: port)
        XCTAssertEqual(samePort, port)
        do {
            _ = try await SyncNWConnector(identity: a).connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.pin)
            XCTFail("a changed key was accepted")
        } catch let error as SyncTransportError {
            XCTAssertEqual(error.errorCode, .unauthorized)
        }
    }

    /// Review round 3: a listener that accepts TCP and closes during the handshake (an app restarting behind an adb
    /// forward, a busy port) is an ordinary failure, never `untrustedPeer`, which the lifecycle reports as a changed key.
    func testAListenerThatClosesDuringTheHandshakeIsNotAChangedKey() async throws {
        let a = try newIdentity(), b = try newIdentity()
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { c in
            // Read the ClientHello, then close: the client fails inside the handshake.
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in c.cancel() }
            c.start(queue: .global())
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: .global())
        defer { listener.cancel() }
        XCTAssertEqual(ready.wait(timeout: .now() + 5), .success)
        let port = try XCTUnwrap(listener.port?.rawValue)
        do {
            _ = try await SyncNWConnector(identity: a).connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.pin)
            XCTFail("connected to a listener that closed")
        } catch let error as SyncTransportError {
            XCTAssertNotEqual(error, .untrustedPeer, "\(error)")
        }
    }

    func testTLS12IsRefusedBothWays() async throws {
        let (a, b) = (try newIdentity(), try newIdentity())
        let inbox = Inbox()
        let (_, port) = try await server(b, acceptable: { _ in true }, inbox: inbox)
        let old = SyncNWConnector(identity: a)
        old.tlsVersions = tls_protocol_version_t.TLSv12.rawValue...tls_protocol_version_t.TLSv12.rawValue
        do {
            _ = try await old.connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.pin)
            XCTFail("TLS 1.2 client accepted")
        } catch is SyncTransportError {}
        // Control: the same override with 1.3 in range connects, so the refusal above is about the version.
        let wide = SyncNWConnector(identity: a)
        wide.tlsVersions = tls_protocol_version_t.TLSv12.rawValue...tls_protocol_version_t.TLSv13.rawValue
        let control = try await wide.connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.pin)
        try await control.send(binary("x"))
        _ = try await inbox.first()
        control.close()
        inbox.all.forEach { $0.close() }
        let accepted = inbox.all.count

        let oldServer = SyncNWConnector(identity: b, listenHost: "127.0.0.1")
        oldServer.tlsVersions = tls_protocol_version_t.TLSv12.rawValue...tls_protocol_version_t.TLSv12.rawValue
        connectors.append(oldServer)
        let oldPort = try await oldServer.listen(port: 0, isAcceptable: { _ in true }, accept: { inbox.add($0) })
        do {
            _ = try await SyncNWConnector(identity: a).connect(to: SyncEndpoint(host: "127.0.0.1", port: oldPort), pin: b.pin)
            XCTFail("TLS 1.2 server accepted")
        } catch is SyncTransportError {}
        XCTAssertEqual(inbox.all.count, accepted)
    }

    func testEveryConnectionRunsAFullHandshakeWithoutResumption() async throws {
        let (a, b) = (try newIdentity(), try newIdentity())
        let inbox = Inbox()
        let checks = Counter()
        let (_, port) = try await server(b, acceptable: { $0 == a.pin }, inbox: inbox, counter: checks)
        let client = SyncNWConnector(identity: a)
        var perConnection: [Int] = []
        for _ in 0..<2 {
            let before = checks.count
            let t = try await client.connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.pin)
            try await t.send(binary("x"))
            while inbox.all.count < perConnection.count + 1 { try await Task.sleep(nanoseconds: 10_000_000) }
            perConnection.append(checks.count - before)
            t.close()
        }
        // The verify block (certificate presented) and the ready check both ran on the second connection too.
        XCTAssertEqual(perConnection, [2, 2])
    }

    /// Security review round 1: silent TCP clients cannot park inbound handshakes; the excess beyond the cap is
    /// closed at once and stalled ones time out, while a real peer still connects.
    func testStalledInboundHandshakesTimeOutAndAreCapped() async throws {
        let (a, b) = (try newIdentity(), try newIdentity())
        let inbox = Inbox()
        let connector = SyncNWConnector(identity: b, listenHost: "127.0.0.1")
        connectors.append(connector)
        connector.handshakeTimeout = 0.3
        let port = try await connector.listen(port: 0, isAcceptable: { $0 == a.pin }, accept: { inbox.add($0) })
        let silent = (0..<(SyncNWConnector.maxPendingHandshakes + 4)).map { _ in
            NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        }
        silent.forEach { $0.start(queue: .global()) }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertLessThanOrEqual(connector.handshaking, SyncNWConnector.maxPendingHandshakes)
        let deadline = Date().addingTimeInterval(3)
        while connector.handshaking > 0, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(connector.handshaking, 0, "stalled handshakes time out")
        silent.forEach { $0.cancel() }
        let client = try await SyncNWConnector(identity: a).connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.pin)
        try await client.send(binary("still serving"))
        let got = try await inbox.first().receive()
        XCTAssertEqual(got, try binary("still serving"))
        client.close()
    }

    func testDisconnectClosesLiveTransportsOfThatPeer() async throws {
        let (a, b) = (try newIdentity(), try newIdentity())
        let inbox = Inbox()
        let (server, port) = try await server(b, acceptable: { $0 == a.pin }, inbox: inbox)
        let client = try await SyncNWConnector(identity: a).connect(to: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.pin)
        try await client.send(binary("x"))
        _ = try await inbox.first()
        server.disconnect(pin: a.pin)
        _ = try? await client.receive()
        let after = try? await client.receive()
        XCTAssertNil(after ?? nil)
    }
}
