import XCTest
import CoreGraphics
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// The notes half of the shared corpus, all under `conformance/notes/` (conformance/README.md «Notes»): `pure.json`,
/// `scenarios/annotations.json` (D32), `scenarios/sheets.json` (D34, D38), `libreta/*.libreta` (D40, D41) and
/// `pdf/annotated*.{json,pdf}` (D43).
/// `LECTURAS_RECORD=1 swift test --filter NotesConformanceTests` records missing / changed outputs.
final class NotesConformanceTests: XCTestCase {
    static var root: URL { ConformanceTests.root }
    static var recording: Bool { ConformanceTests.recording }
    static let clock: Int64 = 1_800_000_000_000

    // MARK: pure/notes.json

    static func eval(_ fn: String, _ v: JSONValue) -> JSONValue {
        func f(_ k: String) -> JSONValue? { v.objectValue?[k] }
        func d(_ k: String) -> Double { f(k)?.doubleValue ?? 0 }
        func pt(_ p: (x: Double, y: Double)?) -> JSONValue { p.map { .array([.number($0.x), .number($0.y)]) } ?? .null }
        switch fn {
        case "sticky.iconCenter":
            return pt(StickyLayout.iconCenter(anchor: f("anchor") ?? .null, pageWidth: d("width"), pageHeight: d("height")))
        case "sticky.iconCenters":
            let notes = (f("notes")?.arrayValue ?? []).enumerated().map { i, a in
                StickyNote(id: a["id"]?.stringValue ?? "n\(i)", bookId: "b", anchor: a, position: 1, color: .yellow, text: "", strokes: [],
                           createdAt: a["createdAt"]?.int64Value ?? 0, updatedAt: 0)
            }
            let c = StickyLayout.iconCenters(notes, pageWidth: d("width"), pageHeight: d("height"))
            return .object(Dictionary(uniqueKeysWithValues: c.map { ($0.key, pt($0.value)) }))
        case "sticky.canvasHeight": return .number(StickyLayout.canvasHeight(maxY: v.doubleValue))
        case "notes.sheetSize":
            let r = NotesNotebook.sheetSize(pageWidth: d("width"), pageHeight: d("height"))
            return .object(["width": .number(r.size.width), "height": .number(r.size.height), "scale": .number(r.scale)])
        case "notes.referenceOrigin":
            let rects = (f("elements")?.arrayValue ?? []).compactMap { $0.arrayValue?.compactMap(\.doubleValue) }.filter { $0.count == 4 }
                .map { Rect(x: $0[0], y: $0[1], w: $0[2], h: $0[3]) }
            return pt(LibretaPackage.referenceOrigin(pageWidth: d("width"), pageHeight: d("height"), elementBounds: rects))
        case "notes.notebookId": return .string(NotesNotebook.notebookId(bookSHA256: v.stringValue ?? ""))
        case "notes.referenceText":
            return .string(LibretaPackage.referenceText(bookTitle: f("title")?.stringValue ?? "", label: f("label")?.stringValue ?? ""))
        case "notes.notebook":
            let title = f("title")?.stringValue ?? ""
            return .object(["title": .string(NotesNotebook.title(bookTitle: title)),
                            "cover": NotesNotebook.cover(bookTitle: title, colorId: f("color")?.stringValue).json])
        case "notes.sheetReference":
            let r: SheetReference = f("page") != nil ? .pdf(page: f("page")?.intValue ?? 1, pageLabels: f("pageLabels"))
                : .epub(spine: f("spine")?.intValue ?? 0, chapter: f("chapter")?.stringValue ?? "", progression: d("progression"))
            return .object(["json": r.json, "label": .string(r.label), "position": .number(r.position)])
        case "pdf.userPoint":
            let s = AnnotatedPDF.PageSpace(cropBox: f("cropBox")?.arrayValue?.compactMap(\.doubleValue) ?? [], rotate: f("rotate")?.intValue ?? 0)
            let p = f("point")?.arrayValue?.compactMap(\.doubleValue) ?? [0, 0]
            let u = s.user(p[0], p[1])
            return .array([.number(u.0), .number(u.1)])
        case "pdf.date": return .string(String(decoding: AnnotatedPDF.date(v.int64Value ?? 0).stringBytes ?? Data(), as: UTF8.self))
        default: return .object(["error": .string("unknown function \(fn)")])
        }
    }

