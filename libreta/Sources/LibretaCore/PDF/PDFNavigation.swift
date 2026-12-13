import Foundation
import CoreGraphics

// A4, A5 and A6 of «Core additions for Lecturas» (docs/SPEC.md): the outline, the links of a page and the page labels
// of a PDF, read from the document's own dictionaries (not PDFKit, not PdfRenderer) so every platform gets the same
// entries. Libreta's own app and CLI do not call them. Everything is bounded and never throws: what cannot be read is
// left out.

/// A destination inside the document: a page (0-based) and, when the destination says it, the point to show at the
/// top-left (displayed page space: points, origin top-left, y down, `/Rotate` applied; rounded to 0.01).
public struct PDFDestination: Hashable, Sendable {
    public var pageIndex: Int
    /// `[x, y]`, nil when the destination gives no coordinate (`/Fit`, `/XYZ null null …`).
    public var point: [Double]?

    public init(pageIndex: Int, point: [Double]?) {
        self.pageIndex = pageIndex
        self.point = point
    }
}

/// One outline entry (A4).
public struct PDFOutlineEntry: Hashable, Sendable {
    public var title: String
    /// nil when the entry has no destination that resolves to a page of this document.
    public var pageIndex: Int?
    public var point: [Double]?
    /// 1 = top level.
    public var level: Int
    public var children: [PDFOutlineEntry]

    public init(title: String, pageIndex: Int?, point: [Double]?, level: Int, children: [PDFOutlineEntry]) {
        self.title = title; self.pageIndex = pageIndex; self.point = point; self.level = level; self.children = children
    }

    /// `{"title", "page": index|null, "point": [x,y]|null, "level", "children": […]}` (conformance form).
    public var json: JSONValue {
        .object(["title": .string(title), "page": pageIndex.map { .int($0) } ?? .null,
                 "point": point.map { .array($0.map { .number($0) }) } ?? .null, "level": .int(level),
                 "children": .array(children.map(\.json))])
    }
}

/// Resolves destinations: explicit arrays, named destinations (`/Names /Dests` name tree, catalog `/Dests`), `/D` of
/// GoTo actions. Bounded: name trees ≤ 16 levels and 100 000 names, a cycle of names stops after 4 hops.
final class PDFDestinationResolver {
    let document: CGPDFDocument
    static let maxNames = 100_000
    static let maxTreeDepth = 16

    init(document: CGPDFDocument) { self.document = document }

    /// Page dictionary → 0-based index.
    lazy var pageIndexes: [OpaquePointer: Int] = {
        var d: [OpaquePointer: Int] = [:]
        for i in 0..<document.numberOfPages {
            if let dict = document.page(at: i + 1)?.dictionary, d[dict.rawValue] == nil { d[dict.rawValue] = i }
        }
        return d
    }()

