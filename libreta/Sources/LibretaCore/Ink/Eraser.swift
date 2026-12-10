import Foundation

// Eraser modes of docs/SPEC.md "Ink": `stroke` (removes whole strokes touched), `precise` (splits strokes; the core
// computes the remaining sub-strokes), `highlighter-only` (removes whole highlighter strokes touched); sizes S/M/L.
// Deterministic and identical in the Kotlin core (conformance/ink: `eraser.*`).

public enum EraserMode: String, CaseIterable, Sendable {
    case stroke
    case precise
    case highlighterOnly = "highlighter-only"

    public var displayName: String {
        switch self {
        case .stroke: return "Trazo"
        case .precise: return "Preciso"
        case .highlighterOnly: return "Solo resaltador"
        }
    }
}

public enum EraserSize: String, CaseIterable, Sendable {
    case s, m, l

    /// Eraser radius in points.
    public var radius: Double {
        switch self {
        case .s: return 3
        case .m: return 8
        case .l: return 18
        }
    }

    public var displayName: String {
        switch self {
        case .s: return "Pequeña"
        case .m: return "Mediana"
        case .l: return "Grande"
        }
    }
}

/// The remaining pieces of one stroke cut by the precise eraser.
public struct EraseSplit: Hashable, Sendable {
    /// The stroke that was cut (removed).
    public var id: String
    /// Its remaining pieces (same style, `shape` dropped), in drawing order. Empty = fully erased.
    public var pieces: [ElementContent]

    public init(id: String, pieces: [ElementContent]) { self.id = id; self.pieces = pieces }
}

/// What one eraser gesture does to a page: elements to delete and pieces to add (precise mode). Apply it as ONE
/// undo step with `Eraser.apply(_:log:pageId:)` (stroke modes: one `remove` op; precise: one `erase` op that
/// replaces each split stroke by its pieces, which then stay at that stroke's place in the z order).
public struct EraseResult: Hashable, Sendable {
    /// Ids of strokes removed (whole, or replaced by pieces), in z order.
    public var removedIds: [String]
    /// Remaining sub-strokes of every split stroke, flattened in z order.
    public var pieces: [ElementContent]
    /// Per removed stroke (precise mode only): its pieces.
    public var splits: [EraseSplit]

    public init(removedIds: [String] = [], pieces: [ElementContent] = [], splits: [EraseSplit] = []) {
        self.removedIds = removedIds
        self.pieces = pieces
        self.splits = splits
    }

    public var isEmpty: Bool { removedIds.isEmpty && pieces.isEmpty }
}

/// Eraser geometry. The eraser path is the polyline of eraser centers of the gesture (one sample = a disc) swept
/// with `radius`.
///
/// - Stroke / highlighter-only: a stroke is removed when some centerline segment comes within
///   `radius + reach` of the eraser path (`InkGeometry.reach`: the nib radius, or the chisel's half length).
/// - Precise: the centerline is cut where it comes within `radius + extent` of the eraser path, `extent` being how
///   far the nib reaches along the segment (round nib: its radius; chisel: `|u·A| + |u·B|` for the segment
///   direction u), so the remaining pieces' caps end at the eraser's edge. Per segment the erased parameter
///   intervals are computed exactly (line ∩ capsule: two discs and a slab) with the larger extent of its two
///   samples, merged, and their complement kept; cut points interpolate every attribute (azimuth along the
///   shorter arc). Pieces shorter than `minPieceLength` are dropped.
public enum Eraser {
    /// Pieces shorter than this (points, along the centerline) are dropped.
    public static let minPieceLength = 1.0

    /// Applies an eraser path (the pen samples of the gesture, page coordinates) with `radius` to `elements` of
    /// one page. Only strokes are affected (text and images never); `highlighterOnly` touches highlighter strokes
    /// only. Result ids follow the order of `elements` (z order).
    public static func erase(path: [Point], radius: Double, mode: EraserMode, elements: [Element]) throws -> EraseResult {
        try erase(path: path, radius: radius, mode: mode, elements: elements, cull: true)
    }

