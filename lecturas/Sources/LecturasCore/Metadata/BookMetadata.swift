import Foundation
import CoreGraphics
@_spi(Lecturas) import LibretaCore

/// Metadata found for a file before it becomes a book (docs/SPEC.md «Import pipeline» step 3), already normalized.
public struct BookMetadata: Hashable, Sendable {
    public var title: String
    public var author: String
    public var year: Int?
    public var publisher: String
    public var isbn: String
    public var language: String

    public init(title: String = "", author: String = "", year: Int? = nil, publisher: String = "", isbn: String = "", language: String = "") {
        self.title = title; self.author = author; self.year = year; self.publisher = publisher; self.isbn = isbn; self.language = language
    }

    /// Fills what is still missing from the file name (`FilenameParser`), then normalizes every field and guarantees a
    /// title («Sin título»).
    public func completed(fileName: String) -> BookMetadata {
        var m = self
        let parsed = FilenameParser.parse(fileName)
        if TextKey.collapse(m.title).isEmpty { m.title = parsed.title }
        // A one-word all-caps title («MOVIE», «DOCUMENT») loses to a file name of the form «Autor - Título».
        else if Self.isWeakTitle(m.title), parsed.author != nil, !parsed.title.isEmpty { m.title = parsed.title }
        if TextKey.collapse(m.author).isEmpty, let a = parsed.author { m.author = a }
        if m.year == nil { m.year = parsed.year }
        return m.normalized()
    }

    /// A title that is one word of two or more letters with no lowercase letter («MOVIE», «UNTITLED», «DOC1»)
    /// (Implementation decisions «Weak embedded titles»).
    public static func isWeakTitle(_ title: String) -> Bool {
        let t = TextKey.collapse(title)
        guard !t.isEmpty, !t.contains(" ") else { return false }
        let letters = t.unicodeScalars.filter { $0.properties.isAlphabetic }
        return letters.count >= 2 && !letters.contains { $0.properties.isLowercase }
    }

    public func normalized() -> BookMetadata {
        var m = BookMetadata(title: MetadataRules.clean(title, max: MetadataRules.maxTitle),
                             author: MetadataRules.cleanAuthor(author), year: MetadataRules.year(year),
                             publisher: MetadataRules.clean(publisher, max: MetadataRules.maxPublisher),
                             isbn: ISBN.forImport(isbn), language: MetadataRules.language(language))
        if m.title.isEmpty { m.title = MetadataRules.untitled }
        return m
    }

    public var json: JSONValue {
        .object(["title": .string(title), "author": .string(author), "year": .optionalInt(year), "publisher": .string(publisher),
                 "isbn": .string(isbn), "language": .string(language)])
    }
}

/// XMP packet fields used by import (docs/SPEC.md step 3).
public struct XMPMetadata: Hashable, Sendable {
    public var title: String?
    public var creators: [String] = []
    public var publisher: String?
    public var language: String?
    public var year: Int?
    public var isbn: String?

    static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    static let dc = "http://purl.org/dc/elements/1.1/"
    static let prism = ["http://prismstandard.org/namespaces/basic/2.0/", "http://prismstandard.org/namespaces/basic/3.0/",
                        "http://prismstandard.org/namespaces/basic/2.1/", "http://prismstandard.org/namespaces/basic/1.2/"]

