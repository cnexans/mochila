import XCTest
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

final class RulesTests: XCTestCase {
    func testISBN() {
        XCTAssertEqual(ISBN.normalize("978-84-376-0494-7"), "9788437604947")
        XCTAssertEqual(ISBN.normalize("0-306-40615-x"), "030640615X")
        XCTAssertNil(ISBN.normalize("97884abc"))
        XCTAssertNil(ISBN.normalize("03064X0615"))
        XCTAssertTrue(ISBN.isValid("9788437604947"))
        XCTAssertTrue(ISBN.isValid("0306406152"))
        XCTAssertFalse(ISBN.isValid("9788437604948"))
        XCTAssertEqual(ISBN.twins("0306406152"), ["9780306406157"])
        XCTAssertEqual(ISBN.twins("9780306406157"), ["0306406152"])
        XCTAssertEqual(ISBN.find(in: "Copyright 2001. ISBN-13: 978-84-376-0494-7 Impreso"), "9788437604947")
        XCTAssertEqual(ISBN.find(in: "isbn 0 306 40615 2"), "0306406152")
        XCTAssertNil(ISBN.find(in: "ISBN 1234567890123"))
        XCTAssertNil(ISBN.find(in: "MISBN 9788437604947"))
        XCTAssertThrowsError(try ISBN.forEdit("97a"))
        XCTAssertEqual(try ISBN.forEdit("978-84-376-0494-8").warning, ISBN.badChecksum)
        XCTAssertEqual(try ISBN.forEdit("").isbn, "")
    }

    func testFilenameParse() {
        let a = FilenameParser.parse("Ruel V. Churchill - Variable compleja (1960).pdf")
        XCTAssertEqual(a.author, "Ruel V. Churchill"); XCTAssertEqual(a.title, "Variable compleja"); XCTAssertEqual(a.year, 1960)
        let b = FilenameParser.parse("Calculo_infinitesimal_2004.pdf")
        XCTAssertNil(b.author); XCTAssertEqual(b.title, "Calculo infinitesimal"); XCTAssertEqual(b.year, 2004)
        let c = FilenameParser.parse("Apuntes (0999).pdf")
        XCTAssertEqual(c.title, "Apuntes"); XCTAssertNil(c.year)
        XCTAssertEqual(FilenameParser.parse(" - solo.pdf").title, "- solo")
        XCTAssertEqual(FilenameParser.parse("Ana – Título.epub").author, "Ana")
    }

    func testAuthors() {
        XCTAssertEqual(AuthorList.split("Churchill, Ruel V."), ["Churchill, Ruel V."])
        XCTAssertEqual(AuthorList.split("Ruel V. Churchill, James Brown"), ["Ruel V. Churchill", "James Brown"])
        XCTAssertEqual(AuthorList.split("Sears; Zemansky & Young y Freedman and Ford"), ["Sears", "Zemansky", "Young", "Freedman", "Ford"])
        XCTAssertTrue(AuthorList.isJunk("Administrator", creator: nil))
        XCTAssertTrue(AuthorList.isJunk("a@b.c", creator: nil))
        XCTAssertTrue(AuthorList.isJunk("Word", creator: "word"))
        XCTAssertFalse(AuthorList.isJunk("Ana López", creator: "Word"))
    }

    func testFileNaming() {
        XCTAssertEqual(FileNaming.name(author: "Ruel V. Churchill", title: "Variable compleja", year: 1960, ext: "PDF"),
                       "Ruel V. Churchill - Variable compleja (1960).pdf")
        XCTAssertEqual(FileNaming.name(author: "Francis Sears; Mark Zemansky", title: "Física", year: nil, ext: "pdf"), "Sears, Zemansky - Física.pdf")
        XCTAssertEqual(FileNaming.name(author: "Ana Uno; Bea Dos; Ceci Tres; Dani Cuatro", title: "T", year: nil, ext: "pdf"), "Uno et al. - T.pdf")
        XCTAssertEqual(FileNaming.name(author: "", title: "Qué: es/esto? <ya>", year: 2000, ext: "epub"), "Qué - es-esto ya (2000).epub")
        XCTAssertEqual(FileNaming.name(author: "", title: "...oculto", year: nil, ext: "pdf"), "oculto.pdf")
        let long = FileNaming.name(author: "", title: String(repeating: "é", count: 300), year: nil, ext: "pdf")
        XCTAssertLessThanOrEqual(long.utf8.count + " (99)".utf8.count, FileNaming.maxBytes)
        XCTAssertTrue(long.hasSuffix("….pdf"))
        XCTAssertEqual(FileNaming.numbered("a b.pdf", 2), "a b (2).pdf")
    }