    /// `cull: false` tests every stroke segment against every path segment (the reference the culling must match).
    static func erase(path: [Point], radius: Double, mode: EraserMode, elements: [Element], cull: Bool) throws -> EraseResult {
        let cleanPath = path.filter { $0.x.isFinite && $0.y.isFinite }
        guard !cleanPath.isEmpty, radius.isFinite, radius >= 0, let pathBounds = Rect.bounding(cleanPath) else {
            return EraseResult()
        }
        var result = EraseResult()
        let segments = PathSegments(cleanPath)
        for e in elements {
            guard case .stroke(let style, _) = e.content else { continue }
            if mode == .highlighterOnly && style.tool != .highlighter { continue }
            // Generous quick reject: stored bounds already include 1.5 × width around the points.
            guard e.bounds.intersects(pathBounds.outsetBy(radius)) else { continue }
            // Only the path segments that come near the stroke can touch it (review round 5: a long scrub used to
            // test every stroke segment against every path segment).
            let near = cull ? segments.near(e.bounds.minX, e.bounds.minY, e.bounds.maxX, e.bounds.maxY, margin: radius + 1)
                            : segments.all
            if cleanPath.count > 1 && near.isEmpty { continue }
            let path = PathSegments.Subset(segments: segments, indices: near, cull: cull)
            let points = try e.strokePoints()
            switch mode {
            case .stroke, .highlighterOnly:
                if touches(points: points, style: style, path: path, radius: radius) { result.removedIds.append(e.id) }
            case .precise:
                // Pieces of a pressure-less tapered stroke keep its taper as pressure (`taperedPressures`).
                guard let pieces = cut(points: InkGeometry.taperedPressures(points, style: style), style: style,
                                       path: path, radius: radius) else { continue }
                var plain = style
                plain.shape = nil
                // The pieces keep the stroke's grain (they are new elements with ids of their own).
                if style.tool == .pencil && style.grain == nil { plain.grain = InkGeometry.seed(forElementId: e.id) }
                let contents = try pieces.map { try ElementContent.stroke(plain, points: $0) }
                result.removedIds.append(e.id)
                result.pieces.append(contentsOf: contents)
                result.splits.append(EraseSplit(id: e.id, pieces: contents))
            }
        }
        return result
    }

    /// Applies an erase result to `pageId` as ONE undo step: whole strokes removed (`remove`), or each split stroke
    /// replaced by its pieces (`erase`). Returns the recorded operation (nil when nothing changed).
    @discardableResult
    public static func apply(_ result: EraseResult, log: OperationLog, pageId: String) throws -> OperationRecord? {
        guard !result.isEmpty else { return nil }
        if result.splits.isEmpty {
            return try log.perform(.remove) { try log.store.removeElements(result.removedIds) }.record
        }
        return try log.perform(.erase) {
            for split in result.splits {
                try log.store.replaceElements([split.id], with: split.pieces, pageId: pageId)
            }
        }.record
    }

    /// Remaining sub-strokes of one stroke after erasing a disc of `radius` along `path` (precise eraser).
    /// Empty = the stroke is fully erased; `[points]` unchanged = not touched.
    public static func split(points: [StrokePoint], style: StrokeStyle, path: [Point], radius: Double) -> [[StrokePoint]] {
        let cleanPath = path.filter { $0.x.isFinite && $0.y.isFinite }
        guard !cleanPath.isEmpty, radius.isFinite, radius >= 0 else { return [points] }
        let segments = PathSegments(cleanPath)
        return cut(points: InkGeometry.taperedPressures(points, style: style), style: style,
                   path: PathSegments.Subset(segments: segments, indices: segments.all, cull: true), radius: radius) ?? [points]
    }

    /// The eraser polyline with the bounding box of each segment, so a stroke segment is tested only against the
    /// path segments whose box comes within its reach. Exact: a segment whose box is farther than the erasing
    /// distance (plus a 1 pt margin) contributes no interval and is never the nearest; candidates are visited in
    /// path order, as the full scan did.
    struct PathSegments {
        let path: [Point]
        /// Boxes of segment j (path[j − 1] → path[j]) at index j − 1.
        private let minX: [Double], minY: [Double], maxX: [Double], maxY: [Double]

