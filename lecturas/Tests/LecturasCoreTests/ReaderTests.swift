import XCTest
import Foundation
import CoreGraphics
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// Properties of the reader half that conformance outputs do not show directly: the sanitized document re-parses to
/// the same text map (the D26 equivalence the paginator checks), offsets map back, indexing and reading agree,
/// selection / re-anchoring geometry, in-book search progress and cancellation.
final class ReaderTests: XCTestCase {
    static let files = ReaderConformanceTests.files
    static var epubNames: [String] { ["muestra3.epub", "muestra2.epub"] }

    /// `(path, start, length)` of every element under `<body>` of a parsed XHTML tree (textContent offsets).
    static func independentMap(_ xhtml: Data) throws -> [EPUBTextMap.Entry] {
        let root = try XMLReader.parse(xhtml, what: "XHTML")
        guard let body = root.elements.first(where: { $0.localName == "body" }) else { return [] }
        var out: [EPUBTextMap.Entry] = []
        var offset = 0
        func walk(_ e: LecturasCore.XMLElement, _ path: [Int]) {
            var idx = 0
            for c in e.children {
                switch c {
                case .text(let t): offset += t.utf16.count
                case .element(let el):
                    let p = path + [idx]
                    idx += 1
                    let start = offset
                    let i = out.count
                    out.append(EPUBTextMap.Entry(path: p, start: start, length: 0))
                    walk(el, p)
                    out[i].length = offset - start
                }
            }
        }
        walk(body, [])
        return out
    }

    static func allSanitizerInputs() throws -> [(Data, String)] {
        var inputs: [(Data, String)] = []
        for name in epubNames {
            let b = try EPUBBook(url: files.appendingPathComponent(name))
            for item in b.package.manifest where item.mediaType == "application/xhtml+xml" {
                if let d = try b.package.data(path: item.path) { inputs.append((d, item.path)) }
            }
        }
        let doc = try JSONValue.parse(Data(contentsOf: ConformanceTests.root.appendingPathComponent("reader/sanitize.json")))
        for g in doc.objectValue?["groups"]?.arrayValue ?? [] where g.objectValue?["fn"]?.stringValue == "epub.sanitize" {
            for c in g.objectValue?["cases"]?.arrayValue ?? [] {
                if let x = c.objectValue?["in"]?.objectValue?["xhtml"]?.stringValue { inputs.append((Data(x.utf8), "OEBPS/a.xhtml")) }
            }
        }
        return inputs
    }

