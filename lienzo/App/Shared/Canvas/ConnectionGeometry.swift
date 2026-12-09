import CoreGraphics
import SwiftUI

/// Geometry of connection arrows (screen space).
enum ConnectionGeometry {
    struct Segment: Equatable {
        var start: CGPoint
        var end: CGPoint

        var midpoint: CGPoint { CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2) }
        var length: CGFloat { hypot(end.x - start.x, end.y - start.y) }
    }

    /// Gap between a card border and the arrow ends.
    static let gap: CGFloat = 4

    /// Straight segment between the borders of two card rects along the line joining their centers.
    /// Nil when the cards overlap so much that no visible segment remains.
    static func segment(from a: CGRect, to b: CGRect, gap: CGFloat = gap) -> Segment? {
        let ca = CGPoint(x: a.midX, y: a.midY), cb = CGPoint(x: b.midX, y: b.midY)
        guard hypot(cb.x - ca.x, cb.y - ca.y) > 1 else { return nil }
        let start = borderPoint(of: a, toward: cb, gap: gap)
        let end = borderPoint(of: b, toward: ca, gap: gap)
        // When the rects overlap the border points cross; skip the arrow.
        let forward = CGPoint(x: cb.x - ca.x, y: cb.y - ca.y)
        let along = (end.x - start.x) * forward.x + (end.y - start.y) * forward.y
        guard along > 2 else { return nil }
        return Segment(start: start, end: end)
    }

    /// Point where the ray from the center of `rect` toward `target` leaves the rect, pushed `gap`
    /// points further.
    static func borderPoint(of rect: CGRect, toward target: CGPoint, gap: CGFloat) -> CGPoint {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let dx = target.x - c.x, dy = target.y - c.y
        let length = hypot(dx, dy)
        guard length > 0 else { return c }
        let tx = dx == 0 ? CGFloat.infinity : (rect.width / 2) / abs(dx)
        let ty = dy == 0 ? CGFloat.infinity : (rect.height / 2) / abs(dy)
        let t = min(tx, ty)
        return CGPoint(x: c.x + dx * t + dx / length * gap, y: c.y + dy * t + dy / length * gap)
    }

    /// Distance from `p` to the segment `a`–`b`.
    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Filled triangle arrowhead with its tip at `tip`, pointing away from `from`.
    static func arrowHead(tip: CGPoint, from: CGPoint, size: CGFloat) -> Path {
        let angle = atan2(tip.y - from.y, tip.x - from.x)
        let spread: CGFloat = .pi / 7
        var path = Path()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: tip.x - size * cos(angle - spread), y: tip.y - size * sin(angle - spread)))
        path.addLine(to: CGPoint(x: tip.x - size * cos(angle + spread), y: tip.y - size * sin(angle + spread)))
        path.closeSubpath()
        return path
    }
}
