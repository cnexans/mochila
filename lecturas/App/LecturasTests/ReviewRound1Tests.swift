import XCTest
@_spi(Lecturas) import LibretaCore
import LecturasCore
#if os(macOS)
import AppKit
#endif

/// Regression tests of the Mac / iPad review round 1: the sheets' Lazo, Marcador libre on EPUB pages, zoomed pages
/// rendered by region, EPUBs opened off the main thread, the library search giving the keyboard back, the tag
/// sidebar, and smaller reader details.
@MainActor
final class ReviewRound1Tests: XCTestCase {
    var t: TestApp!

    override func setUp() async throws {
        t = try TestApp()
        NotesPasteboard.inMemory = .some(nil)
    }

    override func tearDown() async throws {
        t.app.reader?.close()
        t = nil
        NotesPasteboard.inMemory = nil
    }

    private func stroke(_ x: Double, _ y: Double) -> [StrokePoint] {
        [StrokePoint(x: x, y: y), StrokePoint(x: x + 40, y: y + 10), StrokePoint(x: x + 80, y: y)]
    }

    private func square(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    // MARK: Lazo (RFC / SPEC «Notes» sheet tools)

    func test_lassoSelectsMovesScalesRecolorsDuplicatesAndDeletes() throws {
        let b = try t.addPDF("l.pdf", title: "Lazo", author: "A", pages: 5, index: false)
        let notes = try t.open(b).notes
        notes.show()
        notes.addStroke(stroke(60, 80))
        notes.addStroke(stroke(60, 400))
        notes.addText("Idea", at: CGPoint(x: 300, y: 600))
        XCTAssertEqual(notes.elements.count, 3)
        XCTAssertTrue(SheetTool.allCases.contains(.lasso))
        XCTAssertEqual(SheetTool.lasso.label, "Lazo")

        notes.tool = .lasso
        notes.select(polygon: square(CGRect(x: 40, y: 50, width: 140, height: 70)))
        XCTAssertEqual(notes.selection.count, 1, "only the first stroke is inside")
        let before = try XCTUnwrap(notes.selectionBounds)

        notes.moveSelection(by: CGSize(width: 100, height: 50))
        let moved = try XCTUnwrap(notes.selectionBounds)
        XCTAssertEqual(moved.minX, before.minX + 100, accuracy: 0.5)
        XCTAssertEqual(moved.minY, before.minY + 50, accuracy: 0.5)
        XCTAssertEqual(notes.selection.count, 1, "the selection follows the moved stroke")

        notes.scaleSelection(2)
        let scaled = try XCTUnwrap(notes.selectionBounds)
        XCTAssertEqual(scaled.minX, moved.minX, accuracy: 0.5, "scaled about the top-left corner")
        XCTAssertEqual(scaled.width, moved.width * 2, accuracy: 2)

        notes.recolorSelection("#C8352E")
        let recolored = try XCTUnwrap(notes.selectedElements.first)
        if case .stroke(let style, _) = recolored.content { XCTAssertTrue(style.color.hasPrefix("#C8352E"), style.color) } else {
            XCTFail("not a stroke")
        }

        notes.duplicateSelection()
        XCTAssertEqual(notes.elements.count, 4)
        XCTAssertEqual(notes.selection.count, 1, "the copy is selected")

        notes.deleteSelection()
        XCTAssertEqual(notes.elements.count, 3)
        XCTAssertTrue(notes.selection.isEmpty)

        // Each edit was one undo step: undo the delete, the duplicate is back.
        notes.undo()
        XCTAssertEqual(notes.elements.count, 4)

        // Text boxes are selected too; leaving the Lazo clears the selection.
        notes.select(polygon: square(CGRect(x: 0, y: 0, width: 595, height: 842)))
        XCTAssertEqual(notes.selection.count, 4)
        notes.tool = .ballpoint
        XCTAssertTrue(notes.selection.isEmpty)
    }

    func test_lassoCopyPastesInAnotherSheetAsLibretaElements() throws {
        let b = try t.addPDF("c.pdf", title: "Copiar", author: "A", pages: 5, index: false)
        let r = try t.open(b)
        let notes = r.notes
        notes.show()
        notes.addStroke(stroke(60, 80))
        notes.tool = .lasso
        notes.select(polygon: square(CGRect(x: 0, y: 0, width: 300, height: 300)))
        XCTAssertFalse(notes.canPaste)
        notes.copySelection()
        XCTAssertTrue(notes.canPaste)
        let data = try XCTUnwrap(NotesPasteboard.read())
        XCTAssertEqual(try Lasso.contents(fromPasteboard: data).count, 1, "Libreta's dev.libreta.elements payload")

        // Another sheet (a ghost on page 3): pasting creates it, keeps the position and selects the pasted stroke.
        r.jump(to: 3)
        notes.newSheet()
        XCTAssertNil(notes.current)
        notes.paste()
        XCTAssertNotNil(notes.current)
        XCTAssertEqual(notes.elements.count, 1)
        XCTAssertEqual(notes.selection.count, 1)
        XCTAssertEqual(notes.tool, .lasso)
        // Pasting again over the identical stroke shifts the copy.
        notes.paste()
        XCTAssertEqual(notes.elements.count, 2)
        XCTAssertNotEqual(notes.elements[0].bounds.minX, notes.elements[1].bounds.minX)
    }

    func test_ghostSheetShowsItsPaper() throws {
        let b = try t.addPDF("g.pdf", title: "Papel", author: "A", pages: 3, index: false)
        let notes = try t.open(b).notes
        notes.mode = .panel
        notes.show()
        XCTAssertNil(notes.current)
        let list = try XCTUnwrap(notes.ghostDisplayList, "a new sheet shows its ruled paper before the first stroke")
        XCTAssertFalse((list.layers[.paper] ?? []).isEmpty)
        notes.addStroke(stroke(60, 80))
        XCTAssertNil(notes.ghostDisplayList)
    }

    // MARK: Marcador libre on EPUB pages

    func test_epubMarkerStrokesAreMappedOntoTheirBlockAndErasable() throws {
        let b = try t.addEPUB("m.epub", title: "Marcas", author: "A", chapters: ["Uno dos tres.", "Cuatro cinco."])
        let r = try t.open(b)
        let epub = try XCTUnwrap(r.epub)
        // A stroke drawn on a 500-px-wide block at (40, 100): stored × 1000/500 relative to the block.
        epub.addMarker(block: [0], blockWidth: 500, points: [StrokePoint(x: 20, y: 20), StrokePoint(x: 400, y: 20)])
        let m = try XCTUnwrap(r.markers.first)
        XCTAssertEqual(epub.markersOfSpine.map(\.id), [m.id])
        // Shown on a block at the same place and width: back in screen points.
        let block = CGRect(x: 40, y: 100, width: 500, height: 80)
        // (Stored points are already in block space × 1000 ÷ width: the overlay converts before calling addMarker.)
        let e = try XCTUnwrap(EPUBMarkerInk.element(m, block: block))
        XCTAssertEqual((e.bounds.minX + e.bounds.maxX) / 2, 40 + (10 + 200) / 2, accuracy: 1, "x 50…240 on screen")
        XCTAssertEqual((e.bounds.minY + e.bounds.maxY) / 2, 110, accuracy: 1)
        XCTAssertFalse(EPUBMarkerInk.items(m, block: block).isEmpty, "drawn with LibretaCore's highlighter")
        // A narrower block (bigger font, narrower window) scales the positions; the nib keeps its width.
        let narrow = try XCTUnwrap(EPUBMarkerInk.element(m, block: CGRect(x: 0, y: 0, width: 250, height: 40)))
        XCTAssertEqual((narrow.bounds.maxX - narrow.bounds.minX), (e.bounds.maxX - e.bounds.minX) - 95, accuracy: 1)
        // The eraser hits it where it is drawn, not where its stored points are.
        XCTAssertEqual(EPUBMarkerInk.erased(path: [CGPoint(x: 200, y: 100), CGPoint(x: 200, y: 120)], strokes: [(m, block)]), [m.id])
        XCTAssertTrue(EPUBMarkerInk.erased(path: [CGPoint(x: 200, y: 300)], strokes: [(m, block)]).isEmpty)
    }

    // MARK: Zoom: whole pages capped, the visible region rendered sharp

    func test_zoomedPagesRenderTheVisibleRegionAtFullResolution() throws {
        let b = try t.addPDF("z.pdf", title: "Zoom", author: "A", pages: 2, index: false)
        let cache = PageImageCache(url: t.library.location.bookURL(fileName: b.fileName))
        XCTAssertEqual(PageImageCache.bucket(6000), PageImageCache.maxWholePage, "no whole-page bitmap past the cap")
        // Region of the page drawn 4800 px wide = the same pixels as that part of a whole render at 4800 px.
        let whole = try XCTUnwrap(cache.render(page: 1, width: 1200, dark: false))
        let region = try XCTUnwrap(cache.renderRegion(page: 1, pageWidth: 4800, region: CGRect(x: 400, y: 400, width: 800, height: 600), dark: false))
        XCTAssertEqual(region.width, 800)
        XCTAssertEqual(region.height, 600)
        XCTAssertLessThan(region.width * region.height * 4, 4800 * 6200 * 4 / 20, "a tile, not the page")
        XCTAssertGreaterThan(whole.width, 0)
        // Outside the page: nothing.
        XCTAssertNil(cache.renderRegion(page: 1, pageWidth: 4800, region: CGRect(x: 9000, y: 9000, width: 100, height: 100), dark: false))
    }

    // MARK: EPUB opens off the main thread

    func test_epubOpensInTheBackgroundAndCanBeCancelled() throws {
        let chapters = (1...40).map { i in String(repeating: "Capítulo \(i): palabras y más palabras de prueba. ", count: 200) }
        let b = try t.addEPUB("big.epub", title: "Largo", author: "A", chapters: chapters)
        let started = Date()
        t.app.openReader(b.id)
        let blocked = Date().timeIntervalSince(started)
        XCTAssertNil(t.app.reader, "the reader appears once the book is prepared")
        XCTAssertEqual(t.app.opening?.title, "Largo", "the reader's frame shows at once")
        XCTAssertFalse(t.app.libraryShown)
        XCTAssertLessThan(blocked, 0.25, "openReader returns without parsing the book")
        waitUntil("the EPUB opened") { t.app.reader != nil }
        XCTAssertNil(t.app.opening)
        XCTAssertFalse(try XCTUnwrap(t.app.reader?.outline).isEmpty)
        t.app.closeReader()

        // «Biblioteca» while it is opening: the reader never appears.
        t.app.openReader(b.id)
        t.app.cancelOpening()
        XCTAssertTrue(t.app.libraryShown)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        XCTAssertNil(t.app.reader)
    }

    // MARK: Library

    func test_sidebarTagsByCountSelectedFirstAndFiltered() {
        func tc(_ n: String, _ c: Int) -> TagCount { TagCount(tag: try! t.library.createTag(n), books: c) }
        let counts = [tc("2024", 1), tc("abstract algebra", 2), tc("Juegos de Rol", 48), tc("Rol de Mesa", 24), tc("vacía", 0), tc("Álgebra", 5)]
        let order = FilterSidebar.sidebarTags(counts, isSelected: { _ in false }, filter: "").map(\.tag.name)
        XCTAssertEqual(order, ["Juegos de Rol", "Rol de Mesa", "Álgebra", "abstract algebra", "2024"], "by book count; empty tags left out")
        let selected = FilterSidebar.sidebarTags(counts, isSelected: { $0 == "2024" }, filter: "").map(\.tag.name)
        XCTAssertEqual(selected.first, "2024", "selected tags first")
        XCTAssertEqual(FilterSidebar.sidebarTags(counts, isSelected: { _ in false }, filter: "ALGEBRA").map(\.tag.name),
                       ["Álgebra", "abstract algebra"], "case and accent insensitive")
    }

    func test_whitespaceQueryKeepsTheShelf() throws {
        t.app.libraryModel.query = "   "
        XCTAssertTrue(t.app.libraryModel.trimmedQuery.isEmpty, "«Seguir leyendo» and Focus stay (review round 1)")
    }

    // MARK: Reader details

    func test_epubLocationLineDoesNotRepeatTheChapter() {
        XCTAssertEqual(ReaderModel.locationLine(section: "Bran", location: "Bran · 1 %", epub: true), "Bran · 1 %")
        XCTAssertEqual(ReaderModel.locationLine(section: "Map of the North", location: "Map of the North · 0 %", epub: true),
                       "Map of the North · 0 %")
        XCTAssertEqual(ReaderModel.locationLine(section: "Óptica", location: "p. 12 de 400", epub: false), "Óptica · p. 12 de 400")
        // Review round 3: a long title whose short form is only cut shows once.
        let long = "Who Should Read This Book"
        let short = Format.chapterLabel(long).short
        XCTAssertEqual(ReaderModel.locationLine(section: long, location: Format.epubPosition(chapterShort: short, progression: 0), epub: true),
                       "Who Should Read This Book · 0 %")
        XCTAssertEqual(ReaderModel.locationLine(section: "Capítulo 1", location: "Cap. 1 · 0 %", epub: true), "Cap. 1 · 0 %")
        XCTAssertEqual(ReaderModel.locationLine(section: nil, location: "p. 1 de 4", epub: false), "p. 1 de 4")
    }

    func test_openingTheSidePanelShowsTheChrome() throws {
        let b = try t.addPDF("p.pdf", title: "Panel", author: "A", pages: 3, index: false)
        let r = try t.open(b)
        r.chromeHidden = true
        r.panelVisible = true
        XCTAssertFalse(r.chromeHidden, "the panel's tabs never sit under the traffic lights")
    }

    func test_epubBackgroundFollowsTheSystemUntilChosen() {
        var s = EPUBSettings()
        XCTAssertEqual(s.theme, "auto")
        s.systemDark = true
        XCTAssertEqual(s.resolvedTheme, "dark")
        s.systemDark = false
        XCTAssertEqual(s.resolvedTheme, "white")
        s.theme = "sepia"
        s.systemDark = true
        XCTAssertEqual(s.resolvedTheme, "sepia")
    }

    func test_sendBannerCountsWhatLibretaAdds() {
        XCTAssertEqual(LibretaActions.sentWhat(scope: .changed, items: 5, unsent: 1), "1 hoja nueva")
        XCTAssertEqual(LibretaActions.sentWhat(scope: .changed, items: 5, unsent: 0), "Libreta agrega lo que le falte")
        XCTAssertEqual(LibretaActions.sentWhat(scope: .sheets(["a"]), items: 1, unsent: 3), "1 hoja")
    }

    func test_bookWithoutOutlineHasAThumbnailForEveryPage() throws {
        XCTAssertEqual(SidePanel.thumbnailPages(pageCount: 1000).count, 1000, "past the old 400-page list")
        XCTAssertEqual(SidePanel.thumbnailPages(pageCount: 0), 1...1)
        let b = try t.addPDF("t.pdf", title: "Miniaturas", author: "A", pages: 12, index: false)
        let r = try t.open(b)
        XCTAssertTrue(r.outline.isEmpty)
        r.jump(to: 9)
        XCTAssertTrue(r.visiblePages.contains(r.focusedPageInView), "the marked thumbnail is a page on screen")
    }

    func test_ribbonIsFindableOnTouchScreens() {
        #if os(iOS)
        XCTAssertEqual(PDFPageView.idleRibbonOpacity(chromeShown: true), 0.18, accuracy: 0.001, "no hover on iPad: a faint outline")
        XCTAssertEqual(PDFPageView.idleRibbonOpacity(chromeShown: false), 0)
        #else
        XCTAssertEqual(PDFPageView.idleRibbonOpacity(chromeShown: true), 0, "the Mac shows it on hover")
        #endif
    }

    func test_calcoHintNamesThisDevicesInput() throws {
        let b = try t.addPDF("h.pdf", title: "Pistas", author: "A", pages: 3, index: false)
        let notes = try t.open(b).notes
        for tool in [SheetTool.hand, .ballpoint] {
            notes.tool = tool
            #if os(macOS)
            XCTAssertFalse(notes.calcoHint.contains("Pencil"), notes.calcoHint)
            XCTAssertFalse(notes.calcoHint.contains("dedo"), notes.calcoHint)
            #else
            XCTAssertTrue(notes.calcoHint.contains("Pencil"), notes.calcoHint)
            #endif
        }
    }

    func test_continueReadingCardsKeepASlotWidth() {
        let one = ContinueReadingRow.layout(width: 1320, count: 1)
        XCTAssertEqual(one.shown, 1)
        XCTAssertEqual(one.cardMaxWidth, ContinueReadingRow.cardWidth, "one book does not stretch across the window")
        let many = ContinueReadingRow.layout(width: 1320, count: 9)
        XCTAssertEqual(many.shown, 4)
        XCTAssertEqual(many.cardMaxWidth, .infinity, "a full row shares the width")
        XCTAssertEqual(ContinueReadingRow.layout(width: 100, count: 3).shown, 1)
    }

    #if os(macOS)
    /// CA3 (review round 1): after opening a library hit, the hidden search field's editor kept the keyboard.
    func test_staleFieldEditorDoesNotSwallowReaderKeys() throws {
        let search = AXID.searchField
        func stale(_ inWindow: Bool, _ hidden: Bool, _ id: String, reader: Bool, input: Bool = false) -> Bool {
            MacKeyRouter.isStale(inWindow: inWindow, hidden: hidden, identifier: id, readerOpen: reader, readerTextInput: input)
        }
        XCTAssertFalse(stale(true, false, search, reader: false), "typing in the library's search")
        XCTAssertFalse(stale(false, true, "", reader: false), "the library (ficha, tag filter…) never loses its fields")
        XCTAssertTrue(stale(true, false, search, reader: true), "the library's search under the reader")
        XCTAssertTrue(stale(true, false, search, reader: true, input: true), "even with a reader field open")
        XCTAssertFalse(stale(true, false, AXID.inBookField, reader: true), "a field of the reader (in-book search)")
        XCTAssertTrue(stale(true, true, "", reader: true), "a hidden field")
        XCTAssertTrue(stale(false, false, "", reader: true), "a field gone from the window")
        // CA5 (review round 1 regression): the sticky note's multi-line field does not report its view; while the card
        // is open its editor keeps the keyboard, so typing «Revisar la demostración» does not turn the page on Space.
        XCTAssertFalse(stale(false, true, "", reader: true, input: true))
        let b = try t.addPDF("k.pdf", title: "Teclas", author: "A", pages: 3, index: false)
        let r = try t.open(b)
        XCTAssertFalse(MacKeyRouter.hasTextInput(r))
        r.showSearch = true
        XCTAssertTrue(MacKeyRouter.hasTextInput(r))
        r.showSearch = false
        r.notes.show()
        r.notes.tool = .text
        XCTAssertTrue(MacKeyRouter.hasTextInput(r), "a sheet text box")
    }
    #endif
}
