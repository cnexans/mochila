import XCTest
@_spi(Lecturas) import LibretaCore
import LecturasCore

/// The reader's model: page turns, spreads, jumps and the back pill (D21), progress, tools and undo (N1, D32), the
/// four tools (CA4, CA5 logic), bookmarks, the TOC (CA6), in-book search, «Ir a la página».
@MainActor
final class ReaderModelTests: XCTestCase {
    var t: TestApp!

    override func setUp() async throws { t = try TestApp() }
    override func tearDown() async throws { t.app.reader?.close(); t = nil }

    func testWideCoverFitsRightHalfOfSpread() {
        let area = CGSize(width: 1001, height: 700)
        let cover = CGSize(width: 1200, height: 600)
        let right = PDFPagesArea.fittedSizes([cover], in: area, leadingBlank: true, zoom: 1)[0]
        XCTAssertLessThanOrEqual(2 * right.width + PDFPagesArea.gutter, area.width - 48)
        XCTAssertEqual(right.width, 475)
        XCTAssertEqual(PDFPagesArea.fittedSizes([cover], in: area, leadingBlank: false, zoom: 1)[0].width, 953)
        XCTAssertEqual(PDFPagesArea.fittedSizes([cover], in: area, leadingBlank: true, zoom: 2)[0].width, 951)
    }

    func test_pageTurnsAndSpreads() throws {
        let b = try t.addPDF("p.pdf", title: "Paginado", author: "A", pages: 9, index: false)
        let r = try t.open(b)
        XCTAssertEqual(r.page, 1)
        XCTAssertEqual(r.tool, .hand, "every opening starts in Mano (D19)")
        r.next(); r.next()
        XCTAssertEqual(r.page, 3)
        r.previous()
        XCTAssertEqual(r.page, 2)
        XCTAssertEqual(r.locationLabel, "p. 2 de 9")
        // Spreads: page 1 alone, then 2–3, 4–5…
        r.spreadActive = true
        XCTAssertEqual(r.spread(of: 1), [1])
        XCTAssertEqual(r.spread(of: 3), [2, 3])
        XCTAssertEqual(r.spread(of: 9), [8, 9])
        r.jump(to: 5)
        XCTAssertEqual(r.visiblePages, [4, 5])
        XCTAssertEqual(r.locationLabel, "p. 4–5 de 9")
        r.next()
        XCTAssertEqual(r.visiblePages, [6, 7])
        r.next(); r.next()
        XCTAssertEqual(r.visiblePages, [8, 9], "the last spread stays")
    }

    func test_D21_jumpShowsBackPillAndProgressWaits() throws {
        let b = try t.addPDF("j.pdf", title: "Saltos", author: "A", pages: 40, index: false)
        let r = try t.open(b)
        r.next()
        r.saveProgressNow()
        XCTAssertEqual(try t.library.book(id: b.id)?.progress?.page, 2)
        r.jump(to: 30)
        XCTAssertEqual(r.backTarget, 2)
        r.saveProgressNow()
        XCTAssertEqual(try t.library.book(id: b.id)?.progress?.page, 2, "a jump is not saved before a sequential turn")
        r.goBack()
        XCTAssertEqual(r.page, 2)
        XCTAssertNil(r.backTarget)
        r.jump(to: 20)
        for _ in 0..<5 { r.next() }
        XCTAssertNil(r.backTarget, "five sequential turns away drop the pill")
        r.saveProgressNow()
        XCTAssertEqual(try t.library.book(id: b.id)?.progress?.page, 25)
        // Scrubbing ≤ 2 pages is sequential.
        r.scrub(to: 26)
        XCTAssertNil(r.backTarget)
    }

    func test_goToPageAcceptsNumbersAndPhysicalIndexes() throws {
        let b = try t.addPDF("g.pdf", title: "Ir", author: "A", pages: 12, index: false)
        let r = try t.open(b)
        XCTAssertTrue(r.goTo("7"))
        XCTAssertEqual(r.page, 7)
        XCTAssertTrue(r.goTo("#3"))
        XCTAssertEqual(r.page, 3)
        XCTAssertFalse(r.goTo("99"))
        XCTAssertEqual(r.page, 3)
    }

