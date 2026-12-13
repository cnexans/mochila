import Foundation
import LibretaCore

/// The element path → text offsets map of a sanitized EPUB document (D26): for every element under `<body>` in
/// document order its path from `<body>` (0-based indexes among element children), where its `textContent` starts
/// in the body's `textContent` and its length (UTF-16 units). `text` is the body's `textContent`.
public struct EPUBTextMap: Hashable, Sendable {
    public struct Entry: Hashable, Sendable {
        public var path: [Int]
        public var start: Int
        public var length: Int
    }
    public var entries: [Entry]
    public var text: String
    /// Path → index into `entries`.
    var index: [[Int]: Int]

    public init(entries: [Entry], text: String) {
        self.entries = entries
        self.text = text
        var d: [[Int]: Int] = [:]
        for (i, e) in entries.enumerated() where d[e.path] == nil { d[e.path] = i }
        index = d
    }

    public var length: Int { text.utf16.count }

    /// The point of a body offset (D26): the deepest element containing it — `start ≤ g < start + length`, or with
    /// `end` (a range's end) `start < g ≤ start + length` — and the offset inside that element's `textContent`; the
    /// body itself (`path []`) when no element contains it. `g` is clamped to the text.
    public func point(atOffset g: Int, end: Bool = false) -> EPUBPoint {
        let g = max(0, min(g, length))
        var best: Entry?
        for e in entries {
            let inside = end ? (e.start < g && g <= e.start + e.length) : (e.start <= g && g < e.start + e.length)
            if inside { best = e }
        }
        guard let best else { return EPUBPoint(path: [], offset: g) }
        return EPUBPoint(path: best.path, offset: g - best.start)
    }

    /// The body offset of a point; nil when its path does not exist or the offset is past that element's text.
    public func offset(of p: EPUBPoint) -> Int? {
        if p.path.isEmpty { return p.offset <= length ? p.offset : nil }
        guard let i = index[p.path] else { return nil }
        let e = entries[i]
        return p.offset <= e.length ? e.start + p.offset : nil
    }
}

/// A spine item after sanitizing (D25).
public struct SanitizedDocument: Hashable, Sendable {
    /// Serialized XHTML served to the web view as `application/xhtml+xml`.
    public var xhtml: Data
    public var textMap: EPUBTextMap
    /// `textContent` per block (whitespace collapsed, empty blocks dropped): the indexed unit text joined by «\n».
    public var blocks: [String]
    /// True when the document could not be recovered («Este capítulo no se puede mostrar»).
    public var placeholder: Bool
    /// For every UTF-16 unit of `unitText`, the body offset (`textMap`) it comes from (a separator «\n»: the offset
    /// of the next block's first unit; a collapsed space: its run's first unit).
    public var unitOffsets: [Int]
    /// `id` attribute → element path (first occurrence), for fragment links and TOC targets.
    public var ids: [String: [Int]]
    /// The text of the first `h1`–`h6`, collapsed («» when none).
    public var firstHeading: String

    /// The indexed text of the item (`page_text.text`): `blocks` joined by «\n».
    public var unitText: String { blocks.joined(separator: "\n") }

    /// The body range of a range of `unitText` (UTF-16 offsets): from the first unit's source to just after the last
    /// one's (a block separator at the end adds nothing: it maps to the next block's first unit).
    public func bodyRange(ofUnitRange r: Range<Int>) -> Range<Int>? {
        guard r.lowerBound >= 0, r.upperBound <= unitOffsets.count, !r.isEmpty else { return nil }
        let lastIsSeparator = Array(unitText.utf16)[r.upperBound - 1] == 10
        let end = unitOffsets[r.upperBound - 1] + (lastIsSeparator ? 0 : 1)
        let start = unitOffsets[r.lowerBound]
        return start..<max(start, end)
    }

    /// Letters (`EPUBText.letters`) of the body text before a body offset.
    public func letters(before g: Int) -> Int {
        let u = Array(textMap.text.utf16)
        return EPUBText.letters(String(decoding: u[0..<max(0, min(g, u.count))], as: UTF16.self))
    }
}

/// The allowlist (`shared/epub/allowlist.json`, compiled into `EPUBAllowlistData`).
struct EPUBAllowlist {
    var global: Set<String>
    var globalPrefixes: [String]
    var html: [String: Set<String>]
    var head: [String: Set<String>]
    var svgElements: Set<String>
    var svgAttributes: Set<String>
    var mathElements: Set<String>
    var mathAttributes: Set<String>
    var dropWithContent: Set<String>
    var urlAttributes: Set<String>
    var blocks: Set<String>

    static let shared: EPUBAllowlist = {
        let j = (try? JSONValue.parse(EPUBAllowlistData.json)) ?? .object([:])
        func strings(_ v: JSONValue?) -> [String] { v?.arrayValue?.compactMap(\.stringValue) ?? [] }
        func table(_ v: JSONValue?) -> [String: Set<String>] {
            var d: [String: Set<String>] = [:]
            for (k, a) in v?.objectValue ?? [:] { d[k] = Set(strings(a)) }
            return d
        }
        let o = j.objectValue ?? [:]
        return EPUBAllowlist(global: Set(strings(o["globalAttributes"])), globalPrefixes: strings(o["globalAttributePrefixes"]),
                             html: table(o["html"]), head: table(o["head"]),
                             svgElements: Set(strings(o["svg"]?.objectValue?["elements"])),
                             svgAttributes: Set(strings(o["svg"]?.objectValue?["attributes"])),
                             mathElements: Set(strings(o["mathml"]?.objectValue?["elements"])),
                             mathAttributes: Set(strings(o["mathml"]?.objectValue?["attributes"])),
                             dropWithContent: Set(strings(o["dropWithContent"])), urlAttributes: Set(strings(o["urlAttributes"])),
                             blocks: Set(strings(o["blocks"])))
    }()
}

