import CryptoKit
import MochilaSyncCore
@testable import MochilaSyncNet
import XCTest

final class Screen: SyncPairingDelegate, @unchecked Sendable {
    let approves: Bool
    let confirms: Bool
    private let lock = NSLock()
    private var shown: [SyncSASCode] = []
    private var asked = 0

    init(approves: Bool = true, confirms: Bool = true) {
        self.approves = approves
        self.confirms = confirms
    }

    var codes: [SyncSASCode] { lock.withLock { shown } }
    var prompts: Int { lock.withLock { asked } }

    func confirm(code: SyncSASCode, peerName: String) async -> Bool {
        lock.withLock { shown.append(code); asked += 1 }
        return confirms
    }

    func approve(peerName: String, platform: SyncPlatform) async -> Bool {
        lock.withLock { asked += 1 }
        return approves
    }
}

/// Deterministic randomness for seeded runs (SplitMix64).
final class Seeded: @unchecked Sendable {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }
    func bytes(_ n: Int) -> Data {
        var out = Data()
        while out.count < n {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            withUnsafeBytes(of: z.bigEndian) { out.append(contentsOf: $0) }
        }
        return out.prefix(n)
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date()
    var now: Date { lock.withLock { t } }
    func advance(_ s: TimeInterval) { lock.withLock { t = t.addingTimeInterval(s) } }
}

struct Side {
    let identity: SyncLocalIdentity
    let installation = WireUUID.random()
    let screen: Screen
    init(_ screen: Screen = Screen()) throws {
        identity = try newIdentity()
        self.screen = screen
    }

    init(identity: SyncLocalIdentity, screen: Screen = Screen()) {
        self.identity = identity
        self.screen = screen
    }
}

final class PairingTests: XCTestCase {
    // MARK: corpus

    func testURIVectors() throws {
        let doc = try Corpus.json("pairing/uris.json")
        for v in doc["valid"]!.array {
            let uri = v["uri"]!.string!
            let payload = try SyncPairingURI.decode(uri, app: v["app"]!.string!)
            let endpoints = v["endpoints"]!.array.map { SyncEndpoint(host: $0.array[0].string!, port: UInt16($0.array[1].int!)) }
            XCTAssertEqual([payload.endpoint] + payload.alternateEndpoints, endpoints, uri)
            XCTAssertEqual(payload.pin.string, v["pin"]!.string)
            XCTAssertEqual(payload.challenge, v["challenge"]!.string)
            XCTAssertEqual(payload.expires, Date(timeIntervalSince1970: TimeInterval(v["expires"]!.int!)))
            XCTAssertEqual(try SyncPairingURI.encode(payload), uri)
        }
        for v in doc["invalid"]!.array {
            let name = v["name"]!.string!
            XCTAssertThrowsError(try SyncPairingURI.decode(v["uri"]!.string!, app: v["app"]!.string!), name) { error in
                let code: String = switch error as? SyncPairingPayloadError {
                case .malformed: "malformed"
                case .wrongApp: "wrong_app"
                case .unsupportedVersion: "unsupported_version"
                case nil: "other"
                }
                XCTAssertEqual(code, v["error"]!.string, name)
            }
        }
    }

    func testPairMessageVectors() throws {
        let doc = try Corpus.json("pairing/messages.json")
        for v in doc["valid"]!.array {
            let body = Data(v.string!.utf8)
            XCTAssertEqual(SyncPairMessageCodec.encode(try SyncPairMessageCodec.decode(body)), body)
        }
        for v in doc["invalid"]!.array {
            XCTAssertThrowsError(try SyncPairMessageCodec.decode(Data(v["json"]!.string!.utf8)), v["name"]!.string!) { error in
                XCTAssertEqual((error as? SyncPairMessageError)?.code, v["code"]!.string, v["name"]!.string!)
                XCTAssertEqual((error as? SyncPairMessageError)?.path, v["path"]!.string, v["name"]!.string!)
            }
        }
    }

