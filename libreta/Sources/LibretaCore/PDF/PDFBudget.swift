import Foundation
import CoreGraphics

// PDF hardening (docs/SPEC.md "PDF · Hardening"), adapted from Lienzo's `PDFBudget` (same author, MIT): streams are
// judged by their worst-case decoded size before CoreGraphics decodes them, CMaps are capped, and pages that draw too
// many operators are not rendered. The Kotlin core ports the same limits (it decodes streams itself and also caps
// every filter's output).

/// Decoding budget of the PDF code (text extraction, thumbnails, rendering), identical in the Kotlin port (`PdfBudget`).
///
/// A PDF stream's decoded size is only known after decoding it, and CoreGraphics decodes a whole stream at once
/// (`CGPDFStreamCopyData`, the content-stream scanner, drawing). So streams are judged by their **worst case**: the
/// declared `/Length` times the largest expansion of each filter in `/Filter` (`expansion(filters:)`). A stream whose
/// worst case does not fit, whose `/Length` is missing or whose filters are not known here, is not decoded.
///
/// - A font's `ToUnicode` CMap is used only when its worst case is ≤ `maxToUnicodeBytes`; only the first
///   `maxCMapTextBytes` of it are parsed, and once `maxCMapTotalBytes` of CMap text have been parsed for a document, later
///   fonts are read as if they had no `ToUnicode` (a simple font as windows-1252, a composite font not at all).
/// - A CMap creates at most `maxCMapEntries` code → text entries, and a document `maxCMapTotalEntries`.
/// - A page's text is read only when the worst case of its content streams together is ≤ `maxContentBytes`
///   (`PDFTextExtractor`); a page is rendered (cover thumbnail, export, the apps) only when, in addition, everything
///   drawing it decodes fits (`ResourceWalk`) and it draws at most `maxRenderOperators` operators (Form XObjects
///   counted each time they are drawn): `canRender`.
/// - The Kotlin core, which decodes streams itself, also stops every filter at a cap and reads text from at most the
///   first 16 MiB of a page's decoded content.
public enum PDFBudget {
    /// Worst-case decoded size of a `ToUnicode` stream that is decoded (32 MiB).
    public static let maxToUnicodeBytes = 32 << 20
    /// Bytes of one CMap that are parsed (its first 2 MiB).
    public static let maxCMapTextBytes = 2 << 20
    /// CMap bytes parsed per document (8 MiB).
    public static let maxCMapTotalBytes = 8 << 20
    /// Worst-case decoded size of a page's content streams together (256 MiB; for a render, with those of its Form
    /// XObjects, tiling patterns and Type 3 glyphs).
    public static let maxContentBytes = 256 << 20
    /// Worst-case decoded size of the fonts a render decodes: CMaps and embedded font programs (512 MiB).
    public static let maxFontBytes = 512 << 20
    /// Declared pixels of the images a render decodes, soft masks included (64 M).
    public static let maxImagePixels = 64 << 20
    /// Nesting of resource dictionaries (Form XObject inside Form XObject…) a render may have.
    public static let maxResourceDepth = 8
    /// Fonts, XObjects, patterns and glyph procedures looked at, at most, before a render is given up.
    public static let maxResourceVisits = 4096
    /// Code → text entries one `ToUnicode` CMap may create: a `bfrange` line of 27 bytes maps up to 65 536 codes, so 2 MiB of
    /// CMap text could otherwise create billions of entries. Parsing stops at the first `bfchar` / `bfrange` entry that would
    /// go past it (the entries before it are kept), and the page is then not rendered (a hostile CMap: some renderers expand
    /// it whole).
    public static let maxCMapEntries = 65_536
    /// CMap entries created per document (4 × `maxCMapEntries`); once they are used up, later fonts read as if they had
    /// no `ToUnicode` (as past `maxCMapTotalBytes`).
    public static let maxCMapTotalEntries = 262_144
    /// Operators of `renderOperators` a page may draw to be rendered, counting a Form XObject's operators (and its own
    /// forms') each time it is drawn. Rendering time grows with what is drawn, not with the bytes: 24 KB of Flate hold
    /// half a million full-page strokes (minutes of CPU); 50 000 operators take at most a few seconds.
    public static let maxRenderOperators = 50_000
    /// Operators counted against `maxRenderOperators`: path construction (`m l c v y h re`), painting (`S s f F f* B B* b
    /// b* n`), clipping (`W W*`), text showing (`Tj TJ ' "`), shadings (`sh`) and XObjects (`Do`).
    public static let renderOperators = ["m", "l", "c", "v", "y", "h", "re", "S", "s", "f", "F", "f*", "B", "B*", "b", "b*",
                                         "n", "W", "W*", "Tj", "TJ", "'", "\"", "sh", "Do"]

