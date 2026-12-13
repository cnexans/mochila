import XCTest
import ImageIO
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// Review round 3: EPUB variants of `annotate` / `progress` / `export`, chapter labels and quoted phrases in `search`,
/// `annotate help`, Spanish kinds in `check`, indexing after `import`, a quiet stderr with `--json`, damaged PDFs.
extension CLITests {
    func addMuestra3() throws -> String {
        let epub = inputs.appendingPathComponent("muestra3.epub")
        try FileManager.default.copyItem(at: Self.readerFiles.appendingPathComponent("muestra3.epub"), to: epub)
        let add = try run(["add", epub.path])
        XCTAssertEqual(add.code, 0, add.err)
        return add.out?["results"]?.arrayValue?.first?["book"]?["id"]?.stringValue ?? ""
    }

    func testRound3EpubAnnotateProgressExport() throws {
        let id = try addMuestra3()
        // highlight --spine --text (first occurrence at or after --offset).
        let h = try run(["annotate", id, "highlight", "--spine", "1", "--text", "campo eléctrico", "--color", "green"])
        XCTAssertEqual(h.code, 0, h.err)
        let anchor = h.out?["highlight"]?["anchor"]
        XCTAssertEqual(anchor?["kind"]?.stringValue, "epub")
        XCTAssertEqual(anchor?["spine"]?.intValue, 1)
        XCTAssertEqual(anchor?["exact"]?.stringValue, "campo eléctrico")
        let later = try run(["annotate", "highlight", id, "--spine", "2", "--text", "campo eléctrico", "--offset", "40"])
        XCTAssertEqual(later.code, 0, later.err)
        XCTAssertEqual(later.out?["highlight"]?["anchor"]?["prefix"]?.stringValue?.hasSuffix("Fin del "), true)
        XCTAssertEqual(try run(["annotate", id, "highlight", "--spine", "1", "--text", "no está aquí"]).code, 3)
        XCTAssertEqual(try run(["annotate", id, "highlight", "--spine", "9", "--text", "campo"]).code, 4)
        XCTAssertEqual(try run(["annotate", id, "highlight", "--spine", "1", "--rect", "1,1,5,5"]).code, 2)
        // sticky --spine --offset.
        let n = try run(["annotate", id, "sticky", "--spine", "1", "--offset", "10", "--text", "ojo"])
        XCTAssertEqual(n.code, 0, n.err)
        XCTAssertEqual(n.out?["stickyNote"]?["anchor"]?["kind"]?.stringValue, "epub")
        XCTAssertEqual(n.out?["stickyNote"]?["anchor"]?["spine"]?.intValue, 1)
        // progress --spine --offset: a real locator with its progression.
        let p = try run(["annotate", id, "progress", "--spine", "1", "--offset", "5"])
        XCTAssertEqual(p.code, 0, p.err)
        XCTAssertEqual(p.out?["book"]?["progress"]?["chapter"]?.stringValue, "Capítulo 2 — La travesía")
        XCTAssertGreaterThan(p.out?["book"]?["progress"]?["fraction"]?.doubleValue ?? 0, 0)
        // export --page is PDF-only; an EPUB's screen page goes with --image.
        let page = try run(["export", id, "--page", "1", "-o", inputs.appendingPathComponent("p.libreta").path])
        XCTAssertEqual(page.code, 4)
        XCTAssertTrue(page.err.contains("--image"), page.err)
        let png = inputs.appendingPathComponent("pagina.png")
        try Self.whitePNG(width: 400, height: 600).write(to: png)
        let out = inputs.appendingPathComponent("pagina.libreta")
        let e = try run(["export", id, "--image", png.path, "-o", out.path, "--no-record"])
        XCTAssertEqual(e.code, 0, e.err)
        XCTAssertEqual(e.out?["format"]?.stringValue, "libreta")
        XCTAssertEqual(e.out?["items"]?.intValue, 1)
        let libreta = try LibretaStore(home: home.deletingLastPathComponent().appendingPathComponent("libreta-import"))
        let nb = try libreta.importNotebook(Data(contentsOf: out))
        let pages = try libreta.pages(notebookId: nb.notebook.id)
        XCTAssertEqual(pages.first?.paper.width, 200)
        XCTAssertEqual(pages.first?.paper.height, 300)
        XCTAssertEqual(try run(["export", id, "--image", png.path, "--size", "300,450", "-o", out.path, "--no-record"]).code, 0)
        XCTAssertEqual(try run(["export", id, "--size", "300,450", "-o", out.path]).code, 2)
    }

