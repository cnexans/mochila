import LienzoCore
import XCTest

/// Folders and «Mover a…» on iPad (docs/SPEC.md «Folders»): a board moved into a folder with the long-press
/// «Mover a…» sheet, and «Nueva carpeta» from the sidebar with its rename alert.
final class FolderUITests: PadUITestCase {
    func test_moveBoardIntoFolderWithMoveToSheet() throws {
        let folder = try seed { try $0.createFolder(title: "Lecturas") }
        let parent = try makeBoard("Padre")
        let child = try makeBoard("Hijo", parent: parent.id)
        launch()

        let folderRow = element(AccessibilityID.sidebarFolder(folder.id))
        if !folderRow.waitForExistence(timeout: 3) {
            let toggle = app.navigationBars.buttons["ToggleSidebar"]
            if toggle.exists { toggle.tap() }
        }
        XCTAssertTrue(folderRow.waitForExistence(timeout: uiTimeout), "folder row missing")
        let row = element(AccessibilityID.sidebarBoard(child.id))
        XCTAssertTrue(row.waitForExistence(timeout: uiTimeout), "child board row missing")
        row.press(forDuration: 1.0)
        let moveTo = app.buttons["Mover a…"].firstMatch
        XCTAssertTrue(moveTo.waitForExistence(timeout: uiTimeout), "no «Mover a…» in the board menu")
        moveTo.tap()

        XCTAssertTrue(element(AccessibilityID.moveToSheet).waitForExistence(timeout: uiTimeout), "no «Mover a…» sheet")
        let destination = element(AccessibilityID.moveToDestination(folder.id))
        XCTAssertTrue(destination.waitForExistence(timeout: uiTimeout))
        destination.tap()

        XCTAssertTrue(waitUntil { (try? self.store.board(child.id))?.folderId == folder.id }, "the board did not move")
        XCTAssertNil(try store.board(child.id)?.parentId)
        XCTAssertEqual(items(parent.id).filter { $0.kind == .board }.count, 0, "the board card stayed on the parent")
    }

    func test_newFolderFromTheSidebarAsksForItsName() throws {
        _ = try makeBoard("Inicio")
        launch()
        let newFolder = element(AccessibilityID.sidebarNewFolder)
        if !newFolder.waitForExistence(timeout: 3) {
            let toggle = app.navigationBars.buttons["ToggleSidebar"]
            if toggle.exists { toggle.tap() }
        }
        XCTAssertTrue(newFolder.waitForExistence(timeout: uiTimeout), "no «Nueva carpeta» button")
        newFolder.tap()
        let field = app.textFields[AccessibilityID.padSidebarFolderRenameAlertField]
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout), "no rename alert for the new folder")
        field.tap()
        // The field starts with «Nueva carpeta»: erase it, then type the name.
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
        field.typeText("Proyectos")
        app.alerts.buttons["Renombrar"].tap()
        XCTAssertTrue(waitUntil { ((try? self.store.folders()) ?? []).map(\.title) == ["Proyectos"] },
                      "folders: \(((try? store.folders()) ?? []).map(\.title))")
    }
}
