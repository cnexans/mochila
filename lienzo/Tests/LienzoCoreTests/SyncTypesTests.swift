import Foundation
import XCTest
@testable import LienzoCore

final class SyncTypesTests: XCTestCase {
    func testWireTypes() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/sync-types.txt")
        let expected = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(ItemKind.allSyncTypeIDs.sorted(), expected)
        for kind in ItemKind.allCases {
            XCTAssertEqual(ItemKind.fromSyncTypeID(kind.syncTypeID), kind)
        }
        XCTAssertEqual(ItemKind.fromSyncTypeID("lienzo.note.v2"), .note)
        XCTAssertEqual(Item(boardId: "b", kind: .note).syncTypeID, "lienzo.note.v1")
        XCTAssertEqual(Item(boardId: "b", kind: .note, content: try ElementPreset.required("queue").content(text: "")).syncTypeID, "lienzo.note.v2")
        XCTAssertEqual(ItemKind.fromSyncTypeID("lienzo.note.v3"), .note)
        var heading = try ElementPreset.required("text").content(text: "# Título")
        XCTAssertEqual(Item(boardId: "b", kind: .note, content: heading).syncTypeID, "lienzo.note.v2")
        heading.fontSize = 48
        XCTAssertEqual(Item(boardId: "b", kind: .note, content: heading).syncTypeID, "lienzo.note.v3")
        for id in ["", "lienzo.unknown.v1", "lienzo.image.v2", "libreta.image.v1"] {
            XCTAssertNil(ItemKind.fromSyncTypeID(id))
        }
    }

    func testStructuralTypes() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/sync-structural-types.txt")
        let expected = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(SyncStructuralType.allCases.map { $0.syncTypeID }.sorted(), expected)
        for t in SyncStructuralType.allCases { XCTAssertEqual(SyncStructuralType.fromSyncTypeID(t.syncTypeID), t) }
        // Structural and element IDs never overlap; the child-board card is not the root.
        XCTAssertTrue(Set(expected).isDisjoint(with: ItemKind.allSyncTypeIDs))
        for id in ["lienzo.board.v1", "lienzo.root.v2", "libreta.folder.v1"] { XCTAssertNil(SyncStructuralType.fromSyncTypeID(id)) }
    }
}