    /// The packet's bytes as UTF-8 a reader can trust (round 4): a packet that is not valid UTF-8 (a raw Latin-1
    /// «\xE1» inside a UTF-8 packet) keeps its valid sequences and reads every other byte as Latin-1, so «Análisis»
    /// stays «Análisis» instead of «An\u{FFFD}lisis». Packets with a UTF-16 byte order mark, or whose first `<?…?>`
    /// names ISO-8859-1 / windows-1252 (the XML reader decodes those), are left alone.
    public static func repairedUTF8(_ data: Data) -> Data {
        let b = [UInt8](data)
        if b.count >= 2, (b[0] == 0xFE && b[1] == 0xFF) || (b[0] == 0xFF && b[1] == 0xFE) { return data }
        if b.count > 5, b[0] == 0x3C, b[1] == 0x3F {
            let end = b.prefix(200).firstIndex(of: 0x3E) ?? min(b.count, 200)
            let decl = String(decoding: b[0..<end], as: UTF8.self).lowercased()
            if decl.contains("iso-8859-1") || decl.contains("latin1") || decl.contains("windows-1252") || decl.contains("cp1252") { return data }
        }
        var out: [UInt8] = []
        out.reserveCapacity(b.count + 16)
        var i = 0
        var repaired = false
        func cont(_ k: Int, _ lo: UInt8 = 0x80, _ hi: UInt8 = 0xBF) -> Bool { k < b.count && b[k] >= lo && b[k] <= hi }
        while i < b.count {
            let c = b[i]
            var n = 0
            switch c {
            case 0x00...0x7F: n = 1
            case 0xC2...0xDF: n = cont(i + 1) ? 2 : 0
            case 0xE0: n = cont(i + 1, 0xA0) && cont(i + 2) ? 3 : 0
            case 0xE1...0xEC, 0xEE, 0xEF: n = cont(i + 1) && cont(i + 2) ? 3 : 0
            case 0xED: n = cont(i + 1, 0x80, 0x9F) && cont(i + 2) ? 3 : 0
            case 0xF0: n = cont(i + 1, 0x90) && cont(i + 2) && cont(i + 3) ? 4 : 0
            case 0xF1...0xF3: n = cont(i + 1) && cont(i + 2) && cont(i + 3) ? 4 : 0
            case 0xF4: n = cont(i + 1, 0x80, 0x8F) && cont(i + 2) && cont(i + 3) ? 4 : 0
            default: n = 0
            }
            if n > 0 {
                out.append(contentsOf: b[i..<i + n]); i += n
            } else {
                out.append(0xC0 | (c >> 6)); out.append(0x80 | (c & 0x3F)); i += 1
                repaired = true
            }
        }
        return repaired ? Data(out) : data
    }

    /// Parses an XMP packet (bounded XML reader, `repairedUTF8` first); nil when it does not parse. A value holding
    /// U+FFFD (an undecodable byte) is ignored.
    public static func parse(_ data: Data) -> XMPMetadata? {
        guard let root = try? XMLReader.parse(repairedUTF8(data), what: "XMP") else { return nil }
        var m = XMPMetadata()
        let descriptions = ([root] + root.descendants()).filter { $0.localName == "Description" && $0.namespace == rdf }
        func items(_ e: XMLElement) -> [String] {
            if let container = e.elements.first(where: { ["Alt", "Seq", "Bag"].contains($0.localName) && $0.namespace == rdf }) {
                let lis = container.elements(local: "li", namespace: rdf)
                // rdf:Alt: x-default first.
                let ordered = container.localName == "Alt"
                    ? lis.filter { $0.attribute(local: "lang", namespace: XMLReader.xmlNamespace) == "x-default" } + lis
                    : lis
                return ordered.map { TextKey.collapse($0.textContent) }.filter(usable)
            }
            let t = TextKey.collapse(e.textContent)
            return usable(t) ? [t] : []
        }
        func usable(_ t: String) -> Bool { !t.isEmpty && !t.unicodeScalars.contains("\u{FFFD}") }
        func first(_ local: String, _ namespaces: [String]) -> [String] {
            for d in descriptions {
                if let a = d.attributes.first(where: { $0.localName == local && namespaces.contains($0.namespace ?? "") }) {
                    let t = TextKey.collapse(a.value)
                    if usable(t) { return [t] }
                }
                for e in d.elements where e.localName == local && namespaces.contains(e.namespace ?? "") {
                    let v = items(e)
                    if !v.isEmpty { return v }
                }
            }
            return []
        }
        m.title = first("title", [dc]).first
        m.creators = first("creator", [dc])
        m.publisher = first("publisher", [dc]).first
        m.language = first("language", [dc]).first
        for (local, ns) in [("date", [dc]), ("publicationDate", prism), ("coverDate", prism)] {
            if let y = first(local, ns).lazy.compactMap({ MetadataRules.year(in: $0) }).first { m.year = y; break }
        }
        if let i = first("isbn", prism).first, !ISBN.forImport(i).isEmpty { m.isbn = ISBN.forImport(i) }
        if m.isbn == nil {
            for v in first("identifier", [dc]) {
                let lower = v.lowercased()
                var c = v
                if lower.hasPrefix("urn:isbn:") { c = String(v.dropFirst(9)) } else if lower.hasPrefix("isbn:") { c = String(v.dropFirst(5)) }
                else if !lower.contains("isbn") { continue }
                if lower.hasPrefix("isbn") && !lower.hasPrefix("isbn:") { c = String(v.drop(while: { !$0.isNumber })) }
                let n = ISBN.forImport(c)
                if !n.isEmpty { m.isbn = n; break }
            }
        }
        return m
    }
}

