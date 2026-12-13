import LecturasCore
import PDFKit
import XCTest

/// Reader acceptance criteria on the Mac (docs/SPEC.md CA4, CA5, CA6, CA20).
final class ReaderUITests: LecturasUITestCase {
    private func counts(_ id: String) throws -> [Int] {
        [try shared.library.highlights(bookId: id).count, try shared.library.markerStrokeCount(bookId: id),
         try shared.library.stickyNotes(bookId: id).count, try shared.library.bookmarks(bookId: id).count]
    }

    /// CA4: with Mano a mouse drag turns the page and creates nothing; arrows and a Space tap turn too (CA20).
    func test_CA4_handDragTurnsThePageAndCreatesNothing() throws {
        let b = try shared.addPDF("Pasar paginas", pages: 12)
        let log = shared.exports.appendingPathComponent("turns.log")
        launch(book: b.id, environment: ["LECTURAS_UI_TEST_TURN_LOG": log.path])
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        let before = try counts(b.id)
        drag(page: 1, from: (480, 420), to: (80, 430))
        XCTAssertTrue(page(2).waitForExistence(timeout: uiTimeout), "the drag did not turn the page: \((try? String(contentsOf: log, encoding: .utf8)) ?? "no log") \(app.windows.firstMatch.frame)")
        XCTAssertFalse(page(1).exists)
        XCTAssertEqual(try counts(b.id), before, "Mano created something")
        // Keyboard: → turns, ← comes back, a Space tap turns.
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil { !self.page(2).exists }, "→ did not turn")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(page(2).waitForExistence(timeout: uiTimeout), "← did not come back")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(waitUntil { !self.page(2).exists }, "a Space tap did not turn")
        XCTAssertEqual(try counts(b.id), before)
    }

    /// CA5: highlight, marker stroke, sticky note with text and a bookmark survive quitting and relaunching.
    func test_CA5_annotationsSurviveRelaunch() throws {
        let b = try shared.addPDF("Anotar y volver", pages: 3)
        launch(book: b.id)
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))

        // Highlight: drag over the first line («Pagina 1», baseline at 62 pt from the top).
        click(AXID.tool("highlight"))
        drag(page: 1, from: (48, 57), to: (300, 60))
        XCTAssertTrue(waitUntil { (try? self.shared.library.highlights(bookId: b.id).count) == 1 }, "no highlight")
        let highlight = try XCTUnwrap(try shared.library.highlights(bookId: b.id).first)
        XCTAssertTrue(highlight.text.contains("Pagina 1"), highlight.text)

        // Marker.
        click(AXID.tool("marker"))
        drag(page: 1, from: (100, 600), to: (420, 640))
        XCTAssertTrue(waitUntil { (try? self.shared.library.markerStrokeCount(bookId: b.id)) == 1 }, "no marker stroke")

        // Sticky note with text.
        click(AXID.tool("sticky"))
        pagePoint(1, 450, 300).click()
        XCTAssertTrue(element(AXID.stickyCard).waitForExistence(timeout: uiTimeout), "the sticky card did not open")
        app.descendants(matching: .button).matching(NSPredicate(format: "label == 'Escribir con teclado'")).firstMatch.click()
        let text = element(AXID.stickyText)
        XCTAssertTrue(text.waitForExistence(timeout: uiTimeout), "no text field in the sticky card")
        text.click()
        text.typeText("Revisar la demostración")
        click(AXID.stickyClose)
        XCTAssertTrue(waitUntil { (try? self.shared.library.stickyNotes(bookId: b.id).first?.text) == "Revisar la demostración" },
                      "the sticky text was not stored")

        // Bookmark.
        click(AXID.readerBookmark)
        XCTAssertTrue(waitUntil { (try? self.shared.library.bookmarks(bookId: b.id).count) == 1 }, "no bookmark")
        let stored = try counts(b.id)
        XCTAssertEqual(stored, [1, 1, 1, 1])
        let sticky = try XCTUnwrap(try shared.library.stickyNotes(bookId: b.id).first)

        relaunch(book: b.id)
        XCTAssertTrue(page(1).waitForExistence(timeout: 15))
        XCTAssertEqual(try counts(b.id), stored)
        XCTAssertTrue(element(AXID.stickyIcon(sticky.id)).waitForExistence(timeout: uiTimeout), "the sticky icon is not on the page")
        XCTAssertTrue(element(AXID.readerRibbon(1)).exists, "the bookmark ribbon is not on the page")
        saveScreenshot("ca5-after-relaunch")
    }

    /// CA6: the TOC of a three-level outline lists every top entry, its branches open, the deepest entries jump to
    /// their pages, and the current section is marked.
    func test_CA6_threeLevelTOCJumps() throws {
        let b = try shared.addFixture("esquema.pdf")
        let doc = try XCTUnwrap(PDFDocument(url: shared.files.appendingPathComponent("esquema.pdf")))
        struct Entry { let title: String; let page: Int; let ancestors: [String] }
        var entries: [Entry] = []
        func clean(_ s: String?) -> String { (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func walk(_ o: PDFOutline, ancestors: [String]) {
            for i in 0..<o.numberOfChildren {
                guard let c = o.child(at: i) else { continue }
                let page = c.destination?.page.map { doc.index(for: $0) + 1 } ?? 0
                entries.append(Entry(title: clean(c.label), page: page, ancestors: ancestors))
                walk(c, ancestors: ancestors + [clean(c.label)])
            }
        }
        walk(try XCTUnwrap(doc.outlineRoot), ancestors: [])
        let target = try XCTUnwrap(entries.last { $0.ancestors.count == 2 && $0.page > 1 }, "the fixture has a third level")
        launch(book: b.id)
        click(AXID.readerTOC)
        XCTAssertTrue(element(AXID.sidePanel).waitForExistence(timeout: uiTimeout))
        for top in entries where top.ancestors.isEmpty {
            XCTAssertTrue(element(AXID.tocEntry(top.title)).waitForExistence(timeout: uiTimeout), "«\(top.title)» is not in the TOC")
        }
        for a in target.ancestors where !element(AXID.tocEntry(target.title)).exists {
            let toggle = element(AXID.tocToggle(a))
            if toggle.exists, axText(toggle).hasPrefix("Mostrar") { toggle.click() }
        }
        let entry = element(AXID.tocEntry(target.title))
        XCTAssertTrue(entry.waitForExistence(timeout: uiTimeout), "«\(target.title)» is not reachable in the TOC")
        entry.click()
        XCTAssertTrue(page(target.page).waitForExistence(timeout: uiTimeout), "the entry did not jump to page \(target.page)")
        XCTAssertTrue(waitUntil { entry.isSelected }, "the current section is not marked")
    }

    /// Índice of a PDF without an outline: every page as a thumbnail (past the old 400-page list), the pages on screen
    /// marked and scrolled into view; a thumbnail jumps to its page (review round 1).
    func test_CA6_noOutlineShowsEveryPageAsThumbnail() throws {
        let b = try shared.addPDF("Sin esquema", pages: 450, index: false)
        launch(book: "\(b.id)@430")
        XCTAssertTrue(page(430).waitForExistence(timeout: 15))
        click(AXID.readerTOC)
        XCTAssertTrue(element(AXID.sidePanel).waitForExistence(timeout: uiTimeout))
        let current = element(AXID.tocThumbnail(430))
        XCTAssertTrue(current.waitForExistence(timeout: uiTimeout), "page 430 has no thumbnail")
        XCTAssertTrue(waitUntil { current.isSelected }, "the current page is not marked")
        XCTAssertTrue(waitUntil { current.isHittable }, "the current page's thumbnail was not scrolled into view")
        let other = element(AXID.tocThumbnail(425))
        XCTAssertTrue(other.waitForExistence(timeout: uiTimeout))
        other.click()
        XCTAssertTrue(page(425).waitForExistence(timeout: uiTimeout), "the thumbnail did not jump to page 425")
        saveScreenshot("toc-thumbnails")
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
        // «p. iii de 12», or «p. ii–iii de 12» where the window shows spreads.
        XCTAssertTrue(waitUntil { let t = self.axText(self.element(AXID.readerScrubberLabel)); return t.contains("iii de 12") && t.hasPrefix("p. ") },
                      "scrubber: \(axText(element(AXID.readerScrubberLabel)))")
        XCTAssertTrue(axText(element(AXID.readerLocation)).contains("iii"), axText(element(AXID.readerLocation)))
        click(AXID.readerTOC)
        let prefacio = element(AXID.tocEntry("Prefacio")), uno = element(AXID.tocEntry("Capítulo uno"))
        XCTAssertTrue(prefacio.waitForExistence(timeout: uiTimeout), "no outline entry")
        XCTAssertTrue(axText(prefacio).contains("ii"), "Índice: \(axText(prefacio))")
        XCTAssertTrue(axText(uno).hasSuffix("1") || axText(uno).contains(" 1"), "Índice: \(axText(uno))")
        click(AXID.readerTOC)
        click(AXID.readerNotes)
        let chip = element(AXID.notesRefChip)
        XCTAssertTrue(chip.waitForExistence(timeout: uiTimeout), "no sheet reference chip")
        XCTAssertTrue(axText(chip).contains("p. ii"), "sheet (p. ii or iii in a spread): \(axText(chip))")
        click(AXID.readerNotes)
        click(AXID.readerSearch)
        let field = element(AXID.inBookField)
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout))
        field.typeText("singular")
        let hit = element(AXID.inBookHit(0)), second = element(AXID.inBookHit(1))
        XCTAssertTrue(second.waitForExistence(timeout: 20), "no search hits")
        XCTAssertTrue(axText(hit).contains("p. iii"), "hit: \(axText(hit))")
        XCTAssertTrue(axText(second).contains("p. 3"), "hit: \(axText(second))")
        // Leave the reader as the next test expects it (the panels are remembered per device).
        click(AXID.readerSearch)
        XCTAssertTrue(waitUntil { !self.element(AXID.inBookField).exists }, "the search did not close")
    }
}