/// The allowlist sanitizer of D25 (`shared/epub/allowlist.json`, pinned by `conformance/reader/epub-sanitize.json`).
public enum EPUBSanitizer {
    static let xhtmlNS = "http://www.w3.org/1999/xhtml"
    static let svgNS = "http://www.w3.org/2000/svg"
    static let mathNS = "http://www.w3.org/1998/Math/MathML"
    static let epubNS = "http://www.idpf.org/2007/ops"
    static let xlinkNS = "http://www.w3.org/1999/xlink"
    static let xmlNS = "http://www.w3.org/XML/1998/namespace"
    /// Longest `data:` image URL kept (characters).
    public static let maxDataURL = 16 << 20
    /// «Este capítulo no se puede mostrar» (drawn by CSS, so the placeholder has no text).
    public static let placeholderMessage = "Este capítulo no se puede mostrar"

    enum Kind { case html, svg, math }

    /// A sanitized node.
    indirect enum Node {
        case element(Element)
        case text(String)
    }

    struct Element {
        var kind: Kind
        var name: String
        var attributes: [(String, String)]
        var children: [Node]
    }

    /// Sanitizes a spine document: a strict parse, else the D25 recovery pass and a strict parse of its output, else
    /// the placeholder. Elements and attributes outside the allowlist are dropped (unknown elements keep their
    /// children; `dropWithContent` elements go whole), `epub:switch` keeps only its `epub:default`, `<style>` elements
    /// found in `<body>` move to `<head>` (so CSS never counts as text), URLs are resolved against `href` (a zip path)
    /// and kept only when they name a manifest item of `package` (`#fragment` links and `data:image/png|jpeg|gif|webp`
    /// stay; anything else becomes `about:blank`, the original in `data-lecturas-href`), and the result is
    /// serialized as XHTML. Without a package (text only, at import) every relative URL counts as foreign; the text is
    /// the same. Never throws for bad markup.
    public static func sanitize(_ data: Data, href: String, package: EPUBPackage?) throws -> SanitizedDocument {
        try sanitize(data, href: href, manifest: package.map { Set($0.manifest.map(\.path)) })
    }

    /// `sanitize` with the manifest's zip paths (nil: no package).
    public static func sanitize(_ data: Data, href: String, manifest: Set<String>?) throws -> SanitizedDocument {
        var ctx = Context(baseDir: (href as NSString).deletingLastPathComponent, manifest: manifest)
        let root: XMLElement
        if let r = try? XMLReader.parse(data, what: "XHTML") {
            root = r
        } else if data.count <= XMLReader.maxBytes, let r = try? XMLReader.parse(Data(recover(data)), what: "XHTML") {
            root = r
        } else {
            return placeholder()
        }
        // Head and body of the source.
        let isHTML = root.localName.lowercased() == "html"
        let srcHead = isHTML ? root.elements.first { $0.localName.lowercased() == "head" } : nil
        let srcBody: XMLElement? = isHTML ? root.elements.first { $0.localName.lowercased() == "body" } : nil
        let bodyChildren: [XMLNode] = srcBody?.children ?? (isHTML ? root.children.filter {
            if case .element(let e) = $0 { return e.localName.lowercased() != "head" } else { return true }
        } : [.element(root)])
        var head: [Node] = []
        if let srcHead { head = sanitizeHead(srcHead.children, &ctx) }
        let body = sanitizeChildren(bodyChildren, &ctx, inBody: true)
        head.append(contentsOf: ctx.movedStyles)
        var rootAttrs: [(String, String)] = []
        for a in root.attributes {
            if let n = attributeName(a, kind: .html), ["lang", "xml:lang", "dir"].contains(n) { rootAttrs.append((n, a.value)) }
        }
        var bodyAttrs: [(String, String)] = []
        if let srcBody { bodyAttrs = sanitizeAttributes(srcBody, kind: .html, name: "body", &ctx) }
        return finish(head: head, body: body, rootAttrs: rootAttrs, bodyAttrs: bodyAttrs, placeholder: false)
    }

    /// The placeholder page (D25): an empty body whose message is drawn by CSS, so it has no text.
    static func placeholder() -> SanitizedDocument {
        let style = Element(kind: .html, name: "style", attributes: [],
                            children: [.text("body.lecturas-placeholder::before{content:\"\(placeholderMessage)\";font-style:italic}")])
        return finish(head: [.element(style)], body: [], rootAttrs: [], bodyAttrs: [("class", "lecturas-placeholder")], placeholder: true)
    }

    struct Context {
        var baseDir: String
        var manifest: Set<String>?
        var movedStyles: [Node] = []
    }

    // MARK: Tree

    static func kind(of e: XMLElement) -> Kind? {
        switch e.namespace {
        case nil, xhtmlNS?: return .html
        case svgNS?: return .svg
        case mathNS?: return .math
        default: return nil
        }
    }

    static func sanitizeHead(_ nodes: [XMLNode], _ ctx: inout Context) -> [Node] {
        let list = EPUBAllowlist.shared
        var out: [Node] = []
        for n in nodes {
            guard case .element(let e) = n, kind(of: e) == .html else { continue }
            let name = e.localName.lowercased()
            guard list.head[name] != nil else { continue }
            switch name {
            case "title":
                out.append(.element(Element(kind: .html, name: "title", attributes: [], children: [.text(cleanText(e.textContent))])))
            case "style":
                if let s = sanitizeStyle(e, &ctx) { out.append(.element(s)) }
            case "link":
                if let l = sanitizeLink(e, &ctx) { out.append(.element(l)) }
            case "meta":
                if e.attribute("http-equiv") != nil { continue }
                let attrs = sanitizeAttributes(e, kind: .html, name: "meta", &ctx)
                if !attrs.isEmpty { out.append(.element(Element(kind: .html, name: "meta", attributes: attrs, children: []))) }
            default:
                continue
            }
        }
        return out
    }

