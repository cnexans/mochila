import Foundation
import MochilaSyncCore

/// A PAIR_* message out of order, replayed, malformed or a closed connection mid-pairing. Always aborts.
public struct SyncPairingViolation: Error, Equatable, Sendable, CustomStringConvertible {
    public let reason: String
    public var description: String { "pairing protocol violation: \(reason)" }
}

/// Runs PAIR_* over a connected transport (WIRE.md «Pairing»). The TLS client is the initiator: it scanned the QR
/// (`.scannedQR`) or starts code comparison (`.code`). The listener is the responder and needs an open
/// `SyncPairingWindow`; it accepts either method. On success the caller stores the returned peer in its trust store;
/// on any failure nothing is stored and nothing but pairing data was exchanged. Twin: SyncPairingSession in :net.
public final class SyncPairingSession: SyncPairing {
    public static var window: TimeInterval { SyncPairingWindow.duration }

    public let app: String
    public let installation: WireUUID
    public let pairingWindow: SyncPairingWindow?
    private let now: @Sendable () -> Date
    private let random: (Int) -> Data
    /// Default bound on one PAIR_* read that waits on the other device rather than its user (review round 3).
    public static let stepTimeout: TimeInterval = 15
    /// A peer that stalls mid-exchange fails the attempt with `SyncTransportError.timedOut` instead of leaving the
    /// screen on «Conectando…» until the window expires. A PAIR_CONFIRM read waits on the other user (window-bounded).
    public var stepTimeout: TimeInterval = SyncPairingSession.stepTimeout

    public init(app: String, installation: WireUUID, window: SyncPairingWindow? = nil,
                now: @escaping @Sendable () -> Date = { Date() }, random: @escaping (Int) -> Data = SyncPairingRandom.bytes) {
        self.app = app
        self.installation = installation
        self.pairingWindow = window
        self.now = now
        self.random = random
    }

    public func pair(over transport: SyncTransport, method: SyncPairingMethod, local: SyncLocalIdentity, deviceName: String,
                     platform: SyncPlatform, delegate: SyncPairingDelegate) async throws -> SyncPeer {
        do {
            return try await run(over: transport, method: method, local: local, deviceName: deviceName, platform: platform,
                                 delegate: delegate)
        } catch {
            // Whatever failed, this connection carries nothing more.
            transport.close()
            throw error
        }
    }

    private func run(over transport: SyncTransport, method: SyncPairingMethod, local: SyncLocalIdentity, deviceName: String,
                     platform: SyncPlatform, delegate: SyncPairingDelegate) async throws -> SyncPeer {
        let me = SyncPairMessage.peer(installation: installation, name: deviceName, platform: platform)
        // Code pairing admits any key until both users confirm the code: until then this device introduces itself with a
        // throwaway installation UUID and its platform's generic name, never the device name or the stable installation
        // (security round 1). Its real PAIR_PEER follows both PAIR_CONFIRM(true) on the now authenticated channel.
        let anonymous = SyncPairMessage.peer(installation: .random(), name: Self.genericName(platform), platform: platform)
        let exchange = Exchange(transport, stepTimeout: stepTimeout)
        // A device never pairs with its own key (a QR scanned on the device that shows it, or a loop back to itself).
        guard transport.peerPin != local.pin else { throw SyncPairingError.rejected }
        switch (transport.role, method) {
        case (.responder, _):
            guard let pairingWindow else { throw SyncPairingError.expired }
            do {
                return try await respond(exchange, window: pairingWindow, me: me, anonymous: anonymous, local: local,
                                         delegate: delegate)
            } catch {
                // Every failed attempt counts toward the window's three-failure limit (a wrong challenge counts in admit).
                // A connection that closes before sending anything presented nothing and does not count: the higher
                // pin's code probe, or a second resolved endpoint of the same device (security round 1). The
                // handshake cap and the timeout bound those.
                let e = error as? SyncPairingError
                if exchange.received > 0, e == nil || e == .rejected || e == .incompatible { pairingWindow.recordFailure() }
                throw error
            }
        case (.initiator, .scannedQR(let payload)):
            return try await scan(exchange, payload: payload, me: me, delegate: delegate)
        case (.initiator, .code):
            return try await compare(exchange, me: me, anonymous: anonymous, local: local, delegate: delegate)
        case (.initiator, .showQR):
            throw SyncPairingError.incompatible
        }
    }

    // MARK: initiator

