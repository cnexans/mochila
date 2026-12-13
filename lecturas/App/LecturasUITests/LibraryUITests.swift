import LecturasCore
import XCTest

/// Library acceptance criteria on the Mac (docs/SPEC.md CA2, CA3, CA18, CA22, CA23).
final class LibraryUITests: LecturasUITestCase {
    /// CA2: chips by category («Guías» = both guide categories), length and the «Todos» reset give the expected books.
    func test_CA2_chipsFilterTheShownBooks() throws {
        let short = try shared.addPDF("Apunte corto", pages: 5, index: false, category: "apuntes")
        let medium = try shared.addPDF("Guia media", pages: 120, index: false, category: "guias-teoricas")
        let long = try shared.addPDF("Practica larga", pages: 320, index: false, category: "guias-practicas")
        launch()
        click(AXID.viewGrid)
        for b in [short, medium, long] {
            XCTAssertTrue(element(AXID.gridItem(b.id)).waitForExistence(timeout: uiTimeout), b.title)
        }
        click(AXID.chipGuides)
        XCTAssertTrue(waitUntil { !self.element(AXID.gridItem(short.id)).exists }, "«Guías» hides the notes")
        XCTAssertTrue(element(AXID.gridItem(medium.id)).exists)
        XCTAssertTrue(element(AXID.gridItem(long.id)).exists)
        click(AXID.chipLength(LengthBucket.largo.rawValue))
        XCTAssertTrue(waitUntil { !self.element(AXID.gridItem(medium.id)).exists }, "«Largo» hides the 120-page book")
        XCTAssertTrue(element(AXID.gridItem(long.id)).exists)
        click(AXID.chipAll)
        click(AXID.chipLength(LengthBucket.largo.rawValue))
        XCTAssertTrue(waitUntil { self.element(AXID.gridItem(short.id)).exists && self.element(AXID.gridItem(medium.id)).exists })
        XCTAssertTrue(axText(element(AXID.bookCount)).contains("3"), axText(element(AXID.bookCount)))
    }

