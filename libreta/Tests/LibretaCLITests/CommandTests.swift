import Foundation
import LibretaCore
import XCTest
import CoreGraphics
import ImageIO

/// The `libreta` CLI end to end (real binary, temporary library).
final class CommandTests: CLITestCase {
    func test_version_check_andHome() {
        let v = ok("version")
        XCTAssertEqual(v["version"]?.stringValue, LibretaVersion.current)
        XCTAssertEqual(v["schema"]?.intValue, LibretaVersion.schema)
        XCTAssertEqual(v["home"]?.stringValue, home.path)
        XCTAssertEqual(ok("check")["integrity"]?.stringValue, "ok")
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("libreta.sqlite").path))
        // --home wins over LIBRETA_HOME.
        let other = scratch.appendingPathComponent("other")
        XCTAssertEqual(ok("version", "--home", other.path)["home"]?.stringValue, other.path)
        // Text output without --json.
        let text = run(["version"])
        XCTAssertEqual(text.status, 0)
        XCTAssertTrue(text.text.hasPrefix("libreta \(LibretaVersion.current)"))
    }

    func test_exitCodes() {
        let usage = run(["frobnicate"])
        XCTAssertEqual(usage.status, 2)
        XCTAssertEqual(run(["new", "stroke"]).status, 2, "missing argument")
        fails(["show", "nada"], code: "not_found", exit: 3)
        ok("new", "notebook", "Cuaderno")
        fails(["new", "stroke", "Cuaderno", "--points", "1,2;x"], code: "invalid", exit: 4)
        fails(["new", "stroke", "Cuaderno", "--tool", "crayon", "--points", "1,2"], code: "invalid", exit: 4)
        fails(["show", "Cuaderno", "--page", "9"], code: "not_found", exit: 3)
        fails(["import", scratch.appendingPathComponent("missing.libreta").path], code: "io", exit: 5)
        fails(["undo", "Cuaderno"], code: "conflict", exit: 6)
        let err = fails(["show", "nada"], code: "not_found", exit: 3)
        XCTAssertEqual(err["message"]?.stringValue, "No se encontró la libreta: nada")
    }

    /// `mv`, `rm` and `restore`: placement and the Papelera from the CLI (the sync e2e harness moves and deletes on the
    /// Mac and simulator sides through them).
    func test_moveRemoveRestore() throws {
        let f = try XCTUnwrap(ok("new", "folder", "Carpeta")["folder"]?["id"]?.stringValue)
        let g = try XCTUnwrap(ok("new", "folder", "Sub", "--parent", "Carpeta")["folder"]?["id"]?.stringValue)
        ok("new", "notebook", "Cuaderno")
        XCTAssertEqual(ok("mv", "Cuaderno", "--folder", "Sub")["notebook"]?["folderId"]?.stringValue, g)
        XCTAssertEqual(ok("mv", "Sub", "--root")["folder"]?["parentId"], .null)
        XCTAssertEqual(ok("mv", "Sub", "--folder", "Carpeta")["folder"]?["parentId"]?.stringValue, f)
        fails(["mv", "Cuaderno"], code: "invalid", exit: 4)
        fails(["mv", "Cuaderno", "--root", "--folder", "Sub"], code: "invalid", exit: 4)
        fails(["mv", "Nada", "--root"], code: "not_found", exit: 3)

        ok("rm", "Cuaderno")
        XCTAssertEqual(ok("list", "--trash")["notebooks"]?.arrayValue?.compactMap { $0["title"]?.stringValue }, ["Cuaderno"])
        let back = ok("restore", "Cuaderno")["notebook"]
        XCTAssertEqual(back?["deletedAt"], .null)
        XCTAssertEqual(back?["folderId"]?.stringValue, g, "a restored notebook keeps its folder")

        ok("rm", "Carpeta")
        XCTAssertEqual(ok("list")["notebooks"]?.arrayValue?.count, 0, "the folder's subtree went to the Papelera with it")
        fails(["restore", "Cuaderno"], code: "not_found", exit: 3)  // trashed with its folder: restored through the folder
        XCTAssertEqual(ok("restore", f)["folder"]?["deletedAt"], .null)
        XCTAssertEqual(ok("list", "--folder", "Sub")["notebooks"]?.arrayValue?.count, 1)
        fails(["restore", "Carpeta"], code: "not_found", exit: 3)
    }

    func test_newListShow() throws {
        let folder = ok("new", "folder", "Universidad")["folder"]
        let n = ok("new", "notebook", "Física II", "--folder", "Universidad", "--template", "grid-5", "--paper-color", "black",
                   "--size", "letter", "--orientation", "landscape", "--cover", "waves", "--cover-color", "#23395b", "--pages", "3")
        let id = try XCTUnwrap(n["notebook"]?["id"]?.stringValue)
        XCTAssertEqual(n["notebook"]?["folderId"], folder?["id"])
        XCTAssertEqual(n["notebook"]?["cover"]?["color"]?.stringValue, "#23395B")
        XCTAssertEqual(n["notebook"]?["defaultPaper"]?["width"]?.doubleValue, 792)
        ok("new", "notebook", "Árbol")

        let list = ok("list", "--sort", "name")
        XCTAssertEqual(list["notebooks"]?.arrayValue?.compactMap { $0["title"]?.stringValue }, ["Árbol", "Física II"])
        XCTAssertEqual(list["folders"]?.arrayValue?.count, 1)
        XCTAssertEqual(ok("list", "--folder", "Universidad")["notebooks"]?.arrayValue?.count, 1)
        XCTAssertEqual(ok("list", "--root")["notebooks"]?.arrayValue?.count, 1)

        // References: id, id prefix, title.
        for ref in [id, String(id.prefix(5)), "Física II"] {
            XCTAssertEqual(ok("show", ref)["notebook"]?["id"]?.stringValue, id, ref)
        }
        let show = ok("show", id)
        XCTAssertEqual(show["pages"]?.arrayValue?.count, 3)

        ok("new", "page", id, "--after", "1", "--template", "cornell")
        let pages = ok("show", id)["pages"]?.arrayValue ?? []
        XCTAssertEqual(pages.count, 4)
        XCTAssertEqual(pages[1]["paper"]?["template"]?.stringValue, "cornell")
        ok("new", "page", id, "--at-start")
        XCTAssertEqual(ok("show", id)["pages"]?.arrayValue?.count, 5)
    }

    func test_strokesTextImage_andShowPage() throws {
        ok("new", "notebook", "Dibujo")
        let s = ok("new", "stroke", "Dibujo", "--points", "10,10,0.5,30,90,0;20.05,19.95,0.75,30,90,8", "--tool", "fountain",
                   "--color", "#ff0000", "--width", "2")
        XCTAssertEqual(s["elementIds"]?.arrayValue?.count, 1)
        ok("new", "stroke", "Dibujo", "--random", "25", "--seed", "7")
        ok("new", "text", "Dibujo", "La **segunda** ley $F = ma$", "--at", "100,200", "--font", "serif")
        let png = scratch.appendingPathComponent("foto.png")
        try makePNG(width: 40, height: 20).write(to: png)
        let img = ok("new", "image", "Dibujo", png.path, "--width", "100")
        XCTAssertEqual(img["element"]?["data"]?["frame"]?["h"]?.doubleValue, 50)

        let page = ok("show", "Dibujo", "--page", "1", "--points")
        let els = page["elements"]?.arrayValue ?? []
        XCTAssertEqual(els.count, 28)
        let first = els[0]
        XCTAssertEqual(first["data"]?["color"]?.stringValue, "#FF0000FF")
        XCTAssertEqual(first["data"]?["tool"]?.stringValue, "fountain")
        let pts = first["points"]?.arrayValue ?? []
        XCTAssertEqual(pts.count, 2)
        XCTAssertEqual(pts[1].arrayValue?.compactMap(\.doubleValue), [20.05, 19.95, 0.7490196078431373, 30, 90, 8])
        // Same seed, same strokes.
        ok("new", "notebook", "Otro")
        ok("new", "stroke", "Otro", "--random", "25", "--seed", "7")
        let a: [JSONValue?] = els[1...25].map { $0["stroke"] }
        let b: [JSONValue?] = (ok("show", "Otro", "--page", "1")["elements"]?.arrayValue ?? []).map { $0["stroke"] }
        XCTAssertEqual(a, b)
        XCTAssertEqual(ok("search", "segunda")["hits"]?.arrayValue?.first?["snippet"]?.stringValue, "La «segunda» ley F = ma")
        XCTAssertEqual(ok("check")["integrity"]?.stringValue, "ok")
    }

    /// Review round 4: `new stroke` without `--width` takes the tool's middle preset (a highlighter is 12 pt, not a
    /// 1.4 pt hairline), and `new text` warns on stderr about every formula that failed to typeset (exit 0).
    func test_newStrokeWidthAndFormulaWarnings() throws {
        ok("new", "notebook", "Anchos")
        ok("new", "stroke", "Anchos", "--points", "10,60;50,60", "--tool", "highlighter")
        ok("new", "stroke", "Anchos", "--points", "10,90;50,90")
        ok("new", "stroke", "Anchos", "--points", "10,90;50,90", "--tool", "marker", "--width", "7")
        let widths = (ok("show", "Anchos", "--page", "1")["elements"]?.arrayValue ?? []).compactMap { $0["data"]?["width"]?.doubleValue }
        XCTAssertEqual(widths, [12, 1.4, 7])
        let r = run(["new", "text", "Anchos", "mal $\\frac{1}{$ y $\\undefinedmacro$ y bien $x^2$"])
        XCTAssertEqual(r.status, 0, r.stderr)
        let warnings = r.stderr.split(separator: "\n").filter { $0.hasPrefix("Aviso: la fórmula") }
        XCTAssertEqual(warnings.count, 2, r.stderr)
        XCTAssertTrue(r.stderr.contains("$\\undefinedmacro$"), r.stderr)
        XCTAssertTrue(r.stderr.contains("Undefined control sequence"), r.stderr)
        XCTAssertFalse(r.stderr.contains("$x^2$"), r.stderr)
        // Review round 5: a formula too large to store no longer makes the whole box invalid.
        let huge = run(["new", "text", "Anchos", "$\\rule{100000em}{1em}$ y $y$"])
        XCTAssertEqual(huge.status, 0, huge.stderr)
        XCTAssertTrue(huge.stderr.contains("Fórmula demasiado grande"), huge.stderr)
    }

    /// Review round 4: search hits give the snippet's text and the matched ranges; the user's own guillemets are text,
    /// never mistaken for match markers (and the text output does not add any).
    func test_search_keepsTheUsersGuillemets() throws {
        ok("new", "notebook", "Citas")
        ok("new", "text", "Citas", "Como dijo el profe: «la energía se conserva» siempre, ¡ojo con la entropía!", "--plain")
        let hit = ok("search", "entropia")["hits"]?.arrayValue?.first
        let text = hit?["text"]?.stringValue ?? ""
        XCTAssertTrue(text.contains("«la energía se conserva»"), text)
        let ranges = (hit?["matches"]?.arrayValue ?? []).map { $0.arrayValue?.compactMap(\.intValue) ?? [] }
        XCTAssertEqual(ranges.count, 1)
        let units = Array(text.utf16)
        XCTAssertEqual(ranges.first.map { String(decoding: units[$0[0]..<$0[1]], as: UTF16.self) }, "entropía")
        let r = run(["search", "entropia"])
        XCTAssertEqual(r.status, 0, r.stderr)
        XCTAssertTrue(String(decoding: r.stdout, as: UTF8.self).contains("«la energía se conserva» siempre, ¡ojo con la entropía!"))
    }

    /// Review round 3: `new stroke` stores colors as the apps do: highlighters at alpha 0.35, and without --color the
    /// paper's default ink (white on «Negra») or the highlighter's yellow.
    func test_newStroke_colorsLikeTheApps() throws {
        ok("new", "notebook", "Noche", "--paper-color", "black")
        ok("new", "stroke", "Noche", "--points", "10,10;50,50")
        ok("new", "stroke", "Noche", "--points", "10,60;50,60", "--tool", "highlighter", "--color", "#FFD60A")
        ok("new", "stroke", "Noche", "--points", "10,90;50,90", "--tool", "highlighter")
        ok("new", "stroke", "Noche", "--points", "10,120;50,120", "--color", "#2B59C380")
        ok("new", "notebook", "Dia")
        ok("new", "stroke", "Dia", "--random", "2", "--seed", "1")
        let night = (ok("show", "Noche", "--page", "1")["elements"]?.arrayValue ?? []).map { $0["data"]?["color"]?.stringValue }
        XCTAssertEqual(night, ["#F5F5F5FF", "#FFD60A59", "#F4C84259", "#2B59C380"])
        let day = (ok("show", "Dia", "--page", "1")["elements"]?.arrayValue ?? []).map { $0["data"]?["color"]?.stringValue }
        XCTAssertEqual(day, ["#1C1C1EFF", "#1C1C1EFF"])
        fails(["new", "stroke", "Dia", "--points", "1,2", "--color", "rojo"], code: "invalid", exit: 4)
    }

    func test_undoRedo_andLog() throws {
        ok("new", "notebook", "U")
        ok("new", "stroke", "U", "--random", "3", "--seed", "1")
        ok("new", "text", "U", "hola")
        XCTAssertEqual(ok("show", "U", "--page", "1")["elements"]?.arrayValue?.count, 4)
        XCTAssertEqual(ok("undo", "U")["kind"]?.stringValue, "add")
        XCTAssertEqual(ok("show", "U", "--page", "1")["elements"]?.arrayValue?.count, 3)
        ok("undo", "U")
        XCTAssertEqual(ok("show", "U", "--page", "1")["elements"]?.arrayValue?.count, 0, "--random N is one operation")
        ok("redo", "U")
        XCTAssertEqual(ok("show", "U", "--page", "1")["elements"]?.arrayValue?.count, 3)
        let log = ok("undo-log", "U")["entries"]?.arrayValue ?? []
        XCTAssertEqual(log.compactMap { $0["entry"]?.stringValue }, ["redo", "undo", "undo", "op", "op"])
        XCTAssertEqual(ok("undo-log", "U", "--session", "app")["entries"]?.arrayValue?.count, 0)
        fails(["undo", "U", "--session", "app"], code: "conflict", exit: 6)
        let withChanges = ok("undo-log", "U", "--changes", "--limit", "1")["entries"]?.arrayValue ?? []
        XCTAssertNotNil(withChanges.first?["changes"]?.arrayValue)
        // Text output names the operation in Spanish (review round 5); --json keeps the raw kind.
        XCTAssertEqual(String(decoding: run(["undo", "U"]).stdout, as: UTF8.self), "Deshecho: añadir (#1)\n")
        XCTAssertEqual(String(decoding: run(["redo", "U"]).stdout, as: UTF8.self), "Rehecho: añadir (#1)\n")
        ok("new", "page", "U")
        XCTAssertTrue(String(decoding: run(["undo", "U"]).stdout, as: UTF8.self).hasPrefix("Deshecho: añadir página (#"))
    }

    func test_exportImportRoundTrip() throws {
        ok("new", "notebook", "Viaje", "--pages", "2")
        ok("new", "stroke", "Viaje", "--random", "10", "--seed", "3", "--page", "2")
        ok("new", "text", "Viaje", "Itinerario", "--page", "1")
        let png = scratch.appendingPathComponent("p.png")
        try makePNG(width: 8, height: 8).write(to: png)
        ok("new", "image", "Viaje", png.path)
        let file = scratch.appendingPathComponent("viaje.libreta")
        let e = ok("export", "Viaje", "-o", file.path)
        XCTAssertEqual(e["file"]?.stringValue, file.path)
        let bytes = try Data(contentsOf: file)
        XCTAssertEqual(e["bytes"]?.intValue, bytes.count)
        XCTAssertEqual(CanonicalJSON.data(try JSONValue.parse(bytes)), bytes, "canonical")
        // Default name in the current directory, and stdout.
        ok("export", "Viaje")
        XCTAssertEqual(try Data(contentsOf: scratch.appendingPathComponent("Viaje.libreta")), bytes)
        let stdout = run(["export", "Viaje", "-o", "-"])
        XCTAssertEqual(stdout.stdout, bytes)

        // Into another library: same content.
        let other = scratch.appendingPathComponent("other-home")
        let imported = run(["import", file.path, "--json"], env: ["LIBRETA_HOME": other.path])
        XCTAssertEqual(imported.status, 0, imported.stderr)
        XCTAssertEqual(imported.json["pageCount"]?.intValue, 2)
        XCTAssertEqual(imported.json["elementCount"]?.intValue, 12)
        XCTAssertEqual(imported.json["assetCount"]?.intValue, 1)
        let reexport = run(["export", "Viaje", "-o", "-"], env: ["LIBRETA_HOME": other.path])
        XCTAssertEqual(reexport.stdout.count, bytes.count, "same size: only ids and notebook timestamps change")

        // Damaged files are refused in Spanish and leave nothing behind.
        let bad = scratch.appendingPathComponent("bad.libreta")
        try Data("{\"format\":\"libreta\",\"version\":9}".utf8).write(to: bad)
        let err = fails(["import", bad.path], code: "invalid", exit: 4)
        XCTAssertEqual(err["message"]?.stringValue, "El archivo .libreta es de una versión más nueva (9)")
        XCTAssertEqual(ok("list")["notebooks"]?.arrayValue?.count, 1)
    }

    func test_libretaHomeIsolation() {
        ok("new", "notebook", "Aislada")
        let other = scratch.appendingPathComponent("h2")
        let r = run(["list", "--json"], env: ["LIBRETA_HOME": other.path])
        XCTAssertEqual(r.json["notebooks"]?.arrayValue?.count, 0)
    }

    /// A small opaque PNG made with ImageIO.
    func makePNG(width: Int, height: Int) throws -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}
