import Foundation

// Small deterministic geometry helpers of the Ink part of the core. Everything is plain IEEE double arithmetic in a
// fixed evaluation order (plus sqrt / hypot / atan2 / sin / cos where noted) so the Kotlin port computes the same
// doubles; keep the operation order when porting.

enum InkMath {
    /// Rounds half away from zero to 0.01 (conformance output of geometry).
    @inline(__always)
    static func round2(_ v: Double) -> Double {
        guard v.isFinite else { return v }
        let r = (abs(v) * 100 + 0.5).rounded(.down) / 100
        return v < 0 ? -r : r
    }

    @inline(__always)
    static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { v < lo ? lo : (v > hi ? hi : v) }

    /// Hermite smoothstep of `t` clamped to 0…1.
    @inline(__always)
    static func smoothstep(_ t: Double) -> Double {
        let c = clamp(t, 0, 1)
        return c * c * (3 - 2 * c)
    }

    /// Squared distance from `p` to the segment `a`–`b` (a point when `a == b`).
    @inline(__always)
    static func segmentDistanceSquared(_ px: Double, _ py: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Double {
        let dx = bx - ax, dy = by - ay
        let len2 = dx * dx + dy * dy
        var t = 0.0
        if len2 > 0 {
            t = ((px - ax) * dx + (py - ay) * dy) / len2
            t = clamp(t, 0, 1)
        }
        let qx = ax + t * dx - px, qy = ay + t * dy - py
        return qx * qx + qy * qy
    }

    /// Sign of the cross product (b − a) × (c − a): > 0, < 0 or 0.
    @inline(__always)
    static func orient(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ cx: Double, _ cy: Double) -> Double {
        (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
    }

    /// True when the closed segments a1–a2 and b1–b2 intersect (touching counts).
    static func segmentsIntersect(_ a1: Point, _ a2: Point, _ b1: Point, _ b2: Point) -> Bool {
        let d1 = orient(b1.x, b1.y, b2.x, b2.y, a1.x, a1.y)
        let d2 = orient(b1.x, b1.y, b2.x, b2.y, a2.x, a2.y)
        let d3 = orient(a1.x, a1.y, a2.x, a2.y, b1.x, b1.y)
        let d4 = orient(a1.x, a1.y, a2.x, a2.y, b2.x, b2.y)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { return true }
        func onSegment(_ p: Point, _ q: Point, _ r: Point) -> Bool {
            min(p.x, q.x) <= r.x && r.x <= max(p.x, q.x) && min(p.y, q.y) <= r.y && r.y <= max(p.y, q.y)
        }
        if d1 == 0 && onSegment(b1, b2, a1) { return true }
        if d2 == 0 && onSegment(b1, b2, a2) { return true }
        if d3 == 0 && onSegment(a1, a2, b1) { return true }
        if d4 == 0 && onSegment(a1, a2, b2) { return true }
        return false
    }

    /// Squared distance between the segments a1–a2 and b1–b2 (0 when they intersect).
    static func segmentSegmentDistanceSquared(_ a1: Point, _ a2: Point, _ b1: Point, _ b2: Point) -> Double {
        if segmentsIntersect(a1, a2, b1, b2) { return 0 }
        let d1 = segmentDistanceSquared(a1.x, a1.y, b1.x, b1.y, b2.x, b2.y)
        let d2 = segmentDistanceSquared(a2.x, a2.y, b1.x, b1.y, b2.x, b2.y)
        let d3 = segmentDistanceSquared(b1.x, b1.y, a1.x, a1.y, a2.x, a2.y)
        let d4 = segmentDistanceSquared(b2.x, b2.y, a1.x, a1.y, a2.x, a2.y)
        return min(min(d1, d2), min(d3, d4))
    }

    /// Even-odd point-in-polygon test (the polygon is implicitly closed). Fewer than 3 vertices: false.
    static func pointInPolygon(_ px: Double, _ py: Double, _ poly: [Point]) -> Bool {
        let n = poly.count
        guard n >= 3 else { return false }
        var inside = false
        var j = n - 1
        for i in 0..<n {
            let a = poly[i], b = poly[j]
            if (a.y > py) != (b.y > py) {
                let xCross = (b.x - a.x) * (py - a.y) / (b.y - a.y) + a.x
                if px < xCross { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Signed area of a polygon (shoelace; positive when clockwise on screen, y down).
    static func signedArea(_ poly: [Point]) -> Double {
        let n = poly.count
        guard n >= 3 else { return 0 }
        var s = 0.0
        var j = n - 1
        for i in 0..<n {
            s += poly[j].x * poly[i].y - poly[i].x * poly[j].y
            j = i
        }
        return s / 2
    }

    /// `subject` clipped by the convex polygon `clip` (Sutherland–Hodgman). `clip` may have either orientation.
    static func clip(_ subject: [Point], toConvex clip: [Point]) -> [Point] {
        guard clip.count >= 3, subject.count >= 3 else { return [] }
        let orientation: Double = signedArea(clip) >= 0 ? 1 : -1
        var output = subject
        var j = clip.count - 1
        for i in 0..<clip.count {
            let a = clip[j], b = clip[i]
            j = i
            let input = output
            output = []
            guard let last = input.last else { break }
            func inside(_ p: Point) -> Bool { orient(a.x, a.y, b.x, b.y, p.x, p.y) * orientation >= 0 }
            func intersection(_ p: Point, _ q: Point) -> Point {
                let d1 = orient(a.x, a.y, b.x, b.y, p.x, p.y)
                let d2 = orient(a.x, a.y, b.x, b.y, q.x, q.y)
                let t = d1 / (d1 - d2)
                return Point(p.x + (q.x - p.x) * t, p.y + (q.y - p.y) * t)
            }
            var prev = last
            for cur in input {
                let curIn = inside(cur), prevIn = inside(prev)
                if curIn {
                    if !prevIn { output.append(intersection(prev, cur)) }
                    output.append(cur)
                } else if prevIn {
                    output.append(intersection(prev, cur))
                }
                prev = cur
            }
        }
        return output
    }

    /// Normalizes degrees to [0, 360).
    static func normalizeDegrees(_ a: Double) -> Double {
        guard a.isFinite else { return 0 }
        var n = a.truncatingRemainder(dividingBy: 360)
        if n < 0 { n += 360 }
        if n >= 360 { n -= 360 }
        return n
    }

    /// Linear interpolation of two samples at `t` (azimuth along the shorter arc; pressure nil when either is nil).
    static func interpolate(_ a: StrokePoint, _ b: StrokePoint, _ t: Double) -> StrokePoint {
        var pressure: Double?
        if let pa = a.pressure, let pb = b.pressure { pressure = pa + (pb - pa) * t }
        var d = b.azimuth - a.azimuth
        if d > 180 { d -= 360 } else if d <= -180 { d += 360 }
        return StrokePoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, pressure: pressure,
                           tilt: a.tilt + (b.tilt - a.tilt) * t, azimuth: normalizeDegrees(a.azimuth + d * t),
                           time: a.time + (b.time - a.time) * t)
    }

    /// Length of the polyline through the points.
    static func length(_ points: [StrokePoint]) -> Double {
        var l = 0.0
        if points.count < 2 { return 0 }
        for i in 1..<points.count { l += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y) }
        return l
    }
}

/// Accumulates a bounding box.
extension InkMath {
    /// √(dx² + dy²) from correctly rounded IEEE operations only, so both cores get the same bits (`hypot` may differ
    /// in the last bit between Darwin and the JVM, which flipped a sample-merging decision of a highlighter in review
    /// round 4). Ink coordinates are bounded (|v| ≤ 1e6), so the squares never overflow.
    @inline(__always)
    static func length(_ dx: Double, _ dy: Double) -> Double { (dx * dx + dy * dy).squareRoot() }
}

struct BoundsAccumulator {
    var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity

    @inline(__always)
    mutating func add(_ x: Double, _ y: Double) {
        if x < minX { minX = x }
        if x > maxX { maxX = x }
        if y < minY { minY = y }
        if y > maxY { maxY = y }
    }

    var rect: Rect? { minX <= maxX ? Rect(x: minX, y: minY, w: maxX - minX, h: maxY - minY) : nil }
}
