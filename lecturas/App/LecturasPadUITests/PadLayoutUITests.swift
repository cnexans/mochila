import LecturasCore
@_spi(Lecturas) import LibretaCore
import XCTest

/// Layout of every screen at the iPad's real sizes (docs/APP_NOTES.md «iPad tests» layout suite; review round 2: the user's
/// iPad Air 11" in portrait showed the import sheet cut on both sides, a notes sheet that could not be reached, a sticky
/// card off screen and an empty tag popover). Each check asserts that the screen's key controls lie inside the window
/// (and inside their panel), are hittable, and do not overlap; screenshots go to e2e-artifacts/ipad-shots/.
///
/// The same checks run in portrait and landscape (two subclasses) and on both simulators of `make e2e-ipad` /
/// `make e2e-ipad-air` ('iPad Pro 11-inch (M5)', 'iPad Air 11-inch (M3)' = 820 × 1180 pt, the user's iPad).
@MainActor
class PadLayoutChecks: PadUITestCase {
    var tag: String { orientation.isPortrait ? "portrait" : "landscape" }

    /// The area the app is laid out in: the window (the narrow suites override it with their simulated width).
    var window: CGRect { app.windows.firstMatch.frame }

    /// Whether the size class is compact (narrow suites): bookmark and «Enviar página» move to «Más opciones».
    var compactWidth: Bool { false }

    /// `e` lies inside `container` (1 pt of slack for rounding).
    func assertInside(_ e: XCUIElement, _ container: CGRect, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(e.waitForExistence(timeout: uiTimeout), "\(what) not found", file: file, line: line)
        let f = e.frame
        XCTAssertTrue(container.insetBy(dx: -1, dy: -1).contains(f), "\(what) \(f) is not inside \(container) (\(tag))", file: file, line: line)
    }

    func assertInWindow(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        assertInside(element(id), window, id, file: file, line: line)
    }

    /// Every button and text field under `root` that is on screen lies inside `container`.
    func assertControlsInside(_ root: XCUIElement, _ container: CGRect, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        var outside: [String] = []
        for type in [XCUIElement.ElementType.button, .textField] {
            let all = root.descendants(matching: type).allElementsBoundByIndex
            for e in all where e.exists {
                let f = e.frame
                guard f.width > 1, f.height > 1 else { continue }
                if !container.insetBy(dx: -1, dy: -1).contains(f) { outside.append("\(e.identifier.isEmpty ? e.label : e.identifier) \(f)") }
            }
        }
        XCTAssertTrue(outside.isEmpty, "\(what): controls outside \(container) (\(tag)): \(outside.prefix(8))", file: file, line: line)
    }

    func files(_ n: Int) throws -> [URL] {
        try (0..<n).map { i in
            try shared.write("Libro-\(i + 1)-de-la-tanda.pdf",
                             Fixtures.pdf(pages: Fixtures.textPages(6), title: "Libro \(i + 1) de la tanda con un título largo",
                                          author: "Autora Número \(i + 1)"))
        }
    }

    // MARK: Checks

    /// «Cargar» with 3 books: the batch and the walk's ficha fit; «Guardar y siguiente» walks on and still fits.
    func checkImportBatch() throws {
        let urls = try files(3)
        launch(environment: ["LECTURAS_UI_TEST_OPEN": urls.map(\.path).joined(separator: ":")])
        tap(AXID.loadButton)
        let sheet = element(AXID.importSheet)
        XCTAssertTrue(sheet.waitForExistence(timeout: 30), "the import sheet did not open")
        let save = element(AXID.fichaSave)
        XCTAssertTrue(save.waitForExistence(timeout: 60), "the walk's ficha did not appear")
        assertInside(sheet, window, "import.sheet")
        for id in [AXID.fichaSave, AXID.fichaSkip, AXID.fichaTitle, AXID.fichaAuthor, AXID.fichaLanguage, AXID.fichaISBN,
                   AXID.fichaPublisher, AXID.fichaYear, AXID.importHeader] {
            assertInside(element(id), sheet.frame, id)
        }
        XCTAssertTrue(save.isHittable, "«Guardar y siguiente» is not hittable (\(tag))")
        assertControlsInside(sheet, window, "import")
        if element(AXID.importToggleList).exists {
            tap(AXID.importToggleList)
            XCTAssertTrue(element(AXID.importRow(0)).waitForExistence(timeout: uiTimeout), "the list did not open")
            for i in 0..<3 { assertInside(element(AXID.importRow(i)), sheet.frame, "import.row.\(i)") }
            assertInside(save, sheet.frame, "ficha.save with the list open")
        } else {
            for i in 0..<3 { assertInside(element(AXID.importRow(i)), sheet.frame, "import.row.\(i)") }
        }
        saveScreenshot("layout-\(tag)-import-walk")
        save.tap()
        XCTAssertTrue(waitUntil { self.axText(self.element(AXID.ficha)).isEmpty || self.element(AXID.fichaSave).exists },
                      "the walk did not go on")
        assertInside(element(AXID.fichaSave), window, "ficha.save (2nd ficha)")
        assertControlsInside(sheet, window, "import (2nd ficha)")
        saveScreenshot("layout-\(tag)-import-walk-2")
    }