    func test_finishedAndProgressFraction() throws {
        let b = try t.addPDF("f.pdf", title: "Fin", author: "A", pages: 4, index: false)
        let r = try t.open(b)
        r.setFinished(true)
        XCTAssertEqual(r.book.progress?.finished, true)
        r.setFinished(false)
        XCTAssertEqual(r.book.progress?.finished, false)
        r.jump(to: 2); r.next()
        r.saveProgressNow()
        XCTAssertEqual(r.book.progress?.fraction ?? 0, 0.75, accuracy: 0.001)
    }

    // MARK: Tools and annotations

    func test_CA4_handCreatesNothing() throws {
        let b = try t.addPDF("h.pdf", title: "Mano", author: "A", pages: 3)
        let r = try t.open(b)
        XCTAssertEqual(r.effectiveTool, .hand)
        let counts = { [t] in
            (try t!.library.highlights(bookId: b.id).count, try t!.library.markerStrokeCount(bookId: b.id),
             try t!.library.stickyNotes(bookId: b.id).count)
        }
        let before = try counts()
        // Under Mano a drag only turns the page (the page view routes it to next()).
        r.next()
        let after = try counts()
        XCTAssertEqual(before.0, after.0); XCTAssertEqual(before.1, after.1); XCTAssertEqual(before.2, after.2)
        XCTAssertEqual(r.page, 2)
    }

    func test_CA5_annotationsPersistAcrossReopening() throws {
        let b = try t.addPDF("a.pdf", title: "Anotado", author: "A", pages: 3)
        var r = try t.open(b)
        let text = try XCTUnwrap(r.positionedText(1))
        let range = try XCTUnwrap(text.text.range(of: "Pagina 1"))
        let from = text.text.utf16.distance(from: text.text.startIndex, to: range.lowerBound)
        r.highlightColor = .green
        r.addHighlight(page: 1, range: from..<(from + 8))
        r.addMarker(page: 1, points: [StrokePoint(x: 60, y: 200), StrokePoint(x: 200, y: 210)])
        let sticky = try XCTUnwrap(r.addSticky(page: 1, at: CGPoint(x: 300, y: 400)))
        r.updateSticky(sticky.id, text: "Revisar la demostración", color: nil)
        r.addStickyInk(sticky.id, strokes: [[StrokePoint(x: 10, y: 10), StrokePoint(x: 40, y: 30)]])
        r.closeSticky()
        r.toggleBookmark()
        XCTAssertTrue(r.isBookmarked)
        t.app.closeReader()

        r = try t.open(b)
        XCTAssertEqual(r.highlights.map(\.color), [.green])
        XCTAssertEqual(r.highlights.first?.text, "Pagina 1")
        XCTAssertEqual(r.markers.count, 1)
        XCTAssertEqual(r.stickies.first?.text, "Revisar la demostración")
        XCTAssertEqual(r.stickies.first?.strokes.count, 1)
        XCTAssertEqual(r.bookmarks.count, 1)
        XCTAssertFalse(r.annotations(on: 1).highlights.isEmpty)
        XCTAssertTrue(r.annotations(on: 1).bookmarked)
    }

    func test_undoRedoOfAGesture() throws {
        let b = try t.addPDF("u.pdf", title: "Deshacer", author: "A", pages: 2)
        let r = try t.open(b)
        r.addRectHighlight(page: 1, rect: CGRect(x: 40, y: 40, width: 100, height: 20))
        XCTAssertEqual(r.highlights.count, 1)
        XCTAssertTrue(r.canUndo)
        XCTAssertTrue(r.undoLabel.hasPrefix("Deshacer"))
        r.undo()
        XCTAssertEqual(r.highlights.count, 0)
        r.redo()
        XCTAssertEqual(r.highlights.count, 1)
    }

    func test_emptyStickyIsDeletedWhenClosed() throws {
        let b = try t.addPDF("s.pdf", title: "Notas", author: "A", pages: 2)
        let r = try t.open(b)
        _ = r.addSticky(page: 1, at: CGPoint(x: 100, y: 100))
        XCTAssertEqual(r.stickies.count, 1)
        XCTAssertNotNil(r.openSticky)
        r.closeSticky()
        XCTAssertEqual(r.stickies.count, 0)
    }

