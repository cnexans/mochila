import XCTest
import CoreGraphics
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// Regression tests of the round-1 review fixes (docs/SPEC.md «Implementation decisions», core fixes round 1).
final class HardeningTests: XCTestCase {
    // MARK: Recovery pass (linear time)

    func testRecoveryStackBombIsLinear() throws {
        // `<p>x` + 200 open `<b>` + 200 000 end tags that match nothing: each one used to scan the whole stack.
        var s = "<p>x" + String(repeating: "<b>", count: 200) + String(repeating: "</i>", count: 200_000)
        var start = Date()
        var doc = try EPUBSanitizer.sanitize(Data(s.utf8), href: "a.xhtml", manifest: nil)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertFalse(doc.placeholder)
        XCTAssertEqual(doc.blocks, ["x"])
        // 80 000 open elements: deeper than the strict parser accepts → placeholder, at once.
        s = "<p>x" + String(repeating: "<b>", count: 80_000) + String(repeating: "</i>", count: 80_000)
        start = Date()
        doc = try EPUBSanitizer.sanitize(Data(s.utf8), href: "a.xhtml", manifest: nil)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertTrue(doc.placeholder)
    }

    func testRecoveryAttributeBombIsLinear() throws {
        let attrs = (0..<100_000).map { "a\($0)=\"\"" }.joined(separator: " ")
        let start = Date()
        let doc = try EPUBSanitizer.sanitize(Data("<p \(attrs)>x".utf8), href: "a.xhtml", manifest: nil)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertTrue(doc.placeholder, "more than 256 attributes: the strict parser would refuse the output")
        // Duplicates are still dropped (first wins) and 256 distinct ones are kept.
        let dup = try EPUBSanitizer.sanitize(Data("<p class=\"a\" class=\"b\" id=\"z\">x".utf8), href: "a.xhtml", manifest: nil)
        let x = String(decoding: dup.xhtml, as: UTF8.self); XCTAssertTrue(x.contains("<p class=\"a\" id=\"z\">"), x)
    }

    // MARK: Search recency path

    func testSearchRecencyPathOrderAndSnippets() throws {
        let t = try TempLibrary()
        var ids: [String] = []
        for i in 0..<3 {
            let u = try t.write("libro\(i).pdf", Fixtures.pdf(pages: [["Uno \(i)"]], title: "Libro \(i)", author: "Ana Paz"))
            ids.append(try XCTUnwrap(try t.add([u]).first?.book?.id))
        }
        // 1 700 synthetic units per book that all match «palabra» (> 5 000 matches → recency order).
        try t.library.write {
            for id in ids {
                for k in 0..<1700 {
                    try t.library.db.run("INSERT INTO page_text (book_id, unit, text) VALUES (?, ?, ?)",
                                         [id, 100 + k, "texto de relleno con la palabra número \(k) y más texto"])
                }
            }
            try t.library.db.run("UPDATE books SET opened_at = 1800000000000 WHERE id = ?", [ids[1]])
            // The one-line pages made them «Sin texto»; with the synthetic units they have text (CR1).
            try t.library.db.run("UPDATE books SET text_state = 'done'")
        }
        let r = try Search.run(t.library, query: "palabra", limit: 50)
        XCTAssertTrue(r.textCapped)
        XCTAssertEqual(r.text.count, 50)
        XCTAssertTrue(r.text.allSatisfy { $0.bookId == ids[1] }, "the opened book first")
        XCTAssertEqual(r.text.map(\.unit), Array(100..<150))
        XCTAssertTrue(r.text.allSatisfy { !$0.matches.isEmpty && $0.text.contains("palabra") })
        // Never-opened books by added_at descending after it.
        let more = try Search.run(t.library, query: "palabra", limit: 1750)
        XCTAssertEqual(more.text.last?.bookId, ids[2])
    }

    // MARK: NFC file names

    func testBookFilesAreWrittenWithNFCNames() throws {
        let t = try TempLibrary()
        let u = try t.write("José Núñez - Canción del año.pdf", Fixtures.pdf(pages: Fixtures.textPages(2)))
        let book = try XCTUnwrap(try t.add([u], index: false).first?.book)
        func names() -> [[UInt8]] { FileNaming.rawNames(inDirectory: t.library.location.booksURL.path) }
        XCTAssertEqual(names(), [Array(book.fileName.precomposedStringWithCanonicalMapping.utf8)])
        var e = BookEdit(); e.title = "Más canción"
        let edited = try t.library.edit(book.id, e).book
        XCTAssertEqual(names(), [Array(edited.fileName.precomposedStringWithCanonicalMapping.utf8)])
        XCTAssertTrue(try t.library.check().isEmpty)
        // A decomposed name on disk (an older library) is reported and repaired.
        let dir = t.library.location.booksURL.path
        XCTAssertEqual(rename(t.library.location.bookPath(fileName: edited.fileName), dir + "/" + edited.fileName.decomposedStringWithCanonicalMapping), 0)
        XCTAssertEqual(try t.library.check().map(\.kind), ["file-name-form"])
        _ = try t.library.check(repair: true)
        XCTAssertTrue(try t.library.check().isEmpty)
        XCTAssertEqual(names(), [Array(edited.fileName.precomposedStringWithCanonicalMapping.utf8)])
    }

