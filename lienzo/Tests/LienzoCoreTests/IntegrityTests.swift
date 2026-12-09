import XCTest
@testable import LienzoCore

/// Referential integrity of undo, moves, permissions, wiki links and imports (review round 1).
final class IntegrityTests: LienzoTestCase {
    // MARK: Undo

    func testUndoRemovingCardAlsoRemovesConnectionMadeLater() throws {
        let a = try makeBoard("A")
        let mine = try note(a.id, "user card")
        let agentWrite = try store.write(actor: agent) { try $0.addNote(to: a.id, text: "agent card") }
        let conn = try store.write(actor: user) { try $0.connect(from: mine.id, to: agentWrite.value.id) }.value

        let report = try store.write(actor: user) { try $0.undoBatch(agentWrite.batch!.id) }
        XCTAssertNil(try store.item(agentWrite.value.id))
        XCTAssertNil(try store.connection(conn.id), "a connection cannot outlive its endpoint")
        XCTAssertEqual(report.value.cascaded, [EntityRef(entity: .connection, id: conn.id)])
        XCTAssertTrue(try store.backlinks(to: .item(mine)).isEmpty)
        XCTAssertEqual(try store.list(board: a.id).first { $0.id == mine.id }?.outConnections, 0)

        // Redo (undo of the undo) brings both back.
        _ = try store.write(actor: user) { try $0.undoBatch(report.batch!.id) }
        XCTAssertNotNil(try store.item(agentWrite.value.id))
        XCTAssertNotNil(try store.connection(conn.id))
    }

    func testUndoKeepsBoardHoldingLaterWork() throws {
        let a = try makeBoard("A")
        let created = try store.write(actor: agent) { try $0.createBoard(title: "Sub", parentId: a.id) }
        let sub = created.value.board
        let work = try note(sub.id, "user work")

        let report = try store.write(actor: user) { try $0.undoBatch(created.batch!.id) }.value
        XCTAssertNotNil(try store.board(sub.id), "the board with the user's card stays")
        XCTAssertNotNil(try store.item(created.value.card!.id), "its board card stays too")
        XCTAssertNotNil(try store.item(work.id))
        XCTAssertEqual(Set(report.conflicts.map(\.entityId)), [sub.id, created.value.card!.id])
        XCTAssertEqual(report.status, .applied, "nothing was restored")
        XCTAssertEqual(try store.resolveItem(work.id).boardId, sub.id)
    }

    func testUndoRemovesBoardWhenOnlyItsOwnCardsRemain() throws {
        let a = try makeBoard("A")
        let created = try store.write(actor: agent) { w -> BoardCreation in
            let c = try w.createBoard(title: "Sub", parentId: a.id)
            try w.addNote(to: c.board.id, text: "agent note")
            return c
        }
        let report = try store.write(actor: user) { try $0.undoBatch(created.batch!.id) }.value
        XCTAssertTrue(report.conflicts.isEmpty)
        XCTAssertNil(try store.board(created.value.board.id))
        XCTAssertNil(try store.item(created.value.card!.id))
    }

    func testUndoDoesNotRestoreCardOnDeletedBoard() throws {
        let b = try makeBoard("B")
        let n = try note(b.id, "N")
        let rm = try store.write(actor: agent) { try $0.delete([n.id]) }
        _ = try store.write(actor: user) { try $0.deleteBoard(b.id) }
        let report = try store.write(actor: user) { try $0.undoBatch(rm.batch!.id) }.value
        XCTAssertNil(try store.item(n.id))
        XCTAssertEqual(report.conflicts.map(\.entityId), [n.id])
        XCTAssertTrue(report.conflicts[0].reason.contains("board no longer exists"))
    }

    func testUndoDoesNotRestoreConnectionToDeletedCard() throws {
        let b = try makeBoard("B")
        let x = try note(b.id, "X"), y = try note(b.id, "Y")
        let c = try store.write(actor: user) { try $0.connect(from: x.id, to: y.id) }.value
        let disc = try store.write(actor: agent) { try $0.disconnect(c.id) }
        _ = try store.write(actor: user) { try $0.delete([y.id]) }
        let report = try store.write(actor: user) { try $0.undoBatch(disc.batch!.id) }.value
        XCTAssertNil(try store.connection(c.id))
        XCTAssertEqual(report.conflicts.map(\.entityId), [c.id])
    }

