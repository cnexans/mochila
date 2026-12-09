import Foundation
import LienzoCore
import XCTest

/// Markdown import and `.lienzo` export/import.
final class ImportExportTests: CLITestCase {
    let outline = """
    # Estrategia 2027

    ## Producto
    - Onboarding
      - Tutorial interactivo
    - Plantillas

    ## Marketing
    Texto de contexto para marketing.
    - Newsletter
    """

    func test_CA5_markdownImportAsMindmap_createsConnectedTree() throws {
        makeBoard("Docs")
        let md = try writeText("estrategia.md", outline)
        let j = ok("import", md.path, "--as", "mindmap", "--parent", "Docs")
        XCTAssertEqual(j["createdBoard"]?.boolValue, true)
        XCTAssertEqual(j["path"]?.stringValue, "/Docs/Estrategia 2027")
        XCTAssertEqual(j["mode"]?.stringValue, "mindmap")
        let itemIds = j["itemIds"]?.array ?? []
        let connectionIds = j["connectionIds"]?.array ?? []
        XCTAssertGreaterThanOrEqual(itemIds.count, 6)
        XCTAssertEqual(connectionIds.count, itemIds.count - 1, "a tree: every node but the root has a parent edge")

        let show = ok("show", "/Docs/Estrategia 2027")
        let notes = show["items"]?.array ?? []
        let byText = Dictionary(notes.compactMap { n -> (String, String)? in
            guard let t = n["content"]?["text"]?.stringValue, let id = n["id"]?.stringValue else { return nil }
            return (String(t.split(separator: "\n").first ?? ""), id)
        }, uniquingKeysWith: { a, _ in a })
        let conns = show["connections"]?.array ?? []
        func connected(_ from: String, _ to: String) -> Bool {
            conns.contains { $0["fromId"]?.stringValue == byText[from] && $0["toId"]?.stringValue == byText[to] }
        }
        XCTAssertTrue(connected("Producto", "Onboarding"))
        XCTAssertTrue(connected("Onboarding", "Tutorial interactivo"))
        XCTAssertTrue(connected("Marketing", "Newsletter"))
        XCTAssertTrue(connected("Estrategia 2027", "Producto"))
        let top = notes.first { $0["id"]?.stringValue == byText["Estrategia 2027"] }
        XCTAssertEqual(top?["color"]?.stringValue, "yellow", "top-level heading is yellow")
        let marketing = notes.first { $0["id"]?.stringValue == byText["Marketing"] }
        XCTAssertTrue(marketing?["content"]?["text"]?.stringValue?.contains("Texto de contexto") == true)

        // Same as an agent would see it: a connected map in markdown.
        let mdOut = run(["show", "/Docs/Estrategia 2027", "--format", "md"]).stdoutText
        XCTAssertTrue(mdOut.contains("## Connections"))
    }

    func test_markdownImport_notesModeIntoExistingBoard_andStdin() {
        makeBoard("Inbox")
        makeNote("Inbox", "Already here")
        let j = okArgs(["import", "-", "--board", "Inbox", "--as", "notes"], stdin: Data(outline.utf8))
        XCTAssertEqual(j["createdBoard"]?.boolValue, false)
        XCTAssertEqual(j["connectionIds"]?.array.count, 0)
        XCTAssertGreaterThanOrEqual(j["itemIds"]?.array.count ?? 0, 2)
        XCTAssertEqual(items("Inbox").count, 1 + (j["itemIds"]?.array.count ?? 0))
        fails(["import", "-", "--board", "Inbox", "--parent", "/"], code: "invalid", exit: 2, stdin: Data(outline.utf8))
        fails(["import", "-", "--as", "notes"], code: "invalid", exit: 2, stdin: Data())
    }

    func test_CA12_lienzoExportImportRoundtrip_withImageAndRefCard() throws {
        makeBoard("Viaje")
        makeBoard("Fotos", parent: "/Viaje")
        let png = try writeFile("foto.png", Self.pngData)
        let image = ok("add", "image", "/Viaje/Fotos", png.path, "--title", "Atardecer")
        let assetId = try XCTUnwrap(image["item"]?["content"]?["assetId"]?.stringValue)
        let a = makeNote("Viaje", "Itinerario")
        let b = makeNote("Viaje", "Presupuesto")
        ok("connect", a, b, "--label", "condiciona")

        let file = scratch.appendingPathComponent("viaje.lienzo")
        let exported = ok("export", "Viaje", "--format", "lienzo", "--with-children", "-o", file.path)
        XCTAssertEqual(exported["format"]?.stringValue, "lienzo")
        let archive = try LienzoArchive.decode(Data(contentsOf: file))
        XCTAssertEqual(archive.boards.count, 2)
        XCTAssertEqual(archive.assets.first?.id, assetId)
        XCTAssertNotNil(archive.assets.first?.data, ".lienzo embeds image bytes")

        // Import into a different library ("another map") under a parent, leaving a ref card.
        let otherHome = home.deletingLastPathComponent().appendingPathComponent("other")
        let env = ["LIENZO_HOME": otherHome.path]
        okArgs(["board", "new", "Mapa"], env: env)
        let imported = okArgs(["import", file.path, "--parent", "Mapa", "--link-from", "Mapa"], env: env)
        XCTAssertEqual(imported["boardCount"]?.int, 2)
        XCTAssertEqual(imported["assetCount"]?.int, 1)
        XCTAssertEqual(imported["connectionCount"]?.int, 1)
        XCTAssertEqual(imported["path"]?.stringValue, "/Mapa/Viaje")
        let refCard = try XCTUnwrap(imported["refCardId"]?.stringValue)
        let rootId = try XCTUnwrap(imported["rootBoardId"]?.stringValue)
        XCTAssertNotEqual(rootId, archive.root, "new ids are assigned")

        let mapa = okArgs(["ls", "Mapa"], env: env)["items"]?.array ?? []
        let ref = mapa.first { $0["id"]?.stringValue == refCard }
        XCTAssertEqual(ref?["kind"]?.stringValue, "ref")
        XCTAssertEqual(ref?["linkedBoardId"]?.stringValue, rootId)

        let fotos = okArgs(["ls", "/Mapa/Viaje/Fotos"], env: env)["items"]?.array ?? []
        XCTAssertEqual(fotos.first?["kind"]?.stringValue, "image")
        let detail = okArgs(["cat", try XCTUnwrap(fotos.first?["id"]?.stringValue)], env: env)
        XCTAssertEqual(detail["asset"]?["id"]?.stringValue, assetId)
        let assetFile = otherHome.appendingPathComponent("assets/\(assetId)")
        XCTAssertEqual(try Data(contentsOf: assetFile), Self.pngData, "image bytes copied into the other library")

        // Importing into the same library also works and creates fresh ids.
        let again = ok("import", file.path)
        XCTAssertEqual(again["path"]?.stringValue, "/Viaje", "root-level import")
        XCTAssertEqual(ok("boards").array.filter { $0["title"]?.stringValue == "Viaje" }.count, 2)
    }

    func test_importArchive_rejectsGarbageAndBoardFlag() throws {
        let bad = try writeText("bad.lienzo", #"{"format":"zip"}"#)
        fails(["import", bad.path], code: "invalid", exit: 2)
        makeBoard("X")
        let good = scratch.appendingPathComponent("x.lienzo")
        ok("export", "X", "-o", good.path)
        fails(["import", good.path, "--board", "X"], code: "invalid", exit: 2)
    }
}