    func testSASVectors() throws {
        for v in try Corpus.json("sas/vectors.json")["vectors"]!.array {
            let fpI = SHA256Hex(v["initiatorPin"]!.string!)!, fpR = SHA256Hex(v["responderPin"]!.string!)!
            let nA = hex(v["initiatorNonce"]!.string!), nB = hex(v["responderNonce"]!.string!)
            let app = v["app"]!.string!
            XCTAssertEqual(SyncSAS.commitment(nonce: nA, initiatorPin: fpI).string, v["commitment"]!.string)
            let frames = v["transcript"]!.array.map { hex($0.string!) }
            // The transcript frames are real PAIR_* messages that the codec round-trips.
            for f in frames {
                let decoded = try SyncFrameDecoder.decodeAll(f)
                XCTAssertEqual(SyncPairMessageCodec.frame(try SyncPairMessageCodec.decode(decoded[0].body)).encoded(), f)
            }
            let th = SyncSAS.transcriptHash(frames)
            XCTAssertEqual(hexString(th), v["transcriptHash"]!.string)
            func code(_ i: SHA256Hex, _ r: SHA256Hex, _ t: Data) -> String {
                SyncSAS.code(app: app, initiatorPin: i, responderPin: r, initiatorNonce: nA, responderNonce: nB, transcriptHash: t).digits
            }
            XCTAssertEqual(code(fpI, fpR, th), v["code"]!.string)
            XCTAssertEqual(code(fpI, fpR, hex(v["tamperedTranscriptHash"]!.string!)), v["tamperedCode"]!.string)
            XCTAssertEqual(code(fpR, fpI, th), v["swappedPinsCode"]!.string)
            XCTAssertNotEqual(v["code"]!.string, v["tamperedCode"]!.string, "a transcript tamper changes the code")
        }
    }

    // MARK: protocol over an in-memory pair

    func run(_ a: Side, _ b: Side, method: SyncPairingMethod, window: SyncPairingWindow?, clock: Clock = Clock(),
             initiatorPinSeen: SHA256Hex? = nil) async -> (Result<SyncPeer, Error>, Result<SyncPeer, Error>) {
        let (ti, tr) = SyncMemoryTransport.pair(initiatorPin: a.identity.pin, responderPin: initiatorPinSeen ?? b.identity.pin)
        let now: @Sendable () -> Date = { clock.now }
        async let left = attempt { try await SyncPairingSession(app: "libreta", installation: a.installation, now: now)
            .pair(over: ti, method: method, local: a.identity, deviceName: "iPad", platform: .ipad, delegate: a.screen) }
        async let right = attempt { try await SyncPairingSession(app: "libreta", installation: b.installation, window: window, now: now)
            .pair(over: tr, method: .showQR, local: b.identity, deviceName: "Mac", platform: .mac, delegate: b.screen) }
        return await (left, right)
    }

    func qr(_ b: Side, _ window: SyncPairingWindow, challenge: String? = nil) -> SyncPairingMethod {
        .scannedQR(SyncPairingPayload(app: "libreta", endpoint: SyncEndpoint(host: "127.0.0.1", port: 1), pin: b.identity.pin,
                                      challenge: challenge ?? window.challenge, expires: window.expires))
    }

    func testQRPairingNeedsBothApprovalsAndRecordsBothAliases() async throws {
        let (a, b) = (try Side(), try Side())
        let clock = Clock()
        let window = SyncPairingWindow(app: "libreta", now: { clock.now })
        let (left, right) = await run(a, b, method: qr(b, window), window: window, clock: clock)
        let macSeenByIPad = try left.get(), iPadSeenByMac = try right.get()
        XCTAssertEqual(macSeenByIPad.pin, b.identity.pin)
        XCTAssertEqual(macSeenByIPad.name, "Mac")
        XCTAssertEqual(macSeenByIPad.platform, .mac)
        XCTAssertEqual(macSeenByIPad.installation, b.installation)
        XCTAssertEqual(iPadSeenByMac.pin, a.identity.pin)
        XCTAssertEqual(iPadSeenByMac.name, "iPad")
        XCTAssertEqual(a.screen.prompts, 1)
        XCTAssertEqual(b.screen.prompts, 1)
        XCTAssertEqual(window.closed, .paired)
    }

