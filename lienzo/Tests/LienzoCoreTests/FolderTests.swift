import XCTest
@testable import LienzoCore

/// Folders (schema v4): organization-only containers of boards and folders, and moving boards between the root,
/// folders and boards (docs/SPEC.md «Folders»).
final class FolderTests: LienzoTestCase {
    @discardableResult
    func makeFolder(_ title: String, parent: String? = nil, actor: String? = nil) throws -> Folder {
        try store.write(actor: actor ?? user) { try $0.createFolder(title: title, parentId: parent) }.value
    }

    func move(_ board: String, _ destination: BoardDestination, actor: String? = nil) throws -> Board {
        try store.write(actor: actor ?? user) { try $0.moveBoard(board, to: destination) }.value
    }

    func testAVersion3LibraryMigratesKeepingItsBoards() throws {
        let board = try makeBoard("Antes")
        store = nil
        let db = try LienzoStore(home: home).db
        try db.exec("DROP TABLE folders; DROP INDEX boards_folder; ALTER TABLE boards DROP COLUMN folder_id; PRAGMA user_version = 3;")
        store = try LienzoStore(home: home)
        store.postsNotifications = false
        XCTAssertEqual(try store.db.scalarInt("PRAGMA user_version"), 4)
        XCTAssertEqual(try store.board(board.id)?.title, "Antes")
        XCTAssertNil(try store.board(board.id)?.folderId)
        let f = try makeFolder("Nueva")
        XCTAssertEqual(try move(board.id, .folder(f.id)).folderId, f.id)
        XCTAssertEqual(try store.integrityCheck(), "ok")
    }

    func testCreateRenameAndListFoldersInTreeOrder() throws {
        let research = try makeFolder("Investigación")
        let papers = try makeFolder("Papers", parent: research.id)
        _ = try makeFolder("Archivo")
        let b = try store.write(actor: user) { try $0.createBoard(title: "Lecturas", folderId: papers.id) }.value
        XCTAssertNil(b.card, "a board in a folder has no board card")
        XCTAssertEqual(b.board.folderId, papers.id)
        try store.write(actor: user) { _ = try $0.renameFolder(papers.id, title: "Artículos") }
        let list = try store.folderList()
        XCTAssertEqual(list.map(\.path), ["/Archivo", "/Investigación", "/Investigación/Artículos"])
        XCTAssertEqual(list.map(\.depth), [0, 0, 1])
        XCTAssertEqual(list.first { $0.folder.id == research.id }?.folderCount, 1)
        XCTAssertEqual(list.first { $0.folder.id == papers.id }?.boardCount, 1)
        XCTAssertEqual(try store.boards(inFolder: papers.id).map(\.id), [b.board.id])
        XCTAssertEqual(try store.boards(inFolder: nil).map(\.id), [])
        // Folders are not part of board paths.
        XCTAssertEqual(try store.path(of: b.board.id), "/Lecturas")
        assertLienzoError(.invalid) { _ = try self.makeFolder("a/b") }
        assertLienzoError(.invalid) { _ = try self.makeFolder("  ") }
        assertLienzoError(.notFound) { _ = try self.makeFolder("x", parent: "nope222222") }
    }

    func testFolderChangesAreRecordedWithoutABoard() throws {
        let f = try makeFolder("Carpeta")
        let changes = try store.changes(since: 0)
        let change = try XCTUnwrap(changes.last)
        XCTAssertEqual(change.entity, .folder)
        XCTAssertEqual(change.entityId, f.id)
        XCTAssertNil(change.boardId)
        XCTAssertEqual(change.op, .create)
    }

    func testResolveFolderByPathIdPrefixAndTitle() throws {
        let a = try makeFolder("Investigación")
        let b = try makeFolder("Papers", parent: a.id)
        _ = try makeFolder("Papers")
        XCTAssertEqual(try store.resolveFolder("/investigación/papers").id, b.id)
        XCTAssertEqual(try store.resolveFolder(b.id).id, b.id)
        XCTAssertEqual(try store.resolveFolder(String(b.id.prefix(6))).id, b.id)
        XCTAssertEqual(try store.resolveFolder("Investigación").id, a.id)
        assertLienzoError(.ambiguous) { _ = try self.store.resolveFolder("Papers") }
        assertLienzoError(.notFound) { _ = try self.store.resolveFolder("/Nada") }
        assertLienzoError(.invalid) { _ = try self.store.resolveFolder("/") }
        XCTAssertNil(try store.resolveFolderParent("/"))
    }

