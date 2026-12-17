import CryptoKit
import Foundation
import MochilaSyncCore

/// The listener's explicit pairing window (RFC «Connection lifecycle» 1 and 3, WIRE.md «Pairing»). Unknown keys get
/// through TLS only while it is open. It closes after two minutes, after a successful pairing, after three failures
/// (rate limit) or when the user cancels. The QR challenge is single-use: the first PAIR_HELLO that presents it
/// spends it, whatever happens next. Twin: SyncPairingWindow in :net.
public final class SyncPairingWindow: @unchecked Sendable {
    public static let duration: TimeInterval = 120
    public static let maxFailures = 3
    /// HELLO feature advertised by builds that offer code (SAS) pairing. The RFC gates code pairing on a reviewed
    /// protocol; REVIEW.md records the review as pending, so hosts advertise it only when they enable it.
    public static let codeFeature = "pair.sas.v1"

    public enum Closure: Equatable, Sendable {
        case expired, rateLimited, paired, cancelled
    }

    public let app: String
    /// 32 random bytes as 64 lowercase hex digits.
    public let challenge: String
    public let opened: Date
    /// Whether this window also admits code (SAS) pairing; QR is always admitted.
    public let allowsCode: Bool
    public var expires: Date { opened.addingTimeInterval(Self.duration) }
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var challengeSpent = false
    private var failures = 0
    private var closure: Closure?

    public init(app: String, challenge: String? = nil, allowsCode: Bool = true,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.app = app
        self.allowsCode = allowsCode
        self.challenge = challenge ?? SyncPairingRandom.hex32()
        self.now = now
        self.opened = now()
    }

    /// Why the window no longer admits anyone, or nil while it is open.
    public var closed: Closure? {
        lock.withLock { currentClosure() }
    }

    private func currentClosure() -> Closure? {
        if let closure { return closure }
        if failures >= Self.maxFailures { return .rateLimited }
        if now() >= expires { return .expired }
        return nil
    }

    public var isOpen: Bool { closed == nil }

    /// Listener policy: trusted pins always; any other key only while the window is open.
    public static func admits(pin: SHA256Hex, trusted: (SHA256Hex) -> Bool, window: SyncPairingWindow?) -> Bool {
        trusted(pin) || window?.isOpen == true
    }

    /// Checks a PAIR_HELLO. Spends the challenge on a QR attempt; a wrong or spent challenge is a failure.
    func admit(method: SyncPairMessage.Method, challenge: String?) -> SyncPairMessage.Code? {
        lock.withLock {
            switch currentClosure() {
            case .rateLimited: return .rateLimited
            case .some: return .expired
            case nil: break
            }
            guard method == .qr else { return allowsCode ? nil : .incompatible }
            guard !challengeSpent, let challenge, constantTimeEqual(challenge, self.challenge) else {
                failures += 1
                return .challengeMismatch
            }
            challengeSpent = true
            return nil
        }
    }

    /// True once a PAIR_HELLO presented the QR challenge: the QR on screen can no longer pair anyone.
    public var isChallengeSpent: Bool { lock.withLock { challengeSpent } }

    /// A failed attempt after admission: commitment mismatch, codes that differ, a rejection or a protocol error.
    public func recordFailure() { lock.withLock { failures += 1 } }

    public func complete() { lock.withLock { if closure == nil { closure = .paired } } }

    public func cancel() { lock.withLock { if closure == nil { closure = .cancelled } } }

    private func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let (x, y) = (Array(a.utf8), Array(b.utf8))
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

public enum SyncPairingRandom {
    public static func bytes(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "no system randomness")
        return data
    }

    public static func hex32() -> String { SyncHex.encode(bytes(32)) }
}

/// Short authentication string (WIRE.md «Pairing», code comparison). Commit-reveal numeric comparison, as in SAS-MCA
/// and Bluetooth numeric comparison: the initiator commits to its nonce before seeing the responder's, so an active
/// relay cannot steer both codes to agree except by a 1-in-10^6 guess per attempt.
public enum SyncSAS {
    public static let label = Data("mochila-sas-v1".utf8)
    public static let commitLabel = Data("mochila-sas-commit-v1".utf8)

    /// SHA-256("mochila-sas-commit-v1" ‖ nA ‖ fpI)
    public static func commitment(nonce: Data, initiatorPin: SHA256Hex) -> SHA256Hex {
        SHA256Hex.digest(of: commitLabel + nonce + raw(initiatorPin))
    }

    /// SHA-256 over the transcript: each frame as sent on the wire (length, kind, body), in protocol order.
    public static func transcriptHash(_ frames: [Data]) -> Data {
        var hash = SHA256()
        frames.forEach { hash.update(data: $0) }
        return Data(hash.finalize())
    }

    /// SHA-256("mochila-sas-v1" ‖ len(app) ‖ app ‖ fpI ‖ fpR ‖ nA ‖ nB ‖ transcript hash); the first four bytes as a
    /// big-endian integer modulo 10^6, as six digits.
    public static func code(app: String, initiatorPin: SHA256Hex, responderPin: SHA256Hex, initiatorNonce: Data,
                            responderNonce: Data, transcriptHash: Data) -> SyncSASCode {
        var input = label
        input.append(UInt8(app.utf8.count))
        input.append(contentsOf: app.utf8)
        input += raw(initiatorPin) + raw(responderPin) + initiatorNonce + responderNonce + transcriptHash
        let digest = Array(SHA256.hash(data: input))
        let n = UInt32(digest[0]) << 24 | UInt32(digest[1]) << 16 | UInt32(digest[2]) << 8 | UInt32(digest[3])
        return SyncSASCode(String(format: "%06u", n % 1_000_000))!
    }

    static func raw(_ pin: SHA256Hex) -> Data { SyncHex.decode(pin.string)! }
}
