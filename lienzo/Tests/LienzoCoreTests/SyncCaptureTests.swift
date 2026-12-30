import XCTest
@testable import LienzoCore

/// Schema v2 change capture: every write funnel marks the boards it changed dirty under one new generation, only while
/// sync tracking is on; derived state (column-child x/y, links, FTS) never does.
final class SyncCaptureTests: LienzoTestCase {
    private func dirty(since g: Int64) throws -> [String] { try store.syncDirtyBoards(since: g) }

    func testSchemaHasCaptureAndTrashTables() throws {
        XCTAssertEqual(LienzoVersion.schema, 4)
        for t in ["sync_tracking", "sync_generation", "sync_dirty", "trash", "trash_members", "folders"] {
            XCTAssertEqual(try store.db.scalarInt("SELECT COUNT(*) FROM sqlite_master WHERE name = ?", [t]), 1, t)
        }
    }

    /// RFC/WIRE «Send STORED/COMMITTED only after durability»: the library connection is NORMAL (crash-safe) until sync
    /// is enabled or a sync transaction runs, then FULL (fsync on commit), so an acknowledged apply survives power loss.
    func testSyncMakesCommitsDurable() throws {
        XCTAssertEqual(try store.db.scalarInt("PRAGMA synchronous"), 1)
        try store.setSyncTracking(true)
        XCTAssertEqual(try store.db.scalarInt("PRAGMA synchronous"), 2)
        let other = try LienzoStore(home: home)
        XCTAssertEqual(try other.db.scalarInt("PRAGMA synchronous"), 1)
        try other.syncTransaction { _ = try other.syncExecute("UPDATE sync_tracking SET enabled = enabled") }
        XCTAssertEqual(try other.db.scalarInt("PRAGMA synchronous"), 2)
    }

    func testNothingIsRecordedWhileTrackingIsOff() throws {
        let b = try makeBoard("A")
        _ = try note(b.id, "hola")
        XCTAssertEqual(try store.syncGeneration(), 0)
        XCTAssertEqual(try dirty(since: 0), [])
        XCTAssertFalse(try store.syncTrackingEnabled())
    }

    func testOneGenerationPerOuterWriteAndNestedWritesJoin() throws {
        let b = try makeBoard("A")
        let c = try makeBoard("B")
        try store.setSyncTracking(true)
        try store.write(actor: user) { w in
            _ = try w.addNote(to: b.id, text: "uno")
            try self.store.write(actor: self.user) { w2 in _ = try w2.addNote(to: c.id, text: "dos") }
        }
        XCTAssertEqual(try store.syncGeneration(), 1)
        XCTAssertEqual(Set(try dirty(since: 0)), [b.id, c.id])
        _ = try note(b.id, "tres")
        XCTAssertEqual(try store.syncGeneration(), 2)
        XCTAssertEqual(try dirty(since: 1), [b.id])
    }

    func testColumnChildLayoutIsNotDirtyButTheColumnIs() throws {
        let b = try makeBoard("A")
        let col = try store.write(actor: user) { try $0.addColumn(to: b.id, title: "Col") }.value
        _ = try store.write(actor: user) { try $0.addItem(to: b.id, NewItem(kind: .note, content: .note("x"), columnId: col.id)) }
        let other = try makeBoard("Otro")
        try store.setSyncTracking(true)
        let g = try store.syncGeneration()
        // Re-laying out the column touches only derived x/y: nothing is recorded.
        try store.write(actor: user) { w in try w.layoutColumn(col.id) }
        XCTAssertEqual(try store.syncGeneration(), g)
        // Moving the column itself is a synced change of its board only.
        _ = try store.write(actor: user) { try $0.editItem(col.id, ItemPatch(x: 500, y: 500)) }
        XCTAssertEqual(try dirty(since: g), [b.id])
        XCTAssertFalse(try dirty(since: g).contains(other.id))
    }

    func testAgentPendingAcceptAndDiscardMarkTheBoard() throws {
        let b = try makeBoard("A")
        try store.write(actor: user) { _ = try $0.setPermission(b.id, .confirm) }
        try store.setSyncTracking(true)
        let pending = try store.write(actor: agent) { try $0.addNote(to: b.id, text: "propuesta") }
        XCTAssertEqual(pending.batch?.status, .pending)
        var g = try store.syncGeneration()
        try store.write(actor: user) { _ = try $0.acceptBatch(pending.batch!.id) }
        XCTAssertEqual(try store.syncGeneration(), g + 1, "accept bumps the generation")
        XCTAssertEqual(try dirty(since: g), [b.id])

        let second = try store.write(actor: agent) { try $0.addNote(to: b.id, text: "otra") }
        g = try store.syncGeneration()
        try store.write(actor: user) { _ = try $0.discardBatch(second.batch!.id) }
        XCTAssertEqual(try dirty(since: g), [b.id])
    }

    func testUndoImportAndLinkPreviewContinuationMarkDirty() throws {
        let b = try makeBoard("A")
        try store.setSyncTracking(true)
        // Undo.
        let added = try store.write(actor: user) { try $0.addNote(to: b.id, text: "x") }
        var g = try store.syncGeneration()
        try store.write(actor: user) { _ = try $0.undoBatch(added.batch!.id) }
        XCTAssertEqual(try dirty(since: g), [b.id])
        // Import (.lienzo archive) creates a new board, marked dirty, and its parent's board card.
        let archive = try store.exportArchive(boardId: b.id)
        g = try store.syncGeneration()
        let imported = try store.write(actor: user) { try $0.importArchive(archive, parentId: b.id) }.value
        XCTAssertTrue(try dirty(since: g).contains(imported.rootBoardId))
        XCTAssertTrue(try dirty(since: g).contains(b.id))
        // Link-preview continuation: the late fill joins the card's batch and still marks the board.
        let link = try store.write(actor: user) { try $0.addLink(to: b.id, url: "https://example.com/a") }
        g = try store.syncGeneration()
        var preview = LinkPreview(url: "https://example.com/a", source: .html)
        preview.title = "Ejemplo"
        let outcome = try store.writeLinkPreview(itemId: link.value.id, preview: preview, actor: user, continuing: link.batch?.id)
        XCTAssertEqual(outcome.changeCount, 1)
        XCTAssertEqual(try dirty(since: g), [b.id])
    }

    func testCrossBoardMoveMarksBothBoards() throws {
        let a = try makeBoard("A")
        let b = try makeBoard("B")
        let n = try note(a.id, "mover")
        try store.setSyncTracking(true)
        _ = try store.write(actor: user) { try $0.moveItems([n.id], to: .board(boardId: b.id, placement: .auto)) }
        XCTAssertEqual(try dirty(since: 0), [a.id, b.id].sorted())
    }
}
