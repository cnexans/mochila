import Foundation
import LibretaCore

/// Geometry of «Escritura a texto» (docs/SPEC.md "Escritura a texto", docs/APP_NOTES.md): grouping of strokes into
/// lines and words, reading order, baseline and x-height of a line, the font size and position of the text that
/// replaces it (snapped to ruled lines), when the pen starts a new line or region, and the scratch-out / vertical-bar
/// gestures over typed text. Pure and deterministic (LibretaCore types only, no UI), so it can move into the core
/// unchanged once the Kotlin core gets the same pieces (see the SPEC's implementation decisions).
enum HandwritingLayout {
    /// One handwritten line: its strokes in reading order (left to right), grouped in words.
    struct Line: Equatable {
        var strokeIds: [String]
        var words: [[String]]
        /// Bounds of the points (no pen width).
        var bounds: Rect
        /// y of the baseline (page points, y down).
        var baseline: Double
        var xHeight: Double
    }

    /// A stroke's centerline points (nil for text, images and highlighter ink).
    static func inkPoints(_ e: Element) -> [StrokePoint]? {
        guard case .stroke(let style, let blob) = e.content, style.tool != .highlighter,
              let pts = try? StrokeBlob.decode(blob).points, !pts.isEmpty else { return nil }
        return pts
    }

    static func pointBounds(_ pts: [StrokePoint]) -> Rect {
        var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
        for p in pts { x0 = min(x0, p.x); y0 = min(y0, p.y); x1 = max(x1, p.x); y1 = max(y1, p.y) }
        return Rect(x: x0, y: y0, w: max(0, x1 - x0), h: max(0, y1 - y0))
    }

    // MARK: Line metrics

    /// Baseline and x-height of handwriting from its points: the densest horizontal band of the ink (letters spend
    /// most of their length between the baseline and the x-height; ascenders, descenders, accents and dots are
    /// short excursions). Bins of 0.5 pt smoothed over 5 bins; the band keeps the bins above 35 % of the peak.
    static func metrics(_ pts: [StrokePoint]) -> (baseline: Double, xHeight: Double) {
        guard let first = pts.first else { return (0, 0) }
        // Arc-length resampling so slow and fast writing weigh the same.
        var ys: [Double] = [first.y]
        for (a, b) in zip(pts, pts.dropFirst()) {
            let d = hypot(b.x - a.x, b.y - a.y)
            let n = Int((d / 0.5).rounded(.up))
            if n > 0 { for k in 1...n { ys.append(a.y + (b.y - a.y) * Double(k) / Double(n)) } }
        }
        let lo = ys.min()!, hi = ys.max()!
        let bin = 0.5
        let n = Int(((hi - lo) / bin).rounded(.down)) + 1
        guard n > 6 else { return (hi, max(hi - lo, 1)) }
        var hist = [Double](repeating: 0, count: n)
        for y in ys { hist[min(n - 1, Int((y - lo) / bin))] += 1 }
        let smooth = (0..<n).map { i -> Double in
            let r = max(0, i - 2)...min(n - 1, i + 2)
            return r.map { hist[$0] }.reduce(0, +) / Double(r.count)
        }
        var peak = 0
        for i in 0..<n where smooth[i] > smooth[peak] { peak = i }
        let threshold = 0.35 * smooth[peak]
        var a = peak, z = peak
        while a > 0, smooth[a - 1] >= threshold { a -= 1 }
        while z < n - 1, smooth[z + 1] >= threshold { z += 1 }
        // The smoothing widens the band by about 2 bins on each side.
        let baseline = min(hi, lo + Double(z + 1) * bin - 2 * bin)
        let xHeight = max(1, Double(z + 1 - a) * bin - 4 * bin)
        return (baseline, xHeight)
    }

    // MARK: Grouping

