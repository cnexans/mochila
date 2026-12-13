import XCTest
import Foundation
import CoreGraphics
@_spi(Lecturas) @testable import LibretaCore

/// MathJax typesetting, the SVG reader, PDF import (limits, errors, text) and PDF export.
final class MathTests: LibretaTestCase {
    func typesetter() throws -> MathTypesetter { try MathTypesetter.shared() }

    func test_typeset_metricsAndErrors() throws {
        let t = try typesetter()
        XCTAssertFalse(t.version.isEmpty)
        let m = try t.typeset(tex: "\\frac{a}{b}", display: false, fontSize: 14)
        XCTAssertTrue(m.svg.hasPrefix("<svg"))
        XCTAssertGreaterThan(m.width, 5)
        XCTAssertGreaterThan(m.height, 5)
        XCTAssertGreaterThan(m.depth, 1)
        let big = try t.typeset(tex: "\\frac{a}{b}", display: false, fontSize: 28)
        XCTAssertEqual(big.width, m.width * 2, accuracy: 0.02)
        XCTAssertEqual(big.svg, m.svg)
        XCTAssertThrowsError(try t.typeset(tex: "\\nope", display: false)) {
            XCTAssertEqual(($0 as? MathError)?.message, "Undefined control sequence \\nope")
        }
        XCTAssertThrowsError(try t.typeset(tex: "", display: true)) { XCTAssertEqual(($0 as? MathError)?.message, "Fórmula vacía") }
        XCTAssertThrowsError(try t.typeset(tex: String(repeating: "x", count: MathTypesetter.maxTeXBytes + 1), display: false))
        // Macros do not leak between formulas.
        _ = try t.typeset(tex: "\\def\\foo{1}\\foo", display: false)
        XCTAssertThrowsError(try t.typeset(tex: "\\foo", display: false))
        // Error recovery: the engine still works.
        XCTAssertNoThrow(try t.typeset(tex: "x", display: false))
    }

    func test_typeset_isFastWhenWarm() throws {
        let t = try typesetter()
        _ = try t.typeset(tex: "x^2", display: false)
        let formulas = ["\\int_0^1 x^2\\,dx", "\\sum_{i=1}^n i^2", "\\sqrt{a^2+b^2}", "\\begin{pmatrix}1&2\\\\3&4\\end{pmatrix}",
                        "\\ce{H2O}", "e^{i\\pi}+1=0", "\\lim_{x\\to\\infty} f(x)", "\\vec{v}\\cdot\\hat{n}"]
        var worst = 0.0
        for f in formulas {
            let start = Date()
            _ = try t.typeset(tex: f, display: true)
            worst = max(worst, Date().timeIntervalSince(start))
        }
        XCTAssertLessThan(worst, 0.05, "slowest warm formula: \(worst * 1000) ms")
    }

    func test_refresh_reusesCacheAndDropsErrors() throws {
        let t = try typesetter()
        var text = TextData(frame: Rect(x: 0, y: 0, w: 100, h: 40), markdown: "$a$ y $$b$$ y $a$ y $\\bad$ y $$a$$")
        text = t.refresh(text)
        XCTAssertEqual(text.math.map(\.tex), ["a", "b", "a"])
        XCTAssertEqual(text.math.map(\.display), [false, true, true])
        // Cached SVG reused, rescaled to the new size without the engine.
        var bigger = text
        bigger.size = 28
        bigger.math[0].svg = bigger.math[0].svg.replacingOccurrences(of: "<svg", with: "<svg data-cached=\"1\"")
        let refreshed = t.refresh(bigger)
        XCTAssertTrue(refreshed.math[0].svg.contains("data-cached"))
        XCTAssertEqual(refreshed.math[0].width, text.math[0].width * 2, accuracy: 0.01)
        var plain = text
        plain.mode = .plain
        XCTAssertTrue(t.refresh(plain).math.isEmpty)
        XCTAssertEqual(MathTypesetter.refreshIfNeeded(TextData(frame: text.frame, markdown: "sin fórmulas")).math, [])
    }