    func testTextKeysAndTags() {
        XCTAssertEqual(TextKey.lower("ΟΔΟΣ"), "οδοσ")
        XCTAssertEqual(TagRules.key(TagRules.clean("Año  Teórico")), TagRules.key("año teorico"))
        XCTAssertNotEqual(TagRules.key("año"), TagRules.key("ano"))
        XCTAssertEqual(TextKey.coverTitleKey("  Ñandú  Azul "), "nandu azul")
    }

    func testLengthAndMetadataRules() {
        XCTAssertEqual(LengthBucket(pages: 99), .corto)
        XCTAssertEqual(LengthBucket(pages: 100), .medio)
        XCTAssertEqual(LengthBucket(pages: 300), .medio); XCTAssertEqual(LengthBucket(pages: 301), .largo)
        XCTAssertEqual(MetadataRules.language("ES_ar"), "es-ar")
        XCTAssertEqual(MetadataRules.language("español"), "")
        XCTAssertEqual(MetadataRules.year(in: "c. 1899-05-01"), 1899)
        XCTAssertNil(MetadataRules.year(in: "12345"))
        XCTAssertEqual(MetadataRules.clean(" a\u{0007}\n b ", max: 10), "a b")
    }

    func testPaletteAndTint() {
        XCTAssertEqual(CoverPalette.fnv1a(""), 0x811C9DC5)
        XCTAssertEqual(CoverPalette.fnv1a("a"), 0xE40C292C)
        XCTAssertEqual(CoverPalette.automaticIndex(title: "Sin Título"), CoverPalette.automaticIndex(title: "sin titulo"))
        XCTAssertEqual(CoverPalette.color(title: "x", colorId: "ocre").ink, "#2A2418")
        let t = FocusTint.background("#2F5D50")
        XCTAssertTrue(t.hasPrefix("#") && t.count == 7)
        XCTAssertEqual(FocusTint.background("#FFFFFF"), "#4D4D4D")
    }

    func testCoverLayout() {
        for variant in CoverLayout.Variant.allCases {
            for (title, author) in [("Cien años de soledad", "Gabriel García Márquez"),
                                    ("Introduction to Algorithms", "Thomas H. Cormen; Charles E. Leiserson; Ronald L. Rivest; Clifford Stein"),
                                    (String(repeating: "Supercalifragilístico ", count: 12), ""),
                                    ("", "Anónimo"), ("東京の本と🙂", "Ana")] {
                let l = CoverLayout.make(title: title, author: author, variant: variant)
                XCTAssertFalse(l.title.lines.isEmpty)
                XCTAssertLessThanOrEqual(l.title.lines.count, variant == .full ? 5 : 4)
                for line in l.title.lines + (l.author?.lines ?? []) {
                    XCTAssertLessThanOrEqual(line.width, 800.01, "\(title) \(variant) «\(line.text)»")
                    XCTAssertEqual(line.clusters.first?.x, 100)
                }
                if let a = l.author { XCTAssertLessThanOrEqual(a.lines.count, variant == .full ? 2 : 1) }
                XCTAssertEqual(CanonicalJSON.string(l.json), CanonicalJSON.string(CoverLayout.make(title: title, author: author, variant: variant).json))
            }
        }
        let empty = CoverLayout.make(title: "  ", author: "")
        XCTAssertEqual(empty.title.lines.map(\.text), ["Sin título"])
        XCTAssertNil(empty.author)
        let four = CoverLayout.make(title: "T", author: "A Uno; B Dos; C Tres; D Cuatro; E Cinco; F Seis; G Siete; H Ocho; I Nueve; J Diez; K Once; L Doce")
        XCTAssertEqual(four.author?.lines.count, 2)
        XCTAssertTrue(four.author?.lines.last?.text.hasSuffix("ET AL.") ?? false)
        XCTAssertEqual(CoverClusters.split("e\u{301}🇦🇷👍🏽a"), ["e\u{301}", "🇦🇷", "👍🏽", "a"])
        XCTAssertGreaterThan(FontMetrics.stixTwoTextSemiBold.codePointCount, 500)
        XCTAssertNotNil(FontMetrics.interMedium.advance(0x41))
    }

    func testSearchQueryBuilder() {
        XCTAssertEqual(SearchQueryBuilder.terms("¿Año, teórico-práctico?"), ["Año", "teórico", "práctico"])
        XCTAssertEqual(SearchQueryBuilder.allTerms(["de", "historia"]), "\"de\" AND \"historia\"*")
        XCTAssertEqual(SearchQueryBuilder.phrase(["de", "historia"]), "\"de historia\"*")
        XCTAssertFalse(SearchQueryBuilder.searchesText(["de", "la"]))
        let (t, m) = Search.parseSnippet("…a \u{1}año\u{2} b")
        XCTAssertEqual(t, "…a año b"); XCTAssertEqual(m, [[3, 6]])
        func hit(_ b: String, _ u: Int) -> TextHit { TextHit(bookId: b, title: b, unit: u, page: u, pageLabel: nil, chapter: nil, text: "", matches: []) }
        let p = SearchPreview.rows([hit("a", 1), hit("a", 2), hit("a", 3), hit("b", 1), hit("c", 1), hit("c", 2)])
        XCTAssertEqual(p.rows.map { "\($0.bookId)\($0.unit)" }, ["a1", "a2", "b1", "c1"])
        XCTAssertEqual(p.more["a"], 1); XCTAssertEqual(p.more["c"], 1)
    }
}

