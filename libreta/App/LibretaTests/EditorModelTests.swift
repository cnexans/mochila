import LibretaCore
import XCTest

/// Editing actions of the editor model: every gesture is one undo step, persisted at once (docs/SPEC.md "Undo").
@MainActor
final class EditorModelTests: XCTestCase {
    var lib: TempLibrary!

    override func setUp() async throws {
        lib = try TempLibrary()
    }

    override func tearDown() async throws {
        lib = nil
    }

    /// Review round 5 (iPad): while a box at the bottom of page 1 is typed in, the canvas scrolls it above the
    /// keyboard and page 2 dominates the view; the top bar keeps saying page 1, the page being typed on.
    func testThePageBeingTypedOnIsTheCurrentPage() throws {
        let m = try lib.editor()
        _ = m.addPage(after: m.pages[0].id)
        _ = m.addPage(after: m.pages[1].id)
        XCTAssertEqual(m.pages.count, 3)
        XCTAssertEqual(m.visiblePageIndex(dominant: 1), 1, "not typing: the page that fills the view")
        m.beginNewText(pageId: m.pages[0].id, at: Point(60, 760))
        XCTAssertEqual(m.visiblePageIndex(dominant: 1), 0, "typing on page 1")
        m.commitText("Hola")
        XCTAssertEqual(m.visiblePageIndex(dominant: 1), 1)
    }

    func testStrokeIsStoredAndUndoRedoIsOneStep() throws {
        let m = try lib.editor()
        let spy = CanvasSpy()
        m.canvas = spy
        let page = m.pages[0].id
        XCTAssertFalse(m.canUndo)
        let added = try XCTUnwrap(m.addStroke(pageId: page, points: Fixtures.line(100, 300, y: 200), style: Fixtures.style))
        XCTAssertEqual(try lib.store.elements(pageId: page).map(\.id), [added.id], "stored immediately (autosave)")
        XCTAssertTrue(m.canUndo)
        XCTAssertTrue(m.undoLabel.hasPrefix("Deshacer"))
        XCTAssertTrue(spy.contentChanged.contains(page))
        m.undo()
        XCTAssertTrue(m.elements(page).isEmpty)
        XCTAssertTrue(try lib.store.elements(pageId: page).isEmpty)
        XCTAssertTrue(m.canRedo)
        m.redo()
        XCTAssertEqual(m.elements(page).count, 1)
        XCTAssertEqual(try lib.store.elements(pageId: page).count, 1)
    }

    func testStrokeEraserRemovesWholeStrokesInOneStep() throws {
        let m = try lib.editor()
        let page = m.pages[0].id
        m.addStroke(pageId: page, points: Fixtures.line(100, 300, y: 200), style: Fixtures.style)
        m.addStroke(pageId: page, points: Fixtures.line(100, 300, y: 260), style: Fixtures.style)
        m.tools.eraserMode = .stroke
        // A vertical eraser path through both strokes.
        m.erase(pageId: page, path: (0...20).map { Point(200, 180 + Double($0) * 5) })
        XCTAssertTrue(m.elements(page).isEmpty)
        m.undo()
        XCTAssertEqual(m.elements(page).count, 2, "one undo restores the whole eraser gesture")
    }

    func testPixelEraserSplitsAStroke() throws {
        let m = try lib.editor()
        let page = m.pages[0].id
        m.addStroke(pageId: page, points: Fixtures.line(100, 400, y: 200, steps: 60), style: Fixtures.style)
        m.tools.eraserMode = .precise
        m.erase(pageId: page, path: [Point(250, 190), Point(250, 210)])
        XCTAssertEqual(m.elements(page).count, 2, "the stroke is cut in two pieces")
        m.undo()
        XCTAssertEqual(m.elements(page).count, 1)
    }

    func testEraserPreviewDoesNotStore() throws {
        let m = try lib.editor()
        let page = m.pages[0].id
        m.addStroke(pageId: page, points: Fixtures.line(100, 300, y: 200), style: Fixtures.style)
        let preview = try XCTUnwrap(m.eraserPreview(pageId: page, path: [Point(200, 190), Point(200, 210)]))
        XCTAssertFalse(preview.isEmpty)
        XCTAssertEqual(try lib.store.elements(pageId: page).count, 1)
    }