    func testRejectingOnEitherScreenPairsNobody() async throws {
        for (approvesA, approvesB) in [(false, true), (true, false)] {
            let (a, b) = (try Side(Screen(approves: approvesA)), try Side(Screen(approves: approvesB)))
            let window = SyncPairingWindow(app: "libreta")
            let (left, right) = await run(a, b, method: qr(b, window), window: window)
            XCTAssertThrowsError(try left.get()) { XCTAssertEqual($0 as? SyncPairingError, .rejected) }
            XCTAssertThrowsError(try right.get()) { XCTAssertEqual($0 as? SyncPairingError, .rejected) }
            XCTAssertNil(window.closed, "a rejection counts as a failure but keeps the window")
        }
    }

    func testReusedChallengeIsRefused() async throws {
        let (a, b) = (try Side(Screen(approves: false)), try Side())
        let window = SyncPairingWindow(app: "libreta")
        _ = await run(a, b, method: qr(b, window), window: window)
        let c = try Side()
        let (left, right) = await run(c, b, method: qr(b, window), window: window)
        XCTAssertThrowsError(try left.get()) { XCTAssertEqual($0 as? SyncPairingError, .challengeMismatch) }
        XCTAssertThrowsError(try right.get()) { XCTAssertEqual($0 as? SyncPairingError, .challengeMismatch) }
        XCTAssertEqual(c.screen.prompts, 0)
    }

    func testRateLimitAfterThreeFailures() async throws {
        let b = try Side()
        let window = SyncPairingWindow(app: "libreta")
        for k in 0..<3 {
            let (left, _) = await run(try Side(), b, method: qr(b, window, challenge: String(repeating: "\(k)", count: 64)), window: window)
            XCTAssertThrowsError(try left.get()) { XCTAssertEqual($0 as? SyncPairingError, .challengeMismatch) }
        }
        XCTAssertEqual(window.closed, .rateLimited)
        // Even the right challenge is refused now.
        let (left, _) = await run(try Side(), b, method: qr(b, window), window: window)
        XCTAssertThrowsError(try left.get()) { XCTAssertEqual($0 as? SyncPairingError, .rateLimited) }
    }

    func testWindowExpiresAtTwoMinutesOnTheInjectedClock() async throws {
        let (a, b) = (try Side(), try Side())
        let clock = Clock()
        let window = SyncPairingWindow(app: "libreta", now: { clock.now })
        clock.advance(119)
        XCTAssertTrue(window.isOpen)
        XCTAssertTrue(SyncPairingWindow.admits(pin: a.identity.pin, trusted: { _ in false }, window: window))
        clock.advance(1)
        XCTAssertEqual(window.closed, .expired)
        XCTAssertFalse(SyncPairingWindow.admits(pin: a.identity.pin, trusted: { _ in false }, window: window))
        XCTAssertTrue(SyncPairingWindow.admits(pin: a.identity.pin, trusted: { $0 == a.identity.pin }, window: window))
        // The scanner refuses an expired QR without connecting; the listener refuses a late PAIR_HELLO too.
        let (left, right) = await run(a, b, method: qr(b, window), window: window, clock: clock)
        XCTAssertThrowsError(try left.get()) { XCTAssertEqual($0 as? SyncPairingError, .expired) }
        _ = right
        let stale = SyncPairingWindow(app: "libreta", now: { clock.now })
        let late = SyncPairingMethod.scannedQR(SyncPairingPayload(app: "libreta", endpoint: SyncEndpoint(host: "h", port: 1),
                                                                  pin: b.identity.pin, challenge: stale.challenge))
        clock.advance(121)
        let (l2, r2) = await run(a, b, method: late, window: stale, clock: clock)
        XCTAssertThrowsError(try l2.get()) { XCTAssertEqual($0 as? SyncPairingError, .expired) }
        XCTAssertThrowsError(try r2.get()) { XCTAssertEqual($0 as? SyncPairingError, .expired) }
    }

