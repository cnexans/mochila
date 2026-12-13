import Foundation
import CoreGraphics
import LibretaCore

/// A PDF page's text with one quad per UTF-16 unit (LibretaCore A3 `PositionedPageText`): `text` equals the indexed
/// page text (`page_text.text`), so search offsets and selection offsets are the same numbers. `quads[i]` is
/// `[x1,y1,x2,y2,x3,y3,x4,y4]` (lower-left, lower-right, upper-right, upper-left of the glyph box) in displayed page
/// space (points, origin top-left, y down) or nil for units the extractor inserted.
public struct PositionedText: Hashable, Sendable {
    public var text: String
    public var quads: [[Double]?]

    public init(text: String, quads: [[Double]?]) { self.text = text; self.quads = quads }

    /// True when no unit has geometry (a scanned page): selection draws rectangles instead (`pdf-rect`).
    public var isEmpty: Bool { !quads.contains { $0 != nil } }

    /// `{"text", "quads"}` (the CLI and conformance form).
    public var json: JSONValue {
        .object(["text": .string(text), "quads": .array(quads.map { q in q.map { .array($0.map(JSONValue.number)) } ?? .null })])
    }
}

/// Text selection and highlight geometry over positioned text (docs/SPEC.md «Tools» Resaltar texto, D32). Every rule
/// is plain arithmetic on the quads, so the Kotlin core gives the same ranges (pinned by `conformance/reader/`).
public enum TextSelection {
    /// Longest highlight, in Unicode scalars (D32).
    public static let maxScalars = HighlightAnchor.maxText

    /// STUB replaced: the positioned text of a page (1-based) of a stored PDF book. Opens the book each call; readers
    /// keep a `PDFBook`.
    public static func positionedText(library: Library, bookId: String, page: Int) throws -> PositionedText {
        let book = try PDFBook(library: library, bookId: bookId)
        guard page >= 1, page <= book.pageCount else {
            throw LibretaError(.invalid, "La página \(page) no existe (el libro tiene \(book.pageCount))")
        }
        return book.positionedText(page: page)
    }

    // MARK: Hit testing

    struct Box {
        var minX: Double, minY: Double, maxX: Double, maxY: Double
        init(_ q: [Double]) {
            minX = min(q[0], q[2], q[4], q[6]); maxX = max(q[0], q[2], q[4], q[6])
            minY = min(q[1], q[3], q[5], q[7]); maxY = max(q[1], q[3], q[5], q[7])
        }
        var area: Double { (maxX - minX) * (maxY - minY) }
        func contains(_ x: Double, _ y: Double) -> Bool { x >= minX && x <= maxX && y >= minY && y <= maxY }
        func distance(_ x: Double, _ y: Double) -> (Double, Double) {
            let dx = x < minX ? minX - x : (x > maxX ? x - maxX : 0)
            let dy = y < minY ? minY - y : (y > maxY ? y - maxY : 0)
            return (dy, dx)
        }
    }