    /// `<link rel=stylesheet href>` of a manifest item; anything else is dropped.
    static func sanitizeLink(_ e: XMLElement, _ ctx: inout Context) -> Element? {
        let rel = (e.attribute("rel") ?? "").lowercased().split(separator: " ")
        guard rel.contains("stylesheet"), let href = e.attribute("href"), isManifest(href, ctx) else { return nil }
        let attrs = sanitizeAttributes(e, kind: .html, name: "link", &ctx)
        return Element(kind: .html, name: "link", attributes: attrs, children: [])
    }

    /// A `<style>` element: its CSS rewritten; nil (dropped) when it `@import`s anything that is not a manifest item.
    static func sanitizeStyle(_ e: XMLElement, _ ctx: inout Context, as k: Kind = .html) -> Element? {
        guard let css = sanitizeCSS(e.textContent, baseDir: ctx.baseDir, manifest: ctx.manifest, dropOnForeignImport: true) else { return nil }
        let attrs = sanitizeAttributes(e, kind: k, name: "style", &ctx)
        return Element(kind: k, name: "style", attributes: attrs, children: [.text(cleanText(css))])
    }

    static func sanitizeChildren(_ nodes: [XMLNode], _ ctx: inout Context, inBody: Bool) -> [Node] {
        let list = EPUBAllowlist.shared
        var out: [Node] = []
        for n in nodes {
            switch n {
            case .text(let t):
                let c = cleanText(t)
                if !c.isEmpty { out.append(.text(c)) }
            case .element(let e):
                if e.namespace == epubNS {
                    if e.localName == "switch" {
                        for d in e.elements where d.namespace == epubNS && d.localName == "default" {
                            out.append(contentsOf: sanitizeChildren(d.children, &ctx, inBody: inBody))
                        }
                        continue
                    }
                    out.append(contentsOf: sanitizeChildren(e.children, &ctx, inBody: inBody))
                    continue
                }
                guard let k = kind(of: e) else {
                    out.append(contentsOf: sanitizeChildren(e.children, &ctx, inBody: inBody))
                    continue
                }
                let name = k == .html ? e.localName.lowercased() : e.localName
                if list.dropWithContent.contains(name) { continue }
                if name == "style" {
                    // In a document every style moves to <head> as an HTML style (CSS is never text); in a standalone
                    // SVG it stays where it is.
                    if inBody {
                        if let s = sanitizeStyle(e, &ctx) { ctx.movedStyles.append(.element(s)) }
                    } else if let s = sanitizeStyle(e, &ctx, as: k) {
                        out.append(.element(s))
                    }
                    continue
                }
                if k == .html, name == "link" {
                    if let l = sanitizeLink(e, &ctx) { ctx.movedStyles.append(.element(l)) }
                    continue
                }
                if k == .html, list.head[name] != nil && list.html[name] == nil { continue }
                let allowed: Bool
                switch k {
                case .html: allowed = list.html[name] != nil
                case .svg: allowed = list.svgElements.contains(name)
                case .math: allowed = list.mathElements.contains(name)
                }
                let children = sanitizeChildren(e.children, &ctx, inBody: inBody)
                guard allowed else { out.append(contentsOf: children); continue }
                let attrs = sanitizeAttributes(e, kind: k, name: name, &ctx)
                out.append(.element(Element(kind: k, name: name, attributes: attrs, children: children)))
            }
        }
        return out
    }

    /// The attribute's name as it is checked and written: `xml:lang`, `epub:type`, `xlink:href`, or the local name
    /// (lowercased for HTML) for attributes without a namespace; nil for any other namespace.
    static func attributeName(_ a: XMLElement.Attribute, kind: Kind) -> String? {
        switch a.namespace {
        case nil: return kind == .html ? a.localName.lowercased() : a.localName
        case xmlNS?: return "xml:" + a.localName
        case epubNS?: return "epub:" + a.localName
        case xlinkNS?: return "xlink:" + a.localName
        default: return nil
        }
    }

    static func sanitizeAttributes(_ e: XMLElement, kind: Kind, name: String, _ ctx: inout Context) -> [(String, String)] {
        let list = EPUBAllowlist.shared
        var out: [(String, String)] = []
        var original: String?
        var stated: String?
        var seen = Set<String>()
        for a in e.attributes {
            guard let n = attributeName(a, kind: kind), !n.lowercased().hasPrefix("on"), seen.insert(n).inserted else { continue }
            // Already sanitized markup keeps its recorded original (so sanitizing is idempotent); one written here wins.
            if n == "data-lecturas-href" { stated = cleanText(a.value); continue }
            let specific: Bool
            switch kind {
            case .html: specific = (list.html[name] ?? list.head[name] ?? []).contains(n)
            case .svg: specific = list.svgAttributes.contains(n)
            case .math: specific = list.mathAttributes.contains(n)
            }
            guard specific || list.global.contains(n) || list.globalPrefixes.contains(where: { n.hasPrefix($0) }) else { continue }
            var value = cleanText(a.value)
            if n == "style" {
                value = sanitizeCSS(value, baseDir: ctx.baseDir, manifest: ctx.manifest, dropOnForeignImport: false) ?? ""
            } else if list.urlAttributes.contains(n) {
                if n == "srcset" {
                    let (v, orig) = rewriteSrcset(value, ctx)
                    value = v
                    if original == nil { original = orig }
                } else {
                    let (v, orig) = rewriteURL(value, attribute: n, ctx)
                    value = v
                    if original == nil { original = orig }
                }
            }
            out.append((n, value))
        }
        if let original = original ?? stated { out.append(("data-lecturas-href", original)) }
        return out
    }

