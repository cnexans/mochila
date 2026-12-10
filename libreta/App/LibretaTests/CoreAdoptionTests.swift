import CoreGraphics
import Foundation
import ImageIO
import LibretaCore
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