    func runGroups(_ rel: String) throws {
        let url = Self.root.appendingPathComponent(rel)
        let doc = try JSONValue.parse(try Data(contentsOf: url))
        guard var groups = doc["groups"]?.arrayValue else { return XCTFail("\(rel): sin groups") }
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
        if changed { try ConformanceTests.pretty(.object(["groups": .array(groups)])).write(to: url) }
    }

    func testPure() throws { try runGroups("notes/pure.json") }

    // MARK: Scenarios (steps with recorded `out`)

    /// `{"steps":[{"op", …, "out"}]}`, one step per line.
    func runScenario(_ rel: String, _ run: (JSONValue) throws -> JSONValue) throws {
        let url = Self.root.appendingPathComponent(rel)
        let doc = try JSONValue.parse(try Data(contentsOf: url))
        guard var steps = doc["steps"]?.arrayValue else { return XCTFail("\(rel): sin steps") }
        var changed = false
        for i in steps.indices {
            guard var s = steps[i].objectValue else { continue }
            let got: JSONValue
            do { got = try run(steps[i]) } catch { got = ConformanceTests.err(error) }
            if s["out"] != got {
                if Self.recording { s["out"] = got; steps[i] = .object(s); changed = true }
                else { XCTFail("\(rel) paso \(i) \(s["op"].map(CanonicalJSON.string) ?? ""): esperado \(s["out"].map(CanonicalJSON.string) ?? "—"), obtenido \(CanonicalJSON.string(got))") }
            }
        }
        if changed {
            let lines = steps.map { "  " + CanonicalJSON.string($0) }.joined(separator: ",\n")
            try Data("{\"steps\": [\n\(lines)\n]}\n".utf8).write(to: url)
        }
    }

    func importBasic(_ t: TempLibrary) throws -> Book {
        let r = Importer.run(t.library, paths: [Self.root.appendingPathComponent("files/basic.pdf")], options: ImportOptions(minimumFreeBytes: 0))
        try Indexer(library: t.library, owner: "test").runAll()
        return try XCTUnwrap(r.first?.book)
    }

    /// D32 on page 1 of `files/basic.pdf`: each step adds a highlight over a UTF-16 range (one gesture) or undoes;
    /// `out` = the page's highlights in listing order `[start, end, color, note]`.
    func testAnnotationsScenario() throws {
        let t = try TempLibrary(clockStart: Self.clock)
        let b = try importBasic(t)
        let pt = try TextSelection.positionedText(library: t.library, bookId: b.id, page: 1)
        let session = try AnnotationSession(library: t.library, bookId: b.id)
        try runScenario("notes/scenarios/annotations.json") { step in
            switch step["op"]?.stringValue {
            case "highlight":
                let r = step["range"]?.arrayValue?.compactMap(\.intValue) ?? [0, 0]
                try session.perform(.highlight) {
                    _ = try Annotations.addHighlight(t.library, bookId: b.id, page: 1, range: r[0]..<r[1],
                                                     color: AnnotationColor(rawValue: step["color"]?.stringValue ?? "") ?? .yellow,
                                                     note: step["note"]?.stringValue ?? "", positioned: pt)
                }
            case "recolor":
                let i = step["index"]?.intValue ?? 0
                let h = try t.library.highlights(bookId: b.id)[i]
                try session.perform(.highlightColor) {
                    _ = try Annotations.updateHighlight(t.library, id: h.id, color: AnnotationColor(rawValue: step["color"]?.stringValue ?? ""), note: nil)
                }
            case "delete":
                let h = try t.library.highlights(bookId: b.id)[step["index"]?.intValue ?? 0]
                try session.perform(.highlightDelete) { try Annotations.deleteHighlight(t.library, id: h.id) }
            case "undo": try session.undo()
            case "redo": try session.redo()
            default: throw LibretaError(.invalid, "op")
            }
            return .array(try t.library.highlights(bookId: b.id).map { h in
                guard case .pdfText(_, let s, let e, _, _, _, _) = h.anchor else { return .null }
                return .array([.int(s), .int(e), .string(h.color.rawValue), .string(h.note)])
            })
        }
    }

