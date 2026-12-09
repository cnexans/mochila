import XCTest
import Foundation
@testable import LienzoCore

/// Regressions of the stage 1 review, round 3: agents relaxing a permission through undo/discard,
/// `[[wiki links]]` to boards and cards that move, and Windows (CRLF) / old Mac (CR) line endings.
final class ReviewRound3CoreTests: LienzoTestCase {
    private func undo(_ batchId: String?, actor: String) throws -> UndoReport {
        let id = try XCTUnwrap(batchId)
        return try store.write(actor: actor) { try $0.undoBatch(id) }.value
    }

    private func assertReadonly(_ body: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual((error as? LienzoError)?.code, .readonly, "\(error)", file: file, line: line)
        }
    }

    // MARK: Permissions cannot be relaxed by an agent's undo / discard

    func testAgentCannotUndoTheUsersConfirmPermission() throws {
        let board = try makeBoard("Conf")
        let tighten = try store.write(actor: user) { try $0.setPermission(board.id, .confirm) }
        assertReadonly { _ = try undo(tighten.batch?.id, actor: agent) }
        XCTAssertEqual(try store.requireBoard(board.id).permission, .confirm)
        XCTAssertEqual(try store.batch(try XCTUnwrap(tighten.batch?.id))?.status, .applied, "the user's batch stays applied")

        // Later agent writes still need confirmation.
        let write = try store.write(actor: agent) { try $0.addNote(to: board.id, text: "libre") }
        XCTAssertEqual(write.batch?.status, .pending)

        // The user can undo it.
        let report = try undo(tighten.batch?.id, actor: user)
        XCTAssertEqual(report.status, .undone)
        XCTAssertEqual(try store.requireBoard(board.id).permission, .free)
    }

    func testAgentCannotUndoItsOwnStricterPermission() throws {
        let board = try makeBoard("Agente")
        let tighten = try store.write(actor: agent) { try $0.setPermission(board.id, .confirm) }
        XCTAssertEqual(tighten.batch?.status, .applied)
        assertReadonly { _ = try undo(tighten.batch?.id, actor: agent) }
        XCTAssertEqual(try store.requireBoard(board.id).permission, .confirm)
    }

    func testAgentCannotDiscardAPendingBatchThatMadeTheBoardReadOnly() throws {
        let board = try makeBoard("Agente", actor: user)
        _ = try store.write(actor: user) { try $0.setPermission(board.id, .confirm) }
        let lock = try store.write(actor: agent) { try $0.setPermission(board.id, .readonly) }
        XCTAssertEqual(lock.batch?.status, .pending)
        let id = try XCTUnwrap(lock.batch?.id)
        assertReadonly { _ = try store.write(actor: agent) { try $0.discardBatch(id) } }
        XCTAssertEqual(try store.requireBoard(board.id).permission, .readonly)
        // The user decides.
        let report = try store.write(actor: user) { try $0.discardBatch(id) }.value
        XCTAssertEqual(report.status, .discarded)
        XCTAssertEqual(try store.requireBoard(board.id).permission, .confirm)
    }

    func testAgentUndoOfABatchThatDidNotTouchPermissionsStillWorks() throws {
        let board = try makeBoard("Conf")
        _ = try store.write(actor: user) { try $0.setPermission(board.id, .confirm) }
        let rename = try store.write(actor: user) { try $0.renameBoard(board.id, title: "Conf 2") }
        let report = try undo(rename.batch?.id, actor: agent)
        XCTAssertEqual(report.status, .undone)
        let now = try store.requireBoard(board.id)
        XCTAssertEqual(now.title, "Conf")
        XCTAssertEqual(now.permission, .confirm)
    }

    // MARK: Wiki links follow moves

    func testReparentingABoardRewritesPathLinksToItAndItsDescendants() throws {
        let a = try makeBoard("A")
        let roadmap = try makeBoard("Roadmap", parent: a.id)
        _ = try makeBoard("Hitos", parent: roadmap.id)
        let note = try store.write(actor: user) {
            try $0.addNote(to: a.id, text: "ver [[/A/Roadmap]], [[/A/Roadmap/Hitos|hitos]] y [[A#Roadmap]]")
        }.value
        let move = try store.write(actor: agent) { try $0.moveBoard(roadmap.id, toParent: nil) }
        XCTAssertEqual(try store.requireItem(note.id).content.text, "ver [[/Roadmap]], [[/Roadmap/Hitos|hitos]] y [[A#Roadmap]]")
        XCTAssertEqual(try store.wikiLinkIssues(of: try store.requireItem(note.id)).map(\.text), ["[[A#Roadmap]]"],
                       "the board card was removed with the move to the root")
        let changes = try store.changes(inBatch: try XCTUnwrap(move.batch?.id))
        XCTAssertTrue(changes.contains { $0.entityId == note.id }, "the rewrite is part of the move's batch")

        _ = try undo(move.batch?.id, actor: user)
        XCTAssertEqual(try store.requireItem(note.id).content.text, "ver [[/A/Roadmap]], [[/A/Roadmap/Hitos|hitos]] y [[A#Roadmap]]")
        XCTAssertTrue(try store.wikiLinkIssues(of: try store.requireItem(note.id)).isEmpty)
    }

    func testReparentingABoardRewritesLinksToItsBoardCard() throws {
        let a = try makeBoard("A")
        let b = try makeBoard("B")
        let roadmap = try makeBoard("Roadmap", parent: a.id)
        let note = try store.write(actor: user) { try $0.addNote(to: b.id, text: "[[A#Roadmap]]") }.value
        _ = try store.write(actor: agent) { try $0.moveBoard(roadmap.id, toParent: b.id) }
        XCTAssertEqual(try store.requireItem(note.id).content.text, "[[B#Roadmap]]")
        XCTAssertTrue(try store.wikiLinkIssues(of: try store.requireItem(note.id)).isEmpty)
    }

    func testMovingABoardCardToAnotherBoardRewritesPathLinks() throws {
        let a = try makeBoard("A")
        let b = try makeBoard("B")
        let roadmap = try makeBoard("Roadmap", parent: a.id)
        let note = try store.write(actor: user) { try $0.addNote(to: b.id, text: "[[/A/Roadmap]]") }.value
        let card = try XCTUnwrap(try store.items(in: a.id).first { $0.kind == .board && $0.content.linkedBoardId == roadmap.id })
        _ = try store.write(actor: user) { try $0.moveItems([card.id], to: .board(boardId: b.id, placement: .auto)) }
        XCTAssertEqual(try store.requireBoard(roadmap.id).parentId, b.id)
        XCTAssertEqual(try store.requireItem(note.id).content.text, "[[/B/Roadmap]]")
    }

    func testMovingACardToAnotherBoardRewritesItsWikiLinks() throws {
        let a = try makeBoard("A")
        let b = try makeBoard("B")
        let card = try store.write(actor: user) { try $0.addNote(to: a.id, text: "Card1") }.value
        let note = try store.write(actor: user) {
            try $0.addNote(to: a.id, text: "ver [[A#Card1]], [[A#Card1|alias]] y [[\(a.id)#\(card.id)]]")
        }.value
        let ref = try store.write(actor: user) { try $0.addRef(to: a.id, targetBoardId: a.id, targetItemId: card.id) }.value
        let move = try store.write(actor: agent) { try $0.moveItems([card.id], to: .board(boardId: b.id, placement: .auto)) }
        XCTAssertEqual(try store.requireItem(note.id).content.text,
                       "ver [[B#Card1]], [[B#Card1|alias]] y [[B#\(card.id)|B#Card1]]")
        XCTAssertTrue(try store.wikiLinkIssues(of: try store.requireItem(note.id)).isEmpty)
        XCTAssertEqual(try store.requireItem(ref.id).content.linkedBoardId, b.id, "ref cards follow too")
        XCTAssertTrue(try store.backlinks(to: .item(try store.requireItem(card.id))).contains { $0.kind == .wiki })

        _ = try undo(move.batch?.id, actor: user)
        XCTAssertEqual(try store.requireItem(note.id).content.text, "ver [[A#Card1]], [[A#Card1|alias]] y [[\(a.id)#\(card.id)]]")
    }

    func testMovingAColumnRewritesLinksToTheCardsInIt() throws {
        let a = try makeBoard("A")
        let b = try makeBoard("B")
        let (column, inside) = try store.write(actor: user) { w -> (Item, Item) in
            let c = try w.addColumn(to: a.id, title: "Lista")
            return (c, try w.addNote(to: a.id, text: "En columna", columnId: c.id))
        }.value
        let note = try store.write(actor: user) { try $0.addNote(to: a.id, text: "[[A#En columna]] y [[A#Lista]]") }.value
        _ = try store.write(actor: user) { try $0.moveItems([column.id], to: .board(boardId: b.id, placement: .auto)) }
        XCTAssertEqual(try store.requireItem(inside.id).boardId, b.id)
        XCTAssertEqual(try store.requireItem(note.id).content.text, "[[B#En columna]] y [[B#Lista]]")
    }

    func testMovedCardWithAnAmbiguousBoardTitleUsesThePath() throws {
        let a = try makeBoard("A")
        let x1 = try makeBoard("X", parent: a.id)
        _ = try makeBoard("X", parent: try makeBoard("Otro").id)
        let card = try store.write(actor: user) { try $0.addNote(to: a.id, text: "Card1") }.value
        let note = try store.write(actor: user) { try $0.addNote(to: try makeBoard("Notas").id, text: "[[A#Card1]]") }.value
        _ = try store.write(actor: user) { try $0.moveItems([card.id], to: .board(boardId: x1.id, placement: .auto)) }
        let text = try XCTUnwrap(try store.requireItem(note.id).content.text)
        XCTAssertTrue(try store.wikiLinkIssues(of: try store.requireItem(note.id)).isEmpty, text)
        guard case .resolved(let boardId, let itemId) = try store.resolveWikiTarget(String(text.dropFirst(2).dropLast(2)).components(separatedBy: "|")[0],
                                                                                  fromBoardId: note.boardId) else {
            return XCTFail("unresolved: \(text)")
        }
        XCTAssertEqual(boardId, x1.id)
        XCTAssertEqual(itemId, card.id)
    }

    // MARK: Line endings

    func testCRLFNoteTitleIsItsFirstLine() throws {
        let board = try makeBoard("Notas")
        let note = try store.write(actor: user) { try $0.addNote(to: board.id, text: "Lista de compras\r\nleche\r\npan") }.value
        XCTAssertEqual(try store.displayTitle(of: note), "Lista de compras")
        XCTAssertEqual(try store.findCard("Lista de compras", in: board.id).id, note.id)
        XCTAssertEqual(MarkdownText.firstLineTitle("viejo\rMac"), "viejo")
        let lf = Item(boardId: board.id, kind: .note, content: .note("a\nb\nc"))
        let crlf = Item(boardId: board.id, kind: .note, content: .note("a\r\nb\r\nc"))
        XCTAssertEqual(crlf.estimatedHeight, lf.estimatedHeight)
        let md = try store.renderMarkdown(boardId: board.id)
        XCTAssertTrue(md.contains("**Lista de compras**"), md)
        XCTAssertFalse(md.contains("\r"), md)
    }

    func testCRLFMarkdownImportTitlesTheBoardWithTheFirstHeading() throws {
        let doc = "# Plan\r\n\r\n## Fase 1\r\n- tarea a\r\n- tarea b\r\n"
        XCTAssertEqual(MarkdownOutline.title(of: doc), "Plan")
        let result = try store.write(actor: agent) { try $0.importMarkdown(doc, boardId: nil, mode: .mindmap) }.value
        XCTAssertEqual(try store.requireBoard(result.boardId).title, "Plan")
        XCTAssertEqual(try store.items(in: result.boardId).compactMap(\.content.text).sorted(), ["Fase 1", "Plan", "tarea a", "tarea b"])
    }

    func testBoardTitlesRejectCarriageReturns() throws {
        XCTAssertThrowsError(try Writer.validateTitle("a\r\nb"))
        XCTAssertThrowsError(try Writer.validateTitle("a\rb"))
        XCTAssertEqual(Writer.sanitizeTitle("Plan\r\n\r\n## Fase"), "Plan  ## Fase")
        XCTAssertTrue(MarkdownText.wikiLinks(in: "[[a\r\nb]] [[c\rd]] [[ok]]").map(\.board) == ["ok"])
    }
}
