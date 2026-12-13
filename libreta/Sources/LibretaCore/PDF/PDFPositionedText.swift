import Foundation
import CoreGraphics

// A3 of «Core additions for Lecturas» (docs/SPEC.md): positioned text. The same scan as `pageTexts` (so the text is
// the same string) also places every glyph; `PDFExtractionSession.positioned(_:)` returns the text with one quad per
// UTF-16 unit. Libreta's own import never asks for geometry (`PageCollector.geometry` stays nil and costs nothing).

/// A page's text with the geometry of every UTF-16 unit (A3). `text` equals `PDFExtractionSession.text(i)`;
/// `quads.count == text.utf16.count`; `quads[k]` is `[x1,y1,x2,y2,x3,y3,x4,y4]`: the glyph box's lower-left,
/// lower-right, upper-right and upper-left corners (in glyph space) mapped to displayed page space (points, crop-box
/// origin, `/Rotate` applied, origin top-left, y down), rounded to 0.01; nil for units the extractor inserted (word
/// gaps, line breaks).
public struct PositionedPageText: Hashable, Sendable {
    public var text: String
    public var quads: [[Double]?]

    public init(text: String, quads: [[Double]?]) {
        self.text = text
        self.quads = quads
    }

    public static let empty = PositionedPageText(text: "", quads: [])

    /// `{"text", "quads": [[8 numbers] | null …]}` (conformance form).
    public var json: JSONValue {
        .object(["text": .string(text),
                 "quads": .array(quads.map { q in q.map { .array($0.map { .number($0) }) } ?? .null })])
    }
}

extension PDFTextExtractor {
    /// Positioned text of one page with a one-off session (A3). For many pages keep a session.
    public static func positionedText(document: CGPDFDocument, pageIndex: Int,
                                      limits: ExtractionLimits = .libreta) -> PositionedPageText {
        session(document: document, limits: limits).positioned(pageIndex)
    }

    /// `v` rounded to 0.01 half away from zero, `-0` → 0 (A3 (f)); nil when not finite.
    static func quadNumber(_ v: Double) -> Double? {
        guard v.isFinite else { return nil }
        let r = (v * 100).rounded(.toNearestOrAwayFromZero) / 100
        return r == 0 ? 0 : r
    }