    /// The ficha from the library: inside the window, a 44 pt close button, every action reachable.
    func checkFicha() throws {
        try shared.addPDF("Una ficha para mirar", pages: 4, index: false, tags: ["geometría", "apuntes"])
        launch()
        tap(AXID.focusFicha)
        let ficha = element(AXID.ficha)
        XCTAssertTrue(ficha.waitForExistence(timeout: uiTimeout), "no ficha")
        assertInside(ficha, window, "ficha")
        let close = element(AXID.fichaClose)
        assertInside(close, ficha.frame, "ficha.close")
        XCTAssertGreaterThanOrEqual(close.frame.width, 43, "the close button's hit area is \(close.frame)")
        XCTAssertGreaterThanOrEqual(close.frame.height, 43, "the close button's hit area is \(close.frame)")
        XCTAssertTrue(element(AXID.fichaRead).isHittable, "«Leer» is not hittable")
        assertControlsInside(ficha, window, "ficha")
        saveScreenshot("layout-\(tag)-ficha")
        close.tap()
        XCTAssertTrue(waitUntil { !ficha.exists }, "the ficha did not close")
    }

    /// The library: header controls inside the window; the chips never run under the sort menu; the tag filter's
    /// popover shows tags (taller than 100 pt) and an active tag shows as a removable chip.
    func checkLibraryAndTags() throws {
        for i in 0..<6 {
            try shared.addPDF("Libro con etiquetas \(i)", pages: 3, index: false, tags: ["Juegos de Rol", "tag-\(i)", "común"])
        }
        launch()
        for id in [AXID.loadButton, AXID.settingsButton, AXID.searchField, AXID.chipSort, AXID.chipTags] { assertInWindow(id) }
        let tags = element(AXID.chipTags), sort = element(AXID.chipSort)
        XCTAssertFalse(tags.frame.intersects(sort.frame), "«Etiquetas» \(tags.frame) runs under the sort menu \(sort.frame)")
        tags.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Juegos de Rol'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: uiTimeout), "the tag popover lists no tags")
        let field = app.textFields["Buscar etiquetas"].firstMatch
        XCTAssertTrue(field.exists)
        // The list under the field: at least 100 pt from the field's top to the last visible row.
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'tag-' OR label BEGINSWITH 'común' OR label BEGINSWITH 'Juegos de Rol'"))
        let bottom = rows.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }.map(\.frame.maxY).max() ?? 0
        XCTAssertGreaterThan(bottom - field.frame.minY, 100, "the tag popover is \(bottom - field.frame.minY) pt tall")
        assertInside(row, window, "a tag row")
        field.tap()
        field.typeText("tag-")
        XCTAssertTrue(waitUntil { rows.allElementsBoundByIndex.filter { $0.isHittable }.count >= 3 })
        saveScreenshot("layout-\(tag)-tags-keyboard")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "Juegos")
        XCTAssertTrue(row.waitForExistence(timeout: uiTimeout))
        row.tap()
        tap("tags.done")
        XCTAssertTrue(element(AXID.chipActiveTag("Juegos de Rol")).waitForExistence(timeout: uiTimeout),
                      "the active tag is not shown as a chip")
        assertInWindow(AXID.chipActiveTag("Juegos de Rol"))
        saveScreenshot("layout-\(tag)-active-tag")
    }

    /// The notes sheet fits the panel's width at the paper's aspect ratio, below the book in portrait and beside it in
    /// landscape; its foot is reachable by scrolling the panel.
    func checkNotesSheet() throws {
        let b = try shared.addPDF("Notas que caben", pages: 8, index: false)
        launch(book: "\(b.id)@3")
        tap(AXID.readerNotes)
        let panel = element(AXID.notesPanel), canvas = element(AXID.notesCanvas)
        XCTAssertTrue(panel.waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(canvas.waitForExistence(timeout: uiTimeout))
        let p = panel.frame, c = canvas.frame
        assertInside(panel, window, "notes.panel")
        if orientation.isPortrait {
            XCTAssertGreaterThan(p.minY, window.height * 0.3, "the notes are not below the book: \(p)")
            XCTAssertGreaterThan(p.width, window.width * 0.9)
        } else {
            XCTAssertGreaterThan(p.width, window.width * 0.3, "the landscape panel is ~40 %")
        }
        XCTAssertGreaterThanOrEqual(c.minX, p.minX - 1, "the sheet is cut on the left: \(c) in \(p)")
        XCTAssertLessThanOrEqual(c.maxX, p.maxX + 1, "the sheet is cut on the right: \(c) in \(p)")
        if orientation.isPortrait { XCTAssertGreaterThan(c.width, p.width * 0.85, "the sheet does not take the panel's width: \(c) in \(p)") }
        XCTAssertEqual(c.height / c.width, 792.0 / 612.0, accuracy: 0.02, "the sheet is not at the paper's ratio: \(c)")
        saveScreenshot("layout-\(tag)-notes")
        // The foot of the sheet comes into the panel by scrolling.
        let start = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        for _ in 0..<4 where canvas.frame.maxY > p.maxY {
            start.press(forDuration: 0.05, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
        }
        XCTAssertLessThanOrEqual(canvas.frame.maxY, p.maxY + 1, "the foot of the sheet cannot be reached: \(canvas.frame) in \(p)")
        saveScreenshot("layout-\(tag)-notes-foot")
        if orientation.isPortrait && window.width >= 700 {
            tap("notes.placement")
            XCTAssertTrue(waitUntil { panel.frame.minX > 250 && canvas.frame.maxY <= panel.frame.maxY + 1 })
            XCTAssertEqual(canvas.frame.height / canvas.frame.width, 792.0 / 612.0, accuracy: 0.02)
            tap("notes.placement")
        }
    }

    /// Sticky notes at the left margin and low on the page: the card opens inside the page area (never over the bars or
    /// the scrubber) and stays there with the keyboard field.
    func checkStickyCards() throws {
        let b = try shared.addPDF("Notas al margen", pages: 4, index: false)
        launch(book: "\(b.id)@3", fingerAnnotates: true)
        let pageEl = page(3)
        XCTAssertTrue(pageEl.waitForExistence(timeout: uiTimeout))
        tap(AXID.tool("sticky"))
        for (i, point) in [(30.0, 300.0), (560.0, 780.0)].enumerated() {
            pagePoint(3, point.0, point.1).tap()
            let card = element(AXID.stickyCard)
            XCTAssertTrue(card.waitForExistence(timeout: uiTimeout), "the sticky card \(i) did not open")
            let scrubber = element(AXID.scrubber).frame
            let top = element(AXID.tool("hand")).frame
            XCTAssertTrue(waitUntil(timeout: 3) { self.window.contains(card.frame) }, "card \(i) \(card.frame) is not inside the window")
            XCTAssertGreaterThan(card.frame.minY, top.maxY, "card \(i) \(card.frame) covers the tool row")
            XCTAssertLessThan(card.frame.maxY, scrubber.minY + 1, "card \(i) \(card.frame) covers the scrubber")
            XCTAssertTrue(element(AXID.stickyClose).isHittable, "«Cerrar nota» of card \(i) is not hittable")
            tap(AXID.stickyKeyboard)
            let text = element(AXID.stickyText)
            XCTAssertTrue(text.waitForExistence(timeout: uiTimeout))
            XCTAssertTrue(text.isHittable, "the note's text field is not hittable")
            XCTAssertTrue(waitUntil(timeout: 3) { self.window.contains(card.frame) && card.frame.minY > top.maxY },
                          "card \(i) left the page area in typing mode: \(card.frame)")
            saveScreenshot("layout-\(tag)-sticky-\(i)")
            tap(AXID.stickyClose)
            XCTAssertTrue(waitUntil { !card.exists }, "the card did not close")
        }
        // The text a card stores is CA5's (PadReaderUITests); empty notes are removed when they close.
    }

    /// The reader's bars, the tool row with each of the four tools (review round 3: «Marcador libre» made the row
    /// wider than an 820 pt portrait window and pushed «‹ Biblioteca», «···», redo and the scrubber's labels off the
    /// screen), the side panel's four tabs, the scrubber and the calco with its tool row.
    func checkReaderChrome() throws {
        let b = try shared.addPDF("Barras del lector", pages: 12, index: false)
        launch(book: "\(b.id)@5")
        let reader = element(AXID.reader)
        for t in ["hand", "highlight", "marker", "sticky"] {
            tap(AXID.tool(t))
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            for id in [AXID.readerBack, AXID.readerTOC, AXID.readerSearch, AXID.readerNotes, AXID.readerMore, AXID.scrubber,
                       AXID.readerUndo, AXID.readerRedo, AXID.tool("hand"), AXID.tool("highlight"), AXID.tool("marker"),
                       AXID.tool("sticky"), AXID.readerLocation] {
                assertInWindow(id)
            }
            assertControlsInside(reader, window, "the reader with «\(t)»")
            XCTAssertLessThanOrEqual(reader.frame.width, window.width + 1, "the reader is laid out wider than the window with «\(t)»: \(reader.frame)")
            saveScreenshot("layout-\(tag)-tool-\(t)")
        }
        tap(AXID.tool("hand"))
        tap(AXID.readerTOC)
        let tabs = element(AXID.panelTabs)
        XCTAssertTrue(tabs.waitForExistence(timeout: uiTimeout))
        assertInside(tabs, window, "the side panel's tabs")
        for t in ReaderPanelTabID.all {
            let e = element(AXID.panelTab(t))
            assertInside(e, tabs.frame, "tab \(t)")
            XCTAssertGreaterThanOrEqual(e.frame.height, 40, "tab \(t) is \(e.frame)")
        }
        saveScreenshot("layout-\(tag)-panel")
        if compactWidth {
            // A sheet on compact widths: «Listo» closes it.
            assertInside(element(AXID.panelClose), window, "«Listo»")
            tap(AXID.panelClose)
        } else {
            tap(AXID.readerTOC)
        }
        XCTAssertTrue(waitUntil { !self.element(AXID.panelTabs).exists }, "the side panel did not close")
        tap(AXID.readerNotes)
        tap(AXID.notesModeCalco)
        let chip = element(AXID.calcoChip)
        XCTAssertTrue(chip.waitForExistence(timeout: uiTimeout), "no calco chip")
        assertInside(chip, window, "calco chip")
        XCTAssertLessThan(chip.frame.height, 24, "the calco chip wraps: \(chip.frame)")
        for id in [AXID.readerBack, AXID.readerMore, AXID.readerUndo, AXID.readerRedo, AXID.sheetTool("hand"), AXID.sheetTool("ballpoint")] {
            assertInWindow(id)
        }
        assertControlsInside(reader, window, "the calco")
        saveScreenshot("layout-\(tag)-calco")
    }

    /// The notes panel's controls (header, tools, «+ Hoja», undo / redo) fit, and the sheet gets most of the panel:
    /// below the page the canvas starts right under two bars (review round 3: ~225 of 1180 pt were left to write on).
    func checkNotesPanelControls() throws {
        let b = try shared.addPDF("Notas a lo ancho", pages: 6, index: false)
        launch(book: "\(b.id)@2")
        tap(AXID.readerNotes)
        let panel = element(AXID.notesPanel), canvas = element(AXID.notesCanvas)
        XCTAssertTrue(panel.waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(canvas.waitForExistence(timeout: uiTimeout))
        for id in [AXID.notesModePanel, AXID.notesModeCalco, AXID.notesSendMenu, AXID.notesNewSheet, AXID.sheetTool("ballpoint"),
                   AXID.sheetTool("text")] {
            assertInside(element(id), panel.frame, id)
            assertInside(element(id), window, id)
        }
        assertControlsInside(panel, window, "the notes panel")
        let p = panel.frame, c = canvas.frame
        if p.minY > window.height * 0.3 {
            // Below the page: the header and the tool row (≤ 100 pt), then the sheet; no footer.
            XCTAssertLessThan(c.minY - p.minY, 110, "the sheet starts \(c.minY - p.minY) pt into the panel \(p)")
            // Everything under the two bars is sheet (≥ 70 % of a tall panel; a short one, e.g. a landscape Split View,
            // still loses only the bars).
            XCTAssertGreaterThan(min(c.maxY, p.maxY) - c.minY, min(p.height * 0.7, p.height - 110),
                                 "the visible sheet is \(min(c.maxY, p.maxY) - c.minY) of \(p.height) pt")
            XCTAssertFalse(element(AXID.notesCaption).exists, "the send footer is still there below the page")
        }
        saveScreenshot("layout-\(tag)-notes-controls")
    }

    /// «Ir a la página», «Enviar página» without Libreta (the missing-Libreta dialog) and «Eliminar» with its undo banner.
    func checkDialogs() throws {
        let b = try shared.addPDF("Diálogos que caben", pages: 8, index: false)
        launch(book: "\(b.id)@2", environment: ["LECTURAS_TEST_NO_LIBRETA": "1"])
        tap(AXID.readerLocation)
        let field = element(AXID.gotoField)
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout), "«Ir a la página» did not open")
        assertInside(field, window, "goto.field")
        for label in ["Ir", "Cancelar"] {
            let button = app.buttons[label].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: uiTimeout))
            assertInside(button, window, "«\(label)»")
        }
        saveScreenshot("layout-\(tag)-goto")
        app.buttons["Cancelar"].firstMatch.tap()
        XCTAssertTrue(waitUntil { !field.exists }, "«Ir a la página» did not close")
        if element(AXID.readerSendPage).exists && element(AXID.readerSendPage).isHittable {
            tap(AXID.readerSendPage)
        } else {
            tap(AXID.readerMore)
            tapButton("Enviar página actual a Libreta")
        }
        let save = app.buttons["Guardar paquete .libreta…"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: uiTimeout), "the missing-Libreta dialog did not show")
        // A system dialog: inside the scene's window.
        assertInside(save, app.windows.firstMatch.frame, "«Guardar paquete .libreta…»")
        saveScreenshot("layout-\(tag)-libreta-missing")
        let cancel = app.buttons["Cancelar"].firstMatch
        if cancel.exists && cancel.isHittable { cancel.tap() } else { app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap() }
        XCTAssertTrue(waitUntil { !save.exists }, "the dialog did not close")
        // «Eliminar» from the ficha, then the undo banner.
        tap(AXID.readerBack)
        XCTAssertTrue(waitUntil { !self.element(AXID.reader).exists }, "the reader did not close")
        tap(AXID.focusFicha)
        let ficha = element(AXID.ficha)
        XCTAssertTrue(ficha.waitForExistence(timeout: uiTimeout))
        if element(AXID.fichaDelete).exists && element(AXID.fichaDelete).isHittable {
            tap(AXID.fichaDelete)
        } else {
            tap(AXID.fichaMore)
            tapButton("Eliminar…")
        }
        // The dialog's «Eliminar», not the ficha's own «Eliminar» button under it.
        let inAlert = app.alerts.buttons["Eliminar"].firstMatch
        let confirm = inAlert.waitForExistence(timeout: uiTimeout) ? inAlert
            : app.buttons.matching(NSPredicate(format: "label == 'Eliminar' AND identifier != %@", AXID.fichaDelete)).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: uiTimeout), "no delete confirmation")
        assertInside(confirm, app.windows.firstMatch.frame, "«Eliminar»")
        saveScreenshot("layout-\(tag)-delete-confirm")
        confirm.tap()
        let banner = element(AXID.banner)
        XCTAssertTrue(banner.waitForExistence(timeout: uiTimeout), "no undo banner")
        assertInside(banner, window, "the undo banner")
        assertInWindow(AXID.bannerUndo)
        saveScreenshot("layout-\(tag)-undo-banner")
    }

    /// Search: the field, the results and their sections inside the window.
    func checkSearch() throws {
        for i in 0..<4 { try shared.addPDF("Geometría del espacio \(i)", pages: 3, extra: [2: "teorema de los senos"]) }
        launch()
        tap(AXID.searchField)
        element(AXID.searchField).typeText("teorema")
        let results = element(AXID.searchResults)
        XCTAssertTrue(results.waitForExistence(timeout: uiTimeout), "no search results")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        assertInside(results, window, "search.results")
        assertControlsInside(results, window, "the search results")
        saveScreenshot("layout-\(tag)-search")
    }

    /// Ajustes fits; «Pasar página» offers Deslizar, Curvar and Scroll.
    func checkSettings() throws {
        try shared.addPDF("Ajustes", pages: 2, index: false)
        launch()
        tap(AXID.settingsButton)
        let settings = element(AXID.settings)
        XCTAssertTrue(settings.waitForExistence(timeout: uiTimeout))
        assertInside(settings, window, "settings")
        for id in [AXID.settingsDone, AXID.settingsTurnSlide, AXID.settingsTurnCurl, AXID.settingsContinuous] { assertInside(element(id), window, id) }
        assertControlsInside(settings, window, "settings")
        saveScreenshot("layout-\(tag)-settings")
        tap(AXID.settingsDone)
    }
}