    func test_markerEraserRemovesWholeStrokes() throws {
        let b = try t.addPDF("m.pdf", title: "Marcador", author: "A", pages: 2)
        let r = try t.open(b)
        r.addMarker(page: 1, points: [StrokePoint(x: 50, y: 100), StrokePoint(x: 250, y: 100)])
        r.addMarker(page: 1, points: [StrokePoint(x: 50, y: 400), StrokePoint(x: 250, y: 400)])
        r.eraseMarkers(page: 1, path: [(x: 150, y: 90), (x: 150, y: 110)])
        XCTAssertEqual(r.markers.count, 1)
    }

    func test_highlightMenuActions() throws {
        let b = try t.addPDF("hm.pdf", title: "Menú", author: "A", pages: 2)
        let r = try t.open(b)
        r.addRectHighlight(page: 1, rect: CGRect(x: 40, y: 40, width: 100, height: 20))
        let id = try XCTUnwrap(r.highlights.first?.id)
        r.recolorHighlight(id, .pink)
        r.setHighlightNote(id, "Ver capítulo 3")
        XCTAssertEqual(r.highlights.first?.color, .pink)
        XCTAssertEqual(r.highlights.first?.note, "Ver capítulo 3")
        r.deleteHighlight(id)
        XCTAssertTrue(r.highlights.isEmpty)
        XCTAssertEqual(t.app.libraryModel.banner?.actionTitle, "Deshacer")
    }

    // MARK: TOC (CA6)

    func test_CA6_threeLevelOutline() throws {
        let src = lecturasRoot.appendingPathComponent("conformance/reader/files/esquema.pdf")
        let url = t.inputs.appendingPathComponent("esquema.pdf")
        try FileManager.default.copyItem(at: src, to: url)
        let b = try XCTUnwrap(try t.add([url]).first)
        let r = try t.open(b)
        XCTAssertFalse(r.outline.isEmpty)
        XCTAssertTrue(r.flatOutline.contains { $0.level == 3 }, "three levels")
        let deep = try XCTUnwrap(r.flatOutline.first { e in
            if e.level == 3, case .pdf(let p, _, _)? = e.target { return p > 1 }
            return false
        })
        r.open(try XCTUnwrap(deep.target))
        guard case .pdf(let p, _, _)? = deep.target else { return XCTFail() }
        XCTAssertEqual(r.page, r.spread(of: p).first)
        XCTAssertEqual(r.sectionTitle, deep.title)
    }

    func testLibrarySearchKeepsTheChosenEPUBSectionWhenEarlierSectionsAlsoMatch() throws {
        let book = try t.addEPUB("hits.epub", title: "Historias", author: "Ana",
                                 chapters: ["Primer cometa.", "Otro cometa."])
        let reader = try t.open(book, at: .epub(spine: 1, path: [], offset: 0, progression: 0), search: "cometa")
        waitUntil("EPUB hits") { !reader.searching && reader.currentHit != nil }
        let selected = try XCTUnwrap(reader.currentHit)
        XCTAssertEqual(reader.hits[selected].unit, 1)
        XCTAssertEqual(reader.epub?.spine, 1)
    }

    // MARK: In-book search before indexing (CA21)

    func test_CA21_searchWhileIndexingExtractsOnTheFly() throws {
        let b = try t.addPDF("i.pdf", title: "Sin indexar", author: "A", pages: 30, extra: [21: "cometa amarillo"], index: false)
        XCTAssertEqual(b.textState, .pending)
        let r = try t.open(b)
        r.searchQuery = "cometa amarillo"
        r.runSearch()
        waitUntil("hits") { !r.searching && !r.hits.isEmpty }
        XCTAssertEqual(r.hits.first?.unit, 21)
        r.selectHit(0)
        XCTAssertEqual(r.page, 21)
        r.clearSearch()
        XCTAssertTrue(r.hits.isEmpty)
    }

    // MARK: Settings remembered per device

    func test_readerSettingsAreRemembered() throws {
        let b = try t.addPDF("r.pdf", title: "Ajustes", author: "A", pages: 2, index: false)
        var r = try t.open(b)
        r.continuous = true
        r.twoPages = false
        r.tool = .marker
        r.markerWidth = 24
        r.markerColor = .blue
        t.app.closeReader()
        r = try t.open(b)
        XCTAssertTrue(r.continuous)
        XCTAssertFalse(r.twoPages)
        XCTAssertEqual(r.tool, .hand, "the reader always opens in Mano")
        XCTAssertEqual(r.markerWidth, 24)
        XCTAssertEqual(r.markerColor, .blue)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "reader.lastTool"), "marker")
    }
}