    /// The transform from a page's user space to displayed page space: crop-box origin, `/Rotate` (clockwise, a
    /// multiple of 90) applied, origin top-left, y down.
    static func displayTransform(_ page: CGPDFPage) -> AffineTransform {
        let box = page.getBoxRect(.cropBox)
        let x0 = Double(box.minX), y0 = Double(box.minY), w = Double(box.width), h = Double(box.height)
        switch ((Int(page.rotationAngle) % 360) + 360) % 360 {
        case 90: return AffineTransform(a: 0, b: 1, c: 1, d: 0, tx: -y0, ty: -x0)
        case 180: return AffineTransform(a: -1, b: 0, c: 0, d: 1, tx: x0 + w, ty: -y0)
        case 270: return AffineTransform(a: 0, b: -1, c: -1, d: 0, tx: y0 + h, ty: x0 + w)
        default: return AffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -x0, ty: y0 + h)
        }
    }

    /// `clean` over a line with its quads (A3 (e)): every kept unit keeps its quad, a collapsed whitespace run keeps
    /// the quad of its first unit, dropped units vanish with theirs, a spelled-out ligature (U+FB00–U+FB06) splits its
    /// quad into equal parts along the baseline. The text is exactly `clean(s)`.
    static func cleanPositioned(_ s: String, _ quads: [[Double]?]) -> (String, [[Double]?]) {
        var out = String.UnicodeScalarView()
        var outQuads: [[Double]?] = []
        var pendingSpace = false
        var inRun = false
        var runQuad: [Double]?
        var k = 0
        for u in s.unicodeScalars {
            let n = u.utf16.count
            let q = k < quads.count ? quads[k] : nil
            k += n
            if isSpace(u.value) {
                if !inRun { inRun = true; runQuad = q }
                pendingSpace = !out.isEmpty
                continue
            }
            if isDropped(u.value) { continue }
            inRun = false
            if pendingSpace { out.append(" "); outQuads.append(runQuad); pendingSpace = false }
            if let lig = ligatures[u.value] {
                let parts = Array(lig.unicodeScalars)
                for (j, p) in parts.enumerated() {
                    out.append(p)
                    outQuads.append(q.map { splitQuad($0, part: j, of: parts.count) })
                }
            } else {
                out.append(u)
                for _ in 0..<n { outQuads.append(q) }
            }
        }
        return (String(out), outQuads)
    }

    /// Part `j` of `n` of a quad cut into equal slices along its baseline (lower-left → lower-right), rounded again.
    static func splitQuad(_ q: [Double], part j: Int, of n: Int) -> [Double] {
        guard n > 1, q.count == 8 else { return q }
        func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        let t0 = Double(j) / Double(n), t1 = Double(j + 1) / Double(n)
        let raw = [lerp(q[0], q[2], t0), lerp(q[1], q[3], t0),   // lower-left
                   lerp(q[0], q[2], t1), lerp(q[1], q[3], t1),   // lower-right
                   lerp(q[6], q[4], t1), lerp(q[7], q[5], t1),   // upper-right
                   lerp(q[6], q[4], t0), lerp(q[7], q[5], t0)]   // upper-left
        return raw.map { quadNumber($0) ?? 0 }
    }

    /// The geometry state of one page scan (A3 (a)): CTM with its `q`/`Q` stack, text and line matrices, leading,
    /// rise, the signed `Tf` size and the current font's metrics, and the quads collected so far.
    final class PageGeometry {
        let display: AffineTransform
        var ctm = AffineTransform.identity
        var tm = AffineTransform.identity
        var tlm = AffineTransform.identity
        var leading = 0.0
        var rise = 0.0
        var fontSize = 0.0
        var metrics = GlyphMetrics.unknown
        var stack: [(AffineTransform, Double, Double)] = []
        /// Quads of `PageCollector.current`, one per UTF-16 unit.
        var current: [[Double]?] = []
        /// Quads of `PageCollector.lines`.
        var lines: [[[Double]?]] = []
        static let maxStack = 1024

        init(display: AffineTransform) { self.display = display }

        func save() {
            if stack.count < Self.maxStack { stack.append((ctm, leading, rise)) }
        }

        func restore() {
            guard let s = stack.popLast() else { return }
            (ctm, leading, rise) = s
        }

        func beginText() { tm = .identity; tlm = .identity }

        func moveLine(_ tx: Double, _ ty: Double) {
            tlm = AffineTransform.translation(tx, ty).concatenating(tlm)
            tm = tlm
        }

        func setMatrix(_ m: AffineTransform) { tlm = m; tm = m }

        func nextLine() { moveLine(0, -leading) }

        /// A `TJ` number: the pen moves back by n/1000 em (horizontally scaled; downward fonts move vertically).
        func adjust(_ n: Double, horizontalScale: Double) {
            if metrics.vertical {
                tm = AffineTransform.translation(0, -n / 1000 * fontSize).concatenating(tm)
            } else {
                tm = AffineTransform.translation(-n / 1000 * fontSize * horizontalScale, 0).concatenating(tm)
            }
        }

        /// Places the glyph of one code (A3 (a)–(d)) and moves the pen. Returns one quad per UTF-16 unit of `text`.
        func glyph(code: UInt32, length: Int, text: String, charSpacing: Double, wordSpacing: Double,
                   horizontalScale: Double) -> [[Double]?] {
            let m = metrics
            let w0 = m.width(code)
            var quads: [[Double]?] = []
            let scalars = Array(text.unicodeScalars)
            if !scalars.isEmpty {
                let trm = AffineTransform(a: fontSize * horizontalScale, b: 0, c: 0, d: fontSize, tx: 0, ty: rise)
                    .concatenating(tm).concatenating(ctm).concatenating(display)
                let n = Double(scalars.count)
                for (k, s) in scalars.enumerated() {
                    let t0 = Double(k) / n, t1 = Double(k + 1) / n
                    let corners: [(Double, Double)]
                    if m.vertical {
                        // x ∈ [−w0/2000, w0/2000], y ∈ [v − 1, v], scalars from the top down.
                        let half = w0 / 2000
                        let top = m.verticalOrigin - t0, bottom = m.verticalOrigin - t1
                        corners = [(-half, bottom), (half, bottom), (half, top), (-half, top)]
                    } else {
                        let x0 = w0 / 1000 * t0, x1 = w0 / 1000 * t1
                        corners = [(x0, m.descent), (x1, m.descent), (x1, m.ascent), (x0, m.ascent)]
                    }
                    var q: [Double] = []
                    var ok = true
                    for (x, y) in corners {
                        let p = trm.apply(Point(x, y))
                        guard let px = PDFTextExtractor.quadNumber(p.x), let py = PDFTextExtractor.quadNumber(p.y) else { ok = false; break }
                        q.append(px); q.append(py)
                    }
                    let quad: [Double]? = ok ? q : nil
                    for _ in 0..<s.utf16.count { quads.append(quad) }
                }
            }
            let spacing = charSpacing + (length == 1 && code == 32 ? wordSpacing : 0)
            if m.vertical {
                let ty = m.verticalAdvance(code) / 1000 * fontSize + spacing
                tm = AffineTransform.translation(0, ty).concatenating(tm)
            } else {
                let tx = (w0 / 1000 * fontSize + spacing) * horizontalScale
                tm = AffineTransform.translation(tx, 0).concatenating(tm)
            }
            return quads
        }

        /// The page's text with its quads: lines joined by «\n» (null quads), cut like the text.
        func result(text: String) -> PositionedPageText {
            var quads: [[Double]?] = []
            for (i, l) in lines.enumerated() {
                if i > 0 { quads.append(nil) }
                quads.append(contentsOf: l)
            }
            let n = text.utf16.count
            if quads.count > n { quads.removeLast(quads.count - n) }
            while quads.count < n { quads.append(nil) }
            return PositionedPageText(text: text, quads: quads)
        }
    }

    /// Advance widths and box heights of one font for positioned text (A3 (b), (c)). Independent of `GlyphWidths`
    /// (which only decides word gaps for the text and whose rules do not change).
    struct GlyphMetrics {
        /// Codes → w0 (thousandths of text space, Type 3 already through `/FontMatrix`).
        var widths: [UInt32: Double] = [:]
        /// Width of codes not in `widths` (nil: `fallback`).
        var missingWidth: Double?
        var fallback = 500.0
        /// Standard 14 font without `/Widths`: widths by glyph name.
        var core14: Core14Font?
        /// Glyph names for the core 14 lookup: the base encoding and the `/Differences` names.
        var encoding: PDFTextExtractor.SimpleEncoding = .standard
        var builtinEncoding = false
        var differenceNames: [UInt8: String] = [:]
        var ascent = 0.8
        var descent = -0.2
        var vertical = false
        var verticalOrigin = 0.88
        var defaultVerticalAdvance = -1000.0
        var verticalAdvances: [UInt32: Double] = [:]
        /// Bytes per code of a composite font without a usable ToUnicode CMap.
        var compositeCodeBytes = 2

        static let unknown = GlyphMetrics()
        static let maxEntries = 65_536

        func width(_ code: UInt32) -> Double {
            if let w = widths[code] { return w }
            if let core14, code <= 255, let name = glyphName(UInt8(code)), let w = core14.widths[name] { return Double(w) }
            return missingWidth ?? fallback
        }

        func verticalAdvance(_ code: UInt32) -> Double { verticalAdvances[code] ?? defaultVerticalAdvance }

        /// The glyph name of a byte code for the core 14 tables: the `/Differences` name, else the built-in encoding
        /// (Symbol, ZapfDingbats without `/Encoding`), else the base encoding's character named by
        /// `Core14Font.name(forText:)`.
        func glyphName(_ b: UInt8) -> String? {
            if let n = differenceNames[b] { return n }
            if builtinEncoding { return core14?.builtin[b] }
            let text: String
            switch encoding {
            case .standard:
                if b >= 0x80 { return PDFTextExtractor.standardHigh[b] }
                if b == 0x27 { return "quoteright" }
                if b == 0x60 { return "quoteleft" }
                text = String(Character(Unicode.Scalar(b)))
            default:
                text = encoding.text(b)
            }
            return core14?.name(forText: text)
        }

        static func number(_ array: CGPDFArrayRef, _ i: Int) -> Double? {
            var v: CGPDFReal = 0
            return CGPDFArrayGetNumber(array, i, &v) && v.isFinite ? Double(v) : nil
        }

        static func name(_ dict: CGPDFDictionaryRef, _ key: String) -> String? {
            var n: UnsafePointer<CChar>?
            return CGPDFDictionaryGetName(dict, key, &n) ? n.map { String(cString: $0) } : nil
        }

        /// `A`/`D` from a font descriptor when both exist, A > D and |A|, |D| ≤ 2 (in em); else 0.8 / −0.2.
        mutating func readBox(_ descriptor: CGPDFDictionaryRef?) {
            guard let descriptor else { return }
            var a: CGPDFReal = 0, d: CGPDFReal = 0
            guard CGPDFDictionaryGetNumber(descriptor, "Ascent", &a), CGPDFDictionaryGetNumber(descriptor, "Descent", &d),
                  a.isFinite, d.isFinite else { return }
            let A = Double(a) / 1000, D = Double(d) / 1000
            if A > D, abs(A) <= 2, abs(D) <= 2 { ascent = A; descent = D }
        }

        /// Reads the metrics of a font dictionary. Never fails: what cannot be read keeps the fallbacks.
        init(font: CGPDFDictionaryRef) {
            let subtype = Self.name(font, "Subtype")
            var descriptor: CGPDFDictionaryRef?
            if subtype == "Type0" {
                var descendants: CGPDFArrayRef?
                var cid: CGPDFDictionaryRef?
                if let enc = Self.name(font, "Encoding") {
                    vertical = enc.hasSuffix("-V")
                } else {
                    var cmap: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(font, "Encoding", &cmap), let cmap, let d = CGPDFStreamGetDictionary(cmap) {
                        var wmode: CGPDFInteger = 0
                        vertical = CGPDFDictionaryGetInteger(d, "WMode", &wmode) && wmode == 1
                    }
                }
                guard CGPDFDictionaryGetArray(font, "DescendantFonts", &descendants), let descendants,
                      CGPDFArrayGetDictionary(descendants, 0, &cid), let cid else {
                    missingWidth = 1000
                    return
                }
                var dw: CGPDFReal = 0
                missingWidth = CGPDFDictionaryGetNumber(cid, "DW", &dw) && dw.isFinite ? Double(dw) : 1000
                var w: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(cid, "W", &w), let w { readCIDWidths(w) }
                if vertical {
                    var dw2: CGPDFArrayRef?
                    if CGPDFDictionaryGetArray(cid, "DW2", &dw2), let dw2, let v = Self.number(dw2, 0), let w1 = Self.number(dw2, 1) {
                        verticalOrigin = v / 1000
                        defaultVerticalAdvance = w1
                    }
                    var w2: CGPDFArrayRef?
                    if CGPDFDictionaryGetArray(cid, "W2", &w2), let w2 { readVerticalWidths(w2) }
                }
                if CGPDFDictionaryGetDictionary(cid, "FontDescriptor", &descriptor) { readBox(descriptor) }
                return
            }
            var firstChar: CGPDFInteger = 0
            var widthsArray: CGPDFArrayRef?
            let hasWidths = CGPDFDictionaryGetInteger(font, "FirstChar", &firstChar)
                && CGPDFDictionaryGetArray(font, "Widths", &widthsArray) && widthsArray != nil
            if CGPDFDictionaryGetDictionary(font, "FontDescriptor", &descriptor), let descriptor {
                var mw: CGPDFReal = 0
                if CGPDFDictionaryGetNumber(descriptor, "MissingWidth", &mw), mw.isFinite { missingWidth = Double(mw) }
            }
            var scale = 1.0
            if subtype == "Type3" {
                // Glyph space → text space through /FontMatrix; widths in thousandths after it.
                var fm: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(font, "FontMatrix", &fm), let fm, CGPDFArrayGetCount(fm) == 6,
                   let a = Self.number(fm, 0), let d = Self.number(fm, 3) {
                    scale = a * 1000
                    var bbox: CGPDFArrayRef?
                    if CGPDFDictionaryGetArray(font, "FontBBox", &bbox), let bbox, CGPDFArrayGetCount(bbox) == 4,
                       let lly = Self.number(bbox, 1), let ury = Self.number(bbox, 3) {
                        let A = ury * d, D = lly * d
                        if A > D, abs(A) <= 2, abs(D) <= 2 { ascent = A; descent = D }
                    }
                }
                missingWidth = missingWidth.map { $0 * scale }
            } else {
                readBox(descriptor)
            }
            if hasWidths, let widthsArray, (0...255).contains(firstChar) {
                for k in 0..<min(CGPDFArrayGetCount(widthsArray), 256) {
                    let code = Int(firstChar) + k
                    guard (0...255).contains(code), let v = Self.number(widthsArray, k) else { continue }
                    let w = v * scale
                    if w.isFinite { widths[UInt32(code)] = w }
                }
            } else if !hasWidths, subtype != "Type3", let base = Self.name(font, "BaseFont"), let c = Core14Font.named(base) {
                core14 = c
                readEncodingNames(font, subtype: subtype, builtinDefault: c.builtin.isEmpty == false)
            }
        }

        init() {}

        /// The encoding used to name glyphs of a core 14 font: `/Encoding` name or dictionary (`/BaseEncoding`,
        /// `/Differences` glyph names, ≤ 1024 items); without one, the built-in encoding (Symbol, ZapfDingbats) or
        /// the subtype's default (`SimpleEncoding(defaultFor:)`).
        mutating func readEncodingNames(_ font: CGPDFDictionaryRef, subtype: String?, builtinDefault: Bool) {
            encoding = PDFTextExtractor.SimpleEncoding(defaultFor: subtype)
            builtinEncoding = builtinDefault
            var dict: CGPDFDictionaryRef?
            if let n = Self.name(font, "Encoding") {
                encoding = PDFTextExtractor.SimpleEncoding(name: n)
                builtinEncoding = false
            } else if CGPDFDictionaryGetDictionary(font, "Encoding", &dict), let dict {
                if let n = Self.name(dict, "BaseEncoding") {
                    encoding = PDFTextExtractor.SimpleEncoding(name: n)
                    builtinEncoding = false
                }
                var array: CGPDFArrayRef?
                guard CGPDFDictionaryGetArray(dict, "Differences", &array), let array else { return }
                var code = -1
                for i in 0..<min(CGPDFArrayGetCount(array), 1024) {
                    var n: CGPDFInteger = 0
                    var glyph: UnsafePointer<CChar>?
                    if CGPDFArrayGetInteger(array, i, &n) {
                        code = Int(n)
                    } else if CGPDFArrayGetName(array, i, &glyph), let glyph {
                        if (0...255).contains(code) { differenceNames[UInt8(code)] = String(cString: glyph) }
                        if code >= 0 { code += 1 }
                    }
                }
            }
        }

        /// `/W` of a CID font: `c [w …]` and `c₁ c₂ w`, at most `maxEntries` codes and as many array items.
        mutating func readCIDWidths(_ w: CGPDFArrayRef) {
            let count = min(CGPDFArrayGetCount(w), Self.maxEntries)
            var i = 0
            while i < count {
                var first: CGPDFInteger = 0
                guard CGPDFArrayGetInteger(w, i, &first), first >= 0, first <= Int(UInt32.max) else { return }
                var list: CGPDFArrayRef?
                if i + 1 < count, CGPDFArrayGetArray(w, i + 1, &list), let list {
                    for k in 0..<CGPDFArrayGetCount(list) {
                        guard widths.count < Self.maxEntries, first + k <= Int(UInt32.max) else { return }
                        if let v = Self.number(list, k) { widths[UInt32(first + k)] = v }
                    }
                    i += 2
                    continue
                }
                var last: CGPDFInteger = 0
                guard i + 2 < count, CGPDFArrayGetInteger(w, i + 1, &last), last >= first, last <= Int(UInt32.max),
                      let v = Self.number(w, i + 2), last - first < Self.maxEntries - widths.count else { return }
                for c in first...last { widths[UInt32(c)] = v }
                i += 3
            }
        }

        /// `/W2` of a vertical CID font: `c [w1y v1x v1y …]` and `c₁ c₂ w1y v1x v1y`; only w1y (the advance) is kept.
        mutating func readVerticalWidths(_ w: CGPDFArrayRef) {
            let count = min(CGPDFArrayGetCount(w), Self.maxEntries)
            var i = 0
            while i < count {
                var first: CGPDFInteger = 0
                guard CGPDFArrayGetInteger(w, i, &first), first >= 0, first <= Int(UInt32.max) else { return }
                var list: CGPDFArrayRef?
                if i + 1 < count, CGPDFArrayGetArray(w, i + 1, &list), let list {
                    let n = CGPDFArrayGetCount(list) / 3
                    for k in 0..<n {
                        guard verticalAdvances.count < Self.maxEntries, first + k <= Int(UInt32.max) else { return }
                        if let v = Self.number(list, 3 * k) { verticalAdvances[UInt32(first + k)] = v }
                    }
                    i += 2
                    continue
                }
                var last: CGPDFInteger = 0
                guard i + 4 < count, CGPDFArrayGetInteger(w, i + 1, &last), last >= first, last <= Int(UInt32.max),
                      let v = Self.number(w, i + 2), last - first < Self.maxEntries - verticalAdvances.count else { return }
                for c in first...last { verticalAdvances[UInt32(c)] = v }
                i += 5
            }
        }
    }

    /// One of the 14 standard fonts: widths by glyph name and, for Symbol and ZapfDingbats, the built-in encoding.
    final class Core14Font {
        let name: String
        let widths: [String: Int]
        let builtin: [UInt8: String]
        /// Text → glyph name: among the names of `glyphNames` that give the text, the first (code-unit order) that
        /// this font has.
        private let byText: [String: String]

        init(name: String, packedWidths: String, packedCodes: String) {
            self.name = name
            var w: [String: Int] = [:]
            for row in packedWidths.split(separator: ";") {
                guard let eq = row.firstIndex(of: "="), let v = Int(row[row.index(after: eq)...]) else { continue }
                w[String(row[..<eq])] = v
            }
            widths = w
            var b: [UInt8: String] = [:]
            for row in packedCodes.split(separator: ";") {
                guard let eq = row.firstIndex(of: "="), let c = UInt8(row[..<eq]) else { continue }
                b[c] = String(row[row.index(after: eq)...])
            }
            builtin = b
            var t: [String: String] = [:]
            for (glyph, text) in PDFTextExtractor.glyphNames.sorted(by: { Array($0.key.utf16).lexicographicallyPrecedes(Array($1.key.utf16)) })
            where w[glyph] != nil && t[text] == nil {
                t[text] = glyph
            }
            byText = t
        }

        func name(forText text: String) -> String? { byText[text] }

        static let all: [String: Core14Font] = {
            var d: [String: Core14Font] = [:]
            for (n, w, c) in Core14MetricsData.fonts { d[n] = Core14Font(name: n, packedWidths: w, packedCodes: c) }
            return d
        }()

        /// The core 14 font a `/BaseFont` names (a subset prefix «ABCDEF+» removed), nil for any other font.
        static func named(_ baseFont: String) -> Core14Font? {
            var n = Substring(baseFont)
            if n.count > 7, n[n.index(n.startIndex, offsetBy: 6)] == "+",
               n.prefix(6).allSatisfy({ $0.isASCII && $0.isUppercase }) {
                n = n.dropFirst(7)
            }
            return all[String(n)]
        }
    }
}

extension PDFTextExtractor.FontDecoder {
    /// The codes of a shown string with each code's text (A3), segmented as `decode` reads them: codes of the
    /// ToUnicode CMap's width when the font has one; else one byte for simple fonts; a composite font without a usable
    /// CMap gives `compositeBytes`-byte codes with no text. The texts joined equal `decode(bytes)`.
    func codes(_ bytes: [UInt8], compositeBytes: Int) -> [(code: UInt32, length: Int, text: String)] {
        var out: [(UInt32, Int, String)] = []
        if undecodable {
            let n = max(1, compositeBytes)
            var i = 0
            while i + n <= bytes.count {
                out.append((bytes[i..<i + n].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }, n, ""))
                i += n
            }
            return out
        }
        if !hasMap {
            let plain = differences.isEmpty && base == .winAnsi
            for b in bytes {
                out.append((UInt32(b), 1, plain ? PDFTextExtractor.cp1252([b]) : (differences[b] ?? base.text(b))))
            }
            return out
        }
        var i = 0
        while i + codeBytes <= bytes.count {
            let c = bytes[i..<i + codeBytes].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            out.append((c, codeBytes, map[c] ?? ""))
            i += codeBytes
        }
        return out
    }
}
