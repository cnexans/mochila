import Foundation
import LibretaCore

/// An EPUB opened through the bounded zip reader: container, OPF package document (metadata, manifest, spine,
/// guide), cover and navigation documents (docs/SPEC.md «Import pipeline» steps 1, 3, 4, 5 and «EPUB»).
public final class EPUBPackage {
    public struct Item: Hashable, Sendable {
        public var id: String
        /// Zip entry name (resolved against the OPF's directory, percent-decoded).
        public var path: String
        public var mediaType: String
        public var properties: Set<String>
    }

    public struct SpineItem: Hashable, Sendable {
        public var idref: String
        public var path: String
        public var linear: Bool
    }

    public struct Metadata: Hashable, Sendable {
        public var title = ""
        public var authors: [String] = []
        public var year: Int?
        public var publisher = ""
        public var language = ""
        public var isbn = ""
    }

    static let opfNS = "http://www.idpf.org/2007/opf"
    static let dcNS = "http://purl.org/dc/elements/1.1/"
    public static let maxDocumentBytes = 16 << 20

    public let zip: ZipReader
    public let opfPath: String
    public let version: String
    public let metadata: Metadata
    public let manifest: [Item]
    public let spine: [SpineItem]
    /// Zip entry of the cover image (rules of step 5), nil when none.
    public let coverPath: String?
    /// EPUB 3 navigation document / EPUB 2 NCX.
    public let navPath: String?
    public let ncxPath: String?
    public let fixedLayout: Bool
    let guideCoverPath: String?

    /// Opens and validates the structure. `invalid` «no es PDF ni EPUB» when there is no container naming an OPF;
    /// `invalid` «EPUB protegido (DRM)» for encrypted packages.
    public init(url: URL) throws {
        let zip = try ZipReader(url: url, limits: .epub, what: "El EPUB")
        self.zip = zip
        guard let containerData = try zip.read("META-INF/container.xml", maxBytes: 1 << 20) else { throw Self.notEPUB }
        let container = try XMLReader.parse(containerData, what: "container.xml")
        guard let rootfile = container.descendants().first(where: { $0.localName == "rootfile" && ($0.attribute("media-type") ?? "application/oebps-package+xml") == "application/oebps-package+xml" }),
              let fullPath = rootfile.attribute("full-path"), !fullPath.isEmpty else { throw Self.notEPUB }
        try Self.checkDRM(zip)
        opfPath = Self.decode(fullPath)
        guard let opfData = try zip.entry(caseInsensitive: opfPath).map({ try zip.read($0, maxBytes: Self.maxDocumentBytes) }) else {
            throw LibretaError(.invalid, "El EPUB no tiene su documento de paquete (\(opfPath))")
        }
        let opf = try XMLReader.parse(opfData, what: "El paquete del EPUB")
        guard opf.localName == "package" else { throw LibretaError(.invalid, "El paquete del EPUB no es válido") }
        version = opf.attribute("version") ?? "2.0"
        let base = (opfPath as NSString).deletingLastPathComponent
        // Manifest.
        var items: [Item] = []
        var byId: [String: Item] = [:]
        for el in opf.first(local: "manifest")?.elements(local: "item") ?? [] {
            guard let id = el.attribute("id"), let href = el.attribute("href") else { continue }
            let item = Item(id: id, path: Self.resolve(href, base: base), mediaType: (el.attribute("media-type") ?? "").lowercased(),
                            properties: Set((el.attribute("properties") ?? "").split(separator: " ").map(String.init)))
            if byId[id] == nil { byId[id] = item; items.append(item) }
        }
        manifest = items
        // Spine.
        let spineEl = opf.first(local: "spine")
        spine = (spineEl?.elements(local: "itemref") ?? []).compactMap { ref in
            guard let idref = ref.attribute("idref"), let item = byId[idref] else { return nil }
            return SpineItem(idref: idref, path: item.path, linear: (ref.attribute("linear") ?? "yes") != "no")
        }
        navPath = items.first { $0.properties.contains("nav") }?.path
        ncxPath = spineEl?.attribute("toc").flatMap { byId[$0]?.path } ?? items.first { $0.mediaType == "application/x-dtbncx+xml" }?.path
        // Metadata.
        let meta = opf.first(local: "metadata")
        metadata = Self.readMetadata(meta)
        fixedLayout = meta?.elements.contains { $0.localName == "meta" && $0.attribute("property") == "rendition:layout" && TextKey.collapse($0.textContent) == "pre-paginated" } ?? false
        // Guide cover (EPUB 2).
        let guideRef = opf.first(local: "guide")?.elements(local: "reference").first { ($0.attribute("type") ?? "").lowercased() == "cover" }
        guideCoverPath = guideRef?.attribute("href").map { Self.resolve(Self.stripFragment($0), base: base) }
        // Cover image: properties cover-image, else <meta name="cover" content="id">.
        var cover = items.first { $0.properties.contains("cover-image") && Self.isImage($0.mediaType) }?.path
        if cover == nil, let id = meta?.elements.first(where: { $0.localName == "meta" && $0.attribute("name") == "cover" })?.attribute("content"),
           let item = byId[id], Self.isImage(item.mediaType) || Self.looksLikeImagePath(item.path) {
            cover = item.path
        }
        coverPath = cover
    }

