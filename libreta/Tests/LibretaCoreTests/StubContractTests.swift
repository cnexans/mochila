import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Contracts of the APIs owned by the Ink / Render / Paper / Covers / Math / PDF parts of the core that the storage
/// half relies on. They hold for the placeholder implementations and must keep holding for the real ones (the owning
/// parts add their own, much stricter tests).
final class StubContractTests: LibretaTestCase {
    func test_ink_contracts() throws {
        XCTAssertEqual(InkGeometry.seed(forElementId: "abcdefghijkmnpqr"), InkGeometry.seed(forElementId: "abcdefghijkmnpqr"))
        XCTAssertNotEqual(InkGeometry.seed(forElementId: "abcdefghijkmnpqr"), InkGeometry.seed(forElementId: "abcdefghijkmnpqs"))
        for tool in InkTool.allCases {
            XCTAssertFalse(InkGeometry.widthPresets(for: tool).isEmpty, tool.rawValue)
            _ = InkGeometry.profile(for: tool)
        }
        let style = StrokeStyle(tool: .ballpoint, color: "#1C1C1EFF", width: 2)
        let pts = [StrokePoint(x: 10, y: 10, pressure: 0.5), StrokePoint(x: 100, y: 40, pressure: 0.5, time: 16)]
        let outline = InkGeometry.outline(points: pts, style: style)
        XCTAssertFalse(outline.paths.isEmpty)
        XCTAssertTrue(outline.bounds.outsetBy(0.01).intersects(Rect(x: 10, y: 10, w: 0, h: 0)))
        XCTAssertEqual(InkGeometry.outline(points: [], style: style).paths, [])
        XCTAssertEqual(InkGeometry.outline(points: [pts[0]], style: StrokeStyle(tool: .highlighter, color: "#FFE15A59", width: 14)).layer, .highlighter)
        let e = try store.addElement(.stroke(style, points: pts), pageId: try firstPage(try makeNotebook()).id)
        XCTAssertNotNil(try InkGeometry.outline(of: e))
        XCTAssertTrue(try InkGeometry.hitTest(e, point: Point(x: 10, y: 10), tolerance: 2))
        XCTAssertFalse(try InkGeometry.hitTest(e, point: Point(x: 500, y: 500), tolerance: 2))
        let alpha = InkGeometry.grainAlpha(x: 3, y: 4, texture: GrainTexture(seed: 7, scale: 1.5, strength: 0.6))
        XCTAssertTrue((0...1).contains(alpha))

        var stabilizer = InkStabilizer(tool: .fountain)
        for p in pts { _ = stabilizer.add(p) }
        XCTAssertFalse(stabilizer.finish().isEmpty)
        XCTAssertFalse(InkSmoothing.smooth(pts, tool: .pencil).isEmpty)
        let straight = InkSmoothing.straightLine(pts)
        XCTAssertEqual(straight.first?.point, pts.first?.point)
        XCTAssertEqual(straight.last?.point, pts.last?.point)

        XCTAssertEqual(try Eraser.erase(path: [Point(x: 500, y: 500)], radius: 5, mode: .stroke, elements: [e]).removedIds, [])
        XCTAssertEqual(try Eraser.erase(path: [Point(x: 10, y: 10)], radius: 5, mode: .stroke, elements: [e]).removedIds, [e.id])
        XCTAssertFalse(EraserSize.allCases.isEmpty)
        XCTAssertEqual(try Lasso.select(polygon: [Point(x: 0, y: 0), Point(x: 200, y: 0), Point(x: 200, y: 200), Point(x: 0, y: 200)],
                                        elements: [e]), [e.id])
        XCTAssertEqual(try Lasso.select(polygon: [Point(x: 300, y: 300), Point(x: 400, y: 300), Point(x: 400, y: 400)], elements: [e]), [])
        XCTAssertNotNil(Lasso.selectionBounds([e]))
        XCTAssertNil(Lasso.selectionBounds([]))
        XCTAssertEqual(try Lasso.duplicate([e], dx: 0, dy: 0).count, 1)
        XCTAssertEqual(Lasso.recolor([e], color: "#FF0000FF").count, 1)
        XCTAssertEqual(Lasso.rewidth([e], width: 3).count, 1)
        XCTAssertEqual(try Lasso.transform([e], by: .identity).count, 1)
        _ = Lasso.pasteboardData([e])
        XCTAssertEqual(Lasso.pasteboardType, "dev.libreta.elements")
        XCTAssertEqual(ShapeThresholds.default.holdMs, 500)
        _ = ShapeFitter.fit(pts)
    }

    func test_render_paper_cover_contracts() throws {
        for c in PaperColor.allCases { _ = PaperPalette.colors(for: c) }
        let paper = PaperSpec.default
        XCTAssertEqual(PaperGeometry.layout(for: paper).size, Size(width: paper.width, height: paper.height))
        _ = PaperGeometry.items(for: paper)
        let n = try makeNotebook()
        let p = try firstPage(n)
        try store.addElement(text("hola"), pageId: p.id)
        let list = try PageRenderer.displayList(store: store, pageId: p.id)
        XCTAssertEqual(list.size, Size(width: p.paper.width, height: p.paper.height))
        XCTAssertEqual(try PageRenderer.displayList(page: p, elements: []).size, list.size)
        let size = CoverRenderer.coverSize(for: paper, width: 200)
        XCTAssertEqual(size.width, 200)
        XCTAssertGreaterThan(size.height, 0)
        XCTAssertEqual(CoverRenderer.displayList(cover: .default, title: "Física", size: size).size, size)
        for d in CoverDesign.allCases { _ = CoverRenderer.variants(for: d) }
    }

    func test_math_pdf_contracts() throws {
        _ = MathTypesetter.spans(in: "a $x$ b")
        let t = TextData(frame: Rect(x: 0, y: 0, w: 10, h: 10), markdown: "sin math")
        if let typesetter = try? MathTypesetter() { XCTAssertEqual(typesetter.refresh(t).markdown, t.markdown) }
        let pdf = TestImages.pdf(pages: 2)
        XCTAssertEqual(try PDFImporter.inspect(pdf).pageCount, 2)
        XCTAssertThrowsError(try PDFImporter.inspect(Data("x".utf8))) { XCTAssertEqual(($0 as? LibretaError)?.code, .invalid) }
        let texts = try PDFTextExtractor.pageTexts(data: pdf)
        XCTAssertTrue(texts.isEmpty || texts.count == 2)
        _ = try? store.importPDF(pdf, fileName: "a.pdf")
        _ = try? PDFExporter.export(store: store, notebookId: try makeNotebook().id)
        XCTAssertEqual(PageImageFormat.allCases, [.png, .jpeg])
        try assertIntegrity()
    }
}
