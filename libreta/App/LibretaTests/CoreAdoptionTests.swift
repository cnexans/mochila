import CoreGraphics
import Foundation
import ImageIO
import LibretaCore
import QuartzCore
import XCTest

/// The core changes of the review rounds that the Apple apps adopted (docs/APP_NOTES.md "Core APIs the apps use"):
/// streamed `.libreta` import and export, paper culled to the tile, undo / redo conflicts with another session,
/// the notice of text boxes with more than 500 formulas, and «Escritura a texto» through the core's
/// `HandwritingLayout` and its one-step operations. Compiled into the macOS and the iPad logic tests.
@MainActor
final class CoreAdoptionTests: XCTestCase {
    private var root: URL!
    private var store: LibretaStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-adoption-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try LibretaStore(location: LibraryLocation(root: root.appendingPathComponent("library")))
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func editor(paper: PaperSpec = .default) throws -> EditorModel {
        let nb = try store.createNotebook(title: "Adopción", paper: paper)
        return try EditorModel(store: store, notebookId: nb.id, tools: ToolState(defaults: nil),
                               render: RenderService(store: store), sessionId: "app")
    }

    private func line(_ x0: Double, _ x1: Double, y: Double) -> [StrokePoint] {
        (0...20).map { StrokePoint(x: x0 + (x1 - x0) * Double($0) / 20, y: y, time: Double($0) * 8) }
    }

    private let pen = StrokeStyle(tool: .ballpoint, color: "#1C1C1EFF", width: 2)

    // MARK: Search hits: text + matches (review round 5)

    /// The user's own guillemets are text, never match markers: «Dijo «cuidado» con la carga eléctrica» searched for
    /// «carga» highlights only «carga» and keeps every « » (the rows used to parse `snippet`).
    func testSearchRowsDrawTheTextWithItsMatches() throws {
        let m = try editor()
        let page = m.pages[0].id
        m.beginNewText(pageId: page, at: Point(60, 100))
        m.commitText("Dijo «cuidado» con la carga eléctrica")
        let hit = try XCTUnwrap(m.search("carga").first)
        XCTAssertEqual(hit.text, "Dijo «cuidado» con la carga eléctrica")
        let runs = SearchHighlight.runs(text: hit.text, matches: hit.matches)
        XCTAssertEqual(runs.filter(\.1).map(\.0), ["carga"], "only the searched term is highlighted")
        XCTAssertEqual(runs.map(\.0).joined(), hit.text, "nothing of the user's text is dropped")
        let shown = SearchHighlight.attributed(hit)
        XCTAssertEqual(String(shown.characters), hit.text)
        let bold = shown.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map { String(shown[$0.range].characters) }
        XCTAssertEqual(bold, ["carga"])
    }

    func testSearchHighlightRangesAreUTF16AndSafe() {
        // «😀» is two UTF-16 units: «año» starts at 3.
        XCTAssertEqual(SearchHighlight.runs(text: "😀 año nuevo", matches: [3..<6]).map(\.0), ["😀 ", "año", " nuevo"])
        XCTAssertEqual(SearchHighlight.runs(text: "😀 año", matches: [3..<6]).filter(\.1).map(\.0), ["año"])
        // Out of range, empty, overlapping or cutting a surrogate pair: skipped, the text stays whole.
        let bad = SearchHighlight.runs(text: "😀 año", matches: [1..<2, 4..<4, 3..<6, 4..<5, 5..<99])
        XCTAssertEqual(bad.map(\.0).joined(), "😀 año")
        XCTAssertEqual(bad.filter(\.1).map(\.0), ["año"])
        XCTAssertEqual(SearchHighlight.runs(text: "abc", matches: []).map(\.0), ["abc"])
    }

    // MARK: Undo / redo conflicts

    /// Another window, device or the CLI (another connection and session) removed the stroke this window added:
    /// undo overwrites nothing, says «Otro cambio impide deshacer», drops the op and shows the other change.
    func testUndoConflictWithAnotherSessionIsShown() throws {
        let m = try editor()
        let page = m.pages[0].id
        let stroke = try XCTUnwrap(m.addStroke(pageId: page, points: line(100, 300, y: 200), style: pen))
        let other = try LibretaStore(location: store.location)
        try OperationLog(store: other, notebookId: m.notebook.id, sessionId: "cli").removeElements([stroke.id])

        m.undo()
        XCTAssertEqual(m.message?.text, OperationLog.undoConflict)
        XCTAssertTrue(m.elements(page).isEmpty, "the other session's removal is shown at once")
        XCTAssertFalse(m.canUndo, "the conflicting op left the stack")
    }

