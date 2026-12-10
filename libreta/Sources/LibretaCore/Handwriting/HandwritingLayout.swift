import Foundation

/// The shared geometry of «Escritura a texto» (docs/SPEC.md "Escritura a texto"): grouping of strokes into lines and
/// words, reading order, baseline and x-height of a line, the font size, position and frame of the text that replaces
/// the ink (snapped to ruled lines), when the pen starts a new line or region, insertion into an existing text box,
/// and the scratch-out / vertical-bar gestures over typed text. Recognition itself is platform-specific (Vision on
/// Apple, ML Kit Digital Ink on Android); everything here is pure and deterministic and identical in the Kotlin core
/// (`dev.libreta.core.HandwritingLayout`), pinned by `conformance/handwriting/`.
///
/// Thresholds (docs/CORE_API.md "Handwriting"):
/// - lines: strokes whose vertical extents overlap by half of the shorter one, merged transitively; small strokes
///   (largest side < 0.45 × the median stroke's) are accents, dots and bars and join the nearest line body; so do
///   straight flat strokes (bars: height ≤ 0.25 × width, path ≤ 1.3 × the diagonal) lying within a letter stroke's
///   vertical extent (± 15 % of its height) and at most half its height away from it sideways (the bars of
///   T, L, E, F, H, a hyphen or an equals sign: review round 5, «TL» became «-», «11», «-»);
/// - words: gaps wider than 0.6 × the line's x-height;
/// - baseline / x-height: the densest horizontal band of the ink (0.5 pt bins over 5 bins, bins ≥ 35 % of the peak);
/// - font size: the step of `sizeSteps` whose x-height (`xHeightRatio` × size) is closest;
/// - new region: below baseline + 1.6 x-heights, above the ink by 2.5 x-heights, or 8 x-heights to the side;
/// - scratch-out: ≥ 4 swings over ≥ 60 % of the width, width ≥ 8 pt, path ≥ 3.5 × width, height ≤ 0.8 × width;
/// - vertical bar: height ≥ 8 pt, width ≤ 0.25 × height, path ≤ 1.3 × the diagonal.
public enum HandwritingLayout {
    /// One handwritten line: its strokes in reading order (left to right), grouped in words.
    public struct Line: Hashable, Sendable {
        public var strokeIds: [String]
        public var words: [[String]]
        /// Bounds of the points (no pen width).
        public var bounds: Rect
        /// y of the baseline (page points, y down).
        public var baseline: Double
        public var xHeight: Double

        public init(strokeIds: [String], words: [[String]], bounds: Rect, baseline: Double, xHeight: Double) {
            self.strokeIds = strokeIds; self.words = words; self.bounds = bounds
            self.baseline = baseline; self.xHeight = xHeight
        }
    }

    /// Where converted text goes: the left edge `x`, the first baseline and the font size.
    public struct Placement: Hashable, Sendable {
        public var x: Double
        public var baseline: Double
        public var size: Double

        public init(x: Double, baseline: Double, size: Double) {
            self.x = x; self.baseline = baseline; self.size = size
        }
    }

    /// A stroke's centerline points (nil for text, images, highlighter ink and unreadable blobs).
    public static func inkPoints(_ e: Element) -> [StrokePoint]? {
        guard case .stroke(let style, let blob) = e.content, style.tool != .highlighter,
              let pts = try? StrokeBlob.decode(blob).points, !pts.isEmpty else { return nil }
        return pts
    }

    /// Bounds of points (no pen width).
    public static func pointBounds(_ pts: [StrokePoint]) -> Rect {
        var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
        for p in pts { x0 = min(x0, p.x); y0 = min(y0, p.y); x1 = max(x1, p.x); y1 = max(y1, p.y) }
        guard x0 <= x1, y0 <= y1 else { return Rect(x: 0, y: 0, w: 0, h: 0) }
        return Rect(x: x0, y: y0, w: x1 - x0, h: y1 - y0)
    }

    // MARK: Line metrics

    /// At most this many resampled heights per `metrics` call (longer ink is resampled more coarsely).
    static let maxMetricSamples = 200_000
    /// At most this many histogram bins (taller ink uses wider bins).
    static let maxMetricBins = 100_000