    /// The unit under a point: among units whose box (axis-aligned bounds of the quad) contains it, the smallest box,
    /// then the lowest index. With `nearest`, when none contains it, the point is first given a text line (the units
    /// between two line breaks, as one box) and then the nearest unit of that line (smallest vertical distance, then
    /// horizontal, then lowest index). The line (Implementation decisions «Selection stays in its column»): the
    /// nearest line on the point's row (its vertical extent holds the point; smallest horizontal distance, then
    /// lowest index), unless lines of another column (whose horizontal extent does not overlap that line's) lie
    /// straight above or below the point within 1.5 line heights — then the nearest of those (smallest vertical
    /// distance, then lowest index); with no line on the row, the line at the smallest straight-line distance (then
    /// lowest index). nil when the page has no geometry (or nothing contains the point and `nearest` is false).
    public static func index(in t: PositionedText, at p: (x: Double, y: Double), nearest: Bool = true) -> Int? {
        var best: Int?
        var bestArea = Double.infinity
        for (i, q) in t.quads.enumerated() {
            guard let q else { continue }
            let b = Box(q)
            if b.contains(p.x, p.y), b.area < bestArea { best = i; bestArea = b.area }
        }
        if best != nil || !nearest { return best }
        // Text lines as boxes (units with geometry between line breaks).
        struct Line { var box: Box; var first: Int; var last: Int }
        var lines: [Line] = []
        var current: Line?
        for (i, u) in t.text.utf16.enumerated() {
            if u == 10 { if let c = current { lines.append(c) }; current = nil; continue }
            guard i < t.quads.count, let q = t.quads[i] else { continue }
            let b = Box(q)
            if var c = current {
                c.box.minX = min(c.box.minX, b.minX); c.box.maxX = max(c.box.maxX, b.maxX)
                c.box.minY = min(c.box.minY, b.minY); c.box.maxY = max(c.box.maxY, b.maxY)
                c.last = i
                current = c
            } else {
                current = Line(box: b, first: i, last: i)
            }
        }
        if let c = current { lines.append(c) }
        guard !lines.isEmpty else { return nil }
        func height(_ b: Box) -> Double { b.maxY - b.minY }
        var chosen: Int?
        var row: (Int, Double)?
        for (k, l) in lines.enumerated() {
            let d = l.box.distance(p.x, p.y)
            if d.0 == 0, row == nil || d.1 < row!.1 { row = (k, d.1) }
        }
        if let (k, _) = row {
            let l = lines[k].box
            // Lines of another column straight above or below the point, close by.
            var blockers: [(Int, Double)] = []
            for (m, other) in lines.enumerated() where m != k {
                let o = other.box
                let d = o.distance(p.x, p.y)
                let overlaps = o.minX <= l.maxX && l.minX <= o.maxX
                if d.1 == 0 && !overlaps && d.0 <= 1.5 * max(height(l), height(o)) { blockers.append((m, d.0)) }
            }
            if blockers.isEmpty {
                chosen = k
            } else {
                var bestDy = Double.infinity
                for (m, dy) in blockers where dy < bestDy { chosen = m; bestDy = dy }
            }
        }
        if chosen == nil {
            var bestD = Double.infinity
            for (k, l) in lines.enumerated() {
                let d = l.box.distance(p.x, p.y)
                let e = d.0 * d.0 + d.1 * d.1
                if e < bestD { chosen = k; bestD = e }
            }
        }
        guard let k = chosen else { return nil }
        var bestD = (Double.infinity, Double.infinity)
        for i in lines[k].first...lines[k].last {
            guard let q = t.quads[i] else { continue }
            let d = Box(q).distance(p.x, p.y)
            if d.0 < bestD.0 || (d.0 == bestD.0 && d.1 < bestD.1) { best = i; bestD = d }
        }
        return best
    }

    // MARK: Words

    /// Unicode scalars of a text with the UTF-16 offset where each starts.
    static func scalars(_ s: String) -> [(Unicode.Scalar, Int)] {
        var out: [(Unicode.Scalar, Int)] = []
        var k = 0
        for u in s.unicodeScalars { out.append((u, k)); k += u.utf16.count }
        return out
    }

