import Foundation
import XCTest
@testable import MochilaSyncCore

final class StrictJSONTests: XCTestCase {
    /// conformance/json/strict.json: every case parses or fails with the listed code; valid ones re-encode exactly.
    func test_sharedCorpus() throws {
        let cases = try XCTUnwrap(Corpus.json("json/strict.json")["cases"]?.arrayValue)
        XCTAssertGreaterThan(cases.count, 40)
        for item in cases {
            let name = try XCTUnwrap(item["name"]?.stringValue)
            let input: [UInt8]
            if let text = item["text"]?.stringValue {
                input = Array(text.utf8)
            } else {
                input = hexBytes(try XCTUnwrap(item["hex"]?.stringValue, name))
            }
            if let expected = item["error"]?.stringValue {
                XCTAssertThrowsError(try StrictJSON.parse(input), name) { error in
                    XCTAssertEqual((error as? StrictJSONError)?.code.rawValue, expected, name)
                }
            } else {
                let encoded = try XCTUnwrap(item["encoded"]?.stringValue, name)
                let value = try StrictJSON.parse(input)
                XCTAssertEqual([UInt8](SyncJSONWriter.encode(value)), Array(encoded.utf8), name)
                XCTAssertEqual(try StrictJSON.parse(Array(encoded.utf8)), value, name)
            }
        }
    }

    func test_valuesAndOrder() throws {
        let value = try StrictJSON.parse(Array(#"{"z":"\u00e9","a":[1,-2,null,true]}"#.utf8))
        XCTAssertEqual(value, .object([
            SyncJSONMember("z", .string("é")),
            SyncJSONMember("a", .array([.int(1), .int(-2), .null, .bool(true)])),
        ]))
    }

    /// Keys are compared by code points, not by Swift's canonical String equivalence.
    func test_canonicallyEquivalentKeysAreDistinct() throws {
        let value = try StrictJSON.parse(Array("{\"\u{e9}\":1,\"e\u{301}\":2}".utf8))
        XCTAssertEqual(value.membersValue?.count, 2)
    }

    func test_errorOffsets() {
        XCTAssertThrowsError(try StrictJSON.parse(Array(#"{"a":1,"a":2}"#.utf8))) { error in
            XCTAssertEqual(error as? StrictJSONError, StrictJSONError(code: .duplicateKey, offset: 7))
        }
        XCTAssertThrowsError(try StrictJSON.parse([0x22, 0x61, 0xFF, 0x22])) { error in
            XCTAssertEqual(error as? StrictJSONError, StrictJSONError(code: .invalidUTF8, offset: 2))
        }
    }
}