    // MARK: URLs and CSS

    static let imageData = ["data:image/png", "data:image/jpeg", "data:image/gif", "data:image/webp"]

    static func isManifest(_ url: String, _ ctx: Context) -> Bool {
        guard let manifest = ctx.manifest else { return false }
        let t = url.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.hasPrefix("#"), !t.hasPrefix("//"), scheme(t) == nil else { return false }
        return manifest.contains(EPUBPackage.resolve(t, base: ctx.baseDir))
    }

    /// The URL scheme (lowercased) when the string starts with one.
    static func scheme(_ s: String) -> String? {
        var out = ""
        for (i, c) in s.unicodeScalars.enumerated() {
            if c == ":" { return i > 0 ? out.lowercased() : nil }
            let ok = (c.isASCII && (c.properties.isAlphabetic || (i > 0 && (("0"..."9").contains(c) || c == "+" || c == "-" || c == "."))))
            if !ok { return nil }
            out.unicodeScalars.append(c)
        }
        return nil
    }

    /// One URL (D25): kept when empty, a `#fragment`, `about:blank`, a manifest item, or (not for links) a `data:` image within
    /// `maxDataURL`; else `about:blank` and the original is returned for `data-lecturas-href`.
    static func rewriteURL(_ value: String, attribute: String, _ ctx: Context) -> (String, String?) {
        let t = value.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.hasPrefix("#") || t.lowercased() == "about:blank" { return (value, nil) }
        if let s = scheme(t) {
            if s == "data", imageData.contains(where: { t.lowercased().hasPrefix($0) }), t.utf16.count <= maxDataURL {
                return (t, nil)
            }
            return ("about:blank", value)
        }
        if t.hasPrefix("//") { return ("about:blank", value) }
        return isManifest(t, ctx) ? (t, nil) : ("about:blank", value)
    }

    /// `srcset`: each candidate's URL rewritten like `rewriteURL`, descriptors kept; candidates joined «, ».
    static func rewriteSrcset(_ value: String, _ ctx: Context) -> (String, String?) {
        var out: [String] = []
        var original: String?
        let s = Array(value.unicodeScalars)
        var i = 0
        func ws(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}" }
        while i < s.count {
            while i < s.count, ws(s[i]) || s[i] == "," { i += 1 }
            guard i < s.count else { break }
            var url = String.UnicodeScalarView()
            while i < s.count, !ws(s[i]) { url.append(s[i]); i += 1 }
            var u = String(url)
            var ended = false
            while u.hasSuffix(",") { u.removeLast(); ended = true }
            var desc = String.UnicodeScalarView()
            if !ended {
                while i < s.count, s[i] != "," { desc.append(s[i]); i += 1 }
            }
            let (nu, orig) = rewriteURL(u, attribute: "srcset", ctx)
            if original == nil { original = orig }
            let d = String(desc).trimmingCharacters(in: .whitespaces)
            out.append(d.isEmpty ? nu : nu + " " + d)
        }
        return (out.joined(separator: ", "), original.map { _ in value })
    }

