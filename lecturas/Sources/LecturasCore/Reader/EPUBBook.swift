import Foundation
import LibretaCore

/// An open EPUB for reading (docs/SPEC.md «EPUB», D25–D27): the package, sanitized spine items (cached), letter counts
/// for progression, locators, the nav/NCX table of contents with resolved targets, links, and the bytes the web view's
/// private scheme serves. Not thread-safe: use one instance from one queue.
public final class EPUBBook {
    public let package: EPUBPackage
    /// The indexed spine (L1): the linear items, or every item when none is linear.
    public let spine: [EPUBPackage.SpineItem]
    /// Zip paths of fonts obfuscated per `META-INF/encryption.xml` (never served, D25).
    public let obfuscated: Set<String>
    public static let cacheSize = 8

    private var cache: [Int: SanitizedDocument] = [:]
    private var order: [Int] = []
    private var lettersCache: [Int]?
    /// Per cached spine item: letters of the scalars ending at or before each UTF-16 offset (`lettersBefore`).
    private var letterPrefixes: [Int: [Int32]] = [:]
    private var outlineCache: [OutlineEntry]?
    private var itemOutlineCache: [OutlineEntry]?
    private let manifestPaths: Set<String>

    public init(package: EPUBPackage) {
        self.package = package
        spine = package.linearSpine
        manifestPaths = Set(package.manifest.map(\.path))
        var obf = Set<String>()
        if let e = package.zip.entry(caseInsensitive: "META-INF/encryption.xml"), let data = try? package.zip.read(e, maxBytes: 4 << 20),
           let doc = try? XMLReader.parse(data, what: "encryption.xml") {
            for d in doc.descendants() where d.localName == "EncryptedData" {
                if let uri = d.descendants().first(where: { $0.localName == "CipherReference" })?.attribute("URI") {
                    obf.insert(EPUBPackage.resolve(uri, base: ""))
                }
            }
        }
        obfuscated = obf
    }

    public convenience init(url: URL) throws { self.init(package: try EPUBPackage(url: url)) }

    /// A stored EPUB book of the library.
    public convenience init(library: Library, bookId: String) throws {
        let book = try library.requireBook(bookId)
        guard book.format == .epub else { throw LibretaError(.invalid, "El libro no es un EPUB") }
        try self.init(url: library.location.bookURL(fileName: book.fileName))
    }

    /// The sanitized spine item `index` (0-based in `spine`); the placeholder when it cannot be read.
    public func document(_ index: Int) -> SanitizedDocument {
        if let d = cache[index] {
            order.removeAll { $0 == index }; order.append(index)
            return d
        }
        let d: SanitizedDocument
        if index >= 0, index < spine.count, let data = try? package.data(path: spine[index].path),
           let s = try? EPUBSanitizer.sanitize(data, href: spine[index].path, package: package) {
            d = s
        } else {
            d = EPUBSanitizer.placeholder()
        }
        cache[index] = d
        order.append(index)
        if order.count > Self.cacheSize {
            let evicted = order.removeFirst()
            cache[evicted] = nil; letterPrefixes[evicted] = nil
        }
        return d
    }

    /// Letters before body offset `g` of spine item `index`, as `SanitizedDocument.letters(before:)` counts them (the
    /// scalars ending at or before `g`; a split surrogate pair counts nothing), from a prefix table built once per
    /// cached item. The outline resolves every TOC target through here: counting from the item's start each time was
    /// quadratic (round 4: a math EPUB's nav took 2.5 s, paid by the first search hit in it).
    func lettersBefore(spine index: Int, bodyOffset g: Int) -> Int {
        let d = document(index)
        let prefix: [Int32]
        if let p = letterPrefixes[index] { prefix = p } else {
            let u = Array(d.textMap.text.utf16)
            var out = [Int32](repeating: 0, count: u.count + 1)
            var n: Int32 = 0
            var i = 0
            while i < u.count {
                let hi = u[i]
                var width = 1
                var scalar: Unicode.Scalar?
                if UTF16.isLeadSurrogate(hi), i + 1 < u.count, UTF16.isTrailSurrogate(u[i + 1]) {
                    width = 2
                    scalar = Unicode.Scalar(0x10000 + ((UInt32(hi) - 0xD800) << 10) + (UInt32(u[i + 1]) - 0xDC00))
                    out[i + 1] = n
                } else {
                    scalar = Unicode.Scalar(UInt32(hi))
                }
                if let scalar, scalar.properties.isAlphabetic { n += 1 }
                i += width
                out[i] = n
            }
            letterPrefixes[index] = out
            prefix = out
        }
        return Int(prefix[max(0, min(g, prefix.count - 1))])
    }

    /// Letters of each spine item (progression denominators; sanitizes every item once).
    public func letterCounts() -> [Int] {
        if let lettersCache { return lettersCache }
        var out: [Int] = []
        for i in 0..<spine.count {
            if let d = cache[i] { out.append(EPUBText.letters(d.textMap.text)); continue }
            let d = (try? package.data(path: spine[i].path)).flatMap { $0 }.flatMap { try? EPUBSanitizer.sanitize($0, href: spine[i].path, package: package) }
            out.append(d.map { EPUBText.letters($0.textMap.text) } ?? 0)
        }
        lettersCache = out
        return out
    }

