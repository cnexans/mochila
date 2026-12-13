import Foundation
import XCTest
@_spi(Lecturas) import LibretaCore
import LecturasCore

// Synthetic inputs for the app logic tests (never real user files). `Fixtures` is the core tests' generator
// (Tests/LecturasCoreTests/TestSupport.swift), repeated here because the app test bundle links the package products,
// not its test targets.

/// Synthetic inputs for tests (never real user files).
enum Fixtures {
    /// A PDF whose pages hold the given lines (Helvetica, WinAnsi), with Info /Title and /Author.
    /// `romanPages`: that many front-matter pages labelled i, ii, … then 1, 2, … (/PageLabels); `outline`: bookmarks
    /// (title, 1-based page).
    static func pdf(pages: [[String]], title: String? = nil, author: String? = nil, imageCover: Bool = false,
                    romanPages: Int = 0, outline: [(String, Int)] = []) -> Data {
        var objects: [Data] = []
        func add(_ s: String) -> Int { objects.append(Data(s.utf8)); return objects.count }
        func addData(_ d: Data) -> Int { objects.append(d); return objects.count }
        func esc(_ s: String) -> String {
            let b = s.data(using: .windowsCP1252, allowLossyConversion: true) ?? Data()
            return String(decoding: b, as: UTF8.self) == s ? s.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
                : String(b.map { Character(Unicode.Scalar($0)) }).replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        }
        func pdfString(_ s: String) -> String {
            if s.allSatisfy(\.isASCII) { return "(" + s + ")" }
            return "<FEFF" + s.utf16.map { String(format: "%04X", $0) }.joined() + ">"
        }
        let font = add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        var image: Int?
        if imageCover {
            var raw = Data()
            for y in 0..<30 { for x in 0..<20 { raw.append(contentsOf: [UInt8((x * 9) % 256), UInt8((y * 7) % 256), 120]) } }
            var d = Data("<< /Type /XObject /Subtype /Image /Width 20 /Height 30 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length \(raw.count) >>\nstream\n".utf8)
            d.append(raw); d.append(Data("\nendstream".utf8))
            image = addData(d)
        }
        let pagesId = objects.count + pages.count * 2 + 1
        var pageIds: [Int] = []
        for (i, lines) in pages.enumerated() {
            var ops: [String] = []
            if imageCover && i == 0 { ops.append("q 595 0 0 842 0 0 cm /Im1 Do Q") }
            var y = 780
            for l in lines { ops.append("BT /F1 11 Tf 50 \(y) Td (\(esc(l))) Tj ET"); y -= 18 }
            let content = ops.joined(separator: "\n")
            let bytes = content.data(using: .isoLatin1) ?? Data(content.utf8)
            var d = Data("<< /Length \(bytes.count) >>\nstream\n".utf8)
            d.append(bytes); d.append(Data("\nendstream".utf8))
            let c = addData(d)
            let res = "/Font << /F1 \(font) 0 R >>" + (image.map { " /XObject << /Im1 \($0) 0 R >>" } ?? "")
            pageIds.append(add("<< /Type /Page /Parent \(pagesId) 0 R /MediaBox [0 0 595 842] /Resources << \(res) >> /Contents \(c) 0 R >>"))
        }
        let pagesObj = add("<< /Type /Pages /Kids [\(pageIds.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(pageIds.count) >>")
        precondition(pagesObj == pagesId)
        var catalog = "/Type /Catalog /Pages \(pagesId) 0 R"
        if romanPages > 0 { catalog += " /PageLabels << /Nums [0 << /S /r >> \(romanPages) << /S /D >>] >>" }
        if !outline.isEmpty {
            let first = objects.count + 2
            let outlinesId = add("<< /Type /Outlines /First \(first) 0 R /Last \(first + outline.count - 1) 0 R /Count \(outline.count) >>")
            for (i, (t, page)) in outline.enumerated() {
                let id = first + i
                var item = "/Title \(pdfString(t)) /Parent \(outlinesId) 0 R /Dest [\(pageIds[max(0, min(page - 1, pageIds.count - 1))]) 0 R /Fit]"
                if i > 0 { item += " /Prev \(id - 1) 0 R" }
                if i < outline.count - 1 { item += " /Next \(id + 1) 0 R" }
                _ = add("<< \(item) >>")
            }
            catalog += " /Outlines \(outlinesId) 0 R"
        }
        let root = add("<< \(catalog) >>")
        var info = "/Producer (tests)"
        if let title { info += " /Title " + pdfString(title) }
        if let author { info += " /Author " + pdfString(author) }
        let infoId = add("<< \(info) >>")
        var out = Data("%PDF-1.7\n".utf8)
        var offsets: [Int] = []
        for (i, o) in objects.enumerated() {
            offsets.append(out.count)
            out.append(Data("\(i + 1) 0 obj\n".utf8)); out.append(o); out.append(Data("\nendobj\n".utf8))
        }
        let xref = out.count
        out.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for o in offsets { out.append(Data(String(format: "%010d 00000 n \n", o).utf8)) }
        out.append(Data("trailer\n<< /Size \(objects.count + 1) /Root \(root) 0 R /Info \(infoId) 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return out
    }

    /// Lines of filler text for `n` pages (each page starts with «Página k»).
    static func textPages(_ n: Int, extra: [Int: String] = [:]) -> [[String]] {
        let words = ["historia", "lectura", "montaña", "otoño", "ciudad", "tiempo", "libro", "palabra", "mundo", "camino", "agua", "noche"]
        return (1...n).map { p in
            var lines = ["Pagina \(p)"]
            for l in 0..<20 { lines.append((0..<9).map { words[(p * 7 + l * 3 + $0) % words.count] }.joined(separator: " ")) }
            if let e = extra[p] { lines.append(e) }
            return lines
        }
    }

    /// An EPUB 3 (stored zip) with chapters, nav and optional PNG cover.
    static func epub(at url: URL, title: String, author: String, chapters: [String], cover: Bool = true, drm: Bool = false,
                     identifier: String? = nil) throws {
        let z = try ZipWriter(url: url)
        try z.add(name: "mimetype", data: Data("application/epub+zip".utf8))
        try z.add(name: "META-INF/container.xml", data: Data("""
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """.utf8))
        var manifest = "", spine = "", nav = ""
        for (i, c) in chapters.enumerated() {
            manifest += "<item id=\"c\(i)\" href=\"c\(i).xhtml\" media-type=\"application/xhtml+xml\"/>"
            spine += "<itemref idref=\"c\(i)\"/>"
            nav += "<li><a href=\"c\(i).xhtml\">Capítulo \(i + 1)</a></li>"
        }
        manifest += "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>"
        if cover { manifest += "<item id=\"cov\" href=\"cover.png\" media-type=\"image/png\" properties=\"cover-image\"/>" }
        let id = identifier.map { "<dc:identifier>\($0)</dc:identifier>" } ?? ""
        try z.add(name: "OEBPS/content.opf", data: Data("""
            <?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>\(title)</dc:title><dc:creator>\(author)</dc:creator><dc:language>es</dc:language><dc:date>1905</dc:date>\(id)</metadata><manifest>\(manifest)</manifest><spine>\(spine)</spine></package>
            """.utf8))
        try z.add(name: "OEBPS/nav.xhtml", data: Data("""
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol>\(nav)</ol></nav></body></html>
            """.utf8))
        for (i, c) in chapters.enumerated() {
            try z.add(name: "OEBPS/c\(i).xhtml", data: Data("""
                <?xml version="1.0" encoding="utf-8"?><!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml"><head><title>x</title><style>p{}</style></head><body><h1>Capítulo \(i + 1)</h1><p>\(c)</p><script>alert(1)</script></body></html>
                """.utf8))
        }
        if cover { try z.add(name: "OEBPS/cover.png", data: png()) }
        if drm { try z.add(name: "META-INF/rights.xml", data: Data("<rights/>".utf8)) }
        try z.finish()
    }

    static func png() -> Data {
        var raw = Data()
        for _ in 0..<12 { raw.append(0); for _ in 0..<8 { raw.append(contentsOf: [200, 60, 40]) } }
        func chunk(_ t: String, _ d: Data) -> Data {
            var c = Data()
            var len = UInt32(d.count).bigEndian
            c.append(Data(bytes: &len, count: 4))
            let td = Data(t.utf8) + d
            c.append(td)
            var crc = CRC32.checksum(td).bigEndian
            c.append(Data(bytes: &crc, count: 4))
            return c
        }
        var ihdr = Data()
        for v in [UInt32(8), UInt32(12)] { var b = v.bigEndian; ihdr.append(Data(bytes: &b, count: 4)) }
        ihdr.append(contentsOf: [8, 2, 0, 0, 0])
        let z = (try? (raw as NSData).compressed(using: .zlib)) as Data? ?? Data()
        // NSData .zlib is raw deflate; wrap it as a zlib stream (header + adler32).
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in raw { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        var adler = ((b << 16) | a).bigEndian
        let idat = Data([0x78, 0x9C]) + z + Data(bytes: &adler, count: 4)
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + chunk("IHDR", ihdr) + chunk("IDAT", idat) + chunk("IEND", Data())
    }
}
