import LienzoCore
import XCTest

/// Folders and «Mover a…» on iPad (docs/SPEC.md «Folders»): the shared model the iPad sidebar uses (long-press
/// menus, the «Mover a…» sheet, drag and drop), built and run for iOS.
@MainActor
final class PadFolderTests: XCTestCase {
    private var harness: PadHarness!

    override func setUp() async throws {
        try await super.setUp()
        harness = try PadHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
        try await super.tearDown()
    }

    private var app: AppModel { harness.app }
    private var store: LienzoStore { harness.store }

    func testFolderFlowOnIPad() throws {
        app.createFolder(parentId: nil)
        let folderId = try XCTUnwrap(app.sidebarRenamingFolderId)
        app.renameFolder(folderId, to: "Lecturas")
        let board = try harness.makeBoard("Paper")
        let parent = try harness.makeBoard("Padre")
        let child = try harness.makeBoard("Hijo", parent: parent.id)

        // «Mover a…» sheet rows, then a move into the folder.
        let rows = app.moveDestinations(for: .board(child.id))
        XCTAssertEqual(rows.first?.destination, .root)
        XCTAssertEqual(rows.first { $0.destination == .board(parent.id) }?.isDisabled, true, "its current parent")
        XCTAssertEqual(rows.first { $0.destination == .board(child.id) }?.isDisabled, true, "itself")
        XCTAssertTrue(app.move(.board(child.id), to: .folder(folderId)))
        XCTAssertEqual(try store.board(child.id)?.folderId, folderId)

        // Drag and drop: a board onto the folder, the folder back to the root (already there: no-op).
        XCTAssertTrue(app.handleSidebarDrop([board.deepLink], onto: .folder(folderId)))
        XCTAssertEqual(app.libraryTree.first?.children.map(\.title), ["Hijo", "Paper"])
        XCTAssertFalse(app.handleSidebarDrop([SidebarItem.folder(folderId).dragText], onto: .root))

        // A cycle is refused with the spec message.
        XCTAssertFalse(app.move(.board(parent.id), to: .board(parent.id)))
        XCTAssertEqual(app.statusMessage?.text, "No se puede mover «Padre» dentro de sí mismo")

        // Delete with its summary, then undo.
        XCTAssertEqual(app.folderDeletionSummary(for: try XCTUnwrap(store.folder(folderId))),
                       "Se eliminarán 1 carpeta, 2 tableros y 0 tarjetas.")
        app.requestDeleteFolder(folderId)
        app.confirmDeleteFolder()
        XCTAssertTrue(app.library.folderList.isEmpty)
        XCTAssertNil(app.library.entry(board.id))
        app.undo()
        XCTAssertEqual(app.library.folderList.map(\.folder.title), ["Lecturas"])
        XCTAssertEqual(app.library.entry(board.id)?.board.folderId, folderId)
    }
}
