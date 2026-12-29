import XCTest
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// The Swift conformance runner (conformance/README.md): every `pure/*.json` and `covers/*.json` group is evaluated
/// with the core and compared with its recorded `out`; `archives/basic.lecturas` is imported (ids kept) and exported
/// again byte for byte. `LECTURAS_RECORD=1 swift test --filter ConformanceTests` records missing / changed outputs
/// (review the diff; never re-record to make another core pass).
final class ConformanceTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("conformance")
    static var recording: Bool { ProcessInfo.processInfo.environment["LECTURAS_RECORD"] == "1" }

    static func err(_ e: Error) -> JSONValue {
        .object(["error": .string((e as? LibretaError)?.code.rawValue ?? "unknown")])
    }

    static func eval(_ fn: String, _ v: JSONValue) -> JSONValue {
        func s() -> String { v.stringValue ?? "" }
        func field(_ k: String) -> JSONValue? { v.objectValue?[k] }
        do {
            switch fn {
            case "textkey.lower": return .string(TextKey.lower(s()))
            case "textkey.coverTitleKey": return .string(TextKey.coverTitleKey(s()))
            case "textkey.fileNameKey": return .string(TextKey.fileNameKey(s()))
            case "tag.clean": return .string(try TagRules.sanitize(s()))
            case "tag.key": return .string(TagRules.key(s()))
            case "author.split": return .array(AuthorList.split(s()).map(JSONValue.string))
            case "author.isJunk": return .bool(AuthorList.isJunk(field("author")?.stringValue ?? "", creator: field("creator")?.stringValue))
            case "filename.parse":
                let r = FilenameParser.parse(s())
                return .object(["title": .string(r.title), "author": .optionalString(r.author), "year": .optionalInt(r.year)])
            case "filename.build":
                return .string(FileNaming.name(author: field("author")?.stringValue ?? "", title: field("title")?.stringValue ?? "",
                                               year: field("year")?.intValue, ext: field("ext")?.stringValue ?? ""))
            case "isbn.normalize": return .optionalString(ISBN.normalize(s()))
            case "isbn.valid": return .bool(ISBN.isValid(s()))
            case "isbn.twins": return .array(ISBN.twins(s()).map(JSONValue.string))
            case "isbn.find": return .optionalString(ISBN.find(in: s()))
            case "isbn.forEdit":
                let r = try ISBN.forEdit(s())
                return .object(["isbn": .string(r.isbn), "warning": .optionalString(r.warning)])
            case "metadata.language": return .string(MetadataRules.language(s()))
            case "metadata.yearIn": return .optionalInt(MetadataRules.year(in: s()))
            case "length.bucket": return .string(LengthBucket(pages: v.intValue ?? 0).rawValue)
            case "cover.colorIndex": return .int(CoverPalette.automaticIndex(title: s()))
            case "cover.looksLikeCover":
                return .bool(CoverRules.looksLikeCover(letters: field("letters")?.intValue ?? 0, largestImageCoverage: field("coverage")?.doubleValue ?? 0,
                                                       ink: field("ink")?.doubleValue ?? 0))
            case "pdf.coverFacts":
                // pdf/facts.json: the import cover step on a synthetic first page (Importer.preparePDF): page facts,
                // the ink of the page drawn small (always measured here, so the Kotlin runner can use it), the decision.
                let url = Self.root.appendingPathComponent("pdf/" + s())
                let doc = try PDFImporter.open(url: url, limits: Importer.pdfLimits)
                let facts = PDFPageFacts.facts(document: doc, pageIndex: 0)
                let needsInk = CoverRules.needsInk(letters: facts.letters, largestImageCoverage: facts.largestImageCoverage)
                let ink = CGPageRasterizer().render(document: doc, pageIndex: 0, height: CoverRules.inkProbePixels).map(CoverRules.inkCoverage) ?? 0
                return .object(["letters": .int(facts.letters), "coverage": .number(facts.largestImageCoverage), "needsInk": .bool(needsInk),
                                "ink": .number(ink),
                                "cover": .bool(CoverRules.looksLikeCover(letters: facts.letters, largestImageCoverage: facts.largestImageCoverage,
                                                                         ink: needsInk ? ink : 0))])
            case "metadata.completed":
                let m = BookMetadata(title: field("title")?.stringValue ?? "", author: field("author")?.stringValue ?? "",
                                     year: field("year")?.intValue).completed(fileName: field("fileName")?.stringValue ?? "")
                return m.json
            case "tint.background": return .string(FocusTint.background(s()))
            case "format.number": return .string(Format.number(v.intValue ?? 0))
            case "format.batchHeader":
                return .string(Format.batchHeader(files: field("files")?.intValue ?? 0, added: field("added")?.intValue ?? 0,
                                                  skipped: field("skipped")?.intValue ?? 0, failed: field("failed")?.intValue ?? 0,
                                                  rejected: field("rejected")?.intValue ?? 0))
            case "search.ftsQuery":
                let parsed = SearchQueryBuilder.parse(s())
                let terms = parsed.terms
                let quoted = SearchQueryBuilder.quoted(parsed)
                return .object(["terms": .array(terms.map(JSONValue.string)), "all": .optionalString(quoted ?? SearchQueryBuilder.allTerms(terms)),
                                "phrase": .optionalString(quoted == nil ? SearchQueryBuilder.phrase(terms) : nil),
                                "text": .bool(SearchQueryBuilder.searchesText(parsed))])
            case "metadata.pdfAuthor":
                return .string(PDFBookMetadata.author(info: field("info")?.stringValue, creator: field("creator")?.stringValue,
                                                      xmp: field("xmp")?.arrayValue?.compactMap(\.stringValue) ?? []))
            case "metadata.authorClean": return .string(MetadataRules.cleanAuthor(s()))
            case "epub.authorNames": return .array(EPUBAuthors.names(s()).map(JSONValue.string))
            case "locator.parse": return try Locator(json: v).json
            case "cover.hyphenation":
                let clusters = CoverClusters.split(s())
                let breaks = SpanishHyphenation.breaks(clusters)
                var parts: [String] = []
                var last = 0
                for b in breaks + [clusters.count] { parts.append(clusters[last..<b].joined()); last = b }
                return .string(parts.joined(separator: "-"))
            case "cover.layout":
                let variant = CoverLayout.Variant(rawValue: field("variant")?.stringValue ?? "full") ?? .full
                return CoverLayout.make(title: field("title")?.stringValue ?? "", author: field("author")?.stringValue ?? "",
                                        showAuthor: field("showAuthor")?.boolValue ?? true, colorId: field("color")?.stringValue,
                                        variant: variant).json
            case "shelf.spine":
                return ShelfLayout.spine(title: field("title")?.stringValue ?? "", pageCount: field("pages")?.intValue ?? 0,
                                         coverColor: field("color")?.stringValue ?? "", scale: field("scale")?.doubleValue ?? 1).json
            case "shelf.rows":
                let books = (field("books")?.arrayValue ?? []).enumerated().map { i, b in
                    ShelfLayout.Book(id: b.objectValue?["id"]?.stringValue ?? "b\(i)", title: b.objectValue?["title"]?.stringValue ?? "",
                                     pageCount: b.objectValue?["pages"]?.intValue ?? 0, coverColor: b.objectValue?["color"]?.stringValue ?? "")
                }
                let width = field("width")?.doubleValue ?? 0
                let metrics: ShelfLayout.Metrics = field("metrics")?.stringValue == "compact" ? .compact
                    : field("metrics")?.stringValue == "regular" ? .regular : .forWidth(width)
                return .array(ShelfLayout.rows(books, width: width, metrics: metrics, featured: field("featured")?.boolValue ?? false).map(\.json))
            default: return .object(["error": .string("unknown function \(fn)")])
            }
        } catch { return err(error) }
    }

    func runFile(_ rel: String) throws {
        let url = Self.root.appendingPathComponent(rel)
        let doc = try JSONValue.parse(try Data(contentsOf: url))
        guard var groups = doc.objectValue?["groups"]?.arrayValue else { return XCTFail("\(rel): sin groups") }
        var changed = false
        for gi in groups.indices {
            guard var g = groups[gi].objectValue, let fn = g["fn"]?.stringValue, var cases = g["cases"]?.arrayValue else { continue }
            for ci in cases.indices {
                guard var c = cases[ci].objectValue, let input = c["in"] else { continue }
                let got = Self.eval(fn, input)
                if c["out"] != got {
                    if Self.recording { c["out"] = got; cases[ci] = .object(c); changed = true }
                    else { XCTFail("\(rel) \(fn) \(CanonicalJSON.string(input)): esperado \(c["out"].map(CanonicalJSON.string) ?? "—"), obtenido \(CanonicalJSON.string(got))") }
                }
            }
            g["cases"] = .array(cases)
            groups[gi] = .object(g)
        }
        if changed {
            try Self.pretty(.object(["groups": .array(groups)])).write(to: url)
        }
    }

    /// One case per line, stable key order (the same layout the Kotlin runner reads).
    static func pretty(_ doc: JSONValue) -> Data {
        var out = "{\"groups\": [\n"
        let groups = doc.objectValue?["groups"]?.arrayValue ?? []
        for (gi, g) in groups.enumerated() {
            let fn = g.objectValue?["fn"]?.stringValue ?? ""
            out += " {\"fn\": \(CanonicalJSON.string(.string(fn))), \"cases\": [\n"
            let cases = g.objectValue?["cases"]?.arrayValue ?? []
            for (ci, c) in cases.enumerated() {
                out += "  " + CanonicalJSON.string(c) + (ci < cases.count - 1 ? ",\n" : "\n")
            }
            out += " ]}" + (gi < groups.count - 1 ? ",\n" : "\n")
        }
        return Data((out + "]}\n").utf8)
    }

    func testPure() throws {
        let dir = Self.root.appendingPathComponent("pure")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertFalse(files.isEmpty)
        for f in files { try runFile("pure/" + f) }
    }

    func testCovers() throws {
        try runFile("covers/hash.json")
        try runFile("covers/layout.json")
        try runFile("pdf/facts.json")
    }

    /// `schema.json`: every table, index, trigger and virtual table of a fresh library (sqlite_master, by name) plus
    /// `user_version` and the built-in categories.
    func testSchema() throws {
        let t = try TempLibrary()
        let rows = try t.library.db.query("SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY name")
        let objects: [JSONValue] = rows.map { r in
            let sql = (r.string("sql") ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            return .object(["type": .string(r.string("type") ?? ""), "name": .string(r.string("name") ?? ""), "sql": .string(sql)])
        }
        let cats: [JSONValue] = try t.library.db.query("SELECT id, name, name_key, builtin, sort_key FROM categories ORDER BY sort_key").map { r in
            .object(["id": .string(r.string("id") ?? ""), "name": .string(r.string("name") ?? ""), "nameKey": .string(r.string("name_key") ?? ""),
                     "builtin": .string(r.string("builtin") ?? ""), "sortKey": .string(r.string("sort_key") ?? "")])
        }
        let doc: JSONValue = .object(["userVersion": .int(t.library.schemaVersion), "objects": .array(objects), "categories": .array(cats)])
        var text = "{\"userVersion\": \(t.library.schemaVersion),\n \"objects\": [\n"
        text += objects.map { "  " + CanonicalJSON.string($0) }.joined(separator: ",\n") + "\n ],\n \"categories\": [\n"
        text += cats.map { "  " + CanonicalJSON.string($0) }.joined(separator: ",\n") + "\n ]\n}\n"
        let url = Self.root.appendingPathComponent("schema.json")
        if Self.recording { try Data(text.utf8).write(to: url); return }
        let stored = try JSONValue.parse(try Data(contentsOf: url))
        XCTAssertEqual(CanonicalJSON.string(stored), CanonicalJSON.string(doc), "el esquema cambió: agregá una migración y grabá schema.json")
    }

    /// `archives/basic.lecturas`: imported into an empty library (ids kept) and exported again, byte-identical.
    func testArchive() throws {
        let archive = Self.root.appendingPathComponent("archives/basic.lecturas")
        if Self.recording || !FileManager.default.fileExists(atPath: archive.path) {
            guard Self.recording else { return XCTFail("Falta archives/basic.lecturas (grabá con LECTURAS_RECORD=1)") }
            try recordArchive(archive)
        }
        let t = try TempLibrary(clockStart: 1_800_000_000_000)
        let r = try LecturasArchive.importArchive(t.library, from: archive)
        XCTAssertEqual(r.book.id, "basicbkbasicbk22")
        let again = t.root.appendingPathComponent("again.lecturas")
        try LecturasArchive.export(t.library, bookId: r.book.id, to: again)
        XCTAssertEqual(try Data(contentsOf: again), try Data(contentsOf: archive), "la exportación no es idéntica byte a byte")
    }

    func recordArchive(_ archive: URL) throws {
        let pdfURL = Self.root.appendingPathComponent("files/basic.pdf")
        if !FileManager.default.fileExists(atPath: pdfURL.path) {
            try Fixtures.pdf(pages: Fixtures.textPages(4, extra: [2: "ISBN 978-84-376-0494-7"]), title: "Libro básico",
                             author: "Ana López; Bea Paz").write(to: pdfURL)
        }
        let t = try TempLibrary(clockStart: 1_700_000_000_000)
        let r = Importer.run(t.library, paths: [pdfURL], options: ImportOptions(minimumFreeBytes: 0))
        let old = try XCTUnwrap(r.first?.book?.id)
        let id = "basicbkbasicbk22"
        try t.library.db.run("PRAGMA foreign_keys = OFF")
        try t.library.db.run("UPDATE books SET id = ? WHERE id = ?", [id, old])
        try t.library.db.run("UPDATE meta_fts SET book_id = ? WHERE book_id = ?", [id, old])
        try t.library.db.run("PRAGMA foreign_keys = ON")
        var e = BookEdit(); e.addTags = ["Matemática", "Año"]; e.year = .some(2001)
        _ = try t.library.edit(id, e)
        try t.library.setProgress(id, locator: .pdf(page: 3, y: 0))
        try t.library.db.run("""
            INSERT INTO bookmarks (id, book_id, locator_json, position, name, created_at, updated_at)
            VALUES ('bmbasicbmbasic22', ?, '{"kind":"pdf","page":2,"y":0.25}', 2.01, 'Definición', 1700000000100, 1700000000100)
            """, [id])
        try t.library.db.run("""
            INSERT INTO highlights (id, book_id, anchor_json, position, color, text, note, created_at, updated_at)
            VALUES ('hgbasichgbasic22', ?, '{"kind":"pdf-rect","page":1,"rect":[50,60,200,20]}', 1.07, 'green', '', 'ver', 1700000000200, 1700000000200)
            """, [id])
        try LecturasArchive.export(t.library, bookId: id, to: archive)
    }

    /// `hostile/`: every file (scripts/corpus/make-hostile.py) imported into its own empty library — `.lecturas`
    /// through the archive import — within the time budget; the outcome is compared with `hostile/expected.json`
    /// (`{"cases":[{"file","out":{"status","label","error"}}]}`, one case per line). Nothing is written outside the
    /// library and `check` finds nothing afterwards.
    func testHostile() throws {
        let dir = Self.root.appendingPathComponent("hostile")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != "expected.json" && !$0.hasPrefix(".") }.sorted()
        XCTAssertFalse(files.isEmpty)
        let budget = 20.0  // seconds per file, debug build (the release CLI takes well under 2 s for any of them)
        var cases: [JSONValue] = []
        for name in files {
            let t = try TempLibrary()
            let url = dir.appendingPathComponent(name)
            let start = Date()
            var out: [String: JSONValue] = [:]
            if name.hasSuffix(".lecturas") {
                do {
                    let r = try LecturasArchive.importArchive(t.library, from: url)
                    out["status"] = .string("added"); out["title"] = .string(r.book.title)
                } catch {
                    out["status"] = .string("failed"); out["error"] = Self.err(error).objectValue?["error"]
                    out["label"] = .string((error as? LibretaError)?.message ?? "\(error)")
                }
            } else {
                let r = try XCTUnwrap(t.add([url]).first)
                var done = r
                if let id = r.book?.id { done.book = try t.library.book(id: id) }
                out["status"] = .string(done.status.rawValue); out["label"] = .string(done.label)
                if let e = done.error { out["error"] = .string(e.code.rawValue) }
            }
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertLessThan(elapsed, budget, "\(name): \(elapsed) s")
            XCTAssertEqual(try t.library.check().map(\.kind), [], name)
            for escaped in ["evil.txt", "evil.pdf"] {
                XCTAssertFalse(FileManager.default.fileExists(atPath: t.root.appendingPathComponent(escaped).path), name)
                XCTAssertFalse(FileManager.default.fileExists(atPath: t.root.deletingLastPathComponent().appendingPathComponent(escaped).path), name)
            }
            cases.append(.object(["file": .string(name), "out": .object(out)]))
        }
        let url = dir.appendingPathComponent("expected.json")
        let text = "{\"cases\": [\n" + cases.map { "  " + CanonicalJSON.string($0) }.joined(separator: ",\n") + "\n]}\n"
        if Self.recording { try Data(text.utf8).write(to: url); return }
        let stored = try JSONValue.parse(try Data(contentsOf: url))
        let want = Dictionary(uniqueKeysWithValues: (stored.objectValue?["cases"]?.arrayValue ?? []).map {
            ($0.objectValue?["file"]?.stringValue ?? "", CanonicalJSON.string($0.objectValue?["out"] ?? .null)) })
        XCTAssertEqual(Set(want.keys), Set(files), "hostile/: archivos sin grabar (LECTURAS_RECORD=1)")
        for c in cases {
            let f = c.objectValue?["file"]?.stringValue ?? ""
            XCTAssertEqual(CanonicalJSON.string(c.objectValue?["out"] ?? .null), want[f], f)
        }
    }
}
