import XCTest
import Foundation
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// Runs `conformance/reader/*.json` (the reader half: positioned text, selection, anchors, outline, labels, links,
/// EPUB sanitizer / text map / locators, in-book search) over the committed fixtures in `conformance/reader/files/`
/// (built by `scripts/corpus/make-reader-fixtures.py`). Same format and recording rule as `ConformanceTests`:
/// `LECTURAS_RECORD=1 swift test --filter ReaderConformanceTests` records missing / changed outputs.
final class ReaderConformanceTests: XCTestCase {
    static let files = ConformanceTests.root.appendingPathComponent("reader/files")

    static var pdfs: [String: PDFBook] = [:]
    static var epubs: [String: EPUBBook] = [:]
    static var libraries: [String: (TempLibrary, String)] = [:]

    static func pdf(_ name: String) throws -> PDFBook {
        if let b = pdfs[name] { return b }
        let b = try PDFBook(url: files.appendingPathComponent(name))
        pdfs[name] = b
        return b
    }

    static func epub(_ name: String) throws -> EPUBBook {
        if let b = epubs[name] { return b }
        let b = try EPUBBook(url: files.appendingPathComponent(name))
        epubs[name] = b
        return b
    }

    /// A temporary library holding one fixture, indexed or not.
    static func library(_ name: String, indexed: Bool) throws -> (Library, String) {
        let key = "\(name)#\(indexed)"
        if let (t, id) = libraries[key] { return (t.library, id) }
        let t = try TempLibrary()
        let src = try Data(contentsOf: files.appendingPathComponent(name))
        let r = try t.add([try t.write(name, src)], index: indexed)
        guard let id = r.first?.book?.id else { throw LibretaError(.invalid, "no se importó \(name)") }
        libraries[key] = (t, id)
        return (t.library, id)
    }

    static func ints(_ v: JSONValue?) -> [Int] { v?.arrayValue?.compactMap(\.intValue) ?? [] }
    static func point(_ v: JSONValue?) -> (x: Double, y: Double) {
        let a = v?.arrayValue?.compactMap(\.doubleValue) ?? [0, 0]
        return (a.first ?? 0, a.count > 1 ? a[1] : 0)
    }
    static func range(_ v: JSONValue?) -> Range<Int> {
        let a = ints(v)
        return (a.first ?? 0)..<max(a.first ?? 0, a.count > 1 ? a[1] : 0)
    }
    static func rangeJSON(_ r: Range<Int>?) -> JSONValue { r.map { .array([.int($0.lowerBound), .int($0.upperBound)]) } ?? .null }
    static func quadsJSON(_ q: [[Double]]) -> JSONValue { .array(q.map { .array($0.map(JSONValue.number)) }) }
    static func positioned(_ v: JSONValue?) -> PositionedText {
        let o = v?.objectValue ?? [:]
        let quads: [[Double]?] = o["quads"]?.arrayValue?.map { $0.arrayValue?.compactMap(\.doubleValue) } ?? []
        return PositionedText(text: o["text"]?.stringValue ?? "", quads: quads)
    }

    static func documentJSON(_ d: SanitizedDocument) -> JSONValue {
        .object([
            "xhtml": .string(String(decoding: d.xhtml, as: UTF8.self)),
            "blocks": .array(d.blocks.map(JSONValue.string)),
            "placeholder": .bool(d.placeholder),
            "letters": .int(EPUBText.letters(d.textMap.text)),
            "text": .string(d.textMap.text),
            "map": .array(d.textMap.entries.map { .array([.array($0.path.map(JSONValue.int)), .int($0.start), .int($0.length)]) }),
            "ids": .object(d.ids.mapValues { .array($0.map(JSONValue.int)) }),
            "heading": .string(d.firstHeading),
        ])
    }

    static func eval(_ fn: String, _ v: JSONValue) -> JSONValue {
        do { return try evalThrowing(fn, v) } catch { return ConformanceTests.err(error) }
    }

