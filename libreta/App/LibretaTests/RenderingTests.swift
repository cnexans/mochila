import CoreGraphics
import LibretaCore
import PDFKit
import XCTest

/// Offscreen rendering of pages (what the canvas layers and thumbnails show).
@MainActor
final class RenderingTests: XCTestCase {
    var lib: TempLibrary!

    override func setUp() async throws { lib = try TempLibrary() }
    override func tearDown() async throws { lib = nil }

    func testStrokeLandsWhereItWasDrawn() throws {
        let m = try lib.editor(paper: PaperSpec(template: .blank, color: .white, size: .a4))
        let page = m.pages[0]
        m.addStroke(pageId: page.id, points: Fixtures.line(100, 300, y: 200),
                    style: StrokeStyle(tool: .ballpoint, color: "#000000FF", width: 6))
        let image = try XCTUnwrap(RenderService.renderNow(page: page, elements: m.elements(page.id), store: lib.store, scale: 1))
        XCTAssertEqual(image.width, Int(page.paper.width.rounded(.up)), accuracy: 1)
        let ink = Fixtures.pixel(image, 200, 200)
        XCTAssertLessThan(Int(ink.r), 80, "ink at the stroke (y down, like the page)")
        let paper = Fixtures.pixel(image, 200, 400)
        XCTAssertGreaterThan(Int(paper.r), 240, "white paper elsewhere")
        let mirrored = Fixtures.pixel(image, 200, image.height - 200)
        XCTAssertGreaterThan(Int(mirrored.r), 240, "not flipped")
    }

    func testExcludedElementsAreLeftOut() throws {
        let m = try lib.editor(paper: PaperSpec(template: .blank, color: .white, size: .a4))
        let page = m.pages[0]
        let e = try XCTUnwrap(m.addStroke(pageId: page.id, points: Fixtures.line(100, 300, y: 200),
                                          style: StrokeStyle(tool: .ballpoint, color: "#000000FF", width: 6)))
        let image = try XCTUnwrap(RenderService.renderNow(page: page, elements: m.elements(page.id), store: lib.store, scale: 1,
                                                          excluded: [e.id]))
        XCTAssertGreaterThan(Int(Fixtures.pixel(image, 200, 200).r), 240)
    }

    func testRectRenderAtHighZoom() throws {
        let m = try lib.editor(paper: PaperSpec(template: .blank, color: .white, size: .a4))
        let page = m.pages[0]
        m.addStroke(pageId: page.id, points: Fixtures.line(100, 300, y: 200),
                    style: StrokeStyle(tool: .ballpoint, color: "#000000FF", width: 6))
        let tile = try XCTUnwrap(RenderService.renderNow(page: page, elements: m.elements(page.id), store: lib.store, scale: 8,
                                                         rect: Rect(x: 150, y: 150, w: 100, h: 100)))
        XCTAssertEqual(tile.width, 800, accuracy: 2)
        XCTAssertLessThan(Int(Fixtures.pixel(tile, 400, 400).r), 80, "page (200, 200) is the tile's center")
    }

