import Foundation
import XCTest
@testable import LienzoCore

final class SyncTypesTests: XCTestCase {
    func testWireTypes() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/sync-types.txt")
        let expected = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(ItemKind.allCases.map { $0.syncTypeID }.sorted(), expected)
        for kind in ItemKind.allCases {
            XCTAssertEqual(ItemKind.fromSyncTypeID(kind.syncTypeID), kind)
        }
        for id in ["", "lienzo.unknown.v1", "lienzo.image.v2", "libreta.image.v1"] {
            XCTAssertNil(ItemKind.fromSyncTypeID(id))
        }
    }
}
