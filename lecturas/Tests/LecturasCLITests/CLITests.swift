import XCTest
import ImageIO
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// Runs the built `lecturas` binary against temporary libraries (LECTURAS_HOME = a fresh temp dir).
final class CLITests: XCTestCase {
    var home: URL!
    var inputs: URL!

    static var binary: URL {
        // .build/<config>/LecturasPackageTests.xctest/Contents/MacOS/… → .build/<config>/lecturas
        var u = Bundle(for: CLITests.self).bundleURL
        while u.pathExtension != "xctest" && u.path != "/" { u = u.deletingLastPathComponent() }
        return u.deletingLastPathComponent().appendingPathComponent("lecturas")
    }

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lecturas-cli-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        inputs = root.appendingPathComponent("inputs")
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: Self.binary.path), Self.binary.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home.deletingLastPathComponent())
    }

    @discardableResult
    func run(_ args: [String], json: Bool = true, env: [String: String] = [:]) throws -> (code: Int32, out: JSONValue?, text: String, err: String) {
        let p = Process()
        p.executableURL = Self.binary
        p.arguments = args + (json ? ["--json"] : [])
        var e = ProcessInfo.processInfo.environment
        e["LECTURAS_HOME"] = home.path
        e["LIBRETA_HOME"] = home.deletingLastPathComponent().appendingPathComponent("libreta").path
        for (k, v) in env { e[k] = v }
        p.environment = e
        let o = Pipe(), er = Pipe()
        p.standardOutput = o; p.standardError = er
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let od = o.fileHandleForReading.readDataToEndOfFile(), ed = er.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: od, as: UTF8.self)
        return (p.terminationStatus, json ? try? JSONValue.parse(od) : nil, text, String(decoding: ed, as: UTF8.self))
    }

    func pdf(_ name: String, pages: Int = 3, title: String? = nil, author: String? = nil) throws -> String {
        let url = inputs.appendingPathComponent(name)
        var lines = (1...pages).map { ["Pagina \($0) historia del agua y la montaña", "lectura del otoño en la ciudad"] }
        if pages >= 2 { lines[1].append("ISBN 978-84-376-0494-7") }
        try Fixtures.pdf(pages: lines, title: title, author: author).write(to: url)
        return url.path
    }

    func testAddListShowSearchEdit() throws {
        let a = try pdf("Ana López - Agua (2001).pdf")
        let b = try pdf("b.pdf", pages: 120, title: "Montañas", author: "Bea Paz")
        let junk = inputs.appendingPathComponent("x.pdf"); try Data("nada".utf8).write(to: junk)
        let r = try run(["add", a, b, junk.path, a, "--tag", "Agua", "--category", "Papers"])
        XCTAssertEqual(r.code, 7, r.err)
        let res = r.out?["results"]?.arrayValue ?? []
        XCTAssertEqual(res.map { $0["status"]?.stringValue ?? "" }, ["added", "added", "rejected", "skipped"])
        XCTAssertEqual(r.out?["added"]?.intValue, 2)
        XCTAssertEqual(res[0]["book"]?["text"]?.stringValue, "done")
        let id = res[0]["book"]?["id"]?.stringValue ?? ""
        let list = try run(["list", "--sort", "paginas", "--reverse"])
        XCTAssertEqual(list.out?["books"]?.arrayValue?.map { $0["title"]?.stringValue ?? "" }, ["Montañas", "Agua"])
        XCTAssertEqual(try run(["list", "--length", "medio"]).out?["books"]?.arrayValue?.count, 1)
        XCTAssertEqual(try run(["list", "--tag", "agua", "--category", "papers"]).out?["books"]?.arrayValue?.count, 2)
        XCTAssertEqual(try run(["list", "--sort", "nada"]).code, 4)
        let show = try run(["show", String(id.prefix(6))])
        XCTAssertEqual(show.out?["book"]?["isbn"]?.stringValue, "9788437604947")
        XCTAssertEqual(show.out?["markerStrokes"]?.intValue, 0)
        let s = try run(["search", "montaña"])
        XCTAssertEqual(s.out?["metadata"]?.arrayValue?.count, 1)
        XCTAssertGreaterThan(s.out?["textPages"]?.intValue ?? 0, 100)
        XCTAssertEqual(try run(["search", "montaña", "--book", id, "--limit", "1"]).out?["text"]?.arrayValue?.count, 1)
        let e = try run(["edit", id, "--title", "Agua dulce", "--year", "", "--add-tag", "Ríos"])
        XCTAssertEqual(e.out?["book"]?["fileName"]?.stringValue, "Ana López - Agua dulce.pdf")
        XCTAssertEqual(e.out?["renamedFrom"]?.stringValue, "Ana López - Agua (2001).pdf")
        XCTAssertEqual(try run(["edit", id, "--isbn", "12a"]).code, 4)
        let warn = try run(["edit", id, "--isbn", "978-84-376-0494-8"])
        XCTAssertEqual(warn.out?["warnings"]?.arrayValue?.first?.stringValue, "El ISBN no parece válido")
        let notFound = try run(["show", "zzzz-nada"])
        XCTAssertEqual(notFound.code, 3)
        XCTAssertEqual(try JSONValue.parse(Data(notFound.err.utf8))["error"]?["code"]?.stringValue, "not_found")
        XCTAssertEqual(try run(["remove", id]).code, 2, "sin TTY ni --yes es un error de uso")
        XCTAssertEqual(try run(["remove", id, "--yes"]).out?["removed"]?["id"]?.stringValue, id)
        XCTAssertEqual(try run(["check"]).out?["ok"]?.boolValue, true)
    }

    func testCategoriesTagsCoverExportImport() throws {
        let a = try pdf("a.pdf", title: "Uno", author: "Ana Paz")
        let id = try run(["add", a]).out?["results"]?.arrayValue?.first?["book"]?["id"]?.stringValue ?? ""
        XCTAssertEqual(try run(["category", "create", "Historia"]).out?["name"]?.stringValue, "Historia")
        XCTAssertEqual(try run(["category", "create", "historia"]).code, 6)
        XCTAssertEqual(try run(["category", "rename", "Libros", "Otra"]).code, 4)
        XCTAssertEqual(try run(["edit", id, "--category", "historia"]).out?["book"]?["category"]?["name"]?.stringValue, "Historia")
        XCTAssertEqual(try run(["category", "delete", "Historia", "--yes"]).out?["moved"]?.intValue, 1)
        XCTAssertEqual(try run(["category", "list"]).out?["categories"]?.arrayValue?.count, 8)
        _ = try run(["tag", "create", "Física"])
        XCTAssertEqual(try run(["tag", "create", "fisica"]).out?["name"]?.stringValue, "Física", "crear una clave existente devuelve la etiqueta")
        XCTAssertEqual(try run(["tag", "rename", "física", "Mecánica"]).out?["name"]?.stringValue, "Mecánica")
        let cover = try run(["cover", id, "--color", "verde", "--no-author", "--layout"])
        XCTAssertEqual(cover.out?["book"]?["coverColor"]?.stringValue, "#2F5D50")
        XCTAssertEqual(cover.out?["layout"]?["author"], JSONValue.null)
        XCTAssertEqual(try run(["cover", id, "--book"]).code, 4)
        let png = inputs.appendingPathComponent("tapa.png")
        XCTAssertEqual(try run(["cover", id, "--png", png.path, "--width", "200"]).code, 0)
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(png as CFURL, nil))
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        XCTAssertEqual([img.width, img.height], [200, 300])
        XCTAssertEqual(try run(["cover", id, "--png", png.path, "--width", "5"]).code, 2)
        XCTAssertEqual(try run(["cover", id, "--from-page", "2"]).out?["book"]?["cover"]?["source"]?.stringValue, "pdf-page")
        let out = inputs.appendingPathComponent("uno.lecturas").path
        let x = try run(["export", id, "-o", out], env: ["LECTURAS_CLOCK": "1700000000000"])
        XCTAssertEqual(x.out?["format"]?.stringValue, "lecturas")
        XCTAssertEqual(try run(["import", out]).code, 6)
        XCTAssertEqual(try run(["import", out, "--merge"]).out?["results"]?.arrayValue?.first?["status"]?.stringValue, "merged")
        let other = home.deletingLastPathComponent().appendingPathComponent("other").path
        let imp = try run(["import", out, "--home", other])
        XCTAssertEqual(imp.out?["results"]?.arrayValue?.first?["book"]?["id"]?.stringValue, id)
        let out2 = inputs.appendingPathComponent("dos.lecturas").path
        _ = try run(["export", id, "-o", out2, "--home", other])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: out)), try Data(contentsOf: URL(fileURLWithPath: out2)))
        let dir = inputs.appendingPathComponent("todo").path
        XCTAssertEqual(try run(["export", "--all", "-o", dir]).out?["items"]?.intValue, 1)
        XCTAssertEqual(try run(["annotate", "bookmark", id, "--page", "1", "--name", "Inicio"]).out?["bookmark"]?["name"]?.stringValue, "Inicio")
        XCTAssertEqual(try run(["annotate", "progress", id, "--page", "2"]).out?["book"]?["progress"]?["page"]?.intValue, 2)
        XCTAssertEqual(try run(["annotate", "progress", id, "--finished"]).out?["book"]?["progress"]?["finished"]?.boolValue, true)
        let v = try run(["version"])
        XCTAssertEqual(v.out?["version"]?.stringValue, LecturasVersion.current)
        XCTAssertEqual(v.out?["exchange"]?.intValue, 1)
        XCTAssertEqual(try run(["index", "--all"]).code, 0)
        XCTAssertEqual(try run(["nada"]).code, 2)
        XCTAssertTrue(try run(["list"], json: false).text.contains("Uno"))
    }

    /// Review round 1: one-file failures keep the batch shape in JSON, human errors read «Error: …», sizes are
    /// human, `--sort` takes accents and case, references by words in any order.
    func testErrorsAndFormats() throws {
        let a = try pdf("a.pdf", title: "Historia del agua", author: "Ana Paz")
        let id = try run(["add", a]).out?["results"]?.arrayValue?.first?["book"]?["id"]?.stringValue ?? ""
        let out = inputs.appendingPathComponent("a.lecturas").path
        XCTAssertEqual(try run(["export", id, "-o", out]).code, 0)
        let dup = try run(["import", out])
        XCTAssertEqual(dup.code, 6)
        XCTAssertEqual(dup.out?["results"]?.arrayValue?.first?["status"]?.stringValue, "conflict")
        XCTAssertEqual(dup.out?["results"]?.arrayValue?.first?["error"]?["code"]?.stringValue, "conflict")
        let bad = inputs.appendingPathComponent("x.lecturas")
        try Data("hola".utf8).write(to: bad)
        let inv = try run(["import", bad.path])
        XCTAssertEqual(inv.code, 4)
        XCTAssertEqual(inv.out?["results"]?.arrayValue?.first?["status"]?.stringValue, "failed")
        let human = try run(["show", "nada"], json: false)
        XCTAssertEqual(human.code, 3)
        XCTAssertTrue(human.err.hasPrefix("Error: No hay ningún libro que coincida con «nada»"), human.err)
        XCTAssertFalse(human.err.contains("{"), human.err)
        let notBook = try run(["add", bad.path], json: false)
        XCTAssertEqual(notBook.code, 4)
        XCTAssertTrue(notBook.err.contains("Error: No es PDF ni EPUB"), notBook.err)
        XCTAssertTrue(try run(["show", id], json: false).text.contains(" KB"))
        for sort in ["Año", "AÑO", "año", "ano", " titulo "] { XCTAssertEqual(try run(["list", "--sort", sort]).code, 0, sort) }
        XCTAssertEqual(try run(["show", "agua paz"]).out?["book"]?["id"]?.stringValue, id)
        XCTAssertEqual(try run(["show", "paz historia"]).out?["book"]?["id"]?.stringValue, id)
    }

    /// Review round 2: «Sin texto» books are found by metadata only, rejected files have their own count, system
    /// errors are Spanish, `add` lists each file once, and `annotate` takes the book before or after the kind.
    func testReviewRound2() throws {
        let dir = inputs.appendingPathComponent("lote")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Fixtures.pdf(pages: [["Hola mundo"]], title: "Escaneo de prueba").write(to: dir.appendingPathComponent("escaneo.pdf"))
        try Fixtures.pdf(pages: [["Hola mundo, este libro sí tiene texto de verdad en su primera página"]], title: "Con texto")
            .write(to: dir.appendingPathComponent("texto.pdf"))
        try Data("no soy un pdf".utf8).write(to: dir.appendingPathComponent("falso.pdf"))
        let add = try run(["add", dir.path], json: false)
        XCTAssertEqual(add.code, 7, add.err)
        for name in ["escaneo.pdf", "texto.pdf", "falso.pdf"] {
            XCTAssertEqual(add.text.components(separatedBy: name).count - 1, 1, "\(name) una sola vez: \(add.text)")
            XCTAssertFalse(add.err.contains(name), "sin progreso fuera de una terminal: \(add.err)")
        }
        XCTAssertTrue(add.text.contains("3 archivos · 2 cargados · 0 omitidos · 0 fallaron · 1 rechazado"), add.text)
        let books = try run(["list"]).out?["books"]?.arrayValue ?? []
        let scanned = books.first { $0["title"]?.stringValue == "Escaneo de prueba" }
        XCTAssertEqual(scanned?["text"]?.stringValue, "none")
        let search = try run(["search", "Hola mundo"]).out
        let hits = search?["text"]?.arrayValue ?? []
        XCTAssertEqual(hits.count, 1, "\(hits)")
        XCTAssertNotEqual(hits.first?["bookId"], scanned?["id"])
        XCTAssertEqual(search?["textBooks"]?.intValue, 1)
        XCTAssertEqual(try run(["search", "Escaneo"]).out?["metadata"]?.arrayValue?.count, 1, "se encuentra por sus datos")
        // Spanish system errors.
        let missing = try run(["import", inputs.appendingPathComponent("no-existe.lecturas").path], json: false)
        XCTAssertEqual(missing.code, 5)
        XCTAssertTrue(missing.err.contains("No se puede leer no-existe.lecturas: el archivo no existe"), missing.err)
        XCTAssertFalse(missing.err.contains("doesn"), missing.err)
        // `annotate <libro> <tipo>` (the SPEC's order) and `annotate <tipo> <libro>`.
        let id = scanned?["id"]?.stringValue ?? ""
        let a = try run(["annotate", id, "bookmark", "--page", "1", "--name", "Primera"])
        XCTAssertEqual(a.out?["bookmark"]?["name"]?.stringValue, "Primera", a.err)
        XCTAssertEqual(try run(["annotate", "bookmark", id, "--page", "1"]).code, 0)
    }

    /// The notes half end to end: annotations, sheets, packages, annotated PDF, notes PDF, check and delete.
    func testNotesCommands() throws {
        let a = try pdf("Ana López - Agua (2001).pdf", pages: 3, title: "Agua")
        let id = try run(["add", a]).out?["results"]?.arrayValue?.first?["book"]?["id"]?.stringValue ?? ""
        XCTAssertEqual(try run(["index", id]).code, 0)
        let h = try run(["annotate", "highlight", id, "--page", "1", "--text", "historia del agua", "--color", "green", "--note", "clave"])
        XCTAssertEqual(h.out?["highlight"]?["anchor"]?["exact"]?.stringValue, "historia del agua", h.err)
        XCTAssertEqual(try run(["annotate", "highlight", id, "--page", "2", "--rect", "10,10,100,40"]).code, 0)
        XCTAssertEqual(try run(["annotate", "highlight", id, "--page", "1", "--text", "no está"]).code, 3)
        XCTAssertEqual(try run(["annotate", "sticky", id, "--page", "1", "--at", "300,300", "--text", "Revisar"]).code, 0)
        XCTAssertEqual(try run(["annotate", "marker", id, "--page", "2", "--random", "3", "--seed", "4"]).out?["markerStrokes"]?.arrayValue?.count, 3)
        let s1 = try run(["annotate", "sheet", id, "--page", "2", "--text", "Resumen", "--random", "2"])
        let sheetId = s1.out?["sheet"]?["pageId"]?.stringValue ?? ""
        XCTAssertEqual(s1.out?["sheet"]?["refLabel"]?.stringValue, "p. 2", s1.err)
        XCTAssertEqual(try run(["annotate", "sheet", id, "--no-reference", "--paper", "liso"]).out?["sheet"]?["refLabel"]?.stringValue, "")
        let show = try run(["show", id]).out
        XCTAssertEqual(show?["sheets"]?.arrayValue?.count, 2)
        XCTAssertEqual(show?["sheets"]?.arrayValue?.first?["elements"]?.intValue, 0, "la hoja sin referencia va primero y está vacía")
        XCTAssertEqual(show?["sheets"]?.arrayValue?.last?["elements"]?.intValue, 3)
        XCTAssertEqual(show?["sheets"]?.arrayValue?.last?["sent"]?.stringValue, "never")
        // Packages.
        let pkg = inputs.appendingPathComponent("n.libreta").path
        let e = try run(["export", id, "--notes", "-o", pkg], env: ["LECTURAS_CLOCK": "1800000000000"])
        XCTAssertEqual(e.out?["format"]?.stringValue, "libreta", e.err)
        XCTAssertEqual(e.out?["items"]?.intValue, 1, "las hojas vacías no viajan")
        XCTAssertEqual(try run(["show", id]).out?["sheets"]?.arrayValue?.last?["sent"]?.stringValue, "sent")
        let dry = inputs.appendingPathComponent("dry.libreta").path
        _ = try run(["export", id, "--notes", "-o", dry, "--no-record"], env: ["LECTURAS_CLOCK": "1800000000000"])
        XCTAssertEqual(try run(["export", id, "--notes", "--sheet", sheetId, "--copy", "-o", dry]).out?["items"]?.intValue, 1)
        XCTAssertEqual(try run(["export", id, "--page", "3", "-o", dry]).out?["items"]?.intValue, 1)
        // Annotated PDF and notes PDF.
        let ann = try run(["export", id, "--annotated", "--sheets", "-o", inputs.appendingPathComponent("a.pdf").path])
        XCTAssertEqual(ann.out?["format"]?.stringValue, "pdf", ann.err)
        XCTAssertEqual(ann.out?["items"]?.intValue, 7)
        let notesPDF = try run(["export", id, "--notes-pdf", "-o", inputs.appendingPathComponent("n.pdf").path])
        XCTAssertEqual(notesPDF.out?["items"]?.intValue, 1, notesPDF.err)
        // check, delete.
        XCTAssertEqual(try run(["check"]).out?["ok"]?.boolValue, true)
        XCTAssertEqual(try run(["annotate", "delete", sheetId]).out?["kind"]?.stringValue, "sheet")
        XCTAssertEqual(try run(["show", id]).out?["sheets"]?.arrayValue?.count, 1)
        XCTAssertEqual(try run(["check"]).code, 0)
    }
}
