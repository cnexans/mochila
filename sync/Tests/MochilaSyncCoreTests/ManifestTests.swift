import Foundation
import XCTest
@testable import MochilaSyncCore

final class ManifestTests: XCTestCase {
    private func expected() throws -> (valid: [SyncJSONMember], invalid: [SyncJSONMember]) {
        let doc = try Corpus.json("manifests/expected.json")
        return (try XCTUnwrap(doc["valid"]?.membersValue), try XCTUnwrap(doc["invalid"]?.membersValue))
    }

    private func files(_ dir: String) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: Corpus.root.appendingPathComponent(dir).path)
            .filter { $0.hasSuffix(".json") })
    }

    func test_expectationsCoverEveryFixture() throws {
        let (valid, invalid) = try expected()
        XCTAssertEqual(Set(valid.map(\.key)), try files("manifests/valid"))
        XCTAssertEqual(Set(invalid.map(\.key)), try files("manifests/invalid"))
    }

    /// Valid manifests decode for their app, recompute requiredTypes, digest to the expected SHA-256 and re-encode to
    /// the identical canonical bytes.
    func test_validManifestsRoundTripByteForByte() throws {
        for entry in try expected().valid {
            let name = entry.key
            let body = try Corpus.data("manifests/valid/\(name)")
            let app = try XCTUnwrap(entry.value["app"]?.stringValue)
            let manifest: SyncManifest
            do {
                manifest = try SyncManifestCodec.decode(body, expecting: SyncProtocolID(app: app))
            } catch {
                XCTFail("\(name): \(error)")
                continue
            }
            let types = try XCTUnwrap(entry.value["requiredTypes"]?.arrayValue).compactMap(\.stringValue)
            XCTAssertEqual(manifest.requiredTypes, types, name)
            XCTAssertEqual(SHA256Hex.digest(of: body).string, entry.value["sha256"]?.stringValue, name)
            XCTAssertEqual(body.count, entry.value["bytes"]?.intValue, name)
            XCTAssertEqual(try SyncManifestCodec.encode(manifest), body, name)
            XCTAssertTrue(CanonicalJSON.isCanonical([UInt8](body)), name)
        }
    }

    func test_invalidManifestsAreRejectedWithCodeAndPath() throws {
        for entry in try expected().invalid {
            let name = entry.key
            let body = try Corpus.data("manifests/invalid/\(name)")
            let app = try XCTUnwrap(entry.value["app"]?.stringValue)
            XCTAssertThrowsError(try SyncManifestCodec.decode(body, expecting: SyncProtocolID(app: app)), name) { e in
                guard let error = e as? SyncManifestError else { return XCTFail("\(name): \(e)") }
                XCTAssertEqual(error.code.rawValue, entry.value["code"]?.stringValue, "\(name): \(error)")
                XCTAssertEqual(error.path, entry.value["path"]?.stringValue, "\(name): \(error)")
                XCTAssertNil(error.path.range(of: #"[^A-Za-z_.\[\]0-9]"#, options: .regularExpression), name)
            }
        }
    }

    /// The encoder refuses what the decoder rejects, so no invalid manifest is ever digested or sent.
    func test_encoderRefusesInvalidManifests() throws {
        let body = try Corpus.data("manifests/valid/libreta-delete.json")
        var manifest = try SyncManifestCodec.decode(body, expecting: nil)
        manifest.root = manifest.doc
        XCTAssertThrowsError(try SyncManifestCodec.encode(manifest)) { error in
            XCTAssertEqual(error as? SyncManifestError, SyncManifestError(.invalidValue, "manifest.root"))
        }
        manifest = try SyncManifestCodec.decode(body, expecting: nil)
        manifest.affected.reverse()
        XCTAssertThrowsError(try SyncManifestCodec.encode(manifest)) { error in
            XCTAssertEqual((error as? SyncManifestError)?.code, .unsorted)
        }
    }

    /// The JSON corpus is re-checked with the session triple only when one is given.
    func test_protocolComparisonIsOptional() throws {
        let body = try Corpus.data("manifests/invalid/app-other-than-session.json")
        XCTAssertEqual(try SyncManifestCodec.decode(body, expecting: nil).app, "lienzo")
        XCTAssertNoThrow(try SyncManifestCodec.decode(body, expecting: SyncProtocolID(app: "lienzo")))
    }

    func test_mimeRule() {
        for good in ["application/pdf", "image/png", "image/svg+xml", "application/vnd.ms-excel", "x/0"] {
            XCTAssertTrue(SyncWire.isMIME(good), good)
        }
        for bad in ["", "application", "application/", "/pdf", "Application/pdf", "application/pdf; charset=x",
                    "a/b/c", "application/.pdf", "image/pñg", String(repeating: "a", count: 64) + "/"
                        + String(repeating: "b", count: 63)] {
            XCTAssertFalse(SyncWire.isMIME(bad), bad)
        }
    }
}
