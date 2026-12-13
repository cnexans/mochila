import Foundation
import CoreGraphics
@_spi(Lecturas) @testable import LibretaCore

/// A tiny PDF writer for hand-made fixtures (text operators, fonts, encodings, CMaps, boxes, filters): objects are
/// written verbatim, the cross-reference table is computed.
struct RawPDF {
    private(set) var objects: [Data] = []

    /// Adds an object body (`<< … >>`, `[ … ]`, …); returns its number.
    @discardableResult
    mutating func add(_ body: String) -> Int {
        objects.append(Data(body.utf8))
        return objects.count
    }

    /// Reserves an object number to fill later with `set`.
    mutating func reserve() -> Int { add("null") }

    mutating func set(_ n: Int, _ body: String) { objects[n - 1] = Data(body.utf8) }

    /// Adds a stream object: `dict` without `/Length` (added), data encoded by `filters` in order of decoding
    /// (`["FlateDecode"]` = one zlib layer).
    @discardableResult
    mutating func addStream(_ dict: String = "", _ data: Data, filters: [String] = []) -> Int {
        var encoded = data
        for f in filters.reversed() {
            precondition(f == "FlateDecode", "only FlateDecode")
            encoded = RawPDF.zlib(encoded)
        }
        var d = dict
        if !filters.isEmpty {
            d += filters.count == 1 ? " /Filter /\(filters[0])" : " /Filter [" + filters.map { "/" + $0 }.joined(separator: " ") + "]"
        }
        var body = Data("<< \(d) /Length \(encoded.count) >>\nstream\n".utf8)
        body.append(encoded)
        body.append(Data("\nendstream".utf8))
        objects.append(body)
        return objects.count
    }

    mutating func addStream(_ dict: String = "", _ text: String, filters: [String] = []) -> Int {
        addStream(dict, Data(text.utf8), filters: filters)
    }

    /// The file: header, objects, xref, trailer with `/Root root` (and `/Info info`).
    func build(root: Int, info: Int? = nil) -> Data {
        var out = Data("%PDF-1.7\n%\u{E2}\u{E3}\u{CF}\u{D3}\n".utf8)
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(out.count)
            out.append(Data("\(i + 1) 0 obj\n".utf8))
            out.append(body)
            out.append(Data("\nendobj\n".utf8))
        }
        let xref = out.count
        out.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for o in offsets { out.append(Data(String(format: "%010d 00000 n \n", o).utf8)) }
        var trailer = "trailer\n<< /Size \(objects.count + 1) /Root \(root) 0 R"
        if let info { trailer += " /Info \(info) 0 R" }
        trailer += " >>\nstartxref\n\(xref)\n%%EOF\n"
        out.append(Data(trailer.utf8))
        return out
    }

    /// zlib (RFC 1950) wrapper around Foundation's raw deflate.
    static func zlib(_ data: Data) -> Data {
        let deflated = try! (data as NSData).compressed(using: .zlib) as Data
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        let adler = b << 16 | a
        var out = Data([0x78, 0x9C])
        out.append(deflated)
        out.append(contentsOf: [UInt8(adler >> 24), UInt8((adler >> 16) & 0xFF), UInt8((adler >> 8) & 0xFF), UInt8(adler & 0xFF)])
        return out
    }

    /// A PDF string literal of raw bytes (`(…)` with escapes).
    static func literal(_ bytes: [UInt8]) -> String {
        var s = "("
        for b in bytes {
            switch b {
            case 0x28, 0x29, 0x5C: s += "\\" + String(UnicodeScalar(b))
            case 0x20...0x7E: s += String(UnicodeScalar(b))
            default: s += String(format: "\\%03o", b)
            }
        }
        return s + ")"
    }

    static func hex(_ bytes: [UInt8]) -> String { "<" + bytes.map { String(format: "%02X", $0) }.joined() + ">" }

    /// A document whose pages are the given content streams (each page: `/MediaBox`, optional extra keys), sharing
    /// `resources`.
    static func document(pages: [(content: String, extra: String)], resources: (inout RawPDF) -> String,
                         mediaBox: String = "[0 0 595.28 841.89]", info: String? = nil, contentFilters: [String] = []) -> Data {
        var pdf = RawPDF()
        let catalog = pdf.reserve()
        let tree = pdf.reserve()
        let res = resources(&pdf)
        var kids: [Int] = []
        for p in pages {
            let c = pdf.addStream("", p.content, filters: contentFilters)
            kids.append(pdf.add("<< /Type /Page /Parent \(tree) 0 R /MediaBox \(mediaBox) /Resources \(res) /Contents \(c) 0 R \(p.extra) >>"))
        }
        pdf.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R >>")
        pdf.set(tree, "<< /Type /Pages /Kids [" + kids.map { "\($0) 0 R" }.joined(separator: " ") + "] /Count \(kids.count) >>")
        let infoNumber = info.map { pdf.add($0) }
        return pdf.build(root: catalog, info: infoNumber)
    }
}