    func testRedoConflictWithAnotherSessionIsShown() throws {
        let m = try editor()
        let page = m.pages[0].id
        let stroke = try XCTUnwrap(m.addStroke(pageId: page, points: line(100, 300, y: 200), style: pen))
        m.setSelection(pageId: page, ids: [stroke.id])
        m.recolorSelection("#D64545FF")
        m.undo()
        XCTAssertNil(m.message)
        let other = try LibretaStore(location: store.location)
        try OperationLog(store: other, notebookId: m.notebook.id, sessionId: "cli").removeElements([stroke.id])

        m.redo()
        XCTAssertEqual(m.message?.text, OperationLog.redoConflict)
        XCTAssertTrue(m.elements(page).isEmpty)
        XCTAssertFalse(m.canRedo)
    }

    func testNothingToUndoSaysNothing() throws {
        let m = try editor()
        m.undo()
        m.redo()
        XCTAssertNil(m.message)
    }

    // MARK: Formula notice

    /// A box with more distinct formulas than a box caches says so (selection menu, after editing, while typing).
    func testTextBoxWithTooManyFormulasShowsTheCoreNotice() throws {
        let many = (0...Limits.maxFormulasPerText).map { "$x_{\($0)}$" }.joined(separator: " ")
        var data = TextData(frame: Rect(x: 40, y: 40, w: 300, h: 200), markdown: many)
        XCTAssertEqual(EditorModel.textNotice(data), MathTypesetter.tooManyFormulas)

        let m = try editor()
        let page = m.pages[0].id
        let box = try store.addElements([.text(data)], pageId: page)[0]
        m.refreshAfterExternalWrite(pageId: page)
        m.setSelection(pageId: page, ids: [box.id])
        XCTAssertEqual(m.selectionTextNotice, MathTypesetter.tooManyFormulas)

        data.markdown = "$x^2$ y $\\frac{1}$"
        XCTAssertTrue(try XCTUnwrap(EditorModel.textNotice(data)).hasPrefix("Error en la fórmula $\\frac{1}$"),
                      "under the limit, the TeX error")
        data.markdown = "sin fórmulas"
        XCTAssertNil(EditorModel.textNotice(data))
        XCTAssertNil(EditorModel.editingNotes("$x^2$", fontSize: 14))
        let notes = try XCTUnwrap(EditorModel.editingNotes("$\\frac{1}$", fontSize: 14))
        XCTAssertTrue(notes.text.hasPrefix("$\\frac{1}$: "), notes.text)
        XCTAssertTrue(notes.accessibility.hasPrefix("Error en la fórmula: "), notes.accessibility)
    }

    // MARK: Streamed .libreta