        /// A uniform grid of `cell` pt over the segments' boxes (segment indices per cell, ascending), so a stroke
        /// finds its candidates without scanning the whole path. Segments spanning more than `maxCellsPerSegment`
        /// cells (a fast jump) stay in `wide`, checked for every query.
        private let cell: Double
        private let originX: Double, originY: Double
        private let columns: Int, rows: Int
        private var grid: [[Int32]] = []
        private var wide: [Int] = []
        static let cellSize = 32.0
        static let maxCells = 65_536
        static let maxCellsPerSegment = 64

        init(_ path: [Point]) {
            self.path = path
            let n = max(path.count - 1, 0)
            var a = [Double](repeating: 0, count: n), b = a, c = a, d = a
            var lx = Double.infinity, ly = Double.infinity, hx = -Double.infinity, hy = -Double.infinity
            for j in 0..<n {
                let p = path[j], q = path[j + 1]
                a[j] = min(p.x, q.x); b[j] = min(p.y, q.y); c[j] = max(p.x, q.x); d[j] = max(p.y, q.y)
                lx = min(lx, a[j]); ly = min(ly, b[j]); hx = max(hx, c[j]); hy = max(hy, d[j])
            }
            minX = a; minY = b; maxX = c; maxY = d
            // Cells of at least 32 pt, larger when the path's box would need more than `maxCells` of them.
            var size = Self.cellSize
            if n > 0 {
                while ((hx - lx) / size + 1) * ((hy - ly) / size + 1) > Double(Self.maxCells) { size *= 2 }
            }
            cell = size
            originX = n > 0 ? lx : 0
            originY = n > 0 ? ly : 0
            columns = n > 0 ? Int((hx - lx) / size) + 1 : 0
            rows = n > 0 ? Int((hy - ly) / size) + 1 : 0
            guard n > 0 else { return }
            grid = Array(repeating: [], count: columns * rows)
            for i in 0..<n {
                let c0 = Int((a[i] - originX) / size), c1 = Int((c[i] - originX) / size)
                let r0 = Int((b[i] - originY) / size), r1 = Int((d[i] - originY) / size)
                if (c1 - c0 + 1) * (r1 - r0 + 1) > Self.maxCellsPerSegment { wide.append(i + 1); continue }
                for r in r0...r1 { for col in c0...c1 { grid[r * columns + col].append(Int32(i + 1)) } }
            }
        }

        var all: [Int] { path.count > 1 ? Array(1..<path.count) : [] }

        /// Segment indices j (ascending) whose box comes within `margin` of the box.
        func near(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, margin: Double, among: [Int]? = nil) -> [Int] {
            let lx = x0 - margin, ly = y0 - margin, hx = x1 + margin, hy = y1 + margin
            func hit(_ j: Int) -> Bool {
                let i = j - 1
                return !(minX[i] > hx || maxX[i] < lx || minY[i] > hy || maxY[i] < ly)
            }
            if let among { return among.filter(hit) }
            guard path.count > 1, lx.isFinite, ly.isFinite, hx.isFinite, hy.isFinite else {
                return path.count > 1 ? (1..<path.count).filter(hit) : []
            }
            // Cells the query box covers (clamped to the grid; none when it misses the path's box).
            let c0 = max(0, Int(((lx - originX) / cell).rounded(.down))), c1 = min(columns - 1, Int(((hx - originX) / cell).rounded(.down)))
            let r0 = max(0, Int(((ly - originY) / cell).rounded(.down))), r1 = min(rows - 1, Int(((hy - originY) / cell).rounded(.down)))
            var found = Set<Int>()
            if c0 <= c1 && r0 <= r1 {
                for r in r0...r1 { for col in c0...c1 { for j in grid[r * columns + col] { found.insert(Int(j)) } } }
            }
            for j in wide { found.insert(j) }
            return found.sorted().filter(hit)
        }