    func test_spans_utf16Offsets() {
        let s = "😀 $x$"
        let spans = MathTypesetter.spans(in: s)
        XCTAssertEqual(spans.count, 1)
        let ns = s as NSString
        XCTAssertEqual(ns.substring(with: NSRange(location: spans[0].range.lowerBound, length: spans[0].range.count)), "$x$")
    }

    func test_svgItems_followTheFormula() throws {
        let m = try typesetter().typeset(tex: "x", display: false, fontSize: 20)
        let items = MathSVG.items(m, origin: Point(100, 50), color: RGBAColor(hex: "#FF0000")!)
        XCTAssertFalse(items.isEmpty)
        for item in items {
            guard case .fill(let path, let paint) = item else { continue }
            XCTAssertEqual(paint.color, RGBAColor(hex: "#FF0000"))
            let b = try XCTUnwrap(path.controlBounds)
            XCTAssertGreaterThanOrEqual(b.minX, 99)
            XCTAssertLessThanOrEqual(b.maxX, 100 + m.width + 1)
            XCTAssertGreaterThanOrEqual(b.minY, 50 - 1)
            XCTAssertLessThanOrEqual(b.maxY, 50 + m.height + m.depth + 1)
        }
        // Garbage never crashes.
        for svg in ["", "<svg", "<svg viewBox='0 0 1 1'><path d='M0 0 L'/></svg>", String(repeating: "<g>", count: 5000),
                    "<svg viewBox=\"0 0 1e308 1e308\"><path d=\"M1e308 1e308 A1e308 1 0 1 1 0 0\"/></svg>"] {
            _ = MathSVG.items(MathCache(tex: "", display: false, svg: svg, width: 10, height: 10, depth: 0), origin: .zero, color: .black)
        }
    }