    func testSanitizedDocumentsReparseToTheSameTextMap() throws {
        for (data, href) in try Self.allSanitizerInputs() {
            let d = try EPUBSanitizer.sanitize(data, href: href, manifest: ["OEBPS/a.xhtml", "OEBPS/img/x.png"])
            let parsed = try Self.independentMap(d.xhtml)
            XCTAssertEqual(parsed, d.textMap.entries, href)
            // Sanitizing the output again changes nothing (idempotent), so the served document is stable.
            let again = try EPUBSanitizer.sanitize(d.xhtml, href: href, manifest: ["OEBPS/a.xhtml", "OEBPS/img/x.png"])
            XCTAssertEqual(again.textMap, d.textMap, href)
            XCTAssertEqual(again.blocks, d.blocks, href)
            let a1 = String(decoding: again.xhtml, as: UTF8.self), a0 = String(decoding: d.xhtml, as: UTF8.self)
            if a1 != a0 {
                let p = zip(a1, a0).prefix { $0 == $1 }.count
                XCTFail("\(href): no idempotente en \(p): «\(a0.dropFirst(max(0, p - 40)).prefix(120))» → «\(a1.dropFirst(max(0, p - 40)).prefix(120))»")
            }
            // Nothing executable or remote survives outside the inert places: `data-lecturas-href` values, CSS comments,
            // CSS strings and neutralized `none-set(…)`.
            var x = String(decoding: d.xhtml, as: UTF8.self).lowercased()
            for pattern in [#"xmlns(:[a-z]+)?="[^"]*""#, #"data-lecturas-href="[^"]*""#, #"/\*.*?\*/"#, #"content:\s*"[^"]*""#, #"none-set\([^)]*\)"#] {
                x = x.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            }
            for bad in ["<script", "<iframe", "<object", "<embed", "<form", "<base", "javascript:", "http://", "https://", "http-equiv"] {
                XCTAssertFalse(x.contains(bad), "\(href): \(bad)")
            }
            XCTAssertNil(x.range(of: #"\son[a-z]+\s*="#, options: .regularExpression), href)
        }
    }

    func testUnitOffsetsMapBackToBodyText() throws {
        for (data, href) in try Self.allSanitizerInputs() {
            let d = try EPUBSanitizer.sanitize(data, href: href, manifest: nil)
            let unit = Array(d.unitText.utf16), body = Array(d.textMap.text.utf16)
            XCTAssertEqual(unit.count, d.unitOffsets.count, href)
            for (i, u) in unit.enumerated() where u != 10 && u != 32 {
                XCTAssertEqual(body[d.unitOffsets[i]], u, "\(href) @\(i)")
            }
            // Every non-empty unit range maps to a body range with the same non-space content.
            if unit.count > 4, let r = d.bodyRange(ofUnitRange: 1..<4) {
                let a = TextSelection.substring(d.unitText, 1..<4).filter { !$0.isWhitespace }
                let b = TextSelection.substring(d.textMap.text, r).filter { !$0.isWhitespace }
                XCTAssertEqual(a, b, href)
            }
        }
    }

    func testIndexingAndReadingAgree() throws {
        let t = try TempLibrary()
        let names = ["muestra3.epub", "muestra2.epub", "columnas.pdf", "esquema.pdf"]
        let results = try t.add(try names.map { try t.write($0, Data(contentsOf: Self.files.appendingPathComponent($0))) })
        for (name, r) in zip(names, results) {
            let id = try XCTUnwrap(r.book?.id, name)
            let rows = try t.library.db.query("SELECT unit, text FROM page_text WHERE book_id = ? ORDER BY unit", [id])
            if name.hasSuffix(".epub") {
                let b = try EPUBBook(library: t.library, bookId: id)
                for row in rows {
                    XCTAssertEqual(row.string("text"), b.document(row.int("unit") ?? -1).unitText, "\(name) \(row.int("unit") ?? -1)")
                }
                // The import's length estimate uses the same letters as progression.
                XCTAssertEqual(r.book?.pageCount, EPUBText.estimatedPages(letters: b.letterCounts().reduce(0, +)), name)
            } else {
                let b = try PDFBook(library: t.library, bookId: id)
                for row in rows { XCTAssertEqual(row.string("text"), b.positionedText(page: row.int("unit") ?? 0).text) }
                XCTAssertEqual(r.book?.tocCount, b.outline().count, name)
            }
        }
    }

    func testOutlineReadAndCurrent() throws {
        let t = try TempLibrary()
        let r = try t.add([try t.write("esquema.pdf", Data(contentsOf: Self.files.appendingPathComponent("esquema.pdf")))])
        let id = try XCTUnwrap(r.first?.book?.id)
        let o = try BookOutline.read(library: t.library, bookId: id)
        XCTAssertEqual(o.map(\.title), ["Parte I · Fundamentos", "Parte II", "Sin destino aquí"])
        XCTAssertEqual(BookOutline.current(o, at: .pdf(page: 3, y: nil)), [0, 0, 0])
        XCTAssertEqual(BookOutline.current(o, at: .pdf(page: 4, y: nil)), [0, 1])
        XCTAssertEqual(BookOutline.current(o, at: .pdf(page: 6, y: nil)), [1, 0])
        XCTAssertEqual(BookOutline.chapter(o, at: .pdf(page: 3, y: nil))?.title, "1. Introducción")
        XCTAssertEqual(BookOutline.flatten(o).count, 7)
        XCTAssertThrowsError(try PDFBook(library: t.library, bookId: "nope"))
    }

    func testReanchorRecomputesQuadsAfterTextMoves() throws {
        let book = try PDFBook(url: Self.files.appendingPathComponent("columnas.pdf"))
        let text = book.positionedText(page: 1)
        let r = try XCTUnwrap(text.text.range(of: "Maxwell").map { NSRange($0, in: text.text) }.map { $0.location..<($0.location + $0.length) })
        let anchor = try XCTUnwrap(HighlightAnchor.pdf(page: 1, text: text, range: r))
        // Stored offsets shifted by a re-extraction: the quote is found again and the quads follow it.
        guard case let .pdfText(page, start, end, exact, prefix, suffix, quads) = anchor else { return XCTFail() }
        let moved = HighlightAnchor.pdfText(page: page, start: start - 5, end: end - 5, exact: exact, prefix: prefix, suffix: suffix, quads: [])
        let (back, changed) = moved.reanchored(in: text)
        XCTAssertTrue(changed)
        XCTAssertEqual(back, .pdfText(page: page, start: start, end: end, exact: exact, prefix: prefix, suffix: suffix, quads: quads))
        // JSON round trip keeps the anchor.
        XCTAssertEqual(try HighlightAnchor(json: anchor.json), anchor)
    }

    func testSelectionNeverExceedsTheLimit() throws {
        let long = String(repeating: "palabra ", count: 1000)
        let quads: [[Double]?] = long.utf16.enumerated().map { i, _ in
            let x = Double(i % 100) * 5, y = Double(i / 100) * 12
            return [x, y + 10, x + 5, y + 10, x + 5, y, x, y]
        }
        let t = PositionedText(text: long, quads: quads)
        let fwd = try XCTUnwrap(TextSelection.range(in: t, from: (1, 5), to: (499, 900)))
        XCTAssertLessThanOrEqual(TextSelection.substring(long, fwd).unicodeScalars.count, TextSelection.maxScalars)
        XCTAssertEqual(fwd.lowerBound, 0)
        let back = try XCTUnwrap(TextSelection.range(in: t, from: (499, 900), to: (1, 5)))
        XCTAssertLessThanOrEqual(back.count, TextSelection.maxScalars)
        XCTAssertLessThanOrEqual(TextSelection.substring(long, back).unicodeScalars.count, TextSelection.maxScalars)
        XCTAssertGreaterThan(back.lowerBound, 0)
        XCTAssertEqual(back.upperBound, 7599)  // the drag start (row 75, column 99) is kept
    }

    func testInBookSearchProgressAndCancel() throws {
        let t = try TempLibrary()
        let r = try t.add([try t.write("esquema.pdf", Data(contentsOf: Self.files.appendingPathComponent("esquema.pdf")))], index: false)
        let id = try XCTUnwrap(r.first?.book?.id)
        var seen: [(Int, Int)] = []
        let hits = try InBookSearch.run(library: t.library, bookId: id, query: "campo", progress: { seen.append(($0, $1)) })
        XCTAssertEqual(hits.map(\.unit), [3, 4])
        XCTAssertEqual(seen.first?.1, 6)
        XCTAssertEqual(seen.last.map { [$0.0, $0.1] }, [6, 6])
        XCTAssertEqual(try InBookSearch.run(library: t.library, bookId: id, query: "campo", isCancelled: { true }), [])
        XCTAssertEqual(try InBookSearch.run(library: t.library, bookId: id, query: "ca"), [])
        let noGeometry = try InBookSearch.run(library: t.library, bookId: id, query: "campo", geometry: false)
        XCTAssertTrue(noGeometry.allSatisfy { $0.quads.isEmpty })
    }

    func testEPUBServingAndLinks() throws {
        let b = try EPUBBook(url: Self.files.appendingPathComponent("muestra3.epub"))
        XCTAssertNil(b.serve(path: "OEBPS/fuentes/libro.otf"))
        XCTAssertNil(b.serve(path: "../etc/passwd"))
        XCTAssertEqual(b.serve(path: "OEBPS/img/portada.png")?.mediaType, "image/png")
        let loc = try XCTUnwrap(b.resolve(href: "cap2.xhtml#sub", base: "OEBPS/cap1.xhtml"))
        XCTAssertEqual(b.bodyOffset(loc), b.document(1).textMap.entries.first { $0.path == [0, 2] }?.start)
        // A locator taken at an offset resolves back to it.
        for g in [0, 5, 40, 100, 200] {
            let l = b.locator(spine: 1, bodyOffset: g)
            XCTAssertEqual(b.bodyOffset(l), min(g, b.document(1).textMap.length))
        }
    }

    func testPageLabelsAndGoTo() throws {
        let book = try PDFBook(url: Self.files.appendingPathComponent("esquema.pdf"))
        let ranges = PageLabels.read(document: book.document)
        XCTAssertEqual(Format.pageOfDetailed(3, pageCount: book.pageCount, ranges: ranges), "p. 1 (3 de 6)")
        XCTAssertEqual(GoToPage.resolve("ii", ranges: ranges, pageCount: 6), 2)
        // Round trip: every page's label leads back to the page (labels are unique here).
        for p in 1...6 { XCTAssertEqual(GoToPage.resolve(PageLabels.label(ranges, page: p), ranges: ranges, pageCount: 6), p) }
    }

    /// The SPEC's reader budget for a 1 000-page PDF (opt-in: LECTURAS_BENCH=1; numbers in docs/CORE_API.md).
    func testBenchmarkThousandPagePDF() throws {
        guard ProcessInfo.processInfo.environment["LECTURAS_BENCH"] == "1" else { throw XCTSkip("LECTURAS_BENCH=1 para medir") }
        let t = try TempLibrary()
        let script = ConformanceTests.root.deletingLastPathComponent().appendingPathComponent("scripts/corpus/make-corpus.py")
        let out = t.root.appendingPathComponent("corpus")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-I", script.path, "--out", out.path, "--pdfs", "0", "--epubs", "0", "--big", "--seed", "5"]
        p.standardOutput = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let url = out.appendingPathComponent("pdf/grande-1000.pdf")
        func ms(_ start: Date) -> String { String(format: "%.1f ms", Date().timeIntervalSince(start) * 1000) }
        var s = Date()
        let book = try PDFBook(url: url)
        print("[bench] open 1000-page PDF: \(ms(s))")
        s = Date(); _ = book.outline(); print("[bench] outline: \(ms(s))")
        s = Date()
        for page in stride(from: 1, through: 1000, by: 10) { _ = book.positionedText(page: page) }
        print("[bench] positioned text, 100 pages: \(ms(s)) (per page \(String(format: "%.2f", Date().timeIntervalSince(s) * 10)) ms)")
        let text = book.positionedText(page: 500)
        s = Date()
        for _ in 0..<100 { _ = TextSelection.range(in: text, from: (60, 70), to: (500, 600)).map { TextSelection.lineQuads(in: text, range: $0) } }
        print("[bench] selection + line quads ×100: \(ms(s))")
        let r = try t.add([url], index: false)
        let id = try XCTUnwrap(r.first?.book?.id)
        s = Date()
        let fly = try InBookSearch.run(library: t.library, bookId: id, query: "historia", limit: 500, geometry: false)
        print("[bench] in-book search before indexing (on the fly, 1000 pages): \(ms(s)), \(fly.count) hits")
        try Indexer(library: t.library, owner: "bench").runAll()
        s = Date()
        let indexed = try InBookSearch.run(library: t.library, bookId: id, query: "historia", limit: 500, geometry: false)
        print("[bench] in-book search indexed: \(ms(s)), \(indexed.count) hits")
        s = Date()
        let geo = try InBookSearch.run(library: t.library, bookId: id, query: "historia", limit: 50)
        print("[bench] in-book search indexed, first 50 hits with geometry: \(ms(s)), \(geo.count) hits")
        XCTAssertEqual(fly.map(\.range), indexed.map(\.range))
    }
}
