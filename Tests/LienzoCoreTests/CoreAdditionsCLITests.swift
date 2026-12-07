import XCTest
@testable import LienzoCore

/// Core behavior the CLI/MCP layer relies on (regressions found while building `lienzo`).
final class CoreAdditionsCLITests: LienzoTestCase {
    /// `UndoReport.undoBatchId` must be the id of the NEW batch recording the undo (it used to echo the
    /// undone batch because the `batchId` parameter shadowed `Writer.batchId`).
    func test_undoReport_undoBatchIdIsTheNewBatch() throws {
        let board = try makeBoard("B")
        let added = try store.write(actor: agent) { w in
            [try w.addNote(to: board.id, text: "a"), try w.addNote(to: board.id, text: "b")]
        }
        let undone = try XCTUnwrap(added.batch)
        let r = try store.write(actor: agent) { try $0.undoBatch(undone.id) }
        let undoBatch = try XCTUnwrap(r.batch)
        XCTAssertEqual(r.value.undoneBatchId, undone.id)
        XCTAssertEqual(r.value.undoBatchId, undoBatch.id)
        XCTAssertNotEqual(r.value.undoBatchId, undone.id)
        XCTAssertEqual(try store.batch(undoBatch.id)?.undoOf, undone.id)

        // Discard reports the discarding batch too.
        let confirm = try makeBoard("C")
        _ = try store.write(actor: user) { try $0.setPermission(confirm.id, .confirm) }
        let pending = try XCTUnwrap(try store.write(actor: agent) { try $0.addNote(to: confirm.id, text: "p") }.batch)
        XCTAssertEqual(pending.status, .pending)
        let d = try store.write(actor: agent) { try $0.discardBatch(pending.id) }
        XCTAssertEqual(d.value.undoBatchId, d.batch?.id)
        XCTAssertEqual(d.value.status, .discarded)
    }
}
