import LibretaCore
import XCTest

/// iPad chrome: large text sizes (Dynamic Type), the library header in portrait and the Papelera's confirmations.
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
        // Round 3: «Marcadas» above the thumbnails was cut to «Marca…»; it is the bookmark icon (labeled).
        XCTAssertTrue(app.buttons["Marcadas"].waitForExistence(timeout: uiTimeout), "«Marcadas» segment")
        XCTAssertTrue(app.buttons["Todas"].exists)
    }

    /// In portrait the library header fits: «+ Nueva», the search field, the sort menu and the title are all on screen
    /// and usable (the search field moves to its own row when needed); the sidebar shows, and the header's button
    /// hides and shows it.
    func test_libraryHeaderFitsInPortrait() throws {
        try store.createNotebook(title: "Biología", paper: .default)
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { XCUIDevice.shared.orientation = .landscapeLeft }
        launch()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let screen = app.windows.firstMatch.frame
        XCTAssertLessThan(screen.width, screen.height, "not in portrait")
        let new = element(AccessibilityID.libraryNew)
        let search = element(AccessibilityID.librarySearch)
        let sort = element(AccessibilityID.librarySort)
        let title = element(AccessibilityID.libraryTitle)
        for e in [new, search, sort, title] {
            XCTAssertTrue(e.waitForExistence(timeout: uiTimeout), "\(e) missing")
            XCTAssertTrue(screen.contains(e.frame), "\(e.identifier) is clipped: \(e.frame) not in \(screen)")
        }
        XCTAssertLessThanOrEqual(title.frame.maxX, sort.frame.minX + 1, "the title runs under the sort menu")
        XCTAssertGreaterThanOrEqual(search.frame.width, 200, "the search field is usable")
        // The sidebar (folders, Recientes, Papelera) is reachable in portrait too, and the header's button hides and
        // shows it (the library has no navigation bar, so no system toggle).
        let trash = element(AccessibilityID.sidebarTrash)
        XCTAssertTrue(waitUntil(timeout: 5) { trash.isHittable }, "portrait: the sidebar is not shown")
        let toggle = element(AccessibilityID.librarySidebarToggle)
        XCTAssertEqual(toggle.label, "Ocultar barra lateral")
        toggle.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !trash.isHittable }, "the button did not hide the sidebar")
        XCTAssertEqual(toggle.label, "Mostrar barra lateral")
        XCTAssertTrue(screen.contains(search.frame), "the header without the sidebar")
        toggle.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { trash.isHittable }, "the button did not show the sidebar again")

        XCTAssertTrue(new.isHittable)
        new.tap()
        XCTAssertTrue(app.buttons["Libreta…"].firstMatch.waitForExistence(timeout: uiTimeout), "«+ Nueva» opens its menu")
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