/// The PDF fixtures of `conformance/pdf/files/` (generated once when recording and missing, then committed: both
/// cores read the same bytes).
enum PDFFixtures {
    static let names = ["latin.pdf", "encodings.pdf", "cmap.pdf", "boxes.pdf", "budget.pdf", "encrypted.pdf", "owner-only.pdf",
                        "pages-2001.pdf", "generated.pdf", "lines.pdf"]

    static func generateIfMissing(root: URL) throws {
        let dir = root.appendingPathComponent("pdf/files", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in names {
            let url = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { continue }
            try make(name).write(to: url)
        }
    }

    static func make(_ name: String) -> Data {
        switch name {
        case "latin.pdf": return latin()
        case "encodings.pdf": return encodings()
        case "cmap.pdf": return cmap()
        case "boxes.pdf": return boxes()
        case "budget.pdf": return budget()
        case "encrypted.pdf": return cgPDF(user: "secreto", owner: "propietario")
        case "owner-only.pdf": return cgPDF(user: nil, owner: "propietario")
        case "pages-2001.pdf": return manyPages(2001)
        case "generated.pdf": return cgPDF(user: nil, owner: nil)
        case "lines.pdf": return lines()
        default: fatalError(name)
        }
    }

    static func cp1252(_ s: String) -> [UInt8] { [UInt8](s.data(using: .windowsCP1252)!) }

    /// Helvetica (WinAnsiEncoding), lines by Td, T*, ', ", Tm; TJ with kerning and word gaps; two pages.
    static func latin() -> Data {
        let l = RawPDF.literal
        let page1 = """
            BT /F1 18 Tf 72 760 Td \(l(cp1252("Apuntes de Física"))) Tj
            0 -24 Td /F1 11 Tf [\(l(cp1252("Mec"))) -20 \(l(cp1252("ánica"))) -300 \(l(cp1252("clásica")))] TJ
            14 TL T* \(l(cp1252("Señal: 5 € y 3‰ — “citas”"))) Tj
            \(l(cp1252("Línea con apóstrofo"))) '
            2 1 \(l(cp1252("Línea con comillas dobles"))) "
            120 0 Td \(l(cp1252("misma línea"))) Tj
            ET
            BT 1 0 0 1 72 600 Tm \(l(cp1252("Primera"))) Tj 1 0 0 1 200 600 Tm \(l(cp1252(" columna"))) Tj
            1 0 0 1 72 580 Tm \(l(cp1252("Segunda\tlínea   con    espacios"))) Tj ET
            """
        let page2 = """
            BT /F1 12 Tf 72 700 Td \(l(cp1252("Página dos: ecuación de segundo grado"))) Tj ET
            BT /F1 12 Tf 72 680 Td \(l([0x01, 0x41, 0x7F, 0x81, 0x42, 0x09, 0x43])) Tj ET
            """
        return RawPDF.document(pages: [(page1, ""), (page2, "")], resources: { pdf in
            let f = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
            return "<< /Font << /F1 \(f) 0 R >> >>"
        }, info: "<< /Title (Apuntes de f\\355sica) /Producer (Libreta fixtures) >>")
    }

    /// MacRomanEncoding, WinAnsiEncoding, StandardEncoding, the defaults of fonts without /Encoding (Type1 →
    /// standard, TrueType → windows-1252), /Differences (glyph names, uniXXXX, suffixes, ligatures; over the default
    /// base), inherited resources (from the page tree), a font missing from the resources.
    static func encodings() -> Data {
        var pdf = RawPDF()
        let catalog = pdf.reserve(), tree = pdf.reserve()
        let mac = pdf.add("<< /Type /Font /Subtype /TrueType /BaseFont /Helvetica /Encoding /MacRomanEncoding >>")
        let win = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        let diff = pdf.add("""
            << /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Type /Encoding /BaseEncoding /MacRomanEncoding
            /Differences [1 /aacute /f_i /uni00F1 /a.sc /g123 /u1F600 /uni00410042 32 /space] >> >>
            """)
        let std = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman >>")
        let tt = pdf.add("<< /Type /Font /Subtype /TrueType /BaseFont /Arial >>")
        let stdDiff = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman /Encoding << /Differences [65 /Euro] >> >>")
        let std2 = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman /Encoding /StandardEncoding >>")
        let l = RawPDF.literal
        let macBytes = [UInt8]("Ma".utf8) + [0x96] + [UInt8]("ana a las 10: ".utf8) + [0x87, 0x8E, 0x92, 0x97, 0x9C, 0xDE, 0xA5]
        let c1 = pdf.addStream("", """
            BT /M 12 Tf 72 700 Td \(l(macBytes)) Tj
            0 -20 Td /W 12 Tf \(l(cp1252("Ma\u{F1}ana con WinAnsi: \u{E1}\u{E9}\u{ED}"))) Tj
            0 -20 Td /D 12 Tf \(l([1, 2, 3, 0x20, 4, 5, 6, 7, 0x41])) Tj
            0 -20 Td /Z 12 Tf \(l(cp1252("sin fuente"))) Tj
            0 -20 Td /S 12 Tf \(l([0x60, 0x41, 0x27, 0x20, 0xE1, 0xAE, 0xB7, 0xA4, 0x80, 0xFB])) Tj
            0 -20 Td /T 12 Tf \(l(cp1252("TrueType sin /Encoding: \u{E1}\u{20AC}"))) Tj
            0 -20 Td /E 12 Tf \(l([0x41, 0x42, 0xE1])) Tj
            0 -20 Td /N 12 Tf \(l([0x27, 0xF1])) Tj
            ET
            """)
        let page = pdf.add("<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 400 300] /Contents \(c1) 0 R >>")
        pdf.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R >>")
        pdf.set(tree, "<< /Type /Pages /Kids [\(page) 0 R] /Count 1 /Resources << /Font << /M \(mac) 0 R /W \(win) 0 R /D \(diff) 0 R /S \(std) 0 R /T \(tt) 0 R /E \(stdDiff) 0 R /N \(std2) 0 R >> >> >>")
        return pdf.build(root: catalog)
    }

    /// Type0 fonts: a ToUnicode CMap (bfchar, bfrange with increments and arrays, 2-byte codes) in a Flate stream;
    /// a Type0 font without ToUnicode (gives nothing); a CMap that hits `PDFBudget.maxCMapEntries`; Flate content.
    static func cmap() -> Data {
        let cmapText = """
            /CIDInit /ProcSet findresource begin 12 dict begin begincmap
            /CMapName /Libreta-UCS def
            1 begincodespacerange <0000> <FFFF> endcodespacerange
            3 beginbfchar
            <0001> <0048>
            <0002> <006F006C0061>
            <0003> <00F1>
            endbfchar
            2 beginbfrange
            <0010> <0019> <0030>
            <0020> <0023> [<0061> <00E1> <0063> <D83DDE00>]
            endbfrange
            endcmap CMapName currentdict /CMap defineresource pop end end
            """
        let capText = """
            1 begincodespacerange <0000> <FFFF> endcodespacerange
            1 beginbfrange
            <0041> <0041> <0061>
            endbfrange
            1 beginbfrange
            <0100> <FFFF> <0100>
            endbfrange
            2 beginbfrange
            <0042> <0042> <0062>
            <0000> <00FF> <0041>
            endbfrange
            1 beginbfchar
            <0043> <0063>
            endbfchar
            """
        func codes(_ c: [UInt16]) -> String { RawPDF.hex(c.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }) }
        let page1 = """
            BT /T 12 Tf 72 700 Td \(codes([1, 2])) Tj 0 -20 Td [\(codes([0x11, 0x12])) -500 \(codes([0x21, 0x22, 0x23, 3]))] TJ
            0 -20 Td /U 12 Tf \(codes([1, 2, 3])) Tj
            0 -20 Td /C 12 Tf \(codes([0x41, 0x42, 0x43, 0x10, 0x0200])) Tj ET
            """
        return RawPDF.document(pages: [(page1, "")], resources: { pdf in
            let toUnicode = pdf.addStream("", cmapText, filters: ["FlateDecode"])
            let cap = pdf.addStream("", capText)
            let desc = pdf.add("<< /Type /Font /Subtype /CIDFontType2 /BaseFont /Fake /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> >>")
            let t = pdf.add("<< /Type /Font /Subtype /Type0 /BaseFont /Fake /Encoding /Identity-H /DescendantFonts [\(desc) 0 R] /ToUnicode \(toUnicode) 0 R >>")
            let u = pdf.add("<< /Type /Font /Subtype /Type0 /BaseFont /Fake /Encoding /Identity-H /DescendantFonts [\(desc) 0 R] >>")
            let c = pdf.add("<< /Type /Font /Subtype /Type0 /BaseFont /Fake /Encoding /Identity-H /DescendantFonts [\(desc) 0 R] /ToUnicode \(cap) 0 R >>")
            return "<< /Font << /T \(t) 0 R /U \(u) 0 R /C \(c) 0 R >> >>"
        }, contentFilters: ["FlateDecode"])
    }