    /// Baseline and x-height of handwriting from its points: the densest horizontal band of the ink (letters spend
    /// most of their length between the baseline and the x-height; ascenders, descenders, accents and dots are
    /// short excursions). The ink is resampled every 0.5 pt of arc length (so slow and fast writing weigh the same),
    /// binned in 0.5 pt rows smoothed over 5 rows; the band keeps the rows above 35 % of the peak. Ink at most 3 pt
    /// tall: baseline = its bottom, x-height = its height (at least 1).
    public static func metrics(_ pts: [StrokePoint]) -> (baseline: Double, xHeight: Double) {
        guard let first = pts.first else { return (0, 0) }
        var length = 0.0
        for i in 1..<max(1, pts.count) { length += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y) }
        let step = max(0.5, length / Double(maxMetricSamples))
        var ys: [Double] = [first.y]
        for i in 1..<max(1, pts.count) {
            let a = pts[i - 1], b = pts[i]
            let d = hypot(b.x - a.x, b.y - a.y)
            let n = Int((d / step).rounded(.up))
            if n > 0 { for k in 1...n { ys.append(a.y + (b.y - a.y) * Double(k) / Double(n)) } }
        }
        var lo = ys[0], hi = ys[0]
        for y in ys { lo = min(lo, y); hi = max(hi, y) }
        let bin = max(0.5, (hi - lo) / Double(maxMetricBins - 1))
        let n = Int(((hi - lo) / bin).rounded(.down)) + 1
        guard n > 6 else { return (hi, max(hi - lo, 1)) }
        var hist = [Double](repeating: 0, count: n)
        for y in ys { hist[min(n - 1, Int((y - lo) / bin))] += 1 }
        var smooth = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let a = max(0, i - 2), z = min(n - 1, i + 2)
            var s = 0.0
            for j in a...z { s += hist[j] }
            smooth[i] = s / Double(z - a + 1)
        }
        var peak = 0
        for i in 0..<n where smooth[i] > smooth[peak] { peak = i }
        let threshold = 0.35 * smooth[peak]
        var a = peak, z = peak
        while a > 0, smooth[a - 1] >= threshold { a -= 1 }
        while z < n - 1, smooth[z + 1] >= threshold { z += 1 }
        // The smoothing widens the band by about 2 rows on each side.
        let baseline = min(hi, lo + Double(z + 1) * bin - 2 * bin)
        let xHeight = max(1, Double(z + 1 - a) * bin - 4 * bin)
        return (baseline, xHeight)
    }

    // MARK: Grouping

    private struct Ink {
        var id: String
        var pts: [StrokePoint]
        var b: Rect
        /// A small mark or an attached bar: joins the nearest line body, not counted for metrics.
        var mark = false
    }

    /// Groups ink strokes (highlighter, text and images ignored) into lines, top to bottom (by baseline, then left
    /// edge); inside a line strokes go left to right (ties by id) and split into words at gaps wider than 0.6 × the
    /// x-height. Small strokes (accents, i dots, t bars: largest side under 0.45 × the median stroke's) and bars
    /// attached to a letter stroke (see the type's documentation) join the line body closest to them (horizontal
    /// distance weighted 4×), and do not count for the line's metrics.
    public static func lines(_ elements: [Element]) -> [Line] {
        var ink: [Ink] = elements.compactMap { e in inkPoints(e).map { Ink(id: e.id, pts: $0, b: pointBounds($0)) } }
        guard !ink.isEmpty else { return [] }
        let sizes = ink.map { max($0.b.w, $0.b.h) }.sorted()
        let median = sizes[sizes.count / 2]
        let isSmall: (Rect) -> Bool = { max($0.w, $0.h) < 0.45 * median }
        // Straight flat strokes (bars) attached to a letter stroke are marks too (`attachedBar`).
        let bar = ink.map { i -> Bool in
            guard !isSmall(i.b), i.b.h <= 0.25 * i.b.w else { return false }
            var length = 0.0
            for k in 1..<max(1, i.pts.count) {
                let dx = i.pts[k].x - i.pts[k - 1].x, dy = i.pts[k].y - i.pts[k - 1].y
                length += (dx * dx + dy * dy).squareRoot()
            }
            return length <= 1.3 * (i.b.w * i.b.w + i.b.h * i.b.h).squareRoot()
        }
        let stems = ink.indices.filter { !isSmall(ink[$0].b) && !bar[$0] }.map { ink[$0].b }
        for k in ink.indices {
            if isSmall(ink[k].b) { ink[k].mark = true; continue }
            guard bar[k] else { continue }
            let f = ink[k].b
            ink[k].mark = stems.contains { s in
                let tol = 0.15 * s.h
                let gap = max(0, s.minX - f.maxX, f.minX - s.maxX)
                return f.minY >= s.minY - tol && f.maxY <= s.maxY + tol && gap <= 0.5 * s.h
            }
        }
        let main = ink.filter { !$0.mark }
        let small = ink.filter(\.mark)
        let bodies = main.isEmpty ? ink : main

        // Lines: strokes whose vertical extents overlap by half of the shorter one, merged transitively; taken top
        // to bottom by their middle (ties by id, then input order).
        let order = bodies.indices.sorted { i, j in
            let a = bodies[i].b, b = bodies[j].b
            let ma = a.y + a.h / 2, mb = b.y + b.h / 2
            if ma != mb { return ma < mb }
            if bodies[i].id != bodies[j].id { return bodies[i].id < bodies[j].id }
            return i < j
        }
        var groups: [[Int]] = []
        var ranges: [(lo: Double, hi: Double)] = []
        for i in order {
            let b = bodies[i].b
            var joined: [Int] = []
            for (g, r) in ranges.enumerated() {
                let overlap = min(r.hi, b.maxY) - max(r.lo, b.minY)
                if overlap >= 0.5 * max(1, min(r.hi - r.lo, b.h)) { joined.append(g) }
            }
            if joined.isEmpty {
                groups.append([i]); ranges.append((b.minY, b.maxY))
            } else {
                let target = joined[0]
                groups[target].append(i)
                ranges[target] = (min(ranges[target].lo, b.minY), max(ranges[target].hi, b.maxY))
                for g in joined.dropFirst().reversed() {
                    groups[target] += groups[g]
                    ranges[target] = (min(ranges[target].lo, ranges[g].lo), max(ranges[target].hi, ranges[g].hi))
                    groups.remove(at: g); ranges.remove(at: g)
                }
            }
        }
        var members: [[Ink]] = groups.map { $0.map { bodies[$0] } }
        if !main.isEmpty {
            // Each small mark goes to the line body closest to it (bodies only, so the input order never matters).
            let bodyBounds = members.map { m in m.dropFirst().reduce(m[0].b) { $0.union($1.b) } }
            for s in small {
                var best = 0, bestDistance = Double.infinity
                for (k, b) in bodyBounds.enumerated() {
                    let dx = max(0, b.minX - s.b.maxX, s.b.minX - b.maxX)
                    let dy = max(0, b.minY - s.b.maxY, s.b.minY - b.maxY)
                    let d = dx * 4 + dy
                    if d < bestDistance { bestDistance = d; best = k }
                }
                members[best].append(s)
            }
        }
        var out: [Line] = []
        for m in members {
            let sorted = m.sorted { $0.b.minX != $1.b.minX ? $0.b.minX < $1.b.minX : $0.id < $1.id }
            let bodyPts = sorted.filter { !$0.mark || main.isEmpty }.flatMap(\.pts)
            let metrics = metrics(bodyPts.isEmpty ? sorted.flatMap(\.pts) : bodyPts)
            var words: [[String]] = []
            var reach = -Double.infinity
            for s in sorted {
                if words.isEmpty || s.b.minX - reach > 0.6 * metrics.xHeight {
                    words.append([s.id])
                } else {
                    words[words.count - 1].append(s.id)
                }
                reach = max(reach, s.b.maxX)
            }
            let bounds = sorted.dropFirst().reduce(sorted[0].b) { $0.union($1.b) }
            out.append(Line(strokeIds: sorted.map(\.id), words: words, bounds: bounds,
                            baseline: metrics.baseline, xHeight: metrics.xHeight))
        }
        return out.sorted {
            if $0.baseline != $1.baseline { return $0.baseline < $1.baseline }
            if $0.bounds.minX != $1.bounds.minX { return $0.bounds.minX < $1.bounds.minX }
            return ($0.strokeIds.first ?? "") < ($1.strokeIds.first ?? "")
        }
    }

    // MARK: Placement

    /// Font size steps of converted text.
    public static let sizeSteps: [Double] = [10, 12, 14, 17, 20, 24, 28, 34, 40, 48]
    /// x-height of the text font per point of size (the system font's is ≈ 0.53 em).
    public static let xHeightRatio = 0.53

    /// The size step whose x-height is closest to the handwriting's (the smaller step on a tie).
    public static func fontSize(xHeight: Double) -> Double {
        let target = xHeight / xHeightRatio
        var best = sizeSteps[0]
        for s in sizeSteps.dropFirst() where abs(s - target) < abs(best - target) { best = s }
        return best
    }

    /// Ruled papers: the rule closest to `baseline` when it is within one rule spacing of it; otherwise (and on any
    /// other template) `baseline` unchanged.
    public static func snappedBaseline(_ baseline: Double, paper: PaperSpec) -> Double {
        guard let spacing = PaperGeometry.ruleSpacing(paper.template) else { return baseline }
        var nearest: Double?
        for line in PaperGeometry.layout(for: paper).lines where line.role == .rule {
            if nearest == nil || abs(line.from.y - baseline) < abs(nearest! - baseline) { nearest = line.from.y }
        }
        guard let nearest, abs(nearest - baseline) <= spacing * PaperGeometry.pointsPerMillimeter else { return baseline }
        return nearest
    }

    /// Where converted text goes: the left edge of the ink, the first line's baseline (snapped to the rules on ruled
    /// paper) and the font size from the median line x-height. nil without lines.
    public static func placement(_ lines: [Line], paper: PaperSpec) -> Placement? {
        guard let first = lines.first else { return nil }
        var x = first.bounds.minX
        for l in lines { x = min(x, l.bounds.minX) }
        let xh = lines.map(\.xHeight).sorted()[lines.count / 2]
        return Placement(x: x, baseline: snappedBaseline(first.baseline, paper: paper), size: fontSize(xHeight: xh))
    }

    /// `placement(lines, paper:)`, or — when there are no lines (nothing but small marks) — the ink's bottom-left
    /// corner at 14 pt.
    public static func placement(_ lines: [Line], paper: PaperSpec, inkBounds: Rect) -> Placement {
        placement(lines, paper: paper) ?? Placement(x: inkBounds.minX, baseline: inkBounds.maxY, size: 14)
    }

    /// The text element that replaces handwriting: «Texto simple» (so a recognized `*`, `#`, `1.` or `$` shows as
    /// written), the placement's size, the paper's default ink, and a provisional frame at the placement (fix it
    /// with `textFrame` once the platform measured the text).
    public static func convertedText(_ text: String, placement: Placement, paper: PaperSpec) -> TextData {
        TextData(frame: Rect(x: placement.x, y: placement.baseline - placement.size, w: 120, h: placement.size * 1.4),
                 markdown: text, mode: .plain, size: placement.size,
                 color: PaperPalette.colors(for: paper.color).defaultInk.hexRGB + "FF")
    }

    /// The frame of converted text, from the platform's measurements of it: `textWidth` = the natural (unwrapped)
    /// width of the text, `firstBaselineOffset` = the distance from the box's top to its first baseline.
    /// - x: the placement's, kept on the page (0 … page width − 60);
    /// - width: the text width + 4 pt, at least the ink's width and 60 pt, at most what is left of the page (− 4 pt);
    /// - y: the first baseline on the placement's baseline, or with `keepInk` («Mantener tinta y añadir texto
    ///   debajo») 6 pt under the ink; kept on the page (0 … page height − 1.4 × size);
    /// - height: 1.4 × size (the platform then fits it to the laid-out text).
    public static func textFrame(_ placement: Placement, inkBounds: Rect, paper: PaperSpec, textWidth: Double,
                                 firstBaselineOffset: Double, keepInk: Bool) -> Rect {
        let x = min(max(0, placement.x), max(0, paper.width - 60))
        let w = min(max(textWidth + 4, inkBounds.w, 60), max(60, paper.width - x - 4))
        var y = keepInk ? inkBounds.maxY + 6 : placement.baseline - firstBaselineOffset
        y = min(max(0, y), max(0, paper.height - placement.size * 1.4))
        return Rect(x: x, y: y, w: w, h: placement.size * 1.4)
    }

    // MARK: Pen moves

    /// True when a stroke starting at `point` begins a new line or another region of the page, so the pending ink
    /// (bounds `pending`, last line `baseline` / `xHeight`) is recognized right away instead of after the pause:
    /// clearly below the line (past the descenders), far above it, or far to the side.
    public static func startsNewRegion(pending: Rect, baseline: Double, xHeight: Double, at point: Point) -> Bool {
        let xh = max(xHeight, 2)
        if point.y > baseline + 1.6 * xh { return true }
        if point.y < pending.minY - 2.5 * xh { return true }
        if point.x > pending.maxX + 8 * xh || point.x < pending.minX - 8 * xh { return true }
        return false
    }

    // MARK: Gestures over typed text

    public enum Gesture: Hashable, Sendable {
        /// Back-and-forth scribble: deletes the typed words under it.
        case scratchOut(Rect)
        /// A short vertical line: splits a word in two, or joins two words.
        case verticalBar(x: Double, minY: Double, maxY: Double)
    }

    /// Recognizes the gesture strokes of the mode (nil for ordinary writing). The apps only look for gestures when
    /// no handwriting is pending, so writing is never taken for one.
    public static func gesture(_ pts: [StrokePoint]) -> Gesture? {
        guard pts.count >= 4 else { return nil }
        let b = pointBounds(pts)
        var length = 0.0
        for i in 1..<pts.count { length += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y) }
        // Scratch-out: a zigzag wider than tall whose path is much longer than its box, with at least four passes
        // across most of the width (short cursive pieces such as «do» or «a» loop back and forth too, but over a
        // fraction of their width).
        let passes = reversalSpans(pts.map(\.x), hysteresis: 1.5).filter { $0 >= 0.6 * b.w }.count
        if passes >= 4, b.w >= 8, length >= 3.5 * b.w, b.h <= 0.8 * b.w {
            return .scratchOut(b)
        }
        // Vertical bar: tall, thin and straight.
        if b.h >= 8, b.w <= 0.25 * b.h, length <= 1.3 * hypot(b.w, b.h) {
            return .verticalBar(x: b.x + b.w / 2, minY: b.minY, maxY: b.maxY)
        }
        return nil
    }

    /// Extents of the back-and-forth swings of a sequence of values (one per run between reversals of direction,
    /// ignoring wiggles under `hysteresis`). A scribble has several swings as wide as itself; cursive writing has
    /// many small ones.
    public static func reversalSpans(_ values: [Double], hysteresis: Double) -> [Double] {
        guard let first = values.first else { return [] }
        var start = first, extreme = first
        var direction = 0
        var spans: [Double] = []
        for v in values.dropFirst() {
            switch direction {
            case 0:
                if v > start + hysteresis { direction = 1; extreme = v } else if v < start - hysteresis { direction = -1; extreme = v }
            case 1:
                if v > extreme { extreme = v } else if v < extreme - hysteresis {
                    spans.append(extreme - start); start = extreme; extreme = v; direction = -1
                }
            default:
                if v < extreme { extreme = v } else if v > extreme + hysteresis {
                    spans.append(start - extreme); start = extreme; extreme = v; direction = 1
                }
            }
        }
        if direction != 0 { spans.append(abs(extreme - start)) }
        return spans
    }

    /// A laid-out character of a text box (from the platform's text layout): its UTF-16 range in the text and its
    /// box in page points.
    public struct CharBox: Equatable {
        public var range: NSRange
        public var rect: Rect
        public var isSpace: Bool

        public init(range: NSRange, rect: Rect, isSpace: Bool) {
            self.range = range; self.rect = rect; self.isSpace = isSpace
        }
    }

    /// Text after a scratch-out over `boxes` of `text`: the words (runs of non-space characters adjacent in the
    /// text and on the same line) with at least half their width inside the scratch and overlapping it vertically
    /// are removed, each with one space next to it (the one after, else the one before). nil when no word is hit.
    public static func scratchingOut(_ scratch: Rect, text: String, boxes: [CharBox]) -> String? {
        let units = Array(text.utf16)
        var words: [(start: Int, end: Int, rect: Rect)] = []
        for c in boxes {
            if c.isSpace { continue }
            if let last = words.last, last.end == c.range.location,
               abs((last.rect.y + last.rect.h / 2) - (c.rect.y + c.rect.h / 2)) < max(2, c.rect.h * 0.5) {
                words[words.count - 1] = (last.start, NSMaxRange(c.range), last.rect.union(c.rect))
            } else {
                words.append((c.range.location, NSMaxRange(c.range), c.rect))
            }
        }
        let hit = words.filter { w in
            let inside = min(w.rect.maxX, scratch.maxX) - max(w.rect.minX, scratch.minX)
            let vertical = min(w.rect.maxY, scratch.maxY) - max(w.rect.minY, scratch.minY)
            return inside >= 0.5 * w.rect.w && vertical > 0 && w.start >= 0 && w.end <= units.count && w.start < w.end
        }
        guard !hit.isEmpty else { return nil }
        var out = units
        for w in hit.sorted(by: { $0.start > $1.start }) {
            var s = w.start, e = w.end
            guard e <= out.count else { continue }
            if e < out.count, out[e] == 0x20 { e += 1 } else if s > 0, out[s - 1] == 0x20 { s -= 1 }
            out.removeSubrange(s..<e)
        }
        return String(decoding: out, as: UTF16.self)
    }

    /// Text after a vertical bar at `x` from `minY` to `maxY` across a line of `boxes`: over a space it removes
    /// the run of spaces there (join); between two letters of a word it inserts a space at the boundary closest to
    /// `x` (split; within max(2, 0.6 × the left letter's width)). nil when the bar is not over the text or is more
    /// than 3 lines tall (a drawing, not an edit).
    public static func splittingOrJoining(x: Double, minY: Double, maxY: Double, text: String, boxes: [CharBox]) -> String? {
        var units = Array(text.utf16)
        let onLine = boxes.filter {
            min($0.rect.maxY, maxY) - max($0.rect.minY, minY) >= 0.5 * $0.rect.h
                && $0.range.location >= 0 && NSMaxRange($0.range) <= units.count
        }
        guard let lineHeight = onLine.map(\.rect.h).max(), maxY - minY <= 3 * lineHeight else { return nil }
        if let space = onLine.first(where: { $0.isSpace && $0.rect.minX - 1 <= x && x <= $0.rect.maxX + 1 }) {
            var start = space.range.location, end = NSMaxRange(space.range)
            while start > 0, units[start - 1] == 0x20 { start -= 1 }
            while end < units.count, units[end] == 0x20 { end += 1 }
            units.removeSubrange(start..<end)
            return String(decoding: units, as: UTF16.self)
        }
        // The boundary between two adjacent letters closest to x.
        let letters = onLine.filter { !$0.isSpace }.enumerated().sorted {
            $0.element.rect.minX != $1.element.rect.minX ? $0.element.rect.minX < $1.element.rect.minX : $0.offset < $1.offset
        }.map(\.element)
        var bestIndex = -1, bestDistance = Double.infinity
        for i in letters.indices.dropFirst() {
            let a = letters[i - 1], b = letters[i]
            guard NSMaxRange(a.range) == b.range.location else { continue }
            let boundary = (a.rect.maxX + b.rect.minX) / 2
            let d = abs(boundary - x)
            if d <= max(2, a.rect.w * 0.6), d < bestDistance { bestIndex = b.range.location; bestDistance = d }
        }
        guard bestIndex >= 0 else { return nil }
        units.insert(0x20, at: bestIndex)
        return String(decoding: units, as: UTF16.self)
    }

    // MARK: Writing into a text box

    /// Where writing that starts at `point` goes into a laid-out text box: on the line of `boxes` whose middle is
    /// closest to the point, the character boundary closest to it (UTF-16 offset). nil without boxes (the caller
    /// then appends at the end).
    public static func insertionIndex(at point: Point, boxes: [CharBox]) -> Int? {
        guard var line = boxes.first else { return nil }
        for c in boxes.dropFirst() where abs(c.rect.y + c.rect.h / 2 - point.y) < abs(line.rect.y + line.rect.h / 2 - point.y) {
            line = c
        }
        let lineMid = line.rect.y + line.rect.h / 2
        let onLine = boxes.filter { abs($0.rect.y + $0.rect.h / 2 - lineMid) < 0.5 }
        let last = onLine[onLine.count - 1]
        var best = (index: NSMaxRange(last.range), distance: abs(last.rect.maxX - point.x))
        for c in onLine where abs(c.rect.minX - point.x) < best.distance {
            best = (c.range.location, abs(c.rect.minX - point.x))
        }
        return best.index
    }

    /// The text of a box after inserting recognized `text` at `index` (UTF-16 offset, clamped; nil = the end): a
    /// space is added on each side unless the neighbour is the start, the end, a space or a line break; in a
    /// Markdown box the text is escaped (`escapingMarkdown`) so it shows as written.
    public static func inserting(_ text: String, into source: String, mode: TextMode, at index: Int?) -> String {
        var units = Array(source.utf16)
        let at = min(max(0, index ?? units.count), units.count)
        var piece = Array((mode == .plain ? text : escapingMarkdown(text)).utf16)
        let isGap: (UInt16?) -> Bool = { $0 == nil || $0 == 0x20 || $0 == 0x0A }
        if !isGap(at > 0 ? units[at - 1] : nil) { piece.insert(0x20, at: 0) }
        if !isGap(at < units.count ? units[at] : nil) { piece.append(0x20) }
        units.insert(contentsOf: piece, at: at)
        return String(decoding: units, as: UTF16.self)
    }

    // MARK: Text

    /// Recognized text inserted into a Markdown box: Markdown punctuation is escaped so it shows as written.
    /// Inline markers (`\ ` * _ ~ $ [ ] |`) are escaped everywhere; block markers (`#`, `>`, `-`, `+`, `1.`, `1)`)
    /// only at the start of a line (after its spaces), where they would make a heading, quote or list. Lines are
    /// split at U+000A only.
    public static func escapingMarkdown(_ s: String) -> String {
        let inline: Set<UInt16> = Set("\\`*_~$[]|".utf16)
        let block: Set<UInt16> = Set("#>-+".utf16)
        var out: [UInt16] = []
        var lineStart = true
        var units = Array(s.utf16)[...]
        while !units.isEmpty {
            if lineStart {
                lineStart = false
                while let c = units.first, c == 0x20 { out.append(c); units = units.dropFirst() }
                if let f = units.first, block.contains(f) {
                    out.append(0x5C)
                } else {
                    let digits = units.prefix { $0 >= 0x30 && $0 <= 0x39 }
                    if !digits.isEmpty, let next = units.dropFirst(digits.count).first, next == 0x2E || next == 0x29 {
                        out.append(contentsOf: digits)
                        out.append(0x5C)
                        units = units.dropFirst(digits.count)
                    }
                }
                continue
            }
            let c = units.removeFirst()
            if inline.contains(c) { out.append(0x5C) }
            out.append(c)
            if c == 0x0A { lineStart = true }
        }
        return String(decoding: out, as: UTF16.self)
    }

    /// Character accuracy of `recognized` against `expected` (CA7 asks for ≥ 0.9): 1 − edit distance / length of
    /// `expected`, both lowercased, without accents (NFD, nonspacing marks removed) and with runs of ASCII whitespace
    /// (space, tab, line breaks) as one space, trimmed; in UTF-16 units.
    public static func characterAccuracy(_ recognized: String, expected: String) -> Double {
        func norm(_ s: String) -> [UInt16] {
            let folded = s.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars
                .filter { $0.properties.generalCategory != .nonspacingMark }
            var words: [String] = []
            var current = ""
            for u in folded {
                if [0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D].contains(u.value) {
                    if !current.isEmpty { words.append(current); current = "" }
                } else {
                    current.unicodeScalars.append(u)
                }
            }
            if !current.isEmpty { words.append(current) }
            return Array(words.joined(separator: " ").utf16)
        }
        let a = norm(recognized), b = norm(expected)
        guard !b.isEmpty else { return a.isEmpty ? 1 : 0 }
        var row = Array(0...a.count)
        for (j, cb) in b.enumerated() {
            var prev = row[0]
            row[0] = j + 1
            for (i, ca) in a.enumerated() {
                let cur = row[i + 1]
                row[i + 1] = min(row[i + 1] + 1, row[i] + 1, prev + (ca == cb ? 0 : 1))
                prev = cur
            }
        }
        return max(0, 1 - Double(row[a.count]) / Double(b.count))
    }
}