/// Embedded metadata of a PDF (docs/SPEC.md step 3, PDF bullet; amended by Implementation decisions «Info rewritten
/// after the XMP», round 4).
public enum PDFBookMetadata {
    /// Info + XMP (`combine`) + the ISBN found in the text of pages 1–6 when none was declared. `file` (the PDF on
    /// disk) tells whether its last incremental update rewrote Info alone (`PDFRevisions`); `text(pageIndex)` gives a
    /// page's text (0-based) — the importer passes its extraction session.
    public static func read(document: CGPDFDocument, file: URL? = nil, text: (Int) -> String) -> BookMetadata {
        let info = PDFMetadata.read(document: document)
        let rewritten = file.map(PDFRevisions.infoRewrittenAlone) ?? false
        var m = combine(info: info, xmp: info.xmp.flatMap(XMPMetadata.parse), infoRewritten: rewritten)
        if m.isbn.isEmpty {
            for i in 0..<min(6, document.numberOfPages) {
                if let found = ISBN.find(in: text(i)) { m.isbn = found; break }
            }
        }
        return m
    }

    /// Info and XMP fields chosen (pinned by `pure/metadata.json` `metadata.pdfFields`): XMP wins when both are
    /// usable, unless `infoRewritten` (the last incremental update rewrote Info and not the XMP: an editor fixed Info
    /// and left the XMP stale, «1.Portada» over «Manual de monstruos»), then Info wins. Titles, publishers and authors
    /// lose a web-site suffix (`MetadataRules.stripSite`); a title still needs `PDFImporter.usableTitle`.
    public static func combine(info: PDFMetadata, xmp: XMPMetadata?, infoRewritten: Bool) -> BookMetadata {
        func site(_ s: String?) -> String? { s.map(MetadataRules.stripSite).flatMap { $0.isEmpty ? nil : $0 } }
        func prefer<T>(_ x: T?, _ i: T?) -> T? { infoRewritten ? (i ?? x) : (x ?? i) }
        var m = BookMetadata()
        let infoTitle = site(info.title).flatMap { PDFImporter.usableTitle($0) }
        let xmpTitle = site(xmp?.title).flatMap { PDFImporter.usableTitle($0) }
        m.title = prefer(xmpTitle, infoTitle) ?? ""
        m.author = author(info: info.author, creator: info.creator, xmp: xmp?.creators ?? [], infoRewritten: infoRewritten)
        m.publisher = prefer(site(xmp?.publisher), site(info.publisher)) ?? ""
        m.language = prefer(xmp?.language.map(MetadataRules.language).flatMap { $0.isEmpty ? nil : $0 }, info.language) ?? ""
        m.year = xmp?.year
        let infoISBN = ISBN.forImport(info.isbn)
        m.isbn = prefer(xmp?.isbn, infoISBN.isEmpty ? nil : infoISBN) ?? ""
        return m
    }
}

extension PDFBookMetadata {
    /// The PDF's author (docs/SPEC.md step 3, amended in Implementation decisions «Junk XMP authors» and, round 4, «PDF
    /// author lists» and «Info rewritten after the XMP»; pinned by `pure/metadata.json` `metadata.pdfAuthor`): Info
    /// `/Author` and each XMP `dc:creator` become people with `AuthorList.names` («Gowers, Timothy.; Barrow-Green,
    /// June» → «Timothy Gowers», «June Barrow-Green»), junk ones dropped (`AuthorList.isJunk` with the Info
    /// `/Creator`). With `infoRewritten` the Info people win when there are any. Otherwise the XMP people win, except
    /// that one XMP name of a single word («Addison», a user name) loses to an Info author of two or more words. People
    /// retain semicolons in Info and use commas between XMP creators. Nothing usable → «» (the file name fills it later).
    public static func author(info: String?, creator: String?, xmp: [String], infoRewritten: Bool = false) -> String {
        let names = xmp.flatMap(AuthorList.names).filter { !AuthorList.isJunk($0, creator: creator) }
        let infoNames = (info.map(AuthorList.names) ?? []).filter { !AuthorList.isJunk($0, creator: creator) }
        let infoAuthor = infoNames.joined(separator: "; ")
        func words(_ s: String) -> Int { s.split(separator: " ").count }
        if infoRewritten, !infoNames.isEmpty { return infoAuthor }
        if !names.isEmpty {
            if !infoNames.isEmpty, names.count == 1, words(names[0]) == 1, words(infoAuthor) >= 2 { return infoAuthor }
            return names.joined(separator: ", ")
        }
        return infoAuthor
    }
}

/// Incremental updates of a PDF file (Implementation decisions «Info rewritten after the XMP», round 4).
public enum PDFRevisions {
    /// Bytes read from the end of the file: an update larger than this is not looked at.
    public static let window = 1 << 20