    func testLassoSelectMoveAndUndo() throws {
        let m = try lib.editor()
        let page = m.pages[0].id
        m.addStroke(pageId: page, points: Fixtures.line(100, 200, y: 100), style: Fixtures.style)
        m.addStroke(pageId: page, points: Fixtures.line(100, 200, y: 500), style: Fixtures.style)
        m.select(pageId: page, polygon: [Point(50, 50), Point(250, 50), Point(250, 150), Point(50, 150)])
        let sel = try XCTUnwrap(m.selection)
        XCTAssertEqual(sel.ids.count, 1, "only the stroke inside the lasso")
        let before = sel.bounds
        m.transformSelection(.translation(40, 30))
        let after = try XCTUnwrap(m.selection).bounds
        XCTAssertEqual(after.x, before.x + 40, accuracy: 0.01)
        XCTAssertEqual(after.y, before.y + 30, accuracy: 0.01)
        let stored = try lib.store.elements(pageId: page).first { $0.id == sel.ids[0] }
        XCTAssertEqual(try XCTUnwrap(stored).bounds.x, before.x + 40, accuracy: 0.01)
        m.undo()
        let restored = m.elements(page).first { $0.id == sel.ids[0] }
        XCTAssertEqual(try XCTUnwrap(restored).bounds.x, before.x, accuracy: 0.01)
    }

    func testSelectionRecolorRewidthDuplicateDelete() throws {
        let m = try lib.editor()
        let page = m.pages[0].id
        m.addStroke(pageId: page, points: Fixtures.line(100, 200, y: 100), style: Fixtures.style)
        m.selectAll()
        m.recolorSelection("#C8352E")
        guard case .stroke(let s1, _) = try XCTUnwrap(m.selectedElements.first).content else { return XCTFail("not a stroke") }
        XCTAssertEqual(s1.color, "#C8352EFF")
        m.rewidthSelection(5)
        guard case .stroke(let s2, _) = try XCTUnwrap(m.selectedElements.first).content else { return XCTFail("not a stroke") }
        XCTAssertEqual(s2.width, 5, accuracy: 0.001)
        m.duplicateSelection()
        XCTAssertEqual(m.elements(page).count, 2)
        XCTAssertEqual(m.selection?.ids.count, 1, "the copy is selected")
        let copyBounds = try XCTUnwrap(m.selection).bounds
        XCTAssertNotEqual(copyBounds.x, m.elements(page)[0].bounds.x, "the copy is offset")
        m.deleteSelection()
        XCTAssertEqual(m.elements(page).count, 1)
        XCTAssertNil(m.selection)
        m.undo()
        XCTAssertEqual(m.elements(page).count, 2)
    }

    func testCopyPasteShiftsOverTheOriginalAndCutRemoves() throws {
        let m = try lib.editor(pages: 2)
        let p1 = m.pages[0].id, p2 = m.pages[1].id
        m.addStroke(pageId: p1, points: Fixtures.line(100, 200, y: 100), style: Fixtures.style)
        m.selectAll(pageId: p1)
        let data = try XCTUnwrap(m.copySelectionData())
        XCTAssertNotNil(m.selectionPNG(), "«Captura» renders the selection")
        m.paste(elementsData: data, pageId: p1)
        XCTAssertEqual(m.elements(p1).count, 2)
        XCTAssertEqual(m.elements(p1)[1].bounds.x, m.elements(p1)[0].bounds.x + 16, accuracy: 0.01)
        m.paste(elementsData: data, pageId: p2)
        XCTAssertEqual(m.elements(p2).count, 1)
        XCTAssertEqual(m.elements(p2)[0].bounds.x, m.elements(p1)[0].bounds.x, accuracy: 0.01, "same place on another page")
        m.selectAll(pageId: p2)
        XCTAssertNotNil(m.cutSelection())
        XCTAssertTrue(m.elements(p2).isEmpty)
    }

    func testMoveSelectionToAnotherPageIsOneStep() throws {
        let m = try lib.editor(pages: 2)
        let p1 = m.pages[0].id, p2 = m.pages[1].id
        m.addStroke(pageId: p1, points: Fixtures.line(100, 200, y: 100), style: Fixtures.style)
        m.selectAll(pageId: p1)
        m.moveSelection(toPage: p2, transform: .translation(0, 50))
        XCTAssertTrue(m.elements(p1).isEmpty)
        XCTAssertEqual(m.elements(p2).count, 1)
        XCTAssertEqual(m.selection?.pageId, p2)
        m.undo()
        XCTAssertEqual(m.elements(p1).count, 1)
        XCTAssertTrue(m.elements(p2).isEmpty)
    }

