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

    /// Review round 5: the input hint chip never takes a touch (a stroke started on it inks the page under it) and
    /// goes away at the first stroke; it fades by itself after a few seconds. The rail's «Seleccionar» and the width
    /// button are 44 pt targets, and the hint and the rail pass the contrast audit.
    func test_editorHintAndSmallTargets() throws {
        let nb = try makeNotebook("Física", pages: 3)
        launch(notebook: nb.id)
        let hint = element(AccessibilityID.inputHint)
        XCTAssertTrue(hint.waitForExistence(timeout: uiTimeout))

        for e in [element(PadAccessibilityID.thumbnailsSelect), app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Grosor:'")).firstMatch] {
            XCTAssertTrue(e.waitForExistence(timeout: uiTimeout), "\(e) missing")
            XCTAssertGreaterThanOrEqual(e.frame.height, 44, "\(e.label): \(e.frame)")
            XCTAssertGreaterThanOrEqual(e.frame.width, 44, "\(e.label): \(e.frame)")
        }
        // The contrast audit samples a screenshot that the simulator takes in portrait: in landscape it reads the
        // wrong pixels (a dark-on-white chip «failed»), so the audit runs in portrait.
        addTeardownBlock { XCUIDevice.shared.orientation = .landscapeLeft }
        rotate(to: .portrait)
        XCTAssertTrue(hint.waitForExistence(timeout: uiTimeout))
        var problems: [String] = []
        try app.performAccessibilityAudit(for: [.contrast, .hitRegion]) { issue in
            let e = issue.element
            let id = e?.identifier ?? "", label = e?.label ?? ""
            // Rail numbers: the finding was a number element spanning its whole cell (thumbnail included). A lone
            // «1» glyph (6 pt wide, primary text on the sidebar, ≈ 15:1) is still reported by the audit while «2»
            // and «3» in the same style pass: a false positive of the sampler on a very narrow glyph.
            let cellWide = (e?.frame.width ?? 0) > 40
            let ours = id == AccessibilityID.inputHint || id == PadAccessibilityID.thumbnailsSelect
                || label.hasPrefix("Grosor:") || (Int(label) != nil && e?.elementType == .staticText && cellWide)
            if ours { problems.append("\(issue.compactDescription) | id=\(id) label=\(label) frame=\(e?.frame ?? .zero)") }
            return true // only the elements fixed in round 5 are asserted here
        }
        XCTAssertEqual(problems, [], problems.joined(separator: "\n"))
        rotate(to: .landscapeLeft)

        // A stroke that starts on the chip reaches the canvas, and the chip goes away.
        let start = hint.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 150, dy: -60)), withVelocity: 600, thenHoldForDuration: 0)
        _ = waitForElements(nb.id, count: 1)
        XCTAssertTrue(waitUntil(timeout: 5) { !hint.exists }, "the hint stays after the first stroke")

        // Without strokes it fades by itself.
        app.launchEnvironment["LIBRETA_UI_TEST_HINT_SECONDS"] = "4"
        relaunch(notebook: nb.id)
        XCTAssertTrue(element(AccessibilityID.inputHint).waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(waitUntil(timeout: 12) { !self.element(AccessibilityID.inputHint).exists }, "the hint never fades")
    }

    /// In portrait the library header fits: «+ Nueva», the search field, the sort menu and the title are all on screen
    /// and usable (the search field moves to its own row when needed); the sidebar shows, and the header's button
    /// hides and shows it.
    func test_libraryHeaderFitsInPortrait() throws {
        try store.createNotebook(title: "Biología", paper: .default)
        addTeardownBlock { XCUIDevice.shared.orientation = .landscapeLeft }
        launch()
        // Round 5: the simulator was once left ignoring rotation (1210 × 834 after asking for portrait): rotate and
        // wait for the window, with a clear diagnosis when it never turns.
        rotate(to: .portrait)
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
        // Round 6: a trashed page says which page it was (as Android).
        let c = try store.createNotebook(title: "Cálculo", paper: .default)
        _ = try store.addPage(notebookId: c.id)
        _ = try store.addPage(notebookId: c.id)
        let second = try store.pages(notebookId: c.id)[1]
        try store.deletePages([second.id])
        launch()
        tap(AccessibilityID.sidebarTrash)
        let pageName = element(AccessibilityID.trashPageName(second.id))
        XCTAssertTrue(pageName.waitForExistence(timeout: uiTimeout), "no trashed page row")
        XCTAssertEqual(axText(pageName), "Página 2 de «Cálculo»")
        tap(AccessibilityID.trashRestore(second.id))
        XCTAssertTrue(waitUntil { ((try? self.store.page(second.id)) ?? nil)?.deletedAt == nil }, "not restored")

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