    private func scan(_ x: Exchange, payload: SyncPairingPayload, me: SyncPairMessage,
                      delegate: SyncPairingDelegate) async throws -> SyncPeer {
        guard payload.app == app, payload.v == 1 else { throw SyncPairingError.incompatible }
        if let expires = payload.expires, now() >= expires { throw SyncPairingError.expired }
        // TLS already verified the key against the pin it was given; refuse anything but the QR's own pin before the
        // challenge leaves this device.
        guard x.transport.peerPin == payload.pin else {
            x.transport.close()
            throw SyncTransportError.untrustedPeer
        }
        try await x.send(.hello(v: 1, app: app, method: .qr, challenge: payload.challenge))
        let peer = try await x.expectPeer()
        try await x.send(me)
        let approved = await delegate.approve(peerName: peer.name, platform: peer.platform)
        try await finish(x, approved: approved, failure: .rejected)
        return peer.trusted(pin: x.transport.peerPin, at: now())
    }

    private func compare(_ x: Exchange, me: SyncPairMessage, anonymous: SyncPairMessage, local: SyncLocalIdentity,
                         delegate: SyncPairingDelegate) async throws -> SyncPeer {
        try await x.send(.hello(v: 1, app: app, method: .code, challenge: nil))
        let peer = try await x.expectPeer()
        try await x.send(anonymous)
        let nonceA = random(32)
        try await x.send(.commit(commitment: SyncSAS.commitment(nonce: nonceA, initiatorPin: local.pin)))
        let nonceB = try await x.expect("PAIR_NONCE") { if case .nonce(let n) = $0 { SyncHex.decode(n) } else { nil } }
        x.recording = false
        try await x.send(.reveal(SyncHex.encode(nonceA)))
        let code = SyncSAS.code(app: app, initiatorPin: local.pin, responderPin: x.transport.peerPin, initiatorNonce: nonceA,
                                responderNonce: nonceB, transcriptHash: SyncSAS.transcriptHash(x.transcript))
        let confirmed = await delegate.confirm(code: code, peerName: peer.name)
        try await finish(x, approved: confirmed, failure: .codeMismatch)
        return try await introduce(x, me: me).trusted(pin: x.transport.peerPin, at: now())
    }

    /// The generic name a device shows before code pairing is confirmed. Kotlin twin: `SyncPairingSession.genericName`.
    public static func genericName(_ platform: SyncPlatform) -> String {
        switch platform {
        case .mac: "Mac"
        case .ipad: "iPad"
        case .iphone: "iPhone"
        case .android: "Android"
        case .other: "Dispositivo"
        }
    }

    /// After both confirmations (code method): each side sends its real PAIR_PEER, then reads the other's.
    private func introduce(_ x: Exchange, me: SyncPairMessage) async throws -> SyncPairedPeer {
        try await x.send(me)
        return try await x.expectPeer()
    }

    // MARK: responder

    private func respond(_ x: Exchange, window: SyncPairingWindow, me: SyncPairMessage, anonymous: SyncPairMessage,
                         local: SyncLocalIdentity, delegate: SyncPairingDelegate) async throws -> SyncPeer {
        let (v, helloApp, method, challenge) = try await x.expect("PAIR_HELLO") {
            if case let .hello(v, app, method, challenge) = $0 { (v, app, method, challenge) } else { nil }
        }
        guard v == 1, helloApp == app else { throw try await x.fail(.incompatible) }
        if let refusal = window.admit(method: method, challenge: challenge) { throw try await x.fail(refusal) }
        try await x.send(method == .code ? anonymous : me)
        var peer = try await x.expectPeer()
        switch method {
        case .qr:
            let approved = await delegate.approve(peerName: peer.name, platform: peer.platform)
            try await finish(x, approved: approved, failure: .rejected)
        case .code:
            let commitment = try await x.expect("PAIR_COMMIT") { if case .commit(let c) = $0 { c } else { nil } }
            let nonceB = random(32)
            try await x.send(.nonce(SyncHex.encode(nonceB)))
            x.recording = false
            let nonceA = try await x.expect("PAIR_REVEAL") { if case .reveal(let n) = $0 { SyncHex.decode(n) } else { nil } }
            guard SyncSAS.commitment(nonce: nonceA, initiatorPin: x.transport.peerPin) == commitment else {
                window.recordFailure()
                throw try await x.fail(.codeMismatch)
            }
            let code = SyncSAS.code(app: app, initiatorPin: x.transport.peerPin, responderPin: local.pin, initiatorNonce: nonceA,
                                    responderNonce: nonceB, transcriptHash: SyncSAS.transcriptHash(x.transcript))
            let confirmed = await delegate.confirm(code: code, peerName: peer.name)
            do {
                try await finish(x, approved: confirmed, failure: .codeMismatch)
            } catch SyncPairingError.codeMismatch {
                window.recordFailure()
                throw SyncPairingError.codeMismatch
            }
            peer = try await introduce(x, me: me)
        }
        window.complete()
        return peer.trusted(pin: x.transport.peerPin, at: now())
    }

