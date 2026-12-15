import Foundation
import XCTest
@testable import LibretaCore

final class SyncTypesTests: XCTestCase {
    func testWireTypes() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/sync-types.txt")
        let expected = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(ElementKind.allCases.map { $0.syncTypeID }.sorted(), expected)
        for kind in ElementKind.allCases {
            XCTAssertEqual(ElementKind.fromSyncTypeID(kind.syncTypeID), kind)
        }
        for id in ["", "libreta.unknown.v1", "libreta.image.v2", "lienzo.image.v1"] {
            XCTAssertNil(ElementKind.fromSyncTypeID(id))
        }
    }
}
