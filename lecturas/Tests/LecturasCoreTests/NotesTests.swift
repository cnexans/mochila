import XCTest
import CoreGraphics
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// The notes half: annotations (D32 rules, undo), sticky layout, sheets (D34–D39), Libreta packages (D40, D41) and
/// the annotated PDF (D43). Synthetic corpora only.
final class NotesTests: XCTestCase {
    var t: TempLibrary!
    var lib: Library { t.library }

    override func setUpWithError() throws { t = try TempLibrary() }
    override func tearDown() { t = nil }

    func addPDF(_ name: String = "Ana López - Física (2001).pdf", pages: Int = 3, title: String? = nil) throws -> Book {
        let u = try t.write(name, Fixtures.pdf(pages: Fixtures.textPages(pages), title: title))
        let r = try t.add([u])
        return try XCTUnwrap(r.first?.book)
    }

    func pageText(_ b: Book, _ page: Int) throws -> PositionedText {
        try TextSelection.positionedText(library: lib, bookId: b.id, page: page)
    }

    func range(_ text: PositionedText, _ s: String, from: Int = 0) throws -> Range<Int> {
        let ns = text.text as NSString
        let r = ns.range(of: s, options: .literal, range: NSRange(location: from, length: ns.length - from))
        XCTAssertNotEqual(r.location, NSNotFound, "«\(s)» no está")
        return r.location..<(r.location + r.length)
    }

    func updatedAt(_ b: Book) throws -> Int64 { try lib.requireBook(b.id).updatedAt }

    // MARK: Bookmarks

    func testBookmarks() throws {
        let b = try addPDF()
        let before = try updatedAt(b)
        let m = try Annotations.addBookmark(lib, bookId: b.id, locator: .pdf(page: 2, y: nil), name: "  Ley  de   Ohm ")
        XCTAssertEqual(m.name, "Ley de Ohm")
        XCTAssertEqual(m.position, 2)
        XCTAssertGreaterThan(try updatedAt(b), before)
        XCTAssertEqual(try Annotations.renameBookmark(lib, id: m.id, name: "Ohm").name, "Ohm")
        XCTAssertThrowsError(try Annotations.addBookmark(lib, bookId: b.id, locator: .pdf(page: 9, y: nil))) { e in
            XCTAssertEqual((e as? LibretaError)?.code, .invalid)
        }
        // The ribbon toggles.
        XCTAssertNotNil(try Annotations.toggleBookmark(lib, bookId: b.id, page: 1))
        XCTAssertNil(try Annotations.toggleBookmark(lib, bookId: b.id, page: 1))
        XCTAssertEqual(try lib.bookmarks(bookId: b.id).map(\.id), [m.id])
        try Annotations.deleteBookmark(lib, id: m.id)
        XCTAssertTrue(try lib.bookmarks(bookId: b.id).isEmpty)
        XCTAssertThrowsError(try Annotations.deleteBookmark(lib, id: m.id)) { e in XCTAssertEqual((e as? LibretaError)?.code, .notFound) }
    }

    // MARK: Highlights (D32)

    func testHighlightByTextHasQuadsAndFTS() throws {
        let b = try addPDF()
        let h = try Annotations.addHighlight(lib, bookId: b.id, page: 1, text: "Pagina 1", color: .green, note: "título")
        guard case .pdfText(let page, let start, let end, let exact, _, _, let quads) = h.anchor else { return XCTFail("\(h.anchor)") }
        XCTAssertEqual(page, 1)
        XCTAssertEqual(exact, "Pagina 1")
        XCTAssertEqual(end - start, 8)
        XCTAssertFalse(quads.isEmpty, "la selección tiene geometría")
        XCTAssertEqual(h.position, 1 + Double(start) / 1_000_000)
        XCTAssertEqual(try lib.db.scalarInt("SELECT COUNT(*) FROM notes_fts WHERE kind = 'highlight' AND ref_id = ?", [h.id]), 1)
        _ = try Annotations.updateHighlight(lib, id: h.id, color: .pink, note: "")
        XCTAssertEqual(try lib.db.scalarInt("SELECT COUNT(*) FROM notes_fts WHERE ref_id = ?", [h.id]), 0)
        XCTAssertEqual(try Annotations.requireHighlight(lib, h.id).color, .pink)
        XCTAssertThrowsError(try Annotations.addHighlight(lib, bookId: b.id, page: 1, text: "no existe esto")) { e in
            XCTAssertEqual((e as? LibretaError)?.code, .notFound)
        }
        let rect = try Annotations.addHighlight(lib, bookId: b.id, anchor: .pdfRect(page: 2, rect: [10, 10, 100, 40]), text: "")
        XCTAssertEqual(rect.position, 2)
    }

