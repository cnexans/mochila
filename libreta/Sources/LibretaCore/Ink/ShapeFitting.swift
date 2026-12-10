import Foundation

// Draw-and-hold 0.5 s (or the Formas tool) fits line, arrow, rectangle, ellipse/circle, triangle, polygon
// (deterministic geometric fitting with thresholds pinned in conformance/ink/shapes — not ML). Identical in the
// Kotlin core (`shape.*`).

public enum ShapeKind: String, CaseIterable, Sendable {
    case line, arrow, rectangle, ellipse, circle, triangle, polygon

    public var displayName: String {
        switch self {
        case .line: return "Línea"
        case .arrow: return "Flecha"
        case .rectangle: return "Rectángulo"
        case .ellipse: return "Elipse"
        case .circle: return "Círculo"
        case .triangle: return "Triángulo"
        case .polygon: return "Polígono"
        }
    }
}

/// Thresholds of the fitter (pinned by conformance; tweak only together with the fixtures).
public struct ShapeThresholds: Hashable, Sendable {
    /// Hold time before a stroke converts (ms).
    public var holdMs: Double
    /// Fit tolerance `e`. Line: mean distance ≤ e/2 × length and max ≤ e × length. Closed shapes: mean distance to
    /// the fitted outline ≤ e/2 × the shape's diagonal.
    public var maxRelativeError: Double
    /// Closed-shape detection: max gap between ends relative to the stroke length.
    public var closeGap: Double
    /// Hold detection: the pen counts as still while it stays within this distance (points) of where it stopped.
    public var holdRadius: Double
    /// Strokes whose bounding box diagonal is smaller than this (points) never convert.
    public var minSize: Double

    public init(holdMs: Double = 500, maxRelativeError: Double = 0.08, closeGap: Double = 0.15,
                holdRadius: Double = 3, minSize: Double = 8) {
        self.holdMs = holdMs; self.maxRelativeError = maxRelativeError; self.closeGap = closeGap
        self.holdRadius = holdRadius; self.minSize = minSize
    }

    public static let `default` = ShapeThresholds()
}

/// A fitted shape: its kind, parameters (stored in `StrokeStyle.shape`) and the clean stroke points replacing the
/// hand-drawn ones (pressure constant, times kept monotonic).
public struct FittedShape: Hashable, Sendable {
    public var kind: ShapeKind
    /// Kind-specific: line `{x1,y1,x2,y2}`, arrow `{x1,y1,x2,y2,head}` (tip at x2,y2; `head` = barb length),
    /// rectangle/triangle/polygon `{points:[[x,y]…]}` (rectangles may be rotated), ellipse/circle
    /// `{cx,cy,rx,ry,rotation}` (rotation in degrees, clockwise, in (−90, 90]).
    public var params: JSONValue
    public var points: [StrokePoint]

    public init(kind: ShapeKind, params: JSONValue, points: [StrokePoint]) {
        self.kind = kind; self.params = params; self.points = points
    }

    /// `StrokeShape` for `data_json.shape`.
    public var shape: StrokeShape { StrokeShape(kind: kind.rawValue, params: params) }
}

/// Shape recognition by geometric fitting.
///
/// 1. Non-finite samples are dropped; samples within 0.5 pt of the previous kept one are merged (hold jitter).
///    Fewer than 2 samples or a bounding-box diagonal D < `minSize`: no shape.
/// 2. Closed when the gap between the ends ≤ `closeGap` × stroke length (and at least 4 samples). A closed stroke
///    that is thin — its extent across its principal axis (unsnapped, from the length-weighted second moments as
///    for the ellipse) below max(`thinMinimum`, `thinRatio` × its extent along it) — is a line drawn and retraced,
///    never an ellipse or polygon: it is fitted as a **line** from the first sample to the sample farthest from it
///    (same error test as open lines), or nothing (review round 5: it became a 2 pt-tall ellipse).
/// 3. Open strokes: a **line** when the samples stay close to the chord (see `ShapeThresholds.maxRelativeError`);
///    lines within 3° of horizontal/vertical snap. Otherwise an **arrow** when the Ramer–Douglas–Peucker
///    simplification (ε = max(1, 0.05 × D)) is a straight shaft followed by exactly two barbs: the two vertices
///    after the tip farthest from it (review round 3: barbs are classified relative to the head, so short heads
///    convert), every other vertex closer to the tip than 0.15 × shaft and within 0.35 × the longest barb, barb
///    lengths in [0.08, 0.7] × shaft, each at 10°–75° from the shaft (cosines in [0.2588, 0.9848]) on opposite sides. The
///    clean arrow has a symmetric head at ±30° with the mean barb length.
/// 4. Closed strokes are fitted twice:
///    - ellipse: principal axes of the length-weighted segment midpoints (`0.5 × atan2(2Sxy, Sxx − Syy)`), center
///      and radii from the extents along those axes; error = mean radial distance / ellipse diagonal
///      (2 × hypot(rx, ry)). Axes within 8° of horizontal snap. A **circle** when min/max radius ≥ 0.8.
///    - polygon: closed RDP (ε = 0.05 × D) from the first sample and the sample farthest from it; vertices turning
///      less than 28° (cos > 0.8829) or closer than 0.08 × D to a neighbor are removed (smallest turn first);
///      corners are refined by intersecting least-squares lines of each edge's middle 60 %; error = mean distance
///      to the polygon / its bounding-box diagonal. 3 corners: **triangle**; 4 corners with every angle within
///      90° ± 20°: a (possibly rotated, snapped within 5°) **rectangle**; 4–8 corners otherwise: **polygon**.
///    The ellipse is taken when its error ≤ e/2 and the polygon fails or is not clearly better: 3–4 corners need a
///    polygon error < 0.6 × the ellipse's; 5–8 corners need < 0.2 × the ellipse's, or < 0.5 × with a corner
///    sharpness ≥ 0.55 (`cornerSharpness`: share of the stroke's turning within 4 % of the perimeter of a corner).
///    Otherwise the polygon when its error ≤ e/2.
public enum ShapeFitter {
    /// A closed stroke thinner than this (points across its principal axis) is a retraced line.
    public static let thinMinimum = 5.0
    /// … or thinner than this fraction of its length along the axis.
    public static let thinRatio = 0.04

