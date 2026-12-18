import XCTest
@testable import LienzoCore

final class StoreTests: LienzoTestCase {
    func testLibraryLayoutAndPragmas() throws {
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("lienzo.sqlite").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("assets").path))
        XCTAssertEqual(store.db.userVersion, LienzoVersion.schema)
        let mode = try store.db.query("PRAGMA journal_mode").first?.string("journal_mode")
        XCTAssertEqual(mode, "wal")
        XCTAssertEqual(try store.integrityCheck(), "ok")
        // Reopening does not re-run migrations or lose data.
        try makeBoard("Persisted")
        let again = try secondStore()
        XCTAssertEqual(try again.boards().map(\.title), ["Persisted"])
    }

    func testLibraryLocationResolution() {
        let env = LibraryLocation.resolve(environment: ["LIENZO_HOME": "/tmp/xyz-lienzo"])
        XCTAssertEqual(env.root.path, "/tmp/xyz-lienzo")
        XCTAssertEqual(env.databaseURL.lastPathComponent, "lienzo.sqlite")
        XCTAssertEqual(env.assetURL("abc").path, "/tmp/xyz-lienzo/assets/abc")
        let def = LibraryLocation.resolve(environment: [:])
        XCTAssertTrue(def.root.path.hasSuffix("Library/Application Support/Lienzo"))
        XCTAssertEqual(LibraryLocation.resolve(home: "/tmp/other").root.path, "/tmp/other")
    }

    func testIDsAndActors() {
        let ids = (0..<1000).map { _ in IDGenerator.make() }
        XCTAssertEqual(Set(ids).count, 1000)
        for id in ids.prefix(50) {
            XCTAssertEqual(id.count, 10)
            XCTAssertTrue(IDGenerator.isID(id))
            XCTAssertFalse(id.contains("l") || id.contains("o") || id.contains("0") || id.contains("1"))
        }
        XCTAssertTrue(IDGenerator.isPrefix("abcd"))
        XCTAssertFalse(IDGenerator.isPrefix("abc"))
        XCTAssertFalse(Actor.isAgent("user"))
        XCTAssertFalse(Actor.isAgent("user:carla"))
        XCTAssertTrue(Actor.isAgent("agent:cli"))
        XCTAssertFalse(Actor.isAgent("sync:0123456789ab"), "synced edits are not agent presence")
        XCTAssertEqual(Actor.normalize("claude"), "agent:claude")
        XCTAssertEqual(Actor.normalize(nil), "agent:cli")
        XCTAssertEqual(Actor.normalize("user"), "user")
        XCTAssertEqual(Actor.displayName("agent:claude-code"), "claude-code")
    }

    func testCreateChildBoardCreatesCardAndPath() throws {
        let root = try makeBoard("Investigación")
        let r = try store.write(actor: agent, intent: "new child") { try $0.createBoard(title: "Lanzamiento Q1", parentId: root.id) }
        let child = r.value.board
        XCTAssertEqual(child.parentId, root.id)
        let card = try XCTUnwrap(r.value.card)
        XCTAssertEqual(card.kind, .board)
        XCTAssertEqual(card.boardId, root.id)
        XCTAssertEqual(card.content.linkedBoardId, child.id)
        XCTAssertEqual(try store.path(of: child.id), "/Investigación/Lanzamiento Q1")
        XCTAssertEqual(try store.displayTitle(of: card), "Lanzamiento Q1")
        XCTAssertEqual(r.batch?.actor, agent)
        XCTAssertEqual(r.batch?.intent, "new child")
        XCTAssertEqual(r.batch?.status, .applied)
        XCTAssertEqual(r.changeCount, 2)
        let list = try store.boardList()
        XCTAssertEqual(list.map(\.path), ["/Investigación", "/Investigación/Lanzamiento Q1"])
        XCTAssertEqual(list[0].itemCount, 1)
        XCTAssertEqual(list[0].childCount, 1)
        XCTAssertEqual(list[1].depth, 1)
        // child link indexed via the card
        let links = try store.incomingLinks(toBoard: child.id)
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links[0].kind, .child)
        XCTAssertEqual(links[0].sourceItemId, card.id)
    }

    func testBoardTitleValidation() throws {
        assertLienzoError(.invalid) { try self.makeBoard("  ") }
        assertLienzoError(.invalid) { try self.makeBoard("a/b") }
        let b = try makeBoard("Ok")
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.renameBoard(b.id, title: "") } }
    }

    func testRenameAndVersioning() throws {
        let b = try makeBoard("Old")
        XCTAssertEqual(b.version, 1)
        let renamed = try store.write(actor: agent) { try $0.renameBoard(b.id, title: "New") }.value
        XCTAssertEqual(renamed.version, 2)
        XCTAssertEqual(renamed.updatedBy, agent)
        // No-op writes record nothing.
        let noop = try store.write(actor: agent) { try $0.renameBoard(b.id, title: "New") }
        XCTAssertEqual(noop.changeCount, 0)
        XCTAssertNil(noop.batch)
        XCTAssertEqual(try store.board(b.id)?.version, 2)
    }

    func testDeleteBoardCascadesAndRemovesCard() throws {
        let root = try makeBoard("Root")
        let child = try makeBoard("Child", parent: root.id)
        let grandchild = try makeBoard("Grand", parent: child.id)
        let n1 = try note(child.id, "in child")
        let n2 = try note(child.id, "other")
        try store.write(actor: user) { try $0.connect(from: n1.id, to: n2.id) }
        let other = try makeBoard("Other")
        let ref = try store.write(actor: user) { try $0.addRef(to: other.id, targetBoardId: child.id) }.value

        let result = try store.write(actor: user) { try $0.deleteBoard(child.id) }.value
        XCTAssertEqual(Set(result.boards), [child.id, grandchild.id])
        XCTAssertTrue(result.items.contains(n1.id))
        XCTAssertEqual(result.connections.count, 1)
        XCTAssertNil(try store.board(child.id))
        XCTAssertNil(try store.board(grandchild.id))
        XCTAssertNotNil(try store.board(child.id, includeDeleted: true))
        XCTAssertEqual(try store.items(in: root.id).count, 0, "board card in parent is deleted")
        XCTAssertNotNil(try store.item(ref.id), "ref cards elsewhere are kept")
        XCTAssertEqual(try store.boardList().map(\.board.title), ["Other", "Root"])
    }

    func testMoveBoardRejectsCycles() throws {
        let a = try makeBoard("A")
        let b = try makeBoard("B", parent: a.id)
        let c = try makeBoard("C", parent: b.id)
        assertLienzoError(.cycle) { try self.store.write(actor: self.user) { try $0.moveBoard(a.id, toParent: c.id) } }
        assertLienzoError(.cycle) { try self.store.write(actor: self.user) { try $0.moveBoard(a.id, toParent: a.id) } }
        assertLienzoError(.cycle) { try self.store.write(actor: self.user) { try $0.moveBoard(b.id, toParent: c.id) } }
        // Nothing changed.
        XCTAssertEqual(try store.board(a.id)?.parentId, nil)
        XCTAssertEqual(try store.board(b.id)?.version, 1)
    }

    func testMoveBoardMovesCard() throws {
        let a = try makeBoard("A")
        let x = try makeBoard("X")
        let b = try makeBoard("B", parent: a.id)
        try store.write(actor: user) { try $0.moveBoard(b.id, toParent: x.id) }
        XCTAssertEqual(try store.board(b.id)?.parentId, x.id)
        XCTAssertEqual(try store.items(in: a.id).count, 0)
        let cards = try store.items(in: x.id)
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].content.linkedBoardId, b.id)
        XCTAssertEqual(try store.path(of: b.id), "/X/B")
        // To root: card removed.
        try store.write(actor: user) { try $0.moveBoard(b.id, toParent: nil) }
        XCTAssertNil(try store.board(b.id)?.parentId)
        XCTAssertEqual(try store.items(in: x.id).count, 0)
        XCTAssertEqual(try store.incomingLinks(toBoard: b.id).count, 0)
        // Back under A: a card is created.
        try store.write(actor: user) { try $0.moveBoard(b.id, toParent: a.id) }
        XCTAssertEqual(try store.items(in: a.id).first?.content.linkedBoardId, b.id)
    }

    func testFailedWriteRollsBackEverything() throws {
        let b = try makeBoard("B")
        XCTAssertThrowsError(try store.write(actor: user) { w in
            try w.addNote(to: b.id, text: "first")
            try w.addNote(to: "missing-board", text: "boom")
        })
        XCTAssertEqual(try store.items(in: b.id).count, 0)
        XCTAssertEqual(try store.batches().count, 1, "only the board creation batch exists")
    }

    func testNestedWriteJoinsOuterBatch() throws {
        let b = try makeBoard("B")
        let r = try store.write(actor: agent, intent: "outer") { w -> Int in
            try w.addNote(to: b.id, text: "1")
            try self.store.write(actor: self.agent) { try $0.addNote(to: b.id, text: "2") }
            return w.recordedChangeCount
        }
        XCTAssertEqual(r.value, 2)
        XCTAssertEqual(r.changeCount, 2)
        XCTAssertEqual(try store.changes(inBatch: r.batch!.id).count, 2)
    }
}