    /// CA3: a phrase only on page 312 → that book's page 312 first among text hits → the reader opens on page 312
    /// with the in-book search primed.
    func test_CA3_searchOpensPage312() throws {
        let book = try shared.addPDF("Manual del faro", pages: 400, extra: [312: "el guardián encendió la linterna sumergida"])
        try shared.addPDF("Otro libro", pages: 20)
        launch()
        app.typeKey("f", modifierFlags: .command)
        let field = element(AXID.searchField)
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout))
        field.typeText("\"linterna sumergida\"")
        let hit = element(AXID.searchHit(0))
        XCTAssertTrue(hit.waitForExistence(timeout: 15), "no text hit")
        XCTAssertTrue(axText(hit).contains("312"), axText(hit))
        hit.click()
        XCTAssertTrue(element(AXID.reader).waitForExistence(timeout: 15), "the reader did not open")
        XCTAssertTrue(page(312).waitForExistence(timeout: 15), "page 312 is not on screen")
        XCTAssertTrue(waitUntil { self.axText(self.element(AXID.readerLocation)).contains("312") },
                      axText(element(AXID.readerLocation)))
        // The library's (now hidden) search field gave the keyboard back: → turns the page (review round 1: it kept
        // the field editor, so page keys and ⌘Z went to the invisible query).
        let before = axText(element(AXID.readerLocation))
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil { self.axText(self.element(AXID.readerLocation)) != before },
                      "→ did not turn the page after opening a hit: \(axText(element(AXID.readerLocation)))")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil { self.axText(self.element(AXID.readerLocation)) == before }, axText(element(AXID.readerLocation)))
        // The phrase is marked on the page and the in-book search holds the query (its bar opens with ⌘F).
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(element(AXID.inBookHit(0)).waitForExistence(timeout: 10), "the phrase is not listed as a hit")
        XCTAssertTrue(axText(element(AXID.inBookHit(0))).contains("312"), axText(element(AXID.inBookHit(0))))
        XCTAssertEqual(try shared.book(book.id)?.id, book.id)
    }

    /// CA22 (+ CA1 through the app): the batch lists each file's status; the originals stay untouched.
    func test_CA22_importListShowsEachStatus() throws {
        let existing = try shared.addPDF("Ya cargado", pages: 3, index: false)
        let a = try shared.write("nuevo-a.pdf", Fixtures.pdf(pages: Fixtures.textPages(4), title: "Nuevo A", author: "Ana"))
        let b = try shared.write("nuevo-b.pdf", Fixtures.pdf(pages: Fixtures.textPages(6), title: "Nuevo B", author: "Beto"))
        let dup = try shared.write("copia.pdf", try Data(contentsOf: shared.files.appendingPathComponent("Ya-cargado.pdf")))
        let junk = try shared.write("notas.txt", Data("hola".utf8))
        let before = try [a, b, dup].map { try Data(contentsOf: $0) }
        launch(open: [a, b, dup, junk])
        click(AXID.loadButton)
        XCTAssertTrue(element(AXID.importSheet).waitForExistence(timeout: uiTimeout), "the import list did not show")
        var labels: [String] = []
        XCTAssertTrue(waitUntil(timeout: 30) {
            labels = (0..<4).map { self.axText(self.element(AXID.importRow($0))) }
            return labels.allSatisfy { !$0.contains("En espera") && !$0.isEmpty }
        }, labels.joined(separator: " | "))
        let joined = labels.joined(separator: " | ")
        XCTAssertEqual(labels.filter { $0.contains("Cargado") }.count, 2, joined)
        XCTAssertTrue(labels.contains { $0.contains("Omitido") && $0.contains(existing.title) }, joined)
        XCTAssertTrue(labels.contains { $0.localizedCaseInsensitiveContains("rechazado") }, joined)
        XCTAssertEqual(try [a, b, dup].map { try Data(contentsOf: $0) }, before, "originals untouched")
        // The ficha walk over the new books follows (step 7); skipping it closes the batch.
        XCTAssertTrue(element(AXID.ficha).waitForExistence(timeout: 15), "the ficha of the new books did not open")
        XCTAssertEqual(try shared.library.books().count, 3)
    }

    func testGridClickResumesReading() throws {
        let book = try shared.addPDF("Lectura directa", pages: 3, index: false)
        launch()
        click(AXID.viewGrid)
        click(AXID.gridItem(book.id))
        XCTAssertTrue(element(AXID.readerBack).waitForExistence(timeout: uiTimeout))
    }

    /// CA18: the ficha's tag field suggests the existing spelling and reuses it.
    func test_CA18_fichaTagAutocompleteReusesTheTag() throws {
        let tagged = try shared.addPDF("Con etiqueta", pages: 3, index: false, tags: ["Juegos de rol"])
        let plain = try shared.addPDF("Sin etiqueta", pages: 3, index: false)
        launch()
        click(AXID.viewGrid)
        let cell = element(AXID.gridItem(plain.id))
        XCTAssertTrue(cell.waitForExistence(timeout: uiTimeout))
        cell.rightClick()
        app.menuItems["Ficha"].firstMatch.click()
        XCTAssertTrue(element(AXID.ficha).waitForExistence(timeout: uiTimeout), "the ficha did not open")
        let input = element(AXID.fichaTagInput)
        XCTAssertTrue(input.waitForExistence(timeout: uiTimeout))
        input.click()
        input.typeText("juegos de")
        let suggestion = element(AXID.fichaTagSuggestion(0))
        XCTAssertTrue(suggestion.waitForExistence(timeout: uiTimeout), "no suggestion")
        XCTAssertTrue(axText(suggestion).contains("Juegos de rol"), axText(suggestion))
        suggestion.click()
        XCTAssertTrue(waitUntil { (try? self.shared.book(plain.id))??.tags == ["Juegos de rol"] }, "the tag was not reused")
        XCTAssertEqual(try shared.library.tags().count, 1, "no second spelling")
        XCTAssertEqual(try shared.book(tagged.id)?.tags, ["Juegos de rol"])
    }

    /// CA23 (partial): every button and text field on the library and the reader has a Spanish label.
    func test_CA23_controlsHaveLabels() throws {
        let b = try shared.addPDF("Etiquetado", pages: 4, index: false)
        launch()
        func unlabeled() -> [String] {
            var out: [String] = []
            for kind in [XCUIElement.ElementType.button, .textField, .slider, .checkBox, .popUpButton, .menuButton] {
                // The window's traffic lights (`_XCUI:` identifiers) are AppKit's own.
                for e in app.descendants(matching: kind).allElementsBoundByIndex where e.exists && e.isHittable && !e.identifier.hasPrefix("_XCUI:") {
                    let text = e.label.trimmingCharacters(in: .whitespaces)
                    let title = (e.title).trimmingCharacters(in: .whitespaces)
                    let placeholder = (e.placeholderValue ?? "").trimmingCharacters(in: .whitespaces)
                    if text.isEmpty && title.isEmpty && placeholder.isEmpty { out.append("\(kind.rawValue) \(e.identifier) \(e.frame)") }
                }
            }
            return out
        }
        XCTAssertEqual(unlabeled(), [], "library")
        // Each option of a segmented control keeps its own name (review round 1: both read «Vista»).
        XCTAssertEqual(element(AXID.viewFocus).label, "Focus")
        XCTAssertEqual(element(AXID.viewGrid).label, "Cuadrícula")
        click(AXID.focusRead)
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        XCTAssertEqual(unlabeled(), [], "reader")
        XCTAssertNotNil(try shared.book(b.id))
    }

    /// CA23 (review round 2): the system accessibility audit on the library (Focus, Cuadrícula) finds nothing in the app's
    /// own elements, and the Focus carousel is labelled «Título, de Autor, …».
    func test_CA23_accessibilityAudit() throws {
        let b = try shared.addPDF("Auditoría", author: "Ana Pérez", pages: 4, index: false)
        try shared.addPDF("Segundo", author: "Luis Gómez", pages: 200, index: false)
        launch()
        let carousel = element(AXID.carousel)
        XCTAssertTrue(carousel.waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(carousel.label.contains(", de "), "«Título, de Autor, …»: \(carousel.label)")
        XCTAssertTrue(carousel.label.contains("páginas"), carousel.label)
        func audit(_ screen: String) throws {
            var issues: [String] = []
            try app.performAccessibilityAudit(for: [.sufficientElementDescription]) { issue in
                // Not ours: the window's controls (traffic lights), AppKit's tooltip (helpTag) and Touch Bar, and the
                // window's root content group.
                guard let e = issue.element, e.exists, !e.identifier.hasPrefix("_XCUI:"),
                      ![.helpTag, .touchBar, .group].contains(e.elementType) else { return true }
                issues.append("\(issue.auditType.rawValue) \(e.elementType.rawValue) id=\(e.identifier) «\(e.label)» \(e.frame): \(issue.compactDescription)")
                return true
            }
            XCTAssertEqual(issues, [], "accessibility audit, \(screen):\n" + issues.joined(separator: "\n"))
        }
        try audit("Focus")
        click(AXID.viewGrid)
        XCTAssertTrue(element(AXID.gridItem(b.id)).waitForExistence(timeout: uiTimeout))
        try audit("Cuadrícula")
        // The reader is not audited on the Mac yet: the audit reports «Unknown role» for the scrubber (a custom
        // adjustable slider) and the spread's page container (docs/APP_NOTES.md «Tests»); its labels are
        // test_CA23_controlsHaveLabels'.
    }
}
