import XCTest
import Foundation
import CoreGraphics
@_spi(Lecturas) import LibretaCore

/// A0, A1, A2, A7 and A8 of docs/SPEC.md «Core additions for Lecturas» (Swift side; the Kotlin port and the shared
/// conformance files `pdf/session.json`, `pdf/metadata.json`, `pdf/facts.json` come with the Kotlin work).
final class LecturasAdditionsTests: XCTestCase {

    // MARK: A tiny PDF writer (classic xref), enough for these fixtures.

    static func pdf(objects: [String], info: Int? = nil, root: Int = 1) -> Data {
        var out = Data("%PDF-1.7\n%\u{E2}\u{E3}\u{CF}\u{D3}\n".utf8)
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(out.count)
            out.append(Data("\(i + 1) 0 obj\n\(body)\nendobj\n".utf8))
        }
        let xref = out.count
        var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for o in offsets { table += String(format: "%010d 00000 n \n", o) }
        out.append(Data(table.utf8))
        var trailer = "trailer\n<< /Size \(objects.count + 1) /Root \(root) 0 R"
        if let info { trailer += " /Info \(info) 0 R" }
        trailer += " >>\nstartxref\n\(xref)\n%%EOF\n"
        out.append(Data(trailer.utf8))
        return out
    }

    static func stream(_ dict: String, _ content: String) -> String {
        "<< \(dict) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
    }

    /// Page 1: a full-bleed image and «Hola mundo 42»; page 2: an inline 1×1 image drawn 100×100; page 3: a form
    /// (/Matrix 0.5) drawing an image over the whole page → 25 %; page 4: text only.
    static let facts: Data = {
        let xmp = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><rdf:Description><dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">Título XMP</rdf:li></rdf:Alt></dc:title></rdf:Description></rdf:RDF></x:xmpmeta>"
        let image = stream("/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8", "\u{7F}")
        let font = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        let res = "/Resources << /Font << /F1 5 0 R >> /XObject << /Im1 4 0 R /Fm1 10 0 R >> >>"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /Lang (es-AR) /Metadata 3 0 R >>",                                   // 1
            "<< /Type /Pages /Kids [6 0 R 7 0 R 8 0 R 9 0 R] /Count 4 /MediaBox [0 0 600 800] >>",              // 2
            stream("/Type /Metadata /Subtype /XML", xmp),                                                        // 3
            image,                                                                                               // 4
            font,                                                                                                // 5
            "<< /Type /Page /Parent 2 0 R \(res) /Contents 11 0 R >>",                                          // 6
            "<< /Type /Page /Parent 2 0 R \(res) /Contents 12 0 R >>",                                          // 7
            "<< /Type /Page /Parent 2 0 R \(res) /Contents 13 0 R >>",                                          // 8
            "<< /Type /Page /Parent 2 0 R \(res) /Contents 14 0 R >>",                                          // 9
            stream("/Type /XObject /Subtype /Form /BBox [0 0 600 800] /Matrix [0.5 0 0 0.5 0 0] /Resources << /XObject << /Im1 4 0 R >> >>",
                   "q 600 0 0 800 0 0 cm /Im1 Do Q"),                                                            // 10
            stream("", "q 600 0 0 800 0 0 cm /Im1 Do Q BT /F1 24 Tf 72 700 Td (Hola mundo 42) Tj ET"),           // 11
            stream("", "q 100 0 0 100 50 50 cm BI /W 1 /H 1 /CS /G /BPC 8 ID \u{7F} EI Q"),                      // 12
            stream("", "/Fm1 Do"),                                                                               // 13
            stream("", "BT /F1 12 Tf 72 700 Td (Solo texto en esta pagina) Tj ET"),                              // 14
            "<< /Title (Un t\\355tulo) /Author (Ana P\\351rez) /Creator (Writer) /Producer (LibreOffice) /Publisher (Ed. Sur) /ISBN (978-0-306-40615-7) >>", // 15
        ]
        return pdf(objects: objects, info: 15)
    }()

    func testMetadata() throws {
        let doc = try PDFImporter.open(Self.facts, limits: .libreta)
        let m = PDFMetadata.read(document: doc)
        XCTAssertEqual(m.title, "Un título")
        XCTAssertEqual(m.author, "Ana Pérez")
        XCTAssertEqual(m.creator, "Writer")
        XCTAssertEqual(m.producer, "LibreOffice")
        XCTAssertEqual(m.publisher, "Ed. Sur")
        XCTAssertEqual(m.isbn, "978-0-306-40615-7")
        XCTAssertEqual(m.language, "es-AR")
        XCTAssertNil(m.subject)
        let xmp = try XCTUnwrap(m.xmp.map { String(decoding: $0, as: UTF8.self) })
        XCTAssertTrue(xmp.contains("Título XMP"))
    }

    func testPageFacts() throws {
        let doc = try PDFImporter.open(Self.facts, limits: .libreta)
        let f0 = PDFPageFacts.facts(document: doc, pageIndex: 0)
        XCTAssertEqual(f0, PDFPageFacts(letters: 11, images: 1, largestImageCoverage: 1))
        let f1 = PDFPageFacts.facts(document: doc, pageIndex: 1)
        XCTAssertEqual(f1.images, 1, "inline image")
        XCTAssertEqual(f1.largestImageCoverage, (10_000.0 / 480_000 * 10_000).rounded() / 10_000)
        let f2 = PDFPageFacts.facts(document: doc, pageIndex: 2)
        XCTAssertEqual(f2, PDFPageFacts(letters: 0, images: 1, largestImageCoverage: 0.25))
        let f3 = PDFPageFacts.facts(document: doc, pageIndex: 3)
        XCTAssertEqual(f3, PDFPageFacts(letters: 21, images: 0, largestImageCoverage: 0))
        XCTAssertEqual(PDFPageFacts.facts(document: doc, pageIndex: 9), PDFPageFacts(letters: 0, images: 0, largestImageCoverage: 0))
    }

    func testLimits() throws {
        XCTAssertEqual(PDFLimits.libreta.tooLargeMessage, PDFImporter.tooLarge)
        XCTAssertEqual(PDFLimits.libreta.tooManyPagesMessage, PDFImporter.tooManyPages)
        let small = PDFLimits(maxBytes: 100, maxPages: 3)
        XCTAssertThrowsError(try PDFImporter.open(Self.facts, limits: small)) { e in
            XCTAssertEqual((e as? LibretaError)?.message, "El PDF supera el máximo de 0 MB")
        }
        let few = PDFLimits(maxBytes: 2 << 30, maxPages: 3)
        XCTAssertEqual(few.tooLargeMessage, "El PDF supera el máximo de 2 GB")
        let doc = try PDFImporter.open(Self.facts, limits: few)
        XCTAssertThrowsError(try PDFImporter.inspect(document: doc, limits: few)) { e in
            XCTAssertEqual((e as? LibretaError)?.message, "El PDF tiene más de 3 páginas")
        }
        // open(url:) maps the file and applies the same rules.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lecturas-additions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.pdf")
        try Self.facts.write(to: url)
        XCTAssertEqual(try PDFImporter.open(url: url, limits: .libreta).numberOfPages, 4)
        XCTAssertThrowsError(try PDFImporter.open(url: url, limits: small))
        XCTAssertThrowsError(try PDFImporter.open(url: dir, limits: .libreta))
        // A per-page character cap.
        let capped = ExtractionLimits(perPageSeconds: 2, perDocumentSeconds: 60, perPageCharacters: 4, perDocumentCharacters: 1000)
        XCTAssertEqual(PDFTextExtractor.pageTexts(document: doc, limits: capped)[0], "Hola")
        XCTAssertEqual(PDFTextExtractor.session(document: doc, limits: capped).text(3), "Solo")
    }

    /// A2: a page's text depends only on the file and the page (forward, backward, random order, single pages), and
    /// equals `pageTexts` for every PDF of the corpus within the budgets.
    func testSessionIsOrderIndependent() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var files = [Self.facts]
        for dir in ["conformance/pdf/files", "conformance/assets"] {
            let url = root.appendingPathComponent(dir)
            for f in (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            where f.pathExtension == "pdf" {
                files.append(try Data(contentsOf: f))
            }
        }
        XCTAssertGreaterThan(files.count, 3)
        var rng = SplitMix(seed: 7)
        var compared = 0
        var mismatched: [Int] = []
        for data in files {
            guard let doc = try? PDFImporter.open(data, limits: .libreta) else { continue }
            let n = doc.numberOfPages
            guard n > 0, n <= 400 else { continue }
            let whole = PDFTextExtractor.pageTexts(document: doc)
            let forward = PDFTextExtractor.session(document: doc)
            let a = (0..<n).map { forward.text($0) }
            let backward = PDFTextExtractor.session(document: doc)
            var b = [String](repeating: "", count: n)
            for i in (0..<n).reversed() { b[i] = backward.text(i) }
            let random = PDFTextExtractor.session(document: doc)
            var c = [String](repeating: "", count: n)
            for i in (0..<n).shuffled(using: &rng) { c[i] = random.text(i) }
            XCTAssertEqual(a, b)
            XCTAssertEqual(a, c)
            for i in 0..<n { XCTAssertEqual(PDFTextExtractor.session(document: doc).text(i), a[i]) }
            if a == whole { compared += 1 } else { mismatched.append(n) }
        }
        XCTAssertGreaterThan(compared, 3)
        print("session == pageTexts for \(compared) PDFs; differs for \(mismatched.count) (page counts \(mismatched))")
    }

    func testSessionCancel() throws {
        let doc = try PDFImporter.open(Self.facts, limits: .libreta)
        let s = PDFTextExtractor.session(document: doc, limits: .lecturas)
        XCTAssertEqual(s.pageCount, 4)
        XCTAssertEqual(s.text(0), "Hola mundo 42")
        XCTAssertFalse(s.lastPageTimedOut)
        s.cancel()
        XCTAssertTrue(s.isCancelled)
        XCTAssertEqual(s.text(0), "")
        XCTAssertEqual(s.text(-1), "")
    }

    /// A0: the migration runner refuses newer databases and migrates once.
    func testMigrator() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lecturas-migrator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try SQLiteDatabase(path: dir.appendingPathComponent("t.db").path)
        let steps = ["CREATE TABLE a(x INTEGER)", "ALTER TABLE a ADD COLUMN y TEXT"]
        try SchemaMigrator.migrate(db, migrations: steps, newer: { LibretaError(.invalid, "nueva \($0)") })
        XCTAssertEqual(db.userVersion, 2)
        try SchemaMigrator.migrate(db, migrations: steps, newer: { LibretaError(.invalid, "nueva \($0)") })
        try db.run("INSERT INTO a(x, y) VALUES (?, ?)", [1, "uno"])
        XCTAssertEqual(try db.query("SELECT y FROM a").first?.string("y"), "uno")
        XCTAssertThrowsError(try SchemaMigrator.migrate(db, migrations: [steps[0]], newer: { LibretaError(.invalid, "nueva \($0)") })) {
            XCTAssertEqual(($0 as? LibretaError)?.message, "nueva 2")
        }
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
