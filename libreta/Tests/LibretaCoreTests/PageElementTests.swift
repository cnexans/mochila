import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Pages and elements.
final class PageElementTests: LibretaTestCase {
    func test_addPagesAtPositions() throws {
        let n = try makeNotebook()
        let p1 = try firstPage(n)
        let p3 = try store.addPage(notebookId: n.id)
        let p2 = try store.addPage(notebookId: n.id, at: .after(p1.id))
        let p0 = try store.addPage(notebookId: n.id, at: .start)
        let p25 = try store.addPage(notebookId: n.id, at: .before(p3.id))
        XCTAssertEqual(try store.pages(notebookId: n.id).map(\.id), [p0.id, p1.id, p2.id, p25.id, p3.id])
        XCTAssertEqual(try store.pageNumber(p2.id), 3)
        XCTAssertEqual(try store.page(notebookId: n.id, number: 5)?.id, p3.id)
        XCTAssertNil(try store.page(notebookId: n.id, number: 6))
        let other = try makeNotebook("otra")
        XCTAssertThrowsError(try store.addPage(notebookId: other.id, at: .after(p1.id)))
    }

    func test_deleteRestoreMoveDuplicatePages() throws {
        let n = try makeNotebook()
        let p1 = try firstPage(n)
        let p2 = try store.addPage(notebookId: n.id)
        let p3 = try store.addPage(notebookId: n.id)
        try store.addElement(try stroke(), pageId: p2.id)
        XCTAssertThrowsError(try store.deletePages([p1.id, p2.id, p3.id])) { XCTAssertEqual(($0 as? LibretaError)?.message, "Una libreta necesita al menos una página") }
        try store.deletePages([p2.id])
        XCTAssertEqual(try store.pages(notebookId: n.id).map(\.id), [p1.id, p3.id])
        XCTAssertEqual(try store.trash().pages.map(\.id), [p2.id])
        XCTAssertNil(try store.pageNumber(p2.id))
        try store.restorePages([p2.id])
        XCTAssertEqual(try store.pages(notebookId: n.id).map(\.id), [p1.id, p2.id, p3.id], "restored in place")
        try store.movePages([p3.id, p1.id], to: .after(p2.id))
        XCTAssertEqual(try store.pages(notebookId: n.id).map(\.id), [p2.id, p1.id, p3.id], "moved keeping relative order")
        XCTAssertThrowsError(try store.movePages([p1.id], to: .after(p1.id)))
        let dup = try store.duplicatePage(p2.id)
        XCTAssertEqual(try store.pages(notebookId: n.id).map(\.id), [p2.id, dup.id, p1.id, p3.id])
        XCTAssertEqual(try store.elementCount(pageId: dup.id), 1)
        // Purging old trashed pages.
        try store.deletePages([p3.id])
        clock.advance(days: 31)
        XCTAssertEqual(try store.runMaintenance().purgedPages, 1)
        XCTAssertNil(try store.page(p3.id))
        try assertIntegrity()
    }

    func test_changePaper_keepsContentAndPdfSize() throws {
        let n = try makeNotebook()
        let p1 = try firstPage(n)
        let p2 = try store.addPage(notebookId: n.id)
        let e = try store.addElement(try stroke(), pageId: p1.id)
        try store.setPaper(PaperChange(template: .grid5, color: .black), pageIds: [p1.id])
        XCTAssertEqual(try store.requirePage(p1.id).paper.template, .grid5)
        XCTAssertEqual(try store.requirePage(p2.id).paper.template, .ruledMedium)
        XCTAssertEqual(try store.requireElement(e.id), e, "content never moves")
        let pdf = try store.storeAsset(data: TestImages.pdf(), mime: "application/pdf", pageCount: 1)
        let pdfPage = try store.insertPages(notebookId: n.id, at: .end,
                                            specs: [(PaperSpec(template: .blank, color: .white, width: 300, height: 400),
                                                     .pdf(assetId: pdf.id, pageIndex: 0))])[0]
        try store.setPaperForAllPages(PaperChange(template: .dots, size: .letter, orientation: .landscape), notebookId: n.id)
        let pages = try store.pages(notebookId: n.id)
        XCTAssertEqual(pages.map(\.paper.template), [.dots, .dots, .dots])
        XCTAssertEqual(pages[0].paper.width, 792)
        let pp = try store.requirePage(pdfPage.id).paper
        XCTAssertEqual([pp.width, pp.height], [300, 400], "PDF pages keep their size")
        XCTAssertEqual(pp.size, .custom)
        try store.setBookmarked(p2.id, true)
        XCTAssertTrue(try store.requirePage(p2.id).bookmarked)
    }