    func testUndoDoesNotRestoreBoardUnderDeletedParent() throws {
        let p = try makeBoard("P")
        let child = try makeBoard("C", parent: p.id)
        let rm = try store.write(actor: agent) { try $0.deleteBoard(child.id) }
        _ = try store.write(actor: user) { try $0.deleteBoard(p.id) }
        let report = try store.write(actor: user) { try $0.undoBatch(rm.batch!.id) }.value
        XCTAssertNil(try store.board(child.id))
        XCTAssertTrue(report.conflicts.contains { $0.entityId == child.id })
        XCTAssertTrue(try store.boardList().isEmpty)
    }

    // MARK: Permissions

    func testAgentCanTightenButNotRelaxPermission() throws {
        let b = try makeBoard("Roadmap")
        _ = try store.write(actor: agent) { try $0.setPermission(b.id, .confirm) }
        assertLienzoError(.readonly) { _ = try self.store.write(actor: self.agent) { try $0.setPermission(b.id, .free) } }
        XCTAssertEqual(try store.board(b.id)?.permission, .confirm)
        let later = try store.write(actor: agent) { try $0.addNote(to: b.id, text: "still pending") }
        XCTAssertEqual(later.batch?.status, .pending)
        _ = try store.write(actor: user) { try $0.setPermission(b.id, .free) }
        XCTAssertEqual(try store.board(b.id)?.permission, .free)
        assertLienzoError(.readonly) { _ = try self.store.write(actor: self.agent) { try $0.acceptBatch(later.batch!.id) } }
    }

    // MARK: Moves

    func testMovingColumnKeepsConnectionsAmongTravellingCards() throws {
        let a = try makeBoard("A"), b = try makeBoard("B")
        let ids = try store.write(actor: user) { w -> [String] in
            let col = try w.addColumn(to: a.id, title: "Col")
            let x = try w.addNote(to: a.id, text: "x", columnId: col.id)
            let y = try w.addNote(to: a.id, text: "y", columnId: col.id)
            let stay = try w.addNote(to: a.id, text: "stay")
            try w.connect(from: x.id, to: y.id, label: "keep")
            try w.connect(from: col.id, to: x.id)
            try w.connect(from: stay.id, to: y.id)
            return [col.id, x.id, y.id, stay.id]
        }.value
        _ = try store.write(actor: user) { try $0.moveItems([ids[0]], to: .board(boardId: b.id, placement: .auto)) }
        let moved = try store.connections(in: b.id)
        XCTAssertEqual(moved.count, 2)
        XCTAssertEqual(moved.first { $0.fromId == ids[1] }?.label, "keep")
        XCTAssertTrue(try store.connections(in: a.id).isEmpty, "the connection to the card left behind is gone")
        let col = try store.requireItem(ids[0]), x = try store.requireItem(ids[1])
        XCTAssertEqual(x.boardId, b.id)
        XCTAssertEqual(x.parentItemId, col.id)
        XCTAssertEqual(x.x, col.x + Geometry.columnInset, "children keep their place in the column")
    }

    func testRefCardFollowsTargetCardToAnotherBoard() throws {
        let b = try makeBoard("B"), d = try makeBoard("D"), s = try makeBoard("S")
        let x = try note(b.id, "Xcard")
        let ref = try store.write(actor: user) { try $0.addRef(to: s.id, targetBoardId: b.id, targetItemId: x.id) }.value
        _ = try store.write(actor: user) { try $0.setPermission(s.id, .readonly) }
        _ = try store.write(actor: agent) { try $0.moveItems([x.id], to: .board(boardId: d.id, placement: .auto)) }
        let updated = try store.requireItem(ref.id)
        XCTAssertEqual(updated.content.linkedBoardId, d.id)
        XCTAssertEqual(try store.displayTitle(of: updated), "D › Xcard")
        XCTAssertEqual(try store.backlinks(to: .item(try store.requireItem(x.id))).map(\.sourceItemId), [ref.id])
    }