    // MARK: Damaged EPUBs

    func testEPUBWhoseChaptersAreAllDamagedFails() throws {
        let t = try TempLibrary()
        let deep = "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body>" + String(repeating: "<div>", count: 300) + "x"
            + String(repeating: "</div>", count: 300) + "</body></html>"
        let url = t.inputs.appendingPathComponent("roto.epub")
        try Fixtures.epub(at: url, title: "Roto", author: "Ana", chapters: [deep])
        let r = try t.add([url])
        XCTAssertEqual(r.first?.status, .failed)
        XCTAssertEqual(r.first?.label, "Falló · el EPUB está dañado")
        // An EPUB whose chapter parses but holds no text is «Cargado · sin texto», never «escaneado».
        let img = t.inputs.appendingPathComponent("imagenes.epub")
        let z = try ZipWriter(url: img)
        try z.add(name: "mimetype", data: Data("application/epub+zip".utf8))
        try z.add(name: "META-INF/container.xml", data: Data("""
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """.utf8))
        try z.add(name: "c.opf", data: Data("""
            <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Imágenes</dc:title></metadata><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/></spine></package>
            """.utf8))
        try z.add(name: "a.xhtml", data: Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p> </p></body></html>".utf8))
        try z.finish()
        let r2 = try t.add([img])
        XCTAssertEqual(r2.first?.status, .added)
        var done = try XCTUnwrap(r2.first)
        done.book = try t.library.book(id: done.book!.id)
        XCTAssertEqual(done.book?.textState, TextState.none)
        XCTAssertEqual(done.label, "Cargado · sin texto")
    }

    // MARK: Whole words for CLI highlights

    func testWholeWordRange() {
        let text = "Pagina día puede de mientras «de» final"
        let r = Annotations.wholeWordRange(of: "de", in: text)
        XCTAssertEqual(r.map { String(decoding: Array(text.utf16)[$0], as: UTF16.self) }, "de")
        XCTAssertEqual(r?.lowerBound, (text as NSString).range(of: " de ").location + 1)
        XCTAssertNil(Annotations.wholeWordRange(of: "uede", in: text))
        XCTAssertEqual(Annotations.wholeWordRange(of: "«de»", in: text)?.lowerBound, (text as NSString).range(of: "«de»").location)
    }

    // MARK: Cover ink

    func testInkCoverage() throws {
        func image(_ gray: CGFloat) -> CGImage {
            let ctx = CGContext(data: nil, width: 30, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 40))
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
            return ctx.makeImage()!
        }
        XCTAssertEqual(CoverRules.inkCoverage(image(1)), 0)
        XCTAssertEqual(CoverRules.inkCoverage(image(0.2)), 0.5, accuracy: 0.05)
        XCTAssertTrue(CoverRules.looksLikeCover(letters: 0, largestImageCoverage: 0, ink: 0.5))
        XCTAssertTrue(CoverRules.needsInk(letters: 10, largestImageCoverage: 0.1))
        XCTAssertFalse(CoverRules.needsInk(letters: 10, largestImageCoverage: 0.9))
    }

    // MARK: Annotated export of restricted PDFs

    func testAnnotatedExportRefusesPrintRestrictedPDF() throws {
        let t = try TempLibrary()
        func make(_ name: String, printing: Bool) throws -> URL {
            let out = NSMutableData()
            let info: [CFString: Any] = [kCGPDFContextOwnerPassword: "owner", kCGPDFContextUserPassword: "",
                                         kCGPDFContextAllowsPrinting: printing, kCGPDFContextTitle: name]
            var box = CGRect(x: 0, y: 0, width: 300, height: 400)
            let ctx = try XCTUnwrap(CGContext(consumer: CGDataConsumer(data: out as CFMutableData)!, mediaBox: &box, info as CFDictionary))
            ctx.beginPage(mediaBox: &box); ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 20, y: 20, width: 50, height: 50)); ctx.endPage()
            ctx.closePDF()
            return try t.write("\(name).pdf", out as Data)
        }
        for (name, printing) in [("restringido", false), ("imprimible", true)] {
            let id = try XCTUnwrap(try t.add([try make(name, printing: printing)], index: false).first?.book?.id)
            try t.library.db.run("""
                INSERT INTO highlights (id, book_id, anchor_json, position, color, text, note, created_at, updated_at)
                VALUES (?, ?, '{"kind":"pdf-rect","page":1,"rect":[50,60,100,20]}', 1.07, 'green', '', '', 1, 1)
                """, [String(repeating: printing ? "p" : "r", count: 16), id])
            let url = t.root.appendingPathComponent("\(name)-anotado.pdf")
            if printing {
                XCTAssertFalse(try AnnotatedPDF.write(t.library, bookId: id, to: url).incremental)
            } else {
                XCTAssertThrowsError(try AnnotatedPDF.write(t.library, bookId: id, to: url)) { e in
                    XCTAssertEqual((e as? LibretaError)?.message, AnnotatedPDF.noPrintingMessage)
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            }
        }
    }
}