    /// D34/D38: sheets created, deleted, restored, purged and broken on purpose, then reconciled. Sheets are named
    /// by creation order (`s0`, `s1`…) since page ids are random; `out` = `{sheets:[[name, label, position]],
    /// order:[names in the notebook], findings:[kinds]}`.
    func testSheetsScenario() throws {
        let t = try TempLibrary(clockStart: Self.clock)
        let b = try importBasic(t)
        let lib = t.library
        var names: [String: String] = [:]
        var ids: [String] = []
        func name(_ id: String) -> String {
            if let n = names[id] { return n }
            let n = "s\(names.count)"; names[id] = n; return n
        }
        func id(_ step: JSONValue) -> String { ids[step["sheet"]?.intValue ?? 0] }
        try runScenario("notes/scenarios/sheets.json") { step in
            var findings: [String] = []
            let store = try lib.notesStore()
            let nb = NotesNotebook.notebookId(bookSHA256: b.sha256)
            switch step["op"]?.stringValue {
            case "create":
                let ref: SheetReference? = step["page"]?.intValue.map { .pdf(page: $0, pageLabels: nil) }
                let s = try NotesNotebook.createSheet(lib, bookId: b.id, reference: ref, text: step["text"]?.stringValue)
                ids.append(s.pageId); _ = name(s.pageId)
            case "delete": try NotesNotebook.deleteSheet(lib, pageId: id(step))
            case "restore": try NotesNotebook.restoreSheet(lib, pageId: id(step))
            case "purge": try NotesNotebook.purgeDeleted(lib)
            case "discardIfEmpty": _ = try NotesNotebook.discardIfEmpty(lib, pageId: id(step))
            case "breakMissingPage": try store.purgePages([id(step)])
            case "breakOrphanPage":
                let p = try store.addPage(notebookId: nb, at: .start)
                ids.append(p.id); _ = name(p.id)
            case "breakOrphanNotebook": _ = try store.createNotebook(title: "suelto")
            case "check": findings = try NotesNotebook.reconcile(lib, repair: false).map(\.kind)
            case "reconcile": findings = try NotesNotebook.reconcile(lib, repair: true).map(\.kind)
            default: throw LibretaError(.invalid, "op")
            }
            let sheets = try lib.sheets(bookId: b.id).map { s -> JSONValue in .array([.string(name(s.pageId)), .string(s.refLabel), .number(s.position)]) }
            let order = (try? store.pages(notebookId: nb).map { JSONValue.string(name($0.id)) }) ?? []
            return .object(["sheets": .array(sheets), "order": .array(order), "findings": .array(findings.map(JSONValue.string)),
                            "notebooks": .int(try store.notebooks(.all).count)])
        }
    }

    // MARK: archives/notes.lecturas → libreta/*.libreta and pdf/annotated.pdf

    /// A library holding `archives/notes.lecturas` (recorded once with random ids, then the source of truth).
    func notesLibrary() throws -> (TempLibrary, Book) {
        let archive = Self.root.appendingPathComponent("notes/archives/notes.lecturas")
        if !FileManager.default.fileExists(atPath: archive.path) {
            guard Self.recording else { throw LibretaError(.notFound, "Falta notes/archives/notes.lecturas (grabá con LECTURAS_RECORD=1)") }
            try recordNotesArchive(archive)
        }
        let t = try TempLibrary(clockStart: Self.clock)
        let r = try LecturasArchive.importArchive(t.library, from: archive)
        return (t, r.book)
    }