        /// Some segments of the path (all of it when the path is one point).
        struct Subset {
            let segments: PathSegments
            let indices: [Int]
            /// False: `near` keeps every segment (reference for tests).
            var cull = true
            var path: [Point] { segments.path }

            /// The candidates near the segment a–b within `rho` (+ 1 pt).
            func near(_ a: Point, _ b: Point, rho: Double) -> Subset {
                guard cull else { return self }
                return Subset(segments: segments, indices: segments.near(min(a.x, b.x), min(a.y, b.y), max(a.x, b.x), max(a.y, b.y),
                                                                         margin: rho + 1, among: indices))
            }
        }
    }

    /// True when the stroke eraser touches the stroke.
    static func touches(points: [StrokePoint], style: StrokeStyle, path: PathSegments.Subset, radius: Double) -> Bool {
        guard let first = points.first else { return false }
        if points.count == 1 {
            let r = radius + InkGeometry.reach(first, style: style)
            return distanceSquared(to: path.near(first.point, first.point, rho: r), a: first.point, b: first.point) <= r * r
        }
        var prevReach = InkGeometry.reach(first, style: style)
        for i in 1..<points.count {
            let rb = InkGeometry.reach(points[i], style: style)
            let r = radius + max(prevReach, rb)
            prevReach = rb
            let a = points[i - 1].point, b = points[i].point
            if distanceSquared(to: path.near(a, b, rho: r), a: a, b: b) <= r * r { return true }
        }
        return false
    }

    /// Squared distance from the segment a–b to the eraser polyline (its segments in `path`; infinity when none).
    static func distanceSquared(to path: PathSegments.Subset, a: Point, b: Point) -> Double {
        let pts = path.path
        if pts.count == 1 { return InkMath.segmentDistanceSquared(pts[0].x, pts[0].y, a.x, a.y, b.x, b.y) }
        var best = Double.infinity
        for j in path.indices {
            let d = InkMath.segmentSegmentDistanceSquared(a, b, pts[j - 1], pts[j])
            if d < best { best = d }
            if best == 0 { break }
        }
        return best
    }

    /// How far the nib reaches along the unit direction (ux, uy) at a sample (precise eraser extent).
    static func extent(_ p: StrokePoint, style: StrokeStyle, ux: Double, uy: Double) -> Double {
        if style.tool == .highlighter {
            let a = InkGeometry.chiselAxes(p, width: style.width)
            return abs(ux * a.ax + uy * a.ay) + abs(ux * a.bx + uy * a.by)
        }
        return InkGeometry.reach(p, style: style)
    }

    /// The kept pieces, or nil when nothing of the stroke is erased.
    static func cut(points: [StrokePoint], style: StrokeStyle, path: PathSegments.Subset, radius: Double) -> [[StrokePoint]]? {
        guard let first = points.first else { return nil }
        if points.count == 1 {
            let r = radius + InkGeometry.reach(first, style: style)
            return distanceSquared(to: path.near(first.point, first.point, rho: r), a: first.point, b: first.point) < r * r ? [] : nil
        }
        var pieces: [[StrokePoint]] = []
        var current: [StrokePoint] = []
        var touched = false
        func close() {
            if current.count >= 2, InkMath.length(current) >= minPieceLength { pieces.append(current) }
            current = []
        }
        for k in 1..<points.count {
            let a = points[k - 1], b = points[k]
            let dx = b.x - a.x, dy = b.y - a.y
            let len = hypot(dx, dy)
            var ux = 1.0, uy = 0.0
            if len > 0 { ux = dx / len; uy = dy / len }
            let ext = max(extent(a, style: style, ux: ux, uy: uy), extent(b, style: style, ux: ux, uy: uy))
            let rho = radius + ext
            let erased = erasedIntervals(a: a.point, b: b.point, path: path.near(a.point, b.point, rho: rho), rho: rho)
            if !erased.isEmpty { touched = true }
            // Kept intervals = complement of the merged erased ones within [0, 1].
            var t = 0.0
            var kept: [(Double, Double)] = []
            for (lo, hi) in erased {
                if lo > t { kept.append((t, lo)) }
                if hi > t { t = hi }
            }
            if t < 1 { kept.append((t, 1)) }
            if kept.isEmpty { close(); continue }
            for (s, e) in kept {
                if s > 0 { close() }
                if current.isEmpty { current.append(s == 0 ? a : InkMath.interpolate(a, b, s)) }
                current.append(e == 1 ? b : InkMath.interpolate(a, b, e))
                if e < 1 { close() }
            }
        }
        close()
        return touched ? pieces : nil
    }