    /// Line breaking relative to the font size: a scaled text matrix (pdfTeX style: `1 Tf`, `12 0 0 12 x y Tm`, Td in
    /// em), a superscript and an accent placed with Tm (same line), a flipped matrix (CoreGraphics style), Tf 0.
    static func lines() -> Data {
        let l = RawPDF.literal
        let content = """
            BT /F 1 Tf 12 0 0 12 72 700 Tm (Primera) Tj 0 -1.2 Td (Segunda) Tj 0 -0.3 Td (casi) Tj 0 0.3 Td ( igual) Tj ET
            BT /F 12 Tf 1 0 0 1 72 600 Tm (x) Tj 1 0 0 1 79 605 Tm (2) Tj 1 0 0 1 86 600 Tm ( + y) Tj
            1 0 0 1 72 580 Tm (energ) Tj 1 0 0 1 110 582 Tm \(l([0xB4])) Tj 1 0 0 1 110 580 Tm \(l([0xF5, 0x61])) Tj ET
            BT /F 14 Tf 1 0 0 -1 72 300 Tm (Volteada) Tj 1 0 0 -1 72 318 Tm (debajo) Tj ET
            BT /F 0 Tf 1 0 0 1 72 200 Tm (cero) Tj 1 0 0 1 72 199 Tm (tama\\361o) Tj ET
            """
        return RawPDF.document(pages: [(content, "")], resources: { pdf in
            let f = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
            return "<< /Font << /F \(f) 0 R >> >>"
        })
    }