    /// CSS with every `url(…)` and `@import` target rewritten (manifest items and `data:` images stay, anything else
    /// `about:blank`) and `image-set(` / `-webkit-image-set(` neutralized (`none-set(`). Comments and strings are
    /// copied. With `dropOnForeignImport`, nil when an `@import` names anything that is not a manifest item (the
    /// `<style>` element is dropped, D25). `baseDir` is the directory the CSS's relative URLs resolve against.
    public static func sanitizeCSS(_ css: String, baseDir: String, manifest: Set<String>?, dropOnForeignImport: Bool) -> String? {
        let ctx = Context(baseDir: baseDir, manifest: manifest)
        let s = decodeLetterEscapes(Array(css.unicodeScalars))
        var out = String.UnicodeScalarView()
        var i = 0
        func starts(_ word: String, at k: Int) -> Bool {
            let w = Array(word.unicodeScalars)
            guard k + w.count <= s.count else { return false }
            for (j, c) in w.enumerated() where Character(s[k + j]).lowercased() != Character(c).lowercased() { return false }
            return true
        }
        func readString(_ k: inout Int) -> String {
            let q = s[k]
            k += 1
            var v = String.UnicodeScalarView()
            while k < s.count, s[k] != q {
                if s[k] == "\\", k + 1 < s.count { v.append(s[k]); v.append(s[k + 1]); k += 2; continue }
                if s[k] == "\n" { break }
                v.append(s[k]); k += 1
            }
            if k < s.count, s[k] == q { k += 1 }
            return String(v)
        }
        func target(_ raw: String) -> (String, Bool) {
            let (v, orig) = rewriteURL(raw, attribute: "src", ctx)
            return (v, orig == nil)
        }
        func quoted(_ v: String) -> String { "\"" + v.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        while i < s.count {
            let c = s[i]
            if c == "/", i + 1 < s.count, s[i + 1] == "*" {
                var k = i + 2
                while k + 1 < s.count, !(s[k] == "*" && s[k + 1] == "/") { k += 1 }
                k = min(s.count, k + 2)
                out.append(contentsOf: s[i..<k]); i = k
                continue
            }
            if c == "\"" || c == "'" {
                var k = i
                _ = readString(&k)
                out.append(contentsOf: s[i..<k]); i = k
                continue
            }
            if c == "@", starts("@import", at: i) {
                var k = i + 7
                while k < s.count, s[k] == " " || s[k] == "\t" || s[k] == "\n" { k += 1 }
                var raw: String?
                if k < s.count, s[k] == "\"" || s[k] == "'" {
                    raw = readString(&k)
                } else if starts("url(", at: k) {
                    k += 4
                    raw = readURLArgument(s, &k)
                }
                if let raw {
                    let (v, ok) = target(raw)
                    if !ok && dropOnForeignImport { return nil }
                    out.append(contentsOf: "@import url(\(quoted(v)))".unicodeScalars)
                    i = k
                    continue
                }
            }
            if starts("url(", at: i), i == 0 || !isIdent(s[i - 1]) {
                var k = i + 4
                let raw = readURLArgument(s, &k)
                let (v, _) = target(raw)
                out.append(contentsOf: "url(\(quoted(v)))".unicodeScalars)
                i = k
                continue
            }
            if starts("-webkit-image-set(", at: i), i == 0 || !isIdent(s[i - 1]) {
                out.append(contentsOf: "none-set(".unicodeScalars); i += 18
                continue
            }
            if starts("image-set(", at: i), i == 0 || !isIdent(s[i - 1]) {
                out.append(contentsOf: "none-set(".unicodeScalars); i += 10
                continue
            }
            out.append(c)
            i += 1
        }
        return String(out)
    }

    /// CSS with every escape that stands for an ASCII letter (`\75 ` = `u`, `\l` = `l`) outside comments and strings
    /// replaced by the letter (a hex escape's one trailing whitespace goes with it), so escaped forms of `url(`,
    /// `@import` and `image-set(` are seen (Implementation decisions «CSS escapes»). An escaped letter means the letter
    /// itself in CSS, so the style does not change; every other escape is kept as written.
    static func decodeLetterEscapes(_ s: [Unicode.Scalar]) -> [Unicode.Scalar] {
        guard s.contains("\\") else { return s }
        func hexValue(_ c: Unicode.Scalar) -> UInt32? {
            switch c {
            case "0"..."9": return c.value - 0x30
            case "a"..."f": return c.value - 0x61 + 10
            case "A"..."F": return c.value - 0x41 + 10
            default: return nil
            }
        }
        func isLetter(_ v: UInt32) -> Bool { (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) }
        var out: [Unicode.Scalar] = []
        out.reserveCapacity(s.count)
        var i = 0
        while i < s.count {
            let c = s[i]
            if c == "/", i + 1 < s.count, s[i + 1] == "*" {
                var k = i + 2
                while k + 1 < s.count, !(s[k] == "*" && s[k + 1] == "/") { k += 1 }
                k = min(s.count, k + 2)
                out.append(contentsOf: s[i..<k]); i = k
                continue
            }
            if c == "\"" || c == "'" {
                var k = i + 1
                while k < s.count, s[k] != c, s[k] != "\n" { k += s[k] == "\\" ? 2 : 1 }
                k = min(s.count, k + 1)
                out.append(contentsOf: s[i..<k]); i = k
                continue
            }
            if c == "\\", i + 1 < s.count {
                if hexValue(s[i + 1]) != nil {
                    var k = i + 1
                    var v: UInt32 = 0
                    while k < s.count, k - i <= 6, let h = hexValue(s[k]) { v = v &* 16 &+ h; k += 1 }
                    if isLetter(v) {
                        if k < s.count, s[k] == " " || s[k] == "\t" || s[k] == "\n" || s[k] == "\r" || s[k] == "\u{0C}" { k += 1 }
                        out.append(Unicode.Scalar(v)!); i = k
                        continue
                    }
                } else if isLetter(s[i + 1].value) {
                    out.append(s[i + 1]); i += 2
                    continue
                }
                out.append(c); out.append(s[i + 1]); i += 2
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }

    static func isIdent(_ c: Unicode.Scalar) -> Bool { c.properties.isAlphabetic || ("0"..."9").contains(c) || c == "-" || c == "_" || c == "\\" }

    /// The argument of `url(` (quoted or bare) up to its `)`; `k` ends after the `)`.
    static func readURLArgument(_ s: [Unicode.Scalar], _ k: inout Int) -> String {
        while k < s.count, s[k] == " " || s[k] == "\t" || s[k] == "\n" { k += 1 }
        var v = String.UnicodeScalarView()
        if k < s.count, s[k] == "\"" || s[k] == "'" {
            let q = s[k]
            k += 1
            while k < s.count, s[k] != q {
                if s[k] == "\\", k + 1 < s.count { v.append(s[k + 1]); k += 2; continue }
                v.append(s[k]); k += 1
            }
            if k < s.count { k += 1 }
            while k < s.count, s[k] != ")" { k += 1 }
        } else {
            while k < s.count, s[k] != ")" {
                if s[k] == "\\", k + 1 < s.count { v.append(s[k + 1]); k += 2; continue }
                v.append(s[k]); k += 1
            }
        }
        if k < s.count { k += 1 }
        return String(v).trimmingCharacters(in: .whitespaces)
    }

    /// Characters XML 1.0 cannot hold (C0 controls but tab, line feed and carriage return; U+FFFE, U+FFFF) removed.
    static func cleanText(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { ($0.value < 0x20 && $0 != "\t" && $0 != "\n" && $0 != "\r") || $0.value == 0xFFFE || $0.value == 0xFFFF }) else { return s }
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars where !(u.value < 0x20 && u != "\t" && u != "\n" && u != "\r") && u.value != 0xFFFE && u.value != 0xFFFF {
            out.append(u)
        }
        return String(out)
    }

    // MARK: Output

    static func finish(head: [Node], body: [Node], rootAttrs: [(String, String)], bodyAttrs: [(String, String)],
                       placeholder: Bool) -> SanitizedDocument {
        var x = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<html xmlns=\"\(xhtmlNS)\" xmlns:epub=\"\(epubNS)\" xmlns:xlink=\"\(xlinkNS)\""
        for (n, v) in rootAttrs { x += " \(n)=\"\(escape(v, attribute: true))\"" }
        x += "><head>"
        for n in head { serialize(n, parent: .html, into: &x) }
        x += "</head><body"
        for (n, v) in bodyAttrs { x += " \(n)=\"\(escape(v, attribute: true))\"" }
        x += ">"
        for n in body { serialize(n, parent: .html, into: &x) }
        x += "</body></html>\n"
        // Text map, blocks, ids, first heading.
        let list = EPUBAllowlist.shared
        var entries: [EPUBTextMap.Entry] = []
        var text: [UInt16] = []
        var ids: [String: [Int]] = [:]
        var heading: String?
        var blocks: [String] = []
        var offsets: [Int] = []
        var current: [(UInt16, Int)] = []
        func flush() {
            let (b, o) = collapse(current)
            current = []
            guard !b.isEmpty else { return }
            if !blocks.isEmpty { offsets.append(o[0]) }
            blocks.append(b)
            offsets.append(contentsOf: o)
        }
        func walk(_ nodes: [Node], path: [Int]) {
            var childIndex = 0
            for n in nodes {
                switch n {
                case .text(let t):
                    for u in t.utf16 { current.append((u, text.count)); text.append(u) }
                case .element(let e):
                    let p = path + [childIndex]
                    childIndex += 1
                    let entryIndex = entries.count
                    entries.append(EPUBTextMap.Entry(path: p, start: text.count, length: 0))
                    if let id = e.attributes.first(where: { $0.0 == "id" })?.1, ids[id] == nil { ids[id] = p }
                    let block = e.kind == .html && list.blocks.contains(e.name)
                    if block { flush() }
                    let before = text.count
                    walk(e.children, path: p)
                    if block { flush() }
                    entries[entryIndex].length = text.count - before
                    if heading == nil, e.kind == .html, ["h1", "h2", "h3", "h4", "h5", "h6"].contains(e.name) {
                        let h = TextKey.collapse(String(decoding: text[before...], as: UTF16.self))
                        if !h.isEmpty { heading = h }
                    }
                }
            }
        }
        walk(body, path: [])
        flush()
        return SanitizedDocument(xhtml: Data(x.utf8), textMap: EPUBTextMap(entries: entries, text: String(decoding: text, as: UTF16.self)),
                                 blocks: blocks, placeholder: placeholder, unitOffsets: offsets, ids: ids, firstHeading: heading ?? "")
    }

    /// Whitespace runs (`TextKey.isSpaceOrControl`) → one space, trimmed; no normalization, so every output unit maps
    /// to a source unit (a collapsed space to its run's first unit).
    static func collapse(_ units: [(UInt16, Int)]) -> (String, [Int]) {
        var out: [UInt16] = []
        var map: [Int] = []
        var pending: Int?
        var i = 0
        while i < units.count {
            let (u, o) = units[i]
            var scalar: Unicode.Scalar?
            var n = 1
            if UTF16.isLeadSurrogate(u), i + 1 < units.count, UTF16.isTrailSurrogate(units[i + 1].0) {
                scalar = Unicode.Scalar((UInt32(u) - 0xD800) << 10 + (UInt32(units[i + 1].0) - 0xDC00) + 0x10000)
                n = 2
            } else {
                scalar = Unicode.Scalar(u)
            }
            if let sc = scalar, TextKey.isSpaceOrControl(sc) {
                if pending == nil && !out.isEmpty { pending = o }
                i += n
                continue
            }
            if let p = pending { out.append(32); map.append(p); pending = nil }
            for k in 0..<n { out.append(units[i + k].0); map.append(units[i + k].1) }
            i += n
        }
        return (String(decoding: out, as: UTF16.self), map)
    }

    static let namespaces: [Kind: String] = [.html: xhtmlNS, .svg: svgNS, .math: mathNS]
    static let voidHTML: Set<String> = ["br", "hr", "img", "col", "source", "track", "wbr", "link", "meta"]

    static func serialize(_ n: Node, parent: Kind, into x: inout String) {
        switch n {
        case .text(let t): x += escape(t, attribute: false)
        case .element(let e):
            x += "<" + e.name
            if e.kind != parent { x += " xmlns=\"\(namespaces[e.kind]!)\"" }
            for (k, v) in e.attributes { x += " \(k)=\"\(escape(v, attribute: true))\"" }
            if e.children.isEmpty { x += "/>"; return }
            x += ">"
            for c in e.children { serialize(c, parent: e.kind, into: &x) }
            x += "</" + e.name + ">"
        }
    }

    static func escape(_ s: String, attribute: Bool) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"" where attribute: out += "&quot;"
            case "\t" where attribute: out += "&#9;"
            case "\n" where attribute: out += "&#10;"
            case "\r": out += "&#13;"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }

    // MARK: Recovery pass (D25)

    static let voidRecovery: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]
    static let rawText: Set<String> = ["script", "style"]

