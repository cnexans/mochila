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
    /// Further addresses of the same listener (other interfaces), tried in order after `endpoint`.
    public var alternateEndpoints: [SyncEndpoint]
    /// When the pairing window closes, to whole seconds. Required in the URI; a scanner refuses an expired code.
    public var expires: Date?

    public init(v: Int = 1, app: String, endpoint: SyncEndpoint, pin: SHA256Hex, challenge: String,
                alternateEndpoints: [SyncEndpoint] = [], expires: Date? = nil) {
        self.v = v
        self.app = app
        self.endpoint = endpoint
        self.pin = pin
        self.challenge = challenge
        self.alternateEndpoints = alternateEndpoints
        self.expires = expires
    }
}

public enum SyncPairingPayloadError: Error, Equatable, Sendable {
    case malformed(String)
    case wrongApp
    case unsupportedVersion
}

/// The QR text (WIRE.md «Pairing», conformance/pairing):
/// `mochila-sync:1?app=<app>&ep=<host:port>[,<host:port>…]&fp=<pin hex>&ch=<challenge base64url>&exp=<unix seconds>`.
/// One canonical form: these five parameters in this order, no percent-encoding, at most four endpoints.
public enum SyncPairingURI {
    public static let scheme = "mochila-sync"
    public static let maxEndpoints = 4

    public static func encode(_ payload: SyncPairingPayload) throws -> String {
        guard payload.v == 1 else { throw SyncPairingPayloadError.unsupportedVersion }
        guard SyncWire.isAppID(payload.app) else { throw SyncPairingPayloadError.malformed("app") }
        let endpoints = [payload.endpoint] + payload.alternateEndpoints
        guard endpoints.count <= maxEndpoints, endpoints.allSatisfy(isValid) else { throw SyncPairingPayloadError.malformed("ep") }
        guard let challenge = base64URL(hex: payload.challenge) else { throw SyncPairingPayloadError.malformed("ch") }
        guard let expires = payload.expires, expires.timeIntervalSince1970 >= 0 else { throw SyncPairingPayloadError.malformed("exp") }
        let ep = endpoints.map { "\($0.host.contains(":") ? "[\($0.host)]" : $0.host):\($0.port)" }.joined(separator: ",")
        return "\(scheme):1?app=\(payload.app)&ep=\(ep)&fp=\(payload.pin.string)&ch=\(challenge)&exp=\(Int(expires.timeIntervalSince1970))"
    }

    public static func decode(_ text: String, app: String) throws -> SyncPairingPayload {
        guard text.hasPrefix("\(scheme):"), let question = text.firstIndex(of: "?") else {
            throw SyncPairingPayloadError.malformed("scheme")
        }
        let version = text[text.index(text.startIndex, offsetBy: scheme.count + 1)..<question]
        guard isDecimal(version) else { throw SyncPairingPayloadError.malformed("version") }
        guard version == "1" else { throw SyncPairingPayloadError.unsupportedVersion }
        let pairs = text[text.index(after: question)...].split(separator: "&", omittingEmptySubsequences: false)
        let names = ["app", "ep", "fp", "ch", "exp"]
        guard pairs.count == names.count else { throw SyncPairingPayloadError.malformed("parameters") }
        var values: [String] = []
        for (pair, name) in zip(pairs, names) {
            guard pair.hasPrefix("\(name)=") else { throw SyncPairingPayloadError.malformed(name) }
            values.append(String(pair.dropFirst(name.count + 1)))
        }
        guard SyncWire.isAppID(values[0]) else { throw SyncPairingPayloadError.malformed("app") }
        guard values[0] == app else { throw SyncPairingPayloadError.wrongApp }
        let endpoints = try values[1].split(separator: ",", omittingEmptySubsequences: false).map(endpoint)
        guard !endpoints.isEmpty, endpoints.count <= maxEndpoints else { throw SyncPairingPayloadError.malformed("ep") }
        guard let pin = SHA256Hex(values[2]) else { throw SyncPairingPayloadError.malformed("fp") }
        guard let challenge = hex(base64URL: values[3]) else { throw SyncPairingPayloadError.malformed("ch") }
        guard isDecimal(values[4][...]), values[4].count <= 15, let seconds = Int(values[4]) else {
            throw SyncPairingPayloadError.malformed("exp")
        }
        return SyncPairingPayload(app: values[0], endpoint: endpoints[0], pin: pin, challenge: challenge,
                                  alternateEndpoints: Array(endpoints.dropFirst()),
                                  expires: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    private static func isDecimal(_ s: Substring) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber } && (s == "0" || s.first != "0")
    }