    func testTextBoxCommitEditAndEmptyRemoves() throws {
        let m = try lib.editor()
        let page = m.pages[0].id
        m.beginNewText(pageId: page, at: Point(80, 120))
        XCTAssertNotNil(m.textSession)
        m.commitText("# Título\n\nTexto **negrita**")
        XCTAssertNil(m.textSession)
        let e = try XCTUnwrap(m.elements(page).first)
        guard case .text(let data) = e.content else { return XCTFail("not text") }
        XCTAssertEqual(data.markdown, "# Título\n\nTexto **negrita**")
        XCTAssertEqual(data.frame.x, 80, accuracy: 0.01)
        XCTAssertGreaterThan(data.frame.h, 30, "the box grows to fit its text")
        m.beginEditing(textId: e.id, pageId: page)
        m.commitText("Otro")
        guard case .text(let edited) = try XCTUnwrap(m.elements(page).first).content else { return XCTFail("not text") }
        XCTAssertEqual(edited.markdown, "Otro")
        m.beginEditing(textId: e.id, pageId: page)
        m.commitText("   ")
        XCTAssertTrue(m.elements(page).isEmpty, "emptying a box removes it")
        m.undo()
        XCTAssertEqual(m.elements(page).count, 1)
    }

    func testEmptyNewTextIsNotStored() throws {
        let m = try lib.editor()
        let page = m.pages[0].id
        m.beginNewText(pageId: page, at: Point(80, 120))
        m.commitText("")
        XCTAssertTrue(m.elements(page).isEmpty)
        m.beginFormula(pageId: page, at: Point(80, 120))
        XCTAssertEqual(m.textSession?.data.markdown, "$$  $$")
        m.commitText()
        XCTAssertTrue(m.elements(page).isEmpty, "an untouched formula template is dropped")
        XCTAssertFalse(m.canUndo)
    }

    func testFormulaIsTypesetAndErrorsAreReported() throws {
        let m = try lib.editor()
        let page = m.pages[0].id
        m.beginNewText(pageId: page, at: Point(80, 120))
        m.commitText("Área: $\\frac{a}{b}$")
        guard case .text(let data) = try XCTUnwrap(m.elements(page).first).content else { return XCTFail("not text") }
        XCTAssertEqual(data.math.count, 1, "the formula is typeset (SVG cached in the element)")
        XCTAssertTrue(EditorModel.mathErrors(in: "$\\frac{a}{b}$").isEmpty)
        let errors = EditorModel.mathErrors(in: "$\\frac{a$")
        XCTAssertEqual(errors.count, 1)
        XCTAssertFalse(errors[0].message.isEmpty)
    }

