import XCTest
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// `show --toc` and `search --book --hits` (the CLI parts of the reader half).
extension CLITests {
    static var readerFiles: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/reader/files")
    }

    func testReaderTocAndInBookHits() throws {
        let src = Self.readerFiles
        let pdf = inputs.appendingPathComponent("esquema.pdf"), epub = inputs.appendingPathComponent("muestra3.epub")
        try FileManager.default.copyItem(at: src.appendingPathComponent("esquema.pdf"), to: pdf)
        try FileManager.default.copyItem(at: src.appendingPathComponent("muestra3.epub"), to: epub)
        let add = try run(["add", pdf.path, epub.path])
        XCTAssertEqual(add.code, 0, add.err)
        let ids = add.out?["results"]?.arrayValue?.compactMap { $0["book"]?["id"]?.stringValue } ?? []
        guard ids.count == 2 else { return XCTFail("Expected two imports: \(add.text)") }

        // show --toc: the whole outline, nested, with 1-based pages.
        let show = try run(["show", ids[0], "--toc"])
        XCTAssertEqual(show.code, 0, show.err)
        let outline = show.out?["outline"]?.arrayValue ?? []
        XCTAssertEqual(outline.map { $0["title"]?.stringValue }, ["Parte I · Fundamentos", "Parte II", "Sin destino aquí"])
        XCTAssertEqual(outline[0]["children"]?.arrayValue?.first?["target"]?["page"]?.intValue, 3)
        XCTAssertEqual(outline[2]["target"], .null)
        XCTAssertNil(try run(["show", ids[0]]).out?["outline"])
        let text = try run(["show", ids[0], "--toc"], json: false).text
        XCTAssertTrue(text.contains("Índice"), text)
        XCTAssertTrue(text.contains("    1. Introducción · p. 1"), text)
        XCTAssertTrue(text.contains("Sin destino aquí · Sin destino"), text)
        let etoc = try run(["show", ids[1], "--toc"])
        let firstPart = etoc.out?["outline"]?.arrayValue?.first?["children"]?.arrayValue ?? []
        XCTAssertEqual(firstPart.last?["target"]?["kind"]?.stringValue, "epub")

        // search --book --hits: each occurrence with its geometry.
        let hits = try run(["search", "campo eléctrico", "--book", ids[0], "--hits"])
        XCTAssertEqual(hits.code, 0, hits.err)
        let list = hits.out?["hits"]?.arrayValue ?? []
        XCTAssertEqual(list.map { $0["unit"]?.intValue }, [3, 4])
        XCTAssertEqual(list.first?["label"]?.stringValue, "p. 1")
        XCTAssertEqual(list.first?["quads"]?.arrayValue?.count, 1)
        let ehits = try run(["search", "campo eléctrico", "--book", ids[1], "--hits"])
        XCTAssertEqual(ehits.out?["hits"]?.arrayValue?.count, 3)
        XCTAssertNotNil(ehits.out?["hits"]?.arrayValue?.first?["start"]?["path"])
        let short = try run(["search", "el", "--book", ids[0], "--hits"])
        XCTAssertEqual(short.out?["shortQuery"]?.boolValue, true)
        XCTAssertEqual(try run(["search", "campo", "--hits"]).code, 2)
        let plain = try run(["search", "campo eléctrico", "--book", ids[0], "--hits"], json: false).text
        XCTAssertTrue(plain.hasPrefix("Apariciones: 2"), plain)
    }
}
