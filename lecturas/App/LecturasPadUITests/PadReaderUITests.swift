import LecturasCore
@_spi(Lecturas) import LibretaCore
import XCTest

/// The iPad acceptance criteria on the simulator (docs/SPEC.md «Acceptance criteria»; docs/APP_NOTES.md «iPad tests»).
@MainActor
final class PadReaderUITests: PadUITestCase {
    func testPanelRestoresChromeAndExpands() throws {
        let b = try shared.addPDF("Panel", pages: 3, index: false)
        launch(book: b.id)
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        tap(AXID.readerNotes)
        XCTAssertTrue(element(AXID.notesPanel).waitForExistence(timeout: uiTimeout))
        pagePoint(1, 300, 420).tap()
        XCTAssertTrue(waitUntil { !self.element(AXID.readerNotes).exists })
        pagePoint(1, 300, 420).tap()
        XCTAssertTrue(element(AXID.readerNotes).waitForExistence(timeout: uiTimeout))
        let grip = app.buttons["Notas en pantalla completa"].firstMatch
        XCTAssertTrue(grip.waitForExistence(timeout: uiTimeout))
        let start = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -510, dy: 0)),
                    withVelocity: 1500, thenHoldForDuration: 0)
        XCTAssertTrue(waitUntil { !self.page(1).exists })
        tapButton("Volver al panel")
        XCTAssertTrue(page(1).waitForExistence(timeout: uiTimeout))
    }

    func testExpandedStickyErasesAndCopies() throws {
        let b = try shared.addPDF("Adhesiva", pages: 2, index: false)
        launch(book: b.id, fingerAnnotates: true)
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        tap(AXID.tool("sticky"))
        pagePoint(1, 300, 350).tap()
        tapButton("Ampliar nota")
        let ink = element(AXID.stickyInk)
        XCTAssertTrue(waitUntil { ink.frame.width > 400 })
        func draw(_ y: CGFloat) {
            ink.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: y))
                .press(forDuration: 0.06, thenDragTo: ink.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: y)),
                       withVelocity: 450, thenHoldForDuration: 0.05)
        }
        func count() -> Int? { try? shared.library.stickyNotes(bookId: b.id).first?.strokes.count }
        draw(0.15)
        draw(0.32)
        XCTAssertTrue(waitUntil { count() == 2 })
        tapButton("Borrar trazos")
        draw(0.15)
        XCTAssertTrue(waitUntil { count() == 1 })
        tapButton("Más opciones de la nota")
        tapButton("Copiar a una hoja de página")
        XCTAssertTrue(element(AXID.notesCanvas).waitForExistence(timeout: uiTimeout))
        XCTAssertEqual(count(), 1)
        XCTAssertEqual(try shared.library.sheets(bookId: b.id).first?.refLabel, "p. 1")
    }

    /// CA4: in Mano (every opening, D19) a Pencil drag turns the page and creates nothing; with another tool a finger
    /// still turns pages (fingers navigate unless «Anotar con el dedo», D29).
    func test_CA4_manoPencilDragTurnsThePageAndCreatesNothing() throws {
        let b = try shared.addPDF("Pasar paginas", pages: 12, index: false)
        launch(book: b.id, pencilTouches: true)
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        let before = try counts(b.id)
        drag(page: 1, from: (480, 420), to: (60, 430))
        XCTAssertTrue(waitUntil { !self.page(1).exists }, "the Pencil drag in Mano did not turn the page")
        XCTAssertTrue(try counts(b.id) == before, "Mano created something")
        let shown = visiblePages(upTo: 12)
        XCTAssertFalse(shown.isEmpty)

        // Fingers, with «Resaltar texto» selected: the drag still turns (back) and nothing is created.
        relaunch(book: "\(b.id)@3")
        let start = visiblePages(upTo: 12)
        XCTAssertFalse(start.isEmpty, "no page on screen")
        tap(AXID.tool("highlight"))
        let first = try XCTUnwrap(start.first)
        drag(page: first, from: (80, 420), to: (520, 430))
        XCTAssertTrue(waitUntil { !self.page(first).exists }, "a finger drag did not turn the page")
        XCTAssertTrue(try counts(b.id) == before, "a finger annotated without «Anotar con el dedo»")
        saveScreenshot("ca4-after-turn")
    }

    /// CA5: a highlight (dragged over the text), a free marker stroke, a sticky note with text and a bookmark survive
    /// quitting and relaunching. Finger-driven with «Anotar con el dedo» on (D53; the Pencil path is CA4/CA7 and the
    /// recorded Pencil + palm replay of the logic tests).
    func test_CA5_annotationsSurviveRelaunch() throws {
        let b = try shared.addPDF("Anotar y volver", pages: 3, index: false)
        launch(book: b.id, fingerAnnotates: true)
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))

        tap(AXID.tool("highlight"))
        drag(page: 1, from: (48, 57), to: (300, 60), velocity: 300)
        XCTAssertTrue(waitUntil { (try? self.shared.library.highlights(bookId: b.id).count) == 1 }, "no highlight")
        let highlight = try XCTUnwrap(try shared.library.highlights(bookId: b.id).first)
        XCTAssertTrue(highlight.text.contains("Pagina 1"), highlight.text)

        tap(AXID.tool("marker"))
        drag(page: 1, from: (100, 600), to: (420, 640), velocity: 300)
        XCTAssertTrue(waitUntil { (try? self.shared.library.markerStrokeCount(bookId: b.id)) == 1 }, "no marker stroke")
        let stroke = try XCTUnwrap(try shared.library.markerStrokes(bookId: b.id).first)
        XCTAssertGreaterThan(stroke.stroke.count, 40, "the stroke kept its samples")

        tap(AXID.tool("sticky"))
        pagePoint(1, 450, 300).tap()
        XCTAssertTrue(element(AXID.stickyCard).waitForExistence(timeout: uiTimeout), "the sticky card did not open")
        tapButton("Escribir con teclado")
        let text = element(AXID.stickyText)
        XCTAssertTrue(text.waitForExistence(timeout: uiTimeout), "no text field in the sticky card")
        text.tap()
        text.typeText("Revisar la demostración")
        tap(AXID.stickyClose)
        XCTAssertTrue(waitUntil { (try? self.shared.library.stickyNotes(bookId: b.id).first?.text) == "Revisar la demostración" },
                      "the sticky text was not stored")

        tap(AXID.readerBookmark)
        XCTAssertTrue(waitUntil { (try? self.shared.library.bookmarks(bookId: b.id).count) == 1 }, "no bookmark")
        let stored = try counts(b.id)
        XCTAssertTrue(stored == (1, 1, 1, 1), "\(stored)")
        let sticky = try XCTUnwrap(try shared.library.stickyNotes(bookId: b.id).first)

        relaunch(book: b.id)
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        XCTAssertTrue(try counts(b.id) == stored)
        XCTAssertTrue(element(AXID.stickyIcon(sticky.id)).waitForExistence(timeout: uiTimeout), "the sticky icon is not on the page")
        XCTAssertTrue(element(AXID.readerRibbon(1)).exists, "the bookmark ribbon is not on the page")
        saveScreenshot("ca5-after-relaunch")
    }

    /// CA7: a sheet started on page 47 carries «p. 47»; after reading on, its chip brings the reader back to page 47.
    func test_CA7_sheetChipJumpsBackToItsPage() throws {
        let b = try shared.addPDF("Notas en la 47", pages: 60, index: false)
        launch(book: "\(b.id)@47", pencilTouches: true)
        XCTAssertTrue(page(47).waitForExistence(timeout: 15))
        tap(AXID.readerNotes)
        let panel = element(AXID.notesPanel)
        XCTAssertTrue(panel.waitForExistence(timeout: uiTimeout), "the notes panel did not open")
        XCTAssertGreaterThan(panel.frame.width, app.windows.firstMatch.frame.width * 0.3, "the landscape panel is ~40 %")
        let canvas = element(AXID.notesCanvas)
        XCTAssertTrue(canvas.waitForExistence(timeout: uiTimeout), "no notes canvas")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.25))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.3)),
                   withVelocity: 300, thenHoldForDuration: 0.05)
        XCTAssertTrue(waitUntil { (try? self.shared.library.sheets(bookId: b.id).count) == 1 }, "the first stroke did not create the sheet")
        XCTAssertEqual(try shared.library.sheets(bookId: b.id).first?.refLabel, "p. 47")
        XCTAssertTrue(axText(element(AXID.notesRefChip)).contains("47"), axText(element(AXID.notesRefChip)))

        // Read on (Mano: the Pencil turns pages), twice.
        for _ in 0..<2 {
            let shown = visiblePages(upTo: 60)
            let p = try XCTUnwrap(shown.last, "no page on screen")
            drag(page: p, from: (500, 420), to: (60, 430))
            XCTAssertTrue(waitUntil { !self.page(p).exists }, "the drag did not turn from page \(p)")
        }
        XCTAssertFalse(page(47).exists)
        XCTAssertTrue(axText(element(AXID.notesRefChip)).contains("47"), "the sheet stays while reading on (D35)")
        tap(AXID.notesRefChip)
        XCTAssertTrue(page(47).waitForExistence(timeout: uiTimeout), "the chip did not go back to page 47")
        saveScreenshot("ca7-sheet-p47")
    }
}

