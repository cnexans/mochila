import XCTest
@testable import LienzoCore

final class ItemTests: LienzoTestCase {
    var board: Board!

    override func setUpWithError() throws {
        try super.setUpWithError()
        board = try makeBoard("Main")
    }

    func testAddNoteDefaults() throws {
        let n = try note(board.id, "# Hola **mundo**\n- [ ] tarea")
        XCTAssertEqual(n.kind, .note)
        XCTAssertEqual(n.x, 0); XCTAssertEqual(n.y, 0)
        XCTAssertEqual(n.w, 220)
        XCTAssertNil(n.h)
        XCTAssertEqual(n.version, 1)
        XCTAssertEqual(try store.displayTitle(of: n), "Hola mundo")
        XCTAssertGreaterThan(n.estimatedHeight, 40)
    }

    func testAddLinkAndYouTubeBecomesVideo() throws {
        let link = try store.write(actor: user) {
            try $0.addLink(to: self.board.id, url: "example.com/page",
                           metadata: LinkMetadata(url: "https://example.com/page", title: "Example", summary: "Sum", imageURL: "https://example.com/i.png", siteName: "Ex"))
        }.value
        XCTAssertEqual(link.kind, .link)
        XCTAssertEqual(link.content.url, "https://example.com/page")
        XCTAssertEqual(link.content.title, "Example")
        XCTAssertEqual(link.content.summary, "Sum")
        XCTAssertEqual(link.content.siteName, "Ex")

        let video = try store.write(actor: user) { try $0.addLink(to: self.board.id, url: "https://youtu.be/dQw4w9WgXcQ?t=10") }.value
        XCTAssertEqual(video.kind, .video)
        XCTAssertEqual(video.content.videoId, "dQw4w9WgXcQ")
        XCTAssertEqual(video.content.imageURL, YouTube.thumbnailURL("dQw4w9WgXcQ"))
        XCTAssertEqual(video.w, 320)

        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.addLink(to: self.board.id, url: "not a url") } }
        assertLienzoError(.invalid) {
            try self.store.write(actor: self.user) {
                try $0.addItem(to: self.board.id, NewItem(kind: .video, content: ItemContent(url: "https://vimeo.com/1")))
            }
        }
    }

    func testAddImageUsesAspectRatio() throws {
        let asset = try store.importAsset(data: pngData(width: 400, height: 200), originalName: "wide.png")
        let img = try store.write(actor: user) { try $0.addImage(to: self.board.id, assetId: asset.id) }.value
        XCTAssertEqual(img.w, 240)
        XCTAssertEqual(img.h, 120)
        XCTAssertEqual(try store.displayTitle(of: img), "wide.png")
        assertLienzoError(.notFound) { try self.store.write(actor: self.user) { try $0.addImage(to: self.board.id, assetId: "nope") } }
        // Resizing keeps the aspect ratio.
        let resized = try store.write(actor: user) { try $0.editItem(img.id, ItemPatch(w: 480)) }.value
        XCTAssertEqual(resized.h, 240)
    }

    func testRefCardValidation() throws {
        let other = try makeBoard("Other")
        let target = try note(other.id, "Target card")
        let ref = try store.write(actor: user) { try $0.addRef(to: self.board.id, targetBoardId: other.id, targetItemId: target.id) }.value
        XCTAssertEqual(try store.displayTitle(of: ref), "Other › Target card")
        assertLienzoError(.notFound) { try self.store.write(actor: self.user) { try $0.addRef(to: self.board.id, targetBoardId: "zzzzzzzzzz") } }
        assertLienzoError(.notFound) {
            try self.store.write(actor: self.user) { try $0.addRef(to: self.board.id, targetBoardId: other.id, targetItemId: "zzzzzzzzzz") }
        }
        assertLienzoError(.invalid) {
            try self.store.write(actor: self.user) { try $0.addItem(to: self.board.id, NewItem(kind: .board, content: ItemContent())) }
        }
    }

    func testEditRules() throws {
        let n = try note(board.id, "text")
        let edited = try store.write(actor: agent) { try $0.editItem(n.id, ItemPatch(text: "new text", color: .some(.yellow))) }.value
        XCTAssertEqual(edited.content.text, "new text")
        XCTAssertEqual(edited.color, .yellow)
        XCTAssertEqual(edited.version, 2)
        XCTAssertEqual(edited.updatedBy, agent)
        let cleared = try store.write(actor: user) { try $0.editItem(n.id, ItemPatch(color: .some(nil))) }.value
        XCTAssertNil(cleared.color)
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.editItem(n.id, ItemPatch(title: "x")) } }
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.editItem(n.id, ItemPatch(url: "https://a.com")) } }
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.editItem(n.id, ItemPatch(w: -5)) } }

        let col = try store.write(actor: user) { try $0.addColumn(to: self.board.id, title: "Col") }.value
        XCTAssertEqual(try store.write(actor: user) { try $0.editItem(col.id, ItemPatch(title: "Renamed")) }.value.content.title, "Renamed")
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.editItem(col.id, ItemPatch(text: "x")) } }

        // Editing a board card title renames the board.
        let child = try store.write(actor: user) { try $0.createBoard(title: "Child", parentId: self.board.id) }.value
        try store.write(actor: user) { try $0.editItem(child.card!.id, ItemPatch(title: "Hijo")) }
        XCTAssertEqual(try store.board(child.board.id)?.title, "Hijo")

        // Link URL change clears stale metadata.
        let link = try store.write(actor: user) {
            try $0.addLink(to: self.board.id, url: "https://a.com", metadata: LinkMetadata(url: "https://a.com", title: "A", summary: "S"))
        }.value
        let relinked = try store.write(actor: user) { try $0.editItem(link.id, ItemPatch(url: "https://b.com")) }.value
        XCTAssertNil(relinked.content.title)
        XCTAssertNil(relinked.content.summary)
        XCTAssertEqual(relinked.content.siteName, "b.com")

        let h = try store.write(actor: user) { try $0.editItem(n.id, ItemPatch(h: .some(300))) }.value
        XCTAssertEqual(h.h, 300)
        XCTAssertNil(try store.write(actor: user) { try $0.editItem(n.id, ItemPatch(h: .some(nil))) }.value.h)
    }

    func testMoveVariants() throws {
        let a = try note(board.id, "a", at: (0, 0))
        let b = try note(board.id, "b", at: (100, 50))
        let moved = try store.write(actor: user) { try $0.moveItems([a.id, b.id], to: .to(x: 500, y: 500)) }.value
        XCTAssertEqual(moved[0].x, 500); XCTAssertEqual(moved[0].y, 500)
        XCTAssertEqual(moved[1].x, 600); XCTAssertEqual(moved[1].y, 550)
        let by = try store.write(actor: user) { try $0.moveItems([a.id], to: .by(dx: -10, dy: 20)) }.value
        XCTAssertEqual(by[0].x, 490); XCTAssertEqual(by[0].y, 520)

        let anchor = try note(board.id, "anchor", at: (2000, 2000))
        let near = try store.write(actor: user) { try $0.moveItems([a.id], to: .near(itemId: anchor.id, direction: .right)) }.value[0]
        XCTAssertEqual(near.x, 2000 + anchor.w + Geometry.nearGap)
        XCTAssertEqual(near.y, 2000)
        let below = try store.write(actor: user) { try $0.moveItems([b.id], to: .near(itemId: anchor.id, direction: .below)) }.value[0]
        XCTAssertEqual(below.x, 2000)
        XCTAssertEqual(below.y, 2000 + anchor.estimatedHeight + Geometry.nearGap)

        let other = try makeBoard("Other")
        let c = try note(board.id, "c")
        try store.write(actor: user) { try $0.connect(from: c.id, to: anchor.id) }
        let cross = try store.write(actor: user) { try $0.moveItems([c.id], to: .board(boardId: other.id, placement: .auto)) }.value[0]
        XCTAssertEqual(cross.boardId, other.id)
        XCTAssertEqual(try store.connections(of: c.id).count, 0, "connections cannot span boards")
    }

    func testColumnMembershipAndOrdering() throws {
        let col = try store.write(actor: user) { try $0.addColumn(to: self.board.id, title: "Ideas", placement: .at(x: 0, y: 0)) }.value
        let n1 = try note(board.id, "one")
        let n2 = try note(board.id, "two")
        let n3 = try note(board.id, "three")
        try store.write(actor: user) { try $0.moveItems([n1.id, n2.id], to: .intoColumn(columnId: col.id, index: nil)) }
        try store.write(actor: user) { try $0.moveItems([n3.id], to: .intoColumn(columnId: col.id, index: 1)) }
        XCTAssertEqual(try store.columnChildren(col.id).map(\.id), [n1.id, n3.id, n2.id])
        try store.write(actor: user) { try $0.moveItems([n2.id], to: .intoColumn(columnId: col.id, index: 0)) }
        XCTAssertEqual(try store.columnChildren(col.id).map(\.id), [n2.id, n1.id, n3.id])
        // Add directly into a column.
        let n4 = try store.write(actor: user) { try $0.addNote(to: self.board.id, text: "four", columnId: col.id) }.value
        XCTAssertEqual(n4.parentItemId, col.id)
        XCTAssertEqual(try store.columnChildren(col.id).last?.id, n4.id)
        // Children positions are stacked under the column header.
        XCTAssertEqual(n4.x, col.x + Geometry.columnInset)
        XCTAssertGreaterThan(n4.y, col.y)
        // Nesting columns is rejected.
        let col2 = try store.write(actor: user) { try $0.addColumn(to: self.board.id, title: "Other") }.value
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.moveItems([col2.id], to: .intoColumn(columnId: col.id, index: nil)) } }
        // Out of the column.
        let out = try store.write(actor: user) { try $0.moveItems([n1.id], to: .outOfColumn) }.value[0]
        XCTAssertNil(out.parentItemId)
        XCTAssertEqual(try store.columnChildren(col.id).count, 3)
        // Frames: the column grows with its children; children are not separate frames.
        let frames = Geometry.frames(of: try store.items(in: board.id))
        XCTAssertNil(frames[n2.id])
        XCTAssertGreaterThan(frames[col.id]!.h, 120)
        // Deleting a column releases its cards.
        try store.write(actor: user) { try $0.delete([col.id]) }
        XCTAssertNil(try store.item(n2.id)?.parentItemId)
        XCTAssertNotNil(try store.item(n2.id))
    }

    func testDeleteItemCleansConnectionsAndLinks() throws {
        let a = try note(board.id, "a")
        let b = try note(board.id, "b")
        let c = try store.write(actor: user) { try $0.connect(from: a.id, to: b.id, label: "causa") }.value
        XCTAssertEqual(try store.outgoingLinks(fromItem: a.id).filter { $0.kind == .connection }.count, 1)
        let result = try store.write(actor: user) { try $0.delete([a.id]) }.value
        XCTAssertEqual(result.items, [a.id])
        XCTAssertEqual(result.connections, [c.id])
        XCTAssertNil(try store.connection(c.id))
        XCTAssertTrue(try store.outgoingLinks(fromItem: a.id).isEmpty)
        // Deleting an already-deleted id is a no-op; unknown ids fail.
        XCTAssertNoThrow(try store.write(actor: user) { try $0.delete([a.id]) })
        assertLienzoError(.notFound) { try self.store.write(actor: self.user) { try $0.delete(["zzzzzzzzzz"]) } }
    }

    func testDeleteBoardCardKeepsBoardUnlessRequested() throws {
        let child = try store.write(actor: user) { try $0.createBoard(title: "Child", parentId: self.board.id) }.value
        try store.write(actor: user) { try $0.delete([child.card!.id]) }
        XCTAssertNotNil(try store.board(child.board.id))
        let child2 = try store.write(actor: user) { try $0.createBoard(title: "Child2", parentId: self.board.id) }.value
        let r = try store.write(actor: user) { try $0.delete([child2.card!.id], withBoards: true) }.value
        XCTAssertEqual(r.boards, [child2.board.id])
        XCTAssertNil(try store.board(child2.board.id))
    }

    func testConnections() throws {
        let a = try note(board.id, "a")
        let b = try note(board.id, "b")
        let c1 = try store.write(actor: user) { try $0.connect(from: a.id, to: b.id, label: "x") }.value
        let c2 = try store.write(actor: user) { try $0.connect(from: a.id, to: b.id, label: "y", color: .red) }.value
        XCTAssertEqual(c1.id, c2.id, "duplicate connect updates the existing connection")
        XCTAssertEqual(c2.label, "y")
        XCTAssertEqual(c2.color, .red)
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.connect(from: a.id, to: a.id) } }
        let other = try makeBoard("Other")
        let z = try note(other.id, "z")
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.connect(from: a.id, to: z.id) } }
        let updated = try store.write(actor: user) { try $0.updateConnection(c1.id, ConnectionPatch(label: .some(nil), style: .some(.dashed))) }.value
        XCTAssertNil(updated.label)
        XCTAssertEqual(updated.style, .dashed)
        // disconnect by pair works in either direction
        let removed = try store.write(actor: user) { try $0.disconnect(from: b.id, to: a.id) }.value
        XCTAssertEqual(removed.map(\.id), [c1.id])
        assertLienzoError(.notFound) { try self.store.write(actor: self.user) { try $0.disconnect(from: a.id, to: b.id) } }
    }

    func testDuplicate() throws {
        let col = try store.write(actor: user) { try $0.addColumn(to: self.board.id, title: "Col") }.value
        let inCol = try store.write(actor: user) { try $0.addNote(to: self.board.id, text: "inside", columnId: col.id) }.value
        let a = try note(board.id, "a", at: (1000, 0))
        let b = try note(board.id, "b", at: (1400, 0))
        try store.write(actor: user) { try $0.connect(from: a.id, to: b.id, label: "l") }
        let copies = try store.write(actor: user) { try $0.duplicateItems([a.id, b.id, col.id]) }.value
        XCTAssertEqual(copies.count, 3)
        XCTAssertEqual(copies[0].x, 1030)
        XCTAssertEqual(try store.items(in: board.id).count, 8)
        let newConn = try store.connections(of: copies[0].id)
        XCTAssertEqual(newConn.count, 1)
        XCTAssertEqual(newConn[0].toId, copies[1].id)
        XCTAssertEqual(newConn[0].label, "l")
        let copiedChildren = try store.columnChildren(copies[2].id)
        XCTAssertEqual(copiedChildren.count, 1)
        XCTAssertNotEqual(copiedChildren[0].id, inCol.id)
    }
}
