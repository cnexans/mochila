import XCTest
@testable import LienzoCore

final class JSONTests: LienzoTestCase {
    func testJSONValueRoundTrip() throws {
        let v = try LienzoJSON.decoder.decode(JSONValue.self, from: Data(#"{"x":0,"y":1.5,"b":true,"s":"t","a":[null,2]}"#.utf8))
        XCTAssertEqual(v["x"], .number(0))
        XCTAssertEqual(v["b"], .bool(true))
        XCTAssertEqual(v["y"]?.doubleValue, 1.5)
        XCTAssertEqual(v["a"]?.arrayValue?.first, .null)
        XCTAssertEqual(v.description, #"{"a":[null,2],"b":true,"s":"t","x":0,"y":1.5}"#)
        XCTAssertEqual(JSONValue.string("12").doubleValue, 12)
        XCTAssertEqual(JSONValue.string("yes").boolValue, true)
    }

    func testModelsEncodeWithUnixTimestamps() throws {
        let b = try makeBoard("JSON")
        let n = try note(b.id, "hola")
        let json = try JSONValue.from(n)
        XCTAssertEqual(json["kind"]?.stringValue, "note")
        XCTAssertEqual(json["content"]?["text"]?.stringValue, "hola")
        XCTAssertNil(json["h"], "nil optionals are omitted")
        let created = try XCTUnwrap(json["createdAt"]?.doubleValue)
        XCTAssertEqual(created, Date().timeIntervalSince1970, accuracy: 60)
        let back = try json.decode(Item.self)
        XCTAssertEqual(back.id, n.id)
        XCTAssertEqual(back.createdAt.timeIntervalSince1970, n.createdAt.timeIntervalSince1970, accuracy: 0.001)
        let snapshot = try LienzoJSON.string(try store.snapshot(of: b.id))
        XCTAssertTrue(snapshot.contains("\"path\":\"/JSON\""))
        let plan = try LienzoJSON.string(PlanResult(batch: "x", status: .applied, refs: ["a": "b"], created: [], changes: 1))
        XCTAssertEqual(plan, #"{"batch":"x","changes":1,"created":[],"refs":{"a":"b"},"status":"applied"}"#)
    }
}