    /// The name tree `/Names /Dests`: key bytes → value object.
    lazy var nameTree: [Data: CGPDFObjectRef] = {
        var out: [Data: CGPDFObjectRef] = [:]
        guard let catalog = document.catalog else { return out }
        var names: CGPDFDictionaryRef?
        var dests: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "Names", &names), let names,
              CGPDFDictionaryGetDictionary(names, "Dests", &dests), let dests else { return out }
        var visited = Set<OpaquePointer>()
        func walk(_ node: CGPDFDictionaryRef, depth: Int) {
            guard depth <= Self.maxTreeDepth, out.count < Self.maxNames, visited.insert(node.rawValue).inserted else { return }
            var pairs: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "Names", &pairs), let pairs {
                let n = CGPDFArrayGetCount(pairs)
                var i = 0
                while i + 1 < n, out.count < Self.maxNames {
                    var key: CGPDFStringRef?
                    var value: CGPDFObjectRef?
                    if CGPDFArrayGetString(pairs, i, &key), let key, CGPDFArrayGetObject(pairs, i + 1, &value), let value {
                        let k = PDFNavigationUtil.bytes(key)
                        if out[k] == nil { out[k] = value }
                    }
                    i += 2
                }
            }
            var kids: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "Kids", &kids), let kids {
                for i in 0..<CGPDFArrayGetCount(kids) {
                    var kid: CGPDFDictionaryRef?
                    if CGPDFArrayGetDictionary(kids, i, &kid), let kid { walk(kid, depth: depth + 1) }
                }
            }
        }
        walk(dests, depth: 1)
        return out
    }()

    /// The catalog's `/Dests` dictionary (PDF 1.1 named destinations).
    lazy var destsDictionary: CGPDFDictionaryRef? = {
        guard let catalog = document.catalog else { return nil }
        var d: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(catalog, "Dests", &d) ? d : nil
    }()

    /// Resolves a destination object (array, dictionary with `/D`, name or string).
    func resolve(_ object: CGPDFObjectRef, hops: Int = 0) -> PDFDestination? {
        guard hops <= 4 else { return nil }
        var array: CGPDFArrayRef?
        if CGPDFObjectGetValue(object, .array, &array), let array { return explicit(array) }
        var dict: CGPDFDictionaryRef?
        if CGPDFObjectGetValue(object, .dictionary, &dict), let dict {
            var d: CGPDFObjectRef?
            return CGPDFDictionaryGetObject(dict, "D", &d) && d != nil ? resolve(d!, hops: hops + 1) : nil
        }
        var name: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(object, .name, &name), let name {
            let key = String(cString: name)
            if let target = named(dictKey: key) ?? nameTree[Data(key.utf8)] { return resolve(target, hops: hops + 1) }
            return nil
        }
        var str: CGPDFStringRef?
        if CGPDFObjectGetValue(object, .string, &str), let str {
            let key = PDFNavigationUtil.bytes(str)
            if let target = nameTree[key] ?? named(dictKey: String(decoding: key, as: UTF8.self)) { return resolve(target, hops: hops + 1) }
        }
        return nil
    }

    func named(dictKey: String) -> CGPDFObjectRef? {
        guard let d = destsDictionary else { return nil }
        var o: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(d, dictKey, &o) ? o : nil
    }

    /// `[page /XYZ left top zoom]`, `[page /FitH top]`, `[page /FitBH top]`, `[page /FitR left bottom right top]`,
    /// `[page /FitV left]`, `[page /FitBV left]`, `[page /Fit]`, `[page /FitB]`. The page is a page dictionary, or an
    /// integer taken as a 0-based index. The point is `(left ?? crop-box left, top ?? crop-box top)` mapped to
    /// displayed page space, present when the destination gives left or top.
    func explicit(_ array: CGPDFArrayRef) -> PDFDestination? {
        guard CGPDFArrayGetCount(array) >= 1 else { return nil }
        var index: Int?
        var pageDict: CGPDFDictionaryRef?
        var n: CGPDFInteger = 0
        if CGPDFArrayGetDictionary(array, 0, &pageDict), let pageDict {
            index = pageIndexes[pageDict.rawValue]
        } else if CGPDFArrayGetInteger(array, 0, &n), n >= 0, n < document.numberOfPages {
            index = Int(n)
        }
        guard let index, let page = document.page(at: index + 1) else { return nil }
        var kind: UnsafePointer<CChar>?
        let type = CGPDFArrayGetName(array, 1, &kind) ? kind.map { String(cString: $0) } ?? "" : ""
        func num(_ i: Int) -> Double? {
            var v: CGPDFReal = 0
            return CGPDFArrayGetNumber(array, i, &v) && v.isFinite ? Double(v) : nil
        }
        var left: Double?, top: Double?
        switch type {
        case "XYZ": left = num(2); top = num(3)
        case "FitH", "FitBH": top = num(2)
        case "FitV", "FitBV": left = num(2)
        case "FitR": left = num(2); top = num(5)
        default: break
        }
        var point: [Double]?
        if left != nil || top != nil {
            let box = page.getBoxRect(.cropBox)
            let p = PDFTextExtractor.displayTransform(page).apply(Point(left ?? Double(box.minX), top ?? Double(box.maxY)))
            if let x = PDFTextExtractor.quadNumber(p.x), let y = PDFTextExtractor.quadNumber(p.y) { point = [x, y] }
        }
        return PDFDestination(pageIndex: index, point: point)
    }

    /// The destination of an outline item or a link: `/Dest`, else `/A` with `/S /GoTo` and its `/D`.
    func destination(of dict: CGPDFDictionaryRef) -> PDFDestination? {
        var dest: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(dict, "Dest", &dest), let dest { return resolve(dest) }
        var action: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(dict, "A", &action), let action, PDFNavigationUtil.name(action, "S") == "GoTo" {
            var d: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(action, "D", &d), let d { return resolve(d) }
        }
        return nil
    }
}

enum PDFNavigationUtil {
    static func bytes(_ s: CGPDFStringRef) -> Data {
        guard let p = CGPDFStringGetBytePtr(s) else { return Data() }
        return Data(bytes: p, count: CGPDFStringGetLength(s))
    }