    /// Review round 3: close tags that match nothing used to rescan the whole open stack (O(N²): 85 000 of them took
    /// minutes); hostile SVGs over the budget are not drawn and are dropped when stored.
    func test_svgParsing_isLinearAndBudgeted() throws {
        let vb = "<svg viewBox=\"0 0 10 10\">"
        let unmatched = vb + String(repeating: "<g>", count: 500) + String(repeating: "</h>", count: 150_000)
            + "<path d=\"M0 0L1 1\"/>" + String(repeating: "</g>", count: 500) + "</svg>"
        var start = Date()
        XCTAssertTrue(MathSVG.withinBudget(unmatched))
        XCTAssertEqual(MathSVG.parse(unmatched)?.shapes.count, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "unmatched close tags must parse in linear time")
        // Entities without a `;` nearby are scanned once (they used to search the rest of the text each time).
        start = Date()
        let amps = vb + "<text>" + String(repeating: "&", count: 300_000) + "</text></svg>"
        XCTAssertEqual(MathSVG.parse(amps)?.shapes.count, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(XMLScanner.decodeEntities("a&amp;b&#x41;&#66;&lt;&nope;&&#x0000000041;&#xD800;"), "a&bAB<&nope;&&#x0000000041;&#xD800;")
        // Over budget: depth, elements, path commands.
        let deep = vb + String(repeating: "<g>", count: MathSVG.maxDepth + 1) + "</svg>"
        let many = vb + String(repeating: "<g/>", count: MathSVG.maxElements + 1) + "</svg>"
        let long = vb + "<path d=\"M0 0" + String(repeating: "L1 1", count: MathSVG.maxPathCommands) + "\"/></svg>"
        for svg in [deep, many, long] {
            XCTAssertFalse(MathSVG.withinBudget(svg))
            XCTAssertNil(MathSVG.parse(svg))
            XCTAssertTrue(MathSVG.items(MathCache(tex: "", display: false, svg: svg, width: 10, height: 10, depth: 0),
                                        origin: .zero, color: .black).isEmpty)
        }
        XCTAssertTrue(MathSVG.withinBudget(vb + String(repeating: "<g>", count: MathSVG.maxDepth - 1) + "</svg>"), "the root svg counts")
        XCTAssertTrue(MathSVG.withinBudget("<svg/>"), "no viewBox: draws nothing but is not over budget")
        // Storing drops over-budget formulas and keeps the others.
        let page = try firstPage(try makeNotebook())
        let ok = try typesetter().typeset(tex: "x", display: false)
        var bad = ok
        bad.tex = "y"
        bad.svg = deep
        let data = TextData(frame: Rect(x: 0, y: 0, w: 100, h: 40), markdown: "$x$ $y$", math: [ok, bad])
        let stored = try store.addElement(.text(data), pageId: page.id)
        guard case .text(let t) = stored.content else { return XCTFail() }
        XCTAssertEqual(t.math.map(\.tex), ["x"])
    }

    /// Review round 3: MathJax had no time budget (20 KB of `\ce{}` took ~50 s in JavaScriptCore). A formula over
    /// the limit is «Fórmula demasiado compleja», the engine keeps working, results are memoized, and a refresh
    /// stops typesetting new formulas once its own budget is spent.
    func test_typeset_timeBudgetAndMemo() throws {
        let t = try MathTypesetter()
        t.timeLimit = 0.3
        let slow = "\\ce{" + Array(repeating: "H2O", count: 1500).joined(separator: " + ") + "}"
        var start = Date()
        XCTAssertThrowsError(try t.typeset(tex: slow, display: false)) {
            XCTAssertEqual(($0 as? MathError)?.message, MathTypesetter.tooComplex)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.5, "the watchdog stops MathJax")
        // Memoized: asking again does not run MathJax.
        start = Date()
        XCTAssertThrowsError(try t.typeset(tex: slow, display: false))
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1)
        // The engine still works (reloaded after being stopped), errors are memoized too.
        XCTAssertNoThrow(try t.typeset(tex: "\\frac{a}{b}", display: false))
        XCTAssertThrowsError(try t.typeset(tex: "\\nope", display: false))
        start = Date()
        for _ in 0..<200 { _ = try? t.typeset(tex: "\\nope", display: false) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.2)
        // A refresh with its budget spent leaves new formulas out (shown as TeX) but keeps memoized ones.
        let text = TextData(frame: Rect(x: 0, y: 0, w: 100, h: 40), markdown: "$\\frac{a}{b}$ $q^2$")
        XCTAssertEqual(t.refresh(text, timeLimit: 0).math.map(\.tex), ["\\frac{a}{b}"])
        XCTAssertEqual(t.refresh(text).math.map(\.tex), ["\\frac{a}{b}", "q^2"])
    }

    func test_missingBundleIsAnIOError() {
        XCTAssertThrowsError(try MathTypesetter(bundleURL: URL(fileURLWithPath: "/nonexistent/mathjax.js"))) {
            XCTAssertEqual(($0 as? LibretaError)?.code, .io)
        }
    }
}

final class PDFTests: LibretaTestCase {
    func test_inspect_limitsAndErrors() throws {
        XCTAssertEqual(try PDFImporter.inspect(PDFFixtures.make("latin.pdf")).pageCount, 2)
        func message(_ data: Data) -> String? {
            do { _ = try PDFImporter.inspect(data); return nil } catch { return (error as? LibretaError)?.message }
        }
        XCTAssertEqual(message(PDFFixtures.make("encrypted.pdf")), "El PDF está protegido con contraseña")
        XCTAssertNil(message(PDFFixtures.make("owner-only.pdf")))
        XCTAssertEqual(message(PDFFixtures.make("pages-2001.pdf")), "El PDF tiene más de 2000 páginas")
        XCTAssertEqual(message(Data("hola".utf8)), "El archivo no es un PDF que se pueda abrir")
        XCTAssertEqual(message(Data()), "El archivo no es un PDF que se pueda abrir")
        // Truncated file: never crashes.
        let latin = PDFFixtures.make("latin.pdf")
        for n in stride(from: 0, to: latin.count, by: 97) { _ = message(latin.prefix(n)) }
    }