    /// Review round 3: a QR side that stalls after the scanner's HELLO fails the attempt quickly instead of hanging.
    func testAStalledExchangeFailsTheAttemptAfterTheStepTimeout() async throws {
        let (a, b) = (try Side(), try Side())
        let window = SyncPairingWindow(app: "libreta")
        let (ti, tr) = SyncMemoryTransport.pair(initiatorPin: a.identity.pin, responderPin: b.identity.pin)
        let session = SyncPairingSession(app: "libreta", installation: a.installation)
        session.stepTimeout = 0.3
        let started = Date()
        do {
            _ = try await session.pair(over: ti, method: qr(b, window), local: a.identity, deviceName: "iPad", platform: .ipad,
                                       delegate: a.screen)
            XCTFail("paired with a peer that never answered")
        } catch {
            XCTAssertEqual(error as? SyncTransportError, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let hello = try await tr.receive()
        XCTAssertNotNil(hello, "the HELLO left; the peer just never answered")
    }

    func testScannerSendsNoChallengeToAKeyThatIsNotTheQRFingerprint() async throws {
        let (a, b, attacker) = (try Side(), try Side(), try Side())
        let window = SyncPairingWindow(app: "libreta")
        // The transport authenticated the attacker's key (as a code-pairing connection would); the QR names b's key.
        let (ti, tr) = SyncMemoryTransport.pair(initiatorPin: a.identity.pin, responderPin: attacker.identity.pin)
        do {
            _ = try await SyncPairingSession(app: "libreta", installation: a.installation)
                .pair(over: ti, method: qr(b, window), local: a.identity, deviceName: "iPad", platform: .ipad, delegate: a.screen)
            XCTFail("paired with the wrong key")
        } catch {
            XCTAssertEqual(error as? SyncTransportError, .untrustedPeer)
        }
        let leaked = try await tr.receive()
        XCTAssertNil(leaked, "nothing, in particular not the challenge, reached the attacker")
    }

    func testHonestCodePairingShowsEqualCodes() async throws {
        let (a, b) = (try Side(), try Side())
        let window = SyncPairingWindow(app: "libreta")
        let (left, right) = await run(a, b, method: .code, window: window)
        XCTAssertEqual(try left.get().pin, b.identity.pin)
        XCTAssertEqual(try right.get().pin, a.identity.pin)
        XCTAssertEqual(a.screen.codes.count, 1)
        XCTAssertEqual(a.screen.codes, b.screen.codes)
        XCTAssertEqual(window.closed, .paired)
    }

    /// Security round 1: code pairing admits any key, so before both PAIR_CONFIRM(true) neither side discloses its
    /// device name or stable installation UUID; the real PAIR_PEER follows the confirmations.
    func testCodePairingDisclosesNamesAndInstallationsOnlyAfterBothConfirmations() async throws {
        for confirms in [true, false] {
            let (a, b) = (try Side(), try Side(Screen(confirms: confirms)))
            let window = SyncPairingWindow(app: "libreta")
            let (ti, tr) = SyncMemoryTransport.pair(initiatorPin: a.identity.pin, responderPin: b.identity.pin)
            let (li, lr) = (SyncFaultTransport(ti), SyncFaultTransport(tr))
            async let left = attempt { try await SyncPairingSession(app: "libreta", installation: a.installation)
                .pair(over: li, method: .code, local: a.identity, deviceName: "iPad de Ana", platform: .ipad, delegate: a.screen) }
            async let right = attempt { try await SyncPairingSession(app: "libreta", installation: b.installation, window: window)
                .pair(over: lr, method: .showQR, local: b.identity, deviceName: "Mac de Ana", platform: .mac, delegate: b.screen) }
            let (l, r) = await (left, right)
            for (log, name, installation) in [(li.log, "iPad de Ana", a.installation), (lr.log, "Mac de Ana", b.installation)] {
                let messages = try log.map { try SyncPairMessageCodec.decode($0.body) }
                let confirmed = messages.firstIndex { if case .confirm = $0 { true } else { false } } ?? messages.count
                for m in messages[..<confirmed] {
                    if case let .peer(id, n, _) = m {
                        XCTAssertNotEqual(id, installation)
                        XCTAssertNotEqual(n, name)
                    }
                }
                let late = messages[confirmed...].contains { if case .peer = $0 { true } else { false } }
                XCTAssertEqual(late, confirms, "the real PAIR_PEER only after both confirmations")
            }
            XCTAssertEqual(b.screen.codes, a.screen.codes)
            if confirms {
                XCTAssertEqual(try l.get().name, "Mac de Ana")
                XCTAssertEqual(try l.get().installation, b.installation)
                XCTAssertEqual(try r.get().name, "iPad de Ana")
                XCTAssertEqual(try r.get().installation, a.installation)
            } else {
                XCTAssertThrowsError(try l.get())
            }
        }
    }

    /// Security round 1: a connection that closes before PAIR_HELLO (the higher pin's probe, a second endpoint of the
    /// same device) presented nothing and does not use up one of the three failures; one that sends garbage does.
    func testAConnectionClosedBeforeHelloDoesNotCountAsAFailure() async throws {
        let b = try Side()
        let window = SyncPairingWindow(app: "libreta")
        func probe(_ frames: [SyncFrame]) async {
            let (ti, tr) = SyncMemoryTransport.pair(initiatorPin: try! newIdentity().pin, responderPin: b.identity.pin)
            async let responder = attempt { try await SyncPairingSession(app: "libreta", installation: b.installation, window: window)
                .pair(over: tr, method: .showQR, local: b.identity, deviceName: "Mac", platform: .mac, delegate: b.screen) }
            for f in frames { try? await ti.send(f) }
            ti.close()
            _ = await responder
        }
        for _ in 0..<5 { await probe([]) }
        XCTAssertTrue(window.isOpen, "five silent probes leave the window open")
        let (left, right) = await run(try Side(), b, method: .code, window: window)
        XCTAssertNoThrow(try left.get())
        XCTAssertNoThrow(try right.get())

        let other = SyncPairingWindow(app: "libreta")
        let c = try Side()
        for _ in 0..<3 {
            let (ti, tr) = SyncMemoryTransport.pair(initiatorPin: try newIdentity().pin, responderPin: c.identity.pin)
            async let responder = attempt { try await SyncPairingSession(app: "libreta", installation: c.installation, window: other)
                .pair(over: tr, method: .showQR, local: c.identity, deviceName: "Mac", platform: .mac, delegate: c.screen) }
            try await ti.send(SyncPairMessageCodec.frame(.commit(commitment: SHA256Hex.digest(of: Data()))))
            ti.close()
            _ = await responder
        }
        XCTAssertEqual(other.closed, .rateLimited, "messages out of order still count")
    }

    func testAWindowWithoutCodePairingRefusesIt() async throws {
        let window = SyncPairingWindow(app: "libreta", allowsCode: false)
        let (left, right) = await run(try Side(), try Side(), method: .code, window: window)
        XCTAssertThrowsError(try left.get()) { XCTAssertEqual($0 as? SyncPairingError, .incompatible) }
        XCTAssertThrowsError(try right.get()) { XCTAssertEqual($0 as? SyncPairingError, .incompatible) }
        XCTAssertEqual(SyncPairingWindow.codeFeature, "pair.sas.v1")
    }

    func testMismatchedCodesLockTheWindowAfterThreeAttempts() async throws {
        let b = try Side(Screen(confirms: false))
        let window = SyncPairingWindow(app: "libreta")
        for _ in 0..<3 {
            let (left, right) = await run(try Side(), b, method: .code, window: window)
            XCTAssertThrowsError(try left.get()) { XCTAssertEqual($0 as? SyncPairingError, .codeMismatch) }
            XCTAssertThrowsError(try right.get()) { XCTAssertEqual($0 as? SyncPairingError, .codeMismatch) }
        }
        XCTAssertEqual(window.closed, .rateLimited)
        let (left, _) = await run(try Side(), try Side(), method: .code, window: window)
        XCTAssertThrowsError(try left.get()) { XCTAssertEqual($0 as? SyncPairingError, .rateLimited) }
    }

    // MARK: active interception

    /// A relay that terminates both connections with its own key, forwards what it can and must commit to its own
    /// nonce towards the responder before it learns the initiator's. Returns the two codes.
    static let keys = (try! newIdentity(), try! newIdentity())

    func intercept(seed: UInt64, cheatReveal: Bool = false) async throws -> (SyncSASCode?, SyncSASCode?, Error?) {
        let (a, b) = (Side(identity: Self.keys.0), Side(identity: Self.keys.1))
        let relayKey = SHA256Hex.digest(of: Data("relay:\(seed)".utf8))
        let rng = Seeded(seed)
        let window = SyncPairingWindow(app: "libreta")
        let (ia, ir) = SyncMemoryTransport.pair(initiatorPin: a.identity.pin, responderPin: relayKey)
        let (ra, rr) = SyncMemoryTransport.pair(initiatorPin: relayKey, responderPin: b.identity.pin)
        func pass(_ from: SyncTransport, _ to: SyncTransport) async throws -> SyncPairMessage {
            let f = try await from.receive()!
            try await to.send(f)
            return try SyncPairMessageCodec.decode(f.body)
        }
        func put(_ to: SyncTransport, _ m: SyncPairMessage) async throws { try await to.send(SyncPairMessageCodec.frame(m)) }
        async let initiator = attempt { try await SyncPairingSession(app: "libreta", installation: a.installation, random: rng.bytes)
            .pair(over: ia, method: .code, local: a.identity, deviceName: "iPad", platform: .ipad, delegate: a.screen) }
        async let responder = attempt { try await SyncPairingSession(app: "libreta", installation: b.installation, window: window, random: rng.bytes)
            .pair(over: rr, method: .showQR, local: b.identity, deviceName: "Mac", platform: .mac, delegate: b.screen) }
        var relayError: Error?
        do {
            _ = try await pass(ir, ra) // HELLO
            _ = try await pass(ra, ir) // responder PEER
            _ = try await pass(ir, ra) // initiator PEER
            _ = try await ir.receive() // the initiator's commitment binds its key, useless towards the responder
            let fakeA = rng.bytes(32)
            try await put(ra, .commit(commitment: SyncSAS.commitment(nonce: fakeA, initiatorPin: relayKey)))
            guard case .nonce = try SyncPairMessageCodec.decode(try await ra.receive()!.body) else { throw SyncPairingViolation(reason: "relay") }
            try await put(ir, .nonce(SyncHex.encode(rng.bytes(32))))
            _ = try await ir.receive() // the initiator's reveal, too late to steer the responder's code
            try await put(ra, .reveal(SyncHex.encode(cheatReveal ? rng.bytes(32) : fakeA)))
            // Each side sends exactly one PAIR_CONFIRM (or an error and closes).
            // When both confirm, each then sends its real PAIR_PEER: forward at most two frames each way.
            async let up: Void = { for _ in 0..<2 { if let f = try? await ir.receive() { try? await ra.send(f) } else { ra.close(); return } } }()
            async let down: Void = { for _ in 0..<2 { if let f = try? await ra.receive() { try? await ir.send(f) } else { ir.close(); return } } }()
            _ = await (up, down)
        } catch {
            relayError = error
        }
        let (l, r) = await (initiator, responder)
        ia.close(); ir.close(); ra.close(); rr.close()
        var outcome: Error?
        if case .failure(let e) = r { outcome = e }
        if case .failure(let e) = l, outcome == nil { outcome = e }
        _ = relayError
        return (a.screen.codes.first, b.screen.codes.first, outcome)
    }

    func testRelayWithItsOwnKeyYieldsMismatchingCodes() async throws {
        let runs = 10_000
        var matches = 0
        var compared = 0
        for seed in 0..<UInt64(runs) {
            let (codeA, codeB, _) = try await intercept(seed: seed)
            guard let codeA, let codeB else { continue }
            compared += 1
            if codeA == codeB { matches += 1 }
        }
        XCTAssertEqual(compared, runs, "both users saw a code in every run")
        // Expected matches: runs / 10^6 = 0.01.
        XCTAssertLessThanOrEqual(matches, 1)
    }

    func testARevealThatDoesNotMatchTheCommitmentAborts() async throws {
        let (_, codeB, error) = try await intercept(seed: 7, cheatReveal: true)
        XCTAssertNil(codeB, "the responder never shows a code")
        XCTAssertEqual(error as? SyncPairingError, .codeMismatch)
    }

    func testReplayedOrReorderedMessagesAbort() async throws {
        let b = try Side()
        for script in [
            [SyncPairMessage.hello(v: 1, app: "libreta", method: .code, challenge: nil), .hello(v: 1, app: "libreta", method: .code, challenge: nil)],
            [.hello(v: 1, app: "libreta", method: .code, challenge: nil), .commit(commitment: SHA256Hex.digest(of: Data()))],
            [.peer(installation: .random(), name: "x", platform: .mac)],
        ] {
            let window = SyncPairingWindow(app: "libreta")
            let other = try newIdentity()
            let (ti, tr) = SyncMemoryTransport.pair(initiatorPin: other.pin, responderPin: b.identity.pin)
            async let responder = attempt { try await SyncPairingSession(app: "libreta", installation: b.installation, window: window)
                .pair(over: tr, method: .showQR, local: b.identity, deviceName: "Mac", platform: .mac, delegate: b.screen) }
            for m in script { try await ti.send(SyncPairMessageCodec.frame(m)) }
            var got: [SyncPairMessage] = []
            while let f = try await ti.receive() { got.append(try SyncPairMessageCodec.decode(f.body)) }
            let outcome = await responder
            XCTAssertThrowsError(try outcome.get()) { XCTAssertTrue($0 is SyncPairingViolation, "\($0)") }
            XCTAssertEqual(got.last, .error(.protocolViolation))
        }
        XCTAssertEqual(b.screen.prompts, 0)
    }

    // MARK: over TLS, with a trust store and forget

    func testPairOverTLSThenSessionWithoutPromptsAndForgetRequiresNewPairing() async throws {
        let (a, b) = (try Side(), try Side())
        let trustA = try SyncTrustFile(), trustB = try SyncTrustFile()
        let window = SyncPairingWindow(app: "libreta")
        let windowRef = WindowBox(window)
        let server = SyncNWConnector(identity: b.identity, listenHost: "127.0.0.1")
        defer { server.stopListening() }
        let inbox = Inbox()
        let port = try await server.listen(port: 0, isAcceptable: { pin in
            SyncPairingWindow.admits(pin: pin, trusted: trustB.isTrusted, window: windowRef.window)
        }, accept: { inbox.add($0) })
        let payload = SyncPairingPayload(app: "libreta", endpoint: SyncEndpoint(host: "127.0.0.1", port: port), pin: b.identity.pin,
                                         challenge: window.challenge, expires: window.expires)
        let uri = try SyncPairingURI.encode(payload)
        let scanned = try SyncPairingURI.decode(uri, app: "libreta")
        let client = try await SyncNWConnector(identity: a.identity).connect(to: scanned.endpoint, pin: scanned.pin)
        async let left = SyncPairingSession(app: "libreta", installation: a.installation)
            .pair(over: client, method: .scannedQR(scanned), local: a.identity, deviceName: "iPad", platform: .ipad, delegate: a.screen)
        let accepted = try await inbox.first()
        let right = try await SyncPairingSession(app: "libreta", installation: b.installation, window: window)
            .pair(over: accepted, method: .showQR, local: b.identity, deviceName: "Mac", platform: .mac, delegate: b.screen)
        try trustA.trust(try await left)
        try trustB.trust(right)
        client.close()
        accepted.close()
        windowRef.window = nil
        XCTAssertEqual(a.screen.prompts + b.screen.prompts, 2)

        // A pinned session: no window, no prompt.
        let again = try await SyncNWConnector(identity: a.identity).connect(to: scanned.endpoint, pin: try trustA.peers()[0].pin)
        try await again.send(binary("HELLO"))
        while inbox.all.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        let received = try await inbox.all[1].receive()
        XCTAssertEqual(received, try binary("HELLO"))
        XCTAssertEqual(a.screen.prompts + b.screen.prompts, 2)

        // Forget: sessions close, the pin goes, reconnection is refused until a new pairing.
        server.disconnect(pin: a.identity.pin)
        try trustB.forget(pin: a.identity.pin)
        let dropped = try? await again.receive()
        XCTAssertNil(dropped ?? nil)
        let refused = try await SyncNWConnector(identity: a.identity).connect(to: scanned.endpoint, pin: b.identity.pin) as! SyncNWTransport
        try? await refused.send(binary("HELLO"))
        let nothing = try? await refused.receive()
        XCTAssertNil(nothing ?? nil)
        XCTAssertFalse(refused.isAuthenticated)
        XCTAssertEqual(inbox.all.count, 2)
    }
}

final class WindowBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SyncPairingWindow?
    init(_ window: SyncPairingWindow?) { current = window }
    var window: SyncPairingWindow? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

func attempt<T>(_ body: () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await body()) } catch { return .failure(error) }
}