    static func name(_ dict: CGPDFDictionaryRef, _ key: String) -> String? {
        var n: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(dict, key, &n) ? n.map { String(cString: $0) } : nil
    }

    /// A text string cleaned like page text (`PDFTextExtractor.clean`) and cut to `max` Unicode scalars.
    static func text(_ dict: CGPDFDictionaryRef, _ key: String, max: Int) -> String? {
        var str: CGPDFStringRef?
        guard CGPDFDictionaryGetString(dict, key, &str), let str, let raw = CGPDFStringCopyTextString(str) as String? else { return nil }
        let cleaned = PDFTextExtractor.clean(raw)
        let scalars = cleaned.unicodeScalars
        guard scalars.count > max else { return cleaned }
        var cut = String.UnicodeScalarView()
        cut.append(contentsOf: scalars.prefix(max))
        return String(cut)
    }
}

/// The document outline (A4).
public enum PDFOutline {
    public static let maxEntries = 10_000
    public static let maxDepth = 16
    public static let maxTitleScalars = 500

    /// The outline from the catalog's `/Outlines` (`/First`, `/Next`, `/Title`, `/Dest` or a GoTo `/A`): at most
    /// `maxEntries` entries in document order, `maxDepth` levels (deeper items are dropped), a node seen before ends
    /// its chain (cycles and shared nodes cut). Titles cleaned like page text, ≤ 500 scalars.
    public static func read(document: CGPDFDocument) -> [PDFOutlineEntry] {
        guard let catalog = document.catalog else { return [] }
        var root: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "Outlines", &root), let root else { return [] }
        let resolver = PDFDestinationResolver(document: document)
        var visited = Set<OpaquePointer>([root.rawValue])
        var count = 0
        func children(of parent: CGPDFDictionaryRef, level: Int) -> [PDFOutlineEntry] {
            guard level <= maxDepth else { return [] }
            var out: [PDFOutlineEntry] = []
            var item: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(parent, "First", &item) else { return [] }
            while let node = item, count < maxEntries, visited.insert(node.rawValue).inserted {
                count += 1
                let dest = resolver.destination(of: node)
                var entry = PDFOutlineEntry(title: PDFNavigationUtil.text(node, "Title", max: maxTitleScalars) ?? "",
                                            pageIndex: dest?.pageIndex, point: dest?.point, level: level, children: [])
                entry.children = children(of: node, level: level + 1)
                out.append(entry)
                var next: CGPDFDictionaryRef?
                item = CGPDFDictionaryGetDictionary(node, "Next", &next) ? next : nil
            }
            return out
        }
        return children(of: root, level: 1)
    }

    /// Top-level entries (`books.toc_count`).
    public static func topLevelCount(document: CGPDFDocument) -> Int { read(document: document).count }
}

/// A link annotation of a page (A5).
public struct PDFLink: Hashable, Sendable {
    public enum Target: Hashable, Sendable {
        case page(PDFDestination)
        case uri(String)
        case unsupported
    }

    /// `[x, y, w, h]` in displayed page space (the bounding box of `/Rect`'s corners), rounded to 0.01.
    public var rect: [Double]
    public var target: Target

    public init(rect: [Double], target: Target) {
        self.rect = rect
        self.target = target
    }

    /// `{"rect", "target": {"page", "point"} | {"uri"} | {"unsupported": true}}`.
    public var json: JSONValue {
        let t: JSONValue
        switch target {
        case .page(let d): t = .object(["page": .int(d.pageIndex), "point": d.point.map { .array($0.map { .number($0) }) } ?? .null])
        case .uri(let u): t = .object(["uri": .string(u)])
        case .unsupported: t = .object(["unsupported": .bool(true)])
        }
        return .object(["rect": .array(rect.map { .number($0) }), "target": t])
    }
}

public enum PDFLinks {
    public static let maxLinksPerPage = 1_000
    public static let maxURILength = 2_048

    /// The `/Link` annotations of page `pageIndex` (0-based) in `/Annots` order (at most 1 000): `/Dest` or `/A`
    /// GoTo → `.page`; `/A` URI → `.uri` (≤ 2 048 characters, else unsupported); `/A` Named `NextPage`, `PrevPage`,
    /// `FirstPage`, `LastPage` → `.page` (when inside the document); anything else, or a destination that does not
    /// resolve → `.unsupported`. Annotations without a usable `/Rect` are skipped.
    public static func read(document: CGPDFDocument, pageIndex: Int) -> [PDFLink] {
        read(document: document, pageIndex: pageIndex, resolver: PDFDestinationResolver(document: document))
    }