    /// Page boxes and rotation: A4 rotated 90, 180 and 270 (−90), a crop box, a page inheriting its media box, a
    /// degenerate box; a junk title.
    static func boxes() -> Data {
        var pdf = RawPDF()
        let catalog = pdf.reserve(), tree = pdf.reserve()
        let font = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        let specs: [String] = [
            "/MediaBox [0 0 595.276 841.89] /Rotate 90",
            "/MediaBox [0 0 595.276 841.89] /Rotate 180",
            "/MediaBox [0 0 612 792] /Rotate -90",
            "/MediaBox [0 0 612 1008] /CropBox [36 36 576 756]",
            "",
            "/MediaBox [0 0 0.2 20000]",
            "/MediaBox [10 20 430.53 615.28] /Rotate 45",
        ]
        var kids: [Int] = []
        for (i, s) in specs.enumerated() {
            let c = pdf.addStream("", "BT /F 12 Tf 72 72 Td (Pagina \(i + 1)) Tj ET")
            kids.append(pdf.add("<< /Type /Page /Parent \(tree) 0 R \(s) /Contents \(c) 0 R >>"))
        }
        pdf.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R >>")
        pdf.set(tree, "<< /Type /Pages /Kids [" + kids.map { "\($0) 0 R" }.joined(separator: " ") + "] /Count \(kids.count) "
                + "/MediaBox [0 0 419.53 595.28] /Resources << /Font << /F \(font) 0 R >> >> >>")
        let info = pdf.add("<< /Title (Microsoft Word - informe.docx) >>")
        return pdf.build(root: catalog, info: info)
    }