    /// Rewrites malformed XHTML into well-formed XML (D25, identical in both cores): comments, doctypes and
    /// processing instructions dropped; CDATA kept; HTML5 named entities resolved (unknown ones and bare `&` →
    /// `&amp;`); `<` that starts no tag (a start tag is `<` + a name — ASCII letter, `_`, `:` or a non-ASCII byte, then
    /// those, digits, `-`, `.` — followed by whitespace, `>` or `/`; an end tag `</` + such a name) → `&lt;`;
    /// attributes with invalid names dropped; void elements self-closed; attributes without value → `a="a"`,
    /// unquoted values quoted, duplicates → the first wins; an end tag closes the open elements down to the one it
    /// matches (exactly, else ignoring ASCII case) and is dropped when nothing matches; `script`/`style` content is
    /// raw text up to its end tag; anything outside the first root element is dropped (void and raw-text elements before
    /// it too); numeric references to characters XML cannot hold become `&amp;…`; open elements are closed at the
    /// end. Linear time; an empty result when the output would be deeper or carry more attributes than the strict
    /// parser accepts.
    static func recover(_ data: Data) -> [UInt8] {
        var b = [UInt8](data)
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { b.removeFirst(3) }
        var out: [UInt8] = []
        out.reserveCapacity(b.count + 64)
        var stack: [String] = []
        var exactOpen: [String: Int] = [:]
        var lowerOpen: [String: Int] = [:]
        func push(_ name: String) {
            stack.append(name)
            exactOpen[name, default: 0] += 1
            lowerOpen[name.lowercased(), default: 0] += 1
        }
        func pop() -> String {
            let name = stack.removeLast()
            exactOpen[name, default: 1] -= 1
            lowerOpen[name.lowercased(), default: 1] -= 1
            return name
        }
        var rootDone = false
        var i = 0
        let n = b.count
        func starts(_ s: String, _ k: Int) -> Bool {
            let u = Array(s.utf8)
            guard k + u.count <= n else { return false }
            for j in 0..<u.count where b[k + j] != u[j] { return false }
            return true
        }
        func startsCI(_ s: String, _ k: Int) -> Bool {
            let u = Array(s.utf8)
            guard k + u.count <= n else { return false }
            for j in 0..<u.count where lowerASCII(b[k + j]) != u[j] { return false }
            return true
        }
        func find(_ s: String, from k: Int) -> Int? {
            var j = k
            while j < n { if starts(s, j) { return j }; j += 1 }
            return nil
        }
        func emit(_ s: String) { if !stack.isEmpty || !rootDone { out.append(contentsOf: Array(s.utf8)) } }
        func emitText(_ bytes: ArraySlice<UInt8>) {
            guard !stack.isEmpty else { return }
            out.append(contentsOf: escapeText(bytes))
        }
        func isNameStart(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x3A || c >= 0x80 }
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C }
        func isNameChar(_ c: UInt8) -> Bool { isNameStart(c) || (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x2E }
        /// The end of a start tag's name at `k`, when a name starts there and is followed by a space, `>` or `/`.
        func tagNameEnd(_ k: Int) -> Int? {
            guard k < n, isNameStart(b[k]) else { return nil }
            var e = k
            while e < n, isNameChar(b[e]) { e += 1 }
            guard e == n || isSpace(b[e]) || b[e] == 0x3E || b[e] == 0x2F else { return nil }
            return e
        }
        var textStart = 0
        func flushText(_ end: Int) { if end > textStart { emitText(b[textStart..<end]) } }
        while i < n {
            guard b[i] == 0x3C else { i += 1; continue }
            flushText(i)
            if starts("<!--", i) {
                i = (find("-->", from: i + 4).map { $0 + 3 }) ?? n
            } else if starts("<![CDATA[", i) {
                let end = find("]]>", from: i + 9) ?? n
                if !stack.isEmpty { out.append(contentsOf: Array("<![CDATA[".utf8)); out.append(contentsOf: b[(i + 9)..<end]); out.append(contentsOf: Array("]]>".utf8)) }
                i = min(n, end + 3)
            } else if i + 1 < n, b[i + 1] == 0x21 || b[i + 1] == 0x3F {
                i = (b[i...].firstIndex(of: 0x3E).map { $0 + 1 }) ?? n
            } else if i + 2 < n, b[i + 1] == 0x2F, isNameStart(b[i + 2]) {
                var k = i + 2
                let s = k
                while k < n, isNameChar(b[k]) { k += 1 }
                let name = String(decoding: b[s..<k], as: UTF8.self)
                i = (b[k...].firstIndex(of: 0x3E).map { $0 + 1 }) ?? n
                // Open-element counts (exact and lowercased) make a miss O(1); a hit scans only what it pops.
                let lname = name.lowercased()
                var m: Int?
                if exactOpen[name, default: 0] > 0 { m = stack.lastIndex(of: name) }
                else if lowerOpen[lname, default: 0] > 0 { m = stack.lastIndex(where: { $0.lowercased() == lname }) }
                if let m {
                    while stack.count > m { out.append(contentsOf: Array("</\(pop())>".utf8)) }
                    if stack.isEmpty { rootDone = true }
                }
            } else if let nameEnd = tagNameEnd(i + 1) {
                var k = nameEnd
                let s = i + 1
                let name = String(decoding: b[s..<k], as: UTF8.self)
                var attrs: [(String, String)] = []
                var attrNames: Set<String> = []
                var selfClosing = false
                while k < n {
                    while k < n, isSpace(b[k]) { k += 1 }
                    guard k < n else { break }
                    if b[k] == 0x3E { k += 1; break }
                    if b[k] == 0x2F { if k + 1 < n, b[k + 1] == 0x3E { selfClosing = true; k += 2; break }; k += 1; continue }
                    let a = k
                    while k < n, !isSpace(b[k]), b[k] != 0x3E, b[k] != 0x3D, !(b[k] == 0x2F && k + 1 < n && b[k + 1] == 0x3E) { k += 1 }
                    if k == a { k += 1; continue }
                    let an = String(decoding: b[a..<k], as: UTF8.self)
                    while k < n, isSpace(b[k]) { k += 1 }
                    var value = an
                    if k < n, b[k] == 0x3D {
                        k += 1
                        while k < n, isSpace(b[k]) { k += 1 }
                        if k < n, b[k] == 0x22 || b[k] == 0x27 {
                            let q = b[k]
                            let v = k + 1
                            k = b[v...].firstIndex(of: q) ?? n
                            value = String(decoding: b[v..<k], as: UTF8.self)
                            if k < n { k += 1 }
                        } else {
                            let v = k
                            while k < n, !isSpace(b[k]), b[k] != 0x3E { k += 1 }
                            value = String(decoding: b[v..<k], as: UTF8.self)
                        }
                    }
                    let validName = isNameStart(an.utf8.first ?? 0) && an.utf8.allSatisfy(isNameChar)
                    if validName, attrNames.insert(an).inserted {
                        // More attributes than the strict parser accepts: its parse of the output would fail anyway.
                        guard attrs.count < XMLReader.maxAttributes else { return [] }
                        attrs.append((an, value))
                    }
                }
                i = k
                guard !rootDone else { continue }
                var tag = "<" + name
                for (an, v) in attrs { tag += " \(an)=\"\(String(decoding: escapeAttribute(Array(v.utf8)), as: UTF8.self))\"" }
                let lower = name.lowercased()
                if selfClosing || voidRecovery.contains(lower) {
                    // Before the root element (a stray <meta>, <link>), dropped: it must not become the root.
                    if !stack.isEmpty { emit(tag + "/>") }
                } else if rawText.contains(lower) {
                    var end = i
                    while end < n, !(b[end] == 0x3C && end + 1 < n && b[end + 1] == 0x2F && startsCI("</" + lower, end)) { end += 1 }
                    if !stack.isEmpty {
                        emit(tag + ">")
                        out.append(contentsOf: escapeRaw(b[i..<end]))
                        emit("</\(name)>")
                    }
                    i = (b[end...].firstIndex(of: 0x3E).map { $0 + 1 }) ?? n
                } else {
                    // Deeper than the strict parser accepts: its parse of the output would fail anyway.
                    guard stack.count <= XMLReader.maxDepth else { return [] }
                    emit(tag + ">")
                    push(name)
                }
            } else {
                if !stack.isEmpty { out.append(contentsOf: Array("&lt;".utf8)) }
                i += 1
            }
            textStart = i
        }
        flushText(n)
        while let last = stack.popLast() { out.append(contentsOf: Array("</\(last)>".utf8)) }
        return out
    }