    static func read(document: CGPDFDocument, pageIndex: Int, resolver: PDFDestinationResolver) -> [PDFLink] {
        guard pageIndex >= 0, pageIndex < document.numberOfPages, let page = document.page(at: pageIndex + 1),
              let dict = page.dictionary else { return [] }
        var annots: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dict, "Annots", &annots), let annots else { return [] }
        let display = PDFTextExtractor.displayTransform(page)
        var out: [PDFLink] = []
        for i in 0..<CGPDFArrayGetCount(annots) where out.count < maxLinksPerPage {
            var a: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annots, i, &a), let a, PDFNavigationUtil.name(a, "Subtype") == "Link" else { continue }
            var r: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(a, "Rect", &r), let r, CGPDFArrayGetCount(r) == 4 else { continue }
            var v = [Double]()
            for k in 0..<4 {
                var x: CGPDFReal = 0
                if CGPDFArrayGetNumber(r, k, &x), x.isFinite { v.append(Double(x)) }
            }
            guard v.count == 4 else { continue }
            let corners = [Point(v[0], v[1]), Point(v[2], v[1]), Point(v[2], v[3]), Point(v[0], v[3])].map(display.apply)
            let xs = corners.map(\.x), ys = corners.map(\.y)
            guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max(),
                  let rx = PDFTextExtractor.quadNumber(x0), let ry = PDFTextExtractor.quadNumber(y0),
                  let rw = PDFTextExtractor.quadNumber(x1 - x0), let rh = PDFTextExtractor.quadNumber(y1 - y0) else { continue }
            out.append(PDFLink(rect: [rx, ry, rw, rh], target: target(a, pageIndex: pageIndex, count: document.numberOfPages, resolver: resolver)))
        }
        return out
    }

    static func target(_ a: CGPDFDictionaryRef, pageIndex: Int, count: Int, resolver: PDFDestinationResolver) -> PDFLink.Target {
        var dest: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(a, "Dest", &dest), let dest {
            return resolver.resolve(dest).map { .page($0) } ?? .unsupported
        }
        var action: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(a, "A", &action), let action else { return .unsupported }
        switch PDFNavigationUtil.name(action, "S") {
        case "GoTo":
            var d: CGPDFObjectRef?
            guard CGPDFDictionaryGetObject(action, "D", &d), let d else { return .unsupported }
            return resolver.resolve(d).map { .page($0) } ?? .unsupported
        case "URI":
            var s: CGPDFStringRef?
            guard CGPDFDictionaryGetString(action, "URI", &s), let s else { return .unsupported }
            let uri = String(decoding: PDFNavigationUtil.bytes(s), as: UTF8.self)
            return uri.isEmpty || uri.count > maxURILength ? .unsupported : .uri(uri)
        case "Named":
            let target: Int?
            switch PDFNavigationUtil.name(action, "N") {
            case "NextPage": target = pageIndex + 1
            case "PrevPage": target = pageIndex - 1
            case "FirstPage": target = 0
            case "LastPage": target = count - 1
            default: target = nil
            }
            guard let t = target, t >= 0, t < count else { return .unsupported }
            return .page(PDFDestination(pageIndex: t, point: nil))
        default:
            return .unsupported
        }
    }
}

/// One range of `/PageLabels` (A6).
public struct PDFPageLabelRange: Hashable, Sendable {
    public enum Style: String, Hashable, Sendable {
        /// Decimal, upper / lower roman, upper / lower letters, prefix only.
        case decimal = "D", upperRoman = "R", lowerRoman = "r", upperLetters = "A", lowerLetters = "a", none
    }

    /// First page (0-based) of the range.
    public var startIndex: Int
    public var style: Style
    public var prefix: String
    /// The number of the range's first page (`/St`, ≥ 1).
    public var first: Int

    public init(startIndex: Int, style: Style, prefix: String, first: Int) {
        self.startIndex = startIndex; self.style = style; self.prefix = prefix; self.first = first
    }

    /// `{"startIndex", "style", "prefix", "first"}` (Lecturas stores an array of these, canonical).
    public var json: JSONValue {
        .object(["startIndex": .int(startIndex), "style": .string(style.rawValue), "prefix": .string(prefix), "first": .int(first)])
    }

    public init?(json: JSONValue) {
        guard let o = json.objectValue, let s = o["startIndex"]?.intValue, s >= 0, let st = o["style"]?.stringValue,
              let style = Style(rawValue: st), let f = o["first"]?.intValue, f >= 1 else { return nil }
        self.init(startIndex: s, style: style, prefix: o["prefix"]?.stringValue ?? "", first: f)
    }
}