// MARK: - Operations (one undo step each)

extension OperationLog {
    /// «Escritura a texto» / «Convertir a texto»: removes the handwriting `strokeIds` (unless `keepInk`) and adds
    /// `text` (normally `HandwritingLayout.convertedText` with its `textFrame`) on `pageId`, as ONE operation
    /// (`edit-text`): one undo restores the ink exactly. The text takes the ink's place in the z order (with
    /// `keepInk`, it goes on top). The strokes must be live strokes of that page and the text
    /// must not be blank. Returns the new text element.
    @discardableResult
    public func replaceInkWithText(_ strokeIds: [String], text: TextData, pageId: String, keepInk: Bool = false) throws -> Element {
        try perform(.editText) { () throws -> Element in
            try HandwritingLayout.checkInk(strokeIds, pageId: pageId, store: store)
            guard !text.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LibretaError(.invalid, "No se reconoció ningún texto")
            }
            // Replacing: the text takes the ink's place in the z order (right above its highest stroke).
            if keepInk { return try store.addElements([.text(text)], pageId: pageId)[0] }
            return try store.replaceElements(strokeIds, with: [.text(text)], pageId: pageId)[0]
        }.value
    }

    /// Writing into an existing text box: removes the handwriting `strokeIds` and stores `textElement` (the box
    /// with the recognized text inserted, e.g. by `HandwritingLayout.inserting`) as ONE operation (`edit-text`).
    /// The strokes must be live strokes of the box's page. Returns the updated box.
    @discardableResult
    public func insertHandwriting(_ strokeIds: [String], into textElement: Element) throws -> Element {
        try perform(.editText) { () throws -> Element in
            guard case .text = textElement.content else {
                throw LibretaError(.invalid, "La escritura solo se puede añadir a un cuadro de texto")
            }
            let current = try store.requireElement(textElement.id)
            guard current.pageId == textElement.pageId, current.kind == .text else {
                throw LibretaError(.invalid, "La escritura solo se puede añadir a un cuadro de texto")
            }
            try HandwritingLayout.checkInk(strokeIds, pageId: current.pageId, store: store)
            try store.removeElements(strokeIds)
            return try store.updateElements([textElement])[0]
        }.value
    }
}

extension HandwritingLayout {
    /// `strokeIds`: at least one, no repeats, every one a live stroke of `pageId` (else `invalid`).
    static func checkInk(_ strokeIds: [String], pageId: String, store: LibretaStore) throws {
        guard !strokeIds.isEmpty else { throw LibretaError(.invalid, "No hay escritura que convertir") }
        guard Set(strokeIds).count == strokeIds.count else { throw LibretaError(.invalid, "Hay trazos repetidos") }
        for id in strokeIds {
            let e = try store.requireElement(id)
            guard e.pageId == pageId, e.kind == .stroke else {
                throw LibretaError(.invalid, "Solo se puede convertir la escritura de esta página")
            }
        }
    }
}