    /// A word character: letters, numbers and marks (general categories L*, N*, M*).
    public static func isWord(_ u: Unicode.Scalar) -> Bool {
        let p = u.properties
        if p.generalCategory.isMark { return true }
        switch p.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    /// The scalar containing UTF-16 unit `i` (the high surrogate's scalar for a low surrogate).
    static func scalar(at i: Int, in units: [UInt16]) -> Unicode.Scalar? {
        guard i >= 0, i < units.count else { return nil }
        let u = units[i]
        if UTF16.isTrailSurrogate(u), i > 0, UTF16.isLeadSurrogate(units[i - 1]) {
            return Unicode.Scalar((UInt32(units[i - 1]) - 0xD800) << 10 + (UInt32(u) - 0xDC00) + 0x10000)
        }
        if UTF16.isLeadSurrogate(u), i + 1 < units.count, UTF16.isTrailSurrogate(units[i + 1]) {
            return Unicode.Scalar((UInt32(u) - 0xD800) << 10 + (UInt32(units[i + 1]) - 0xDC00) + 0x10000)
        }
        return Unicode.Scalar(u)
    }

    /// `[lo, hi)` extended to whole words at both ends: lo moves back while the unit before it and lo itself are word
    /// characters; hi moves forward while the unit at hi and the one before it are; surrogate pairs are never split.
    static func extendToWords(_ lo: Int, _ hi: Int, units: [UInt16]) -> (Int, Int) {
        func word(_ i: Int) -> Bool { scalar(at: i, in: units).map(isWord) ?? false }
        var a = lo, b = hi
        if a < units.count, UTF16.isTrailSurrogate(units[a]), a > 0 { a -= 1 }
        while a > 0, word(a), word(a - 1) { a -= 1; if UTF16.isTrailSurrogate(units[a]), a > 0 { a -= 1 } }
        if b > 0, b < units.count, UTF16.isTrailSurrogate(units[b]) { b += 1 }
        while b < units.count, b > 0, word(b), word(b - 1) { b += 1; if b < units.count, UTF16.isTrailSurrogate(units[b]) { b += 1 } }
        return (a, b)
    }

    /// Whitespace and line breaks at both ends removed.
    static func trim(_ lo: Int, _ hi: Int, units: [UInt16]) -> (Int, Int) {
        var a = lo, b = hi
        func space(_ i: Int) -> Bool { scalar(at: i, in: units).map { $0.properties.isWhitespace } ?? false }
        while a < b, space(a) { a += 1 }
        while b > a, space(b - 1) { b -= 1 }
        return (a, b)
    }

    /// Cuts `[lo, hi)` to `maxScalars`, keeping the side where the drag started (`forward`: the start).
    static func clamp(_ lo: Int, _ hi: Int, units: [UInt16], forward: Bool) -> (Int, Int) {
        let text = String(decoding: units[lo..<hi], as: UTF16.self)
        let sc = scalars(text)
        guard sc.count > maxScalars else { return (lo, hi) }
        if forward { return (lo, lo + sc[maxScalars].1) }
        return (lo + sc[sc.count - maxScalars].1, hi)
    }

    /// `TextSelection.range(from:to:)` (D32): from the unit under `from` to the one under `to` (nearest units when
    /// outside the text), in text order (= reading order of the extraction), extended to whole words at both ends,
    /// whitespace trimmed, clamped to 4 000 scalars keeping the side where the drag started. UTF-16 offsets; nil when
    /// the page has no text geometry or the range is empty.
    public static func range(in text: PositionedText, from: (x: Double, y: Double), to: (x: Double, y: Double)) -> Range<Int>? {
        guard let i = index(in: text, at: from), let j = index(in: text, at: to) else { return nil }
        let units = Array(text.text.utf16)
        let lo = min(i, j), hi = max(i, j) + 1
        var (a, b) = extendToWords(lo, min(units.count, hi), units: units)
        (a, b) = trim(a, b, units: units)
        guard a < b else { return nil }
        (a, b) = clamp(a, b, units: units, forward: i <= j)
        return a..<b
    }

    /// The word under a point (long-press selection, D32): the unit whose box contains the point, extended to its
    /// word; nil on whitespace, punctuation or empty space.
    public static func word(in text: PositionedText, at point: (x: Double, y: Double)) -> Range<Int>? {
        guard let i = index(in: text, at: point, nearest: false) else { return nil }
        let units = Array(text.text.utf16)
        guard let s = scalar(at: i, in: units), isWord(s) else { return nil }
        let (a, b) = extendToWords(i, i + 1, units: units)
        return a < b ? a..<b : nil
    }

    // MARK: Geometry of ranges

    /// One quad per visual line of `range` (D32, «Data model» Text highlights): the glyphs with geometry are grouped
    /// into lines — a line break of the text starts a new line, and so does a glyph whose centre is more than 0.6 ×
    /// the line's first glyph height away from that glyph's centre across the baseline direction, or that starts more
    /// than that height behind the previous glyph along it — and each line's quad is the union of its glyph quads in
    /// the frame of its first glyph (baseline direction u = lower-left → lower-right, normal n = (−u.y, u.x)),
    /// corners lower-left, lower-right, upper-right, upper-left, rounded to 0.01.
    public static func lineQuads(in text: PositionedText, range: Range<Int>) -> [[Double]] {
        let units = Array(text.text.utf16)
        let lo = max(0, range.lowerBound), hi = min(range.upperBound, text.quads.count)
        guard lo < hi else { return [] }
        var groups: [[[Double]]] = []
        var current: [[Double]] = []
        var frame: (o: (Double, Double), u: (Double, Double), n: (Double, Double), h: Double, c: (Double, Double))?
        var lastStart = -Double.infinity
        func center(_ q: [Double]) -> (Double, Double) { ((q[0] + q[2] + q[4] + q[6]) / 4, (q[1] + q[3] + q[5] + q[7]) / 4) }
        func flush() { if !current.isEmpty { groups.append(current) }; current = []; frame = nil }
        for i in lo..<hi {
            if units[i] == 10 { flush(); continue }
            guard let q = text.quads[i] else { continue }
            if let f = frame {
                let c = center(q)
                let perp = (c.0 - f.c.0) * f.n.0 + (c.1 - f.c.1) * f.n.1
                let along = (q[0] - f.o.0) * f.u.0 + (q[1] - f.o.1) * f.u.1
                if abs(perp) > 0.6 * f.h || along < lastStart - f.h {
                    flush()
                } else {
                    current.append(q)
                    lastStart = along
                    continue
                }
            }
            var ux = q[2] - q[0], uy = q[3] - q[1]
            let len = (ux * ux + uy * uy).squareRoot()
            if len < 0.01 { ux = 1; uy = 0 } else { ux /= len; uy /= len }
            let hx = q[6] - q[0], hy = q[7] - q[1]
            let h = max(0.01, (hx * hx + hy * hy).squareRoot())
            frame = (o: (q[0], q[1]), u: (ux, uy), n: (-uy, ux), h: h, c: center(q))
            current = [q]
            lastStart = 0
        }
        flush()
        return groups.map(unionQuad)
    }

    /// The union of quads in the frame of the first one (see `lineQuads`).
    static func unionQuad(_ quads: [[Double]]) -> [Double] {
        let q0 = quads[0]
        var ux = q0[2] - q0[0], uy = q0[3] - q0[1]
        let len = (ux * ux + uy * uy).squareRoot()
        if len < 0.01 { ux = 1; uy = 0 } else { ux /= len; uy /= len }
        let nx = -uy, ny = ux
        let ox = q0[0], oy = q0[1]
        var minU = Double.infinity, maxU = -Double.infinity, minN = Double.infinity, maxN = -Double.infinity
        for q in quads {
            for k in 0..<4 {
                let dx = q[2 * k] - ox, dy = q[2 * k + 1] - oy
                let a = dx * ux + dy * uy, b = dx * nx + dy * ny
                minU = min(minU, a); maxU = max(maxU, a); minN = min(minN, b); maxN = max(maxN, b)
            }
        }
        // The lower edge is the side of the first glyph's lower-left corner (n = 0 there) or beyond.
        let upperSign = ((q0[6] - ox) * nx + (q0[7] - oy) * ny) <= 0
        let lower = upperSign ? maxN : minN, upper = upperSign ? minN : maxN
        func p(_ a: Double, _ b: Double) -> [Double] { [round2(ox + a * ux + b * nx), round2(oy + a * uy + b * ny)] }
        return p(minU, lower) + p(maxU, lower) + p(maxU, upper) + p(minU, upper)
    }

    /// The text of a range (UTF-16 offsets, clamped).
    public static func substring(_ s: String, _ r: Range<Int>) -> String {
        let u = Array(s.utf16)
        let lo = max(0, min(r.lowerBound, u.count)), hi = max(lo, min(r.upperBound, u.count))
        return String(decoding: u[lo..<hi], as: UTF16.self)
    }
}