    func test_elements_addOrderBoundsAndCulling() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let els = try store.addElements([try stroke(10, 10, 100, 10, width: 2), text("hola", at: 300, 300)], pageId: p.id)
        XCTAssertLessThan(els[0].zKey, els[1].zKey)
        XCTAssertEqual(els[0].bounds, Rect(x: 7, y: 7, w: 96, h: 6), "points bounds grown by 1.5 × width")
        XCTAssertEqual(els[1].bounds, Rect(x: 300, y: 300, w: 200, h: 60))
        let top = try store.addElement(try stroke(), pageId: p.id)
        XCTAssertEqual(try store.elements(pageId: p.id).last?.id, top.id)
        XCTAssertEqual(try store.elements(pageId: p.id, intersecting: Rect(x: 250, y: 250, w: 100, h: 100)).map(\.id), [els[1].id])
        try store.bringToFront([els[0].id])
        XCTAssertEqual(try store.elements(pageId: p.id).last?.id, els[0].id)
        // Rotated image bounds.
        let asset = try store.importImage(data: TestImages.make(width: 10, height: 10))
        let img = try store.addElement(.image(ImageData(frame: Rect(x: 0, y: 0, w: 100, h: 100), rotation: 45, assetId: asset.id)), pageId: p.id)
        XCTAssertEqual(img.bounds.w, 100 * 2.0.squareRoot(), accuracy: 1e-9)
    }

    func test_elements_validation() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        XCTAssertThrowsError(try store.addElement(.stroke(StrokeStyle(tool: .pencil, color: "#000000FF", width: 1), blob: Data([1, 2, 3])), pageId: p.id))
        XCTAssertThrowsError(try store.addElement(.stroke(StrokeStyle(tool: .pencil, color: "#000000FF", width: 1), blob: try StrokeBlob.encode([])), pageId: p.id))
        XCTAssertThrowsError(try store.addElement(.stroke(StrokeStyle(tool: .pencil, color: "rojo", width: 1), blob: try StrokeBlob.encode([StrokePoint(x: 1, y: 1)])), pageId: p.id))
        XCTAssertThrowsError(try store.addElement(.image(ImageData(frame: .zero, assetId: String(repeating: "b", count: 64))), pageId: p.id)) {
            XCTAssertTrue(($0 as? LibretaError)?.message.contains("no está en la biblioteca") ?? false)
        }
        XCTAssertThrowsError(try store.addElement(try stroke(width: 0), pageId: p.id))
        XCTAssertThrowsError(try store.addElement(try stroke(), pageId: "nope")) { XCTAssertEqual(($0 as? LibretaError)?.code, .notFound) }
        let p2 = try store.addPage(notebookId: n.id)
        try store.deletePages([p2.id])
        XCTAssertThrowsError(try store.addElement(try stroke(), pageId: p2.id))
    }

    func test_updateAndReplaceElements() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let p2 = try store.addPage(notebookId: n.id)
        let a = try store.addElement(try stroke(), pageId: p.id)
        let b = try store.addElement(text("sobre"), pageId: p.id)
        var moved = a
        moved.content = try stroke(200, 200, 300, 300, color: "#FF0000FF")
        moved.pageId = p2.id
        let updated = try store.updateElements([moved])[0]
        XCTAssertEqual(updated.pageId, p2.id)
        XCTAssertEqual(updated.bounds.minX, 200 - 2.1, accuracy: 1e-9)
        XCTAssertEqual(try store.elementCount(pageId: p.id), 1)
        // Precise eraser: pieces take the place of the erased stroke in the z order.
        let c = try store.addElement(try stroke(), pageId: p.id)
        let pieces = try store.replaceElements([c.id], with: [try stroke(0, 0, 5, 5), try stroke(6, 6, 9, 9)], pageId: p.id)
        let order = try store.elements(pageId: p.id).map(\.id)
        XCTAssertEqual(order, [b.id] + pieces.map(\.id))
        try store.removeElements(pieces.map(\.id) + ["missing"])
        XCTAssertEqual(try store.elements(pageId: p.id).map(\.id), [b.id])
    }

    func test_textSearchIndexFollowsElements() throws {
        let n = try makeNotebook("Cuaderno")
        let p = try firstPage(n)
        let t = try store.addElement(text("La **segunda** ley de $F = ma$"), pageId: p.id)
        XCTAssertEqual(try store.search("segunda").first?.elementId, t.id)
        XCTAssertEqual(try store.search("segunda").first?.pageNumber, 1)
        XCTAssertEqual(try store.search("segunda").first?.snippet, "La «segunda» ley de F = ma")
        XCTAssertTrue(try store.search("**").isEmpty)
        var edited = t
        edited.content = .text(TextData(frame: Rect(x: 0, y: 0, w: 10, h: 10), markdown: "tercera"))
        try store.updateElements([edited])
        XCTAssertTrue(try store.search("segunda").isEmpty)
        XCTAssertEqual(try store.search("TERCERA").count, 1)
        try store.deletePages([try store.addPage(notebookId: n.id).id])
        try store.removeElements([t.id])
        XCTAssertTrue(try store.search("tercera").isEmpty)
        // Diacritics and prefixes.
        try store.addElement(text("Energía cinética"), pageId: p.id)
        XCTAssertEqual(try store.search("energia cine").count, 1)
        // Trashed pages are not searchable.
        let p2 = try store.addPage(notebookId: n.id)
        try store.setPageText(p2.id, text: "Teorema de Bayes")
        XCTAssertEqual(try store.search("bayes").first?.kind, .pdf)
        try store.deletePages([p2.id])
        XCTAssertTrue(try store.search("bayes").isEmpty)
        try store.rebuildSearchIndex()
        XCTAssertEqual(try store.search("cinetica").count, 1)
        XCTAssertEqual(try store.search("cuaderno").first?.kind, .notebook)
        try assertIntegrity()
    }
}
