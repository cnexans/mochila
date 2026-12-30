import LienzoCore
import XCTest

/// Folders and «Mover a…» on the Mac sidebar (docs/SPEC.md «Folders»): a board moved into a folder from its
/// context menu, and a board dragged onto a folder row.
final class FolderUITests: LienzoUITestCase {
    func test_moveBoardIntoFolderFromTheContextMenu() throws {
        let folder = try library.seed { try $0.createFolder(title: "Lecturas") }
        let parent = try library.seed { try $0.createBoard(title: "Padre") }.board
        let child = try library.seed { try $0.createBoard(title: "Hijo", parentId: parent.id) }.board
        launchApp()

        XCTAssertTrue(element(AccessibilityID.sidebarFolder(folder.id)).waitForExistence(timeout: uiTimeout))
        let row = element(AccessibilityID.sidebarBoard(child.id))
        XCTAssertTrue(row.waitForExistence(timeout: uiTimeout))
        row.rightClick()
        let moveTo = app.menuItems["Mover a…"].firstMatch
        XCTAssertTrue(moveTo.waitForExistence(timeout: uiTimeout))
        moveTo.click()
        XCTAssertTrue(element(AccessibilityID.moveToSheet).waitForExistence(timeout: uiTimeout))
        clickWhenHittable(element(AccessibilityID.moveToDestination(folder.id)))

        XCTAssertTrue(waitUntil(timeout: uiTimeout) { (try? self.library.store.board(child.id))?.folderId == folder.id })
        XCTAssertNil(try library.store.board(child.id)?.parentId)
    }

    func test_dragBoardOntoAFolderRow() throws {
        let folder = try library.seed { try $0.createFolder(title: "Destino") }
        let board = try library.seed { try $0.createBoard(title: "Suelto") }.board
        launchApp()

        let source = element(AccessibilityID.sidebarBoard(board.id))
        let target = element(AccessibilityID.sidebarFolder(folder.id))
        XCTAssertTrue(source.waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(target.waitForExistence(timeout: uiTimeout))
        source.press(forDuration: 0.6, thenDragTo: target)
        XCTAssertTrue(waitUntil(timeout: uiTimeout) { (try? self.library.store.board(board.id))?.folderId == folder.id })
    }
}