    func testWikiIndexFollowsReparentAndCardMoves() throws {
        let a = try makeBoard("A"), c = try makeBoard("C"), dBoard = try makeBoard("D")
        let bBoard = try makeBoard("B", parent: a.id)
        let notes = try makeBoard("Notes")
        let w1 = try note(notes.id, "[[/A/B]]")
        let w3 = try note(notes.id, "[[/C/B]]")
        XCTAssertEqual(try store.backlinks(to: .board(bBoard)).filter { $0.kind == .wiki }.map(\.sourceItemId), [w1.id])
        _ = try store.write(actor: user) { try $0.moveBoard(bBoard.id, toParent: c.id) }
        // The link that pointed at B is rewritten to its new path; the one that was dangling now resolves too.
        XCTAssertEqual(try store.requireItem(w1.id).content.text, "[[/C/B]]")
        XCTAssertEqual(Set(try store.backlinks(to: .board(try store.requireBoard(bBoard.id))).filter { $0.kind == .wiki }.map(\.sourceItemId)),
                       [w1.id, w3.id])

        let target = try note(c.id, "Target card")
        let w4 = try note(notes.id, "see [[C#Target card]]")
        let deep = try note(notes.id, "lienzo://b/\(c.id)#\(target.id)")
        XCTAssertEqual(Set(try store.backlinks(to: .item(target)).map(\.sourceItemId)), [w4.id, deep.id])
        _ = try store.write(actor: user) { try $0.moveItems([target.id], to: .board(boardId: dBoard.id, placement: .auto)) }
        // `[[C#Target card]]` follows the card to D; the deep link still names board C and no longer resolves.
        XCTAssertEqual(try store.requireItem(w4.id).content.text, "see [[D#Target card]]")
        XCTAssertEqual(try store.backlinks(to: .item(try store.requireItem(target.id))).map(\.sourceItemId), [w4.id])
    }

    // MARK: Cards

    func testEditingLinkURLToYouTubeMakesAVideoCard() throws {
        let b = try makeBoard("B")
        let link = try store.write(actor: user) { try $0.addLink(to: b.id, url: "https://example.com", title: "Ex") }.value
        XCTAssertEqual(link.kind, .link)
        let v = try store.write(actor: user) {
            try $0.editItem(link.id, ItemPatch(url: "https://youtube.com/watch?v=dQw4w9WgXcQ"))
        }.value
        XCTAssertEqual(v.kind, .video)
        XCTAssertEqual(v.content.videoId, "dQw4w9WgXcQ")
        XCTAssertEqual(v.content.imageURL, YouTube.thumbnailURL("dQw4w9WgXcQ"))
        XCTAssertNil(v.content.title)
        XCTAssertEqual(v.w, ItemKind.video.defaultWidth)
    }

    func testExtremeCoordinatesAreRejectedAndPlacementStaysSafe() throws {
        let b = try makeBoard("B")
        let n = try note(b.id, "x")
        assertLienzoError(.invalid) { _ = try self.store.write(actor: self.agent) { try $0.moveItems([n.id], to: .to(x: 1e300, y: 1e300)) } }
        assertLienzoError(.invalid) { _ = try self.store.write(actor: self.agent) { try $0.editItem(n.id, ItemPatch(x: .infinity)) } }
        assertLienzoError(.invalid) { _ = try self.store.write(actor: self.agent) { try $0.moveItems([n.id], to: .by(dx: 1e308, dy: 1e308)) } }
        assertLienzoError(.invalid) { _ = try self.store.write(actor: self.agent) { try $0.editItem(n.id, ItemPatch(h: .some(.infinity))) } }
        assertLienzoError(.invalid) { _ = try self.store.write(actor: self.agent) { try $0.addNote(to: b.id, text: "far", placement: .at(x: 0, y: 2e7)) } }

        // Legacy data with absurd positions must not trap or hang the grid scan.
        let occupied = [Rect(x: 0, y: 0, w: 220, h: 100), Rect(x: 1e300, y: 1e300, w: 1e300, h: 100)]
        let slot = Geometry.findSlot(w: 220, h: 100, occupied: occupied)
        XCTAssertTrue(slot.x.isFinite && slot.y.isFinite)
        let wide = [Rect(x: 0, y: 0, w: 1e17, h: 100)]
        _ = Geometry.findSlot(w: 220, h: 100, occupied: wide)
    }