    /// Exports go straight into the file and imports read the file as a stream; the bytes are the core's.
    func testLibretaExportAndImportStreamThroughFiles() throws {
        let m = try editor()
        let page = m.pages[0].id
        _ = m.addStroke(pageId: page, points: line(60, 260, y: 120), style: pen)
        XCTAssertNotNil(m.insertImage(data: PNGFixture.solid(width: 64, height: 48), pageId: page))
        let file = root.appendingPathComponent("adopcion.libreta")
        try m.exportLibreta(to: file)
        XCTAssertEqual(try Data(contentsOf: file), try store.exportNotebook(m.notebook.id), "the core's exact bytes")
        try m.exportLibreta(to: file)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".tmp") }, [],
                       "a second export replaces the file and leaves nothing behind")

        let library = LibraryModel(store: store)
        let imported = try XCTUnwrap(library.importFile(file))
        XCTAssertEqual(try store.pages(notebookId: imported.id).count, 1)
        XCTAssertEqual(try store.elements(pageId: try store.pages(notebookId: imported.id)[0].id).count, 2)
    }

    /// A PDF whose name does not say so is recognized by its header; anything else is read as `.libreta`.
    func testImportFileTellsPDFsByTheirHeader() throws {
        let m = try editor()
        let pdf = root.appendingPathComponent("documento.bin")
        try m.exportPDF().write(to: pdf)
        XCTAssertTrue(LibraryModel.hasPDFHeader(pdf))
        let library = LibraryModel(store: store)
        let nb = try XCTUnwrap(library.importFile(pdf))
        XCTAssertEqual(try store.pages(notebookId: nb.id).count, 1)
        let missing = root.appendingPathComponent("no-existe.libreta")
        XCTAssertNil(library.importFile(missing))
        XCTAssertEqual(library.message?.kind, .error)
    }

    // MARK: «Negra» paper: automatic ink and the highlighter (review round 4)

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let i = (y * image.width + x) * 4
        return (Int(p[i]), Int(p[i + 1]), Int(p[i + 2]))
    }

    private func brightest(_ image: CGImage, in rect: CGRect, scale: Double) -> Int {
        var best = 0
        for y in stride(from: Int(rect.minY * scale), to: Int(rect.maxY * scale), by: 1) {
            for x in stride(from: Int(rect.minX * scale), to: Int(rect.maxX * scale), by: 2) {
                let p = pixel(image, x, y)
                best = max(best, (p.r + p.g + p.b) / 3)
            }
        }
        return best
    }

    /// Ink, text and a highlight written on day paper, then «Cambiar papel» → Negra.
    private func blackPageWithDayInk() throws -> (EditorModel, Page) {
        let m = try editor(paper: PaperSpec(template: .blank, color: .white, size: .a4))
        let id = m.pages[0].id
        m.addStroke(pageId: id, points: line(100, 300, y: 200), style: StrokeStyle(tool: .marker, color: "#1C1C1EFF", width: 8))
        m.addStroke(pageId: id, points: line(100, 300, y: 300),
                    style: StrokeStyle(tool: .highlighter, color: InkGeometry.storedColor(RGBAColor(hex: "#F4C842")!, for: .highlighter), width: 14))
        m.beginNewText(pageId: id, at: Point(100, 400))
        m.commitText("Texto escrito de día")
        m.setPaper(PaperChange(color: .black), scope: .page, pageId: id)
        let page = try XCTUnwrap(m.page(id))
        XCTAssertEqual(page.paper.color, .black)
        guard case .text(let t) = try XCTUnwrap(m.elements(id).last).content else { throw XCTSkip("no text box") }
        XCTAssertEqual(t.color.uppercased(), "#1C1C1EFF", "the box keeps the day ink it was written with")
        return (m, page)
    }

    /// Finding (round 4): the apps assembled their own display list without `PageRenderer.onPage`, so on «Negra» the
    /// highlighter kept multiply (invisible) and day ink and text stayed dark. `PageScene` is now the core's list.
    func testPageSceneIsTheCoresDisplayListOnBlackPaper() throws {
        let (m, page) = try blackPageWithDayInk()
        let els = m.elements(page.id)
        let core = try PageRenderer.displayList(page: page, elements: els)
        let scene = PageScene.displayList(page: page, elements: els, cache: ElementItemsCache())
        XCTAssertEqual(scene, core, "PageScene draws what the core's display list says")
        let hl = try XCTUnwrap(scene.layers[.highlighter]?.first)
        guard case .fill(_, let paint) = hl else { return XCTFail("highlighter fill") }
        XCTAssertEqual(paint.blend, .normal, "no multiply on dark paper")
        // The selection preview and the «Captura» PNG resolve the same way.
        let only = PageScene.elementsList(page: page, elements: els, cache: ElementItemsCache())
        XCTAssertEqual(only.layers[.highlighter], core.layers[.highlighter])
        XCTAssertEqual(only.layers[.content], core.layers[.content])
        // On white paper the highlighter still multiplies.
        var white = page
        white.paper.color = .white
        XCTAssertEqual(PageScene.displayList(page: white, elements: els, cache: ElementItemsCache()),
                       try PageRenderer.displayList(page: white, elements: els))
    }

    /// The same page rendered (canvas, thumbnails, covers): the highlight band, the day ink and the text are light.
    func testDayInkTextAndHighlightAreVisibleOnBlackPaper() throws {
        let (m, page) = try blackPageWithDayInk()
        let scale = 2.0
        let image = try XCTUnwrap(RenderService.renderNow(page: page, elements: m.elements(page.id), store: store, scale: scale))
        let paper = pixel(image, 400, 1000)
        XCTAssertLessThan(paper.r, 60, "«Negra» paper")
        let ink = pixel(image, 400, 400)
        XCTAssertGreaterThan(ink.r, 200, "#1C1C1E ink is drawn with the paper's default ink (white): \(ink)")
        let band = pixel(image, 400, 600)
        XCTAssertGreaterThan(band.r - paper.r, 40, "the highlight shows on black paper: \(band) vs \(paper)")
        XCTAssertGreaterThan(band.r, band.b + 20, "and it is yellow")
        guard case .text(let t) = try XCTUnwrap(m.elements(page.id).last).content else { return XCTFail("no text") }
        let box = CGRect(x: t.frame.x, y: t.frame.y, width: min(t.frame.w, 120), height: t.frame.h)
        XCTAssertGreaterThan(brightest(image, in: box, scale: scale), 200, "the text box draws light letters")

        let thumb = expectation(description: "thumbnail")
        var thumbnail: CGImage?
        m.render.renderThumbnail(pageId: page.id, width: page.paper.width / 2, scale: 2, key: "t") { thumbnail = $0; thumb.fulfill() }
        wait(for: [thumb], timeout: 10)
        let t2 = try XCTUnwrap(thumbnail)
        XCTAssertGreaterThan(pixel(t2, 200, 200).r, 200, "thumbnail: light ink")
        XCTAssertGreaterThan(pixel(t2, 200, 300).r - pixel(t2, 200, 500).r, 40, "thumbnail: visible highlight")
    }

    /// The wet and just-committed highlighter follow the page: multiply on day paper, normal on «Negra»; day ink
    /// takes the page's default ink while drawn.
    func testWetAndPendingInkFollowThePage() throws {
        let (_, black) = try blackPageWithDayInk()
        var white = black
        white.paper.color = .white
        let hlPaint = Paint(color: RGBAColor(hex: InkGeometry.storedColor(RGBAColor(hex: "#F4C842")!, for: .highlighter))!, blend: .multiply)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: 10, height: 10), transform: nil)
        let wet = CAShapeLayer(), hl = CAShapeLayer()
        InkLayers.setWet(path: path, paint: hlPaint, page: black, wet: wet, highlighter: hl, grain: WetGrainMask(), resolution: 2)
        XCTAssertNil(hl.compositingFilter, "no multiply while drawing on «Negra»")
        XCTAssertNotNil(hl.path)
        InkLayers.setWet(path: path, paint: hlPaint, page: white, wet: wet, highlighter: hl, grain: WetGrainMask(), resolution: 2)
        XCTAssertEqual(hl.compositingFilter as? String, "multiplyBlendMode")
        let pendingHL = InkLayers.pending(path: path, paint: hlPaint, page: black, frame: .zero, contentsScale: 1, actions: [:], resolution: 1)
        XCTAssertNil(pendingHL.compositingFilter)

        let day = Paint(color: RGBAColor(hex: "#1C1C1EFF")!)
        InkLayers.setWet(path: path, paint: day, page: black, wet: wet, highlighter: hl, grain: WetGrainMask(), resolution: 2)
        let wetColor = try XCTUnwrap(wet.fillColor?.components)
        XCTAssertGreaterThan(wetColor[0], 0.9, "day ink is drawn white on «Negra»")
        let pending = InkLayers.pending(path: path, paint: day, page: black, frame: .zero, contentsScale: 1, actions: [:], resolution: 1)
        XCTAssertGreaterThan(try XCTUnwrap(pending.fillColor?.components)[0], 0.9)
    }

    // MARK: Tiles

    /// A tile gets only the paper lines and dots that reach it (`PaperGeometry.items(for:visibleRect:)`).
    func testTileGetsOnlyItsPaper() throws {
        let paper = PaperSpec(template: .dots, color: .white, size: .a4)
        let page = Page(id: "p", notebookId: "n", sortKey: "a", paper: paper, bookmarked: false,
                        createdAt: 0, updatedAt: 0)
        let cache = ElementItemsCache()
        let whole = PageScene.displayList(page: page, elements: [], cache: cache)
        let tile = PageScene.displayList(page: page, elements: [], cache: cache, visibleRect: Rect(x: 100, y: 100, w: 60, h: 60))
        // Path commands of the paper layer (dots are one fill of circles, lines one stroke per role).
        func commands(_ list: DisplayList) -> Int {
            (list.layers[.paper] ?? []).reduce(0) { n, item in
                switch item {
                case .fill(let path, _): return n + path.commands.count
                case .stroke(let path, _): return n + path.commands.count
                default: return n
                }
            }
        }
        let all = commands(whole)
        let some = commands(tile)
        XCTAssertGreaterThan(some, 0)
        XCTAssertLessThan(some * 20, all, "a 60 pt tile of an A4 dot grid holds a small part of its dots")
        XCTAssertEqual(commands(PageScene.displayList(page: page, elements: [], cache: cache,
                                                      visibleRect: Rect(x: 0, y: 0, w: paper.width, h: paper.height))),
                       all, "a tile covering the page gets everything")
    }

    // MARK: Escritura a texto through the core

    /// The converted text takes the ink's place in the z order (`OperationLog.replaceInkWithText`), with the core's
    /// placement; one undo restores the ink.
    func testConvertedTextTakesTheInksPlaceInZOrder() throws {
        let m = try editor()
        let page = m.pages[0].id
        let ink = try XCTUnwrap(m.addStroke(pageId: page, points: line(100, 160, y: 300), style: pen))
        let above = try XCTUnwrap(m.addStroke(pageId: page, points: line(100, 400, y: 500), style: pen))
        let id = try XCTUnwrap(m.replaceInkWithText(pageId: page, strokeIds: [ink.id], text: "hola", keepInk: false))
        XCTAssertEqual(m.elements(page).map(\.id), [id, above.id], "below the ink that was drawn after it")
        guard case .text(let data) = m.element(id, pageId: page)?.content else { return XCTFail("not a text box") }
        let place = HandwritingLayout.placement(HandwritingLayout.lines([ink]), paper: m.pages[0].paper, inkBounds: ink.bounds)
        XCTAssertEqual(data.size, place.size)
        XCTAssertEqual(data.mode, .plain)
        XCTAssertEqual(data.frame.x, place.x, accuracy: 0.001)
        m.undo()
        XCTAssertEqual(m.elements(page).map(\.id), [ink.id, above.id], "one undo restores the ink")
    }

    /// Writing into a box goes through `OperationLog.insertHandwriting` (one step) with the core's spacing.
    func testWritingIntoABoxIsOneCoreOperation() throws {
        let m = try editor()
        let page = m.pages[0].id
        let box = try store.addElements([.text(TextData(frame: Rect(x: 60, y: 60, w: 240, h: 24), markdown: "uno dos", mode: .plain))],
                                        pageId: page)[0]
        m.refreshAfterExternalWrite(pageId: page)
        let ink = try XCTUnwrap(m.addStroke(pageId: page, points: line(120, 160, y: 72), style: pen))
        XCTAssertTrue(m.insertHandwriting(pageId: page, strokeIds: [ink.id], text: "tres", into: box.id, at: 3))
        guard case .text(let data) = m.element(box.id, pageId: page)?.content else { return XCTFail("box gone") }
        XCTAssertEqual(data.markdown, "uno tres dos")
        XCTAssertNil(m.element(ink.id, pageId: page))
        m.undo()
        XCTAssertNotNil(m.element(ink.id, pageId: page), "one undo restores the ink…")
        guard case .text(let back) = m.element(box.id, pageId: page)?.content else { return XCTFail("box gone") }
        XCTAssertEqual(back.markdown, "uno dos", "…and the box")
        XCTAssertFalse(m.insertHandwriting(pageId: page, strokeIds: [ink.id], text: "  ", into: box.id, at: nil),
                       "blank text changes nothing")
    }
}

extension EditorModel {
    /// The `.libreta` the editor exports (through a file, as the apps do), for comparisons in tests.
    func exportLibretaData() throws -> Data {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("export.libreta")
        try exportLibreta(to: file)
        return try Data(contentsOf: file)
    }
}

/// A solid PNG made with CoreGraphics (no fixtures needed on either platform).
enum PNGFixture {
    static func solid(width: Int, height: Int) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}
