import LienzoCore
import XCTest

/// Folders and moving boards from the sidebar (docs/SPEC.md «Folders»): the shared AppModel logic the Mac and
/// iPad sidebars call (rows, context menus, «Mover a…», drag and drop).
@MainActor
final class FolderSidebarTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
        try await super.tearDown()
    }

    private var app: AppModel { harness.app }
    private var store: LienzoStore { harness.store }

    private func folder(_ title: String, parent: String? = nil) throws -> Folder {
        let f = try store.write(actor: Actor.user) { try $0.createFolder(title: title, parentId: parent) }.value
        app.library.refreshBoardList()
        return f
    }

    func testCreateRenameFolderAndBoardInside() throws {
        harness.start()
        app.createFolder(parentId: nil)
        let id = try XCTUnwrap(app.sidebarRenamingFolderId)
        XCTAssertEqual(app.library.folderEntry(id)?.folder.title, "Nueva carpeta")
        app.createFolder(parentId: nil)
        XCTAssertEqual(app.library.folderList.map(\.folder.title), ["Nueva carpeta", "Nueva carpeta 2"])
        app.renameFolder(id, to: "  Investigación ")
        XCTAssertEqual(app.library.folderEntry(id)?.folder.title, "Investigación")
        app.renameFolder(id, to: "a/b")
        XCTAssertEqual(app.statusMessage?.text, "Los nombres de carpeta no pueden contener «/»")

        app.createBoard(inFolder: id)
        let board = try XCTUnwrap(app.navigation.currentBoardId)
        XCTAssertEqual(app.sidebarRenamingId, board)
        XCTAssertEqual(app.library.entry(board)?.board.folderId, id)
        XCTAssertEqual(app.library.undoStack.undoTitle, "Nuevo tablero")
    }

    func testLibraryTreeListsFoldersFirstAndNestsBoards() throws {
        let research = try folder("Investigación")
        let papers = try folder("Papers", parent: research.id)
        let top = try harness.makeBoard("Afuera")
        let inside = try store.write(actor: Actor.user) { try $0.createBoard(title: "Lecturas", folderId: papers.id) }.value.board
        let child = try harness.makeBoard("Capítulo", parent: inside.id)
        app.library.refreshBoardList()

        let tree = app.libraryTree
        XCTAssertEqual(tree.map(\.title), ["Investigación", "Afuera"])
        XCTAssertEqual(tree[0].children.map(\.title), ["Papers"])
        XCTAssertEqual(tree[0].children[0].children.map(\.item), [.board(inside.id)])
        XCTAssertEqual(tree[0].children[0].children[0].children.map(\.item), [.board(child.id)])
        XCTAssertEqual(tree[1].item, .board(top.id))
        XCTAssertEqual(Set(app.sidebarExpansionIds(forBoard: child.id)),
                       [inside.id, "folder:" + papers.id, "folder:" + research.id])
    }

    func testMoveBoardIntoFolderBoardAndRoot() throws {
        let f = try folder("Proyectos")
        let parent = try harness.makeBoard("Padre")
        let child = try harness.makeBoard("Hijo", parent: parent.id)
        harness.open(parent)
        XCTAssertEqual(app.document.items.filter { $0.kind == .board }.count, 1)

        XCTAssertTrue(app.move(.board(child.id), to: .folder(f.id)))
        XCTAssertNil(try store.board(child.id)?.parentId)
        XCTAssertEqual(try store.board(child.id)?.folderId, f.id)
        XCTAssertEqual(app.document.items.filter { $0.kind == .board }.count, 0, "the board card left the parent")
        XCTAssertEqual(app.library.undoStack.undoTitle, "Mover tablero")
        XCTAssertEqual(app.currentDestination(of: .board(child.id)), .folder(f.id))

        XCTAssertTrue(app.move(.board(child.id), to: .board(parent.id)))
        XCTAssertEqual(try store.board(child.id)?.parentId, parent.id)
        XCTAssertNil(try store.board(child.id)?.folderId)
        XCTAssertTrue(app.move(.board(child.id), to: .root))
        XCTAssertEqual(app.currentDestination(of: .board(child.id)), .root)
        XCTAssertFalse(app.move(.board(child.id), to: .root), "already there: nothing to do")

        app.undo()
        XCTAssertEqual(try store.board(child.id)?.parentId, parent.id)
    }

    func testCyclesAreRejectedWithAMessage() throws {
        let a = try folder("A")
        let b = try folder("B", parent: a.id)
        XCTAssertFalse(app.move(.folder(a.id), to: .folder(b.id)))
        XCTAssertEqual(app.statusMessage?.text, "No se puede mover «A» dentro de sí mismo")
        XCTAssertEqual(try store.folder(a.id)?.parentId, nil)

        let parent = try harness.makeBoard("Padre")
        let child = try harness.makeBoard("Hijo", parent: parent.id)
        XCTAssertFalse(app.move(.board(parent.id), to: .board(child.id)))
        XCTAssertEqual(app.statusMessage?.text, "No se puede mover «Padre» dentro de sí mismo")
        XCTAssertFalse(app.move(.folder(a.id), to: .board(parent.id)))
        XCTAssertTrue(app.move(.folder(b.id), to: .root))
        XCTAssertNil(try store.folder(b.id)?.parentId)
    }

    func testMoveToDestinationsDisableTheItemItsInsideAndItsContainer() throws {
        let a = try folder("A")
        let b = try folder("B", parent: a.id)
        let c = try folder("C")
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Tab", folderId: a.id) }.value.board
        app.library.refreshBoardList()

        let forFolder = app.moveDestinations(for: .folder(a.id))
        func disabled(_ rows: [MoveDestinationRow]) -> [String: Bool] {
            Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.isDisabled) })
        }
        XCTAssertEqual(forFolder.first?.title, "Biblioteca (raíz)")
        XCTAssertEqual(disabled(forFolder), ["root": true, a.id: true, b.id: true, board.id: true, c.id: false])

        let forBoard = app.moveDestinations(for: .board(board.id))
        XCTAssertEqual(disabled(forBoard), ["root": false, a.id: true, b.id: false, board.id: true, c.id: false])
        XCTAssertEqual(forBoard.first { $0.id == b.id }?.depth, 2)

        app.requestMove(.board(board.id))
        XCTAssertEqual(app.moveRequest?.item, .board(board.id))
        XCTAssertTrue(app.move(.board(board.id), to: .folder(c.id)))
        XCTAssertNil(app.moveRequest)
    }

    func testDropOnFoldersBoardsAndRoot() throws {
        let f = try folder("Destino")
        let g = try folder("Otra")
        let board = try harness.makeBoard("Tablero")
        let target = try harness.makeBoard("Contenedor")
        XCTAssertTrue(app.handleSidebarDrop([board.deepLink], onto: .folder(f.id)))
        XCTAssertEqual(try store.board(board.id)?.folderId, f.id)
        XCTAssertTrue(app.handleSidebarDrop([SidebarItem.folder(g.id).dragText], onto: .folder(f.id)))
        XCTAssertEqual(try store.folder(g.id)?.parentId, f.id)
        XCTAssertTrue(app.handleSidebarDrop([board.deepLink], onto: .board(target.id)))
        XCTAssertEqual(try store.board(board.id)?.parentId, target.id)
        XCTAssertTrue(app.handleSidebarDrop([SidebarItem.folder(g.id).dragText], onto: .root))
        XCTAssertNil(try store.folder(g.id)?.parentId)
        XCTAssertFalse(app.handleSidebarDrop(["hola"], onto: .root))
        XCTAssertFalse(app.handleSidebarDrop(["lienzo://b/\(board.id)#card1"], onto: .root), "a card link is not a board")
        // The canvas ignores dragged folders (no card for them).
        XCTAssertEqual(InsertPayload.classify(text: SidebarItem.folder(g.id).dragText), [])
        XCTAssertEqual(SidebarItem(dragText: board.deepLink), .board(board.id))
    }

    func testDeleteFolderWithSummaryAndUndo() throws {
        let top = try folder("Top")
        let sub = try folder("Sub", parent: top.id)
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "B", folderId: sub.id) }.value.board
        let child = try harness.makeBoard("Hijo", parent: board.id)
        _ = try harness.addNote("una", on: child, at: CGPoint(x: 10, y: 10))
        app.library.refreshBoardList()
        harness.open(child)

        XCTAssertEqual(app.folderDeletionSummary(for: top), "Se eliminarán 2 carpetas, 2 tableros y 2 tarjetas.")
        app.requestDeleteFolder(top.id)
        XCTAssertEqual(app.folderPendingDeletion?.id, top.id)
        app.confirmDeleteFolder()
        XCTAssertNil(app.folderPendingDeletion)
        XCTAssertTrue(app.library.folderList.isEmpty)
        XCTAssertNil(app.library.entry(board.id))
        XCTAssertNil(app.navigation.currentBoardId)
        XCTAssertEqual(app.library.undoStack.undoTitle, "Eliminar carpeta")

        app.undo()
        XCTAssertEqual(app.library.folderList.map(\.path), ["/Top", "/Top/Sub"])
        XCTAssertEqual(app.library.entry(child.id)?.itemCount, 1)
    }

    func testExternalFolderChangesReachTheSidebar() throws {
        harness.start()
        _ = try store.write(actor: "agent:claude-code") { try $0.createFolder(title: "De Claude") }
        XCTAssertTrue(harness.waitUntil { self.app.library.folderList.map(\.folder.title) == ["De Claude"] })
    }
}
