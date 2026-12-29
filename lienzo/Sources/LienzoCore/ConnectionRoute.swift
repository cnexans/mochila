import Foundation

/// Ready-made forms of a connection offered by the apps («Forma» menu).
public enum ConnectionPreset: String, Codable, CaseIterable, Sendable {
    case straight
    /// Smooth: C (one bend), S (two opposite bends), U (around the outside of both cards).
    case curveC, curveS, curveU
    /// Straight stretches with rounded corners: L (one corner), Z (two), U (around the outside).
    case elbowL, elbowZ, elbowU

    public var shape: ConnectionShape {
        switch self {
        case .straight: return .straight
        case .curveC, .curveS, .curveU: return .curved
        case .elbowL, .elbowZ, .elbowU: return .elbow
        }
    }
}

/// Drawn path of a connection between two card frames: a polyline (curves and rounded corners are flattened), so
/// drawing, hit testing, the label position and trimming all use the same line. Pure; twin of the Kotlin
/// `ConnectionRoute` (pinned by `conformance/pure/connections.json`).
///
/// Works in any coordinate space: frames, `vertices` and `scale` (points of that space per board unit) go together.
public struct ConnectionRoute: Hashable, Sendable {
    public typealias Point = ConnectionPoint

    public let shape: ConnectionShape
    private let from: Rect
    private let to: Rect
    private let scale: Double
    /// Bend points in the space of the frames, automatic ones included.
    public let vertices: [Point]
    /// The line between consecutive bend points (`vertices.count + 1` polylines, each starting where the last ended).
    public let pieces: [[Point]]
    /// The whole polyline, from the source card to the target card.
    public let line: [Point]
    public let length: Double

    /// `pieces` holds at least one polyline of at least two points.
    private init(shape: ConnectionShape, from: Rect, to: Rect, scale: Double, vertices: [Point], pieces: [[Point]]) {
        self.shape = shape; self.from = from; self.to = to; self.scale = scale
        self.vertices = vertices; self.pieces = pieces
        var line: [Point] = pieces[0]
        for piece in pieces.dropFirst() { line.append(contentsOf: piece.dropFirst()) }
        self.line = line
        length = Self.lengthOf(line)
    }

    public var start: Point { line[0] }
    public var end: Point { line[line.count - 1] }

    /// Halfway along the line: where the label goes.
    public var midpoint: Point { Self.pointAlong(line, length / 2) }

    public func distance(toX x: Double, y: Double) -> Double {
        var best = Double.infinity
        for i in 1..<line.count { best = min(best, Self.segmentDistance(x, y, line[i - 1], line[i])) }
        return best
    }

    /// Bounding box of the line (it may leave the box of both cards).
    public var bounds: Rect {
        var minX = line[0].x, minY = line[0].y, maxX = line[0].x, maxY = line[0].y
        for p in line {
            minX = min(minX, p.x); minY = min(minY, p.y)
            maxX = max(maxX, p.x); maxY = max(maxY, p.y)
        }
        return Rect(x: minX, y: minY, w: maxX - minX, h: maxY - minY)
    }