/// The side panel's tab identifiers (ReaderPanelTab raw values).
enum ReaderPanelTabID {
    static let all = ["indice", "marcadores", "resaltados", "notas"]
}

@MainActor
final class PadLayoutPortraitUITests: PadLayoutChecks {
    override var orientation: UIDeviceOrientation { .portrait }

    func testFocusedCoverOpensReader() throws {
        try shared.addPDF("Lectura directa", pages: 4, index: false)
        launch()
        tap(AXID.carousel)
        XCTAssertTrue(element(AXID.readerBack).waitForExistence(timeout: 10))
    }

    func test_importBatchFits() throws { try checkImportBatch() }
    func test_fichaFits() throws { try checkFicha() }
    func test_libraryChipsAndTagPopover() throws { try checkLibraryAndTags() }
    func test_notesSheetFitsThePanel() throws { try checkNotesSheet() }
    func test_stickyCardsStayInThePage() throws { try checkStickyCards() }
    func test_readerChromeFits() throws { try checkReaderChrome() }
    func test_settingsFit() throws { try checkSettings() }
    func test_notesPanelControlsFit() throws { try checkNotesPanelControls() }
    func test_dialogsFit() throws { try checkDialogs() }
    func test_searchFits() throws { try checkSearch() }
}

@MainActor
final class PadLayoutLandscapeUITests: PadLayoutChecks {
    func test_importBatchFits() throws { try checkImportBatch() }
    func test_libraryChipsAndTagPopover() throws { try checkLibraryAndTags() }
    func test_notesSheetFitsThePanel() throws { try checkNotesSheet() }
    func test_stickyCardsStayInThePage() throws { try checkStickyCards() }
    func test_readerChromeFits() throws { try checkReaderChrome() }
    func test_fichaFits() throws { try checkFicha() }
    func test_settingsFit() throws { try checkSettings() }
    func test_notesPanelControlsFit() throws { try checkNotesPanelControls() }
    func test_dialogsFit() throws { try checkDialogs() }
    func test_searchFits() throws { try checkSearch() }
}