    /// Sorted, merged parameter intervals of the segment a→b (t ∈ [0, 1]) that lie within `rho` of the polyline.
    static func erasedIntervals(a: Point, b: Point, path subset: PathSegments.Subset, rho: Double) -> [(Double, Double)] {
        let path = subset.path
        var intervals: [(Double, Double)] = []
        let dx = b.x - a.x, dy = b.y - a.y
        let qa = dx * dx + dy * dy
        func add(_ lo: Double, _ hi: Double) {
            let l = max(lo, 0), h = min(hi, 1)
            if l < h { intervals.append((l, h)) }
        }
        if qa == 0 {
            // Degenerate segment: erased entirely or not at all.
            if distanceSquared(to: subset, a: a, b: a) < rho * rho { return [(0, 1)] }
            return []
        }
        let rho2 = rho * rho
        // Disc around one eraser sample.
        func disc(_ c: Point) -> (Double, Double)? {
            let fx = a.x - c.x, fy = a.y - c.y
            let bq = 2 * (dx * fx + dy * fy)
            let cq = fx * fx + fy * fy - rho2
            let disc = bq * bq - 4 * qa * cq
            guard disc > 0 else { return nil }
            let sq = disc.squareRoot()
            return ((-bq - sq) / (2 * qa), (-bq + sq) / (2 * qa))
        }
        if path.count == 1 {
            if let d = disc(path[0]) { add(d.0, d.1) }
        } else {
            for j in subset.indices {
                let c0 = path[j - 1], c1 = path[j]
                var lo = Double.infinity, hi = -Double.infinity
                if let d = disc(c0) { lo = min(lo, d.0); hi = max(hi, d.1) }
                if let d = disc(c1) { lo = min(lo, d.0); hi = max(hi, d.1) }
                // Slab of the eraser segment: 0 ≤ (X − c0)·E ≤ |E|² and |E × (X − c0)| ≤ rho |E|.
                let ex = c1.x - c0.x, ey = c1.y - c0.y
                let el2 = ex * ex + ey * ey
                if el2 > 0 {
                    let el = el2.squareRoot()
                    var tLo = -Double.infinity, tHi = Double.infinity
                    var empty = false
                    // Linear constraint m·t + q within [lo, hi].
                    func constrain(_ m: Double, _ q: Double, _ lo: Double, _ hi: Double) {
                        if m == 0 {
                            if q < lo || q > hi { empty = true }
                            return
                        }
                        var t1 = (lo - q) / m, t2 = (hi - q) / m
                        if t1 > t2 { swap(&t1, &t2) }
                        tLo = max(tLo, t1); tHi = min(tHi, t2)
                    }
                    let ax = a.x - c0.x, ay = a.y - c0.y
                    constrain(dx * ex + dy * ey, ax * ex + ay * ey, 0, el2)
                    constrain(ex * dy - ey * dx, ex * ay - ey * ax, -rho * el, rho * el)
                    if !empty && tLo < tHi { lo = min(lo, tLo); hi = max(hi, tHi) }
                }
                if lo < hi { add(lo, hi) }
            }
        }
        guard !intervals.isEmpty else { return [] }
        intervals.sort { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }
        var merged: [(Double, Double)] = [intervals[0]]
        for iv in intervals.dropFirst() {
            if iv.0 <= merged[merged.count - 1].1 {
                if iv.1 > merged[merged.count - 1].1 { merged[merged.count - 1].1 = iv.1 }
            } else {
                merged.append(iv)
            }
        }
        return merged
    }
}