    /// Groups ink strokes (highlighter, text and images ignored) into lines, top to bottom; inside a line strokes go
    /// left to right and split into words at gaps wider than 0.6 × the x-height. Small strokes (accents, i dots, t
    /// bars) join the line whose body they sit over.
    static func lines(_ elements: [Element]) -> [Line] {
        let ink: [(id: String, pts: [StrokePoint], b: Rect)] = elements.compactMap { e in
            inkPoints(e).map { (e.id, $0, pointBounds($0)) }
        }
        guard !ink.isEmpty else { return [] }
        let sizes = ink.map { max($0.b.w, $0.b.h) }.sorted()
        let median = sizes[sizes.count / 2]
        let isSmall: (Rect) -> Bool = { max($0.w, $0.h) < 0.45 * median }
        let main = ink.filter { !isSmall($0.b) }
        let small = ink.filter { isSmall($0.b) }
        let bodies = main.isEmpty ? ink : main

        // Lines: strokes whose vertical extents overlap by half of the shorter one, merged transitively.
        var groups: [[Int]] = []
        var ranges: [(Double, Double)] = []
        for i in bodies.indices.sorted(by: { bodies[$0].b.midY < bodies[$1].b.midY }) {
            let b = bodies[i].b
            var joined: [Int] = []
            for (g, r) in ranges.enumerated() {
                let overlap = min(r.1, b.maxY) - max(r.0, b.minY)
                if overlap >= 0.5 * max(1, min(r.1 - r.0, b.h)) { joined.append(g) }
            }
            if joined.isEmpty {
                groups.append([i]); ranges.append((b.minY, b.maxY))
            } else {
                let target = joined[0]
                groups[target].append(i)
                ranges[target] = (min(ranges[target].0, b.minY), max(ranges[target].1, b.maxY))
                for g in joined.dropFirst().reversed() {
                    groups[target] += groups[g]
                    ranges[target] = (min(ranges[target].0, ranges[g].0), max(ranges[target].1, ranges[g].1))
                    groups.remove(at: g); ranges.remove(at: g)
                }
            }
        }
        var members: [[(id: String, pts: [StrokePoint], b: Rect)]] = groups.map { $0.map { bodies[$0] } }
        if !main.isEmpty {
            for s in small {
                // The line whose bounds are horizontally over the mark and vertically closest.
                var best = 0, bestDistance = Double.infinity
                for (k, m) in members.enumerated() {
                    let b = m.dropFirst().reduce(m[0].b) { $0.union($1.b) }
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
            let bodyPts = sorted.filter { !isSmall($0.b) || main.isEmpty }.flatMap(\.pts)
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
        return out.sorted { $0.baseline != $1.baseline ? $0.baseline < $1.baseline : $0.bounds.minX < $1.bounds.minX }
    }

    // MARK: Placement

    /// Font size steps of converted text.
    static let sizeSteps: [Double] = [10, 12, 14, 17, 20, 24, 28, 34, 40, 48]
    /// x-height of the text font per point of size (the system font's is ≈ 0.53 em).
    static let xHeightRatio = 0.53

    /// The size step whose x-height is closest to the handwriting's.
    static func fontSize(xHeight: Double) -> Double {
        let target = xHeight / xHeightRatio
        return sizeSteps.min { abs($0 - target) < abs($1 - target) } ?? 14
    }

    /// Ruled papers: the rule closest to `baseline` (inside the ruled area, i.e. within one spacing of a rule; else
    /// `baseline`).
    static func snappedBaseline(_ baseline: Double, paper: PaperSpec) -> Double {
        guard let spacing = PaperGeometry.ruleSpacing(paper.template) else { return baseline }
        let rules = PaperGeometry.layout(for: paper).lines.filter { $0.role == .rule }.map(\.from.y)
        guard let nearest = rules.min(by: { abs($0 - baseline) < abs($1 - baseline) }),
              abs(nearest - baseline) <= spacing * PaperGeometry.pointsPerMillimeter else { return baseline }
        return nearest
    }

    /// Where converted text goes: left edge of the ink, first baseline (snapped to the rules on ruled paper) and
    /// the font size from the first line's x-height.
    static func placement(_ lines: [Line], paper: PaperSpec) -> (x: Double, baseline: Double, size: Double)? {
        guard let first = lines.first else { return nil }
        let x = lines.map(\.bounds.minX).min() ?? first.bounds.minX
        let xh = lines.map(\.xHeight).sorted()[lines.count / 2]
        return (x, snappedBaseline(first.baseline, paper: paper), fontSize(xHeight: xh))
    }

    // MARK: Pen moves

    /// True when a stroke starting at `point` begins a new line or another region of the page, so the pending ink
    /// (bounds `pending`, last line `baseline` / `xHeight`) is recognized right away instead of after the pause:
    /// clearly below the line (past the descenders), far above it, or far to the side.
    static func startsNewRegion(pending: Rect, baseline: Double, xHeight: Double, at point: Point) -> Bool {
        let xh = max(xHeight, 2)
        if point.y > baseline + 1.6 * xh { return true }
        if point.y < pending.minY - 2.5 * xh { return true }
        if point.x > pending.maxX + 8 * xh || point.x < pending.minX - 8 * xh { return true }
        return false
    }

    // MARK: Gestures over typed text

    enum Gesture: Equatable {
        /// Back-and-forth scribble: deletes the typed words under it.
        case scratchOut(Rect)
        /// A short vertical line: splits a word in two, or joins two words.
        case verticalBar(x: Double, minY: Double, maxY: Double)
    }

    /// Recognizes the gesture strokes of the mode (nothing for ordinary writing).
    static func gesture(_ pts: [StrokePoint]) -> Gesture? {
        guard pts.count >= 4 else { return nil }
        let b = pointBounds(pts)
        var length = 0.0
        for (a, c) in zip(pts, pts.dropFirst()) { length += hypot(c.x - a.x, c.y - a.y) }
        // Scratch-out: a zigzag wider than tall whose path is much longer than its box.
        // At least four passes across most of the width (short cursive pieces such as «do» or «a» loop back and
        // forth too, but over a fraction of their width).
        let passes = reversalSpans(pts.map(\.x), hysteresis: 1.5).filter { $0 >= 0.6 * b.w }.count
        if passes >= 4, b.w >= 8, length >= 3.5 * b.w, b.h <= 0.8 * b.w {
            return .scratchOut(b)
        }
        // Vertical bar: tall, thin and straight.
        if b.h >= 8, b.w <= 0.25 * b.h, length <= 1.3 * hypot(b.w, b.h) {
            return .verticalBar(x: b.midX, minY: b.minY, maxY: b.maxY)
        }
        return nil
    }

    /// Horizontal extents of the back-and-forth swings of a stroke (one per run between reversals of direction,
    /// ignoring wiggles under `hysteresis`). A scribble has several swings as wide as itself; cursive writing has
    /// many small ones.
    static func reversalSpans(_ values: [Double], hysteresis: Double) -> [Double] {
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

    /// A laid-out character of a text box: its UTF-16 range in the text and its box (page points).
    struct CharBox: Equatable {
        var range: NSRange
        var rect: Rect
        var isSpace: Bool
    }

    /// Text after a scratch-out over `boxes` of `text`: the words with at least half their width inside the scratch
    /// (and overlapping it vertically) are removed with one space next to them. nil when no word is hit.
    static func scratchingOut(_ scratch: Rect, text: String, boxes: [CharBox]) -> String? {
        let ns = text as NSString
        // Words = runs of non-space characters on the same line.
        var words: [(range: NSRange, rect: Rect)] = []
        for c in boxes {
            if c.isSpace { continue }
            if let last = words.last, NSMaxRange(last.range) == c.range.location,
               abs(last.rect.midY - c.rect.midY) < max(2, c.rect.h * 0.5) {
                words[words.count - 1] = (NSRange(location: last.range.location, length: NSMaxRange(c.range) - last.range.location),
                                          last.rect.union(c.rect))
            } else {
                words.append((c.range, c.rect))
            }
        }
        let hit = words.filter { w in
            let inside = min(w.rect.maxX, scratch.maxX) - max(w.rect.minX, scratch.minX)
            let vertical = min(w.rect.maxY, scratch.maxY) - max(w.rect.minY, scratch.minY)
            return inside >= 0.5 * w.rect.w && vertical > 0
        }
        guard !hit.isEmpty else { return nil }
        let out = NSMutableString(string: ns)
        for w in hit.reversed() {
            var r = w.range
            // Take one neighbouring space with the word (the one after it, else the one before).
            if NSMaxRange(r) < out.length, out.character(at: NSMaxRange(r)) == 0x20 {
                r.length += 1
            } else if r.location > 0, out.character(at: r.location - 1) == 0x20 {
                r.location -= 1; r.length += 1
            }
            out.deleteCharacters(in: r)
        }
        return out as String
    }

    /// Text after a vertical bar at `x` across a line of `boxes`: between two letters of a word it inserts a space
    /// (split); over a space it removes the spaces there (join). nil when the bar is not over the text.
    static func splittingOrJoining(x: Double, minY: Double, maxY: Double, text: String, boxes: [CharBox]) -> String? {
        let onLine = boxes.filter { min($0.rect.maxY, maxY) - max($0.rect.minY, minY) >= 0.5 * $0.rect.h }
        // A bar much taller than the text is a drawing, not an edit.
        guard let lineHeight = onLine.map(\.rect.h).max(), maxY - minY <= 3 * lineHeight else { return nil }
        let ns = NSMutableString(string: text)
        if let space = onLine.first(where: { $0.isSpace && $0.rect.minX - 1 <= x && x <= $0.rect.maxX + 1 }) {
            var start = space.range.location, end = NSMaxRange(space.range)
            while start > 0, ns.character(at: start - 1) == 0x20 { start -= 1 }
            while end < ns.length, ns.character(at: end) == 0x20 { end += 1 }
            ns.deleteCharacters(in: NSRange(location: start, length: end - start))
            return ns as String
        }
        // The boundary between two letters closest to x.
        let letters = onLine.filter { !$0.isSpace }.sorted { $0.rect.minX < $1.rect.minX }
        var best: (index: Int, distance: Double)?
        for (a, b) in zip(letters, letters.dropFirst()) where NSMaxRange(a.range) == b.range.location {
            let boundary = (a.rect.maxX + b.rect.minX) / 2
            let d = abs(boundary - x)
            if d <= max(2, a.rect.w * 0.6), d < (best?.distance ?? .infinity) { best = (b.range.location, d) }
        }
        guard let best else { return nil }
        ns.insert(" ", at: best.index)
        return ns as String
    }

    // MARK: Text

    /// Recognized text inserted into a Markdown box: Markdown punctuation is escaped so it shows as written.
    /// Inline markers (`\ ` * _ ~ $ [ ] |`) are escaped everywhere; block markers (`#`, `>`, `-`, `+`, `1.`, `1)`)
    /// only at the start of a line, where they would make a heading, quote or list.
    static func escapingMarkdown(_ s: String) -> String {
        s.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var out = ""
            for ch in line {
                if "\\`*_~$[]|".contains(ch) { out.append("\\") }
                out.append(ch)
            }
            let lead = out.prefix { $0 == " " }
            var body = Substring(out.dropFirst(lead.count))
            if let f = body.first, "#>-+".contains(f) {
                body = "\\" + body
            } else {
                let digits = body.prefix { $0.isASCII && $0.isNumber }
                if !digits.isEmpty, let next = body.dropFirst(digits.count).first, next == "." || next == ")" {
                    body = digits + "\\" + body.dropFirst(digits.count)
                }
            }
            return String(lead) + body
        }.joined(separator: "\n")
    }
}

extension Rect {
    var midX: Double { x + w / 2 }
    var midY: Double { y + h / 2 }
}
