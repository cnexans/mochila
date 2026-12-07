import XCTest
import Foundation
@testable import LienzoCore

/// Regressions of the stage 1 review, round 2: undoing an earlier batch once the later batches on the
/// same card were undone, auto-placed columns that grow in the same write, cross-board moves of several
/// cards, cards named twice in auto layout, and ref cards whose target was deleted.
final class ReviewRound2CoreTests: LienzoTestCase {
    private func undo(_ batch: Batch?, actor: String? = nil) throws -> UndoReport {
        let id = try XCTUnwrap(batch?.id)
        return try store.write(actor: actor ?? user) { try $0.undoBatch(id) }.value
    }

    private func frame(_ id: String) throws -> Rect {
        let all = try store.items(in: try store.requireItem(id).boardId)
        return try XCTUnwrap(Geometry.frames(of: all)[id])
    }

    private func assertNoOverlap(_ board: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let frames = Geometry.frames(of: try store.items(in: board)).sorted { $0.key < $1.key }
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...] {
                XCTAssertFalse(a.value.intersects(b.value), "\(a.key) \(a.value) overlaps \(b.key) \(b.value)", file: file, line: line)
            }
        }
    }

    // MARK: Undo B, then undo A on the same card

    func testUndoingEachUserBatchNewestFirstOnTheSameCardHasNoConflicts() throws {
        let board = try makeBoard("P")
        let create = try store.write(actor: user) { try $0.addNote(to: board.id, text: "uno") }
        let card = create.value
        let edit = try store.write(actor: user) { try $0.editItem(card.id, ItemPatch(text: "dos")) }
        let move = try store.write(actor: user) { try $0.moveItems([card.id], to: .by(dx: 10, dy: 10)) }

        XCTAssertTrue(try undo(move.batch).conflicts.isEmpty)
        let undoEdit = try undo(edit.batch)
        XCTAssertTrue(undoEdit.conflicts.isEmpty, "\(undoEdit.conflicts)")
        XCTAssertEqual(undoEdit.status, .undone)
        XCTAssertEqual(try store.requireItem(card.id).content.text, "uno")
        let undoCreate = try undo(create.batch)
        XCTAssertTrue(undoCreate.conflicts.isEmpty, "\(undoCreate.conflicts)")
        XCTAssertNil(try store.item(card.id), "the card created by the first batch is removed")
    }

    func testUndoingAgentBatchesNewestFirstInOneWriteRemovesTheCardsTheFirstBatchCreated() throws {
        // "Deshacer todo" on a merged agent toast: batch 1 creates, batch 2 edits; one write undoes both.
        let board = try makeBoard("P")
        let first = try store.write(actor: agent) { w -> (Item, Item, Connection) in
            let a = try w.addNote(to: board.id, text: "origen", placement: .at(x: 0, y: 0))
            let b = try w.addNote(to: board.id, text: "destino", placement: .at(x: 400, y: 0))
            return (a, b, try w.connect(from: a.id, to: b.id, label: "va"))
        }
        let (a, b, c) = first.value
        let second = try store.write(actor: agent) { w in
            _ = try w.editItem(a.id, ItemPatch(text: "origen editado"))
            _ = try w.moveItems([b.id], to: .by(dx: 0, dy: 50))
            _ = try w.updateConnection(c.id, ConnectionPatch(label: "lleva"))
        }
        let ids = [try XCTUnwrap(second.batch?.id), try XCTUnwrap(first.batch?.id)]
        let reports = try store.write(actor: user) { w in try ids.map { try w.undoBatch($0) } }.value
        XCTAssertEqual(reports.flatMap(\.conflicts), [])
        XCTAssertNil(try store.item(a.id))
        XCTAssertNil(try store.item(b.id))
        XCTAssertNil(try store.connection(c.id))
        XCTAssertEqual(try store.batch(ids[1])?.status, .undone)
    }

    func testAColumnCardEditedThenUndoneLetsTheBatchThatAddedItBeUndone() throws {
        let board = try makeBoard("P")
        let add = try store.write(actor: user) { w -> (Item, Item) in
            let col = try w.addColumn(to: board.id, title: "Lista", placement: .at(x: 0, y: 0))
            return (col, try w.addNote(to: board.id, text: "primera", columnId: col.id))
        }
        let (col, card) = add.value
        // A taller first card re-stacks the cards below it without a version bump (derived x/y).
        let edit = try store.write(actor: user) { try $0.editItem(card.id, ItemPatch(text: "primera\ncon\nvarias\nlíneas")) }
        XCTAssertTrue(try undo(edit.batch).conflicts.isEmpty)
        let report = try undo(add.batch)
        XCTAssertTrue(report.conflicts.isEmpty, "\(report.conflicts)")
        XCTAssertNil(try store.item(col.id))
        XCTAssertNil(try store.item(card.id))
    }

    func testALaterChangeThatIsStillLiveIsStillAConflict() throws {
        let board = try makeBoard("P")
        let create = try store.write(actor: user) { try $0.addNote(to: board.id, text: "uno") }
        let card = create.value
        try store.write(actor: agent) { try $0.editItem(card.id, ItemPatch(text: "del agente")) }
        let report = try undo(create.batch)
        XCTAssertEqual(report.conflicts.map(\.entityId), [card.id])
        XCTAssertEqual(report.conflicts.first?.reason, "modified after the batch by \(agent)")
        XCTAssertEqual(try store.requireItem(card.id).content.text, "del agente", "kept")
    }

    func testRedoingTheLaterBatchMakesTheEarlierUndoAConflictAgain() throws {
        let board = try makeBoard("P")
        let card = try note(board.id, "cero")
        let a = try store.write(actor: user) { try $0.editItem(card.id, ItemPatch(text: "a")) }
        let b = try store.write(actor: user) { try $0.editItem(card.id, ItemPatch(text: "b")) }
        let undoB = try store.write(actor: user) { try $0.undoBatch(try XCTUnwrap(b.batch?.id)) }
        XCTAssertEqual(try store.requireItem(card.id).content.text, "a")
        // Redo = undo of the undo: B's text is live again, so undoing A would overwrite it.
        try store.write(actor: user) { try $0.undoBatch(try XCTUnwrap(undoB.batch?.id)) }
        XCTAssertEqual(try store.requireItem(card.id).content.text, "b")
        let report = try undo(a.batch)
        XCTAssertEqual(report.conflicts.map(\.entityId), [card.id])
        XCTAssertEqual(try store.requireItem(card.id).content.text, "b")
    }

    // MARK: Auto-placed columns grow in the same write

    func testAnAutoPlacedColumnIsReplacedWhenItsCardsWouldOverlapOtherCards() throws {
        let board = try makeBoard("T")
        let a = try note(board.id, "A", at: (0, 0))
        let b = try note(board.id, "B", at: (300, 200))
        let plan = try Plan.parse(Data("""
            {"ops":[{"op":"add","kind":"column","title":"Col","ref":"c"},{"op":"add","in":"$c","text":"uno"},
             {"op":"add","in":"$c","text":"dos"},{"op":"add","in":"$c","text":"tres"},{"op":"add","in":"$c","text":"cuatro"}]}
            """.utf8))
        let result = try store.apply(plan, board: board.id, actor: agent)
        let col = try XCTUnwrap(result.refs["c"])
        XCTAssertEqual(try store.columnChildren(col).count, 4)
        XCTAssertFalse(try frame(col).inset(by: Geometry.padding).intersects(try frame(b.id)))
        XCTAssertFalse(try frame(col).inset(by: Geometry.padding).intersects(try frame(a.id)))
        try assertNoOverlap(board.id)
        // Its cards sit inside it.
        for child in try store.columnChildren(col) {
            XCTAssertEqual(child.x, try store.requireItem(col).x + Geometry.columnInset)
        }
        // One batch, one undo.
        let batch = try XCTUnwrap(result.batch)
        XCTAssertTrue(try store.write(actor: user) { try $0.undoBatch(batch) }.value.conflicts.isEmpty)
        XCTAssertNil(try store.item(col))
    }

    func testTheSkillRecipesBrainstormThenWeeklyRetroDoNotOverlap() throws {
        let board = try makeBoard("Mapa")
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("skill/lienzo/examples")
        for name in ["brainstorm-map.json", "weekly-retro.json"] {
            let plan = try Plan.parse(try Data(contentsOf: examples.appendingPathComponent(name)))
            try store.apply(plan, board: board.id, actor: agent)
        }
        try assertNoOverlap(board.id)
    }

    func testAColumnPlacedExplicitlyOrMovedInTheWriteIsNotReplaced() throws {
        let board = try makeBoard("T")
        _ = try note(board.id, "A", at: (0, 0))
        let explicit = try store.write(actor: agent) { w -> Item in
            let col = try w.addColumn(to: board.id, title: "Fija", placement: .at(x: -200, y: -100))
            for t in ["1", "2", "3", "4"] { try w.addNote(to: board.id, text: t, columnId: col.id) }
            return col
        }.value
        XCTAssertEqual(try store.requireItem(explicit.id).x, -200)
        XCTAssertEqual(try store.requireItem(explicit.id).y, -100)

        let moved = try store.write(actor: agent) { w -> Item in
            let col = try w.addColumn(to: board.id, title: "Movida")
            _ = try w.moveItems([col.id], to: .to(x: 0, y: -300))
            for t in ["1", "2", "3", "4", "5"] { try w.addNote(to: board.id, text: t, columnId: col.id) }
            return col
        }.value
        XCTAssertEqual(try store.requireItem(moved.id).x, 0, "moved explicitly in the write: stays")
        XCTAssertEqual(try store.requireItem(moved.id).y, -300)
    }

    // MARK: Moving several cards to another board

    func testMovingSeveralCardsToAnotherBoardPlacesEachInItsOwnSlot() throws {
        let p = try makeBoard("P"), q = try makeBoard("Q")
        _ = try note(q.id, "ya estaba", at: (0, 0))
        let cards = try ["a", "b", "c"].map { try note(p.id, $0) }
        let moved = try store.write(actor: user) { try $0.moveItems(cards.map(\.id), to: .board(boardId: q.id, placement: .auto)) }.value
        XCTAssertEqual(Set(moved.map(\.boardId)), [q.id])
        XCTAssertEqual(Set(moved.map { "\($0.x),\($0.y)" }).count, 3, "\(moved.map { ($0.x, $0.y) })")
        try assertNoOverlap(q.id)
    }

    func testMovingSeveralCardsNextToAnAnchorOnAnotherBoardDoesNotStackThem() throws {
        let p = try makeBoard("P"), q = try makeBoard("Q")
        let anchor = try note(q.id, "ancla", at: (0, 0))
        let cards = try ["a", "b"].map { try note(p.id, $0) }
        try store.write(actor: user) {
            try $0.moveItems(cards.map(\.id), to: .board(boardId: q.id, placement: .near(itemId: anchor.id, direction: .right)))
        }
        try assertNoOverlap(q.id)
    }

    // MARK: Auto layout with a card named twice

    func testAutoLayoutMovesACardNamedTwiceOnce() throws {
        let board = try makeBoard("Tab")
        let a = try note(board.id, "uno", at: (500, 500))
        let b = try note(board.id, "dos", at: (900, 900))
        try store.write(actor: user) { try $0.connect(from: a.id, to: b.id) }
        for mode in LayoutMode.allCases {
            let moved = try store.write(actor: agent) { try $0.autoLayout(board: board.id, mode: mode, itemIds: [a.id, a.id, b.id, b.id]) }
            XCTAssertLessThanOrEqual(moved.value.count, 2, "\(mode)")
            XCTAssertEqual(Set(moved.value.map(\.id)).count, moved.value.count, "\(mode): each card once")
        }
        let plan = try Plan.parse(Data(#"[{"op":"layout","mode":"tree","items":["\#(a.id)","\#(a.id)","\#(a.id.prefix(6))","uno"]}]"#.utf8))
        XCTAssertNoThrow(try store.apply(plan, board: board.id, actor: agent))
        XCTAssertEqual(LayoutEngine.tree([.init(id: "x", w: 10, h: 10, color: nil), .init(id: "x", w: 10, h: 10, color: nil)], edges: []).count, 1)
    }

    // MARK: Ref cards whose target was deleted

    func testRefCardsToADeletedBoardOrCardAreFlaggedInListAndMarkdown() throws {
        let p = try makeBoard("P"), q = try makeBoard("Q")
        let target = try note(p.id, "Objetivo")
        let refs = try store.write(actor: user) { w in
            [try w.addRef(to: q.id, targetBoardId: p.id), try w.addRef(to: q.id, targetBoardId: p.id, targetItemId: target.id)]
        }.value
        func flags() throws -> [String: Bool?] {
            Dictionary(uniqueKeysWithValues: try store.list(board: q.id).map { ($0.id, $0.targetDeleted) })
        }
        XCTAssertEqual(try flags(), [refs[0].id: nil, refs[1].id: nil])
        XCTAssertFalse(try store.renderMarkdown(boardId: q.id).contains("(deleted)"))

        try store.write(actor: user) { try $0.delete([target.id]) }
        XCTAssertEqual(try flags(), [refs[0].id: nil, refs[1].id: true])

        try store.write(actor: user) { try $0.deleteBoard(p.id) }
        XCTAssertEqual(try flags(), [refs[0].id: true, refs[1].id: true])
        let md = try store.renderMarkdown(boardId: q.id)
        XCTAssertTrue(md.contains("— ↗ /P (deleted)"), md)
        XCTAssertTrue(md.contains("— ↗ /P#\(target.id) (deleted)"), md)
        // JSON omits the flag for live targets and carries it for dangling ones.
        let json = String(decoding: try LienzoJSON.encoder.encode(try store.list(board: q.id)), as: UTF8.self)
        XCTAssertTrue(json.contains("\"targetDeleted\":true") || json.contains("\"targetDeleted\" : true"), json)
    }
}
