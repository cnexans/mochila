import CryptoKit
import Foundation

/// This installation's per-app key (RFC «Connection lifecycle» 2 and 4). P-256 on every platform: Apple has no Ed25519
/// SecKey. The certificate is a self-signed X.509 built by the shared DER encoder (owner: T3); peers trust the SPKI
/// pin, never the certificate fields.
public struct SyncLocalIdentity: Sendable {
    public var privateKey: P256.Signing.PrivateKey
    /// DER self-signed certificate presented in TLS.
    public var certificateDER: Data
    /// SHA-256 of the DER SubjectPublicKeyInfo.
    public var pin: SHA256Hex

    public init(privateKey: P256.Signing.PrivateKey, certificateDER: Data, pin: SHA256Hex) {
        self.privateKey = privateKey
        self.certificateDER = certificateDER
        self.pin = pin
    }
}

/// Loads or creates the per-app identity in platform secure storage (Keychain in the apps, a file in the CLI and the
/// test peer; owner of the app implementations: T7/T8). `reset` is for «Olvidar todos los dispositivos» only.
public protocol SyncIdentityProvider: AnyObject {
    func loadOrCreate(app: String) throws -> SyncLocalIdentity
    func reset(app: String) throws
}

/// What a QR code conveys (RFC «Connection lifecycle» 3): a local endpoint, the listener's key pin and a random
/// single-use challenge. The URI form and its corpus live in conformance/pairing (owner: T3).
public struct SyncPairingPayload: Equatable, Sendable {
    public var v: Int
    public var app: String
    public var endpoint: SyncEndpoint
    public var pin: SHA256Hex
    /// 32 random bytes as 64 lowercase hex digits. Returned over TLS only after the pin checks out.
    public var challenge: String

    public init(v: Int = 1, app: String, endpoint: SyncEndpoint, pin: SHA256Hex, challenge: String) {
        self.v = v
        self.app = app
        self.endpoint = endpoint
        self.pin = pin
        self.challenge = challenge
    }
}

public enum SyncPairingPayloadError: Error, Equatable, Sendable {
    case malformed(String)
    case wrongApp
    case unsupportedVersion
}

/// The QR text encoding. Compile-only stub until T3 freezes the URI in WIRE.md and conformance/pairing.
public enum SyncPairingURI {
    public static func encode(_ payload: SyncPairingPayload) throws -> String {
        throw SyncNotImplemented("SyncPairingURI.encode (T3)")
    }

    public static func decode(_ text: String, app: String) throws -> SyncPairingPayload {
        throw SyncNotImplemented("SyncPairingURI.decode (T3)")
    }
}

/// How the two devices verify each other.
public enum SyncPairingMethod: Equatable, Sendable {
    /// This device shows the QR and listens.
    case showQR
    /// This device scanned (or, in the simulator harness, was handed) the other device's QR.
    case scannedQR(SyncPairingPayload)
    /// Short authentication string: commit-reveal numeric comparison bound to both pins and the transcript.
    case code
}

/// A six-digit code both screens display; the user confirms they match.
public struct SyncSASCode: Equatable, Sendable, CustomStringConvertible {
    public let digits: String

    public init?(_ digits: String) {
        guard digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self.digits = digits
    }

    /// "123 456"
    public var description: String { "\(digits.prefix(3)) \(digits.suffix(3))" }
}

/// Callbacks a pairing run needs from the UI. Both screens must approve (RFC).
public protocol SyncPairingDelegate: AnyObject, Sendable {
    /// Show the code; return true only after the user confirms it matches the other screen.
    func confirm(code: SyncSASCode, peerName: String) async -> Bool
    /// Final approval of the newly authenticated device.
    func approve(peerName: String, platform: SyncPlatform) async -> Bool
}

public enum SyncPairingError: Error, Equatable, Sendable {
    case expired
    case codeMismatch
    case rejected
    case challengeMismatch
    case rateLimited
    case incompatible
}

/// Runs PAIR_* over an already connected transport (owner: T3). Exchanges only pairing data; on success the caller
/// stores the returned peer in its `SyncTrustStore`. The window is two minutes (RFC «Connection lifecycle» 1).
public protocol SyncPairing: AnyObject {
    static var window: TimeInterval { get }
    func pair(over transport: SyncTransport, method: SyncPairingMethod, local: SyncLocalIdentity, deviceName: String,
              platform: SyncPlatform, delegate: SyncPairingDelegate) async throws -> SyncPeer
}