    func testMovingAFolderIntoItselfOrADescendantIsACycle() throws {
        let a = try makeFolder("A")
        let b = try makeFolder("B", parent: a.id)
        let c = try makeFolder("C", parent: b.id)
        assertLienzoError(.cycle) { _ = try self.store.write(actor: self.user) { try $0.moveFolder(a.id, toParent: a.id) } }
        assertLienzoError(.cycle) { _ = try self.store.write(actor: self.user) { try $0.moveFolder(a.id, toParent: c.id) } }
        try store.write(actor: user) { _ = try $0.moveFolder(c.id, toParent: nil) }
        XCTAssertNil(try store.folder(c.id)?.parentId)
        try store.write(actor: user) { _ = try $0.moveFolder(a.id, toParent: c.id) }
        XCTAssertEqual(try store.folderPath(of: b.id), "/C/A/B")
    }

    func testMovingABoardBetweenTheRootAFolderAndABoard() throws {
        let folder = try makeFolder("Proyectos")
        let parent = try makeBoard("Padre")
        let board = try makeBoard("Hijo", parent: parent.id)
        XCTAssertEqual(try store.items(in: parent.id).filter { $0.kind == .board }.count, 1)

        // Board → folder: becomes top-level, its board card leaves the parent.
        let inFolder = try move(board.id, .folder(folder.id))
        XCTAssertNil(inFolder.parentId)
        XCTAssertEqual(inFolder.folderId, folder.id)
        XCTAssertEqual(try store.items(in: parent.id).filter { $0.kind == .board }.count, 0)
        XCTAssertEqual(try store.path(of: board.id), "/Hijo")

        // Folder → board: the folder is cleared and a board card appears on the new parent.
        let inBoard = try move(board.id, .board(parent.id))
        XCTAssertEqual(inBoard.parentId, parent.id)
        XCTAssertNil(inBoard.folderId)
        XCTAssertEqual(try store.items(in: parent.id).filter { $0.kind == .board }.count, 1)

        // Board → folder → root.
        _ = try move(board.id, .folder(folder.id))
        let atRoot = try move(board.id, .root)
        XCTAssertNil(atRoot.parentId)
        XCTAssertNil(atRoot.folderId)

        // A board cannot go into itself or a descendant; a folder target never makes a cycle.
        let grandchild = try makeBoard("Nieto", parent: board.id)
        assertLienzoError(.cycle) { _ = try self.move(board.id, .board(grandchild.id)) }
        assertLienzoError(.notFound) { _ = try self.move(board.id, .folder("nope222222")) }
        XCTAssertEqual(try store.integrityCheck(), "ok")
    }

    func testTheBoardCardAMoveRemovesIsNotInTheTrash() throws {
        let folder = try makeFolder("F")
        let parent = try makeBoard("Padre")
        let board = try makeBoard("Hijo", parent: parent.id)
        _ = try move(board.id, .folder(folder.id))
        XCTAssertEqual(try store.trashList(), [])
        _ = try move(board.id, .board(parent.id))
        _ = try move(board.id, .root)
        XCTAssertEqual(try store.trashList(), [])
        // Deleting the board itself still trashes it with its card, as one entry.
        _ = try move(board.id, .board(parent.id))
        try store.write(actor: user) { _ = try $0.deleteBoard(board.id) }
        XCTAssertEqual(try store.trashList().map(\.entity), [.board])
    }

    func testMoveBoardToParentNilKeepsTheFolderOfATopLevelBoard() throws {
        let folder = try makeFolder("F")
        let board = try store.write(actor: user) { try $0.createBoard(title: "B", folderId: folder.id) }.value.board
        let before = try store.latestSeq()
        let same = try store.write(actor: user) { try $0.moveBoard(board.id, toParent: nil) }.value
        XCTAssertEqual(same.folderId, folder.id)
        XCTAssertEqual(try store.latestSeq(), before, "no change recorded")
        assertLienzoError(.invalid) {
            _ = try self.store.write(actor: self.user) { try $0.createBoard(title: "X", parentId: board.id, folderId: folder.id) }
        }
    }

