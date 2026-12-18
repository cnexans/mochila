import Foundation
import LienzoCore
import XCTest

/// `lienzo trash list|restore` (M28).
final class TrashCLITests: CLITestCase {
    func testListAndRestoreADeletedBoardAndCard() throws {
        let parent = makeBoard("Padre")
        let child = makeBoard("Hijo", parent: parent)
        let note = makeNote(parent, "nota borrada")
        _ = ok("rm", note, "--actor", "user")
        _ = ok("board", "rm", child, "--actor", "user")
        var entries = ok("trash", "list")["entries"]?.array ?? []
        XCTAssertEqual(entries.compactMap { $0["title"]?.stringValue }, ["Hijo", "nota borrada"])
        // Restore by entity id (the latest entry of that board).
        let restored = ok("trash", "restore", child)["restored"]
        XCTAssertEqual(restored?["entityId"]?.stringValue, child)
        let store = try LienzoStore(home: home)
        store.postsNotifications = false
        XCTAssertEqual(try store.board(child)?.parentId, parent)
        entries = ok("trash", "list")["entries"]?.array ?? []
        let id = try XCTUnwrap(entries.first?["id"]?.stringValue)
        _ = ok("trash", "restore", id)
        XCTAssertNotNil(try store.item(note))
        XCTAssertEqual(ok("trash", "list")["entries"]?.array.count, 0)
        _ = fails(["trash", "restore", id], code: "not_found", exit: 3)
    }
}