    func test_import_createsNotebookWithBackgroundsTextAndCover() throws {
        let r = try store.importPDF(PDFFixtures.make("latin.pdf"), fileName: "clase.pdf")
        XCTAssertEqual(r.notebook.title, "Apuntes de física")
        XCTAssertEqual(r.pages.count, 2)
        XCTAssertEqual(r.pages.map(\.background), [.pdf(assetId: r.asset.id, pageIndex: 0), .pdf(assetId: r.asset.id, pageIndex: 1)])
        XCTAssertEqual(r.pages[0].paper.width, 595.28)
        XCTAssertEqual(r.pages[0].paper.template, .blank)
        XCTAssertEqual(r.notebook.cover.design, .photo)
        XCTAssertNotNil(r.notebook.cover.imageAssetId)
        XCTAssertFalse(r.notebook.cover.showTitle)
        XCTAssertEqual(try store.pageText(r.pages[1].id), "Página dos: ecuación de segundo grado\nAB C")
        let hits = try store.search("ecuacion")
        XCTAssertEqual(hits.first?.pageId, r.pages[1].id)
        try assertIntegrity()
    }

    /// Review round 6: a scanned book keeps its OCR text in Form XObjects (Acrobat Paper Capture: the page draws a
    /// form that draws another, with invisible Identity-H text); its words are found after importing. The real book
    /// is checked with `LIBRETA_REAL_PDF` (see `test_realPDFFromTheEnvironment`).
    func test_import_indexesTextInsideFormXObjects() throws {
        let url = ConformanceTests.root.appendingPathComponent("pdf/files/forms-ocr.pdf")
        let r = try store.importPDF(Data(contentsOf: url), fileName: "libro.pdf")
        for word in ["Cauchy-Riemann", "analítica", "flujo", "ecuaciones de"] {
            let hits = try store.search(word)
            XCTAssertEqual(hits.map(\.pageId), [r.pages[0].id], word)
            // The snippet is one line: the matched word is in it, never behind a line break.
            XCTAssertFalse(hits.first?.text.contains("\n") ?? true, word)
        }
    }

