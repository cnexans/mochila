import Foundation
import XCTest
@testable import MochilaSyncCore

final class CanonicalTests: XCTestCase {
    private func section(_ name: String) throws -> [SyncJSON] {
        try XCTUnwrap(Corpus.json("canonical/vectors.json")[name]?.arrayValue, name)
    }

    /// Every vector canonicalizes to the exact expected bytes and SHA-256, is a fixed point and is recognized.
    func test_vectorsGiveExactBytesAndDigest() throws {
        let vectors = try section("vectors")
        XCTAssertFalse(vectors.isEmpty)
        for vector in vectors {
            let name = try XCTUnwrap(vector["name"]?.stringValue)
            let input = Array(try XCTUnwrap(vector["input"]?.stringValue).utf8)
            let expected = Data(try XCTUnwrap(vector["canonical"]?.stringValue).utf8)
            let canonical = try CanonicalJSON.canonicalize(input)
            XCTAssertEqual(hexString(canonical), hexString(expected), name)
            XCTAssertEqual(SHA256Hex.digest(of: canonical).string, vector["sha256"]?.stringValue, name)
            XCTAssertEqual(SHA256Hex.digest(of: expected).string, vector["sha256"]?.stringValue, name)
            XCTAssertEqual(try CanonicalJSON.canonicalize([UInt8](canonical)), canonical, name)
            XCTAssertTrue(CanonicalJSON.isCanonical([UInt8](expected)), name)
            XCTAssertEqual(CanonicalJSON.isCanonical(input), input.elementsEqual(expected), name)
        }
    }

    func test_inputsWithoutCanonicalFormAreRejected() throws {
        for vector in try section("rejected") {
            let name = try XCTUnwrap(vector["name"]?.stringValue)
            let input = Array(try XCTUnwrap(vector["input"]?.stringValue).utf8)
            XCTAssertThrowsError(try CanonicalJSON.canonicalize(input), name) { error in
                XCTAssertEqual((error as? StrictJSONError)?.code.rawValue, vector["code"]?.stringValue, name)
            }
            XCTAssertFalse(CanonicalJSON.isCanonical(input), name)
        }
    }

    func test_nonCanonicalSpellingsAreRecognized() throws {
        for vector in try section("notCanonical") {
            let name = try XCTUnwrap(vector["name"]?.stringValue)
            let input = Array(try XCTUnwrap(vector["input"]?.stringValue).utf8)
            XCTAssertNoThrow(try CanonicalJSON.canonicalize(input), name)
            XCTAssertFalse(CanonicalJSON.isCanonical(input), name)
        }
    }

    /// Built values with byte-identical keys have no canonical form; NFC and NFD spellings are different keys.
    func test_duplicateKeysInBuiltValues() throws {
        let dup = SyncJSON.object([SyncJSONMember("k", .int(1)), SyncJSONMember("a", .null), SyncJSONMember("k", .int(2))])
        XCTAssertThrowsError(try CanonicalJSON.encode(.array([dup]))) { error in
            XCTAssertEqual(error as? CanonicalJSONError, CanonicalJSONError(code: .duplicateKey, path: "$[0][2]"))
        }
        let nfc = "\u{00E9}", nfd = "e\u{0301}"
        XCTAssertEqual(nfc, nfd, "Swift compares canonically equivalent strings as equal")
        let both = SyncJSON.object([SyncJSONMember(nfc, .int(1)), SyncJSONMember(nfd, .int(2))])
        XCTAssertEqual(hexString(try CanonicalJSON.encode(both)), hexString(Array("{\"e\u{0301}\":2,\"\u{00E9}\":1}".utf8)))
    }

    func test_digestOfKnownBytes() {
        XCTAssertEqual(SHA256Hex.digest(of: Data()).string,
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256Hex.digest(of: Array("abc".utf8)).string,
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