@MainActor
final class PadLibraryUITests: PadUITestCase {
    func testSearchAndCombineManySubjects() throws { try checkSubjectPickers() }

    func testFichaAssignAndClearSubject() throws {
        try shared.addPDF("Manual", pages: 2, index: false)
        launch()
        tap(AXID.focusFicha)
        XCTAssertTrue(app.staticTexts["Tipo de documento"].waitForExistence(timeout: uiTimeout))
        tap(AXID.fichaSubject)
        app.buttons["Nueva categoría…"].tap()
        let alert = app.alerts.firstMatch
        let field = alert.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout))
        field.tap()
        field.typeText("Óptica")
        alert.buttons["Asignar"].tap()
        XCTAssertTrue(waitUntil { self.element(AXID.fichaSubject).value as? String == "Óptica" })
        tap(AXID.fichaClose)
        tap(AXID.focusFicha)
        tap(AXID.fichaSubject)
        app.buttons["Sin categoría"].tap()
        XCTAssertTrue(waitUntil { self.element(AXID.fichaSubject).value as? String == "Sin categoría" })
    }

    func testViewAllOpensGalleryForCurrentDocumentType() throws {
        let book = try shared.addPDF("Libro", pages: 2, index: false, category: "libros")
        let paper = try shared.addPDF("Artículo", pages: 3, index: false, category: "papers")
        launch(arguments: ["-LecturasTestSubjects", "{ \(book.sha256) = Historia; \(paper.sha256) = Redes; }"])
        tap(AXID.typeFilter)
        tap(AXID.chipCategory(paper.category.id))
        tap(AXID.chipCategories)
        XCTAssertTrue(app.buttons["Ver todas"].waitForExistence(timeout: uiTimeout))
        tap("subjects.confirm")
        let card = app.buttons["Redes, 1"]
        XCTAssertTrue(card.waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(app.buttons["Historia, 1"].exists)
        tap(AXID.chipCategories)
        XCTAssertTrue(app.buttons["Listo"].waitForExistence(timeout: uiTimeout))
        tap("subjects.confirm")
        card.tap()
        XCTAssertTrue(waitUntil { self.axText(self.element(AXID.focusTitle)) == "Artículo" })
    }

    func testViewModesSwitchFocusGridAndTopics() throws {
        let book = try shared.addPDF("Vista", pages: 2, index: false)
        launch()
        tap(AXID.viewToggle)
        XCTAssertTrue(element(AXID.gridItem(book.id)).waitForExistence(timeout: uiTimeout))
        tap(AXID.viewToggle)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sin categoría")).firstMatch.waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(app.staticTexts["Categorías de libros"].exists)
        XCTAssertFalse(app.buttons["Seleccionar"].exists)
        tap(AXID.viewToggle)
        // Estante: a tap on the book opens its card; the card's button resumes reading.
        XCTAssertTrue(element(AXID.shelfItem(book.id)).waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(element(AXID.continueRow).exists)
        tap(AXID.shelfItem(book.id))
        XCTAssertTrue(element(AXID.shelfCardRead).waitForExistence(timeout: uiTimeout))
        tap(AXID.shelfCardClose)
        XCTAssertTrue(waitUntil { !self.element(AXID.shelfCard).exists })
        tap(AXID.viewToggle)
        XCTAssertTrue(element(AXID.carousel).waitForExistence(timeout: uiTimeout))
    }

    func testTopicPreviewRemembersExpansionAcrossCountsAndFilters() throws {
        let phrases = ["coral reefs", "solar energy", "machine learning", "metric space",
                       "vector space", "text generation", "public health", "mental health"]
        for (i, phrase) in phrases.enumerated() {
            for j in 0..<4 {
                try shared.addPDF("Material \(i)-\(j)", pages: 2,
                                  extra: [1: "\(phrase) and \(phrase) and \(phrase)"],
                                  category: j.isMultiple(of: 2) ? "libros" : "papers")
            }
        }
        launch()
        tap(AXID.settingsButton)
        tap(AXID.settingsSection("categorias"))
        tap("settings.organizeOffline")
        tap("topics.k.4")
        tap("topics.expandAll")
        XCTAssertEqual(element("topics.expandAll").label, "Contraer todo")
        tap("topics.type.Papers")
        tap("topics.k.10")
        XCTAssertTrue(waitUntil { self.element("topics.expandAll").label == "Desplegar todo" })
        tap("topics.k.4")
        XCTAssertTrue(waitUntil { self.element("topics.expandAll").label == "Contraer todo" })
        tap("topics.all")
        tap("topics.expandAll")
        tap("subjects.cancel")
        XCTAssertTrue(element(AXID.settingsDone).waitForExistence(timeout: uiTimeout))
    }

    func testOfflineSubject() throws {
        try shared.addPDF("Material", pages: 2, extra: [1: "Machine learning and neural networks"], index: true, category: "libros", tags: ["Matemáticas"])
        launch()
        tap(AXID.settingsButton)
        tap(AXID.settingsSection("categorias"))
        tap("settings.organizeOffline")
        let apply = element("subjects.apply")
        XCTAssertTrue(apply.waitForExistence(timeout: uiTimeout))
        let field = element("topic.name.Informática")
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.6))
            .press(forDuration: 0.05, thenDragTo: apply.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1)))
        XCTAssertTrue(field.exists)
        tap("topics.expand.Informática")
        XCTAssertTrue(app.staticTexts["Material"].waitForExistence(timeout: uiTimeout))
        tap("topics.expand.Informática")
        tap("subjects.apply")
        tap(AXID.settingsDone)
        tap(AXID.chipCategories)
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Informática")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: uiTimeout))
    }

    func testCategoryMenuIgnoresImportedTags() throws {
        try shared.addPDF("Aritmética", pages: 2, index: false, category: "libros", tags: ["Matemáticas"])
        try shared.addPDF("Dragones", pages: 3, index: false, category: "libros", tags: ["Juegos", "Dungeons & Dragons"])
        launch()
        tap(AXID.chipCategories)
        let role = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Juegos de rol")).firstMatch
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sin categoría")).firstMatch.waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(role.exists)
    }

    func testClearingSubjectKeepsDocumentChip() throws {
        try shared.addPDF("Libro", pages: 2, index: false, category: "libros", tags: ["Matemáticas"])
        let article = try shared.addPDF("Artículo", pages: 3, index: false, category: "papers", tags: ["Matemáticas"])
        launch()
        tap(AXID.typeFilter)
        tap(AXID.chipCategory(article.category.id))
        tap(AXID.chipCategories)
        let math = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sin categoría")).firstMatch
        XCTAssertTrue(math.waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Papers (")).firstMatch.exists)
        math.tap()
        tap("subjects.confirm")
        tap(AXID.chipCategories)
        app.buttons["Limpiar"].tap()
        XCTAssertTrue(app.buttons["Quitar filtro"].waitForExistence(timeout: uiTimeout))
        tap("subjects.confirm")
        XCTAssertTrue(waitUntil { self.axText(self.element(AXID.focusTitle)) == "Artículo" })
        XCTAssertEqual(element(AXID.typeFilter).value as? String, "Papers")
    }

    func testMetadataHitOpensReaderWithoutLibraryKeyboard() throws {
        let book = try shared.addPDF("Manual del faro", pages: 4, index: false)
        launch()
        tap(AXID.searchField)
        element(AXID.searchField).typeText("Manual")
        tap(AXID.searchBook(book.id))
        XCTAssertTrue(element(AXID.reader).waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil { !self.app.keyboards.firstMatch.exists })
    }

    /// CA3: a text hit of the library search opens the book on its page.
    func test_CA3_searchHitOpensThePage() throws {
        let book = try shared.addPDF("Manual del faro", pages: 400, extra: [312: "el guardián encendió la linterna sumergida"])
        try shared.addPDF("Otro libro", pages: 20)
        launch()
        let field = element(AXID.searchField)
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout))
        field.tap()
        field.typeText("\"linterna sumergida\"")
        let hit = element(AXID.searchHit(0))
        XCTAssertTrue(hit.waitForExistence(timeout: 15), "no text hit")
        XCTAssertTrue(axText(hit).contains("312"), axText(hit))
        hit.tap()
        XCTAssertTrue(element(AXID.reader).waitForExistence(timeout: 15), "the reader did not open")
        XCTAssertTrue(page(312).waitForExistence(timeout: 15), "page 312 is not on screen")
        XCTAssertTrue(waitUntil { self.axText(self.element(AXID.readerLocation)).contains("312") },
                      axText(element(AXID.readerLocation)))
        XCTAssertEqual(try shared.book(book.id)?.id, book.id)
        saveScreenshot("ca3-page-312")
    }

    /// The Focus carousel follows a finger swipe (Pencil-first app, fingers navigate) and «Leer» opens the book.
    func test_focusSwipeAndRead() throws {
        try shared.addPDF("Primero", pages: 4, index: false)
        try shared.addPDF("Segundo", pages: 4, index: false)
        try shared.addPDF("Tercero", pages: 4, index: false)
        launch()
        let carousel = element(AXID.carousel)
        XCTAssertTrue(carousel.waitForExistence(timeout: uiTimeout), "no Focus carousel")
        let title = element(AXID.focusTitle)
        XCTAssertTrue(title.waitForExistence(timeout: uiTimeout))
        let first = axText(title)
        carousel.swipeLeft()
        XCTAssertTrue(waitUntil { self.axText(title) != first }, "the swipe did not move the carousel")
        tap(AXID.focusRead)
        XCTAssertTrue(element(AXID.reader).waitForExistence(timeout: 15), "«Leer» did not open the reader")
        saveScreenshot("focus-read")
    }

    /// Review round 3 (perf-ipad): open a book from Focus, go back, open it again at once, three times.
    func test_reopenFromFocusRightAfterGoingBack() throws {
        let b = try shared.addPDF("Abrir otra vez", pages: 5, index: false)
        launch()
        for k in 0..<3 {
            tap(AXID.focusRead)
            XCTAssertTrue(page(1).waitForExistence(timeout: 20), "opening \(k + 1): the first page did not show")
            tap(AXID.readerBack)
            XCTAssertTrue(waitUntil { !self.element(AXID.reader).exists }, "the reader did not close")
            XCTAssertTrue(element(AXID.focusRead).waitForExistence(timeout: uiTimeout))
        }
        XCTAssertNotNil(try shared.book(b.id)?.progress, "no reading progress recorded")
    }

    /// CA25 in the app (review round 3: only the core pinned page labels): a PDF with roman front matter (i–iv, then
    /// 1, 2, …) shows its printed labels in the top bar and the scrubber, the Índice, the sheet's reference and the
    /// in-book search hits.
    func test_CA25_pageLabelsInTheReader() throws {
        let pages = Fixtures.textPages(12, extra: [3: "una palabra singular", 7: "otra palabra singular"])
        let url = try shared.write("etiquetas.pdf", Fixtures.pdf(pages: pages, title: "Con números romanos", author: "Prueba",
                                                                  romanPages: 4, outline: [("Prefacio", 2), ("Capítulo uno", 5)]))
        let b = try XCTUnwrap(try shared.add([url]).first)
        launch(book: "\(b.id)@3")
        XCTAssertTrue(page(3).waitForExistence(timeout: 15))
        // «p. iii de 12», or «p. ii–iii de 12» where landscape shows spreads.
        XCTAssertTrue(waitUntil { let t = self.axText(self.element(AXID.readerScrubberLabel)); return t.contains("iii de 12") && t.hasPrefix("p. ") },
                      "scrubber: \(axText(element(AXID.readerScrubberLabel)))")
        XCTAssertTrue(axText(element(AXID.readerLocation)).contains("iii"), axText(element(AXID.readerLocation)))
        tap(AXID.readerTOC)
        let prefacio = element(AXID.tocEntry("Prefacio")), uno = element(AXID.tocEntry("Capítulo uno"))
        XCTAssertTrue(prefacio.waitForExistence(timeout: uiTimeout), "no outline entry")
        XCTAssertTrue(axText(prefacio).contains("ii"), "Índice: \(axText(prefacio))")
        XCTAssertTrue(axText(uno).hasSuffix("1") || axText(uno).contains(" 1"), "Índice: \(axText(uno))")
        tap(AXID.readerTOC)
        tap(AXID.readerNotes)
        let chip = element(AXID.notesRefChip)
        XCTAssertTrue(chip.waitForExistence(timeout: uiTimeout), "no sheet reference chip")
        XCTAssertTrue(axText(chip).contains("p. ii"), "sheet (p. ii or iii in a spread): \(axText(chip))")
        tap(AXID.readerNotes)
        tap(AXID.readerSearch)
        let field = element(AXID.inBookField)
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout))
        field.typeText("singular")
        let hit = element(AXID.inBookHit(0)), second = element(AXID.inBookHit(1))
        XCTAssertTrue(second.waitForExistence(timeout: 20), "no search hits")
        XCTAssertTrue(axText(hit).contains("p. iii"), "hit: \(axText(hit))")
        XCTAssertTrue(axText(second).contains("p. 3"), "hit: \(axText(second))")
    }
}

