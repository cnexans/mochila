import Foundation

// Plain value geometry shared by every part of the core (storage, Ink, Render, Paper, Covers, PDF).
// Double precision, page coordinates in PDF points (1/72 in), origin top-left, y down (docs/SPEC.md "Data model").
// Deliberately not CoreGraphics types: the Kotlin core mirrors these one to one.

/// A point in page coordinates.
public struct Point: Hashable, Sendable, CustomStringConvertible {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public init(x: Double, y: Double) { self.x = x; self.y = y }

    public static let zero = Point(0, 0)

    public var description: String { "(\(x), \(y))" }

    public static func + (a: Point, b: Point) -> Point { Point(a.x + b.x, a.y + b.y) }
    public static func - (a: Point, b: Point) -> Point { Point(a.x - b.x, a.y - b.y) }
    public static func * (a: Point, s: Double) -> Point { Point(a.x * s, a.y * s) }

    /// Euclidean distance (`hypot`).
    public func distance(to p: Point) -> Double { hypot(p.x - x, p.y - y) }
}

/// A size in points.
public struct Size: Hashable, Sendable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
}

/// An axis-aligned rectangle `{x, y, w, h}` (JSON keys as written). `w`/`h` are ≥ 0 for normalized rects.
public struct Rect: Hashable, Sendable, CustomStringConvertible {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }

    /// Bounding box of two corners (any order).
    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.init(x: min(minX, maxX), y: min(minY, maxY), w: abs(maxX - minX), h: abs(maxY - minY))
    }

    /// The rect rebuilt from its extents (`Rect(minX: x, minY: y, maxX: x + w, maxY: y + h)`) until that changes
    /// nothing (at most 8 rounds; one in practice). Element bounds are stored as extents, so a stable rect reads back
    /// bit-identical.
    public var extentStable: Rect {
        var r = self
        for _ in 0..<8 {
            let n = Rect(minX: r.minX, minY: r.minY, maxX: r.maxX, maxY: r.maxY)
            if n == r { return n }
            r = n
        }
        return r
    }

    public static let zero = Rect(x: 0, y: 0, w: 0, h: 0)

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
    public var center: Point { Point(x + w / 2, y + h / 2) }
    public var isEmpty: Bool { w <= 0 || h <= 0 }

    public var description: String { "{x:\(x), y:\(y), w:\(w), h:\(h)}" }

    /// Grown by `d` on every side.
    public func insetBy(_ d: Double) -> Rect { Rect(x: x + d, y: y + d, w: w - 2 * d, h: h - 2 * d) }
    public func outsetBy(_ d: Double) -> Rect { insetBy(-d) }

    public func intersects(_ r: Rect) -> Bool {
        minX <= r.maxX && r.minX <= maxX && minY <= r.maxY && r.minY <= maxY
    }

    public func contains(_ p: Point) -> Bool { p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY }

    public func union(_ r: Rect) -> Rect {
        Rect(minX: Swift.min(minX, r.minX), minY: Swift.min(minY, r.minY), maxX: Swift.max(maxX, r.maxX), maxY: Swift.max(maxY, r.maxY))
    }

    /// Bounding box of points (nil for an empty sequence).
    public static func bounding<S: Sequence>(_ points: S) -> Rect? where S.Element == Point {
        var it = points.makeIterator()
        guard let first = it.next() else { return nil }
        var lx = first.x, ly = first.y, hx = first.x, hy = first.y
        while let p = it.next() {
            lx = Swift.min(lx, p.x); ly = Swift.min(ly, p.y); hx = Swift.max(hx, p.x); hy = Swift.max(hy, p.y)
        }
        return Rect(x: lx, y: ly, w: hx - lx, h: hy - ly)
    }

    public var json: JSONValue {
        .object(["x": .number(x), "y": .number(y), "w": .number(w), "h": .number(h)])
    }
}

/// 2D affine transform `[a b 0; c d 0; tx ty 1]` applied as `x' = a·x + c·y + tx`, `y' = b·x + d·y + ty`
/// (the CoreGraphics / Android `Matrix` convention).
public struct AffineTransform: Hashable, Sendable {
    public var a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public static let identity = AffineTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public static func translation(_ dx: Double, _ dy: Double) -> AffineTransform {
        AffineTransform(a: 1, b: 0, c: 0, d: 1, tx: dx, ty: dy)
    }

    public static func scale(_ sx: Double, _ sy: Double) -> AffineTransform {
        AffineTransform(a: sx, b: 0, c: 0, d: sy, tx: 0, ty: 0)
    }

    /// Rotation by `radians` (positive = clockwise on screen, since y points down).
    public static func rotation(_ radians: Double) -> AffineTransform {
        let cs = cos(radians), sn = sin(radians)
        return AffineTransform(a: cs, b: sn, c: -sn, d: cs, tx: 0, ty: 0)
    }

    /// `self` followed by `t`.
    public func concatenating(_ t: AffineTransform) -> AffineTransform {
        AffineTransform(a: a * t.a + b * t.c, b: a * t.b + b * t.d,
                        c: c * t.a + d * t.c, d: c * t.b + d * t.d,
                        tx: tx * t.a + ty * t.c + t.tx, ty: tx * t.b + ty * t.d + t.ty)
    }

    public func apply(_ p: Point) -> Point {
        Point(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty)
    }

    /// Uniform scale factor (sqrt of |det|): how much a transformed stroke width grows.
    public var scaleFactor: Double { sqrt(abs(a * d - b * c)) }
}