    /// Both sides send their user's decision, then read the other's; pairing succeeds only if both approved.
    private func finish(_ x: Exchange, approved: Bool, failure: SyncPairingError) async throws {
        try await x.send(.confirm(accepted: approved))
        let other = try await x.expect("PAIR_CONFIRM", user: true) { if case .confirm(let a) = $0 { a } else { nil } }
        guard approved, other else {
            x.transport.close()
            throw failure
        }
    }
}

struct SyncPairedPeer {
    let installation: WireUUID
    let name: String
    let platform: SyncPlatform

    func trusted(pin: SHA256Hex, at date: Date) -> SyncPeer {
        SyncPeer(pin: pin, installation: installation, name: name, platform: platform, pairedAt: date)
    }
}

/// Sends and receives PAIR_* frames and records the transcript (every frame's wire bytes, in protocol order, until
/// `recording` is turned off before the reveal).
final class Exchange {
    let transport: SyncTransport
    var transcript: [Data] = []
    var recording = true
    /// Frames received so far, well formed or not.
    private(set) var received = 0

    let stepTimeout: TimeInterval

    init(_ transport: SyncTransport, stepTimeout: TimeInterval = SyncPairingSession.stepTimeout) {
        self.transport = transport
        self.stepTimeout = stepTimeout
    }

    /// One read bounded by `stepTimeout`: the watchdog closes the transport, which ends the pending read at once.
    private func bounded() async throws -> SyncFrame? {
        let fired = SyncPairingFlag()
        let transport = transport, timeout = stepTimeout
        let watchdog = Task {
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            fired.set()
            transport.close()
        }
        defer { watchdog.cancel() }
        let frame: SyncFrame?
        do { frame = try await transport.receive() } catch {
            if fired.value { throw SyncTransportError.timedOut }
            throw error
        }
        if fired.value { throw SyncTransportError.timedOut }
        return frame
    }

    func send(_ message: SyncPairMessage) async throws {
        let frame = SyncPairMessageCodec.frame(message)
        if recording { transcript.append(frame.encoded()) }
        try await transport.send(frame)
    }

    func receive(user: Bool = false) async throws -> SyncPairMessage {
        guard let frame = try await (user ? transport.receive() : bounded()) else {
            throw SyncPairingViolation(reason: "connection closed")
        }
        received += 1
        guard frame.kind == .json, let message = try? SyncPairMessageCodec.decode(frame.body) else {
            throw try await fail(violation: "malformed message")
        }
        if recording { transcript.append(frame.encoded()) }
        if case .error(let code) = message {
            transport.close()
            throw Self.error(code)
        }
        return message
    }

    func expect<T>(_ type: String, user: Bool = false, _ extract: (SyncPairMessage) -> T?) async throws -> T {
        let message = try await receive(user: user)
        guard let value = extract(message) else { throw try await fail(violation: "\(message.type) where \(type) was expected") }
        return value
    }

    func expectPeer() async throws -> SyncPairedPeer {
        try await expect("PAIR_PEER") {
            if case let .peer(installation, name, platform) = $0 {
                SyncPairedPeer(installation: installation, name: name, platform: platform)
            } else { nil }
        }
    }

    /// Reports `code` to the peer, closes and returns the local error to throw.
    func fail(_ code: SyncPairMessage.Code) async throws -> Error {
        try? await transport.send(SyncPairMessageCodec.frame(.error(code)))
        transport.close()
        return Self.error(code)
    }

    func fail(violation: String) async throws -> Error {
        try? await transport.send(SyncPairMessageCodec.frame(.error(.protocolViolation)))
        transport.close()
        return SyncPairingViolation(reason: violation)
    }

    static func error(_ code: SyncPairMessage.Code) -> Error {
        switch code {
        case .expired: SyncPairingError.expired
        case .rateLimited: SyncPairingError.rateLimited
        case .challengeMismatch: SyncPairingError.challengeMismatch
        case .codeMismatch: SyncPairingError.codeMismatch
        case .rejected: SyncPairingError.rejected
        case .incompatible: SyncPairingError.incompatible
        case .protocolViolation: SyncPairingViolation(reason: "peer reported a protocol violation")
        }
    }
}

/// Set once by the pairing watchdog.
final class SyncPairingFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func set() { lock.withLock { fired = true } }
    var value: Bool { lock.withLock { fired } }
}