    /// Best shape for a hand-drawn stroke, nil when no shape fits within the thresholds.
    public static func fit(_ points: [StrokePoint], thresholds: ShapeThresholds = .default) -> FittedShape? {
        let finite = points.filter { $0.x.isFinite && $0.y.isFinite }
        var pts: [Point] = []
        pts.reserveCapacity(finite.count)
        for p in finite {
            if let last = pts.last, hypot(p.x - last.x, p.y - last.y) < 0.5 { continue }
            pts.append(p.point)
        }
        guard pts.count >= 2, let bounds = Rect.bounding(pts) else { return nil }
        let diag = hypot(bounds.w, bounds.h)
        guard diag >= thresholds.minSize else { return nil }
        var length = 0.0
        for i in 1..<pts.count { length += pts[i].distance(to: pts[i - 1]) }
        let e = thresholds.maxRelativeError
        let closed = pts.count >= 4 && pts[0].distance(to: pts[pts.count - 1]) <= thresholds.closeGap * length
        var result: (ShapeKind, JSONValue)?
        if !closed {
            result = fitLine(pts, e: e) ?? fitArrow(pts, diag: diag, e: e)
        } else if let (major, minor) = principalExtents(pts), minor < max(thinMinimum, thinRatio * major) {
            var far = pts[0], best = -1.0
            for p in pts {
                let d = p.distance(to: pts[0])
                if d > best { best = d; far = p }
            }
            result = fitLine(pts, e: e, from: pts[0], to: far)
        } else {
            result = fitClosed(pts, diag: diag, e: e)
        }
        guard let (kind, params) = result else { return nil }
        let clean = cleanPoints(kind: kind, params: params, like: finite)
        guard !clean.isEmpty else { return nil }
        return FittedShape(kind: kind, params: params, points: clean)
    }

    /// Clean stroke points of a shape kind with params (used by the Formas tool while dragging): pressure absent,
    /// tilt/azimuth/time 0. Line: 2 points; arrow: shaft + head (5 points); polygons: corners closed back to the
    /// first; ellipses: N = clamp(ceil(perimeter / 3), 24, 240) samples from parameter angle 0 plus the closing
    /// sample (Ramanujan's perimeter). Malformed params: empty.
    public static func points(for kind: ShapeKind, params: JSONValue) -> [StrokePoint] {
        geometry(kind: kind, params: params).map { StrokePoint(x: $0.x, y: $0.y) }
    }