/// Narrow windows (Split View / Slide Over widths, simulated: the root and the sheets' content are laid out `width` pt
/// wide with a compact size class, `LECTURAS_UI_TEST_WIDTH`, centred in the portrait screen). Every screen's controls
/// lie inside that width.
@MainActor
class PadNarrowChecks: PadLayoutChecks {
    override var orientation: UIDeviceOrientation { .portrait }
    var width: CGFloat { 400 }
    override var tag: String { "narrow\(Int(width))" }
    override var compactWidth: Bool { true }
    override var baseEnvironment: [String: String] { ["LECTURAS_UI_TEST_WIDTH": "\(Int(width))"] }
    override var window: CGRect {
        let w = app.windows.firstMatch.frame
        return CGRect(x: w.midX - width / 2, y: w.minY, width: width, height: w.height)
    }
}

/// Half an iPad Air in portrait… and a third of it in landscape: ~400 pt (Slide Over).
@MainActor
final class PadNarrow400UITests: PadNarrowChecks {
    func test_importBatchFits() throws { try checkImportBatch() }
    func test_fichaFits() throws { try checkFicha() }
    func test_readerChromeFits() throws { try checkReaderChrome() }
    func test_notesSheetFitsThePanel() throws { try checkNotesSheet() }
    func test_notesPanelControlsFit() throws { try checkNotesPanelControls() }
    func test_stickyCardsStayInThePage() throws { try checkStickyCards() }
    func test_settingsFit() throws { try checkSettings() }
    func test_dialogsFit() throws { try checkDialogs() }
    func test_searchFits() throws { try checkSearch() }
}

