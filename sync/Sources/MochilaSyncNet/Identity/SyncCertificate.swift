import CryptoKit
import Foundation
import MochilaSyncCore

/// Self-signed X.509 v3 for a P-256 key, written by hand in DER (WIRE.md «Identity and TLS»). Peers trust only the SPKI
/// pin, so every other field is fixed and carries nothing personal: the TBS depends on the public key alone and the
/// same key gives the same bytes in Swift and Kotlin (conformance/certs). Twin: SyncCertificate in :net.
public enum SyncCertificate {
    /// Subject and issuer common name.
    public static let commonName = "mochila-sync"
    /// Validity: a fixed start and the RFC 5280 «no well-defined expiration» end. Pins, not dates, are checked.
    public static let notBefore = "260101000000Z"
    public static let notAfter = "99991231235959Z"

    /// DER SubjectPublicKeyInfo for an uncompressed P-256 point (0x04 ‖ X ‖ Y).
    public static func spki(x963 point: Data) -> Data {
        Data(SyncDER.sequence([SyncDER.sequence([SyncDER.ecPublicKey, SyncDER.prime256v1]), SyncDER.bitString(point)]))
    }

    public static func spki(publicKey: P256.Signing.PublicKey) -> Data { spki(x963: publicKey.x963Representation) }

    /// The pin: SHA-256 of the DER SubjectPublicKeyInfo.
    public static func pin(publicKey: P256.Signing.PublicKey) -> SHA256Hex { SHA256Hex.digest(of: spki(publicKey: publicKey)) }

    /// Serial: the first 16 bytes of SHA-256(SPKI) with the top bits forced to 01, so it is positive and minimal.
    static func serial(spki: Data) -> [UInt8] {
        var bytes = Array(SHA256.hash(data: spki).prefix(16))
        bytes[0] = (bytes[0] & 0x3F) | 0x40
        return bytes
    }

    public static func tbs(publicKey: P256.Signing.PublicKey) -> Data {
        let spkiBytes = spki(publicKey: publicKey)
        let name = SyncDER.sequence([SyncDER.set([SyncDER.sequence([SyncDER.commonName, SyncDER.utf8String(commonName)])])])
        return Data(SyncDER.sequence([
            SyncDER.explicit(0, SyncDER.unsignedInteger([2])),
            SyncDER.unsignedInteger(serial(spki: spkiBytes)),
            SyncDER.sequence([SyncDER.ecdsaWithSHA256]),
            name,
            SyncDER.sequence([SyncDER.utcTime(notBefore), SyncDER.generalizedTime(notAfter)]),
            name,
            Array(spkiBytes),
        ]))
    }

    /// Certificate ::= SEQUENCE { tbs, ecdsa-with-SHA256, BIT STRING signature }
    public static func assemble(tbs: Data, signatureDER: Data) -> Data {
        Data(SyncDER.sequence([Array(tbs), SyncDER.sequence([SyncDER.ecdsaWithSHA256]), SyncDER.bitString(signatureDER)]))
    }

    public static func selfSigned(privateKey: P256.Signing.PrivateKey) throws -> SyncLocalIdentity {
        let tbs = tbs(publicKey: privateKey.publicKey)
        let signature = try privateKey.signature(for: tbs)
        return SyncLocalIdentity(privateKey: privateKey,
                                 certificateDER: assemble(tbs: tbs, signatureDER: signature.derRepresentation),
                                 pin: pin(publicKey: privateKey.publicKey))
    }

    /// The pin of a certificate presented in TLS (its key, never its other fields). Nil for a non-P-256 key.
    public static func pin(of certificate: SecCertificate) -> SHA256Hex? {
        guard let key = SecCertificateCopyKey(certificate),
              let attributes = SecKeyCopyAttributes(key) as? [CFString: Any],
              attributes[kSecAttrKeyType] as? String == (kSecAttrKeyTypeECSECPrimeRandom as String),
              attributes[kSecAttrKeySizeInBits] as? Int == 256,
              let point = SecKeyCopyExternalRepresentation(key, nil) as Data?, point.count == 65, point.first == 4
        else { return nil }
        return SHA256Hex.digest(of: spki(x963: point))
    }
}