    /// Optional check against a real PDF outside the repository: `LIBRETA_REAL_PDF` names it and
    /// `LIBRETA_REAL_PDF_WORDS` (comma-separated) lists words that must be found after importing it. Prints the time.
    /// Kotlin twin: `RealPdfTest`.
    func test_realPDFFromTheEnvironment() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LIBRETA_REAL_PDF"], !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("LIBRETA_REAL_PDF not set")
        }
        let start = Date()
        let r = try store.importPDF(Data(contentsOf: URL(fileURLWithPath: path)), fileName: URL(fileURLWithPath: path).lastPathComponent)
        print(String(format: "[real-pdf] %d pages imported in %.2f s", r.pages.count, Date().timeIntervalSince(start)))
        for word in (env["LIBRETA_REAL_PDF_WORDS"] ?? "").split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !word.isEmpty {
            let hits = try store.search(word)
            print("[real-pdf] «\(word)»: \(hits.count) hits; first: \(hits.first.map { "p. \($0.pageNumber ?? 0): \($0.text)" } ?? "-")")
            XCTAssertFalse(hits.isEmpty, word)
        }
    }

    func test_import_errorsLeaveNoTrace() throws {
        let before = try store.notebooks().count
        XCTAssertThrowsError(try store.importPDF(PDFFixtures.make("encrypted.pdf"), fileName: "x.pdf"))
        XCTAssertThrowsError(try store.importPDF(Data("no".utf8), fileName: "x.pdf"))
        XCTAssertEqual(try store.notebooks().count, before)
        try assertIntegrity()
    }

    func test_import_rotatedPagesAndInsert() throws {
        let r = try store.importPDF(PDFFixtures.make("boxes.pdf"), fileName: "Cajas.pdf")
        XCTAssertEqual(r.notebook.title, "Cajas")
        XCTAssertEqual(r.pages[0].paper.width, 841.89)
        XCTAssertEqual(r.pages[0].paper.height, 595.28)
        let n = try makeNotebook()
        let first = try firstPage(n)
        let inserted = try store.insertPDFPages(PDFFixtures.make("latin.pdf"), notebookId: n.id, at: .after(first.id))
        XCTAssertEqual(inserted.count, 2)
        XCTAssertEqual(try store.pages(notebookId: n.id).map(\.id), [first.id] + inserted.map(\.id))
        // The same PDF bytes are one asset.
        let again = try store.importPDF(PDFFixtures.make("latin.pdf"), fileName: "b.pdf")
        XCTAssertEqual(again.asset.id, inserted.compactMap { if case .pdf(let a, _) = $0.background { return a } else { return nil } }.first)
        try assertIntegrity()
    }

    func test_textExtraction_budgetAndEncodings() throws {
        XCTAssertEqual(try PDFTextExtractor.pageTexts(data: PDFFixtures.make("budget.pdf")), ["", "se lee"])
        let enc = try PDFTextExtractor.pageTexts(data: PDFFixtures.make("encodings.pdf"))
        XCTAssertTrue(enc[0].hasPrefix("Mañana a las 10: áéíóúfi•"))
        XCTAssertEqual(PDFTextExtractor.clean("  a\u{00A0}\u{00A0}b\u{200B}ﬁ "), "a bfi")
        XCTAssertEqual(PDFTextExtractor.glyphText("uni00E1"), "á")
    }

    func test_export_roundTripKeepsPagesSizesAndVectors() throws {
        let n = try makeNotebook(paper: PaperSpec(template: .grid5, color: .organic, size: .letter))
        let p = try firstPage(n)
        try store.addElement(stroke(), pageId: p.id)
        let imported = try store.importPDF(PDFFixtures.make("latin.pdf"), fileName: "a.pdf")
        try store.insertPDFPages(PDFFixtures.make("boxes.pdf"), notebookId: n.id, at: .end)
        let pdf = try PDFExporter.export(store: store, notebookId: n.id)
        let info = try PDFImporter.inspect(pdf)
        XCTAssertEqual(info.pageCount, 8)
        XCTAssertEqual(info.pageSizes[0], Size(width: 612, height: 792))
        XCTAssertEqual(info.pageSizes[1], Size(width: 841.89, height: 595.28))
        XCTAssertEqual(info.title, n.title)
        // The PDF background stays vector: its text is still extractable.
        let texts = try PDFTextExtractor.pageTexts(data: pdf)
        XCTAssertEqual(texts[1], "Pagina 1")
        let page2 = try PDFExporter.export(store: store, notebookId: imported.notebook.id, pageIds: [imported.pages[1].id])
        // CoreGraphics re-encodes the fonts (Mac OS Roman subsets); control codes come back as whatever glyph it drew.
        let text2 = try PDFTextExtractor.pageTexts(data: page2)
        XCTAssertEqual(text2.count, 1)
        XCTAssertTrue(text2[0].hasPrefix("Página dos: ecuación de segundo grado\n"), text2[0])
        XCTAssertThrowsError(try PDFExporter.export(store: store, notebookId: n.id, pageIds: [imported.pages[0].id])) {
            XCTAssertEqual(($0 as? LibretaError)?.code, .notFound)
        }
        // Text boxes go through the drawer.
        final class Recorder: TextBoxDrawing {
            var drawn: [String] = []
            func draw(_ item: TextBoxItem, in ctx: CGContext, renderer: CGDisplayListRenderer) { drawn.append(item.data.markdown) }
            func drawLabel(_ text: String, frame: Rect, size: Double, color: RGBAColor, weight: Int, in ctx: CGContext) {}
        }
        try store.addElement(text("hola"), pageId: p.id)
        let recorder = Recorder()
        _ = try PDFExporter.export(store: store, notebookId: n.id, pageIds: [p.id], textDrawer: recorder)
        XCTAssertEqual(recorder.drawn, ["hola"])
    }

    func test_import100Pages_isFast() throws {
        let pdf = TestImages.pdf(pages: 100, size: CGSize(width: 595.28, height: 841.89))
        let start = Date()
        let r = try store.importPDF(pdf, fileName: "cien.pdf")
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(r.pages.count, 100)
        XCTAssertLessThan(elapsed, 10, "100-page import took \(elapsed) s")
    }
}