    func testRound3SearchChaptersAndPhrases() throws {
        let id = try addMuestra3()
        let s = try run(["search", "tormenta"])
        XCTAssertEqual(s.out?["text"]?.arrayValue?.first?["chapter"]?.stringValue, "Capítulo 2 — La travesía")
        let human = try run(["search", "tormenta"], json: false).text
        XCTAssertTrue(human.contains("Muestra EPUB 3 · Cap. 2 · La travesía"), human)
        XCTAssertFalse(human.contains("cap. 2 "), human)
        // Typographic quotes make a phrase: «eléctrico campo» is not in the book, «campo eléctrico» is.
        XCTAssertEqual(try run(["search", "«eléctrico campo»"]).out?["text"]?.arrayValue?.count, 0)
        XCTAssertEqual(try run(["search", "“campo eléctrico”"]).out?["textPages"]?.intValue, 2)
        XCTAssertEqual(try run(["search", "eléctrico campo"]).out?["textPages"]?.intValue, 2)
        _ = id
    }

    func testRound3HelpCheckImportJsonStderr() throws {
        // `annotate help sheet` is ArgumentParser's help, not a book called «help».
        let help = try run(["annotate", "help", "sheet"], json: false)
        XCTAssertEqual(help.code, 0, help.err)
        XCTAssertTrue(help.text.contains("--no-reference"), help.text)
        // Human `check` names the kinds in Spanish.
        let a = try pdf("Ana López - Agua (2001).pdf")
        let add = try run(["add", a])
        let id = add.out?["results"]?.arrayValue?.first?["book"]?["id"]?.stringValue ?? ""
        try Data("x".utf8).write(to: home.appendingPathComponent("books/suelto.pdf"))
        let check = try run(["check"], json: false)
        XCTAssertTrue(check.text.contains("Archivo de más: «suelto.pdf» está en books/ sin un libro"), check.text)
        XCTAssertFalse(check.text.contains("stray-file"), check.text)
        XCTAssertEqual(try run(["check"]).out?["problems"]?.arrayValue?.first?["kind"]?.stringValue, "stray-file")
        // import indexes new books (like add --index now); --index later leaves them pending.
        let archive = inputs.appendingPathComponent("agua.lecturas")
        XCTAssertEqual(try run(["export", id, "-o", archive.path]).code, 0)
        XCTAssertEqual(try run(["remove", id, "--yes"]).code, 0)
        let imp = try run(["import", archive.path])
        XCTAssertEqual(imp.code, 0, imp.err)
        XCTAssertEqual(imp.out?["results"]?.arrayValue?.first?["book"]?["text"]?.stringValue, "done")
        XCTAssertGreaterThan(try run(["search", "montaña"]).out?["textPages"]?.intValue ?? 0, 0)
        // A damaged PDF: «El PDF está dañado»; with --json stderr holds only our JSON line.
        let bad = inputs.appendingPathComponent("roto.pdf")
        try Data("%PDF-1.7\n1 0 obj\n<< /Type /Catalog /Pages 9 0 R >>\nendobj\nxref\n0 1\nbasura\ntrailer\n<< /Root 1 0 R >>\nstartxref\n9999\n%%EOF\n".utf8).write(to: bad)
        let r = try run(["add", bad.path])
        XCTAssertEqual(r.code, 4, r.err)
        XCTAssertEqual(r.out?["results"]?.arrayValue?.first?["error"]?["message"]?.stringValue, "El PDF está dañado")
        let lines = r.err.split(separator: "\n")
        XCTAssertEqual(lines.count, 1, r.err)
        XCTAssertNotNil(try? JSONValue.parse(Data((lines.first ?? "").utf8)), r.err)
    }

    static func whitePNG(width: Int, height: Int) throws -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }
}