    /// Largest output/input ratio of a filter: `FlateDecode` 1032 (deflate's maximum), `LZWDecode` 4096, `RunLengthDecode`
    /// 64, `ASCII85Decode` 4 (`z`), `ASCIIHexDecode` and `Crypt` 1 (abbreviations too). Nil for any other filter (image
    /// codecs: not expected in text streams).
    public static func expansion(filter: String) -> Int? {
        switch filter {
        case "FlateDecode", "Fl": return 1032
        case "LZWDecode", "LZW": return 4096
        case "RunLengthDecode", "RL": return 64
        case "ASCII85Decode", "A85": return 4
        case "ASCIIHexDecode", "AHx", "Crypt": return 1
        default: return nil
        }
    }

    /// Worst-case decoded size of a stream: `length` times the expansion of every filter (saturating); nil when the
    /// length is missing or negative or a filter is unknown.
    public static func worstCase(length: Int?, filters: [String]) -> Int? {
        guard let length, length >= 0 else { return nil }
        var size = length
        for f in filters {
            guard let ratio = expansion(filter: f) else { return nil }
            let (m, overflow) = size.multipliedReportingOverflow(by: ratio)
            size = overflow ? Int.max : m
        }
        return size
    }

    /// `worstCase` of a CoreGraphics stream (`/Length` an integer, `/Filter` a name or an array of names).
    static func worstCase(_ stream: CGPDFStreamRef) -> Int? {
        guard let dict = CGPDFStreamGetDictionary(stream) else { return nil }
        var length: CGPDFInteger = 0
        guard CGPDFDictionaryGetInteger(dict, "Length", &length) else { return nil }
        var filters: [String] = []
        var name: UnsafePointer<CChar>?
        var array: CGPDFArrayRef?
        if CGPDFDictionaryGetName(dict, "Filter", &name), let name {
            filters = [String(cString: name)]
        } else if CGPDFDictionaryGetArray(dict, "Filter", &array), let array {
            for i in 0..<CGPDFArrayGetCount(array) {
                var n: UnsafePointer<CChar>?
                guard CGPDFArrayGetName(array, i, &n), let n else { return nil }
                filters.append(String(cString: n))
            }
        } else {
            var object: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(dict, "Filter", &object), let object, CGPDFObjectGetType(object) != .null { return nil }
        }
        return worstCase(length: Int(length), filters: filters)
    }

    /// Whether a page may be read for text (`text`: its content streams fit `maxContentBytes`) and rendered (`render`:
    /// `ResourceWalk` of everything CoreGraphics decodes to draw it fits).
    static func pageFits(_ page: CGPDFPage) -> (text: Bool, render: Bool) {
        guard let dict = page.dictionary else { return (true, true) }
        var walk = ResourceWalk()
        walk.contents(of: dict)
        let text = walk.ok && walk.content <= maxContentBytes
        guard text else { return (false, false) }
        if let resources = inheritedResources(dict) { walk.resources(resources, depth: 0) }
        return (true, walk.fits)
    }

    /// Worst-case decoded size of a page's content streams together when its text may be read (`pageFits(_:).text`),
    /// else nil. The text extractor reads Form XObjects within what is left of `maxContentBytes`.
    static func textContentBytes(_ page: CGPDFPage) -> Int? {
        guard let dict = page.dictionary else { return 0 }
        var walk = ResourceWalk()
        walk.contents(of: dict)
        return walk.ok && walk.content <= maxContentBytes ? walk.content : nil
    }