    /// Decompression budget: page 1's content declares a worst case past `PDFBudget.maxContentBytes` (three Flate
    /// layers over 300 bytes) and gives ""; page 2 is normal.
    static func budget() -> Data {
        var pdf = RawPDF()
        let catalog = pdf.reserve(), tree = pdf.reserve()
        let font = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        var big = "BT /F 12 Tf 72 700 Td (no se lee) Tj ET\n"
        big += String(repeating: "% relleno\n", count: 400)
        let c1 = pdf.addStream("", big, filters: ["FlateDecode", "FlateDecode", "FlateDecode"])
        let c2 = pdf.addStream("", "BT /F 12 Tf 72 700 Td (se lee) Tj ET")
        let p1 = pdf.add("<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 300 300] /Resources << /Font << /F \(font) 0 R >> >> /Contents \(c1) 0 R >>")
        let p2 = pdf.add("<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 300 300] /Resources << /Font << /F \(font) 0 R >> >> /Contents \(c2) 0 R >>")
        pdf.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R >>")
        pdf.set(tree, "<< /Type /Pages /Kids [\(p1) 0 R \(p2) 0 R] /Count 2 >>")
        return pdf.build(root: catalog)
    }

    /// `pages` minimal pages (over `PDFLimits.maxPages` for 2001).
    static func manyPages(_ pages: Int) -> Data {
        var pdf = RawPDF()
        let catalog = pdf.reserve(), tree = pdf.reserve()
        var kids: [Int] = []
        for _ in 0..<pages { kids.append(pdf.add("<< /Type /Page /Parent \(tree) 0 R /MediaBox [0 0 100 100] >>")) }
        pdf.set(catalog, "<< /Type /Catalog /Pages \(tree) 0 R >>")
        pdf.set(tree, "<< /Type /Pages /Kids [" + kids.map { "\($0) 0 R" }.joined(separator: " ") + "] /Count \(pages) >>")
        return pdf.build(root: catalog)
    }

    /// Two vector pages made by CoreGraphics, optionally encrypted.
    static func cgPDF(user: String?, owner: String?) -> Data {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        var info: [CFString: Any] = [kCGPDFContextTitle: "Hoja de prueba"]
        if let user { info[kCGPDFContextUserPassword] = user }
        if let owner { info[kCGPDFContextOwnerPassword] = owner; info[kCGPDFContextAllowsCopying] = true }
        let ctx = CGContext(consumer: CGDataConsumer(data: out as CFMutableData)!, mediaBox: &box, info as CFDictionary)!
        for i in 0..<2 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 40 + CGFloat(i) * 20, y: 40, width: 120, height: 60))
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return out as Data
    }
}