    static let notEPUB = LibretaError(.invalid, "No es PDF ni EPUB")
    public static let drmError = LibretaError(.invalid, "EPUB protegido (DRM)")

    static func checkDRM(_ zip: ZipReader) throws {
        if zip.entry(caseInsensitive: "META-INF/rights.xml") != nil { throw drmError }
        if let enc = try zip.entry(caseInsensitive: "META-INF/encryption.xml").map({ try zip.read($0, maxBytes: 4 << 20) }) {
            let doc = try? XMLReader.parse(enc, what: "encryption.xml")
            // Font obfuscation (IDPF / Adobe) is not DRM; any other encrypted data is.
            let methods = doc?.descendants().filter { $0.localName == "EncryptionMethod" }.compactMap { $0.attribute("Algorithm") } ?? ["?"]
            let obfuscation: Set<String> = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]
            if methods.contains(where: { !obfuscation.contains($0) }) { throw drmError }
        }
    }

    static func isImage(_ type: String) -> Bool {
        ["image/jpeg", "image/jpg", "image/png", "image/gif", "image/webp"].contains(type)
    }

    static func looksLikeImagePath(_ p: String) -> Bool {
        ["jpg", "jpeg", "png", "gif", "webp"].contains((p as NSString).pathExtension.lowercased())
    }

    static func stripFragment(_ href: String) -> String {
        String(href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    static func decode(_ s: String) -> String { s.removingPercentEncoding ?? s }

    /// `href` resolved against `base` (a directory inside the zip), `.`/`..` collapsed, percent-decoded.
    public static func resolve(_ href: String, base: String) -> String {
        let h = decode(stripFragment(href))
        var parts: [Substring] = h.hasPrefix("/") ? [] : base.split(separator: "/")
        for seg in h.split(separator: "/") {
            if seg == "." || seg.isEmpty { continue }
            if seg == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(seg)
        }
        return parts.joined(separator: "/")
    }

    static func readMetadata(_ meta: XMLElement?) -> Metadata {
        var m = Metadata()
        guard let meta else { return m }
        let els = meta.elements
        func text(_ e: XMLElement) -> String { TextKey.collapse(e.textContent) }
        // Refinements (EPUB 3): id → [property: value].
        var refines: [String: [String: String]] = [:]
        for e in els where e.localName == "meta" {
            if let r = e.attribute("refines"), let p = e.attribute("property") {
                refines[String(r.drop(while: { $0 == "#" })), default: [:]][p] = text(e)
            }
        }
        let titles = els.filter { $0.localName == "title" && $0.namespace == dcNS }
        let main = titles.first { t in t.attribute("id").flatMap { refines[$0]?["title-type"] } == "main" } ?? titles.first
        m.title = main.map(text) ?? ""
        var creators: [String] = []
        for c in els where c.localName == "creator" && c.namespace == dcNS {
            let role = c.attribute(local: "role", namespace: opfNS) ?? c.attribute("id").flatMap { refines[$0]?["role"] }
            if role == nil || role == "aut" {
                let name = text(c)
                if !name.isEmpty { creators.append(name) }
            }
        }
        // O'Reilly-style packages put the sort form in dc:creator («Newman, Sam;») and the display form in an
        // unrefined `<meta property="dcterms:creator">`: that one wins when present.
        let display = els.filter { $0.localName == "meta" && $0.attribute("refines") == nil && $0.attribute("property") == "dcterms:creator" }
            .map(text).filter { !$0.isEmpty }
        m.authors = (display.isEmpty ? creators : display).flatMap(EPUBAuthors.names)
        if let d = els.first(where: { $0.localName == "date" && $0.namespace == dcNS }) { m.year = MetadataRules.year(in: text(d)) }
        m.publisher = els.first { $0.localName == "publisher" && $0.namespace == dcNS }.map(text) ?? ""
        m.language = els.first { $0.localName == "language" && $0.namespace == dcNS }.map(text) ?? ""
        for idEl in els where idEl.localName == "identifier" && idEl.namespace == dcNS {
            let value = text(idEl)
            var candidate = value
            if value.lowercased().hasPrefix("urn:isbn:") { candidate = String(value.dropFirst(9)) }
            else if value.lowercased().hasPrefix("isbn:") { candidate = String(value.dropFirst(5)) }
            let isbn = ISBN.forImport(candidate)
            // opf:scheme="ISBN", «urn:isbn:» or any identifier value that validates as an ISBN.
            if !isbn.isEmpty { m.isbn = isbn; break }
        }
        return m
    }

    public func item(path: String) -> Item? { manifest.first { $0.path == path } }

    /// Bytes of a manifest document (≤ 16 MiB).
    public func data(path: String, maxBytes: Int = EPUBPackage.maxDocumentBytes) throws -> Data? {
        guard let e = zip.entry(path) ?? zip.entry(caseInsensitive: path) else { return nil }
        return try zip.read(e, maxBytes: maxBytes)
    }

    /// The cover image path following every rule of step 5 (manifest property / meta cover, else the first image of
    /// the guide's cover document or of the first spine item when it holds exactly one image and < 100 letters).
    public func resolvedCoverPath() -> String? {
        if let coverPath { return coverPath }
        func firstImage(in docPath: String, requireCoverLike: Bool) -> String? {
            guard let data = try? self.data(path: docPath), let doc = try? XMLReader.parse(data, what: "XHTML") else { return nil }
            let all = doc.descendants()
            let images = all.filter { $0.localName == "img" || $0.localName == "image" }
            if requireCoverLike {
                guard images.count == 1 else { return nil }
                let letters = doc.textContent.unicodeScalars.filter { $0.properties.isAlphabetic }.count
                guard letters < 100 else { return nil }
            }
            guard let img = images.first,
                  let src = img.attribute("src") ?? img.attribute(local: "href", namespace: "http://www.w3.org/1999/xlink") ?? img.attribute("href")
            else { return nil }
            let p = Self.resolve(src, base: (docPath as NSString).deletingLastPathComponent)
            return zip.entry(p) != nil ? p : nil
        }
        if let g = guideCoverPath {
            if let item = item(path: g), Self.isImage(item.mediaType) { return g }
            if let p = firstImage(in: g, requireCoverLike: false) { return p }
        }
        if let first = spine.first { return firstImage(in: first.path, requireCoverLike: true) }
        return nil
    }

    /// Top-level entries of the nav document's `toc` nav (EPUB 3) or the NCX `navMap` (EPUB 2); nil when neither
    /// parses.
    public func tocTopLevelCount() -> Int? {
        if let navPath, let data = try? data(path: navPath), let doc = try? XMLReader.parse(data, what: "nav") {
            let navs = doc.descendants().filter { $0.localName == "nav" }
            let toc = navs.first { n in n.attributes.contains { $0.localName == "type" && $0.value.split(separator: " ").contains("toc") } } ?? navs.first
            if let ol = toc?.first(local: "ol") { return ol.elements(local: "li").count }
        }
        if let ncxPath, let data = try? data(path: ncxPath), let doc = try? XMLReader.parse(data, what: "NCX"),
           let map = doc.first(local: "navMap") {
            return map.elements(local: "navPoint").count
        }
        return nil
    }

    public var linearSpine: [SpineItem] {
        let l = spine.filter(\.linear)
        return l.isEmpty ? spine : l
    }
}

/// Text of EPUB documents for the search index and the length estimate (docs/SPEC.md «Import pipeline» step 7).
public enum EPUBText {
    /// Letters per estimated page (docs/SPEC.md «Length»).
    public static let lettersPerPage = 1800

    static let blockNames: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "blockquote", "pre", "td", "th",
                                          "dt", "dd", "figcaption", "caption", "section", "article", "aside", "header", "footer",
                                          "tr", "br", "hr", "table", "ul", "ol", "dl", "figure", "nav", "address"]
    static let dropped: Set<String> = ["script", "style", "head", "title", "iframe", "object", "embed", "form", "template", "noscript"]

    /// The document's body text (the indexed unit text joined by «\n»): the blocks of the sanitized tree
    /// (`EPUBSanitizer`, D25), so indexed text, letter counts, locators and the paginator see the same text. A document
    /// that cannot be recovered contributes no text.
    public static func blocks(of data: Data) -> [String] {
        (try? EPUBSanitizer.sanitize(data, href: "", package: nil))?.blocks ?? []
    }

    static func fallbackBlocks(_ html: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inTag = false
        var tag = ""
        var skipping: String?
        for ch in html {
            if inTag {
                if ch == ">" {
                    inTag = false
                    let name = tag.split(whereSeparator: { $0 == " " || $0 == "/" || $0 == "\n" }).first.map { String($0).lowercased() } ?? ""
                    let closing = tag.hasPrefix("/")
                    let bare = closing ? String(tag.dropFirst()).split(separator: " ").first.map { String($0).lowercased() } ?? "" : name
                    if let s = skipping { if closing && bare == s { skipping = nil } }
                    else if !closing && dropped.contains(name) && !tag.hasSuffix("/") { skipping = name }
                    else if blockNames.contains(bare) {
                        let t = TextKey.collapse(current)
                        if !t.isEmpty { out.append(t) }
                        current = ""
                    }
                    tag = ""
                } else { tag.append(ch) }
            } else if ch == "<" { inTag = true } else if skipping == nil { current.append(ch) }
        }
        let t = TextKey.collapse(current)
        if !t.isEmpty { out.append(t) }
        return out.map(decodeEntities)
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(40).firstIndex(of: ";") {
                let ref = String(s[s.index(after: i)..<semi])
                var rep: String?
                if ref.hasPrefix("#x") || ref.hasPrefix("#X") { rep = UInt32(ref.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } }
                else if ref.hasPrefix("#") { rep = UInt32(ref.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) } }
                else { rep = XMLReader.entities[ref] }
                if let rep { out += rep; i = s.index(after: semi); continue }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    /// Letters (Unicode alphabetic scalars) of a text.
    public static func letters(_ s: String) -> Int { s.unicodeScalars.reduce(0) { $0 + ($1.properties.isAlphabetic ? 1 : 0) } }

    /// ⌈letters ÷ 1800⌉, at least 1.
    public static func estimatedPages(letters: Int) -> Int { max(1, (letters + lettersPerPage - 1) / lettersPerPage) }
}

/// EPUB creator names (Implementation decisions «EPUB authors»; pinned by `pure/metadata.json` `epub.authorNames`):
/// `AuthorList.names`, shared with PDF authors since round 4.
public enum EPUBAuthors {
    public static func names(_ raw: String) -> [String] { AuthorList.names(raw) }
}