    func testServiceCompletesEveryRequestAndSupersedes() throws {
        let m = try lib.editor()
        let page = m.pages[0]
        let done = expectation(description: "both completions")
        done.expectedFulfillmentCount = 2
        var results: [CGImage?] = []
        for _ in 0..<2 {
            lib.render.render(RenderService.PageRequest(page: page, elements: [], scale: 1), key: "same") { image in
                results.append(image)
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 10)
        XCTAssertNotNil(results.last ?? nil, "the newest request renders")
    }

    func testHighlighterStaysUnderTheInkColor() throws {
        let m = try lib.editor(paper: PaperSpec(template: .blank, color: .white, size: .a4))
        let page = m.pages[0]
        m.addStroke(pageId: page.id, points: Fixtures.line(100, 300, y: 200),
                    style: StrokeStyle(tool: .highlighter, color: InkGeometry.storedColor(RGBAColor(hex: "#F4C842")!, for: .highlighter), width: 14))
        let image = try XCTUnwrap(RenderService.renderNow(page: page, elements: m.elements(page.id), store: lib.store, scale: 1))
        let p = Fixtures.pixel(image, 200, 200)
        XCTAssertGreaterThan(Int(p.r), 200)
        XCTAssertLessThan(Int(p.b), 200, "yellow, translucent over white")
    }

    func testThumbnailAndCoverRender() throws {
        let m = try lib.editor()
        let got = expectation(description: "thumbnail")
        lib.render.renderThumbnail(pageId: m.pages[0].id, width: 100, scale: 2, key: "t") { image in
            XCTAssertEqual(image?.width ?? 0, 200, accuracy: 2)
            got.fulfill()
        }
        let cover = expectation(description: "cover")
        lib.render.renderCover(m.notebook, firstPage: m.pages.first, width: 140, scale: 2, key: "c") { image in
            XCTAssertNotNil(image)
            cover.fulfill()
        }
        wait(for: [got, cover], timeout: 10)
    }

    func testHandwritingRasterIsBlackOnWhite() throws {
        let m = try lib.editor()
        let page = m.pages[0]
        m.addStroke(pageId: page.id, points: Fixtures.line(100, 300, y: 200),
                    style: StrokeStyle(tool: .ballpoint, color: "#2B59C3FF", width: 3))
        let image = try XCTUnwrap(HandwritingRecognizer.rasterize(m.elements(page.id)))
        XCTAssertEqual(Double(image.width), (200 + 24 + 3) * HandwritingRecognizer.scale, accuracy: 24, "ink bounds + 12 pt margins, at 3×")
        XCTAssertEqual(HandwritingLayout.fontSize(xHeight: 9), 17, "x-height 9 pt ≈ 17 pt text")
    }

    /// Finding: text boxes with inline math exported U+FFFC placeholder characters into the PDF's text layer.
    func testExportedPDFTextHasNoObjectReplacementCharacters() throws {
        let m = try lib.editor()
        let page = m.pages[0]
        m.beginNewText(pageId: page.id, at: Point(60, 80))
        m.commitText("Área $x^2$ total")
        let doc = try XCTUnwrap(PDFDocument(data: try m.exportPDF()))
        let text = try XCTUnwrap(doc.page(at: 0)?.string)
        XCTAssertFalse(text.contains("\u{FFFC}"), "placeholder characters in «\(text)»")
        XCTAssertTrue(text.contains("Área"), text)
        XCTAssertTrue(text.contains("total"), text)
    }

    /// Finding: a formula with a TeX error showed its message only while typing; after committing nothing said why
    /// the box showed raw TeX.
    func testTeXErrorIsReportedAfterCommitAndOnTheSelection() throws {
        let m = try lib.editor()
        let page = m.pages[0]
        m.beginNewText(pageId: page.id, at: Point(60, 80))
        m.commitText("Mal: $\\frac{1}$")
        let message = try XCTUnwrap(m.message?.text)
        XCTAssertTrue(message.hasPrefix("Error en la fórmula $\\frac{1}$"), message)
        let box = try XCTUnwrap(m.elements(page.id).first)
        m.setSelection(pageId: page.id, ids: [box.id])
        XCTAssertEqual(m.selectionMathError, message)
        m.message = nil
        m.beginNewText(pageId: page.id, at: Point(60, 200))
        m.commitText("Bien: $x^2$")
        XCTAssertNil(m.message, "no notice when the formula typesets")
        let good = try XCTUnwrap(m.elements(page.id).first { $0.id != box.id })
        m.setSelection(pageId: page.id, ids: [good.id])
        XCTAssertNil(m.selectionMathError)
    }
}

private func XCTAssertEqual(_ a: Int, _ b: Int, accuracy: Int, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(a - b), accuracy, "\(a) vs \(b) \(message)", file: file, line: line)
}