    static func lowerASCII(_ c: UInt8) -> UInt8 { (c >= 0x41 && c <= 0x5A) ? c + 32 : c }

    /// Text with references fixed: numeric references and the five XML entities kept, HTML5 named entities replaced by
    /// their characters (escaped when they are `<` or `&`), anything else `&amp;`; `<` and `>` escaped.
    static func escapeText(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var k = bytes.startIndex
        while k < bytes.endIndex {
            let c = bytes[k]
            if c == 0x26 {
                if let semi = bytes[k..<min(bytes.endIndex, k + 40)].firstIndex(of: 0x3B), semi > k + 1 {
                    let ref = String(decoding: bytes[(k + 1)..<semi], as: UTF8.self)
                    if ref.hasPrefix("#") {
                        let hex = ref.hasPrefix("#x") || ref.hasPrefix("#X")
                        if let v = UInt32(ref.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), v == 0x9 || v == 0xA || v == 0xD || (0x20...0xD7FF).contains(v)
                            || (0xE000...0xFFFD).contains(v) || (0x10000...0x10FFFF).contains(v) {
                            out.append(contentsOf: bytes[k...semi]); k = semi + 1; continue
                        }
                    } else if ["amp", "lt", "gt", "quot", "apos"].contains(ref) {
                        out.append(contentsOf: bytes[k...semi]); k = semi + 1; continue
                    } else if let v = XMLReader.entities[ref] {
                        for u in v.unicodeScalars {
                            if u == "<" { out.append(contentsOf: Array("&lt;".utf8)) } else if u == "&" { out.append(contentsOf: Array("&amp;".utf8)) }
                            else { out.append(contentsOf: Array(String(u).utf8)) }
                        }
                        k = semi + 1
                        continue
                    }
                }
                out.append(contentsOf: Array("&amp;".utf8))
            } else if c == 0x3C {
                out.append(contentsOf: Array("&lt;".utf8))
            } else if c == 0x3E {
                out.append(contentsOf: Array("&gt;".utf8))
            } else {
                out.append(c)
            }
            k += 1
        }
        return out
    }