    func testSameColorMergesAndJoinsNotes() throws {
        let b = try addPDF()
        let pt = try pageText(b, 1)
        let n = pt.text.utf16.count
        XCTAssertGreaterThan(n, 100)
        let a = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 10..<30, color: .yellow, note: "primera", positioned: pt)
        let c = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 50..<60, color: .yellow, note: "segunda", positioned: pt)
        let merged = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 25..<55, color: .yellow, note: "nueva", positioned: pt)
        let all = try lib.highlights(bookId: b.id)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(merged.id, a.id, "el resaltado más viejo conserva su fila")
        XCTAssertEqual(merged.note, "primera\nsegunda\nnueva")
        guard case .pdfText(_, 10, 60, let exact, _, _, _) = merged.anchor else { return XCTFail("\(merged.anchor)") }
        XCTAssertEqual(exact, String(decoding: Array(pt.text.utf16)[10..<60], as: UTF16.self))
        XCTAssertThrowsError(try Annotations.requireHighlight(lib, c.id))
        XCTAssertEqual(try lib.db.scalarInt("SELECT COUNT(*) FROM notes_fts WHERE kind = 'highlight'"), 1)
    }

    func testOtherColorTakesOver() throws {
        let b = try addPDF()
        let pt = try pageText(b, 1)
        let inside = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 40..<45, color: .blue, positioned: pt)
        let left = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 20..<35, color: .green, note: "izq", positioned: pt)
        let wide = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 60..<120, color: .pink, note: "partida", positioned: pt)
        _ = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 30..<50, color: .yellow, positioned: pt)
        _ = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 80..<90, color: .yellow, positioned: pt)
        let all = try lib.highlights(bookId: b.id)
        func span(_ h: Highlight) -> Range<Int>? {
            if case .pdfText(_, let s, let e, _, _, _, _) = h.anchor { return s..<e }
            return nil
        }
        XCTAssertNil(all.first { $0.id == inside.id }, "adentro: borrado")
        XCTAssertEqual(all.first { $0.id == left.id }.flatMap(span), 20..<30, "recortado")
        XCTAssertEqual(all.first { $0.id == left.id }?.note, "izq")
        XCTAssertEqual(all.first { $0.id == wide.id }.flatMap(span), 60..<80, "partido: la fila queda con la izquierda")
        XCTAssertEqual(all.first { $0.id == wide.id }?.note, "partida")
        let right = try XCTUnwrap(all.first { $0.color == .pink && $0.id != wide.id })
        XCTAssertEqual(span(right), 90..<120)
        XCTAssertEqual(right.note, "")
        XCTAssertEqual(all.filter { $0.color == .yellow }.compactMap(span), [30..<50, 80..<90])
        // Listing order follows position.
        XCTAssertEqual(all.compactMap(span), [20..<30, 30..<50, 60..<80, 80..<90, 90..<120])
    }

    // MARK: Undo (AnnotationSession)

    func testUndoRedoOneGesture() throws {
        let b = try addPDF()
        let pt = try pageText(b, 1)
        let s = try AnnotationSession(library: lib, bookId: b.id)
        try s.perform(.highlight) { _ = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 10..<20, color: .yellow, note: "a", positioned: pt) }
        try s.perform(.highlight) { _ = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 30..<40, color: .blue, positioned: pt) }
        // One gesture that merges and trims = one step.
        try s.perform(.highlight) { _ = try Annotations.addHighlight(lib, bookId: b.id, page: 1, range: 15..<35, color: .yellow, note: "b", positioned: pt) }
        XCTAssertEqual(try lib.highlights(bookId: b.id).count, 2)
        XCTAssertEqual(s.undoOperation, .highlight)
        try s.undo()
        let afterUndo = try lib.highlights(bookId: b.id)
        XCTAssertEqual(afterUndo.count, 2)
        XCTAssertEqual(afterUndo.map(\.note).sorted(), ["", "a"])
        XCTAssertEqual(try lib.db.scalarInt("SELECT COUNT(*) FROM notes_fts WHERE kind = 'highlight' AND text = 'a'"), 1)
        try s.redo()
        XCTAssertEqual(try lib.highlights(bookId: b.id).first?.note, "a\nb")
        try s.undo(); try s.undo(); try s.undo()
        XCTAssertTrue(try lib.highlights(bookId: b.id).isEmpty)
        XCTAssertFalse(s.canUndo)
        XCTAssertThrowsError(try s.undo())
        // A change made elsewhere blocks undo; nothing changes and the step leaves the stack.
        try s.redo()
        let h = try XCTUnwrap(lib.highlights(bookId: b.id).first)
        _ = try Annotations.updateHighlight(lib, id: h.id, color: .pink, note: nil)
        XCTAssertThrowsError(try s.undo()) { e in XCTAssertEqual((e as? LibretaError)?.message, AnnotationSession.undoConflict) }
        XCTAssertEqual(try lib.highlights(bookId: b.id).first?.color, .pink)
        XCTAssertFalse(s.canUndo)
        // Empty gestures record nothing; other books are refused.
        try s.perform(.other) {}
        XCTAssertFalse(s.canUndo)
        let other = try addPDF("otro.pdf", title: "Otro libro")
        XCTAssertThrowsError(try s.perform(.bookmark) { _ = try Annotations.addBookmark(lib, bookId: other.id, locator: .pdf(page: 1, y: nil)) })
        XCTAssertTrue(try lib.bookmarks(bookId: other.id).isEmpty, "revertido")
    }

    func testUndoStickyAndMarker() throws {
        let b = try addPDF()
        let s = try AnnotationSession(library: lib, bookId: b.id)
        let note = try s.perform(.sticky) { try Annotations.addStickyNote(lib, bookId: b.id, page: 1, at: (300, 200), text: "hola") }
        try s.perform(.stickyInk) {
            _ = try Annotations.addStickyInk(lib, id: note.id, strokes: [[StrokePoint(x: 10, y: 10), StrokePoint(x: 50, y: 60)]])
        }
        try s.perform(.stickyMove) { _ = try Annotations.moveStickyNote(lib, id: note.id, to: (100, 100)) }
        XCTAssertEqual(try Annotations.requireStickyNote(lib, note.id).anchor["pinned"], .bool(true))
        try s.undo()
        XCTAssertEqual(try Annotations.requireStickyNote(lib, note.id).anchor["pinned"], .bool(false))
        try s.undo()
        XCTAssertTrue(try Annotations.requireStickyNote(lib, note.id).strokes.isEmpty)
        try s.perform(.stickyDelete) { try Annotations.deleteStickyNote(lib, id: note.id) }
        XCTAssertEqual(try lib.db.scalarInt("SELECT COUNT(*) FROM notes_fts WHERE kind = 'sticky'"), 0)
        try s.undo()
        XCTAssertEqual(try Annotations.requireStickyNote(lib, note.id).text, "hola")
        XCTAssertEqual(try lib.db.scalarInt("SELECT COUNT(*) FROM notes_fts WHERE kind = 'sticky'"), 1)
        let strokes = try s.perform(.marker) { try Annotations.addMarkerStrokes(lib, bookId: b.id, page: 2, randomCount: 3, seed: 7) }
        XCTAssertEqual(strokes.count, 3)
        try s.undo()
        XCTAssertEqual(try lib.markerStrokes(bookId: b.id).count, 0)
    }

    // MARK: Marker strokes

    func testMarkerStrokesAndEraser() throws {
        let b = try addPDF()
        let a = try Annotations.addMarkerStrokes(lib, bookId: b.id, page: 1, randomCount: 4, seed: 42)
        let style = try StrokeStyle(json: a[0].style)
        XCTAssertEqual(style.tool, .highlighter)
        XCTAssertTrue(style.color.hasSuffix("59"), style.color)
        XCTAssertTrue(Annotations.markerWidths.contains(style.width))
        // Same seed, same strokes (another library).
        let t2 = try TempLibrary()
        let u = try t2.write("x.pdf", Fixtures.pdf(pages: Fixtures.textPages(3)))
        let b2 = try XCTUnwrap(try t2.add([u]).first?.book)
        let a2 = try Annotations.addMarkerStrokes(t2.library, bookId: b2.id, page: 1, randomCount: 4, seed: 42)
        XCTAssertEqual(a.map(\.stroke), a2.map(\.stroke))
        XCTAssertThrowsError(try Annotations.addMarkerStroke(lib, bookId: b.id, page: 1, points: [StrokePoint(x: 1, y: 1)], width: 13))
        // The eraser removes whole strokes it touches.
        let line = try Annotations.addMarkerStroke(lib, bookId: b.id, page: 2, points: (0..<20).map { StrokePoint(x: 100 + Double($0) * 5, y: 300) })
        XCTAssertEqual(try Annotations.eraseMarkerStrokes(lib, bookId: b.id, page: 2, path: [(150, 250), (150, 350)]), [line.id])
        XCTAssertTrue(try Annotations.eraseMarkerStrokes(lib, bookId: b.id, page: 2, path: [(150, 250), (150, 350)]).isEmpty)
        XCTAssertEqual(try lib.markerStrokes(bookId: b.id).count, 4)
    }

    // MARK: Sticky notes and layout (D31)

    func testStickyEraserPreservesOtherInkAndText() throws {
        let b = try addPDF()
        let n = try Annotations.addStickyNote(lib, bookId: b.id, page: 1, at: (30, 30), text: "Texto")
        let ink = try Annotations.addStickyInk(lib, id: n.id, strokes: [
            [StrokePoint(x: 10, y: 20), StrokePoint(x: 90, y: 20)],
            [StrokePoint(x: 10, y: 80), StrokePoint(x: 90, y: 80)]
        ])
        try Annotations.eraseStickyInk(lib, id: n.id, path: [Point(50, 10), Point(50, 30)], radius: 6)
        let result = try XCTUnwrap(lib.stickyNotes(bookId: b.id).first)
        XCTAssertEqual(result.strokes.map(\.id), [ink.strokes[1].id])
        XCTAssertEqual(result.text, "Texto")
    }

    func testStickyNotes() throws {
        let b = try addPDF()
        let n = try Annotations.addStickyNote(lib, bookId: b.id, page: 1, at: (300, 200))
        XCTAssertTrue(try Annotations.closeStickyNote(lib, id: n.id), "vacía al cerrar: se borra")
        let m = try Annotations.addStickyNote(lib, bookId: b.id, page: 1, at: (300, 200), text: "Revisar", color: .blue)
        XCTAssertFalse(try Annotations.closeStickyNote(lib, id: m.id))
        XCTAssertEqual(try Annotations.updateStickyNote(lib, id: m.id, text: "Revisar ecuación", color: .pink).color, .pink)
        XCTAssertEqual(try lib.db.queryOne("SELECT text FROM notes_fts WHERE ref_id = ?", [m.id])?.string("text"), "Revisar ecuación")
        XCTAssertThrowsError(try Annotations.updateStickyNote(lib, id: m.id, text: String(repeating: "a", count: 70_000), color: nil))
        let inked = try Annotations.addStickyInk(lib, id: m.id, strokes: [[StrokePoint(x: 10, y: 10), StrokePoint(x: 20, y: 300)]])
        XCTAssertEqual(inked.strokes.count, 1)
        XCTAssertEqual(StickyLayout.canvasHeight(inked), 410)
        XCTAssertThrowsError(try Annotations.addStickyInk(lib, id: m.id, strokes: [[StrokePoint(x: 500, y: 10)]]))
        XCTAssertTrue(try Annotations.removeStickyInk(lib, id: m.id, strokeIds: inked.strokes.map(\.id)).strokes.isEmpty)
        XCTAssertEqual(StickyLayout.accessibilityLabel(m), "Nota adhesiva: Revisar")
    }

    func testStickyLayout() {
        func anchor(_ x: Double, _ y: Double, pinned: Bool = false) -> JSONValue {
            .object(["kind": .string("pdf"), "page": .int(1), "x": .number(x), "y": .number(y), "pinned": .bool(pinned)])
        }
        let w = 600.0, h = 800.0
        XCTAssertTrue(StickyLayout.iconCenter(anchor: anchor(200, 300), pageWidth: w, pageHeight: h)! == (27, 300))
        XCTAssertTrue(StickyLayout.iconCenter(anchor: anchor(400, 300), pageWidth: w, pageHeight: h)! == (573, 300))
        XCTAssertTrue(StickyLayout.iconCenter(anchor: anchor(30, 300), pageWidth: w, pageHeight: h)! == (30, 300), "cerca del borde: en el punto")
        XCTAssertTrue(StickyLayout.iconCenter(anchor: anchor(250, 5, pinned: true), pageWidth: w, pageHeight: h)! == (250, 11), "anclada, ajustada a la página")
        XCTAssertNil(StickyLayout.iconCenter(anchor: .object(["kind": .string("epub")]), pageWidth: w, pageHeight: h))
        XCTAssertEqual(StickyLayout.canvasHeight(maxY: nil), 170)
        XCTAssertEqual(StickyLayout.canvasHeight(maxY: 146), 170)
        XCTAssertEqual(StickyLayout.canvasHeight(maxY: 147), 290)
        XCTAssertEqual(StickyLayout.canvasHeight(maxY: 5000), 1010)
        func note(_ id: String, _ x: Double, _ y: Double, pinned: Bool = false) -> StickyNote {
            StickyNote(id: id, bookId: "b", anchor: anchor(x, y, pinned: pinned), position: 1, color: .yellow, text: "", strokes: [], createdAt: 0, updatedAt: 0)
        }
        let c = StickyLayout.iconCenters([note("a", 200, 100), note("b", 150, 110), note("c", 220, 790), note("d", 210, 112, pinned: true),
                                          note("e", 500, 105)], pageWidth: w, pageHeight: h)
        XCTAssertTrue(c["a"]! == (27, 100))
        XCTAssertTrue(c["b"]! == (27, 126))
        XCTAssertTrue(c["c"]! == (27, 789))
        XCTAssertTrue(c["d"]! == (210, 112))
        XCTAssertTrue(c["e"]! == (573, 105), "el otro margen no se apila")
    }

    // MARK: Sheets (D34–D39)

    func testSheetsLifecycle() throws {
        let b = try addPDF(pages: 5)
        XCTAssertTrue(try lib.sheets(bookId: b.id).isEmpty)
        let s3 = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 3, pageLabels: nil), text: "Tercera")
        let s1 = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil), paper: .cuadriculado, randomStrokes: 2)
        let s3b = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 3, pageLabels: nil), paper: .liso)
        let free = try NotesNotebook.createSheet(lib, bookId: b.id, reference: nil)
        XCTAssertEqual(s3.refLabel, "p. 3")
        XCTAssertNil(free.ref)
        let store = try lib.notesStore()
        let nbId = NotesNotebook.notebookId(bookSHA256: b.sha256)
        XCTAssertEqual(try NotesNotebook.storedNotebookId(lib, bookId: b.id), nbId)
        let nb = try XCTUnwrap(try store.notebook(nbId))
        XCTAssertEqual(nb.title, "Notas — \(b.title)")
        XCTAssertTrue(nb.cover.design.isClassic)
        // Notebook order = position order (ties by creation).
        XCTAssertEqual(try store.pages(notebookId: nbId).map(\.id), [free.pageId, s1.pageId, s3.pageId, s3b.pageId])
        XCTAssertEqual(try lib.sheets(bookId: b.id).map(\.pageId), [free.pageId, s1.pageId, s3.pageId, s3b.pageId])
        let page = try store.requirePage(s1.pageId)
        XCTAssertEqual(page.paper.template, .grid5)
        XCTAssertEqual(page.paper.color, .white)
        XCTAssertEqual(page.paper.width, 595); XCTAssertEqual(page.paper.height, 842)
        XCTAssertEqual(NotesNotebook.elementCount(lib, pageId: s1.pageId), 2)
        XCTAssertEqual(try lib.db.queryOne("SELECT text FROM notes_fts WHERE kind = 'sheet' AND ref_id = ?", [s3.pageId])?.string("text"), "Tercera")
        // Current sheet (D34).
        XCTAssertEqual(try NotesNotebook.currentSheet(lib, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil))?.pageId, s1.pageId)
        // Soft delete, restore, purge; the last sheet takes the notebook with it.
        try NotesNotebook.deleteSheet(lib, pageId: s3.pageId)
        XCTAssertEqual(try lib.sheets(bookId: b.id).count, 3)
        XCTAssertEqual(try lib.db.scalarInt("SELECT COUNT(*) FROM notes_fts WHERE kind = 'sheet'"), 0)
        try NotesNotebook.restoreSheet(lib, pageId: s3.pageId)
        XCTAssertEqual(try lib.db.scalarInt("SELECT COUNT(*) FROM notes_fts WHERE kind = 'sheet'"), 1)
        for s in [s3, s3b, free] { try NotesNotebook.deleteSheet(lib, pageId: s.pageId) }
        XCTAssertEqual(try NotesNotebook.purgeDeleted(lib, bookId: b.id).count, 3)
        XCTAssertEqual(try store.pages(notebookId: nbId).map(\.id), [s1.pageId])
        XCTAssertTrue(try NotesNotebook.discardIfEmpty(lib, pageId: try NotesNotebook.createSheet(lib, bookId: b.id, reference: nil).pageId))
        try NotesNotebook.deleteSheet(lib, pageId: s1.pageId)
        try NotesNotebook.purgeDeleted(lib)
        XCTAssertNil(try store.notebook(nbId))
        XCTAssertNil(try NotesNotebook.storedNotebookId(lib, bookId: b.id))
        XCTAssertTrue(try NotesNotebook.reconcile(lib, repair: false).isEmpty)
        // A new first sheet recreates the notebook with the same id.
        _ = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 2, pageLabels: nil), text: "otra vez")
        XCTAssertNotNil(try store.notebook(nbId))
    }

    func testSheetEditingSessionAndCalco() throws {
        let b = try addPDF()
        let s = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil))
        let log = try NotesNotebook.operationLog(lib, bookId: b.id, sessionId: "cli")
        XCTAssertEqual(log.scope, .elementsOnly)
        _ = try log.addElements([.text(TextData(frame: Rect(x: 50, y: 50, w: 200, h: 40), markdown: "entropía", mode: .plain))], pageId: s.pageId)
        try NotesNotebook.sheetDidChange(lib, pageId: s.pageId)
        XCTAssertEqual(try lib.db.queryOne("SELECT text FROM notes_fts WHERE kind = 'sheet'")?.string("text"), "entropía")
        XCTAssertThrowsError(try log.addPage(), "agregar hojas no es parte del deshacer")
        try log.undo()
        try NotesNotebook.sheetDidChange(lib, pageId: s.pageId)
        XCTAssertEqual(try lib.db.scalarInt("SELECT COUNT(*) FROM notes_fts WHERE kind = 'sheet'"), 0)
        XCTAssertEqual(try NotesNotebook.setCalcoOffset(lib, pageId: s.pageId, dx: 5, dy: -30.456).calcoOffset.dx, 0, "se ajusta a 0 dentro de 8 pt")
        XCTAssertEqual(try NotesNotebook.requireSheet(lib, s.pageId).calcoDY, -30.46)
        try NotesNotebook.setPaper(lib, pageId: s.pageId, paper: .liso)
        XCTAssertEqual(try lib.notesStore().requirePage(s.pageId).paper.template, .blank)
    }

    func testSheetSizeClamp() {
        XCTAssertTrue(NotesNotebook.sheetSize(pageWidth: 612, pageHeight: 792) == (Size(width: 612, height: 792), 1))
        let big = NotesNotebook.sheetSize(pageWidth: 3000, pageHeight: 4000)
        XCTAssertEqual(big.size, Size(width: 1500, height: 2000)); XCTAssertEqual(big.scale, 0.5)
        let small = NotesNotebook.sheetSize(pageWidth: 100, pageHeight: 150)
        XCTAssertEqual(small.size, Size(width: 200, height: 300)); XCTAssertEqual(small.scale, 2)
        XCTAssertEqual(NotesNotebook.sheetSize(pageWidth: 100, pageHeight: 3000).size, Size(width: 200, height: 2000))
    }

    func testReconcile() throws {
        let b = try addPDF()
        let s1 = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil), text: "uno")
        let s2 = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 2, pageLabels: nil), text: "dos")
        let store = try lib.notesStore()
        let nbId = NotesNotebook.notebookId(bookSHA256: b.sha256)
        // A crash after the Libreta write: an orphan page; a page lost: a row without page; a stray notebook.
        let orphan = try store.addPage(notebookId: nbId, at: .start)
        try store.purgePages([s2.pageId])
        let stray = try store.createNotebook(title: "suelto")
        let found = try NotesNotebook.reconcile(lib, repair: false)
        XCTAssertEqual(Set(found.map(\.kind)), ["orphan-notebook", "sheet-missing-page", "sheet-orphan-page"])
        XCTAssertEqual(try lib.check().map(\.kind).filter { $0.hasPrefix("sheet") || $0.hasPrefix("orphan-notebook") }.count, found.count)
        try NotesNotebook.reconcile(lib, repair: true)
        XCTAssertNil(try store.notebook(stray.id))
        XCTAssertEqual(try lib.sheets(bookId: b.id).map(\.pageId), [s1.pageId, orphan.id])
        XCTAssertEqual(try store.pages(notebookId: nbId).map(\.id), [s1.pageId, orphan.id], "orden realineado")
        XCTAssertNil(try NotesNotebook.requireSheet(lib, orphan.id).ref)
        XCTAssertTrue(try NotesNotebook.reconcile(lib, repair: false).isEmpty)
        // A crash before the Lecturas write of the first sheet: a notebook without a row is purged.
        let c = try addPDF("c.pdf", title: "Otro")
        _ = try store.createNotebook(id: NotesNotebook.notebookId(bookSHA256: c.sha256), title: "Notas — Otro")
        XCTAssertEqual(try NotesNotebook.reconcile(lib, repair: true).map(\.kind), ["orphan-notebook"])
        XCTAssertNil(try store.notebook(NotesNotebook.notebookId(bookSHA256: c.sha256)))
        // Purging the book removes its notebook.
        try lib.markDeleted([b.id]); try lib.purge([b.id])
        XCTAssertNil(try store.notebook(nbId))
    }

    func testReconcileWithoutSheets() throws {
        _ = try addPDF()
        XCTAssertTrue(try NotesNotebook.reconcile(lib, repair: true).isEmpty)
        let stray = try lib.notesStore().createNotebook(title: "suelto")
        XCTAssertEqual(try NotesNotebook.reconcile(lib, repair: false).map(\.kind), ["orphan-notebook"])
        XCTAssertEqual(try lib.check(repair: true).map(\.kind), ["orphan-notebook"])
        XCTAssertNil(try lib.notesStore().notebook(stray.id))
    }

    // MARK: Libreta packages (D40, D41)

    func testSheetPackage() throws {
        let b = try addPDF(title: "Física moderna")
        let s1 = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil), randomStrokes: 1)
        let s2 = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 2, pageLabels: nil), text: "Notas")
        _ = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 3, pageLabels: nil)) // empty: never sent
        XCTAssertEqual(NotesNotebook.sendState(lib, pageId: s1.pageId), .never)
        XCTAssertEqual(try NotesNotebook.unsentCount(lib, bookId: b.id), 2)
        let out = t.root.appendingPathComponent("a.libreta")
        let dry = try LibretaPackage.export(lib, bookId: b.id, scope: .changed, to: out, record: false, channel: .cli)
        let again = try LibretaPackage.export(lib, bookId: b.id, scope: .changed, to: t.root.appendingPathComponent("b.libreta"), record: false, channel: .cli)
        XCTAssertNotEqual(dry.sha256, again.sha256, "otra hora de envío")
        let data = try Data(contentsOf: out)
        let json = try JSONValue.parse(data)
        XCTAssertEqual(data, CanonicalJSON.data(json), "canónico")
        XCTAssertEqual(json["append"]?["notebookKey"]?.stringValue, "lecturas-book:\(b.sha256)")
        XCTAssertEqual(json["append"]?["source"]?.stringValue, "Lecturas")
        let keys = json["append"]?["items"]?.arrayValue?.compactMap { $0["key"]?.stringValue } ?? []
        XCTAssertEqual(keys.count, 2)
        XCTAssertTrue(keys[0].hasPrefix("sheet:\(s1.pageId):"))
        XCTAssertEqual(keys[0].count, "sheet:".count + 16 + 1 + 16)
        XCTAssertEqual(json["notebook"]?["id"]?.stringValue, NotesNotebook.notebookId(bookSHA256: b.sha256))
        XCTAssertEqual(json["notebook"]?["title"]?.stringValue, "Notas — Física moderna")
        // Each page has its reference text element.
        let refs = json["elements"]?.arrayValue?.filter { $0["data"]?["color"]?.stringValue == "#6B6863FF" } ?? []
        XCTAssertEqual(refs.compactMap { $0["data"]?["markdown"]?.stringValue }, ["Física moderna · p. 1", "Física moderna · p. 2"])
        XCTAssertEqual(refs.first?["data"]?["size"]?.doubleValue, 9)
        // Libreta imports it (an old Libreta: as a new notebook).
        let libreta = try LibretaStore(home: t.root.appendingPathComponent("libreta"))
        let imported = try libreta.importNotebook(data)
        XCTAssertEqual(imported.pageCount, 2)
        // Record: the sheets become «sent», then «changed» after an edit.
        let sent = try LibretaPackage.export(lib, bookId: b.id, scope: .changed, to: out, record: true, channel: .cli)
        XCTAssertEqual(NotesNotebook.sendState(lib, pageId: s1.pageId), .sent)
        XCTAssertEqual(try NotesNotebook.sendCaption(lib, bookId: b.id), "Van al cuaderno «Notas — Física moderna» en Libreta · Todo enviado")
        _ = try lib.notesStore().addElement(.text(TextData(frame: Rect(x: 300, y: 300, w: 100, h: 20), markdown: "más", mode: .plain)), pageId: s2.pageId)
        XCTAssertEqual(NotesNotebook.sendState(lib, pageId: s2.pageId), .changed)
        XCTAssertEqual(try NotesNotebook.unsentCount(lib, bookId: b.id), 1)
        // Stable keys again; copies get the send id.
        let next = try LibretaPackage.export(lib, bookId: b.id, scope: .sheets([s1.pageId]), to: out, record: true, channel: .file)
        XCTAssertEqual(next.sheetItems.map(\.key), [sent.sheetItems[0].key])
        let copy = try LibretaPackage.export(lib, bookId: b.id, scope: .copies([s1.pageId]), to: out, record: true, channel: .file)
        XCTAssertEqual(copy.sheetItems.map(\.key), [sent.sheetItems[0].key + ":" + copy.sendId])
        XCTAssertEqual(try LibretaPackage.sends(lib, bookId: b.id).count, 3)
        // Recording twice is harmless.
        try LibretaPackage.recordSend(lib, bookId: b.id, package: copy, scope: .copies([s1.pageId]), channel: .file)
        XCTAssertEqual(try LibretaPackage.sends(lib, bookId: b.id).count, 3)
        // Nothing to send.
        let empty = try addPDF("vacio.pdf", title: "Vacío")
        XCTAssertThrowsError(try LibretaPackage.export(lib, bookId: empty.id, scope: .changed, to: out, record: false, channel: .cli)) { e in
            XCTAssertEqual((e as? LibretaError)?.message, "No hay hojas con contenido para enviar")
        }
    }

    func testPackagesAreDeterministic() throws {
        func build() throws -> Data {
            let t2 = try TempLibrary(clockStart: 1_800_000_000_000)
            let u = try t2.write("Ana López - Física (2001).pdf", Fixtures.pdf(pages: Fixtures.textPages(3)))
            let b = try XCTUnwrap(try t2.add([u]).first?.book)
            _ = try NotesNotebook.createSheet(t2.library, bookId: b.id, reference: .pdf(page: 2, pageLabels: nil), randomStrokes: 3, seed: 9)
            _ = try NotesNotebook.createSheet(t2.library, bookId: b.id, reference: nil, text: "sin referencia")
            let url = t2.root.appendingPathComponent("p.libreta")
            let p = try LibretaPackage.export(t2.library, bookId: b.id, scope: .all, to: url, record: false, channel: .cli)
            var data = try Data(contentsOf: url)
            // Page ids are random: normalise them to compare the rest.
            var text = String(decoding: data, as: UTF8.self)
            for (i, item) in p.sheetItems.enumerated() { text = text.replacingOccurrences(of: item.sheetId, with: "page\(i)") }
            data = Data(text.utf8)
            return data
        }
        let a = try build(), b = try build()
        XCTAssertEqual(a.count, b.count)
    }

    func testReferenceCorner() {
        let w = 600.0, h = 800.0
        XCTAssertTrue(LibretaPackage.referenceOrigin(pageWidth: w, pageHeight: h, elementBounds: []) == (12, 6))
        let top = Rect(x: 0, y: 0, w: 600, h: 30)
        XCTAssertTrue(LibretaPackage.referenceOrigin(pageWidth: w, pageHeight: h, elementBounds: [top]) == (12, 778))
        let left = Rect(x: 0, y: 0, w: 200, h: 800)
        XCTAssertTrue(LibretaPackage.referenceOrigin(pageWidth: w, pageHeight: h, elementBounds: [left]) == (288, 6))
        XCTAssertTrue(LibretaPackage.referenceOrigin(pageWidth: w, pageHeight: h, elementBounds: [Rect(x: 0, y: 0, w: 600, h: 800)]) == (12, 6))
    }

    func testPagePackage() throws {
        let b = try addPDF(title: "Física")
        let url = t.root.appendingPathComponent("page.libreta")
        let p = try LibretaPackage.export(lib, bookId: b.id, scope: .page(2), to: url, record: true, channel: .openWith)
        XCTAssertEqual(p.kind, "page")
        let json = try JSONValue.parse(try Data(contentsOf: url))
        XCTAssertEqual(json["append"]?["items"]?.arrayValue?.first?["key"]?.stringValue, "page:\(p.sendId)")
        XCTAssertEqual(json["pages"]?.arrayValue?.first?["paper"]?["height"]?.doubleValue, 842 + 18)
        XCTAssertEqual(json["pages"]?.arrayValue?.first?["background"]?["kind"]?.stringValue, "pdf")
        XCTAssertEqual(json["elements"]?.arrayValue?.first?["data"]?["markdown"]?.stringValue, "Física · p. 2")
        let libreta = try LibretaStore(home: t.root.appendingPathComponent("libreta"))
        XCTAssertEqual(try libreta.importNotebook(Data(contentsOf: url)).pageCount, 1)
        XCTAssertEqual(try LibretaPackage.sends(lib, bookId: b.id).first?["kind"]?.stringValue, "page")
    }

    // MARK: Annotated PDF (D43)

    func testPageSpaceMapping() {
        let s0 = AnnotatedPDF.PageSpace(cropBox: [10, 20, 610, 820], rotate: 0)
        XCTAssertTrue(s0.user(0, 0) == (10, 820))
        let s90 = AnnotatedPDF.PageSpace(cropBox: [10, 20, 610, 820], rotate: 90)
        XCTAssertEqual(s90.width, 800); XCTAssertEqual(s90.height, 600)
        XCTAssertTrue(s90.user(5, 7) == (17, 25))
        XCTAssertTrue(AnnotatedPDF.PageSpace(cropBox: [10, 20, 610, 820], rotate: 180).user(5, 7) == (605, 27))
        XCTAssertTrue(AnnotatedPDF.PageSpace(cropBox: [10, 20, 610, 820], rotate: -90).user(5, 7) == (603, 815))
    }

    func testLetterSheetStaysInAnnotatedPDFWithDifferentPageSize() throws {
        let book = try addPDF(title: "Apuntes")
        let ref = SheetReference.pdf(page: 1, pageLabels: nil)
        let sheet = try NotesNotebook.createSheet(lib, bookId: book.id, reference: ref, text: "Anotación", letter: true)
        let stored = try XCTUnwrap(try lib.notesStore().page(sheet.pageId))
        XCTAssertEqual(stored.paper.width, 612)
        XCTAssertEqual(stored.paper.height, 792)
        let url = t.root.appendingPathComponent("carta.pdf")
        let result = try AnnotatedPDF.write(lib, bookId: book.id, to: url, includeSheets: true)
        XCTAssertEqual(result.items, 1)
    }

    func testAnnotatedPDFIncrementalUpdate() throws {
        let b = try addPDF(title: "Física")
        let h = try Annotations.addHighlight(lib, bookId: b.id, page: 1, text: "Pagina 1", color: .yellow, note: "Título (¡ojo!)")
        _ = try Annotations.addHighlight(lib, bookId: b.id, anchor: .pdfRect(page: 2, rect: [50, 50, 100, 30]), text: "")
        _ = try Annotations.addMarkerStrokes(lib, bookId: b.id, page: 2, randomCount: 2, seed: 3)
        let note = try Annotations.addStickyNote(lib, bookId: b.id, page: 3, at: (300, 300), text: "")
        _ = try Annotations.addStickyInk(lib, id: note.id, strokes: [[StrokePoint(x: 10, y: 10), StrokePoint(x: 100, y: 80)]])
        _ = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil), text: "al margen", randomStrokes: 1)
        let original = try Data(contentsOf: lib.location.bookURL(fileName: b.fileName))
        let url = t.root.appendingPathComponent("Física (anotado).pdf")
        let r = try AnnotatedPDF.write(lib, bookId: b.id, to: url, includeSheets: true)
        XCTAssertTrue(r.incremental)
        XCTAssertEqual(r.items, 6)
        let out = try Data(contentsOf: url)
        XCTAssertEqual(out.prefix(original.count), original, "los bytes originales no cambian")
        let index = try PDFObjectIndex.read(data: out)
        XCTAssertTrue(index.verified, "\(index.problems)")
        XCTAssertEqual(index.lastSection, .table)
        XCTAssertNotNil(index.trailer["Prev"])
        XCTAssertEqual(index.trailer["ID"]?.arrayValue?.count, 2)
        let subtypes = { (page: Int) -> [String] in
            index.pages[page].annots.compactMap { a -> String? in
                guard case .ref(let n, _) = a else { return nil }
                return Self.annotSubtype(out, n)
            }
        }
        XCTAssertEqual(subtypes(0), ["Highlight", "FreeText", "Ink"])
        XCTAssertEqual(subtypes(1), ["Ink", "Ink", "Square"])
        XCTAssertEqual(subtypes(2), ["Text", "Stamp"])
        // CoreGraphics reads the annotations.
        let doc = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: out as CFData)!))
        var annots: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(doc.page(at: 1)!.dictionary!, "Annots", &annots))
        XCTAssertEqual(CGPDFArrayGetCount(annots!), 3)
        // Deterministic: the same state gives the same bytes.
        let url2 = t.root.appendingPathComponent("again.pdf")
        try AnnotatedPDF.write(lib, bookId: b.id, to: url2, includeSheets: true)
        XCTAssertEqual(try Data(contentsOf: url2), out)
        // /NM and /Contents.
        let text = String(decoding: out.suffix(from: original.count), as: UTF8.self)
        XCTAssertTrue(text.contains("/NM (\(h.id))"))
        XCTAssertTrue(text.contains("/T (Lecturas)"))
        XCTAssertTrue(text.contains("/Contents (\\(nota manuscrita\\))"))
        // Without --sheets the sheet is left out.
        XCTAssertEqual(try AnnotatedPDF.write(lib, bookId: b.id, to: url2).items, 5)
    }

    /// The /Subtype of object `n` (searched from the end, the newest revision).
    static func annotSubtype(_ data: Data, _ n: Int) -> String? {
        let s = String(decoding: data, as: UTF8.self)
        guard let r = s.range(of: "\n\(n) 0 obj\n", options: .backwards), let end = s.range(of: "endobj", range: r.upperBound..<s.endIndex),
              let sub = s.range(of: "/Subtype /", range: r.upperBound..<end.lowerBound) else { return nil }
        return String(s[sub.upperBound...].prefix { $0.isLetter })
    }

    func testAnnotatedPDFFallbackForBrokenFiles() throws {
        var bytes = Fixtures.pdf(pages: Fixtures.textPages(2))
        bytes.insert(contentsOf: Array("% padding that shifts every offset\n".utf8), at: 9)
        let u = try t.write("roto.pdf", bytes)
        let b = try XCTUnwrap(try t.add([u]).first?.book)
        _ = try Annotations.addHighlight(lib, bookId: b.id, anchor: .pdfRect(page: 1, rect: [10, 10, 50, 50]), text: "")
        _ = try Annotations.addStickyNote(lib, bookId: b.id, page: 2, at: (100, 100), text: "nota")
        let url = t.root.appendingPathComponent("roto (anotado).pdf")
        let r = try AnnotatedPDF.write(lib, bookId: b.id, to: url)
        XCTAssertFalse(r.incremental)
        let doc = try XCTUnwrap(CGPDFDocument(url as CFURL))
        XCTAssertEqual(doc.numberOfPages, 2)
        let empty = try addPDF("sin.pdf", title: "Sin anotaciones")
        XCTAssertThrowsError(try AnnotatedPDF.write(lib, bookId: empty.id, to: url)) { e in
            XCTAssertEqual((e as? LibretaError)?.message, "El libro no tiene anotaciones para exportar")
        }
    }

    // MARK: Notes PDF and .lecturas

    func testNotesPDF() throws {
        let b = try addPDF()
        _ = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil), text: "uno")
        _ = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 2, pageLabels: nil), randomStrokes: 2)
        let url = t.root.appendingPathComponent("notas.pdf")
        let r = try NotesPDF.write(lib, bookId: b.id, to: url)
        XCTAssertEqual(r.items, 2)
        XCTAssertEqual(CGPDFDocument(url as CFURL)?.numberOfPages, 2)
    }

    func testLecturasArchiveCarriesSheets() throws {
        let b = try addPDF(title: "Con hojas")
        let s = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 2, pageLabels: nil), text: "viaja")
        _ = try NotesNotebook.setCalcoOffset(lib, pageId: s.pageId, dx: 20, dy: 0)
        let url = t.root.appendingPathComponent("x.lecturas")
        _ = try LecturasArchive.export(lib, bookId: b.id, to: url)
        let t2 = try TempLibrary()
        let (outcome, imported) = try LecturasArchive.importArchive(t2.library, from: url)
        XCTAssertEqual(outcome, .imported)
        let sheets = try t2.library.sheets(bookId: imported.id)
        XCTAssertEqual(sheets.map(\.pageId), [s.pageId], "ids libres: se conservan")
        XCTAssertEqual(sheets.first?.refLabel, "p. 2")
        XCTAssertEqual(sheets.first?.calcoDX, 20)
        XCTAssertEqual(try NotesNotebook.contentHash(t2.library, pageId: s.pageId), try NotesNotebook.contentHash(lib, pageId: s.pageId))
        XCTAssertEqual(try t2.library.db.queryOne("SELECT text FROM notes_fts WHERE kind = 'sheet'")?.string("text"), "viaja")
        // Merge into a library that has the book: only new sheets are added.
        let s2 = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil), text: "nueva")
        _ = try LecturasArchive.export(lib, bookId: b.id, to: url)
        _ = try LecturasArchive.importArchive(t2.library, from: url, merge: true)
        XCTAssertEqual(try t2.library.sheets(bookId: imported.id).map(\.pageId), [s2.pageId, s.pageId])
        let nb = try XCTUnwrap(NotesNotebook.storedNotebookId(t2.library, bookId: imported.id))
        XCTAssertEqual(try t2.library.notesStore().pages(notebookId: nb).map(\.id), [s2.pageId, s.pageId])
        XCTAssertTrue(try t2.library.check().isEmpty)
    }
}