    func recordNotesArchive(_ url: URL) throws {
        let t = try TempLibrary(clockStart: 1_700_000_000_000)
        let b = try importBasic(t)
        let lib = t.library
        _ = try Annotations.addHighlight(lib, bookId: b.id, page: 1, text: "Pagina 1", color: .yellow, note: "Título (¡ojo!)")
        _ = try Annotations.addHighlight(lib, bookId: b.id, anchor: .pdfRect(page: 2, rect: [72, 300, 200, 40]), text: "", color: .green)
        _ = try Annotations.addMarkerStrokes(lib, bookId: b.id, page: 2, randomCount: 2, seed: 11)
        _ = try Annotations.addStickyNote(lib, bookId: b.id, page: 1, at: (300, 400), text: "Revisar ecuación", color: .blue)
        let ink = try Annotations.addStickyNote(lib, bookId: b.id, page: 3, at: (580, 100))
        _ = try Annotations.addStickyInk(lib, id: ink.id, strokes: [(0..<12).map { StrokePoint(x: 20 + Double($0) * 12, y: 40 + Double($0 % 3) * 8) }])
        _ = try Annotations.addBookmark(lib, bookId: b.id, locator: .pdf(page: 2, y: nil), name: "Definición")
        _ = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil), text: "Resumen de la página 1", randomStrokes: 2, seed: 5)
        _ = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 3, pageLabels: nil), paper: .cuadriculado, randomStrokes: 3, seed: 6)
        _ = try NotesNotebook.createSheet(lib, bookId: b.id, reference: nil, paper: .liso, text: "Sin referencia")
        _ = try NotesNotebook.createSheet(lib, bookId: b.id, reference: .pdf(page: 4, pageLabels: nil)) // empty: never sent
        try LecturasArchive.export(lib, bookId: b.id, to: url)
    }

    func pin(_ rel: String, _ data: Data) throws {
        let url = Self.root.appendingPathComponent(rel)
        if Self.recording && (try? Data(contentsOf: url)) != data {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            return
        }
        guard let expected = try? Data(contentsOf: url) else { return XCTFail("Falta \(rel) (grabá con LECTURAS_RECORD=1)") }
        XCTAssertEqual(data, expected, "\(rel) no es idéntico byte a byte")
    }

    func testLibretaPackages() throws {
        let (t, b) = try notesLibrary()
        let out = t.root.appendingPathComponent("p.libreta")
        try LibretaPackage.export(t.library, bookId: b.id, scope: .changed, to: out, record: false, channel: .cli)
        try pin("notes/libreta/sheets.libreta", try Data(contentsOf: out))
        let first = try XCTUnwrap(t.library.sheets(bookId: b.id).first)
        try LibretaPackage.export(t.library, bookId: b.id, scope: .copies([first.pageId]), to: out, record: false, channel: .cli)
        try pin("notes/libreta/copy.libreta", try Data(contentsOf: out))
        // Libreta accepts them.
        let libreta = try LibretaStore(home: t.root.appendingPathComponent("libreta"))
        XCTAssertEqual(try libreta.importNotebook(Data(contentsOf: Self.root.appendingPathComponent("notes/libreta/sheets.libreta"))).pageCount, 3)
    }

    func testAnnotatedArchivePDF() throws {
        let (t, b) = try notesLibrary()
        let out = t.root.appendingPathComponent("a.pdf")
        let r = try AnnotatedPDF.write(t.library, bookId: b.id, to: out, includeSheets: true)
        XCTAssertTrue(r.incremental)
        try pin("notes/pdf/annotated-table.pdf", try Data(contentsOf: out))
    }

    // MARK: pdf/annotated.json (other cross-reference kinds)

    /// Each case: a synthetic file of `files/` (generated when recording), annotations inserted with fixed ids and
    /// times, then `AnnotatedPDF.write`; `out` = `{incremental, items, sha256}`; incremental outputs are also pinned
    /// as `pdf/annotated-<name>.pdf`.
    func testAnnotatedCases() throws {
        let url = Self.root.appendingPathComponent("notes/pdf/annotated.json")
        let doc = try JSONValue.parse(try Data(contentsOf: url))
        guard var cases = doc["cases"]?.arrayValue else { return XCTFail("notes/pdf/annotated.json: sin cases") }
        var changed = false
        for i in cases.indices {
            guard var c = cases[i].objectValue, let name = c["name"]?.stringValue, let file = c["file"]?.stringValue else { continue }
            let src = Self.root.appendingPathComponent("notes/files/\(file)")
            if !FileManager.default.fileExists(atPath: src.path) {
                guard Self.recording else { XCTFail("Falta notes/files/\(file)"); continue }
                try NotesPDFFixtures.make(file).write(to: src)
            }
            let t = try TempLibrary(clockStart: Self.clock)
            let r = Importer.run(t.library, paths: [src], options: ImportOptions(minimumFreeBytes: 0))
            let b = try XCTUnwrap(r.first?.book, "\(file): \(r.first?.label ?? "")")
            try insert(t.library, bookId: b.id, cases[i])
            let out = t.root.appendingPathComponent("out.pdf")
            let w = try AnnotatedPDF.write(t.library, bookId: b.id, to: out)
            let data = try Data(contentsOf: out)
            var got: [String: JSONValue] = ["incremental": .bool(w.incremental), "items": .int(w.items)]
            if w.incremental {
                got["sha256"] = .string(w.sha256)
                let index = try PDFObjectIndex.read(data: data)
                XCTAssertTrue(index.verified, "\(name): \(index.problems)")
                got["section"] = .string(index.lastSection.rawValue)
                got["annots"] = .array(index.pages.map { .int($0.annots.count) })
                try pin("notes/pdf/annotated-\(name).pdf", data)
            } else {
                got["pages"] = .int(CGPDFDocument(out as CFURL)?.numberOfPages ?? 0)
            }
            if c["out"] != .object(got) {
                if Self.recording { c["out"] = .object(got); cases[i] = .object(c); changed = true }
                else { XCTFail("notes/pdf/annotated.json \(name): esperado \(c["out"].map(CanonicalJSON.string) ?? "—"), obtenido \(CanonicalJSON.string(.object(got)))") }
            }
        }
        if changed {
            let lines = cases.map { "  " + CanonicalJSON.string($0) }.joined(separator: ",\n")
            try Data("{\"cases\": [\n\(lines)\n]}\n".utf8).write(to: url)
        }
    }

    /// Inserts a case's annotations with their ids and times (`highlights`, `markers`, `stickies`).
    func insert(_ lib: Library, bookId: String, _ c: JSONValue) throws {
        try lib.write {
            for h in c["highlights"]?.arrayValue ?? [] {
                let anchor = try HighlightAnchor(json: h["anchor"] ?? .null)
                let page: Int
                switch anchor { case .pdfText(let p, _, _, _, _, _, _), .pdfRect(let p, _): page = p; default: page = 1 }
                try lib.db.run("INSERT INTO highlights (id, book_id, anchor_json, position, color, text, note, created_at, updated_at) VALUES (?, ?, ?, ?, ?, '', ?, ?, ?)",
                               [h["id"]?.stringValue ?? "", bookId, CanonicalJSON.string(anchor.json), Double(page), h["color"]?.stringValue ?? "yellow",
                                h["note"]?.stringValue ?? "", Self.clock, Self.clock])
            }
            for m in c["markers"]?.arrayValue ?? [] {
                let pts = (m["points"]?.arrayValue ?? []).compactMap { $0.arrayValue?.compactMap(\.doubleValue) }.map { StrokePoint(x: $0[0], y: $0[1]) }
                let style = try Annotations.markerStyle(color: AnnotationColor(rawValue: m["color"]?.stringValue ?? "") ?? .yellow, width: m["width"]?.doubleValue ?? 18)
                let content = try ElementContent.stroke(style, points: pts)
                let bounds = try content.bounds()
                try lib.db.run("""
                    INSERT INTO marker_strokes (id, book_id, anchor_json, position, data_json, stroke_blob, min_x, min_y, max_x, max_y, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [m["id"]?.stringValue ?? "", bookId, CanonicalJSON.string(.object(["kind": .string("pdf"), "page": m["page"] ?? .int(1)])),
                          m["page"]?.doubleValue ?? 1, CanonicalJSON.string(style.json), content.strokeBlob ?? Data(),
                          bounds.minX, bounds.minY, bounds.maxX, bounds.maxY, Self.clock, Self.clock])
            }
            for s in c["stickies"]?.arrayValue ?? [] {
                let anchor: JSONValue = .object(["kind": .string("pdf"), "page": s["page"] ?? .int(1), "x": s["x"] ?? .int(0), "y": s["y"] ?? .int(0),
                                                 "pinned": s["pinned"] ?? .bool(false)])
                try lib.db.run("INSERT INTO sticky_notes (id, book_id, anchor_json, position, color, text, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                               [s["id"]?.stringValue ?? "", bookId, CanonicalJSON.string(anchor), s["page"]?.doubleValue ?? 1,
                                s["color"]?.stringValue ?? "yellow", s["text"]?.stringValue ?? "", Self.clock, Self.clock])
            }
        }
    }
}

/// Synthetic PDFs for `pdf/annotated.json`: one cross-reference kind each (written once into `conformance/files/`).
enum NotesPDFFixtures {
    static func content(_ text: String) -> Data {
        let ops = "BT /F1 14 Tf 72 700 Td (\(text)) Tj ET"
        return Data("<< /Length \(ops.utf8.count) >>\nstream\n\(ops)\nendstream".utf8)
    }

    static func zlib(_ d: Data) -> Data {
        let raw = (try? (d as NSData).compressed(using: .zlib)) as Data? ?? Data()
        var a: UInt32 = 1, b: UInt32 = 0
        for x in d { a = (a + UInt32(x)) % 65_521; b = (b + a) % 65_521 }
        var adler = ((b << 16) | a).bigEndian
        return Data([0x78, 0x9C]) + raw + Data(bytes: &adler, count: 4)
    }

    /// Objects 1…n as `n 0 obj … endobj` bodies; returns the bytes and offsets.
    static func body(_ objects: [Int: Data], skip: Set<Int> = []) -> (Data, [Int: Int]) {
        var out = Data("%PDF-1.7\n%\u{E2}\u{E3}\n".utf8)
        var offsets: [Int: Int] = [:]
        for n in objects.keys.sorted() where !skip.contains(n) {
            offsets[n] = out.count
            out.append(Data("\(n) 0 obj\n".utf8)); out.append(objects[n]!); out.append(Data("\nendobj\n".utf8))
        }
        return (out, offsets)
    }

    static func xrefStream(_ out: inout Data, offsets: [Int: Int], compressed: [Int: (stm: Int, index: Int)] = [:], number: Int, size: Int,
                           extra: String, prev: Int? = nil) {
        let at = out.count
        var rows = Data()
        for n in 0..<size {
            if n == number { rows.append(1); rows.append(contentsOf: be(at, 4)); rows.append(contentsOf: [0, 0]) }
            else if let o = offsets[n] { rows.append(1); rows.append(contentsOf: be(o, 4)); rows.append(contentsOf: [0, 0]) }
            else if let c = compressed[n] { rows.append(2); rows.append(contentsOf: be(c.stm, 4)); rows.append(contentsOf: be(c.index, 2)) }
            else { rows.append(0); rows.append(contentsOf: be(0, 4)); rows.append(contentsOf: n == 0 ? [255, 255] : [0, 0]) }
        }
        let z = zlib(rows)
        out.append(Data("\(number) 0 obj\n<< /Type /XRef /Size \(size) /W [1 4 2] /Filter /FlateDecode /Length \(z.count) \(extra)\(prev.map { " /Prev \($0)" } ?? "") >>\nstream\n".utf8))
        out.append(z); out.append(Data("\nendstream\nendobj\nstartxref\n\(at)\n%%EOF\n".utf8))
    }

    static func be(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).reversed().map { UInt8(v >> ($0 * 8) & 255) } }

    static func table(_ out: inout Data, offsets: [Int: Int], size: Int, trailer: String) {
        let at = out.count
        var x = "xref\n0 \(size)\n0000000000 65535 f\r\n"
        for n in 1..<size { x += offsets[n].map { String(format: "%010d 00000 n\r\n", $0) } ?? "0000000000 00000 f\r\n" }
        out.append(Data((x + "trailer\n<< /Size \(size) \(trailer) >>\nstartxref\n\(at)\n%%EOF\n").utf8))
    }

    static let font = Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8)

    static func make(_ file: String) throws -> Data {
        switch file {
        case "stream.pdf":
            // Classic objects, xref stream, /ID present.
            let objs: [Int: Data] = [1: Data("<< /Type /Catalog /Pages 2 0 R >>".utf8), 2: Data("<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 2 /MediaBox [0 0 400 500] >>".utf8),
                                     3: Data("<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>".utf8),
                                     4: content("Flujo uno"), 5: font,
                                     6: Data("<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Resources << /Font << /F1 5 0 R >> >> /Rotate 90 >>".utf8),
                                     7: content("Flujo dos")]
            var (out, offsets) = body(objs)
            xrefStream(&out, offsets: offsets, number: 8, size: 9, extra: "/Root 1 0 R /ID [<00112233445566778899AABBCCDDEEFF> <00112233445566778899AABBCCDDEEFF>]")
            return out
        case "objstm.pdf":
            // Page dictionaries inside an object stream; xref stream; an existing annotation through an indirect /Annots.
            let p3 = "<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> /Annots 9 0 R >>"
            let p6 = "<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Resources << /Font << /F1 5 0 R >> >> /CropBox [20 30 380 470] >>"
            let header = "3 0 6 \(p3.utf8.count + 1) "
            let stm = zlib(Data((header + p3 + " " + p6).utf8))
            var objs: [Int: Data] = [1: Data("<< /Type /Catalog /Pages 2 0 R >>".utf8), 2: Data("<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 2 /MediaBox [0 0 400 500] >>".utf8),
                                     4: content("Objetos uno"), 5: font, 7: content("Objetos dos"),
                                     9: Data("[10 0 R]".utf8),
                                     10: Data("<< /Type /Annot /Subtype /Text /Rect [10 10 30 30] /Contents (existente) >>".utf8)]
            var s = Data("<< /Type /ObjStm /N 2 /First \(header.utf8.count) /Filter /FlateDecode /Length \(stm.count) >>\nstream\n".utf8)
            s.append(stm); s.append(Data("\nendstream".utf8))
            objs[8] = s
            var (out, offsets) = body(objs)
            xrefStream(&out, offsets: offsets, compressed: [3: (8, 0), 6: (8, 1)], number: 11, size: 12, extra: "/Root 1 0 R")
            return out
        case "hybrid.pdf":
            // A classic file plus an update whose trailer has /XRefStm (a hybrid-reference file), page with /Rotate 180.
            let objs: [Int: Data] = [1: Data("<< /Type /Catalog /Pages 2 0 R >>".utf8), 2: Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
                                     3: Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>".utf8),
                                     4: content("Hibrido"), 5: font]
            var (out, offsets) = body(objs)
            let first = out.count
            table(&out, offsets: offsets, size: 6, trailer: "/Root 1 0 R")
            let o3 = out.count
            out.append(Data("3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> /Rotate 180 >>\nendobj\n".utf8))
            let stmAt = out.count
            var rows = Data([1]); rows.append(contentsOf: be(o3, 4)); rows.append(contentsOf: [0, 0])
            out.append(Data("6 0 obj\n<< /Type /XRef /Size 7 /W [1 4 2] /Index [3 1] /Length \(rows.count) >>\nstream\n".utf8))
            out.append(rows); out.append(Data("\nendstream\nendobj\n".utf8))
            let at = out.count
            out.append(Data("xref\n0 1\n0000000000 65535 f\r\n3 1\n\(String(format: "%010d", o3)) 00000 n\r\n6 1\n\(String(format: "%010d", stmAt)) 00000 n\r\n".utf8))
            out.append(Data("trailer\n<< /Size 7 /Root 1 0 R /Prev \(first) /XRefStm \(stmAt) >>\nstartxref\n\(at)\n%%EOF\n".utf8))
            return out
        case "broken.pdf":
            // Valid structure, offsets shifted: readers repair it, A10 reports it not verified → redraw.
            var d = Fixtures.pdf(pages: Fixtures.textPages(2))
            d.insert(contentsOf: Array("% offsets shifted\n".utf8), at: 9)
            return d
        default:
            throw LibretaError(.notFound, file)
        }
    }
}
