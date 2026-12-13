import XCTest
import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// A10–A13 of docs/SPEC.md «Core additions for Lecturas» (Swift side): `exportPages(append:)`, the import id
/// policies, `appendPages`, `purgePages` / `purgeNotebook`, `.elementsOnly` operation-log sessions and the PDF
/// object index + writer. `exportNotebook` output is unchanged (its goldens run in `ConformanceTests`).
final class LecturasSenderTests: LibretaTestCase {

    // MARK: A11 — exportPages + append

    func testExportPagesWithAppend() throws {
        let n = try makeNotebook("Notas — Física")
        let p1 = try firstPage(n)
        let p2 = try store.addPage(notebookId: n.id)
        let p3 = try store.addPage(notebookId: n.id)
        _ = try store.addElement(try stroke(), pageId: p1.id)
        _ = try store.addElement(text("hola"), pageId: p3.id)
        let append = ArchiveAppend(notebookKey: "lecturas-book:abc", title: "Notas — Física", source: "Lecturas",
                                   items: [.init(pageId: p1.id, key: "sheet:\(p1.id):0123456789abcdef"),
                                           .init(pageId: p3.id, key: "sheet:\(p3.id):fedcba9876543210")])
        let data = try store.exportPages(notebookId: n.id, pageIds: [p3.id, p1.id], append: append)
        let json = try JSONValue.parse(data)
        XCTAssertEqual(json["append"], append.json)
        XCTAssertEqual(json["pages"]?.arrayValue?.map { $0["id"]?.stringValue }, [p1.id, p3.id])
        XCTAssertEqual(json["elements"]?.arrayValue?.count, 2)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).hasPrefix("{\"append\":"))
        XCTAssertEqual(data, CanonicalJSON.data(json), "canónico")
        // Without append and with every page it is exactly exportNotebook.
        XCTAssertEqual(try store.exportPages(notebookId: n.id, pageIds: [p1.id, p2.id, p3.id]), try store.exportNotebook(n.id))
        // Importers ignore append (an old Libreta imports it as a new notebook).
        let imported = try store.importNotebook(data)
        XCTAssertEqual(imported.pageCount, 2)
        XCTAssertEqual(imported.notebook.title, "Notas — Física")
    }

    func testAppendValidation() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        func expect(_ a: ArchiveAppend, _ message: String) {
            XCTAssertThrowsError(try store.exportPages(notebookId: n.id, pageIds: [p.id], append: a)) { e in
                XCTAssertEqual((e as? LibretaError)?.message, "El archivo .libreta no es válido: \(message)")
            }
        }
        let item = ArchiveAppend.Item(pageId: p.id, key: "sheet:1")
        expect(ArchiveAppend(notebookKey: "bad key", title: "t", source: "Lecturas", items: [item]), "append.notebookKey no es válido")
        expect(ArchiveAppend(notebookKey: String(repeating: "a", count: 201), title: "t", source: "Lecturas", items: [item]),
               "append.notebookKey no es válido")
        expect(ArchiveAppend(notebookKey: "k", title: "t", source: "", items: [item]), "append.source no es válido")
        expect(ArchiveAppend(notebookKey: "k", title: "t", source: "Lecturas", items: []), "append.items no coincide con las páginas del archivo")
        expect(ArchiveAppend(notebookKey: "k", title: "t", source: "Lecturas", items: [.init(pageId: p.id, key: "ñ")]),
               "append.items[0].key no es válida")
        let p2 = try store.addPage(notebookId: n.id)
        XCTAssertThrowsError(try store.exportPages(notebookId: n.id, pageIds: [p.id, p2.id], append: ArchiveAppend(
            notebookKey: "k", title: "t", source: "L", items: [.init(pageId: p.id, key: "a"), .init(pageId: p2.id, key: "a")]))) { e in
            XCTAssertEqual((e as? LibretaError)?.message, "El archivo .libreta no es válido: append.items tiene claves repetidas")
        }
        XCTAssertThrowsError(try store.exportPages(notebookId: n.id, pageIds: ["zzzzzzzzzzzzzzzz"])) { e in
            XCTAssertEqual((e as? LibretaError)?.code, .notFound)
        }
        let parsed = try ArchiveAppend(json: ArchiveAppend(notebookKey: "k", title: "t", source: "L", items: [item]).json)
        XCTAssertEqual(parsed.items, [item])
    }

    // MARK: A11 — id policies and appendPages

    func testKeepWhenFree() throws {
        let n = try makeNotebook("Original")
        let p = try firstPage(n)
        let e = try store.addElement(try stroke(), pageId: p.id)
        let data = try store.exportNotebook(n.id)
        // Into another library: every id kept, timestamps kept.
        let otherHome = home.appendingPathComponent("other")
        let other = try LibretaStore(home: otherHome, clock: clock.clock)
        let r = try other.importNotebook(data, idPolicy: .keepWhenFree)
        XCTAssertEqual(r.notebook.id, n.id)
        XCTAssertEqual(r.idMap[p.id], p.id)
        XCTAssertEqual(r.idMap[e.id], e.id)
        XCTAssertEqual(try other.exportNotebook(n.id), data, "ids y fechas conservados")
        // Into the same library: everything is taken, so everything is new.
        let again = try store.importNotebook(data, idPolicy: .keepWhenFree)
        XCTAssertNotEqual(again.notebook.id, n.id)
        XCTAssertNotEqual(again.idMap[p.id], p.id)
        XCTAssertNotEqual(again.idMap[e.id], e.id)
        try assertIntegrity()
        try assertIntegrity(other)
    }

    func testAppendPages() throws {
        let source = try makeNotebook("Fuente")
        let sp = try firstPage(source)
        _ = try store.addElement(text("buscame"), pageId: sp.id)
        let sp2 = try store.addPage(notebookId: source.id)
        _ = try store.addElement(try stroke(), pageId: sp2.id)
        let data = try store.exportNotebook(source.id)

        let target = try makeNotebook("Destino")
        let tp = try firstPage(target)
        let trashed = try store.addPage(notebookId: target.id)
        try store.deletePages([trashed.id])
        let before = try store.notebooks().count
        let map = try store.appendPages(fromArchive: data, into: target.id, idPolicy: .fresh)
        XCTAssertEqual(try store.notebooks().count, before, "sin libreta intermedia")
        let pages = try store.pages(notebookId: target.id)
        XCTAssertEqual(pages.count, 3)
        XCTAssertEqual(pages[0].id, tp.id)
        XCTAssertEqual(pages[1].id, map[sp.id])
        XCTAssertEqual(pages[2].id, map[sp2.id])
        XCTAssertGreaterThan(pages[1].sortKey, trashed.sortKey, "después de toda página, también las de la Papelera")
        XCTAssertEqual(try store.elements(pageId: pages[1].id).count, 1)
        let hits = try store.search("buscame").filter { $0.notebookId == target.id }
        XCTAssertEqual(hits.map(\.pageId), [pages[1].id], "el texto se busca en su nueva libreta")
        try assertIntegrity()
    }

    // MARK: A12

    func testPurge() throws {
        let n = try makeNotebook()
        let p1 = try firstPage(n)
        let p2 = try store.addPage(notebookId: n.id)
        _ = try store.addElement(text("borrame"), pageId: p2.id)
        XCTAssertThrowsError(try store.purgePages([p1.id, p2.id])) { e in
            XCTAssertEqual((e as? LibretaError)?.message, "Una libreta necesita al menos una página")
        }
        try store.purgePages([p2.id])
        XCTAssertNil(try store.page(p2.id))
        XCTAssertTrue(try store.search("borrame").isEmpty)
        XCTAssertTrue(try store.trash().pages.isEmpty, "sin Papelera")
        try store.purgeNotebook(n.id)
        XCTAssertNil(try store.notebook(n.id))
        XCTAssertNil(try store.page(p1.id))
        XCTAssertTrue(try store.trash().notebooks.isEmpty)
        XCTAssertThrowsError(try store.purgeNotebook(n.id))
        try assertIntegrity()
    }

    // MARK: A13

    func testElementsOnlyScope() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        _ = try store.addPage(notebookId: n.id)
        let log = try OperationLog(store: store, notebookId: n.id, sessionId: "lecturas-mac", scope: .elementsOnly)
        XCTAssertEqual(log.scope, .elementsOnly)
        let e = try log.addElements([try stroke()], pageId: p.id)
        XCTAssertEqual(e.count, 1)
        try log.setPaper(PaperChange(template: .grid5), pageIds: [p.id])
        XCTAssertEqual(try store.requirePage(p.id).paper.template, .grid5)
        try log.undo()
        XCTAssertEqual(try store.requirePage(p.id).paper.template, PaperSpec.default.template)
        for refused in [{ _ = try log.addPage() }, { try log.deletePages([p.id]) },
                        { try log.movePages([p.id], to: .end) }, { _ = try log.duplicatePage(p.id) }] {
            XCTAssertThrowsError(try refused()) { e in XCTAssertEqual((e as? LibretaError)?.message, OperationLog.pageOperationRefused) }
        }
        XCTAssertEqual(try store.pageCount(notebookId: n.id), 2, "nada cambió")
        XCTAssertEqual(try store.pages(notebookId: n.id).first?.id, p.id)
        try log.undo()
        XCTAssertEqual(try store.elementCount(pageId: p.id), 0)
        // The default scope is unchanged.
        XCTAssertEqual(try OperationLog(store: store, notebookId: n.id).scope, .full)
    }

    // MARK: A10 — object index and writer

    static func classicPDF(rotate: Int? = nil, annots: String? = nil, extraObjects: [String] = []) -> Data {
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 600 800] >>",
            "<< /Type /Page /Parent 2 0 R /CropBox [10 20 590 780]" + (rotate.map { " /Rotate \($0)" } ?? "") +
                (annots.map { " /Annots \($0)" } ?? "") + " >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595.276 841.89] >>",
        ]
        objects += extraObjects
        return LecturasAdditionsTests.pdf(objects: objects)
    }

    func testObjectIndexClassic() throws {
        let index = try PDFObjectIndex.read(data: Self.classicPDF(rotate: 90, annots: "5 0 R", extraObjects: ["[6 0 R]", "<< /Type /Annot /Subtype /Text /Rect [0 0 1 1] >>"]))
        XCTAssertTrue(index.verified, "\(index.problems)")
        XCTAssertEqual(index.lastSection, .table)
        XCTAssertEqual(index.size, 7)
        XCTAssertEqual(index.pages.map(\.number), [3, 4])
        XCTAssertEqual(index.pages[0].rotate, 90)
        XCTAssertEqual(index.pages[0].cropBox, [10, 20, 590, 780])
        XCTAssertEqual(index.pages[0].annots, [.ref(6, 0)], "un /Annots indirecto se lee")
        XCTAssertEqual(index.pages[1].mediaBox, [0, 0, 595.276, 841.89])
        XCTAssertEqual(index.pages[1].dictionary["MediaBox"], .array([.int(0), .int(0), .real("595.276"), .real("841.89")]))
        XCTAssertEqual(index.trailer["Root"], .ref(1, 0))
        XCTAssertFalse(index.hasEncryption)
    }

    func testObjectIndexBrokenOffsetsAreNotVerified() throws {
        var data = Self.classicPDF()
        // Shift every object by inserting bytes after the header: the table now points into the wrong places.
        data.insert(contentsOf: Array("% padding padding padding\n".utf8), at: 9)
        let index = try PDFObjectIndex.read(data: data)
        XCTAssertFalse(index.verified)
        XCTAssertThrowsError(try PDFObjectIndex.read(data: Data("hola".utf8)))
    }

    /// A file whose last section is an xref stream and whose page dictionaries live in an object stream.
    func testObjectIndexStreamAndObjectStreams() throws {
        let page3 = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Annots [9 0 R] >>"
        let page4 = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] >>"
        let header = "3 0 4 \(page3.utf8.count + 1) "
        let objstm = header + page3 + " " + page4
        let compressed = try XCTUnwrap(Self.zlibCompress(Data(objstm.utf8)))
        var out = Data("%PDF-1.7\n".utf8)
        var offsets: [Int: Int] = [:]
        func add(_ n: Int, _ body: Data) {
            offsets[n] = out.count
            out.append(Data("\(n) 0 obj\n".utf8)); out.append(body); out.append(Data("\nendobj\n".utf8))
        }
        add(1, Data("<< /Type /Catalog /Pages 2 0 R >>".utf8))
        add(2, Data("<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>".utf8))
        var stm = Data("<< /Type /ObjStm /N 2 /First \(header.utf8.count) /Filter /FlateDecode /Length \(compressed.count) >>\nstream\n".utf8)
        stm.append(compressed); stm.append(Data("\nendstream".utf8))
        add(5, stm)
        add(9, Data("<< /Type /Annot /Subtype /Text /Rect [0 0 1 1] >>".utf8))
        // xref stream (object 6), W [1 4 2], uncompressed, PNG predictor-free.
        let xrefOffset = out.count
        var rows = Data()
        func row(_ t: UInt8, _ a: Int, _ b: Int) {
            rows.append(t)
            rows.append(contentsOf: [UInt8(a >> 24 & 255), UInt8(a >> 16 & 255), UInt8(a >> 8 & 255), UInt8(a & 255)])
            rows.append(contentsOf: [UInt8(b >> 8 & 255), UInt8(b & 255)])
        }
        row(0, 0, 65535); row(1, offsets[1]!, 0); row(1, offsets[2]!, 0); row(2, 5, 0); row(2, 5, 1); row(1, offsets[5]!, 0)
        row(1, xrefOffset, 0); row(0, 0, 0); row(0, 0, 0); row(1, offsets[9]!, 0)
        var x = Data("6 0 obj\n<< /Type /XRef /Size 10 /W [1 4 2] /Root 1 0 R /Length \(rows.count) >>\nstream\n".utf8)
        x.append(rows); x.append(Data("\nendstream\nendobj\n".utf8))
        out.append(x)
        out.append(Data("startxref\n\(xrefOffset)\n%%EOF\n".utf8))
        let index = try PDFObjectIndex.read(data: out)
        XCTAssertTrue(index.verified, "\(index.problems)")
        XCTAssertEqual(index.lastSection, .stream)
        XCTAssertEqual(index.size, 10)
        XCTAssertEqual(index.pages.map(\.number), [3, 4])
        XCTAssertEqual(index.pages[0].annots, [.ref(9, 0)])
        XCTAssertEqual(index.pages[1].mediaBox, [0, 0, 300, 400])
    }

    func testObjectIndexHybridAndPrev() throws {
        // Original classic file + an incremental update whose table has /XRefStm and /Prev.
        var data = Self.classicPDF()
        let firstXref = try XCTUnwrap(PDFObjectIndex.read(data: data).startxref)
        let o7 = data.count
        data.append(Data("7 0 obj\n<< /Type /Annot /Subtype /Text /Rect [1 1 2 2] >>\nendobj\n".utf8))
        let o3 = data.count
        data.append(Data("3 0 obj\n<< /Type /Page /Parent 2 0 R /Annots [7 0 R] >>\nendobj\n".utf8))
        let stmOffset = data.count
        var rows = Data([1, UInt8(o7 >> 24 & 255), UInt8(o7 >> 16 & 255), UInt8(o7 >> 8 & 255), UInt8(o7 & 255), 0, 0])
        rows.append(contentsOf: [])
        data.append(Data("8 0 obj\n<< /Type /XRef /Size 9 /W [1 4 2] /Index [7 1] /Length \(rows.count) >>\nstream\n".utf8))
        data.append(rows); data.append(Data("\nendstream\nendobj\n".utf8))
        let xref = data.count
        data.append(Data("xref\n3 1\n\(String(format: "%010d", o3)) 00000 n\r\n8 1\n\(String(format: "%010d", stmOffset)) 00000 n\r\n".utf8))
        data.append(Data("trailer\n<< /Size 9 /Root 1 0 R /Prev \(firstXref) /XRefStm \(stmOffset) >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        let index = try PDFObjectIndex.read(data: data)
        XCTAssertTrue(index.verified, "\(index.problems)")
        XCTAssertEqual(index.lastSection, .hybrid)
        XCTAssertEqual(index.pages[0].annots, [.ref(7, 0)], "la revisión nueva de la página gana")
        XCTAssertEqual(index.size, 9)
    }

    func testWriter() {
        XCTAssertEqual(PDFObjectWriter.number(12), "12")
        XCTAssertEqual(PDFObjectWriter.number(-3.456), "-3.46")
        XCTAssertEqual(PDFObjectWriter.number(0.005), "0.01")
        XCTAssertEqual(PDFObjectWriter.number(-0.001), "0")
        XCTAssertEqual(PDFObjectWriter.number(1.1), "1.1")
        let d = PDFDictionary(["Type": .name("Annot"), "Subtype": .name("Highlight"), "C": .array([.number(1), .number(0.84), .number(0.28)]),
                               "Contents": .string(Data("Nota (con) \\ barra".utf8), hex: false), "T": .string(Data("Lecturas".utf8), hex: false),
                               "NM": .string(Data([0xFE, 0xFF, 0, 0x41]), hex: false), "P": .ref(3, 0), "F": .int(4),
                               "Odd": .name("a b#/")])
        XCTAssertEqual(PDFObjectWriter.string(.dict(d)),
                       "<</Type /Annot /Subtype /Highlight /C [1 0.84 0.28] /Contents (Nota \\(con\\) \\\\ barra) /T (Lecturas) /NM <FEFF0041> /P 3 0 R /F 4 /Odd /a#20b#23#2F>>")
        // Round trip through the reader.
        var lx = PDFLexer(bytes: [UInt8](PDFObjectWriter.serialize(.dict(d))))
        XCTAssertEqual(try lx.object(depth: 0), .dict(PDFDictionary(d.entries.map { e in
            if e.key == "NM" { return .init(e.key, .string(Data([0xFE, 0xFF, 0, 0x41]), hex: true)) }
            return e
        })))
        let obj = PDFObjectWriter.indirectObject(number: 12, generation: 0, .dict(PDFDictionary(["Type": .name("XObject")])), stream: Data("q Q".utf8))
        XCTAssertEqual(String(decoding: obj, as: UTF8.self), "12 0 obj\n<</Type /XObject /Length 3>>\nstream\nq Q\nendstream\nendobj\n")
    }

    /// A file whose last section is an xref stream (W [1 4 2]) over objects 1…3 (catalog, pages, one page) plus
    /// `extra` objects and their `extraRows` (`a` = -1: the xref stream's offset; `a` < -1: object -a's offset);
    /// `xrefDict` is added to the stream's dictionary.
    static func xrefStreamPDF(xrefDict: String = "", extra: [(Int, String)] = [], extraRows: [(UInt8, Int, Int)] = []) -> Data {
        var out = Data("%PDF-1.7\n".utf8)
        var offsets: [Int: Int] = [:]
        let objects = [(1, "<< /Type /Catalog /Pages 2 0 R >>"), (2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"),
                       (3, "<< /Type /Page /Parent 2 0 R >>")] + extra
        for (n, body) in objects {
            offsets[n] = out.count
            out.append(Data("\(n) 0 obj\n\(body)\nendobj\n".utf8))
        }
        let xref = out.count
        var rows = Data()
        func row(_ t: UInt8, _ a: Int, _ b: Int) {
            rows.append(t)
            rows.append(contentsOf: [UInt8(a >> 24 & 255), UInt8(a >> 16 & 255), UInt8(a >> 8 & 255), UInt8(a & 255)])
            rows.append(contentsOf: [UInt8(b >> 8 & 255), UInt8(b & 255)])
        }
        row(0, 0, 65535)
        for n in 1...3 { row(1, offsets[n]!, 0) }
        for (t, a, b) in extraRows { row(t, a == -1 ? xref : (a < -1 ? offsets[-a]! : a), b) }
        out.append(Data("9 0 obj\n<< /Type /XRef /Size \(4 + extraRows.count) /W [1 4 2] /Root 1 0 R \(xrefDict) >>\nstream\n".utf8))
        out.append(rows)
        out.append(Data("\nendstream\nendobj\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return out
    }

    /// Offsets, lengths and object numbers near the integer limits are refused or ignored, never trapped on
    /// (review round 2: negative table offsets, a negative /Prev, a huge /Length, /Index or object-stream offset).
    func testObjectIndexHostileNumbers() throws {
        func latin1(_ d: Data) -> String { String(decoding: d, as: UTF8.self) }
        var index: PDFObjectIndex
        // A negative offset in a classic table.
        var s = latin1(Self.classicPDF())
        let firstEntry = try XCTUnwrap(s.range(of: #"\d{10} 00000 n"#, options: .regularExpression, range: s.range(of: "65535 f")!.upperBound..<s.endIndex))
        s.replaceSubrange(firstEntry, with: "-000000005 00000 n")
        index = try PDFObjectIndex.read(data: Data(s.utf8))
        XCTAssertFalse(index.verified)
        XCTAssertEqual(index.problems, ["el objeto 1 no está donde dice la tabla", "sin /Root /Pages"])
        // A negative /Prev.
        index = try PDFObjectIndex.read(data: Data(latin1(Self.classicPDF()).replacingOccurrences(of: "/Size 5", with: "/Size 5 /Prev -7").utf8))
        XCTAssertEqual(index.problems, ["sección xref rota en -7"])
        // A subsection that would run past Int.max.
        s = latin1(Self.classicPDF())
        s = s.replacingOccurrences(of: "xref\n0 5\n", with: "xref\n9223372036854775807 2\n0000000000 65535 f \n0000000000 65535 f \n0 5\n")
        XCTAssertEqual(try PDFObjectIndex.read(data: Data(s.utf8)).problems.first?.hasPrefix("sección xref rota en"), true)
        // A huge /Length: the stream ends at endstream.
        index = try PDFObjectIndex.read(data: Self.xrefStreamPDF(xrefDict: "/Length 9223372036854775807"))
        XCTAssertTrue(index.verified, "\(index.problems)")
        XCTAssertEqual(index.pages.map(\.number), [3])
        // /Index near the limits.
        for idx in ["[9223372036854775000 4]", "[2147483000 5000]"] {
            index = try PDFObjectIndex.read(data: Self.xrefStreamPDF(xrefDict: "/Index \(idx)"))
            XCTAssertFalse(index.verified, idx)
            XCTAssertEqual(index.problems.first?.hasPrefix("sección xref rota en"), true, idx)
        }
        // An object stream whose offset for the page is huge: the page is unreadable, nothing traps.
        let objstm = "3 9223372036854775807 << /Type /Page >>"
        var bytes = [UInt8](Self.xrefStreamPDF(
            extra: [(5, "<< /Type /ObjStm /N 1 /First 22 /Length \(objstm.utf8.count) >>\nstream\n\(objstm)\nendstream")],
            extraRows: [(0, 0, 0), (1, -5, 0)]))
        // Object 3 becomes compressed in stream 5: rewrite its row (rows of 7 bytes, objects 0, 1, 2, 3…).
        let marker = Array(">>\nstream\n".utf8)
        let rowsStart = try XCTUnwrap(Self.lastIndex(of: marker, in: bytes)) + marker.count
        bytes.replaceSubrange(rowsStart + 21..<rowsStart + 28, with: [2, 0, 0, 0, 5, 0, 0])
        index = try PDFObjectIndex.read(data: Data(bytes))
        XCTAssertFalse(index.verified)
        XCTAssertTrue(index.problems.contains("objeto 3 ilegible"), "\(index.problems)")
        // Names take two hex digits after #, nothing else; the writer clamps magnitudes it cannot print.
        var lx = PDFLexer(bytes: Array("/A#+F".utf8))
        XCTAssertEqual(try lx.object(depth: 0), .name("A#+F"))
        XCTAssertEqual(PDFObjectWriter.number(1e300), "999999999999999")
        XCTAssertEqual(PDFObjectWriter.number(-1e20), "-999999999999999")
        XCTAssertEqual(PDFObjectWriter.number(.nan), "0")
    }

    static func lastIndex(of needle: [UInt8], in hay: [UInt8]) -> Int? {
        var i = hay.count - needle.count
        while i >= 0 {
            if Array(hay[i..<i + needle.count]) == needle { return i }
            i -= 1
        }
        return nil
    }

    static func zlibCompress(_ d: Data) -> Data? {
        // zlib header + stored deflate blocks (enough for tests; no Compression framework needed).
        var out = Data([0x78, 0x01])
        let bytes = [UInt8](d)
        var i = 0
        repeat {
            let n = min(65_535, bytes.count - i)
            let last: UInt8 = i + n >= bytes.count ? 1 : 0
            out.append(last)
            out.append(contentsOf: [UInt8(n & 255), UInt8(n >> 8), UInt8(~n & 255), UInt8((~n >> 8) & 255)])
            out.append(contentsOf: bytes[i..<i + n])
            i += n
        } while i < bytes.count
        var a: UInt32 = 1, b: UInt32 = 0
        for x in bytes { a = (a + UInt32(x)) % 65_521; b = (b + a) % 65_521 }
        let adler = (b << 16) | a
        out.append(contentsOf: [UInt8(adler >> 24), UInt8(adler >> 16 & 255), UInt8(adler >> 8 & 255), UInt8(adler & 255)])
        return out
    }
}

final class LecturasCreateWithIdTests: LibretaTestCase {
    func testCreateNotebookWithId() throws {
        let (n, p) = try store.createNotebook(id: "abcdefghijkmnpqr", title: "  Notas — Física  ",
                                              cover: CoverSpec(design: .classicBlue), paper: PaperSpec(template: .grid5, color: .white, width: 300, height: 500),
                                              firstPageId: "bcdefghijkmnpqrs")
        XCTAssertEqual(n.id, "abcdefghijkmnpqr")
        XCTAssertEqual(n.title, "Notas — Física")
        XCTAssertEqual(p.id, "bcdefghijkmnpqrs")
        XCTAssertEqual(try store.pages(notebookId: n.id).map(\.id), [p.id])
        XCTAssertEqual(try store.requirePage(p.id).paper.width, 300)
        XCTAssertThrowsError(try store.createNotebook(id: "abcdefghijkmnpqr", title: "x")) { e in
            XCTAssertEqual((e as? LibretaError)?.code, .conflict)
        }
        XCTAssertThrowsError(try store.createNotebook(id: "cdefghijkmnpqrst", title: "x", firstPageId: p.id)) { e in
            XCTAssertEqual((e as? LibretaError)?.code, .conflict)
        }
        XCTAssertThrowsError(try store.createNotebook(id: "NO", title: "x")) { e in XCTAssertEqual((e as? LibretaError)?.code, .invalid) }
        XCTAssertNil(try store.notebook("cdefghijkmnpqrst"), "nada a medias")
        try assertIntegrity()
    }
}