    func testPlanIntegersOutOfRangeAreInvalid() throws {
        _ = try makeBoard("A")
        let plan = try Plan.parse(Data(#"[{"op":"add","text":"x","ref":"a"},{"op":"edit","id":"$a","z":1e30}]"#.utf8))
        assertLienzoError(.invalid) { _ = try self.store.apply(plan, board: "A", actor: self.agent) }
        let col = try Plan.parse(Data(#"[{"op":"add","kind":"column","title":"C","ref":"c"},{"op":"add","text":"x","in":"$c","index":1e300}]"#.utf8))
        assertLienzoError(.invalid) { _ = try self.store.apply(col, board: "A", actor: self.agent) }
        XCTAssertTrue(try store.items(in: try store.resolveBoard("A").id).isEmpty)
    }

    func testMarkdownBlankLinesHaveNoTrailingSpace() throws {
        let b = try makeBoard("B")
        _ = try note(b.id, "Proyecto Alfa\n\nIntro paragraph.")
        let md = try store.renderMarkdown(boardId: b.id)
        XCTAssertTrue(md.contains("  >\n  > Intro paragraph."), md)
        XCTAssertFalse(md.contains("  > \n"))
    }

    // MARK: Import

    func testImportRemapsDeepLinksInsideTheArchive() throws {
        let root = try makeBoard("Root")
        let inner = try makeBoard("Inner", parent: root.id)
        let card = try note(inner.id, "Card")
        let outside = try makeBoard("Outside")
        let n = try note(root.id, "see lienzo://b/\(inner.id)#\(card.id) and lienzo://b/\(outside.id)")
        let archive = try store.exportArchive(boardId: root.id, withChildren: true)
        let result = try store.write(actor: user) { try $0.importArchive(archive, parentId: nil) }.value
        let copy = try store.requireItem(result.idMap[n.id]!)
        let newInner = result.idMap[inner.id]!, newCard = result.idMap[card.id]!
        XCTAssertEqual(copy.content.text, "see lienzo://b/\(newInner)#\(newCard) and lienzo://b/\(outside.id)")
        XCTAssertEqual(Set(try store.outgoingLinks(fromItem: copy.id).compactMap(\.targetItemId)), [newCard])
    }

    func testImportAttachesParentCyclesToTheImportedRoot() throws {
        func board(_ id: String, _ title: String, _ parent: String?) -> Board {
            var b = Board(title: title, parentId: parent, updatedBy: user)
            b.id = id
            return b
        }
        let archive = LienzoArchive(root: "rrrrrrrrrr", boards: [board("rrrrrrrrrr", "R", nil), board("aaaaaaaaaa", "A", "bbbbbbbbbb"),
                                                                board("bbbbbbbbbb", "B", "aaaaaaaaaa")],
                                    items: [], connections: [], assets: [])
        let result = try store.write(actor: user) { try $0.importArchive(archive, parentId: nil) }.value
        let list = try store.boardList()
        XCTAssertEqual(list.map(\.path).sorted(), ["/R", "/R/A", "/R/B"])
        XCTAssertEqual(try store.board(result.idMap["aaaaaaaaaa"]!)?.parentId, result.rootBoardId)
    }

    // MARK: URLs

    func testOpaqueSchemesAreKept() {
        XCTAssertEqual(URLTools.normalize("mailto:a@b.c"), "mailto:a@b.c")
        XCTAssertEqual(URLTools.normalize("example.com:8080/x"), "https://example.com:8080/x")
        XCTAssertEqual(URLTools.normalize("example.com"), "https://example.com")
        XCTAssertNil(URLTools.normalize("localhost:8080"))
        XCTAssertFalse(URLTools.looksLikeURL("mailto:a@b.c"))
    }

    func testImagesInColumnsStackAtTheirScaledHeight() {
        let column = Item(boardId: "b", kind: .column, x: 0, y: 0, w: 300)
        let image = Item(boardId: "b", kind: .image, w: 400, h: 300)
        let note = Item(boardId: "b", kind: .note, w: 280)
        XCTAssertEqual(Geometry.columnInnerWidth(column), 276)
        XCTAssertEqual(Geometry.childHeight(image, in: column), 207)
        XCTAssertEqual(Geometry.childHeight(note, in: column), note.estimatedHeight)
        XCTAssertEqual(Geometry.columnHeight(column, children: [image, note]),
                       Geometry.columnHeader + 207 + note.estimatedHeight + 2 * Geometry.columnSpacing + Geometry.columnInset)
    }
}