    /// The line without its last `distance` (room for the arrowhead); whole when it is shorter than that.
    public func trimmed(by distance: Double) -> [Point] {
        guard length > distance else { return line }
        let target = length - distance
        var out = [line[0]]
        var done = 0.0
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i]
            let d = Self.dist(a, b)
            if done + d >= target {
                out.append(Self.lerp(a, b, d > 0 ? (target - done) / d : 0))
                return out
            }
            done += d
            out.append(b)
        }
        return out
    }

    // MARK: Editing

    /// A draggable handle: an existing bend point, or a place on a stretch that bends it when dragged.
    public struct Handle: Hashable, Sendable {
        public enum Kind: Hashable, Sendable {
            /// Bend point `vertices[index]`.
            case vertex
            /// Stretch `pieces[index]`.
            case stretch
        }

        public let kind: Kind
        public let index: Int
        public let position: ConnectionPoint
    }

    /// Handles to show on a selected connection. Stretches shorter than `minLength` get none; with `avoidsLabel`
    /// the handle of the stretch under the label moves away from it.
    public func handles(minLength: Double, avoidsLabel: Bool) -> [Handle] {
        var out = vertices.enumerated().map { Handle(kind: .vertex, index: $0.offset, position: $0.element) }
        guard vertices.count < Point.maxCount else { return out }
        var before = 0.0
        for (i, piece) in pieces.enumerated() {
            let l = Self.lengthOf(piece)
            if l >= minLength {
                let hidden = avoidsLabel && abs(before + l / 2 - length / 2) < l / 4
                out.append(Handle(kind: .stretch, index: i, position: Self.pointAlong(piece, hidden ? l / 4 : l / 2)))
            }
            before += l
        }
        return out
    }

    /// Shape and bend points (relative, as stored) after dragging handle `kind` `index` of this route to (`x`, `y`).
    /// A straight arrow becomes a curve. On an elbow, bend points align with their neighbours within `snap`, and a
    /// horizontal or vertical stretch between two corners moves as a whole (Z stays a Z).
    public func dragging(_ kind: Handle.Kind, _ index: Int, toX x: Double, y: Double,
                         snap: Double) -> (shape: ConnectionShape, points: [Point]) {
        var v = vertices
        let newShape: ConnectionShape = shape == .straight ? .curved : shape
        var index = index
        switch kind {
        case .stretch:
            if shape == .elbow, index > 0, index < v.count {
                let a = v[index - 1], b = v[index]
                if abs(a.x - b.x) < 0.5 * scale {
                    v[index - 1] = Point(x: x, y: a.y)
                    v[index] = Point(x: x, y: b.y)
                    return (newShape, relative(v))
                }
                if abs(a.y - b.y) < 0.5 * scale {
                    v[index - 1] = Point(x: a.x, y: y)
                    v[index] = Point(x: b.x, y: y)
                    return (newShape, relative(v))
                }
            }
            index = min(max(index, 0), v.count)
            v.insert(Point(x: x, y: y), at: index)
        case .vertex:
            guard v.indices.contains(index) else { return (newShape, relative(v)) }
            v[index] = Point(x: x, y: y)
        }
        if newShape == .elbow {
            let neighbours = [index > 0 ? v[index - 1] : Self.center(from), index + 1 < v.count ? v[index + 1] : Self.center(to)]
            v[index] = Point(x: Self.snapped(x, neighbours.map(\.x), snap), y: Self.snapped(y, neighbours.map(\.y), snap))
        }
        return (newShape, relative(v))
    }

    /// Shape and bend points (relative) without bend point `index`; without bends the arrow is straight again.
    public func removingVertex(_ index: Int) -> (shape: ConnectionShape, points: [Point]?) {
        var v = vertices
        if v.indices.contains(index) { v.remove(at: index) }
        if v.isEmpty { return (.straight, nil) }
        return (shape, relative(v))
    }

    private func relative(_ points: [Point]) -> [Point] { Self.relative(points, from: from, to: to, scale: scale) }

    // MARK: Building

    /// Gap between a card border and the arrow ends.
    public static let gap: Double = 4
    /// Radius of the rounded corners of an elbow (board units).
    public static let cornerRadius: Double = 14
    /// How far a U passes from the cards (board units).
    public static let uMargin: Double = 60
    private static let curveSteps = 24
    private static let cornerSteps = 8

    /// Route between two card frames. `points` are the stored bend points (relative to the midpoint between both
    /// centers, board units). `fromLook`, `toLook`: looks of the cards; arrows touch the outline of a shape, not its box. Nil when nothing sensible can be drawn: overlapping cards without bend points.
    public static func between(_ from: Rect, _ to: Rect, shape: ConnectionShape, points: [Point]? = nil,
                               gap: Double = ConnectionRoute.gap, scale: Double = 1,
                               fromLook: ElementLook? = nil, toLook: ElementLook? = nil) -> ConnectionRoute? {
        let mid = middle(from, to)
        let vertices: [Point]
        if shape == .straight {
            vertices = []
        } else if let points, !points.isEmpty {
            vertices = points.map { Point(x: mid.x + $0.x * scale, y: mid.y + $0.y * scale) }
        } else if shape == .curved {
            vertices = arcVertices(from, to, gap: gap, fromLook, toLook)
        } else {
            vertices = stepVertices(from, to, scale: scale)
        }
        guard let first = vertices.first, let last = vertices.last else {
            guard let s = straightSegment(from, to, gap: gap, fromLook, toLook) else { return nil }
            return ConnectionRoute(shape: shape, from: from, to: to, scale: scale, vertices: [], pieces: [[s.start, s.end]])
        }
        let nodes = [attach(shape, from, first, gap: gap, fromLook)] + vertices + [attach(shape, to, last, gap: gap, toLook)]
        let pieces = shape == .curved ? curvePieces(nodes) : elbowPieces(nodes, radius: cornerRadius * scale)
        return ConnectionRoute(shape: shape, from: from, to: to, scale: scale, vertices: vertices, pieces: pieces)
    }

    /// Bend points (relative, as stored) of `preset` between two card frames in board units; nil = none.
    public static func presetPoints(_ preset: ConnectionPreset, from: Rect, to: Rect) -> [Point]? {
        let a = center(from), b = center(to)
        var vertices: [Point] = []
        switch preset {
        case .straight, .curveC, .elbowZ:
            break // Automatic bends: they are computed again whenever the cards move.
        case .curveS:
            guard let (s, e) = straightSegment(from, to, gap: gap) else { return nil }
            let l = dist(s, e)
            let off = max(l, 60) * 0.25
            let nx = (e.y - s.y) / l * off
            let ny = -(e.x - s.x) / l * off
            let p = lerp(s, e, 0.3), q = lerp(s, e, 0.7)
            vertices = [Point(x: p.x + nx, y: p.y + ny), Point(x: q.x - nx, y: q.y - ny)]
        case .curveU, .elbowU:
            if abs(b.x - a.x) >= abs(b.y - a.y) {
                let y = max(from.maxY, to.maxY) + uMargin
                vertices = [Point(x: a.x, y: y), Point(x: b.x, y: y)]
            } else {
                let x = max(from.maxX, to.maxX) + uMargin
                vertices = [Point(x: x, y: a.y), Point(x: x, y: b.y)]
            }
        case .elbowL:
            let corner = Point(x: b.x, y: a.y), other = Point(x: a.x, y: b.y)
            if isOutside(corner, from), isOutside(corner, to) {
                vertices = [corner]
            } else if isOutside(other, from), isOutside(other, to) {
                vertices = [other]
            }
        }
        return vertices.isEmpty ? nil : relative(vertices, from: from, to: to, scale: 1)
    }

    // MARK: Geometry

    private static func relative(_ points: [Point], from: Rect, to: Rect, scale: Double) -> [Point] {
        let mid = middle(from, to)
        return points.map { Point(x: rounded(($0.x - mid.x) / scale), y: rounded(($0.y - mid.y) / scale)) }
    }

    /// To half a board unit: the midpoint of two centers often falls on one.
    private static func rounded(_ v: Double) -> Double { (v * 2 + 0.5).rounded(.down) / 2 }

    private static func center(_ r: Rect) -> Point { Point(x: r.x + r.w / 2, y: r.y + r.h / 2) }

    private static func middle(_ from: Rect, _ to: Rect) -> Point { lerp(center(from), center(to), 0.5) }

    private static func lerp(_ a: Point, _ b: Point, _ t: Double) -> Point {
        Point(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    private static func dist(_ a: Point, _ b: Point) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        return (dx * dx + dy * dy).squareRoot()
    }

    private static func lengthOf(_ line: [Point]) -> Double {
        var l = 0.0
        for i in line.indices.dropFirst() { l += dist(line[i - 1], line[i]) }
        return l
    }

    private static func pointAlong(_ line: [Point], _ distance: Double) -> Point {
        var left = distance
        for i in line.indices.dropFirst() {
            let d = dist(line[i - 1], line[i])
            if d > 0, left <= d { return lerp(line[i - 1], line[i], left / d) }
            left -= d
        }
        return line[line.count - 1]
    }

    private static func segmentDistance(_ x: Double, _ y: Double, _ a: Point, _ b: Point) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let l2 = dx * dx + dy * dy
        let t = l2 > 0 ? max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / l2)) : 0
        return dist(Point(x: x, y: y), Point(x: a.x + t * dx, y: a.y + t * dy))
    }

    private static func snapped(_ v: Double, _ targets: [Double], _ snap: Double) -> Double {
        var best = v
        var gap = snap
        for t in targets where abs(t - v) <= gap {
            best = t
            gap = abs(t - v)
        }
        return best
    }

    private static func isOutside(_ p: Point, _ r: Rect) -> Bool { p.x < r.x || p.x > r.maxX || p.y < r.y || p.y > r.maxY }

    /// Where the ray from the center of `r` toward `target` leaves it, pushed `gap` further.
    private static func borderPoint(_ r: Rect, toward target: Point, gap: Double, _ look: ElementLook?) -> Point {
        let c = center(r)
        let dx = target.x - c.x, dy = target.y - c.y
        let l = (dx * dx + dy * dy).squareRoot()
        guard l > 0 else { return c }
        let tx: Double = dx == 0 ? .infinity : r.w / 2 / abs(dx)
        let ty: Double = dy == 0 ? .infinity : r.h / 2 / abs(dy)
        let t = min(tx, ty)
        let border = outlinePoint(look, r, from: Point(x: c.x + dx * t, y: c.y + dy * t), to: c)
        return Point(x: border.x + dx / l * gap, y: border.y + dy / l * gap)
    }

    /// Where the segment from the border of `r` to `inner` enters the outline of `look`; `outer` when `inner` is outside.
    private static func outlinePoint(_ look: ElementLook?, _ r: Rect, from outer: Point, to inner: Point) -> Point {
        guard let look, look.hasOwnBorder else { return outer }
        let c = center(r)
        func inside(_ p: Point) -> Bool { look.contains(x: p.x - c.x, y: p.y - c.y, width: r.w, height: r.h) }
        guard inside(inner) else { return outer }
        var out = 0.0, into = 1.0
        for _ in 0..<30 {
            let m = (out + into) / 2
            if inside(lerp(outer, inner, m)) { into = m } else { out = m }
        }
        return lerp(outer, inner, into)
    }

    /// End of the arrow at `r` when its first bend is `p`. An elbow leaves the side facing the bend at a right angle.
    private static func attach(_ shape: ConnectionShape, _ r: Rect, _ p: Point, gap: Double, _ look: ElementLook?) -> Point {
        if shape == .elbow {
            let c = center(r)
            if p.x >= r.x, p.x <= r.maxX {
                if p.y < r.y { return Point(x: p.x, y: outlinePoint(look, r, from: Point(x: p.x, y: r.y), to: Point(x: p.x, y: c.y)).y - gap) }
                if p.y > r.maxY { return Point(x: p.x, y: outlinePoint(look, r, from: Point(x: p.x, y: r.maxY), to: Point(x: p.x, y: c.y)).y + gap) }
            } else if p.y >= r.y, p.y <= r.maxY {
                let left = p.x < r.x
                let side = outlinePoint(look, r, from: Point(x: left ? r.x : r.maxX, y: p.y), to: Point(x: c.x, y: p.y)).x
                return Point(x: left ? side - gap : side + gap, y: p.y)
            }
        }
        return borderPoint(r, toward: p, gap: gap, look)
    }

    /// Segment between the borders along the line joining the centers; nil when the cards overlap.
    private static func straightSegment(_ from: Rect, _ to: Rect, gap: Double, _ fromLook: ElementLook? = nil,
                                        _ toLook: ElementLook? = nil) -> (start: Point, end: Point)? {
        let a = center(from), b = center(to)
        guard dist(a, b) > 1 else { return nil }
        let start = borderPoint(from, toward: b, gap: gap, fromLook)
        let end = borderPoint(to, toward: a, gap: gap, toLook)
        // When the frames overlap the border points cross.
        guard (end.x - start.x) * (b.x - a.x) + (end.y - start.y) * (b.y - a.y) > 2 else { return nil }
        return (start, end)
    }

    /// Automatic bend of a curve (C): halfway, to the left of the arrow's direction (above, left to right).
    private static func arcVertices(_ from: Rect, _ to: Rect, gap: Double, _ fromLook: ElementLook?, _ toLook: ElementLook?) -> [Point] {
        guard let (s, e) = straightSegment(from, to, gap: gap, fromLook, toLook) else { return [] }
        let m = lerp(s, e, 0.5)
        return [Point(x: m.x + (e.y - s.y) * 0.25, y: m.y - (e.x - s.x) * 0.25)]
    }

    /// Automatic corners of an elbow (Z): halfway between the facing sides; none when the cards are aligned.
    private static func stepVertices(_ from: Rect, _ to: Rect, scale: Double) -> [Point] {
        let a = center(from), b = center(to)
        let gapX = max(to.x - from.maxX, from.x - to.maxX)
        let gapY = max(to.y - from.maxY, from.y - to.maxY)
        let room = 12 * scale
        if gapX >= gapY {
            if gapX < room || abs(b.y - a.y) < scale { return [] }
            let x = b.x > a.x ? (from.maxX + to.x) / 2 : (to.maxX + from.x) / 2
            return [Point(x: x, y: a.y), Point(x: x, y: b.y)]
        }
        if gapY < room || abs(b.x - a.x) < scale { return [] }
        let y = b.y > a.y ? (from.maxY + to.y) / 2 : (to.maxY + from.y) / 2
        return [Point(x: a.x, y: y), Point(x: b.x, y: y)]
    }

    /// Smooth curve through `nodes`: cubic stretches whose tangent at each inner node bisects its two stretches.
    private static func curvePieces(_ nodes: [Point]) -> [[Point]] {
        let last = nodes.count - 1
        func tangent(_ i: Int) -> Point {
            let before = dist(nodes[i - 1], nodes[i]), after = dist(nodes[i], nodes[i + 1])
            guard before > 0, after > 0 else { return Point(x: 0, y: 0) }
            let x = (nodes[i].x - nodes[i - 1].x) / before + (nodes[i + 1].x - nodes[i].x) / after
            let y = (nodes[i].y - nodes[i - 1].y) / before + (nodes[i + 1].y - nodes[i].y) / after
            let l = (x * x + y * y).squareRoot()
            return l <= 1e-9 ? Point(x: 0, y: 0) : Point(x: x / l, y: y / l)
        }
        var pieces: [[Point]] = []
        for i in 0..<last {
            let p = nodes[i], q = nodes[i + 1]
            let reach = dist(p, q) * 0.38
            var innerC1: Point?
            var innerC2: Point?
            if i > 0 {
                let t = tangent(i)
                innerC1 = Point(x: p.x + t.x * reach, y: p.y + t.y * reach)
            }
            if i + 1 < last {
                let t = tangent(i + 1)
                innerC2 = Point(x: q.x - t.x * reach, y: q.y - t.y * reach)
            }
            // The ends have no direction of their own: they aim at the other control point.
            let c1 = innerC1 ?? lerp(p, innerC2 ?? q, 0.5)
            let c2 = innerC2 ?? lerp(q, c1, 0.5)
            var piece: [Point] = []
            for k in 0...curveSteps {
                let t = Double(k) / Double(curveSteps)
                let u = 1 - t
                let w0 = u * u * u, w1 = 3 * u * u * t, w2 = 3 * u * t * t, w3 = t * t * t
                let x = w0 * p.x + w1 * c1.x + w2 * c2.x + w3 * q.x
                let y = w0 * p.y + w1 * c1.y + w2 * c2.y + w3 * q.y
                piece.append(Point(x: x, y: y))
            }
            pieces.append(piece)
        }
        return pieces
    }

    /// Straight stretches through `nodes` with rounded corners; each corner is split between its two stretches.
    private static func elbowPieces(_ nodes: [Point], radius: Double) -> [[Point]] {
        var pieces: [[Point]] = []
        var piece = [nodes[0]]
        for i in 1..<(nodes.count - 1) {
            let v = nodes[i]
            let before = dist(nodes[i - 1], v), after = dist(v, nodes[i + 1])
            let r = min(radius, min(before, after) / 2)
            guard r > 0 else {
                piece.append(v)
                pieces.append(piece)
                piece = [v]
                continue
            }
            let p = lerp(v, nodes[i - 1], r / before), q = lerp(v, nodes[i + 1], r / after)
            for k in 0...cornerSteps {
                let t = Double(k) / Double(cornerSteps)
                let u = 1 - t
                let w0 = u * u, w1 = 2 * u * t, w2 = t * t
                let c = Point(x: w0 * p.x + w1 * v.x + w2 * q.x, y: w0 * p.y + w1 * v.y + w2 * q.y)
                piece.append(c)
                if k == cornerSteps / 2 {
                    pieces.append(piece)
                    piece = [c]
                }
            }
        }
        piece.append(nodes[nodes.count - 1])
        pieces.append(piece)
        return pieces
    }
}