/// Half an iPad Air in landscape (Split View 50/50): ~590 pt.
@MainActor
final class PadNarrow590UITests: PadNarrowChecks {
    override var width: CGFloat { 590 }
    func test_importBatchFits() throws { try checkImportBatch() }
    func test_fichaFits() throws { try checkFicha() }
    func test_readerChromeFits() throws { try checkReaderChrome() }
    func test_notesPanelControlsFit() throws { try checkNotesPanelControls() }
    func test_settingsFit() throws { try checkSettings() }
}

/// The narrowest Slide Over (320 pt): the library, the reader's default tools and the notes panel.
@MainActor
final class PadNarrow320UITests: PadNarrowChecks {
    override var width: CGFloat { 320 }
    func test_libraryFits() throws {
        for i in 0..<3 { try shared.addPDF("Muy angosta \(i)", pages: 3, index: false, tags: ["común"]) }
        launch()
        for id in [AXID.loadButton, AXID.settingsButton, AXID.searchField, AXID.viewToggle, AXID.chipTags, AXID.chipSort,
                   AXID.focusRead, AXID.focusFicha, AXID.focusCounter] {
            assertInWindow(id)
        }
        XCTAssertFalse(element(AXID.focusCounter).frame.intersects(element(AXID.focusFicha).frame), "the counter is over «Ficha»")
        saveScreenshot("layout-narrow320-library")
    }