    func testMovingABoardIntoAFolderKeepsWikiLinksResolving() throws {
        let folder = try makeFolder("F")
        let parent = try makeBoard("Padre")
        let child = try makeBoard("Hijo", parent: parent.id)
        let other = try makeBoard("Otro")
        let n = try note(other.id, "ver [[/Padre/Hijo]]")
        _ = try move(child.id, .folder(folder.id))
        let text = try XCTUnwrap(store.item(n.id)?.content.text)
        XCTAssertFalse(text.contains("/Padre/Hijo"), "the path link was rewritten: \(text)")
        let resolved = try store.outgoingLinks(fromItem: n.id).filter { $0.kind == .wiki }.map(\.targetBoardId)
        XCTAssertEqual(resolved, [child.id])
    }

    func testDeleteFolderDeletesEverythingInsideAndUndoBringsItBack() throws {
        let top = try makeFolder("Top")
        let sub = try makeFolder("Sub", parent: top.id)
        let a = try store.write(actor: user) { try $0.createBoard(title: "A", folderId: top.id) }.value.board
        let b = try store.write(actor: user) { try $0.createBoard(title: "B", folderId: sub.id) }.value.board
        let child = try makeBoard("Hijo", parent: b.id)
        _ = try note(child.id, "nota")
        let outside = try makeBoard("Fuera")
        let result = try store.write(actor: user) { try $0.deleteFolder(top.id) }
        XCTAssertEqual(Set(result.value.folders), [top.id, sub.id])
        XCTAssertEqual(Set(result.value.boards), [a.id, b.id, child.id])
        XCTAssertEqual(result.value.items.count, 2, "the note and the board card of Hijo")
        XCTAssertNil(try store.folder(top.id))
        XCTAssertNil(try store.board(child.id))
        XCTAssertNotNil(try store.board(outside.id))

        let report = try store.write(actor: user) { try $0.undoBatch(try XCTUnwrap(result.batch?.id)) }.value
        XCTAssertEqual(report.conflicts, [])
        XCTAssertEqual(try store.folder(sub.id)?.parentId, top.id)
        XCTAssertEqual(try store.board(b.id)?.folderId, sub.id)
        XCTAssertEqual(try store.board(child.id)?.parentId, b.id)
        XCTAssertEqual(try store.items(in: child.id).count, 1)
        XCTAssertEqual(try store.integrityCheck(), "ok")
    }

    func testDeletedFolderIsOneTrashEntryAndRestoreReturnsItsContents() throws {
        let parent = try makeFolder("Padre")
        let folder = try makeFolder("Carpeta", parent: parent.id)
        let board = try store.write(actor: user) { try $0.createBoard(title: "Tablero", folderId: folder.id) }.value.board
        let child = try makeBoard("Hijo", parent: board.id)
        try store.write(actor: user) { _ = try $0.deleteFolder(folder.id) }
        let entries = try store.trashList()
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.entity, .folder)
        XCTAssertEqual(entry.entityId, folder.id)
        XCTAssertEqual(entry.parentId, parent.id)
        XCTAssertEqual(entry.title, "Carpeta")

