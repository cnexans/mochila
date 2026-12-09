import LibretaCore
import XCTest

/// iPad chrome: large text sizes (Dynamic Type) and the Papelera's confirmations.
final class ChromePadUITests: PadUITestCase {
    /// At an accessibility text size the editor's bar keeps every control reachable: nothing overlaps or leaves
    /// the screen, the title wraps instead of pushing the buttons out, and the input hint stays a capped chip.
    func test_editorChromeAtAccessibilityTextSize() throws {
        let nb = try store.createNotebook(title: "Apuntes de física cuántica para el segundo parcial", paper: .default)
        launch(notebook: nb.id, contentSize: "UICTContentSizeCategoryAccessibilityXL")
        let screen = app.windows.firstMatch.frame
        let back = element(AccessibilityID.editorBack)
        let title = element(AccessibilityID.editorTitle)
        let undo = element(AccessibilityID.editorUndo)
        let search = element(AccessibilityID.editorSearch)
        for e in [back, title, undo, search] {
            XCTAssertTrue(e.waitForExistence(timeout: uiTimeout), "\(e) missing")
            XCTAssertTrue(screen.contains(e.frame), "\(e.identifier) leaves the screen: \(e.frame)")
        }
        XCTAssertLessThanOrEqual(back.frame.maxX, title.frame.minX + 1, "the back button overlaps the title")
        XCTAssertLessThanOrEqual(title.frame.maxX, undo.frame.minX + 1, "the title overlaps the buttons")
        XCTAssertTrue(search.isHittable)
        let hint = element(AccessibilityID.inputHint)
        XCTAssertTrue(hint.waitForExistence(timeout: uiTimeout))
        XCTAssertLessThanOrEqual(hint.frame.width, 480, "the hint chip is capped")
        XCTAssertTrue(page(1).exists)
    }

    /// Deleting forever from the Papelera asks first (same wording as Android).
    func test_trashPermanentDeletionsAreConfirmed() throws {
        let a = try store.createNotebook(title: "Apuntes viejos", paper: .default)
        let b = try store.createNotebook(title: "Borrador", paper: .default)
        try store.trashNotebook(a.id)
        try store.trashNotebook(b.id)
        launch()
        tap(AccessibilityID.sidebarTrash)

        func confirmButton(_ title: String) -> XCUIElement {
            let byId = app.buttons.matching(identifier: AccessibilityID.trashConfirm).firstMatch
            return byId.waitForExistence(timeout: 3) ? byId : app.sheets.buttons[title]
        }

        tap(AccessibilityID.trashDelete(a.id))
        let confirm = confirmButton("Eliminar definitivamente")
        XCTAssertTrue(confirm.waitForExistence(timeout: uiTimeout), "deleting forever did not ask")
        XCTAssertNotNil(try store.notebook(a.id), "nothing is deleted before confirming")
        confirm.tap()
        XCTAssertTrue(waitUntil { ((try? self.store.notebook(a.id)) ?? nil) == nil }, "not deleted after confirming")
        XCTAssertNotNil(try store.notebook(b.id))

        tap(AccessibilityID.trashEmpty)
        let empty = confirmButton("Vaciar Papelera")
        XCTAssertTrue(empty.waitForExistence(timeout: uiTimeout), "emptying the trash did not ask")
        empty.tap()
        XCTAssertTrue(waitUntil { ((try? self.store.notebook(b.id)) ?? nil) == nil }, "the trash was not emptied")
    }
}