    /// `/Resources` of a page, else of its nearest ancestor (`/Parent` chain, at most 64 levels).
    static func inheritedResources(_ page: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var node: CGPDFDictionaryRef? = page
        var depth = 0
        while let n = node, depth < 64 {
            var r: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(n, "Resources", &r), let r { return r }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(n, "Parent", &parent) ? parent : nil
            depth += 1
        }
        return nil
    }

    /// What drawing a page decodes, judged by worst cases (each stream counted once): content streams (the page's, Form
    /// XObjects', tiling patterns', Type 3 glyph procedures) ≤ `maxContentBytes`; fonts' `ToUnicode` / CMap `Encoding`
    /// streams (each ≤ `maxToUnicodeBytes`) and embedded font programs (`FontFile`, `FontFile2`, `FontFile3`, also of
    /// a Type 0 font's descendant) ≤ `maxFontBytes` together; images (and their soft masks) ≤ `maxImagePixels` declared
    /// pixels together (CoreGraphics decodes no more of an image than its size needs). Resource dictionaries nest at most
    /// `maxResourceDepth` levels and at most `maxResourceVisits` fonts / XObjects / patterns / glyph procedures are looked
    /// at. Shadings and graphics-state soft masks are not checked.
    struct ResourceWalk {
        var content = 0, fonts = 0, pixels = 0, visits = 0
        var ok = true
        var seen = Set<OpaquePointer>()

        var fits: Bool { ok && content <= maxContentBytes && fonts <= maxFontBytes && pixels <= maxImagePixels }

        static func add(_ total: inout Int, _ v: Int) {
            let (sum, overflow) = total.addingReportingOverflow(v)
            total = overflow ? Int.max : sum
        }

        /// True the first time `stream` is met.
        mutating func first(_ stream: CGPDFStreamRef) -> Bool { seen.insert(stream.rawValue).inserted }

        mutating func visit() -> Bool {
            visits += 1
            if visits > maxResourceVisits { ok = false }
            return ok
        }

        /// Adds a stream's worst case to `total` (once); an unknown worst case fails the walk.
        mutating func count(_ stream: CGPDFStreamRef, into total: WritableKeyPath<ResourceWalk, Int>) {
            guard first(stream) else { return }
            guard let w = worstCase(stream) else { ok = false; return }
            Self.add(&self[keyPath: total], w)
        }

        mutating func contents(of page: CGPDFDictionaryRef) {
            var stream: CGPDFStreamRef?
            var array: CGPDFArrayRef?
            if CGPDFDictionaryGetStream(page, "Contents", &stream), let stream {
                count(stream, into: \.content)
            } else if CGPDFDictionaryGetArray(page, "Contents", &array), let array {
                for i in 0..<CGPDFArrayGetCount(array) {
                    var s: CGPDFStreamRef?
                    if CGPDFArrayGetStream(array, i, &s), let s { count(s, into: \.content) }
                }
            }
        }

        static func entries(_ dict: CGPDFDictionaryRef, _ key: String) -> [String] {
            var sub: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dict, key, &sub), let sub else { return [] }
            var keys: [String] = []
            CGPDFDictionaryApplyBlock(sub, { k, _, _ in keys.append(String(cString: k)); return true }, nil)
            return keys
        }

        mutating func resources(_ r: CGPDFDictionaryRef, depth: Int) {
            guard ok else { return }
            guard depth <= maxResourceDepth else { ok = false; return }
            var sub: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(r, "Font", &sub), let fontDict = sub {
                for key in Self.entries(r, "Font") {
                    guard visit() else { return }
                    var f: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(fontDict, key, &f), let f { font(f, depth: depth) }
                }
            }
            if CGPDFDictionaryGetDictionary(r, "XObject", &sub), let xobjects = sub {
                for key in Self.entries(r, "XObject") {
                    guard visit() else { return }
                    var x: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(xobjects, key, &x), let x { xobject(x, depth: depth) }
                }
            }
            if CGPDFDictionaryGetDictionary(r, "Pattern", &sub), let patterns = sub {
                for key in Self.entries(r, "Pattern") {
                    guard visit() else { return }
                    var x: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(patterns, key, &x), let x { form(x, depth: depth) }
                }
            }
        }

