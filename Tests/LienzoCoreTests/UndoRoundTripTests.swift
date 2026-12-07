import XCTest
@testable import LienzoCore

/// Undo → redo (undo of the undo) round trips when later changes of a batch touch an entity that an
/// earlier change depends on (a connection endpoint, a column, a board holding cards).
final class UndoRoundTripTests: LienzoTestCase {
    func testRoundTripKeepsConnectionWhenEndpointEditedLaterInBatch() throws {
        let board = try makeBoard("A")
        let before = try state([board.id])
        let original = try store.write(actor: agent) { w -> Connection in
            let a = try w.addNote(to: board.id, text: "a")
            let b = try w.addNote(to: board.id, text: "b")
            let x = try w.connect(from: a.id, to: b.id, label: "x")
            try w.editItem(b.id, ItemPatch(color: .some(.red)))
            return x
        }
        let connection = original.value
        let undo = try assertRoundTrips(original.batch!.id, boards: [board.id], before: before)
        XCTAssertEqual(try store.batchActivity(undo).counts, ["item.delete": 2, "connection.delete": 1])
        XCTAssertEqual(try store.connection(connection.id)?.label, "x")
    }

    func testRoundTripKeepsColumnMembershipWhenColumnEditedLaterInBatch() throws {
        let board = try makeBoard("A")
        let before = try state([board.id])
        let original = try store.write(actor: agent) { w -> [Item] in
            let column = try w.addColumn(to: board.id, title: "C")
            let n = try w.addNote(to: board.id, text: "n", columnId: column.id)
            let m = try w.addNote(to: board.id, text: "m", columnId: column.id)
            try w.editItem(column.id, ItemPatch(title: "C renamed"))
            return [column, n, m]
        }
        let column = original.value[0]
        let undo = try assertRoundTrips(original.batch!.id, boards: [board.id], before: before)
        XCTAssertEqual(try store.batchActivity(undo).counts, ["item.delete": 3])
        XCTAssertEqual(try store.columnChildren(column.id).map(\.id), [original.value[1].id, original.value[2].id])
    }

    func testRoundTripOfDeletingConnectedCardsInsideColumn() throws {
        let board = try makeBoard("A")
        let ids = try store.write(actor: user) { w -> [String] in
            let column = try w.addColumn(to: board.id, title: "Col")
            let n = try w.addNote(to: board.id, text: "n", columnId: column.id)
            let m = try w.addNote(to: board.id, text: "m", columnId: column.id)
            let outside = try w.addNote(to: board.id, text: "outside", placement: .at(x: 800, y: 0))
            try w.connect(from: n.id, to: m.id, label: "inside")
            try w.connect(from: outside.id, to: column.id, label: "to column")
            return [column.id, n.id, m.id, outside.id]
        }.value
        let before = try state([board.id])
        // The batch deletes a card of the column, then the column itself (releasing the other card).
        let original = try store.write(actor: agent) { w in
            try w.delete([ids[1]])
            try w.delete([ids[0]])
        }
        XCTAssertEqual(try store.connections(in: board.id).count, 0)
        XCTAssertEqual(try store.item(ids[2])?.parentItemId, nil, "the column released its other card")
        try assertRoundTrips(original.batch!.id, boards: [board.id], before: before)
        // The round trips end redone; one more undo brings the column, its cards and both connections back.
        let last = try XCTUnwrap(try store.batches(limit: 1).first)
        _ = try store.write(actor: user) { try $0.undoBatch(last.id) }
        XCTAssertEqual(try store.columnChildren(ids[0]).map(\.id), [ids[1], ids[2]])
        XCTAssertEqual(Set(try store.connections(in: board.id).map(\.label)), ["inside", "to column"])
    }