    /// Whether the file's last incremental update rewrote the Info dictionary and not the XMP metadata stream
    /// (`infoRewrittenAlone(tail:)` on the file's last `window` bytes). False when the file cannot be read.
    public static func infoRewrittenAlone(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let end = try? h.seekToEnd() else { return false }
        let start = end > UInt64(window) ? end - UInt64(window) : 0
        guard (try? h.seek(toOffset: start)) != nil, let data = try? h.readToEnd() else { return false }
        return infoRewrittenAlone(tail: [UInt8](data))
    }

    /// On the last bytes of a PDF: the section between the last two «%%EOF» markers (the last update) names its Info
    /// dictionary (`/Info N G R`, the last one in the section), defines that object there (`N G obj`), and holds no
    /// metadata stream (`/Type /Metadata` or `/Subtype /XML`). False with fewer than two markers.
    public static func infoRewrittenAlone(tail b: [UInt8]) -> Bool {
        let eofs = occurrences(Array("%%EOF".utf8), in: b, from: 0, to: b.count)
        guard eofs.count >= 2 else { return false }
        let lo = eofs[eofs.count - 2] + 5, hi = eofs[eofs.count - 1]
        guard lo < hi else { return false }
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 || c == 0x0C || c == 0x00 }
        func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
        func skipSpace(_ k: inout Int) { while k < hi, isSpace(b[k]) { k += 1 } }
        func number(_ k: inout Int) -> Int? {
            let s = k
            while k < hi, isDigit(b[k]), k - s < 10 { k += 1 }
            guard k > s, k == hi || !isDigit(b[k]) else { return nil }
            return Int(String(decoding: b[s..<k], as: UTF8.self))
        }
        // The last «/Info N G R» of the section.
        var info: (Int, Int)?
        for at in occurrences(Array("/Info".utf8), in: b, from: lo, to: hi) {
            var k = at + 5
            guard k < hi, isSpace(b[k]) || isDigit(b[k]) else { continue }
            skipSpace(&k)
            guard let n = number(&k) else { continue }
            let afterN = k
            skipSpace(&k)
            guard k > afterN, let g = number(&k) else { continue }
            skipSpace(&k)
            if k < hi, b[k] == 0x52 { info = (n, g) }
        }
        guard let (n, g) = info else { return false }
        // «N G obj» at a token start.
        var defined = false
        for at in occurrences(Array(String(n).utf8), in: b, from: lo, to: hi) where at == lo || !isDigit(b[at - 1]) && b[at - 1] != 0x2F {
            var k = at
            guard number(&k) == n else { continue }
            let afterN = k
            skipSpace(&k)
            guard k > afterN, number(&k) == g else { continue }
            let afterG = k
            skipSpace(&k)
            if k > afterG, k + 3 <= hi, b[k] == 0x6F, b[k + 1] == 0x62, b[k + 2] == 0x6A { defined = true; break }
        }
        guard defined else { return false }
        func names(_ key: String, _ value: String) -> Bool {
            for at in occurrences(Array(key.utf8), in: b, from: lo, to: hi) {
                var k = at + key.utf8.count
                skipSpace(&k)
                let v = Array(value.utf8)
                if k + v.count <= hi, Array(b[k..<k + v.count]) == v,
                   k + v.count == hi || !(b[k + v.count] >= 0x41 && b[k + v.count] <= 0x5A || b[k + v.count] >= 0x61 && b[k + v.count] <= 0x7A) {
                    return true
                }
            }
            return false
        }
        return !names("/Type", "/Metadata") && !names("/Subtype", "/XML")
    }

    /// Start offsets of `needle` in `b[from..<to]`.
    static func occurrences(_ needle: [UInt8], in b: [UInt8], from: Int, to: Int) -> [Int] {
        guard let first = needle.first, to - from >= needle.count else { return [] }
        var out: [Int] = []
        var i = from
        while i + needle.count <= to {
            if b[i] == first {
                var j = 1
                while j < needle.count, b[i + j] == needle[j] { j += 1 }
                if j == needle.count { out.append(i) }
            }
            i += 1
        }
        return out
    }
}

extension EPUBPackage {
    /// The package's metadata as a `BookMetadata` (not yet completed from the file name).
    public var bookMetadata: BookMetadata {
        BookMetadata(title: metadata.title, author: metadata.authors.joined(separator: ", "), year: metadata.year,
                     publisher: metadata.publisher, isbn: metadata.isbn, language: metadata.language)
    }
}