    func test_readerFits() throws {
        let b = try shared.addPDF("Lector angosto", pages: 6, index: false)
        launch(book: "\(b.id)@2")
        for id in [AXID.readerBack, AXID.readerTOC, AXID.readerSearch, AXID.readerNotes, AXID.readerMore, AXID.scrubber,
                   AXID.readerUndo, AXID.readerRedo, AXID.tool("hand"), AXID.tool("sticky")] {
            assertInWindow(id)
        }
        assertControlsInside(element(AXID.reader), window, "the reader")
        saveScreenshot("layout-narrow320-reader")
    }

    func test_notesPanelControlsFit() throws { try checkNotesPanelControls() }
}

/// A narrow window (a Split View / Slide Over width: the root laid out 400 pt wide with a compact size class,
/// `LECTURAS_UI_TEST_WIDTH`): the compact header and the two-row chips fit.
@MainActor
final class PadNarrowWindowUITests: PadUITestCase {
    override var orientation: UIDeviceOrientation { .portrait }

    func test_compactLibraryFits() throws {
        for i in 0..<3 { try shared.addPDF("Ventana angosta \(i)", pages: 3, index: false, tags: ["común"]) }
        launch(environment: ["LECTURAS_UI_TEST_WIDTH": "400"])
        let header = element(AXID.header)
        XCTAssertTrue(header.waitForExistence(timeout: uiTimeout))
        let root = header.frame
        XCTAssertLessThanOrEqual(root.width, 401, "the narrow root is \(root)")
        for id in [AXID.loadButton, AXID.settingsButton, AXID.searchField, AXID.viewToggle, AXID.chipTags, AXID.chipSort] {
            let e = element(id)
            XCTAssertTrue(e.waitForExistence(timeout: uiTimeout), "\(id) not found")
            XCTAssertTrue(CGRect(x: root.minX - 1, y: 0, width: root.width + 2, height: 5000).contains(e.frame),
                          "\(id) \(e.frame) is outside the 400 pt window \(root)")
        }
        XCTAssertFalse(element(AXID.chipTags).frame.intersects(element(AXID.chipSort).frame), "«Etiquetas» under the sort menu")
        // Review round 3: the counter «1 de 3 · ←/→ o deslizá» was drawn over «Ficha».
        XCTAssertFalse(element(AXID.focusCounter).frame.intersects(element(AXID.focusFicha).frame), "the counter is over «Ficha»")
        XCTAssertFalse(element(AXID.focusCounter).frame.intersects(element(AXID.focusRead).frame), "the counter is over «Leer»")
        tap(AXID.viewToggle)
        XCTAssertTrue(waitUntil { self.element(AXID.viewToggle).label.contains("Focus") }, "the view toggle did not switch to Cuadrícula")
        saveScreenshot("layout-narrow-library")
    }
}