final class ParserTests: XCTestCase {
    func testXML() throws {
        let e = try XMLReader.parse("<?xml version=\"1.0\"?><!DOCTYPE html><a xmlns=\"u\" xmlns:x=\"v\" x:k=\"1 &amp; 2\"><b>caf&eacute; &#241;<![CDATA[<c>]]></b><!-- c --></a>")
        XCTAssertEqual(e.namespace, "u")
        XCTAssertEqual(e.attribute(local: "k", namespace: "v"), "1 & 2")
        XCTAssertEqual(e.textContent, "café ñ<c>")
        XCTAssertThrowsError(try XMLReader.parse("<!DOCTYPE a [<!ENTITY x \"y\">]><a>&x;</a>"))
        XCTAssertThrowsError(try XMLReader.parse("<a>&nope;</a>"))
        XCTAssertThrowsError(try XMLReader.parse("<a><b></a>"))
        XCTAssertThrowsError(try XMLReader.parse(String(repeating: "<a>", count: 300) + String(repeating: "</a>", count: 300)))
        XCTAssertEqual(try XMLReader.parse(Data([0xEF, 0xBB, 0xBF]) + Data("<a>x</a>".utf8)).textContent, "x")
    }

    func testZipRoundTripAndLimits() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.zip")
        let w = try ZipWriter(url: url)
        try w.add(name: "mimetype", data: Data("x".utf8))
        try w.add(name: "dir/ñ.txt", data: Data(repeating: 65, count: 100_000))
        try w.finish()
        let r = try ZipReader(url: url)
        XCTAssertEqual(r.entries.map(\.name), ["mimetype", "dir/ñ.txt"])
        XCTAssertEqual(try r.read("dir/ñ.txt")?.count, 100_000)
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF43926)
        // Deterministic bytes.
        let url2 = dir.appendingPathComponent("b.zip")
        let w2 = try ZipWriter(url: url2)
        try w2.add(name: "mimetype", data: Data("x".utf8))
        try w2.add(name: "dir/ñ.txt", data: Data(repeating: 65, count: 100_000))
        try w2.finish()
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: url2))
        // Hostile names.
        for bad in ["../x", "/abs", "a\\b", "C:/x", "a/../../b"] {
            let u = dir.appendingPathComponent("bad.zip")
            let z = try ZipWriter(url: u)
            try z.add(name: bad, data: Data("x".utf8))
            try z.finish()
            XCTAssertThrowsError(try ZipReader(url: u), bad)
        }
        let dup = dir.appendingPathComponent("dup.zip")
        let z = try ZipWriter(url: dup)
        try z.add(name: "A.txt", data: Data("x".utf8))
        try z.add(name: "a.txt", data: Data("y".utf8))
        try z.finish()
        XCTAssertThrowsError(try ZipReader(url: dup))
    }

    func testDeflateBombIsRefused() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A deflated entry of 8 MiB of zeros (ratio ≫ 100:1) built by hand.
        let plain = Data(count: 8 << 20)
        let comp = try (plain as NSData).compressed(using: .zlib) as Data
        func le16(_ v: Int) -> Data { var x = UInt16(v).littleEndian; return Data(bytes: &x, count: 2) }
        func le32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
        let name = Data("z".utf8)
        let crc = CRC32.checksum(plain)
        var out = Data()
        let local: [Data] = [le32(0x04034B50), le16(20), le16(0), le16(8), le16(0), le16(0x21), le32(crc), le32(UInt32(comp.count)),
                             le32(UInt32(plain.count)), le16(1), le16(0), name, comp]
        for d in local { out.append(d) }
        let cd = out.count
        let central: [Data] = [le32(0x02014B50), le16(20), le16(20), le16(0), le16(8), le16(0), le16(0x21), le32(crc),
                               le32(UInt32(comp.count)), le32(UInt32(plain.count)), le16(1), le16(0), le16(0), le16(0), le16(0),
                               le32(0), le32(0), name]
        for d in central { out.append(d) }
        let cdSize = out.count - cd
        let end: [Data] = [le32(0x06054B50), le16(0), le16(0), le16(1), le16(1), le32(UInt32(cdSize)), le32(UInt32(cd)), le16(0)]
        for d in end { out.append(d) }
        let url = dir.appendingPathComponent("bomb.zip")
        try out.write(to: url)
        let r = try ZipReader(url: url)
        XCTAssertThrowsError(try r.read("z")) { XCTAssertTrue(($0 as? LibretaError)?.message.contains("bomba") ?? false, "\($0)") }
    }
}