    static func escapeAttribute(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        for c in escapeText(bytes[...]) {
            if c == 0x22 { out.append(contentsOf: Array("&quot;".utf8)) } else { out.append(c) }
        }
        return out
    }

    /// Raw text (`script`, `style`): `&`, `<`, `>` escaped as they are.
    static func escapeRaw(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        for c in bytes {
            switch c {
            case 0x26: out.append(contentsOf: Array("&amp;".utf8))
            case 0x3C: out.append(contentsOf: Array("&lt;".utf8))
            case 0x3E: out.append(contentsOf: Array("&gt;".utf8))
            default: out.append(c)
            }
        }
        return out
    }
}

extension EPUBText {
    /// `EPUBText.progression` (docs/SPEC.md «EPUB» Progression): (letters of the linear spine items before `spine` +
    /// letters of that item before the position) ÷ total letters, 0…1; 0 for an empty book.
    public static func progression(letterCounts: [Int], spine: Int, lettersBefore: Int) -> Double {
        let total = letterCounts.reduce(0, +)
        guard total > 0, spine >= 0, spine < letterCounts.count else { return 0 }
        let before = letterCounts[0..<spine].reduce(0, +)
        return min(1, Double(before + min(max(0, lettersBefore), letterCounts[spine])) / Double(total))
    }
}