    /// The locator of a body offset of spine item `index` (D26): the deepest element containing it and the global
    /// progression.
    public func locator(spine index: Int, bodyOffset g: Int) -> Locator {
        let d = document(index)
        let p = d.textMap.point(atOffset: g)
        let prog = EPUBText.progression(letterCounts: letterCounts(), spine: index, lettersBefore: lettersBefore(spine: index, bodyOffset: g))
        return .epub(spine: index, path: p.path, offset: p.offset, progression: (prog * 1_000_000).rounded() / 1_000_000)
    }

    /// The body offset of an EPUB locator, nil when its path no longer resolves.
    public func bodyOffset(_ locator: Locator) -> Int? {
        guard case let .epub(index, path, offset, _) = locator, index >= 0, index < spine.count else { return nil }
        return document(index).textMap.offset(of: EPUBPoint(path: path, offset: offset))
    }

    /// The spine index of a zip path, nil when it is not in the indexed spine.
    public func spineIndex(path: String) -> Int? { spine.firstIndex { $0.path == path } }

    /// Where a link goes: `href` as written in spine item `from` (or in the nav/NCX document at `base`). A
    /// `#fragment` names an `id` of the target item (its element's first text position); no fragment, the item's start.
    /// nil when the target is not a spine item.
    public func resolve(href: String, base: String) -> Locator? {
        guard let (index, fragment) = target(href: href, base: base) else { return nil }
        var g = 0
        if !fragment.isEmpty {
            let d = document(index)
            if let p = d.ids[fragment], let i = d.textMap.index[p] { g = d.textMap.entries[i].start }
        }
        return locator(spine: index, bodyOffset: g)
    }