    static func evalThrowing(_ fn: String, _ v: JSONValue) throws -> JSONValue {
        let o = v.objectValue ?? [:]
        func s(_ k: String) -> String { o[k]?.stringValue ?? "" }
        func i(_ k: String) -> Int { o[k]?.intValue ?? 0 }
        switch fn {
        // PDF.
        case "pdf.positioned":
            return try pdf(s("file")).positionedText(page: i("page")).json
        case "pdf.size":
            let z = try pdf(s("file")).pageSize(page: i("page"))
            return .array([.number(round2(z.width)), .number(round2(z.height))])
        case "pdf.outline":
            return .array(try pdf(s("file")).outline().map(\.json))
        case "pdf.links":
            return .array(try pdf(s("file")).links(page: i("page")).map(\.json))
        case "pdf.pageLabels":
            let b = try pdf(s("file"))
            let ranges = PageLabels.read(document: b.document)
            return .object(["ranges": ranges ?? .null, "labels": .array((1...b.pageCount).map { .string(PageLabels.label(ranges, page: $0)) })])
        // Selection and anchors.
        case "selection.index":
            let t = o["positioned"] != nil ? positioned(o["positioned"]) : try pdf(s("file")).positionedText(page: i("page"))
            return TextSelection.index(in: t, at: point(o["at"]), nearest: o["nearest"]?.boolValue ?? true).map(JSONValue.int) ?? .null
        case "selection.range":
            let t = o["positioned"] != nil ? positioned(o["positioned"]) : try pdf(s("file")).positionedText(page: i("page"))
            guard let r = TextSelection.range(in: t, from: point(o["from"]), to: point(o["to"])) else { return .null }
            return .object(["range": rangeJSON(r), "text": .string(TextSelection.substring(t.text, r)),
                            "quads": quadsJSON(TextSelection.lineQuads(in: t, range: r))])
        case "selection.word":
            let t = try pdf(s("file")).positionedText(page: i("page"))
            guard let r = TextSelection.word(in: t, at: point(o["at"])) else { return .null }
            return .object(["range": rangeJSON(r), "text": .string(TextSelection.substring(t.text, r))])
        case "selection.text":
            return rangeJSON(TextSelection.range(in: s("text"), from: i("from"), to: i("to")))
        case "selection.lineQuads":
            return quadsJSON(TextSelection.lineQuads(in: positioned(o["positioned"]), range: range(o["range"])))
        case "anchor.pdf":
            let t = try pdf(s("file")).positionedText(page: i("page"))
            return HighlightAnchor.pdf(page: i("page"), text: t, range: range(o["range"]))?.json ?? .null
        case "anchor.reanchor":
            let a = try HighlightAnchor(json: o["anchor"] ?? .null)
            let (b, changed) = a.reanchored(pageText: s("text"))
            return .object(["anchor": b.json, "changed": .bool(changed)])
        case "anchor.epub":
            let d = try epub(s("file")).document(i("spine"))
            return HighlightAnchor.epub(spine: i("spine"), document: d, range: range(o["range"]))?.json ?? .null
        case "anchor.epubReanchor":
            let a = try HighlightAnchor(json: o["anchor"] ?? .null)
            let d = try epub(s("file")).document(i("spine"))
            let (b, changed) = a.reanchored(in: d)
            return .object(["anchor": b.json, "changed": .bool(changed), "range": rangeJSON(b.bodyRange(in: d))])
        // Labels and formats.
        case "pageLabels.label":
            return .string(PageLabels.label(o["ranges"], page: i("page")))
        case "goto.page":
            return GoToPage.resolve(s("input"), ranges: o["ranges"], pageCount: i("pageCount")).map(JSONValue.int) ?? .null
        case "goto.percent":
            return GoToPage.percent(v.stringValue ?? "").map(JSONValue.number) ?? .null
        case "format.pageOf":
            return .string(Format.pageOf(i("page"), pageCount: i("pageCount"), ranges: o["ranges"]))
        case "format.pageOfDetailed":
            return .string(Format.pageOfDetailed(i("page"), pageCount: i("pageCount"), ranges: o["ranges"]))
        case "format.spreadOf":
            return .string(Format.spreadOf(i("left"), i("right"), pageCount: i("pageCount"), ranges: o["ranges"]))
        case "format.chapterLabel":
            let (full, short) = Format.chapterLabel(v.stringValue ?? "")
            return .object(["full": .string(full), "short": .string(short)])
        case "format.epubPosition":
            return .string(Format.epubPosition(chapterShort: o["chapter"]?.stringValue, progression: o["progression"]?.doubleValue ?? 0))
        case "format.ellipsize":
            return .string(Format.ellipsize(s("text"), i("max")))
        // Outline.
        case "outline.current":
            let entries: [OutlineEntry]
            switch s("file").hasSuffix(".pdf") {
            case true: entries = try pdf(s("file")).outline()
            case false: entries = try epub(s("file")).outline()
            }
            let loc = try Locator(json: o["locator"] ?? .null)
            let path = BookOutline.current(entries, at: loc)
            return .object(["path": path.map { .array($0.map(JSONValue.int)) } ?? .null,
                            "title": path.flatMap { BookOutline.entry(entries, at: $0) }.map { .string($0.title) } ?? .null,
                            "chapter": BookOutline.chapter(entries, at: loc).map { .string($0.title) } ?? .null])
        // EPUB.
        case "epub.spine":
            let b = try epub(s("file"))
            return .object(["spine": .array(b.spine.map { .string($0.path) }), "letters": .array(b.letterCounts().map(JSONValue.int)),
                            "obfuscated": .array(b.obfuscated.sorted().map(JSONValue.string))])
        case "epub.outline":
            return .array(try epub(s("file")).outline().map(\.json))
        case "epub.sections":
            return .array(try epub(s("file")).spineSections().map(\.json))
        case "epub.document":
            return documentJSON(try epub(s("file")).document(i("spine")))
        case "epub.locator":
            return try epub(s("file")).locator(spine: i("spine"), bodyOffset: i("offset")).json
        case "epub.resolve":
            return try epub(s("file")).resolve(href: s("href"), base: s("base"))?.json ?? .null
        case "epub.serve":
            guard let (data, type) = try epub(s("file")).serve(path: s("path")) else { return .null }
            let textual = type.hasPrefix("text/") || type.hasSuffix("xml")
            return .object(["mediaType": .string(type),
                            (textual ? "text" : "bytes"): textual ? .string(String(decoding: data, as: UTF8.self)) : .int(data.count)])
        case "epub.selection":
            let d = try epub(s("file")).document(i("spine"))
            guard let r = TextSelection.epubRange(in: d, from: try EPUBPoint(json: o["from"] ?? .null, context: "from"),
                                                  to: try EPUBPoint(json: o["to"] ?? .null, context: "to")) else { return .null }
            return .object(["start": r.start.json, "end": r.end.json, "range": rangeJSON(r.range),
                            "text": .string(TextSelection.substring(d.textMap.text, r.range))])
        case "epub.sanitize":
            let manifest = o["manifest"]?.arrayValue?.compactMap(\.stringValue)
            let d = try EPUBSanitizer.sanitizeForTest(Data(s("xhtml").utf8), href: s("href"), manifest: manifest)
            return .object(["xhtml": .string(String(decoding: d.xhtml, as: UTF8.self)), "blocks": .array(d.blocks.map(JSONValue.string)),
                            "placeholder": .bool(d.placeholder)])
        case "epub.css":
            let manifest = o["manifest"]?.arrayValue?.compactMap(\.stringValue)
            return EPUBSanitizer.sanitizeCSS(s("css"), baseDir: s("baseDir"), manifest: manifest.map(Set.init),
                                             dropOnForeignImport: o["dropOnForeignImport"]?.boolValue ?? false).map(JSONValue.string) ?? .null
        case "epub.progression":
            return .number(EPUBText.progression(letterCounts: ints(o["letters"]), spine: i("spine"), lettersBefore: i("before")))
        // Search.
        case "search.phrase":
            return .array(TermMatcher.phraseRanges(s("text"), terms: SearchQueryBuilder.terms(s("query"))).map(rangeJSON))
        case "search.terms":
            return .array(TermMatcher.allTermRanges(s("text"), terms: SearchQueryBuilder.terms(s("query"))).map(rangeJSON))
        case "search.snippet":
            let (t, m) = TermMatcher.snippet(s("text"), range(o["range"]))
            return .object(["text": .string(t), "match": rangeJSON(m)])
        case "search.place":
            return rangeJSON(InBookSearch.place(s("exact"), at: range(o["range"]), in: s("text")))
        case "search.inBook":
            let (lib, id) = try library(s("file"), indexed: o["indexed"]?.boolValue ?? true)
            return .array(try InBookSearch.run(library: lib, bookId: id, query: s("query"), limit: o["limit"]?.intValue ?? 50).map(\.json))
        default:
            throw LibretaError(.invalid, "función desconocida \(fn)")
        }
    }