    /// True when the pen has stayed within `holdRadius` of the last sample for at least `holdMs` at time `now`
    /// (ms, the samples' time base) after drawing at least `minSize` points of ink: the draw-and-hold trigger.
    public static func holdDetected(_ points: [StrokePoint], now: Double, thresholds: ShapeThresholds = .default) -> Bool {
        guard let last = points.last, now.isFinite, points.count >= 2 else { return false }
        var j = points.count - 1
        while j > 0 && hypot(points[j - 1].x - last.x, points[j - 1].y - last.y) <= thresholds.holdRadius { j -= 1 }
        guard j > 0 else { return false }
        var moved = 0.0
        for i in 1...j { moved += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y) }
        return moved >= thresholds.minSize && now - points[j].time >= thresholds.holdMs
    }

    // MARK: Line and arrow

    /// Extents of the stroke along and across its principal axis (unsnapped; nil without length).
    static func principalExtents(_ pts: [Point]) -> (major: Double, minor: Double)? {
        let n = pts.count
        var w = 0.0, mx = 0.0, my = 0.0
        for i in 1..<n {
            let a = pts[i - 1], b = pts[i]
            let l = a.distance(to: b)
            w += l; mx += l * (a.x + b.x) / 2; my += l * (a.y + b.y) / 2
        }
        guard w > 0 else { return nil }
        mx /= w; my /= w
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for i in 1..<n {
            let a = pts[i - 1], b = pts[i]
            let l = a.distance(to: b)
            let x = (a.x + b.x) / 2 - mx, y = (a.y + b.y) / 2 - my
            sxx += l * x * x; syy += l * y * y; sxy += l * x * y
        }
        let phi = 0.5 * atan2(2 * sxy, sxx - syy)
        let ux = cos(phi), uy = sin(phi)
        var ulo = Double.infinity, uhi = -Double.infinity, vlo = Double.infinity, vhi = -Double.infinity
        for p in pts {
            let u = p.x * ux + p.y * uy, v = -p.x * uy + p.y * ux
            ulo = min(ulo, u); uhi = max(uhi, u); vlo = min(vlo, v); vhi = max(vhi, v)
        }
        let a = uhi - ulo, b = vhi - vlo
        return (max(a, b), min(a, b))
    }

    static func fitLine(_ pts: [Point], e: Double) -> (ShapeKind, JSONValue)? {
        fitLine(pts, e: e, from: pts[0], to: pts[pts.count - 1])
    }

    /// A line from `a` to `b` when every sample stays near that segment.
    static func fitLine(_ pts: [Point], e: Double, from a: Point, to b: Point) -> (ShapeKind, JSONValue)? {
        let chord = a.distance(to: b)
        guard chord > 0 else { return nil }
        var sum = 0.0, worst = 0.0
        for p in pts {
            let d = InkMath.segmentDistanceSquared(p.x, p.y, a.x, a.y, b.x, b.y).squareRoot()
            sum += d
            if d > worst { worst = d }
        }
        guard sum / Double(pts.count) <= e / 2 * chord, worst <= e * chord else { return nil }
        var end = b
        // Snap to horizontal / vertical within 3° (tan 3° = 0.05240777928304121).
        let dx = b.x - a.x, dy = b.y - a.y
        if abs(dy) <= abs(dx) * 0.05240777928304121 { end = Point(a.x + (dx < 0 ? -chord : chord), a.y) }
        else if abs(dx) <= abs(dy) * 0.05240777928304121 { end = Point(a.x, a.y + (dy < 0 ? -chord : chord)) }
        return (.line, .object(["x1": .number(a.x), "y1": .number(a.y), "x2": .number(end.x), "y2": .number(end.y)]))
    }

    static func fitArrow(_ pts: [Point], diag: Double, e: Double) -> (ShapeKind, JSONValue)? {
        let idx = rdp(pts, 0, pts.count - 1, epsilon: max(1, 0.05 * diag))
        guard idx.count >= 4 else { return nil }
        let start = pts[idx[0]], tip = pts[idx[1]]
        let shaft = start.distance(to: tip)
        guard shaft > 0 else { return nil }
        // The shaft must be straight.
        for i in idx[0]...idx[1] {
            let p = pts[i]
            let d = InkMath.segmentDistanceSquared(p.x, p.y, start.x, start.y, tip.x, tip.y).squareRoot()
            if d > e * shaft { return nil }
        }
        // Barbs: the two vertices after the tip farthest from it (in stroke order; ties keep the earlier vertex).
        // Every other vertex stays near the tip: within 15 % of the shaft and 35 % of the longest barb.
        let after = (2..<idx.count).map { pts[idx[$0]] }
        guard after.count >= 2 else { return nil }
        let ranked = after.indices.sorted {
            let a = after[$0].distance(to: tip), b = after[$1].distance(to: tip)
            return a != b ? a > b : $0 < $1
        }
        let pair = ranked.prefix(2).sorted()
        let barbs = [after[pair[0]], after[pair[1]]]
        let l1 = barbs[0].distance(to: tip), l2 = barbs[1].distance(to: tip)
        let longest = max(l1, l2)
        for k in ranked.dropFirst(2) {
            let d = after[k].distance(to: tip)
            if d >= 0.15 * shaft || d > 0.35 * longest { return nil }
        }
        for l in [l1, l2] where l < 0.08 * shaft || l > 0.7 * shaft { return nil }
        let bx = (start.x - tip.x) / shaft, by = (start.y - tip.y) / shaft
        var sides: [Double] = []
        for (v, l) in [(barbs[0], l1), (barbs[1], l2)] {
            let vx = (v.x - tip.x) / l, vy = (v.y - tip.y) / l
            let c = vx * bx + vy * by
            guard c >= 0.25881904510252074, c <= 0.984807753012208 else { return nil }
            sides.append(bx * vy - by * vx)
        }
        guard sides[0] * sides[1] < 0 else { return nil }
        let head = (l1 + l2) / 2
        return (.arrow, .object(["x1": .number(start.x), "y1": .number(start.y), "x2": .number(tip.x),
                                 "y2": .number(tip.y), "head": .number(head)]))
    }

    // MARK: Closed shapes

    static func fitClosed(_ pts: [Point], diag: Double, e: Double) -> (ShapeKind, JSONValue)? {
        let ellipse = fitEllipse(pts)
        let polygon = fitPolygon(pts, diag: diag)
        let limit = e / 2
        let ellOK = ellipse.map { $0.error <= limit } ?? false
        let polyOK = polygon.map { $0.error <= limit } ?? false
        // A rectangle with rounded corners: its polygon has extra corners (or none fits) but its straight sides
        // still run along four perpendicular directions (`roundedRectangle`).
        if polygon.map({ $0.corners.count > 4 }) ?? true, let rr = roundedRectangle(pts), rr.error <= limit,
           !(ellOK && ellipse!.error <= rr.error) {
            return (.rectangle, .object(["points": .array(rr.corners.map { .array([.number($0.x), .number($0.y)]) })]))
        }
        if let el = ellipse, ellOK {
            var takeEllipse = true
            if let pg = polygon, polyOK {
                // Polygons with many corners follow any wobbly curve: they must beat the ellipse by far, or turn at
                // their corners and beat it clearly.
                if pg.corners.count > 4 {
                    let polygonWins = pg.error * 5 < el.error || (pg.sharpness >= 0.55 && pg.error * 2 < el.error)
                    takeEllipse = !polygonWins
                } else {
                    takeEllipse = pg.error >= 0.6 * el.error
                }
            }
            if takeEllipse { return ellipseParams(el) }
        }
        if let pg = polygon, polyOK { return polygonParams(pg) }
        return nil
    }

    struct EllipseFit { var cx, cy, rx, ry, rotation: Double; var error: Double }
    struct PolygonFit { var corners: [Point]; var error: Double; var sharpness: Double }

    /// Share of the stroke's total turning that happens within 4 % of the perimeter of a polygon corner (the stroke
    /// resampled at 128 points by arc length, tangents over ±2 samples). Hand-drawn polygons turn at their corners
    /// (≈ 0.9); ellipses turn everywhere.
    static func cornerSharpness(_ pts: [Point], corners: [Point]) -> Double {
        let m = 128
        guard let res = resampledClosed(pts, count: m) else { return 0 }
        var turn = [Double](repeating: 0, count: m)
        var sum = 0.0
        for k in 0..<m {
            let a = res[(k + m - 2) % m], b = res[(k + 2) % m], c = res[(k + 3) % m], d = res[(k + m - 1) % m]
            let t1x = b.x - a.x, t1y = b.y - a.y, t2x = c.x - d.x, t2y = c.y - d.y
            turn[k] = abs(atan2(t1x * t2y - t1y * t2x, t1x * t2x + t1y * t2y))
            sum += turn[k]
        }
        guard sum > 0 else { return 0 }
        var near = [Bool](repeating: false, count: m)
        let w = Int(Double(m) * 0.04)
        for c in corners {
            var best = 0, bestD = Double.infinity
            for k in 0..<m {
                let d = res[k].distance(to: c)
                if d < bestD { bestD = d; best = k }
            }
            for o in -w...w { near[(best + o + m) % m] = true }
        }
        var inside = 0.0
        for k in 0..<m where near[k] { inside += turn[k] }
        return inside / sum
    }

    /// The closed stroke resampled at `count` points evenly spaced by arc length, from the first sample (nil when it
    /// has no length).
    static func resampledClosed(_ pts: [Point], count m: Int) -> [Point]? {
        let n = pts.count
        guard n >= 2 else { return nil }
        var cum = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { cum[i + 1] = cum[i] + pts[i].distance(to: pts[(i + 1) % n]) }
        let total = cum[n]
        guard total > 0 else { return nil }
        var res: [Point] = []
        res.reserveCapacity(m)
        var seg = 0
        for k in 0..<m {
            let s = total * Double(k) / Double(m)
            while seg < n - 1 && cum[seg + 1] < s { seg += 1 }
            let l = cum[seg + 1] - cum[seg]
            let f = l > 0 ? (s - cum[seg]) / l : 0
            let a = pts[seg], b = pts[(seg + 1) % n]
            res.append(Point(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f))
        }
        return res
    }

    /// A rectangle drawn with rounded corners (2026-12-09, review round 2): the closed stroke resampled at 128
    /// points; the sides' orientation θ = ¼ atan2 of the length-weighted sums of sin 4φ / cos 4φ over the segment
    /// directions φ (perpendicular sides add up, arcs and the slanted edges of other polygons cancel), which must
    /// carry ≥ 25 % of the length. In the frame rotated by θ, each of the four sides is the mean offset of the
    /// segments running within 15° of it on its side of the center; each side needs ≥ 3 such segments spanning
    /// ≥ 25 % of its length (a house, a hexagon or a stadium fail). The corners go in drawing order from the one
    /// nearest the first sample, cleaned by `rectangle` (snapping within 5°); error = mean distance of the samples
    /// to that rectangle / its diagonal.
    static func roundedRectangle(_ pts: [Point]) -> (corners: [Point], error: Double)? {
        let m = 128
        guard let res = resampledClosed(pts, count: m) else { return nil }
        var sc = 0.0, ss = 0.0, total = 0.0
        var dirs: [(ux: Double, uy: Double, l: Double)] = []
        for k in 0..<m {
            let a = res[k], b = res[(k + 1) % m]
            let l = a.distance(to: b)
            guard l > 0 else { dirs.append((1, 0, 0)); continue }
            let ux = (b.x - a.x) / l, uy = (b.y - a.y) / l
            let c2 = ux * ux - uy * uy, s2 = 2 * ux * uy
            sc += l * (c2 * c2 - s2 * s2); ss += l * (2 * s2 * c2)
            total += l
            dirs.append((ux, uy, l))
        }
        guard total > 0, hypot(sc, ss) >= 0.25 * total else { return nil }
        let theta = 0.25 * atan2(ss, sc)
        let ex = cos(theta), ey = sin(theta)
        var mx = 0.0, my = 0.0
        for p in res { mx += p.x; my += p.y }
        mx /= Double(m); my /= Double(m)
        // Sides: 0 = +u, 1 = +v, 2 = −u, 3 = −v (offsets along the normal; spans along the side).
        var sum = [Double](repeating: 0, count: 4), count = [Int](repeating: 0, count: 4)
        var lo = [Double](repeating: .infinity, count: 4), hi = [Double](repeating: -.infinity, count: 4)
        let cos15 = 0.9659258262890683
        for k in 0..<m where dirs[k].l > 0 {
            let a = res[k], b = res[(k + 1) % m]
            let px = (a.x + b.x) / 2 - mx, py = (a.y + b.y) / 2 - my
            let u = px * ex + py * ey, v = -px * ey + py * ex
            let du = dirs[k].ux * ex + dirs[k].uy * ey
            let side: Int
            let along: Double
            if abs(du) >= cos15 {
                side = v >= 0 ? 1 : 3; along = u              // runs along u: a ±v side
                sum[side] += v
            } else if abs(du) <= 0.25881904510252074 {        // sin 15°: runs along v: a ±u side
                side = u >= 0 ? 0 : 2; along = v
                sum[side] += u
            } else {
                continue
            }
            count[side] += 1
            lo[side] = min(lo[side], along); hi[side] = max(hi[side], along)
        }
        guard count.allSatisfy({ $0 >= 3 }) else { return nil }
        let uPlus = sum[0] / Double(count[0]), vPlus = sum[1] / Double(count[1])
        let uMinus = sum[2] / Double(count[2]), vMinus = sum[3] / Double(count[3])
        let width = uPlus - uMinus, height = vPlus - vMinus
        guard width > 0, height > 0,
              hi[1] - lo[1] >= 0.25 * width, hi[3] - lo[3] >= 0.25 * width,
              hi[0] - lo[0] >= 0.25 * height, hi[2] - lo[2] >= 0.25 * height else { return nil }
        // Corners counter-clockwise in the rotated frame (+u+v, −u+v, −u−v, +u−v), then in drawing order.
        let frame: [(Double, Double)] = [(uPlus, vPlus), (uMinus, vPlus), (uMinus, vMinus), (uPlus, vMinus)]
        var corners = frame.map { Point(mx + $0.0 * ex - $0.1 * ey, my + $0.0 * ey + $0.1 * ex) }
        var area = 0.0
        for k in 0..<m {
            let a = res[k], b = res[(k + 1) % m]
            area += a.x * b.y - b.x * a.y
        }
        // The frame's corners turn positively (y down: clockwise on screen); a stroke drawn the other way reverses.
        if area < 0 { corners.reverse() }
        var first = 0
        for j in 1..<4 where corners[j].distance(to: pts[0]) < corners[first].distance(to: pts[0]) { first = j }
        corners = Array(corners[first...] + corners[..<first])
        guard let rect = rectangle(corners), let pb = Rect.bounding(rect) else { return nil }
        let pdiag = hypot(pb.w, pb.h)
        guard pdiag > 0 else { return nil }
        var err = 0.0
        for p in pts {
            var best = Double.infinity
            for j in 0..<4 {
                let a = rect[j], b = rect[(j + 1) % 4]
                best = min(best, InkMath.segmentDistanceSquared(p.x, p.y, a.x, a.y, b.x, b.y))
            }
            err += best.squareRoot()
        }
        return (rect, err / Double(pts.count) / pdiag)
    }

    static func fitEllipse(_ pts: [Point]) -> EllipseFit? {
        let n = pts.count
        var w = 0.0, mx = 0.0, my = 0.0
        for i in 0..<n {
            let a = pts[i], b = pts[(i + 1) % n]
            let l = a.distance(to: b)
            w += l; mx += l * (a.x + b.x) / 2; my += l * (a.y + b.y) / 2
        }
        guard w > 0 else { return nil }
        mx /= w; my /= w
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for i in 0..<n {
            let a = pts[i], b = pts[(i + 1) % n]
            let l = a.distance(to: b)
            let x = (a.x + b.x) / 2 - mx, y = (a.y + b.y) / 2 - my
            sxx += l * x * x; syy += l * y * y; sxy += l * x * y
        }
        var phi = 0.5 * atan2(2 * sxy, sxx - syy)
        var ux = cos(phi), uy = sin(phi)
        // Snap axes within 8° of horizontal / vertical.
        let snap = 8 * Double.pi / 180
        if abs(phi) <= snap { phi = 0; ux = 1; uy = 0 }
        else if abs(abs(phi) - Double.pi / 2) <= snap { phi = 0; ux = 1; uy = 0 }
        var ulo = Double.infinity, uhi = -Double.infinity, vlo = Double.infinity, vhi = -Double.infinity
        for p in pts {
            let dx = p.x - mx, dy = p.y - my
            let u = dx * ux + dy * uy, v = -dx * uy + dy * ux
            ulo = min(ulo, u); uhi = max(uhi, u); vlo = min(vlo, v); vhi = max(vhi, v)
        }
        let rx = (uhi - ulo) / 2, ry = (vhi - vlo) / 2
        guard rx > 0, ry > 0 else { return nil }
        let cu = (uhi + ulo) / 2, cv = (vhi + vlo) / 2
        let cx = mx + cu * ux - cv * uy, cy = my + cu * uy + cv * ux
        var sum = 0.0
        for p in pts {
            let dx = p.x - cx, dy = p.y - cy
            let u = dx * ux + dy * uy, v = -dx * uy + dy * ux
            let rho = ((u / rx) * (u / rx) + (v / ry) * (v / ry)).squareRoot()
            let dist = hypot(u, v)
            sum += rho > 0 ? abs(1 - 1 / rho) * dist : min(rx, ry)
        }
        let error = sum / Double(pts.count) / (2 * hypot(rx, ry))
        return EllipseFit(cx: cx, cy: cy, rx: rx, ry: ry, rotation: phi * 180 / Double.pi, error: error)
    }

    static func ellipseParams(_ el: EllipseFit) -> (ShapeKind, JSONValue) {
        let ratio = min(el.rx, el.ry) / max(el.rx, el.ry)
        if ratio >= 0.8 {
            let r = (el.rx + el.ry) / 2
            return (.circle, .object(["cx": .number(el.cx), "cy": .number(el.cy), "rx": .number(r), "ry": .number(r),
                                      "rotation": .number(0)]))
        }
        var rot = el.rotation
        if rot <= -90 { rot += 180 } else if rot > 90 { rot -= 180 }
        return (.ellipse, .object(["cx": .number(el.cx), "cy": .number(el.cy), "rx": .number(el.rx), "ry": .number(el.ry),
                                   "rotation": .number(rot)]))
    }

    static func fitPolygon(_ pts: [Point], diag: Double) -> PolygonFit? {
        let n = pts.count
        guard n >= 4 else { return nil }
        var far = 0, farD = -1.0
        for i in 0..<n {
            let d = pts[i].distance(to: pts[0])
            if d > farD { farD = d; far = i }
        }
        guard far > 0 else { return nil }
        let eps = 0.05 * diag
        var verts = rdp(pts, 0, far, epsilon: eps)
        let second = rdp(pts, far, n - 1, epsilon: eps)
        verts.append(contentsOf: second.dropFirst())
        // The last sample closes the shape: drop it (the first vertex stands for both).
        if verts.count > 1 { verts.removeLast() }
        // Remove nearly straight vertices and near-duplicate ones, smallest turn first.
        let cosStraight = 0.882947592858927 // cos 28°
        let minEdge = 0.08 * diag
        while verts.count > 3 {
            var worst = -1, worstCos = -2.0
            for j in 0..<verts.count {
                let a = pts[verts[(j + verts.count - 1) % verts.count]], b = pts[verts[j]], c = pts[verts[(j + 1) % verts.count]]
                let l1 = a.distance(to: b), l2 = b.distance(to: c)
                var cosTurn = 1.0
                if l1 > 0 && l2 > 0 { cosTurn = ((b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y)) / (l1 * l2) }
                let short = l1 < minEdge || l2 < minEdge
                let removable = cosTurn > cosStraight || short
                // Prefer the straightest removable vertex (short edges count as straight as their turn allows).
                if removable && cosTurn > worstCos { worstCos = cosTurn; worst = j }
            }
            if worst < 0 { break }
            verts.remove(at: worst)
        }
        let k = verts.count
        guard k >= 3, k <= 8 else { return nil }
        // Refine corners: intersect least-squares lines of consecutive edges.
        var lines: [(px: Double, py: Double, dx: Double, dy: Double)] = []
        for j in 0..<k {
            let i0 = verts[j], i1 = verts[(j + 1) % k]
            var idx: [Int] = []
            var i = i0
            while true {
                idx.append(i)
                if i == i1 { break }
                i = (i + 1) % n
                if idx.count > n { break }
            }
            let m = idx.count
            let trim = Int(Double(m) * 0.2)
            let sel = m - 2 * trim >= 2 ? Array(idx[trim..<(m - trim)]) : idx
            var cx = 0.0, cy = 0.0
            for t in sel { cx += pts[t].x; cy += pts[t].y }
            cx /= Double(sel.count); cy /= Double(sel.count)
            var sxx = 0.0, syy = 0.0, sxy = 0.0
            for t in sel {
                let x = pts[t].x - cx, y = pts[t].y - cy
                sxx += x * x; syy += y * y; sxy += x * y
            }
            let ang = 0.5 * atan2(2 * sxy, sxx - syy)
            var dx = cos(ang), dy = sin(ang)
            // Orient along the edge.
            let ex = pts[i1].x - pts[i0].x, ey = pts[i1].y - pts[i0].y
            if dx * ex + dy * ey < 0 { dx = -dx; dy = -dy }
            lines.append((cx, cy, dx, dy))
        }
        var corners: [Point] = []
        for j in 0..<k {
            let l1 = lines[(j + k - 1) % k], l2 = lines[j]
            let raw = pts[verts[j]]
            let cr = l1.dx * l2.dy - l1.dy * l2.dx
            var corner = raw
            if abs(cr) >= 0.17364817766693033 { // sin 10°
                let t = ((l2.px - l1.px) * l2.dy - (l2.py - l1.py) * l2.dx) / cr
                let q = Point(l1.px + l1.dx * t, l1.py + l1.dy * t)
                if q.distance(to: raw) <= 0.15 * diag { corner = q }
            }
            corners.append(corner)
        }
        guard let pb = Rect.bounding(corners) else { return nil }
        let pdiag = hypot(pb.w, pb.h)
        guard pdiag > 0 else { return nil }
        var sum = 0.0
        for p in pts {
            var best = Double.infinity
            for j in 0..<k {
                let a = corners[j], b = corners[(j + 1) % k]
                best = min(best, InkMath.segmentDistanceSquared(p.x, p.y, a.x, a.y, b.x, b.y))
            }
            sum += best.squareRoot()
        }
        return PolygonFit(corners: corners, error: sum / Double(n) / pdiag, sharpness: cornerSharpness(pts, corners: corners))
    }

    static func polygonParams(_ pg: PolygonFit) -> (ShapeKind, JSONValue) {
        var corners = pg.corners
        var kind: ShapeKind = corners.count == 3 ? .triangle : .polygon
        if corners.count == 4, let rect = rectangle(corners) {
            corners = rect
            kind = .rectangle
        }
        return (kind, .object(["points": .array(corners.map { .array([.number($0.x), .number($0.y)]) })]))
    }

    /// A clean (rotated) rectangle for 4 corners whose angles are all within 90° ± 20°, same start and orientation.
    static func rectangle(_ c: [Point]) -> [Point]? {
        var sc = 0.0, ss = 0.0
        for j in 0..<4 {
            let a = c[(j + 3) % 4], b = c[j], d = c[(j + 1) % 4]
            let l1 = a.distance(to: b), l2 = b.distance(to: d)
            guard l1 > 0, l2 > 0 else { return nil }
            let cosA = ((a.x - b.x) * (d.x - b.x) + (a.y - b.y) * (d.y - b.y)) / (l1 * l2)
            guard abs(cosA) <= 0.3420201433256687 else { return nil } // sin 20°
            // Edge direction b→d, quadrupled angle by double-angle formulas (no extra trig).
            let ux = (d.x - b.x) / l2, uy = (d.y - b.y) / l2
            let c2 = ux * ux - uy * uy, s2 = 2 * ux * uy
            let c4 = c2 * c2 - s2 * s2, s4 = 2 * s2 * c2
            sc += l2 * c4; ss += l2 * s4
        }
        var theta = 0.25 * atan2(ss, sc)
        if abs(theta) <= 5 * Double.pi / 180 { theta = 0 }
        let ux = cos(theta), uy = sin(theta)
        let mx = (c[0].x + c[1].x + c[2].x + c[3].x) / 4, my = (c[0].y + c[1].y + c[2].y + c[3].y) / 4
        var us: [Double] = [], vs: [Double] = []
        for p in c {
            let dx = p.x - mx, dy = p.y - my
            us.append(dx * ux + dy * uy); vs.append(-dx * uy + dy * ux)
        }
        let su = us.sorted(), sv = vs.sorted()
        let ulo = (su[0] + su[1]) / 2, uhi = (su[2] + su[3]) / 2
        let vlo = (sv[0] + sv[1]) / 2, vhi = (sv[2] + sv[3]) / 2
        // Snap every drawn corner to the nearest rectangle corner (keeps start and drawing direction).
        return (0..<4).map { j in
            let u = us[j] - ulo < uhi - us[j] ? ulo : uhi
            let v = vs[j] - vlo < vhi - vs[j] ? vlo : vhi
            return Point(mx + u * ux - v * uy, my + u * uy + v * ux)
        }
    }

    // MARK: Clean geometry

    static func number(_ params: JSONValue, _ key: String) -> Double? {
        guard let v = params[key]?.doubleValue, v.isFinite else { return nil }
        return v
    }

    static func pointList(_ params: JSONValue) -> [Point]? {
        guard let arr = params["points"]?.arrayValue else { return nil }
        var out: [Point] = []
        for item in arr {
            guard let a = item.arrayValue, a.count == 2, let x = a[0].doubleValue, let y = a[1].doubleValue,
                  x.isFinite, y.isFinite else { return nil }
            out.append(Point(x, y))
        }
        return out
    }

    /// Clean geometry (positions only) of a shape.
    static func geometry(kind: ShapeKind, params: JSONValue) -> [Point] {
        switch kind {
        case .line, .arrow:
            guard let x1 = number(params, "x1"), let y1 = number(params, "y1"), let x2 = number(params, "x2"),
                  let y2 = number(params, "y2") else { return [] }
            let a = Point(x1, y1), b = Point(x2, y2)
            guard kind == .arrow else { return [a, b] }
            let len = a.distance(to: b)
            guard len > 0 else { return [a, b] }
            let head = number(params, "head") ?? min(0.25 * len, 24)
            let bx = (x1 - x2) / len * head, by = (y1 - y2) / len * head
            // ±30°: cos 30° = 0.8660254037844387, sin 30° = 0.5.
            let c = 0.8660254037844387, s = 0.5
            let p1 = Point(x2 + bx * c - by * s, y2 + bx * s + by * c)
            let p2 = Point(x2 + bx * c + by * s, y2 - bx * s + by * c)
            return [a, b, p1, b, p2]
        case .rectangle, .triangle, .polygon:
            guard let pts = pointList(params), pts.count >= 2 else { return [] }
            return pts + [pts[0]]
        case .ellipse, .circle:
            guard let cx = number(params, "cx"), let cy = number(params, "cy"), let rx = number(params, "rx"),
                  let ry = number(params, "ry"), rx >= 0, ry >= 0 else { return [] }
            let rot = (number(params, "rotation") ?? 0) * Double.pi / 180
            let h = ((3 * rx + ry) * (rx + 3 * ry)).squareRoot()
            let perimeter = Double.pi * (3 * (rx + ry) - h)
            let n = Int(InkMath.clamp((perimeter / 3).rounded(.up), 24, 240))
            let cr = cos(rot), sr = sin(rot)
            var out: [Point] = []
            out.reserveCapacity(n + 1)
            for j in 0...n {
                let t = 2 * Double.pi * Double(j % n) / Double(n)
                let ex = rx * cos(t), ey = ry * sin(t)
                out.append(Point(cx + ex * cr - ey * sr, cy + ex * sr + ey * cr))
            }
            return out
        }
    }

    /// Clean points with the hand-drawn stroke's attributes: mean pressure (absent when any sample lacks it), mean
    /// tilt, the first azimuth, times spread by arc length from the first to the last sample's time.
    static func cleanPoints(kind: ShapeKind, params: JSONValue, like original: [StrokePoint]) -> [StrokePoint] {
        let geo = geometry(kind: kind, params: params)
        guard let first = original.first, let last = original.last, !geo.isEmpty else { return [] }
        var pressure: Double? = 0
        var tilt = 0.0
        for p in original {
            if let pr = pressure, let v = p.pressure { pressure = pr + v } else { pressure = nil }
            tilt += p.tilt
        }
        let n = Double(original.count)
        if let pr = pressure { pressure = pr / n }
        tilt /= n
        var cum = [Double](repeating: 0, count: geo.count)
        if geo.count > 1 { for i in 1..<geo.count { cum[i] = cum[i - 1] + geo[i].distance(to: geo[i - 1]) } }
        let total = cum[geo.count - 1]
        let t0 = first.time, t1 = max(last.time, first.time)
        return geo.enumerated().map { i, g in
            let f = total > 0 ? cum[i] / total : 0
            return StrokePoint(x: g.x, y: g.y, pressure: pressure, tilt: tilt, azimuth: first.azimuth, time: t0 + (t1 - t0) * f)
        }
    }

    /// A stored shape's params moved by a lasso transform (nil = unknown kind or malformed params: drop the shape).
    public static func transformed(_ shape: StrokeShape, by t: AffineTransform) -> StrokeShape? {
        guard let kind = ShapeKind(rawValue: shape.kind) else { return nil }
        let p = shape.params
        switch kind {
        case .line, .arrow:
            guard let x1 = number(p, "x1"), let y1 = number(p, "y1"), let x2 = number(p, "x2"), let y2 = number(p, "y2") else { return nil }
            let a = t.apply(Point(x1, y1)), b = t.apply(Point(x2, y2))
            var o: [String: JSONValue] = ["x1": .number(a.x), "y1": .number(a.y), "x2": .number(b.x), "y2": .number(b.y)]
            if let head = number(p, "head") { o["head"] = .number(head * t.scaleFactor) }
            return StrokeShape(kind: kind.rawValue, params: .object(o))
        case .rectangle, .triangle, .polygon:
            guard let pts = pointList(p) else { return nil }
            return StrokeShape(kind: kind.rawValue, params: .object(["points": .array(pts.map { q in
                let m = t.apply(q)
                return .array([.number(m.x), .number(m.y)])
            })]))
        case .ellipse, .circle:
            guard let cx = number(p, "cx"), let cy = number(p, "cy"), let rx = number(p, "rx"), let ry = number(p, "ry") else { return nil }
            let c = t.apply(Point(cx, cy))
            let (sx, sy) = Lasso.axisScales(t)
            var rot = InkMath.normalizeDegrees((number(p, "rotation") ?? 0) + Lasso.rotationDegrees(t))
            if rot > 180 { rot -= 360 }
            if rot <= -90 { rot += 180 } else if rot > 90 { rot -= 180 }
            let nrx = rx * sx, nry = ry * sy
            let k: ShapeKind = kind == .circle && abs(nrx - nry) > 1e-9 * max(nrx, nry) ? .ellipse : kind
            return StrokeShape(kind: k.rawValue, params: .object(["cx": .number(c.x), "cy": .number(c.y), "rx": .number(nrx),
                                                                 "ry": .number(nry), "rotation": .number(rot)]))
        }
    }

    // MARK: Ramer–Douglas–Peucker

    /// Indices kept by RDP between `from` and `to` (both included), iterative.
    static func rdp(_ pts: [Point], _ from: Int, _ to: Int, epsilon: Double) -> [Int] {
        guard to > from else { return [from] }
        var keep = [Bool](repeating: false, count: to - from + 1)
        keep[0] = true; keep[to - from] = true
        var stack: [(Int, Int)] = [(from, to)]
        let eps2 = epsilon * epsilon
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            var best = -1.0, bi = -1
            for i in (a + 1)..<b {
                let d = InkMath.segmentDistanceSquared(pts[i].x, pts[i].y, pts[a].x, pts[a].y, pts[b].x, pts[b].y)
                if d > best { best = d; bi = i }
            }
            if best > eps2 {
                keep[bi - from] = true
                stack.append((a, bi)); stack.append((bi, b))
            }
        }
        return keep.enumerated().compactMap { $0.element ? $0.offset + from : nil }
    }
}