    func testUndoRemovesBoardRenamedAfterItsCardsWereAdded() throws {
        let root = try makeBoard("Root")
        let original = try store.write(actor: agent) { w -> BoardCreation in
            let sub = try w.createBoard(title: "Sub", parentId: root.id)
            let inner = try w.createBoard(title: "Inner", parentId: sub.board.id)
            try w.addNote(to: inner.board.id, text: "deep note")
            try w.addNote(to: sub.board.id, text: "note")
            try w.renameBoard(sub.board.id, title: "Sub renamed")
            try w.renameBoard(inner.board.id, title: "Inner renamed")
            return sub
        }
        let report = try store.write(actor: user) { try $0.undoBatch(original.batch!.id) }
        XCTAssertEqual(report.value.conflicts, [], "the board only holds cards of the batch itself")
        XCTAssertNil(try store.board(original.value.board.id))
        XCTAssertTrue(try store.items(in: root.id).isEmpty)
        try assertCleanUndoBatch(report.batch!.id)

        let redo = try store.write(actor: user) { try $0.undoBatch(report.batch!.id) }
        XCTAssertEqual(redo.value.conflicts, [])
        try assertCleanUndoBatch(redo.batch!.id)
        let sub = try XCTUnwrap(try store.board(original.value.board.id))
        XCTAssertEqual(sub.title, "Sub renamed")
        let inner = try XCTUnwrap(try store.children(of: sub.id).first)
        XCTAssertEqual(inner.title, "Inner renamed")
        XCTAssertEqual(try store.items(in: inner.id).map(\.content.text), ["deep note"])
        XCTAssertEqual(try store.items(in: root.id).first?.content.linkedBoardId, sub.id)
    }

    // MARK: - Helpers

    /// Undoes `batchId`, redoes it, and repeats once more, checking that every step returns the boards
    /// to exactly the state before (`before`) or after (current state) the batch and records each entity once with an advancing
    /// version. Returns the id of the first undo batch.
    @discardableResult
    private func assertRoundTrips(_ batchId: String, boards: [String], before: [String], file: StaticString = #filePath,
                                  line: UInt = #line) throws -> String {
        let after = try state(boards)
        XCTAssertNotEqual(before, after, file: file, line: line)
        var current = batchId
        var firstUndo: String?
        for round in 0..<4 {
            let report = try store.write(actor: user) { try $0.undoBatch(current) }
            XCTAssertEqual(report.value.conflicts, [], "round \(round)", file: file, line: line)
            XCTAssertEqual(report.value.cascaded, [], "round \(round)", file: file, line: line)
            let undo = try XCTUnwrap(report.batch?.id, file: file, line: line)
            try assertCleanUndoBatch(undo, file: file, line: line)
            XCTAssertEqual(try state(boards), round.isMultiple(of: 2) ? before : after, "round \(round)", file: file, line: line)
            firstUndo = firstUndo ?? undo
            current = undo
        }
        return firstUndo!
    }

    /// Each entity changes once in an undo batch, and its version advances by one.
    private func assertCleanUndoBatch(_ batchId: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let changes = try store.changes(inBatch: batchId)
        let keys = changes.map { "\($0.entity.rawValue):\($0.entityId)" }
        XCTAssertEqual(keys.count, Set(keys).count, "duplicate changes: \(keys)", file: file, line: line)
        for c in changes {
            let beforeVersion = c.before?["version"]?.doubleValue.map { Int($0) }
            XCTAssertEqual(c.afterVersion, (beforeVersion ?? 0) + 1, "\(c.entity) \(c.entityId)", file: file, line: line)
        }
    }

    /// Comparable description of the live content of `boards` and their sub-boards.
    private func state(_ boards: [String]) throws -> [String] { try Self.liveState(of: store, boards) }

    private static func liveState(of store: LienzoStore, _ boards: [String]) throws -> [String] {
        var lines: [String] = []
        var queue = boards
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard let b = try store.board(id) else { continue }
            lines.append("board \(b.id) \(b.title) parent=\(b.parentId ?? "-")")
            for i in try store.items(in: id) {
                lines.append("item \(i.id) \(i.kind.rawValue) \(try store.displayTitle(of: i)) color=\(i.color?.rawValue ?? "-") " +
                             "at=\(i.x),\(i.y) column=\(i.parentItemId ?? "-") sort=\(i.sortIndex)")
            }
            for c in try store.connections(in: id) {
                lines.append("connection \(c.id) \(c.fromId)->\(c.toId) \(c.label ?? "")")
            }
            queue += try store.children(of: id).map(\.id)
        }
        return lines.sorted()
    }
}
