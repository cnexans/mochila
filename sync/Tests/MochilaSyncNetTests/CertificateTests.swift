import CryptoKit
import MochilaSyncCore
@testable import MochilaSyncNet
import XCTest

final class CertificateTests: XCTestCase {
    func testVectorsRebuildByteForByte() throws {
        let vectors = try Corpus.json("certs/vectors.json")["vectors"]!.array
        XCTAssertFalse(vectors.isEmpty)
        for v in vectors {
            let key = try P256.Signing.PrivateKey(rawRepresentation: hex(v["privateKey"]!.string!))
            XCTAssertEqual(hexString(key.publicKey.x963Representation), v["publicKey"]!.string)
            XCTAssertEqual(hexString(SyncCertificate.spki(publicKey: key.publicKey)), v["spki"]!.string)
            // CryptoKit's own SPKI encoding agrees with the hand-written one.
            XCTAssertEqual(key.publicKey.derRepresentation, SyncCertificate.spki(publicKey: key.publicKey))
            XCTAssertEqual(SyncCertificate.pin(publicKey: key.publicKey).string, v["pin"]!.string)
            XCTAssertEqual(hexString(SyncCertificate.serial(spki: SyncCertificate.spki(publicKey: key.publicKey))),
                           v["serial"]!.string)
            let tbs = SyncCertificate.tbs(publicKey: key.publicKey)
            XCTAssertEqual(hexString(tbs), v["tbs"]!.string)
            let signature = hex(v["signature"]!.string!)
            XCTAssertTrue(key.publicKey.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: signature), for: tbs))
            XCTAssertEqual(hexString(SyncCertificate.assemble(tbs: tbs, signatureDER: signature)), v["certificate"]!.string)

            // A fresh self-signed identity has the same TBS and pin, a valid signature, and Security parses it.
            let identity = try SyncCertificate.selfSigned(privateKey: key)
            XCTAssertEqual(identity.pin.string, v["pin"]!.string)
            XCTAssertTrue(identity.certificateDER.starts(with: hex("3082")))
            let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, identity.certificateDER as CFData))
            XCTAssertEqual(SyncCertificate.pin(of: certificate)?.string, v["pin"]!.string)
        }
    }

    func testKeyStorageRoundTripsAndFileIsPrivate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mochila-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        for storage in [SyncMemoryKeyStorage(), SyncFileKeyStorage(directory: dir)] as [SyncKeyStorage] {
            let provider = SyncKeyStorageIdentityProvider(storage: storage)
            let first = try provider.loadOrCreate(app: "libreta")
            XCTAssertEqual(try provider.loadOrCreate(app: "libreta").pin, first.pin)
            XCTAssertNotEqual(try provider.loadOrCreate(app: "lienzo").pin, first.pin, "keys are per app")
            try provider.reset(app: "libreta")
            XCTAssertNotEqual(try provider.loadOrCreate(app: "libreta").pin, first.pin)
        }
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("libreta.p256").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        try Data("zz\n".utf8).write(to: dir.appendingPathComponent("bad.p256"))
        XCTAssertThrowsError(try SyncKeyStorageIdentityProvider(storage: SyncFileKeyStorage(directory: dir)).loadOrCreate(app: "bad"))
    }

    func testKeyMaterialMustMatchItsPublicPoint() throws {
        let a = SyncKeyStorageIdentityProvider.material(P256.Signing.PrivateKey())
        let b = SyncKeyStorageIdentityProvider.material(P256.Signing.PrivateKey())
        XCTAssertThrowsError(try SyncKeyStorageIdentityProvider.key(material: a.prefix(32) + b.suffix(65)))
        XCTAssertNoThrow(try SyncKeyStorageIdentityProvider.key(material: a))
    }
}
