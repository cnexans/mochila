import XCTest
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// Review round 3 regressions that need a file (the pure rules are pinned in conformance/pure).
final class Round3Tests: XCTestCase {
    func opfEPUB(_ metadata: String) throws -> EPUBPackage {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("r3-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: url) }
        let z = try ZipWriter(url: url)
        try z.add(name: "mimetype", data: Data("application/epub+zip".utf8))
        try z.add(name: "META-INF/container.xml", data: Data("""
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """.utf8))
        try z.add(name: "content.opf", data: Data("""
            <?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Libro</dc:title>\(metadata)</metadata><manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c"/></spine></package>
            """.utf8))
        try z.add(name: "c.xhtml", data: Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Hola</p></body></html>".utf8))
        try z.finish()
        return try EPUBPackage(url: url)
    }

    /// Building Microservices' OPF: `<dc:creator>Newman, Sam;</dc:creator>` with `dcterms:creator` «Sam Newman».
    func testEPUBAuthorPrefersDctermsCreatorAndInverts() throws {
        XCTAssertEqual(try opfEPUB("<dc:creator>Newman, Sam;</dc:creator><meta property=\"dcterms:creator\">Sam Newman</meta>").metadata.authors,
                       ["Sam Newman"])
        XCTAssertEqual(try opfEPUB("<dc:creator>Newman, Sam;</dc:creator>").metadata.authors, ["Sam Newman"])
        XCTAssertEqual(try opfEPUB("<dc:creator>King, Jr., Martin Luther</dc:creator>").metadata.authors, ["King, Jr., Martin Luther"])
        XCTAssertEqual(try opfEPUB("<dc:creator>Wizards RPG Team</dc:creator>").metadata.authors, ["Wizards RPG Team"])
    }

    /// Hsu's Schaum: Info «Hwei P. Hsu», XMP dc:creator «Addison»; Wizards: «Wizards of the Coast» vs «Desconocido».
    func testJunkXMPAuthorDoesNotReplaceInfo() {
        XCTAssertEqual(PDFBookMetadata.author(info: "Hwei P. Hsu", creator: nil, xmp: ["Addison"]), "Hwei P. Hsu")
        XCTAssertEqual(PDFBookMetadata.author(info: "Wizards of the Coast", creator: "OCRmyPDF", xmp: ["Desconocido"]), "Wizards of the Coast")
        XCTAssertEqual(PDFBookMetadata.author(info: "Martin Fowler", creator: nil, xmp: ["Administrator"]), "Martin Fowler")
        XCTAssertEqual(PDFBookMetadata.author(info: nil, creator: nil, xmp: ["Ana Paz", "Bea Ruiz"]), "Ana Paz, Bea Ruiz")
    }
}