@MainActor
final class PadPortraitPanelTests: PadUITestCase {
    override var orientation: UIDeviceOrientation { .portrait }

    func testSwipeUpAndDown() throws {
        let b = try shared.addPDF("Vertical", pages: 3, index: false)
        launch(book: b.id)
        tap(AXID.readerNotes)
        let grip = app.buttons["Notas en pantalla completa"].firstMatch
        XCTAssertTrue(grip.waitForExistence(timeout: uiTimeout))
        let start = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -370)),
                    withVelocity: 1500, thenHoldForDuration: 0)
        XCTAssertTrue(waitUntil { !self.page(1).exists })
        let back = app.buttons["Volver al panel"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        back.press(forDuration: 0.05, thenDragTo: back.withOffset(CGVector(dx: 0, dy: 180)),
                   withVelocity: 1000, thenHoldForDuration: 0)
        XCTAssertTrue(page(1).waitForExistence(timeout: uiTimeout))
    }
}


@MainActor
final class PadSubjectPortraitTests: PadUITestCase {
    override var orientation: UIDeviceOrientation { .portrait }
    override var appearance: String { "dark" }

    func testSearchAndCombineManySubjects() throws { try checkSubjectPickers() }
}

private extension PadUITestCase {
    func checkSubjectPickers() throws {
        var entries: [String] = []
        let subjects = ["Álgebra lineal", "Aprendizaje automático", "Arquitecturas cognitivas para agentes de lenguaje",
                        "Biología celular", "Cálculo diferencial", "Embeddings de texto", "Física de partículas",
                        "Generación aumentada por recuperación", "Historia del arte", "Modelos de lenguaje",
                        "Redes neuronales", "Seguridad de agentes", "Teoría de números", "Visión artificial"]
        for (i, name) in subjects.enumerated() {
            let book = try shared.addPDF("Documento \(i)", pages: 2, index: false)
            entries.append("\"\(book.sha256)\" = \"\(name)\";")
        }
        launch(arguments: ["-LecturasTestSubjects", "{" + entries.joined() + "}"])
        tap(AXID.chipCategories)
        let first = app.buttons[subjects[0]]
        XCTAssertTrue(first.waitForExistence(timeout: uiTimeout))
        first.tap()
        XCTAssertTrue(element("subjects.confirm").label.contains("1"))
        saveScreenshot("categorias-filtro")
        let search = element("subjects.search")
        search.tap()
        search.typeText("vision")
        app.buttons["Visión artificial"].tap()
        tap("subjects.confirm")
        XCTAssertTrue(waitUntil { self.axText(self.element(AXID.chipCategories)).contains("Visión artificial") })
        tap(AXID.focusFicha)
        tap(AXID.fichaSubject)
        XCTAssertTrue(element("subjects.search").waitForExistence(timeout: uiTimeout))
        saveScreenshot("categorias-ficha")
        element("subjects.search").tap()
        element("subjects.search").typeText("parti fis")
        app.buttons["Física de partículas"].tap()
        XCTAssertTrue(waitUntil { self.element(AXID.fichaSubject).value as? String == "Física de partículas" })
    }
}