    /// The spine index and the (percent-decoded) fragment `href` points to; nil when it is not a spine item.
    func target(href: String, base: String) -> (Int, String)? {
        let t = href.trimmingCharacters(in: .whitespaces)
        guard EPUBSanitizer.scheme(t) == nil, !t.hasPrefix("//") else { return nil }
        let parts = t.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let file = parts.first.map(String.init) ?? ""
        let path = file.isEmpty ? base : EPUBPackage.resolve(file, base: (base as NSString).deletingLastPathComponent)
        let fragment = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? String(parts[1])) : ""
        guard let index = spineIndex(path: path) else { return nil }
        return (index, fragment)
    }

    // MARK: Table of contents

    /// The EPUB 3 nav (`nav[epub:type~=toc]`, else the first `nav`) or the NCX `navMap`, nested; at most
    /// `PDFOutline.maxEntries` entries and 16 levels. Titles collapsed and cut to 500 scalars («Sin título» when
    /// empty). Targets outside the indexed spine are nil («Sin destino»).
    public func outline() -> [OutlineEntry] {
        if let outlineCache { return outlineCache }
        let out = readOutline(positions: true)
        outlineCache = out
        return out
    }

    /// The same outline with each target only at the start of its spine item (`.epub(spine: i, path: [], offset: 0,
    /// progression: 0)`), without sanitizing any item: what a search hit needs to name its chapter
    /// (`Search.ChapterLookup`). Resolving fragments and progressions sanitized the whole book (round 4: 0.4 s for
    /// one hit in a 300-chapter EPUB).
    public func itemOutline() -> [OutlineEntry] {
        if let itemOutlineCache { return itemOutlineCache }
        let out = readOutline(positions: false)
        itemOutlineCache = out
        return out
    }

    func readOutline(positions: Bool) -> [OutlineEntry] {
        var out: [OutlineEntry] = []
        var count = 0
        if let nav = package.navPath, let doc = Self.parse(nav, package) {
            let navs = doc.descendants().filter { $0.localName == "nav" }
            let toc = navs.first { n in n.attributes.contains { $0.localName == "type" && $0.value.split(separator: " ").contains("toc") } } ?? navs.first
            if let ol = toc?.first(local: "ol") { out = navList(ol, base: nav, level: 1, positions: positions, count: &count) }
        }
        if out.isEmpty, let ncx = package.ncxPath, let doc = Self.parse(ncx, package), let map = doc.first(local: "navMap") {
            out = ncxList(map, base: ncx, level: 1, positions: positions, count: &count)
        }
        return out
    }

    /// An outline entry's target: the full locator, or only its spine item's start.
    func outlineTarget(_ href: String, base: String, positions: Bool) -> OutlineTarget? {
        if positions { return resolve(href: href, base: base).map(OutlineTarget.epub) }
        return target(href: href, base: base).map { .epub(.epub(spine: $0.0, path: [], offset: 0, progression: 0)) }
    }

    static let maxEntries = 10_000
    static let maxDepth = 16

    static func parse(_ path: String, _ package: EPUBPackage) -> XMLElement? {
        guard let data = try? package.data(path: path) else { return nil }
        if let d = try? XMLReader.parse(data, what: "nav") { return d }
        return try? XMLReader.parse(Data(EPUBSanitizer.recover(data)), what: "nav")
    }

    static func title(_ s: String) -> String {
        let t = TextKey.collapse(s)
        return t.isEmpty ? "Sin título" : Format.ellipsize(t, 500)
    }

    func navList(_ ol: XMLElement, base: String, level: Int, positions: Bool, count: inout Int) -> [OutlineEntry] {
        var out: [OutlineEntry] = []
        for li in ol.elements where li.localName == "li" {
            guard count < Self.maxEntries else { break }
            count += 1
            let label = li.elements.first { $0.localName == "a" || $0.localName == "span" }
            let href = label?.localName == "a" ? label?.attribute("href") : nil
            var e = OutlineEntry(title: Self.title(label?.textContent ?? ""), target: href.flatMap { outlineTarget($0, base: base, positions: positions) }, level: level)
            if level < Self.maxDepth, let sub = li.elements.first(where: { $0.localName == "ol" }) {
                e.children = navList(sub, base: base, level: level + 1, positions: positions, count: &count)
            }
            out.append(e)
        }
        return out
    }

    func ncxList(_ parent: XMLElement, base: String, level: Int, positions: Bool, count: inout Int) -> [OutlineEntry] {
        var out: [OutlineEntry] = []
        for p in parent.elements where p.localName == "navPoint" {
            guard count < Self.maxEntries else { break }
            count += 1
            let label = p.first(local: "navLabel")?.first(local: "text")?.textContent ?? ""
            let src = p.first(local: "content")?.attribute("src")
            var e = OutlineEntry(title: Self.title(label), target: src.flatMap { outlineTarget($0, base: base, positions: positions) }, level: level)
            if level < Self.maxDepth { e.children = ncxList(p, base: base, level: level + 1, positions: positions, count: &count) }
            out.append(e)
        }
        return out
    }

    /// «Este libro no trae índice»: the spine items with their first heading (or «Sección n»).
    public func spineSections() -> [OutlineEntry] {
        (0..<spine.count).map { i in
            let h = document(i).firstHeading
            return OutlineEntry(title: h.isEmpty ? "Sección \(i + 1)" : Format.ellipsize(h, 500),
                                target: .epub(locator(spine: i, bodyOffset: 0)), level: 1)
        }
    }

    // MARK: Serving (the web view's private scheme)

    /// What the private scheme serves for a zip path: spine and manifest XHTML sanitized as `application/xhtml+xml`,
    /// CSS rewritten (`EPUBSanitizer.sanitizeCSS`), other manifest items as stored with their media type; nil (an empty
    /// 404) for anything that is not a manifest item and for obfuscated fonts.
    public func serve(path: String) -> (data: Data, mediaType: String)? {
        guard manifestPaths.contains(path), !obfuscated.contains(path), let item = package.item(path: path),
              let data = try? package.data(path: path) else { return nil }
        switch item.mediaType {
        case "application/xhtml+xml", "text/html":
            if let i = spineIndex(path: path) { return (document(i).xhtml, "application/xhtml+xml") }
            let d = (try? EPUBSanitizer.sanitize(data, href: path, package: package)) ?? EPUBSanitizer.placeholder()
            return (d.xhtml, "application/xhtml+xml")
        case "text/css":
            let css = EPUBSanitizer.sanitizeCSS(String(decoding: data, as: UTF8.self), baseDir: (path as NSString).deletingLastPathComponent,
                                                manifest: manifestPaths, dropOnForeignImport: false) ?? ""
            return (Data(css.utf8), "text/css")
        case "image/svg+xml":
            let d = (try? EPUBSanitizer.sanitizeSVG(data, href: path, package: package)) ?? Data()
            return (d, "image/svg+xml")
        default:
            return (data, item.mediaType.isEmpty ? "application/octet-stream" : item.mediaType)
        }
    }
}

extension EPUBSanitizer {
    /// A standalone SVG manifest item: the SVG allowlist applied to its root (scripts, handlers, foreign URLs and
    /// animation dropped), serialized with the SVG namespace. Empty when it does not parse or is not SVG.
    public static func sanitizeSVG(_ data: Data, href: String, package: EPUBPackage?) throws -> Data {
        guard let root = (try? XMLReader.parse(data, what: "SVG")) ?? (try? XMLReader.parse(Data(recover(data)), what: "SVG")),
              root.namespace == svgNS, root.localName == "svg" else { return Data() }
        var ctx = Context(baseDir: (href as NSString).deletingLastPathComponent, manifest: package.map { Set($0.manifest.map(\.path)) })
        let nodes = sanitizeChildren([.element(root)], &ctx, inBody: false)
        var x = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        for n in nodes {
            guard case .element(var e) = n else { continue }
            e.attributes.insert(("xmlns:xlink", xlinkNS), at: 0)
            serialize(.element(e), parent: .html, into: &x)
        }
        return Data(x.utf8)
    }
}
