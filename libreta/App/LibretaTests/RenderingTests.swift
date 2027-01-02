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

    /// CA9 text (round 3): an imported PDF exported again keeps its selectable text — accents, ‰, dashes, curly
    /// quotes. The euro of a non-embedded Helvetica (WinAnsi) is the one known loss: CoreGraphics re-embeds the
    /// font with MacRomanEncoding and puts € at 0xDB, which the PDF standard's MacRoman (and pdftotext) reads as ¤
    /// (docs/SPEC.md "Implementation decisions", Apple apps round 3). The glyph still draws as €.
    func testExportedPDFBackgroundKeepsItsText() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../conformance/pdf/files/latin.pdf").standardizedFileURL
        let imported = try lib.store.importPDF(Data(contentsOf: source), fileName: "latin.pdf")
        let m = try EditorModel(store: lib.store, notebookId: imported.notebook.id, tools: ToolState(defaults: nil),
                                render: lib.render, sessionId: "tests")
        m.addStroke(pageId: m.pages[0].id, points: Fixtures.line(100, 300, y: 400), style: Fixtures.style)
        let doc = try XCTUnwrap(PDFDocument(data: try m.exportPDF()))
        let text = try XCTUnwrap(doc.page(at: 0)?.string)
        for piece in ["Apuntes de Física", "Mecánica clásica", "Señal: 5", "3‰ — “citas”", "Línea con apóstrofo"] {
            XCTAssertTrue(text.contains(piece), "«\(piece)» in «\(text)»")
        }
        XCTAssertTrue(text.contains("5 € y") || text.contains("5 ¤ y"), "the euro (or CoreGraphics' ¤) in «\(text)»")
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
        // Round 3: a failure is a warning (exclamation icon), never a confirmation's checkmark.
        XCTAssertEqual(m.message?.kind, .warning)
        XCTAssertNotEqual(UserMessage.Kind.warning.symbol, UserMessage.Kind.notice.symbol)
        XCTAssertTrue(UserMessage.Kind.warning.autoDismisses, "non-blocking")
        let box = try XCTUnwrap(m.elements(page.id).first)
        m.setSelection(pageId: page.id, ids: [box.id])
        XCTAssertEqual(m.selectionTextNotice, message)
        m.message = nil
        m.beginNewText(pageId: page.id, at: Point(60, 200))
        m.commitText("Bien: $x^2$")
        XCTAssertNil(m.message, "no notice when the formula typesets")
        let good = try XCTUnwrap(m.elements(page.id).first { $0.id != box.id })
        m.setSelection(pageId: page.id, ids: [good.id])
        XCTAssertNil(m.selectionTextNotice)
    }

    // MARK: Paper swatches (round 3)

    /// Mean difference from the paper color, 0…1 (how much of the template's lines and dots shows).
    private func inkMean(_ image: CGImage, paper: RGBAColor) -> Double {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var total = 0
        for i in 0..<(image.width * (image.height - 1)) {
            total += abs(Int(px[i * 4]) - Int(paper.r)) + abs(Int(px[i * 4 + 1]) - Int(paper.g)) + abs(Int(px[i * 4 + 2]) - Int(paper.b))
        }
        return Double(total) / Double(image.width * (image.height - 1) * 3 * 255)
    }

    /// Share of pixels that differ from the paper color (the template's visible lines and dots); the last row (a
    /// partial pixel at the page's bottom edge) is left out.
    private func inkShare(_ image: CGImage, paper: RGBAColor) -> Double {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var marked = 0
        for i in 0..<(image.width * (image.height - 1)) {
            let d = abs(Int(px[i * 4]) - Int(paper.r)) + abs(Int(px[i * 4 + 1]) - Int(paper.g)) + abs(Int(px[i * 4 + 2]) - Int(paper.b))
            if d > 24 { marked += 1 }
        }
        return Double(marked) / Double(image.width * (image.height - 1))
    }

    /// Finding: at picker size (56 pt) the real 0.25–0.5 pt rules and 0.35 pt dots fell under a pixel, so «Lisa»,
    /// «Cuadros 5», «Punteada» and «Isométrica» looked identical. Each template must now be visibly marked and
    /// different from the others.
    func testTemplateSwatchesAreLegibleAndDistinct() throws {
        var shares: [PaperTemplate: Double] = [:]
        var means: [PaperTemplate: Double] = [:]
        var images: [PaperTemplate: CGImage] = [:]
        for t in PaperTemplate.allCases {
            let paper = PaperSpec(template: t, color: .organic, size: .a4)
            let image = try XCTUnwrap(RenderService.paperPreview(paper, width: 56, scale: 2))
            XCTAssertEqual(image.width, 112, accuracy: 1)
            XCTAssertEqual(image.height, Int((56 * paper.height / paper.width * 2).rounded()), accuracy: 2, "the page's proportions")
            images[t] = image
            shares[t] = inkShare(image, paper: PaperPalette.colors(for: .organic).paper)
            means[t] = inkMean(image, paper: PaperPalette.colors(for: .organic).paper)
        }
        XCTAssertLessThan(shares[.blank]!, 0.001, "«Lisa» stays blank")
        for t in PaperTemplate.allCases where t != .blank {
            XCTAssertGreaterThan(shares[t]!, 0.01, "\(t.rawValue) shows its lines or dots (\(shares[t]!))")
        }
        // Distinct from each other: the ruled spacings, grids and dot lattices all mark the swatch differently.
        let pairs: [(PaperTemplate, PaperTemplate)] = [(.grid5, .dots), (.dots, .isometric), (.grid5, .grid10),
                                                       (.ruledNarrow, .ruledMedium), (.ruledMedium, .ruledWide),
                                                       (.columns2, .ruledMedium), (.staff, .guitarTab), (.flashcards, .cornell)]
        for (a, b) in pairs {
            XCTAssertNotEqual(images[a]!.dataProvider?.data as Data?, images[b]!.dataProvider?.data as Data?, "\(a.rawValue) vs \(b.rawValue)")
            XCTAssertGreaterThan(abs(means[a]! - means[b]!), 0.002, "\(a.rawValue) \(means[a]!) vs \(b.rawValue) \(means[b]!)")
        }
        // The large preview (190 pt) shows the whole page, its lines at least a pixel wide.
        let big = try XCTUnwrap(RenderService.paperPreview(PaperSpec(template: .ruledMedium, color: .white, size: .a4), width: 190, scale: 2))
        XCTAssertGreaterThan(inkShare(big, paper: PaperPalette.colors(for: .white).paper), 0.02)
    }

    // MARK: Markdown (round 3)

    private func fontTraits(_ built: CoreTextBoxDrawer.Built, of word: String) throws -> (bold: Bool, size: CGFloat) {
        let range = (built.text.string as NSString).range(of: word)
        XCTAssertNotEqual(range.location, NSNotFound, "«\(word)» in «\(built.text.string)»")
        let font = built.text.attribute(NSAttributedString.Key(kCTFontAttributeName as String), at: range.location, effectiveRange: nil) as! CTFont
        return (CTFontGetSymbolicTraits(font).contains(.traitBold), CTFontGetSize(font))
    }

    /// Finding: `**` inside a heading toggled the heading's bold off («mundo» came out regular).
    func testBoldInsideAHeadingStaysBold() throws {
        let data = TextData(frame: Rect(x: 0, y: 0, w: 400, h: 40), markdown: "# Hola **mundo** fin\nUno **dos** tres *cuatro*")
        let built = CoreTextBoxDrawer.markdown(data)
        XCTAssertTrue(try fontTraits(built, of: "Hola").bold)
        XCTAssertTrue(try fontTraits(built, of: "mundo").bold, "strong inside a heading is still bold")
        XCTAssertTrue(try fontTraits(built, of: "fin").bold, "the heading stays bold after the strong run")
        XCTAssertFalse(try fontTraits(built, of: "Uno").bold)
        XCTAssertTrue(try fontTraits(built, of: "dos").bold)
        XCTAssertFalse(try fontTraits(built, of: "tres").bold)
        XCTAssertEqual(try fontTraits(built, of: "mundo").size, try fontTraits(built, of: "Hola").size)
    }

    /// Finding: a formula in a heading was drawn at the body size (the cache is typeset at the box's size).
    func testFormulaInAHeadingFollowsTheHeadingSize() throws {
        var data = TextData(frame: Rect(x: 0, y: 0, w: 400, h: 40), markdown: "# Hola $x^2$\nCuerpo $x^2$")
        data = MathTypesetter.refreshIfNeeded(data)
        let cached = try XCTUnwrap(data.math.first, "x^2 typesets")
        let built = CoreTextBoxDrawer.markdown(data)
        XCTAssertEqual(built.math.count, 2)
        XCTAssertEqual(built.math[0].width, cached.width * 1.6, accuracy: 0.05, "heading 1 is 1.6 × the box size")
        XCTAssertEqual(built.math[1].width, cached.width, accuracy: 0.01, "body formulas keep the cached size")
    }

    /// Finding: `~~strike~~` was drawn as an underline. Now a line crosses the letters at half the x-height.
    func testStrikeIsALineThroughTheText() throws {
        let data = TextData(frame: Rect(x: 0, y: 0, w: 400, h: 40), markdown: "~~tachado~~ normal", size: 20)
        let built = CoreTextBoxDrawer.markdown(data)
        let range = (built.text.string as NSString).range(of: "tachado")
        XCTAssertNil(built.text.attribute(NSAttributedString.Key(kCTUnderlineStyleAttributeName as String), at: range.location, effectiveRange: nil),
                     "never an underline")
        let line = CTLineCreateWithAttributedString(built.text)
        let segments = CoreTextBoxDrawer.strikeSegments(line, origin: .zero)
        XCTAssertEqual(segments.count, 1, "only «tachado» is struck")
        let font = built.text.attribute(NSAttributedString.Key(kCTFontAttributeName as String), at: range.location, effectiveRange: nil) as! CTFont
        let seg = try XCTUnwrap(segments.first)
        XCTAssertEqual(seg.y, CTFontGetXHeight(font) / 2, accuracy: 0.01, "half the x-height above the baseline")
        XCTAssertEqual(seg.x0, 0, accuracy: 0.5)
        let normal = CTLineGetOffsetForStringIndex(line, (built.text.string as NSString).range(of: "normal").location, nil)
        XCTAssertLessThan(seg.x1, normal, "the line ends before «normal»")
        XCTAssertGreaterThan(seg.x1, normal * 0.6)

        // Drawn: the row through the middle of the lowercase letters is ink almost all along «tachado».
        let m = try lib.editor(paper: PaperSpec(template: .blank, color: .white, size: .a4))
        let page = m.pages[0]
        m.beginNewText(pageId: page.id, at: Point(60, 80))
        m.commitText("~~tachado~~")
        guard case .text(let box) = try XCTUnwrap(m.elements(page.id).first).content else { return XCTFail("no text box") }
        XCTAssertEqual(box.size, 14)
        let scale = 4.0
        let image = try XCTUnwrap(RenderService.renderNow(page: page, elements: m.elements(page.id), store: lib.store, scale: scale))
        let baseline = box.frame.y + CoreTextBoxDrawer.firstBaselineOffset(box)
        let strikeY = Int(((baseline - Double(seg.y) * 14 / 20) * scale).rounded())
        let x0 = Int((box.frame.x + 1) * scale), x1 = Int((box.frame.x + Double(seg.x1) * 14 / 20 - 1) * scale)
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        func inked(_ y: Int) -> Double {
            let dark = (x0..<x1).filter { px[(y * image.width + $0) * 4] < 128 }.count
            return Double(dark) / Double(x1 - x0)
        }
        let best = (strikeY - 2...strikeY + 2).map(inked).max() ?? 0
        XCTAssertGreaterThan(best, 0.9, "a continuous line through the word")
        let under = Int((baseline + 2) * scale)
        XCTAssertLessThan(inked(under), 0.5, "nothing under the baseline (it is not an underline)")
    }

    // MARK: Markdown blocks (round 4)

    /// Lays out `built` at `width` and returns each line with its origin (text space, y up).
    private func layout(_ built: CoreTextBoxDrawer.Built, width: Double) -> [(line: CTLine, origin: CGPoint)] {
        let framesetter = CTFramesetterCreateWithAttributedString(built.text)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 2000), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        return Array(zip(lines, origins))
    }

    /// x (from the box's left) where `needle` starts in the laid-out text.
    private func x(of needle: String, in built: CoreTextBoxDrawer.Built, width: Double = 400) throws -> CGFloat {
        let r = (built.text.string as NSString).range(of: needle)
        XCTAssertNotEqual(r.location, NSNotFound, "«\(needle)» in «\(built.text.string)»")
        for (line, origin) in layout(built, width: width) {
            let lr = CTLineGetStringRange(line)
            if r.location >= lr.location, r.location < lr.location + lr.length {
                return origin.x + CTLineGetOffsetForStringIndex(line, r.location, nil)
            }
        }
        throw XCTSkip("«\(needle)» not laid out")
    }

    private func xEnd(of needle: String, in built: CoreTextBoxDrawer.Built, width: Double = 400) throws -> CGFloat {
        let r = (built.text.string as NSString).range(of: needle)
        for (line, origin) in layout(built, width: width) {
            let lr = CTLineGetStringRange(line)
            if r.location >= lr.location, r.location < lr.location + lr.length {
                return origin.x + CTLineGetOffsetForStringIndex(line, NSMaxRange(r), nil)
            }
        }
        throw XCTSkip("«\(needle)» not laid out")
    }

    /// Finding (round 4): table cells were glued together («ab» / «12»): one tab stop at 0 and no default interval
    /// gave every tab after the first no width. Columns now sit on tab stops as wide as their widest cell.
    func testTableColumnsLineUpWithAGap() throws {
        let data = TextData(frame: Rect(x: 0, y: 0, w: 400, h: 40),
                            markdown: "| Nombre | Edad |\n|---|--:|\n| Ana | 30 |\n| Bartolomé | 4 |", size: 14)
        let built = CoreTextBoxDrawer.markdown(data)
        XCTAssertFalse(built.text.string.contains("|"), "pipes are not drawn")
        XCTAssertFalse(built.text.string.contains("---"), "the separator row is not drawn")
        let widest = try xEnd(of: "Bartolomé", in: built)
        let edad = try x(of: "Edad", in: built)
        XCTAssertGreaterThan(edad, widest + 10, "the second column starts after the widest first cell, with a gap")
        // `--:` right-aligns the column: «30» and «4» end where «Edad» ends.
        XCTAssertEqual(try xEnd(of: "30", in: built), try xEnd(of: "Edad", in: built), accuracy: 1)
        XCTAssertEqual(try xEnd(of: "4", in: built), try xEnd(of: "Edad", in: built), accuracy: 1)
        XCTAssertTrue(try fontTraits(built, of: "Nombre").bold, "the header is bold")
        XCTAssertFalse(try fontTraits(built, of: "Ana").bold)
        let header = try XCTUnwrap(layout(built, width: 400).first)
        let rule = try XCTUnwrap(CoreTextBoxDrawer.rule(of: header.line)?.0, "a rule under the header")
        XCTAssertEqual(rule.kind, .underline)
        XCTAssertGreaterThan(rule.x1, Double(widest) + 10)

        // The finding's own table: «a» and «b» apart, «1» under «a», «2» under «b».
        let small = CoreTextBoxDrawer.markdown(TextData(frame: Rect(x: 0, y: 0, w: 400, h: 40), markdown: "| a | b |\n|---|---|\n| 1 | 2 |"))
        XCTAssertGreaterThan(try x(of: "b", in: small), try xEnd(of: "a", in: small) + 10)
        XCTAssertEqual(try x(of: "2", in: small), try x(of: "b", in: small), accuracy: 0.5)
    }

    /// Finding (round 4): nested items were flattened, «10.» touched its text, links looked like text, «---» was a
    /// short row of dashes, quotes had no bar.
    func testListsLinksBreaksAndQuotes() throws {
        let md = "1. Primero\n2. Segundo\n   - anidado\n     sigue\n10. Décimo\n\n[enlace](https://example.com) y ![alt](x.png)\n\n---\n\n> cita"
        let data = TextData(frame: Rect(x: 0, y: 0, w: 400, h: 40), markdown: md, size: 14)
        let built = CoreTextBoxDrawer.markdown(data)
        let top = try x(of: "Segundo", in: built)
        XCTAssertGreaterThan(try x(of: "anidado", in: built), top + 10, "the nested item is indented under its parent")
        XCTAssertEqual(try x(of: "sigue", in: built), try x(of: "anidado", in: built), accuracy: 0.5, "a continuation line follows its item")
        XCTAssertEqual(try x(of: "Décimo", in: built), top, accuracy: 0.5, "items of one list line up, «10.» included")
        XCTAssertGreaterThan(try x(of: "Décimo", in: built), try xEnd(of: "10.", in: built) + 4, "«10.» does not touch its text")

        let ns = built.text.string as NSString
        let underline = NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)
        let color = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let link = ns.range(of: "enlace").location
        XCTAssertNotNil(built.text.attribute(underline, at: link, effectiveRange: nil), "links are underlined")
        let linkColor = built.text.attribute(color, at: link, effectiveRange: nil) as! CGColor
        let textColor = built.text.attribute(color, at: ns.range(of: "Primero").location, effectiveRange: nil) as! CGColor
        XCTAssertNotEqual(linkColor, textColor, "links take the accent color")
        XCTAssertNil(built.text.attribute(underline, at: ns.range(of: "alt").location, effectiveRange: nil), "an image's alt text is not a link")
        XCTAssertFalse(built.text.string.contains("—"), "no row of dashes")

        let rules = layout(built, width: 400).compactMap { CoreTextBoxDrawer.rule(of: $0.line)?.0 }
        let hr = try XCTUnwrap(rules.first { $0.kind == .middle }, "a thematic break is a rule")
        XCTAssertEqual(hr.x0, 0)
        XCTAssertEqual(hr.x1, 400, "across the box")
        XCTAssertNotNil(rules.first { $0.kind == .bar }, "quotes have a bar")

        // Drawn: the break is a hairline across (almost) the whole box.
        let m = try lib.editor(paper: PaperSpec(template: .blank, color: .white, size: .a4))
        let page = m.pages[0]
        m.beginNewText(pageId: page.id, at: Point(60, 80))
        m.commitText("arriba\n\n---\n\nabajo")
        guard case .text(let box) = try XCTUnwrap(m.elements(page.id).first).content else { return XCTFail("no text box") }
        let scale = 2.0
        let image = try XCTUnwrap(RenderService.renderNow(page: page, elements: m.elements(page.id), store: lib.store, scale: scale))
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let x0 = Int((box.frame.x + 2) * scale), x1 = Int((box.frame.x + box.frame.w - 2) * scale)
        var best = 0.0
        for y in Int(box.frame.y * scale)..<Int((box.frame.y + box.frame.h) * scale) {
            let marked = (x0..<x1).filter { px[(y * image.width + $0) * 4] < 235 }.count
            best = max(best, Double(marked) / Double(x1 - x0))
        }
        XCTAssertGreaterThan(best, 0.95, "a line across the box")
    }

    /// Finding (round 4): a rendered TeX error showed only its red source on Mac and iPad (Android adds MathJax's
    /// message), so a reopened notebook or an exported PDF never said why.
    func testRenderedTeXErrorShowsMathJaxsMessage() throws {
        var data = TextData(frame: Rect(x: 0, y: 0, w: 400, h: 40), markdown: "Mal: $\\frac{1}$ y bien: $x$")
        data = MathTypesetter.refreshIfNeeded(data)
        XCTAssertEqual(data.math.count, 1, "only the good formula is cached")
        let expected = try XCTUnwrap(EditorModel.mathErrors(in: data.markdown).first?.message)
        let built = CoreTextBoxDrawer.markdown(data)
        XCTAssertTrue(built.text.string.contains("$\\frac{1}$ (\(expected))"), built.text.string)
        let ns = built.text.string as NSString
        let font = built.text.attribute(NSAttributedString.Key(kCTFontAttributeName as String),
                                        at: ns.range(of: expected).location, effectiveRange: nil) as! CTFont
        XCTAssertFalse(CTFontGetSymbolicTraits(font).contains(.traitItalic), "the message is upright (round 5)")
    }

    /// Review round 5: in italic sans the backslash of «(Undefined control sequence \foo)» read as «|foo». The message
    /// is upright, and the command it quotes is in the source's monospace.
    func testTeXErrorMessageQuotesTheCommandInMonospace() throws {
        var data = TextData(frame: Rect(x: 0, y: 0, w: 400, h: 40), markdown: "*Mal:* $\\foo$")
        data = MathTypesetter.refreshIfNeeded(data)
        let built = CoreTextBoxDrawer.markdown(data)
        let ns = built.text.string as NSString
        XCTAssertTrue(built.text.string.contains("$\\foo$ (Undefined control sequence \\foo)"), built.text.string)
        func font(at i: Int) -> CTFont {
            built.text.attribute(NSAttributedString.Key(kCTFontAttributeName as String), at: i, effectiveRange: nil) as! CTFont
        }
        let message = ns.range(of: "(Undefined")
        let command = ns.range(of: "\\foo)")
        XCTAssertNotEqual(message.location, NSNotFound)
        XCTAssertFalse(CTFontGetSymbolicTraits(font(at: message.location + 1)).contains(.traitItalic))
        XCTAssertFalse(CTFontGetSymbolicTraits(font(at: command.location)).contains(.traitItalic))
        let mono = CTFontCopyFamilyName(CoreTextBoxDrawer.font(.mono, size: 14, bold: false, italic: false)) as String
        XCTAssertEqual(CTFontCopyFamilyName(font(at: command.location)) as String, mono, "«\\foo» in the source's monospace")
        XCTAssertNotEqual(CTFontCopyFamilyName(font(at: message.location + 1)) as String, mono, "the prose is not")

        XCTAssertEqual(CoreTextBoxDrawer.errorMessageRuns(" (Undefined control sequence \\foo)").map(\.1), [false, true, false])
        XCTAssertEqual(CoreTextBoxDrawer.errorMessageRuns("Missing \\{ and \\\\ x").map(\.0), ["Missing ", "\\{", " and ", "\\\\", " x"])
        XCTAssertEqual(CoreTextBoxDrawer.errorMessageRuns("trailing \\").map(\.0), ["trailing ", "\\"])
    }
}

private func XCTAssertEqual(_ a: Int, _ b: Int, accuracy: Int, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(a - b), accuracy, "\(a) vs \(b) \(message)", file: file, line: line)
}