        /// A content stream with its own resources (Form XObject, tiling pattern).
        mutating func form(_ x: CGPDFStreamRef, depth: Int) {
            guard first(x) else { return }
            guard let w = worstCase(x) else { ok = false; return }
            Self.add(&content, w)
            var r: CGPDFDictionaryRef?
            if let d = CGPDFStreamGetDictionary(x), CGPDFDictionaryGetDictionary(d, "Resources", &r), let r {
                resources(r, depth: depth + 1)
            }
        }

        mutating func xobject(_ x: CGPDFStreamRef, depth: Int) {
            guard let d = CGPDFStreamGetDictionary(x) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(d, "Subtype", &subtype), let subtype else { return }
            switch String(cString: subtype) {
            case "Form": form(x, depth: depth)
            case "Image":
                image(x)
                var mask: CGPDFStreamRef?
                if CGPDFDictionaryGetStream(d, "SMask", &mask), let mask { image(mask) }
            default: break
            }
        }

        mutating func image(_ x: CGPDFStreamRef) {
            guard first(x), let d = CGPDFStreamGetDictionary(x) else { return }
            var w: CGPDFInteger = 0, h: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(d, "Width", &w), CGPDFDictionaryGetInteger(d, "Height", &h), w > 0, h > 0 else { return }
            let (px, overflow) = Int(w).multipliedReportingOverflow(by: Int(h))
            Self.add(&pixels, overflow ? Int.max : px)
        }

        mutating func font(_ f: CGPDFDictionaryRef, depth: Int) {
            var s: CGPDFStreamRef?
            for key in ["ToUnicode", "Encoding"] where CGPDFDictionaryGetStream(f, key, &s) {
                guard let s else { continue }
                if let w = worstCase(s), w <= maxToUnicodeBytes { count(s, into: \.fonts) } else { ok = false; return }
            }
            var descriptor: CGPDFDictionaryRef?
            if !CGPDFDictionaryGetDictionary(f, "FontDescriptor", &descriptor) {
                var descendants: CGPDFArrayRef?
                var cid: CGPDFDictionaryRef?
                if CGPDFDictionaryGetArray(f, "DescendantFonts", &descendants), let descendants,
                   CGPDFArrayGetDictionary(descendants, 0, &cid), let cid {
                    CGPDFDictionaryGetDictionary(cid, "FontDescriptor", &descriptor)
                }
            }
            if let descriptor {
                for key in ["FontFile", "FontFile2", "FontFile3"] where CGPDFDictionaryGetStream(descriptor, key, &s) {
                    if let s { count(s, into: \.fonts) }
                }
            }
            var procs: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(f, "CharProcs", &procs), let procs {
                for key in Self.entries(f, "CharProcs") {
                    guard visit() else { return }
                    if CGPDFDictionaryGetStream(procs, key, &s), let s { count(s, into: \.content) }
                }
                var r: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(f, "Resources", &r), let r { resources(r, depth: depth + 1) }
            }
        }
    }
}

/// Form XObject costs shared by the scans of one page (`PDFOperatorCount`): each form's own cost is counted once, and the
/// forms being scanned (a form drawing itself, directly or not, never ends).
final class PDFFormCosts {
    var known: [OpaquePointer: Int] = [:]
    var active: Set<OpaquePointer> = []
}

/// Running count of `PDFBudget.renderOperators` in one content stream (a page, or a Form XObject it draws). A `Do` of a
/// Form XObject adds 1 plus the form's own count (its operators and the forms it draws, `formCost`); a form nested deeper
/// than `PDFBudget.maxResourceDepth`, one that draws itself, or one that cannot be read counts as past the budget.
final class PDFOperatorCount {
    var total = 0
    let forms: PDFFormCosts
    let depth: Int

    init(forms: PDFFormCosts, depth: Int) { self.forms = forms; self.depth = depth }

    static let over = PDFBudget.maxRenderOperators + 1
    var isOver: Bool { total > PDFBudget.maxRenderOperators }