public enum PDFPageLabels {
    public static let maxRanges = 10_000
    public static let maxDepth = 16
    public static let maxPrefixScalars = 32
    /// Largest `/St` read (larger values are taken as 1).
    public static let maxStart = 1_000_000

    /// The ranges of the catalog's `/PageLabels` number tree (`/Nums [index dict …]`, `/Kids`), sorted by start index
    /// (a repeated start index keeps the first range read): at most 10 000 ranges, 16 levels, a node seen before is
    /// skipped. `/S` D R r A a (anything else or absent: prefix only), `/P` cleaned like page text (≤ 32 scalars),
    /// `/St` 1…1 000 000 (default 1). Empty when the document has none.
    public static func read(document: CGPDFDocument) -> [PDFPageLabelRange] {
        guard let catalog = document.catalog else { return [] }
        var root: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "PageLabels", &root), let root else { return [] }
        var out: [PDFPageLabelRange] = []
        var seenStarts = Set<Int>()
        var visited = Set<OpaquePointer>()
        func walk(_ node: CGPDFDictionaryRef, depth: Int) {
            guard depth <= maxDepth, out.count < maxRanges, visited.insert(node.rawValue).inserted else { return }
            var nums: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "Nums", &nums), let nums {
                let n = CGPDFArrayGetCount(nums)
                var i = 0
                while i + 1 < n, out.count < maxRanges {
                    var start: CGPDFInteger = 0
                    var dict: CGPDFDictionaryRef?
                    if CGPDFArrayGetInteger(nums, i, &start), start >= 0, start <= Int(Int32.max),
                       CGPDFArrayGetDictionary(nums, i + 1, &dict), let dict, seenStarts.insert(Int(start)).inserted {
                        let style = PDFNavigationUtil.name(dict, "S").flatMap { PDFPageLabelRange.Style(rawValue: $0) } ?? .none
                        var st: CGPDFInteger = 1
                        let first = CGPDFDictionaryGetInteger(dict, "St", &st) && st >= 1 && st <= maxStart ? Int(st) : 1
                        let prefix = PDFNavigationUtil.text(dict, "P", max: maxPrefixScalars) ?? ""
                        out.append(PDFPageLabelRange(startIndex: Int(start), style: style == .none ? .none : style, prefix: prefix, first: first))
                    }
                    i += 2
                }
            }
            var kids: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "Kids", &kids), let kids {
                for i in 0..<CGPDFArrayGetCount(kids) {
                    var kid: CGPDFDictionaryRef?
                    if CGPDFArrayGetDictionary(kids, i, &kid), let kid { walk(kid, depth: depth + 1) }
                }
            }
        }
        walk(root, depth: 1)
        return out.enumerated().sorted { ($0.element.startIndex, $0.offset) < ($1.element.startIndex, $1.offset) }.map(\.element)
    }

    /// The label of page `pageIndex` (0-based): the range with the largest start ≤ the index; number = first +
    /// (index − start) in its style: decimal; roman up to 4 999 (beyond: decimal); letters A…Z, AA…ZZ, AAA… (the
    /// letter repeated ⌈n ÷ 26⌉ times; beyond 32 repetitions: decimal); none: the prefix alone. nil when no range
    /// covers the page (or for a negative index).
    public static func label(_ ranges: [PDFPageLabelRange], pageIndex: Int) -> String? {
        guard pageIndex >= 0, let r = ranges.last(where: { $0.startIndex <= pageIndex }) else { return nil }
        let n = r.first + (pageIndex - r.startIndex)
        switch r.style {
        case .decimal: return r.prefix + String(n)
        case .upperRoman: return r.prefix + roman(n)
        case .lowerRoman: return r.prefix + roman(n).lowercased()
        case .upperLetters: return r.prefix + letters(n)
        case .lowerLetters: return r.prefix + letters(n).lowercased()
        case .none: return r.prefix
        }
    }

    public static func roman(_ n: Int) -> String {
        guard n >= 1, n <= 4_999 else { return String(n) }
        let table: [(Int, String)] = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
                                      (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var v = n
        var out = ""
        for (value, s) in table { while v >= value { out += s; v -= value } }
        return out
    }

    public static func letters(_ n: Int) -> String {
        guard n >= 1 else { return String(n) }
        let times = (n - 1) / 26 + 1
        guard times <= 32 else { return String(n) }
        let letter = Character(Unicode.Scalar(UInt8(65 + (n - 1) % 26)))
        return String(repeating: letter, count: times)
    }
}