        try store.write(actor: user) { _ = try $0.restoreTrash(entry.id) }
        XCTAssertEqual(try store.folder(folder.id)?.parentId, parent.id)
        XCTAssertEqual(try store.board(board.id)?.folderId, folder.id)
        XCTAssertEqual(try store.board(child.id)?.parentId, board.id)
        XCTAssertEqual(try store.items(in: board.id).filter { $0.kind == .board }.count, 1, "the board card of Hijo is back")
        XCTAssertEqual(try store.trashList(), [])
    }

    func testRestoringAFolderWhoseParentIsGoneGoesToTheRoot() throws {
        let parent = try makeFolder("Padre")
        let folder = try makeFolder("Carpeta", parent: parent.id)
        try store.write(actor: user) { _ = try $0.deleteFolder(folder.id) }
        try store.write(actor: user) { _ = try $0.deleteFolder(parent.id) }
        let entry = try XCTUnwrap(store.trashEntry(forEntity: folder.id))
        try store.write(actor: user) { _ = try $0.restoreTrash(entry.id) }
        XCTAssertNotNil(try store.folder(folder.id))
        XCTAssertNil(try store.folder(folder.id)?.parentId)
    }

    func testARestoredBoardReturnsToItsFolderOrToTheRootWhenTheFolderIsGone() throws {
        let folder = try makeFolder("F")
        let board = try store.write(actor: user) { try $0.createBoard(title: "B", folderId: folder.id) }.value.board
        try store.write(actor: user) { _ = try $0.deleteBoard(board.id) }
        let entry = try XCTUnwrap(store.trashEntry(forEntity: board.id))
        try store.write(actor: user) { _ = try $0.restoreTrash(entry.id) }
        XCTAssertEqual(try store.board(board.id)?.folderId, folder.id)

        try store.write(actor: user) { _ = try $0.deleteBoard(board.id) }
        try store.write(actor: user) { _ = try $0.deleteFolder(folder.id) }
        let again = try XCTUnwrap(store.trashEntry(forEntity: board.id))
        try store.write(actor: user) { _ = try $0.restoreTrash(again.id) }
        XCTAssertNotNil(try store.board(board.id))
        XCTAssertNil(try store.board(board.id)?.folderId)
    }

    func testUndoingAFolderCreationKeepsAFolderThatGotBoardsLater() throws {
        let created = try store.write(actor: user) { try $0.createFolder(title: "F") }
        let folder = created.value
        _ = try store.write(actor: user) { try $0.createBoard(title: "B", folderId: folder.id) }
        let report = try store.write(actor: user) { try $0.undoBatch(try XCTUnwrap(created.batch?.id)) }.value
        XCTAssertEqual(report.conflicts.map(\.entityId), [folder.id])
        XCTAssertNotNil(try store.folder(folder.id))
    }

    func testUndoingAMoveIntoAFolderWhoseFolderIsGoneLeavesTheBoardAtTheRoot() throws {
        let f1 = try makeFolder("Uno")
        let f2 = try makeFolder("Dos")
        let board = try store.write(actor: user) { try $0.createBoard(title: "B", folderId: f1.id) }.value.board
        let moved = try store.write(actor: user) { try $0.moveBoard(board.id, to: .folder(f2.id)) }
        // Uno goes away with nothing in it.
        try store.write(actor: user) { _ = try $0.deleteFolder(f1.id) }
        _ = try store.write(actor: user) { try $0.undoBatch(try XCTUnwrap(moved.batch?.id)) }
        XCTAssertNotNil(try store.board(board.id))
        XCTAssertNil(try store.board(board.id)?.folderId)
    }

    func testAgentsFollowTheBoardPermissionInsideAFolder() throws {
        let folder = try makeFolder("F", actor: agent)
        let board = try store.write(actor: user) { try $0.createBoard(title: "B", folderId: folder.id) }.value.board
        try store.write(actor: user) { _ = try $0.setPermission(board.id, .readonly) }
        assertLienzoError(.readonly) { _ = try self.store.write(actor: self.agent) { try $0.deleteFolder(folder.id) } }
        XCTAssertNotNil(try store.folder(folder.id), "the whole delete rolled back")
        assertLienzoError(.readonly) { _ = try self.move(board.id, .root, actor: self.agent) }
        try store.write(actor: agent) { _ = try $0.renameFolder(folder.id, title: "G") }
        XCTAssertEqual(try store.folder(folder.id)?.title, "G")
    }

    func testArchivesNeverCarryTheFolder() throws {
        let folder = try makeFolder("F")
        let board = try store.write(actor: user) { try $0.createBoard(title: "B", folderId: folder.id) }.value.board
        let archive = try store.exportArchive(boardId: board.id)
        XCTAssertNil(archive.boards.first?.folderId)
        var crafted = archive
        crafted.boards[0].folderId = folder.id
        let imported = try store.write(actor: user) { try $0.importArchive(crafted, parentId: nil) }.value
        XCTAssertNil(try store.board(imported.rootBoardId)?.folderId)
    }

    func testAFolderChangeAloneMarksNoBoardDirtyForSync() throws {
        let folder = try makeFolder("F")
        let board = try makeBoard("B")
        try store.db.run("UPDATE sync_tracking SET enabled = 1 WHERE id = 1")
        try store.db.run("DELETE FROM sync_dirty")
        _ = try move(board.id, .folder(folder.id))
        XCTAssertEqual(try store.db.scalarInt("SELECT COUNT(*) FROM sync_dirty"), 0)
        try store.write(actor: user) { _ = try $0.renameBoard(board.id, title: "C") }
        XCTAssertEqual(try store.db.scalarInt("SELECT COUNT(*) FROM sync_dirty"), 1)
    }
}