/// Key storage for the per-app identity: 32-byte P-256 scalar ‖ 65-byte uncompressed public point (97 bytes, the same
/// layout in Kotlin). The apps keep it in the Keychain (T7/T8); the CLI and tests use these implementations.
public protocol SyncKeyStorage: AnyObject {
    func load(app: String) throws -> Data?
    func store(_ material: Data, app: String) throws
    func delete(app: String) throws
}

public enum SyncKeyStorageError: Error, Equatable {
    case corrupt
}

public final class SyncMemoryKeyStorage: SyncKeyStorage, @unchecked Sendable {
    private var items: [String: Data] = [:]
    private let lock = NSLock()

    public init() {}

    public func load(app: String) throws -> Data? { lock.withLock { items[app] } }
    public func store(_ material: Data, app: String) throws { lock.withLock { items[app] = material } }
    public func delete(app: String) throws { _ = lock.withLock { items.removeValue(forKey: app) } }
}

/// `<directory>/<app>.p256` as lowercase hex, mode 0600. For the CLI, the interop peer and tests only: the apps use
/// platform secure storage.
public final class SyncFileKeyStorage: SyncKeyStorage {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private func url(_ app: String) -> URL { directory.appendingPathComponent("\(app).p256") }

    public func load(app: String) throws -> Data? {
        guard let text = try? String(contentsOf: url(app), encoding: .utf8) else { return nil }
        guard let data = SyncHex.decode(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw SyncKeyStorageError.corrupt
        }
        return data
    }

    public func store(_ material: Data, app: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = url(app).path
        FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        try Data((SyncHex.encode(material) + "\n").utf8).write(to: url(app))
    }

    public func delete(app: String) throws {
        if FileManager.default.fileExists(atPath: url(app).path) { try FileManager.default.removeItem(at: url(app)) }
    }
}

/// Loads or creates the identity through a `SyncKeyStorage`.
public final class SyncKeyStorageIdentityProvider: SyncIdentityProvider {
    public let storage: SyncKeyStorage

    public init(storage: SyncKeyStorage) {
        self.storage = storage
    }

    public static func material(_ key: P256.Signing.PrivateKey) -> Data { key.rawRepresentation + key.publicKey.x963Representation }

    public static func key(material: Data) throws -> P256.Signing.PrivateKey {
        guard material.count == 97,
              let key = try? P256.Signing.PrivateKey(rawRepresentation: material.prefix(32)),
              key.publicKey.x963Representation == material.suffix(65)
        else { throw SyncKeyStorageError.corrupt }
        return key
    }

    public func loadOrCreate(app: String) throws -> SyncLocalIdentity {
        if let material = try storage.load(app: app) {
            return try SyncCertificate.selfSigned(privateKey: Self.key(material: material))
        }
        let key = P256.Signing.PrivateKey()
        try storage.store(Self.material(key), app: app)
        return try SyncCertificate.selfSigned(privateKey: key)
    }

    public func reset(app: String) throws { try storage.delete(app: app) }
}

enum SyncHex {
    static func encode(_ data: some Collection<UInt8>) -> String {
        let digits = Array("0123456789abcdef")
        var s = ""
        s.reserveCapacity(data.count * 2)
        for b in data {
            s.append(digits[Int(b >> 4)])
            s.append(digits[Int(b & 0xF)])
        }
        return s
    }

    static func decode(_ s: String) -> Data? {
        let chars = Array(s.utf8)
        guard chars.count % 2 == 0 else { return nil }
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: c - 0x30
            case 0x61...0x66: c - 0x61 + 10
            default: nil
            }
        }
        var out = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }
}