    func runFile(_ rel: String) throws {
        let url = ConformanceTests.root.appendingPathComponent(rel)
        let doc = try JSONValue.parse(try Data(contentsOf: url))
        guard var groups = doc.objectValue?["groups"]?.arrayValue else { return XCTFail("\(rel): sin groups") }
        var changed = false
        for gi in groups.indices {
            guard var g = groups[gi].objectValue, let fn = g["fn"]?.stringValue, var cases = g["cases"]?.arrayValue else { continue }
            for ci in cases.indices {
                guard var c = cases[ci].objectValue, let input = c["in"] else { continue }
                let got = Self.eval(fn, input)
                if c["out"] != got {
                    if ConformanceTests.recording { c["out"] = got; cases[ci] = .object(c); changed = true }
                    else { XCTFail("\(rel) \(fn) \(CanonicalJSON.string(input)): esperado \(c["out"].map(CanonicalJSON.string) ?? "—"), obtenido \(CanonicalJSON.string(got))") }
                }
            }
            g["cases"] = .array(cases)
            groups[gi] = .object(g)
        }
        if changed { try ConformanceTests.pretty(.object(["groups": .array(groups)])).write(to: url) }
    }

    func testPDF() throws { try runFile("reader/pdf.json") }
    func testSelection() throws { try runFile("reader/selection.json") }
    func testFormat() throws { try runFile("reader/format.json") }
    func testEPUB() throws { try runFile("reader/epub.json") }
    func testSanitize() throws { try runFile("reader/sanitize.json") }
    func testSearch() throws { try runFile("reader/search.json") }
}

extension EPUBSanitizer {
    /// `sanitize` with a bare manifest (conformance cases without a package).
    static func sanitizeForTest(_ data: Data, href: String, manifest: [String]?) throws -> SanitizedDocument {
        try sanitize(data, href: href, manifest: manifest.map(Set.init))
    }
}