    func testImageInsertIsCenteredWithinHalfThePageCropAndRotate() throws {
        let m = try lib.editor()
        let page = m.pages[0]
        let e = try XCTUnwrap(m.insertImage(data: Fixtures.png(width: 2000, height: 1000), pageId: page.id))
        guard case .image(let img) = e.content else { return XCTFail("not an image") }
        XCTAssertLessThanOrEqual(img.frame.w, page.paper.width * 0.5 + 0.01)
        XCTAssertEqual(img.frame.w / img.frame.h, 2, accuracy: 0.01, "aspect kept")
        XCTAssertEqual(img.frame.center.x, page.paper.width / 2, accuracy: 0.5)
        XCTAssertEqual(m.selection?.ids, [e.id], "the new image is selected")
        m.cropImage(e.id, pageId: page.id, crop: Rect(x: 0, y: 0, w: 1000, h: 1000))
        guard case .image(let cropped) = try XCTUnwrap(m.element(e.id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertEqual(cropped.crop, Rect(x: 0, y: 0, w: 1000, h: 1000))
        XCTAssertEqual(cropped.frame.w, img.frame.w / 2, accuracy: 0.01, "same scale: half the pixels, half the width")
        m.rotateSelection(degrees: 90)
        guard case .image(let rotated) = try XCTUnwrap(m.element(e.id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertEqual(rotated.rotation.truncatingRemainder(dividingBy: 360), 90, accuracy: 0.01)
    }

    func testPageOperations() throws {
        let m = try lib.editor()
        let spy = CanvasSpy()
        m.canvas = spy
        let first = m.pages[0].id
        XCTAssertEqual(m.addPage(), 1)
        XCTAssertEqual(m.pages.count, 2)
        XCTAssertEqual(m.currentPageIndex, 1)
        XCTAssertEqual(spy.scrolledTo.last, 1)
        XCTAssertEqual(m.pageLabel, "Página 2 de 2")
        m.duplicatePage(first)
        XCTAssertEqual(m.pages.count, 3)
        XCTAssertEqual(m.pages[1].paper, m.pages[0].paper)
        m.movePage(from: 0, to: 2)
        XCTAssertEqual(m.pages.last?.id, first)
        m.toggleBookmark(first)
        XCTAssertTrue(try XCTUnwrap(m.page(first)).bookmarked)
        m.deletePages([first])
        XCTAssertEqual(m.pages.count, 2)
        XCTAssertNil(m.page(first))
        m.undo()
        XCTAssertNotNil(m.page(first), "deleting pages is undoable")
    }

    func testAddPageWithTemplateAndChangePaperForAll() throws {
        let m = try lib.editor()
        let grid = m.notebook.defaultPaper.with(template: .grid5)
        m.addPage(paper: grid)
        XCTAssertEqual(m.pages[1].paper.template, .grid5)
        m.setPaper(PaperChange(color: .black), scope: .page, pageId: m.pages[0].id)
        XCTAssertEqual(m.pages[0].paper.color, .black)
        XCTAssertNotEqual(m.pages[1].paper.color, .black)
        m.setPaper(PaperChange(template: .dots, color: .white), scope: .all)
        XCTAssertTrue(m.pages.allSatisfy { $0.paper.template == .dots && $0.paper.color == .white })
        XCTAssertEqual(m.notebook.defaultPaper.template, .dots, "new pages follow «Toda la libreta»")
    }

    func testSelectedPagesScope() throws {
        let m = try lib.editor(pages: 3)
        m.selectedPageIds = [m.pages[0].id, m.pages[2].id]
        m.setPaper(PaperChange(color: .yellow), scope: .selected)
        XCTAssertEqual(m.pages.map(\.paper.color), [.yellow, PaperSpec.default.color, .yellow])
    }

    func testInsertPDFAndExports() throws {
        let m = try lib.editor()
        m.addStroke(pageId: m.pages[0].id, points: Fixtures.line(100, 200, y: 100), style: Fixtures.style)
        let pdf = try m.exportPDF()
        XCTAssertTrue(pdf.starts(with: Data("%PDF".utf8)))
        m.insertPDF(data: pdf, atEnd: true)
        XCTAssertEqual(m.pages.count, 2)
        XCTAssertTrue(m.isPDFNotebook)
        m.undo()
        XCTAssertEqual(m.pages.count, 1, "inserting a PDF is one undo step")
        let png = try m.exportPageImage(m.pages[0].id, format: .png)
        XCTAssertTrue(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        let libreta = try m.exportLibretaData()
        let imported = try lib.store.importNotebook(libreta)
        XCTAssertEqual(try lib.store.pages(notebookId: imported.notebook.id).count, 1)
    }

    /// Round 3: «Insertar PDF» offers «Después de esta página» and «Al final» (as Android), and a file that cannot be
    /// read says so instead of doing nothing.
    func testInsertPDFAfterThePageOrAtTheEndAndUnreadableFiles() throws {
        let m = try lib.editor(pages: 3)
        let pdf = try m.exportPDF(pageIds: [m.pages[0].id])
        let url = lib.root.appendingPathComponent("uno.pdf")
        try pdf.write(to: url)
        let original = m.pages.map(\.id)
        m.goToPage(0, animated: false)
        m.insertPDF(fileURL: url, atEnd: false)
        XCTAssertEqual(m.pages.count, 4)
        XCTAssertEqual(m.pages[0].id, original[0])
        XCTAssertTrue(m.pages[1].background != nil, "after the current page")
        XCTAssertEqual(Array(m.pages[2...].map(\.id)), Array(original[1...]))
        m.goToPage(0, animated: false)
        m.insertPDF(fileURL: url, atEnd: true)
        XCTAssertEqual(m.pages.count, 5)
        XCTAssertTrue(m.pages[4].background != nil, "at the end")
        XCTAssertEqual(EditorModel.PDFInsertion.allCases.map(\.title), ["Después de esta página…", "Al final…"])
        m.message = nil
        m.insertPDF(fileURL: lib.root.appendingPathComponent("no-existe.pdf"), atEnd: false)
        XCTAssertEqual(m.message?.kind, .error)
        XCTAssertEqual(m.message?.text, "No se pudo leer «no-existe.pdf»")
        XCTAssertEqual(m.pages.count, 5)
    }

    /// «Línea de margen» (new notebook and «Cambiar papel»): ruled papers only; a page change sends only what differs.
    func testMarginLineChoice() throws {
        let m = try lib.editor()
        let page = m.pages[0]
        XCTAssertFalse(page.paper.margin)
        let on = PaperChoice.change(from: page.paper, template: page.paper.template, color: page.paper.color, size: page.paper.size,
                                    orientation: page.paper.orientation, margin: true, scope: .page)
        XCTAssertEqual(on, PaperChange(margin: true))
        m.setPaper(on, scope: .page, pageId: page.id)
        XCTAssertTrue(try XCTUnwrap(m.page(page.id)).paper.margin)
        XCTAssertTrue(PaperGeometry.layout(for: try XCTUnwrap(m.page(page.id)).paper).lines.contains { $0.role == .margin })
        let grid = PaperChoice.change(from: try XCTUnwrap(m.page(page.id)).paper, template: .grid5, color: page.paper.color,
                                      size: page.paper.size, orientation: page.paper.orientation, margin: true, scope: .page)
        XCTAssertEqual(grid, PaperChange(template: .grid5, margin: false), "no margin line on a grid")
        XCTAssertEqual(PaperChoice.change(from: page.paper, template: .ruledWide, color: .white, size: .a4, orientation: .portrait,
                                          margin: false, scope: .all).margin, false, "the whole notebook gets every choice")
        var draft = NotebookDraft()
        draft.margin = true
        XCTAssertTrue(draft.paper.margin, "ruled-medium by default: the margin applies")
        draft.template = .dots
        XCTAssertFalse(draft.paper.margin)
    }

    func testSearchFindsTextOnPages() throws {
        let m = try lib.editor(pages: 2)
        m.beginNewText(pageId: m.pages[1].id, at: Point(50, 50))
        m.commitText("Fotosíntesis y clorofila")
        let hits = m.search("clorofila")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.pageNumber, 2)
    }

    func testExternalChangesAreReloaded() throws {
        let m = try lib.editor()
        let page = m.pages[0].id
        XCTAssertFalse(m.reloadIfChangedExternally())
        // A second connection (like the CLI) writes a stroke.
        let other = try LibretaStore(location: LibraryLocation(root: lib.root))
        _ = try other.addElements([.stroke(Fixtures.style, points: Fixtures.line(10, 50, y: 10))], pageId: page)
        XCTAssertTrue(m.reloadIfChangedExternally())
        XCTAssertEqual(m.elements(page).count, 1)
    }

    func testRenameAndClose() throws {
        let m = try lib.editor(pages: 2)
        m.rename("Biología")
        XCTAssertEqual(m.notebook.title, "Biología")
        m.goToPage(1)
        m.close()
        XCTAssertEqual(try lib.store.notebook(m.notebook.id)?.lastPageId, m.pages[1].id, "reopens where it was left")
    }

    // MARK: Moving a selection to another page (round 4)

    /// Finding (round 4): a selection could not be dropped on another page's thumbnail (only page reordering was
    /// accepted there). A selection dragged over a thumbnail now drops on that page, keeping its place, in one step.
    func testSelectionDropsOnAThumbnailInOneStep() throws {
        let m = try lib.editor(pages: 3)
        let src = m.pages[0].id, dst = m.pages[2].id
        let a = try XCTUnwrap(m.addStroke(pageId: src, points: Fixtures.line(100, 300, y: 200), style: Fixtures.style))
        m.setSelection(pageId: src, ids: [a.id])
        m.thumbnailArea = CGRect(x: 0, y: 100, width: 120, height: 600)
        m.thumbnailFrames = [src: CGRect(x: 10, y: 110, width: 96, height: 136),
                             m.pages[1].id: CGRect(x: 10, y: 260, width: 96, height: 136),
                             dst: CGRect(x: 10, y: 410, width: 96, height: 136)]
        XCTAssertEqual(m.selectionDropTarget(at: CGPoint(x: 50, y: 450)), dst)
        XCTAssertNil(m.selectionDropTarget(at: CGPoint(x: 50, y: 150)), "its own page is not a target")
        XCTAssertNil(m.selectionDropTarget(at: CGPoint(x: 300, y: 450)), "outside the thumbnails")
        XCTAssertNil(m.selectionDropTarget(at: CGPoint(x: 50, y: 720)), "a thumbnail scrolled out of the column")
        m.thumbnailFrames[m.pages[1].id] = CGRect(x: 10, y: 650, width: 96, height: 136)
        XCTAssertNil(m.selectionDropTarget(at: CGPoint(x: 50, y: 720)))

        m.dropSelection(onPage: dst)
        XCTAssertTrue(m.elements(src).isEmpty)
        let moved = try XCTUnwrap(m.elements(dst).first)
        XCTAssertEqual(moved.id, a.id)
        XCTAssertEqual(moved.bounds, a.bounds, "same place on the other page")
        XCTAssertEqual(m.selection?.pageId, dst, "still selected, on its new page")
        XCTAssertEqual(m.currentPageIndex, 2, "the canvas goes to that page")
        m.undo()
        XCTAssertEqual(m.elements(src).map(\.id), [a.id], "one undo step")
        XCTAssertTrue(m.elements(dst).isEmpty)
    }

    /// Dropped on a smaller page, the selection is moved just enough to stay on it.
    func testSelectionDroppedOnASmallerPageStaysOnIt() throws {
        let m = try lib.editor(pages: 1, paper: PaperSpec(template: .blank, color: .white, size: .a4))
        _ = m.addPage(after: m.pages[0].id, paper: PaperSpec(template: .blank, color: .white, size: .a5))
        let src = m.pages[0].id, dst = m.pages[1].id
        let a = try XCTUnwrap(m.addStroke(pageId: src, points: Fixtures.line(400, 560, y: 780), style: Fixtures.style))
        m.setSelection(pageId: src, ids: [a.id])
        m.dropSelection(onPage: dst)
        let moved = try XCTUnwrap(m.elements(dst).first)
        let a5 = try XCTUnwrap(m.page(dst)).paper
        XCTAssertLessThanOrEqual(moved.bounds.maxX, a5.width + 0.1, "(points are stored on a 1/20 pt grid)")
        XCTAssertLessThanOrEqual(moved.bounds.maxY, a5.height + 0.1)
        XCTAssertEqual(moved.bounds.w, a.bounds.w, accuracy: 0.1, "moved, not scaled")
    }

    /// The canvas scrolls while a dragged selection is near its top or bottom edge, faster deeper into the band.
    func testAutoScrollSpeedNearTheEdges() {
        XCTAssertEqual(DragAutoScroll.velocity(y: 400, minY: 0, maxY: 800), 0, "middle: no scroll")
        XCTAssertLessThan(DragAutoScroll.velocity(y: 10, minY: 0, maxY: 800), 0, "top band: up")
        XCTAssertGreaterThan(DragAutoScroll.velocity(y: 790, minY: 0, maxY: 800), 0, "bottom band: down")
        XCTAssertGreaterThan(DragAutoScroll.velocity(y: 795, minY: 0, maxY: 800), DragAutoScroll.velocity(y: 760, minY: 0, maxY: 800))
        XCTAssertEqual(DragAutoScroll.velocity(y: 900, minY: 0, maxY: 800), DragAutoScroll.maxSpeed, "past the edge: full speed")
        XCTAssertEqual(DragAutoScroll.velocity(y: 790, minY: 0, maxY: 120), 0, "a viewport too short never scrolls")
    }

    /// Round 4: the «Portada» tile above the thumbnails (Mac and iPad) opens «Cambiar portada»; applying it changes
    /// the open notebook's cover and title.
    func testCoverChangesFromTheEditor() throws {
        let m = try lib.editor()
        let cover = CoverSpec(design: .classicBlue, color: "#7A2E2E", showTitle: false)
        m.setCover(cover, title: "Física II")
        XCTAssertEqual(m.notebook.cover, cover)
        XCTAssertEqual(m.notebook.title, "Física II")
        XCTAssertEqual(try lib.store.requireNotebook(m.notebook.id).cover, cover, "stored")
    }
}
