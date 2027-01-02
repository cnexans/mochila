import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Image import and `.libreta` export/import.
final class AssetExchangeTests: LibretaTestCase {
    // MARK: Images

    func test_pngAndJpegKeptAsIs() throws {
        let png = TestImages.make(width: 300, height: 200, alpha: true)
        let a = try store.importImage(data: png)
        XCTAssertEqual(a.id, AssetInspector.sha256(png))
        XCTAssertEqual(a.mime, "image/png")
        XCTAssertEqual([a.width, a.height], [300, 200])
        XCTAssertEqual(try store.assetData(a.id), png)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("assets/\(a.id.prefix(2))/\(a.id)").path))
        XCTAssertEqual(try store.importImage(data: png), a, "deduplicated")
        let jpg = TestImages.make(width: 100, height: 50, type: "public.jpeg")
        XCTAssertEqual(try store.importImage(data: jpg).id, AssetInspector.sha256(jpg))
    }

    func test_largeImagesDownscaled_heicToJpeg_orientationApplied() throws {
        let big = try store.importImage(data: TestImages.make(width: 5000, height: 2500, alpha: true))
        XCTAssertEqual(big.mime, "image/png")
        XCTAssertEqual([big.width, big.height], [4096, 2048])
        XCTAssertEqual(AssetInspector.imageSize(of: try store.assetData(big.id))?.width, 4096)
        let heic = try store.importImage(data: TestImages.make(width: 64, height: 32, type: "public.heic"))
        XCTAssertEqual(heic.mime, "image/jpeg")
        XCTAssertEqual(AssetInspector.mimeType(of: try store.assetData(heic.id)), "image/jpeg")
        let rotated = try store.importImage(data: TestImages.make(width: 60, height: 20, type: "public.jpeg", orientation: 6))
        XCTAssertEqual([rotated.width, rotated.height], [20, 60])
        XCTAssertEqual(AssetInspector.orientation(of: try store.assetData(rotated.id)), 1, "orientation baked in")
        let gif = try store.importImage(data: TestImages.make(width: 10, height: 10, type: "com.compuserve.gif"))
        XCTAssertTrue(["image/png", "image/jpeg"].contains(gif.mime))
    }

    func test_imageGuards() throws {
        XCTAssertThrowsError(try store.importImage(data: Data("no soy una imagen".utf8))) {
            XCTAssertEqual(($0 as? LibretaError)?.message, "El archivo no es una imagen compatible")
        }
        XCTAssertThrowsError(try store.importImage(data: TestImages.declaredPNG(width: 20000, height: 20000))) {
            XCTAssertTrue(($0 as? LibretaError)?.message.contains("100 megapíxeles") ?? false, "\($0)")
        }
        XCTAssertThrowsError(try store.importImage(data: Data(count: ImageImport.maxInputBytes + 1))) {
            XCTAssertEqual(($0 as? LibretaError)?.message, "La imagen supera el máximo de 50 MB")
        }
        XCTAssertEqual(try store.db.scalarInt("SELECT COUNT(*) FROM assets"), 0)
    }

    func test_garbageCollection() throws {
        let used = try store.importImage(data: TestImages.make(width: 8, height: 8))
        let unused = try store.importImage(data: TestImages.make(width: 9, height: 9))
        let n = try makeNotebook()
        try store.addElement(.image(ImageData(frame: Rect(x: 0, y: 0, w: 8, h: 8), assetId: used.id)), pageId: try firstPage(n).id)
        XCTAssertEqual(try store.collectGarbage(), 1)
        XCTAssertNil(try store.asset(unused.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.assetURL(unused.id).path))
        XCTAssertNotNil(try store.asset(used.id))
    }

    // MARK: .libreta

    /// A notebook with every kind of content.
    func richNotebook() throws -> Notebook {
        let n = try store.createNotebook(title: "Física II", cover: CoverSpec(design: .linen, color: "#D8CBB0"),
                                         paper: PaperSpec(template: .grid5, color: .white, size: .letter))
        let p1 = try firstPage(n)
        let img = try store.importImage(data: TestImages.make(width: 30, height: 20))
        try store.addElements([try stroke(), text("Ley de **Newton** $F=ma$"),
                               .image(ImageData(frame: Rect(x: 10.5, y: 20.25, w: 30, h: 20), rotation: 12.5,
                                                crop: Rect(x: 0, y: 0, w: 15, h: 10), assetId: img.id))], pageId: p1.id)
        let pdf = try store.storeAsset(data: TestImages.pdf(pages: 2), mime: "application/pdf", pageCount: 2)
        let pdfPages = try store.insertPages(notebookId: n.id, at: .end, specs: [
            (PaperSpec(template: .blank, color: .white, width: 300, height: 400), .pdf(assetId: pdf.id, pageIndex: 0)),
            (PaperSpec(template: .blank, color: .white, width: 300, height: 400), .pdf(assetId: pdf.id, pageIndex: 1)),
        ])
        try store.addElement(try stroke(5, 5, 50, 80, tool: .highlighter, color: "#FFE15A59", width: 12), pageId: pdfPages[1].id)
        try store.setBookmarked(pdfPages[0].id, true)
        let trashed = try store.addPage(notebookId: n.id)
        try store.addElement(text("en la papelera"), pageId: trashed.id)
        try store.deletePages([trashed.id])
        return try store.requireNotebook(n.id)
    }

    func test_exportIsDeterministicAndRoundTrips() throws {
        let n = try richNotebook()
        let a = try store.exportNotebook(n.id)
        XCTAssertEqual(try store.exportNotebook(n.id), a, "same bytes every time")
        let root = try JSONValue.parse(a)
        XCTAssertEqual(CanonicalJSON.data(root), a, "the file is canonical JSON")
        XCTAssertEqual(root["format"], .string("libreta"))
        XCTAssertEqual(root["pages"]?.arrayValue?.count, 3, "trashed pages are not exported")
        XCTAssertEqual(root["assets"]?.arrayValue?.map { $0["mime"]?.stringValue }, ["image/png", "application/pdf"], "assets by first use")

        // Import into another library: same content, new ids.
        let otherHome = home.appendingPathComponent("other")
        let other = try LibretaStore(home: otherHome)
        let r = try other.importNotebook(a)
        XCTAssertNotEqual(r.notebook.id, n.id)
        XCTAssertEqual(r.pageCount, 3)
        XCTAssertEqual(r.elementCount, 4, "elements of trashed pages are not exported")
        XCTAssertEqual(r.assetCount, 2)
        let b = try other.exportNotebook(r.notebook.id)
        XCTAssertEqual(try normalized(a), try normalized(b))
        XCTAssertEqual(try other.integrityCheck(), "ok")
        XCTAssertEqual(try other.search("newton").count, 1)
        // Importing twice gives two notebooks.
        try other.importNotebook(a)
        XCTAssertEqual(try other.notebooks().count, 2)
    }

    /// Replaces ids by their order of appearance and drops the notebook's timestamps.
    func normalized(_ data: Data) throws -> JSONValue {
        var root = try JSONValue.parse(data).objectValue!
        var nb = root["notebook"]!.objectValue!
        nb["createdAt"] = nil; nb["updatedAt"] = nil
        root["notebook"] = .object(nb)
        var text = CanonicalJSON.string(.object(root))
        var map: [String: String] = [:]
        let regex = try NSRegularExpression(pattern: "\"([a-km-np-z2-9]{16})\"")
        for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let id = String(text[Range(m.range(at: 1), in: text)!])
            if map[id] == nil { map[id] = "ID\(map.count)" }
        }
        for (id, name) in map { text = text.replacingOccurrences(of: id, with: name) }
        return try JSONValue.parse(text)
    }

    /// A second-generation paper (page or default) marks the file as newer, so earlier versions ask for an update; any
    /// other notebook is written exactly as before, version 1.
    func test_newPapersRaiseTheExchangeVersion() throws {
        func version(_ paper: PaperSpec, page: PaperSpec? = nil) throws -> Int? {
            let n = try store.createNotebook(title: "Papel", paper: paper)
            if let page { try store.addPage(notebookId: n.id, paper: page) }
            let data = try store.exportNotebook(n.id)
            let copy = try store.importNotebook(data).notebook
            XCTAssertEqual(copy.defaultPaper, paper)
            XCTAssertEqual(try store.pages(notebookId: copy.id).map(\.paper), [paper] + (page.map { [$0] } ?? []))
            return try JSONValue.parse(data)["version"]?.intValue
        }
        let old = PaperSpec(template: .cornell, color: .white, size: .a4), new = PaperSpec(template: .guitarTab, color: .black, size: .a5)
        XCTAssertEqual(try version(old), 1)
        XCTAssertEqual(try version(new), 3)
        XCTAssertEqual(try version(old, page: new), 3)
    }

    func test_importRejectsMalformedFilesInSpanish() throws {
        let n = try richNotebook()
        let good = try JSONValue.parse(try store.exportNotebook(n.id)).objectValue!
        func attempt(_ mutate: (inout [String: JSONValue]) -> Void) -> String? {
            var o = good
            mutate(&o)
            do { try store.importNotebook(CanonicalJSON.data(.object(o))); return nil } catch {
                return (error as? LibretaError)?.message
            }
        }
        XCTAssertThrowsError(try store.importNotebook(Data("no es json".utf8))) {
            XCTAssertEqual(($0 as? LibretaError)?.message, "El archivo no es una libreta válida (.libreta): no es JSON válido")
        }
        XCTAssertEqual(attempt { $0["format"] = .string("lienzo") }, "El archivo no es una libreta (.libreta)")
        XCTAssertEqual(attempt { $0["version"] = .int(2) }, "El archivo .libreta es de una versión más nueva (2)")
        XCTAssertEqual(attempt { $0["pages"] = .array([]) }, "El archivo .libreta no tiene páginas")
        // Assets already in the library need not travel; in another library they must.
        XCTAssertNil(attempt { $0["assets"] = .array([]) })
        var noAssets = good
        noAssets["assets"] = .array([])
        let fresh = try LibretaStore(home: home.appendingPathComponent("fresh"))
        XCTAssertThrowsError(try fresh.importNotebook(CanonicalJSON.data(.object(noAssets)))) {
            XCTAssertEqual(($0 as? LibretaError)?.message.hasPrefix("Falta un recurso en el archivo .libreta"), true)
        }
        XCTAssertEqual(attempt { o in
            var a = o["assets"]!.arrayValue!
            var first = a[0].objectValue!
            first["data"] = .string(Data("otra cosa".utf8).base64EncodedString())
            a[0] = .object(first)
            o["assets"] = .array(a)
        }?.contains("su sha256 no coincide"), true)
        XCTAssertEqual(attempt { o in
            var e = o["elements"]!.arrayValue!
            var first = e[0].objectValue!
            first["stroke"] = .string("AAAA")
            e[0] = .object(first)
            o["elements"] = .array(e)
        }?.hasPrefix("Trazo dañado"), true)
        XCTAssertEqual(attempt { o in
            var e = o["elements"]!.arrayValue!
            var first = e[0].objectValue!
            first["pageId"] = .string("zzzzzzzzzzzzzzzz")
            e[0] = .object(first)
            o["elements"] = .array(e)
        }, "elemento 1: pageId no es una página del archivo")
        XCTAssertEqual(try store.notebooks().count, 2, "failed imports leave nothing behind (one import succeeded)")
        XCTAssertEqual(try fresh.notebooks().count, 0)
        try assertIntegrity()
    }
}