    private static func isValid(_ endpoint: SyncEndpoint) -> Bool {
        endpoint.port > 0 && isHost(endpoint.host) && isLocal(endpoint.host)
    }

    /// RFC «Connection lifecycle» 3: the QR carries a local endpoint, so scanning never connects to the internet.
    /// Private and loopback IPv4 (10/8, 172.16/12, 192.168/16, 169.254/16, 127/8), link-local, unique-local and
    /// loopback IPv6 (fe80::/10, fc00::/7, ::1), and mDNS names ending in `.local`. The harness's 10.0.2.2 and
    /// 127.0.0.1 are private and loopback.
    public static func isLocal(_ host: String) -> Bool {
        if host.contains(":") {
            if host == "::1" { return true }
            guard let first = host.split(separator: ":", omittingEmptySubsequences: false).first, !first.isEmpty,
                  first.count <= 4, let v = UInt16(first, radix: 16) else { return false }
            return v & 0xFFC0 == 0xFE80 || v & 0xFE00 == 0xFC00
        }
        if host.hasSuffix(".local") { return host.count > ".local".count }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var o: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 3, p.allSatisfy({ $0.isASCII && $0.isNumber }), p == "0" || p.first != "0",
                  let n = Int(p), n <= 255 else { return false }
            o.append(n)
        }
        return o[0] == 10 || o[0] == 127 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168)
            || (o[0] == 169 && o[1] == 254)
    }

    /// A lowercase DNS name or IPv4 address, or an IPv6 address (written in brackets in the URI). No zone index.
    private static func isHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        if host.contains(":") { return host.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) || $0 == 0x3A || $0 == 0x2E } }
        return host.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2E || $0 == 0x2D }
            && host.first != "." && host.first != "-" && host.last != "."
    }

    private static func endpoint(_ text: Substring) throws -> SyncEndpoint {
        let host: Substring
        let port: Substring
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]"), text[text.index(after: close)...].hasPrefix(":") else {
                throw SyncPairingPayloadError.malformed("ep")
            }
            host = text[text.index(after: text.startIndex)..<close]
            port = text[text.index(close, offsetBy: 2)...]
            guard host.contains(":") else { throw SyncPairingPayloadError.malformed("ep") }
        } else {
            guard let colon = text.lastIndex(of: ":") else { throw SyncPairingPayloadError.malformed("ep") }
            host = text[..<colon]
            port = text[text.index(after: colon)...]
            guard !host.contains(":") else { throw SyncPairingPayloadError.malformed("ep") }
        }
        guard isDecimal(port), port.count <= 5, let number = UInt16(port), number > 0, isHost(String(host)), isLocal(String(host)) else {
            throw SyncPairingPayloadError.malformed("ep")
        }
        return SyncEndpoint(host: String(host), port: number)
    }

    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    /// 64 lowercase hex digits → 43 base64url characters without padding.
    static func base64URL(hex: String) -> String? {
        guard SyncWire.isSHA256(hex) else { return nil }
        let bytes = stride(from: 0, to: 64, by: 2).map { i -> UInt8 in
            let a = hex.utf8.index(hex.utf8.startIndex, offsetBy: i)
            return UInt8(String(hex.utf8[a..<hex.utf8.index(a, offsetBy: 2)])!, radix: 16)!
        }
        var out: [UInt8] = []
        var i = 0
        while i < bytes.count {
            let chunk = Array(bytes[i..<min(i + 3, bytes.count)])
            let n = chunk.enumerated().reduce(0) { $0 | Int($1.element) << (16 - 8 * $1.offset) }
            for k in 0..<(chunk.count + 1) { out.append(alphabet[(n >> (18 - 6 * k)) & 0x3F]) }
            i += 3
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The inverse; only the canonical 43-character form of 32 bytes is accepted.
    static func hex(base64URL text: String) -> String? {
        let chars = Array(text.utf8)
        guard chars.count == 43 else { return nil }
        var bits = 0
        var count = 0
        var bytes: [UInt8] = []
        for c in chars {
            guard let value = alphabet.firstIndex(of: c) else { return nil }
            bits = bits << 6 | value
            count += 6
            if count >= 8 {
                count -= 8
                bytes.append(UInt8((bits >> count) & 0xFF))
            }
        }
        guard bytes.count == 32, bits & ((1 << count) - 1) == 0 else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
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