    func add(_ n: Int) {
        let (sum, overflow) = total.addingReportingOverflow(n)
        total = overflow ? Int.max : sum
    }

    /// `Do`: 1, plus the cost of a Form XObject (images and unknown names cost only the operator).
    func drawXObject(_ scanner: CGPDFScannerRef) {
        add(1)
        var name: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &name), let name else { return }
        let content = CGPDFScannerGetContentStream(scanner)
        guard let object = CGPDFContentStreamGetResource(content, "XObject", name) else { return }
        var stream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let dict = CGPDFStreamGetDictionary(stream) else { return }
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype, String(cString: subtype) == "Form" else { return }
        add(formCost(stream, parent: content))
    }

    /// Operators drawing a Form XObject takes (its content and the forms it draws), past the budget at most `over`.
    func formCost(_ stream: CGPDFStreamRef, parent: CGPDFContentStreamRef) -> Int {
        let key = stream.rawValue
        if let known = forms.known[key] { return known }
        guard depth < PDFBudget.maxResourceDepth, !forms.active.contains(key), let dict = CGPDFStreamGetDictionary(stream),
              let table = CGPDFOperatorTableCreate() else { return Self.over }
        forms.active.insert(key)
        defer { forms.active.remove(key); CGPDFOperatorTableRelease(table) }
        // A form without resources of its own uses its parent's (looked up through `parent`).
        var resources: CGPDFDictionaryRef?
        if !CGPDFDictionaryGetDictionary(dict, "Resources", &resources) { resources = dict }
        func me(_ info: UnsafeMutableRawPointer?) -> PDFOperatorCount? {
            info.map { Unmanaged<PDFOperatorCount>.fromOpaque($0).takeUnretainedValue() }
        }
        for op in PDFBudget.renderOperators where op != "Do" {
            CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                guard let c = me(info) else { return }
                c.add(1)
                if c.isOver { CGPDFScannerStop(scanner) }
            }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let c = me(info) else { return }
            c.drawXObject(scanner)
            if c.isOver { CGPDFScannerStop(scanner) }
        }
        let inner = PDFOperatorCount(forms: forms, depth: depth + 1)
        let content = CGPDFContentStreamCreateWithStream(stream, resources!, parent)
        defer { CGPDFContentStreamRelease(content) }
        let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(inner).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        CGPDFScannerScan(scanner)
        let cost = min(inner.total, Self.over)
        forms.known[key] = cost
        return cost
    }
}

extension PDFBudget {
    /// True when `page` may be drawn: what drawing it decodes fits (`pageFits`), its ToUnicode CMaps are not hostile,
    /// and it draws at most `maxRenderOperators` operators (Form XObjects counted each time they are drawn).
    /// Renderers (thumbnails, export, the apps) skip a page that does not fit instead of hanging on it.
    public static func canRender(_ page: CGPDFPage) -> Bool {
        guard pageFits(page).render else { return false }
        return PDFOperatorCount.countPage(page) <= maxRenderOperators
    }
}

extension PDFOperatorCount {
    /// Operators drawing `page` takes (saturating past `PDFBudget.maxRenderOperators`).
    static func countPage(_ page: CGPDFPage) -> Int {
        let count = PDFOperatorCount(forms: PDFFormCosts(), depth: 0)
        guard let table = CGPDFOperatorTableCreate() else { return over }
        defer { CGPDFOperatorTableRelease(table) }
        func me(_ info: UnsafeMutableRawPointer?) -> PDFOperatorCount? {
            info.map { Unmanaged<PDFOperatorCount>.fromOpaque($0).takeUnretainedValue() }
        }
        for op in PDFBudget.renderOperators where op != "Do" {
            CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                guard let c = me(info) else { return }
                c.add(1)
                if c.isOver { CGPDFScannerStop(scanner) }
            }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let c = me(info) else { return }
            c.drawXObject(scanner)
            if c.isOver { CGPDFScannerStop(scanner) }
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(count).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        CGPDFScannerScan(scanner)
        return min(count.total, over)
    }
}
