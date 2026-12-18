import XCTest
@testable import LienzoCore

/// M28: deletions become recoverable trash entries; restore re-attaches a board (or puts it at the root), purge keeps
/// the soft-deleted rows as markers.
final class TrashTests: LienzoTestCase {
    func testDeletingABoardTrashesItsSubtreeAsOneEntryAndRestoreReattachesIt() throws {
        let parent = try makeBoard("Padre")
        let board = try makeBoard("Hijo", parent: parent.id)
        let grandchild = try makeBoard("Nieto", parent: board.id)
        let a = try note(board.id, "uno"), b = try note(board.id, "dos")
        try store.write(actor: user) { w in
            _ = try w.connect(from: a.id, to: b.id)
            let column = try w.addColumn(to: board.id, title: "Col")
            _ = try w.addItem(to: board.id, NewItem(kind: .note, content: ItemContent(text: "en columna"), columnId: column.id))
        }
        let card = try XCTUnwrap(store.items(in: parent.id).first { $0.kind == .board && $0.content.linkedBoardId == board.id })
        try store.write(actor: user) { _ = try $0.deleteBoard(board.id) }
        let entries = try store.trashList()
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.entity, .board)
        XCTAssertEqual(entry.entityId, board.id)
        XCTAssertEqual(entry.parentId, parent.id)
        XCTAssertEqual(entry.cardId, card.id)
        XCTAssertEqual(entry.title, "Hijo")
        XCTAssertNil(try store.board(grandchild.id))

        try store.write(actor: user) { _ = try $0.restoreTrash(entry.id) }
        XCTAssertEqual(try store.board(board.id)?.parentId, parent.id)
        XCTAssertEqual(try store.board(grandchild.id)?.parentId, board.id)
        XCTAssertEqual(try store.items(in: board.id).count, 5)
        XCTAssertEqual(try store.connections(in: board.id).count, 1)
        XCTAssertNotNil(try store.item(card.id), "the board card comes back")
        XCTAssertEqual(try store.items(in: parent.id).filter { $0.kind == .board }.count, 1)
        XCTAssertEqual(try store.trashList(), [])
        XCTAssertThrowsError(try store.write(actor: user) { _ = try $0.restoreTrash(entry.id) })
        XCTAssertEqual(try store.integrityCheck(), "ok")
    }

    func testRestoreGoesToTheRootWhenTheParentIsGone() throws {
        let parent = try makeBoard("Padre")
        let board = try makeBoard("Hijo", parent: parent.id)
        try store.write(actor: user) { _ = try $0.deleteBoard(board.id) }
        try store.write(actor: user) { _ = try $0.deleteBoard(parent.id) }
        let entry = try XCTUnwrap(store.trashEntry(forEntity: board.id))
        try store.write(actor: user) { _ = try $0.restoreTrash(entry.id) }
        XCTAssertNotNil(try store.board(board.id))
        XCTAssertNil(try store.board(board.id)?.parentId)
        XCTAssertNil(try store.board(parent.id))
        // Restoring the parent later re-creates the card only if the child is not already elsewhere.
        let parentEntry = try XCTUnwrap(store.trashEntry(forEntity: parent.id))
        try store.write(actor: user) { _ = try $0.restoreTrash(parentEntry.id) }
        XCTAssertNil(try store.board(parent.id)?.parentId)
    }

    func testDeletingACardTrashesItWithItsConnections() throws {
        let board = try makeBoard("A")
        let a = try note(board.id, "uno"), b = try note(board.id, "dos")
        try store.write(actor: user) { _ = try $0.connect(from: a.id, to: b.id) }
        try store.write(actor: user) { _ = try $0.delete([a.id]) }
        let entry = try XCTUnwrap(store.trashList().first)
        XCTAssertEqual(entry.entity, .item)
        XCTAssertEqual(entry.title, "uno")
        try store.write(actor: user) { _ = try $0.restoreTrash(entry.id) }
        XCTAssertNotNil(try store.item(a.id))
        XCTAssertEqual(try store.connections(in: board.id).count, 1)
    }

    func testUndoIsNotTrashAndUndoingADeleteRetiresTheEntry() throws {
        let board = try makeBoard("A")
        let created = try store.write(actor: user) { try $0.addNote(to: board.id, text: "uno") }
        try store.write(actor: user) { _ = try $0.undoBatch(created.batch!.id) }
        XCTAssertEqual(try store.trashList(), [], "undoing a creation is not a deletion")
        let n = try note(board.id, "dos")
        let deletion = try store.write(actor: user) { try $0.delete([n.id]) }
        XCTAssertEqual(try store.trashList().count, 1)
        try store.write(actor: user) { _ = try $0.undoBatch(deletion.batch!.id) }
        XCTAssertEqual(try store.trashList(), [])
    }

    func testPurgeKeepsMarkersButEndsRestore() throws {
        let board = try makeBoard("A")
        try store.write(actor: user) { _ = try $0.deleteBoard(board.id) }
        let entry = try XCTUnwrap(store.trashList().first)
        try store.write(actor: user) { try $0.purgeTrash(entry.id) }
        XCTAssertEqual(try store.trashList(), [])
        XCTAssertNotNil(try store.board(board.id, includeDeleted: true))
        XCTAssertThrowsError(try store.write(actor: user) { _ = try $0.restoreTrash(entry.id) })
    }
}
