import CoreGraphics
import Foundation
import LibretaCore

/// The lasso selection's box: handles, hit-testing and the transform of a drag (page coordinates, y down).
/// docs/SPEC.md "Lasso": bounding box with scale handles and a rotate handle, live preview, one undo step per gesture.
struct SelectionGeometry: Equatable {
    enum Handle: String, CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight, rotate
    }

    enum Hit: Equatable {
        case handle(Handle)
        case inside
    }

    /// Selection bounds (page points).
    var bounds: Rect
    /// Handle size and rotate-handle distance in view points (divided by the zoom for page points).
    static let handleSize = 10.0
    static let rotateDistance = 26.0
    /// Minimum scale factor a drag can reach (no flipping).
    static let minScale = 0.05

    /// Padding around the content so thin strokes are easy to grab.
    static let padding = 4.0

    var box: Rect { bounds.outsetBy(Self.padding) }

    func position(_ handle: Handle, zoom: Double) -> Point {
        let b = box
        switch handle {
        case .topLeft: return Point(b.minX, b.minY)
        case .topRight: return Point(b.maxX, b.minY)
        case .bottomLeft: return Point(b.minX, b.maxY)
        case .bottomRight: return Point(b.maxX, b.maxY)
        case .rotate: return Point(b.center.x, b.minY - Self.rotateDistance / max(zoom, 0.01))
        }
    }

    /// What a pointer at `p` grabs (handles first, then the box).
    func hit(_ p: Point, zoom: Double) -> Hit? {
        let tolerance = (Self.handleSize / 2 + 4) / max(zoom, 0.01)
        for h in Handle.allCases where position(h, zoom: zoom).distance(to: p) <= tolerance { return .handle(h) }
        return box.outsetBy(2 / max(zoom, 0.01)).contains(p) ? .inside : nil
    }

    /// The pivot a scale handle scales about (the opposite corner).
    func pivot(for handle: Handle) -> Point {
        let b = box
        switch handle {
        case .topLeft: return Point(b.maxX, b.maxY)
        case .topRight: return Point(b.minX, b.maxY)
        case .bottomLeft: return Point(b.maxX, b.minY)
        case .bottomRight: return Point(b.minX, b.minY)
        case .rotate: return b.center
        }
    }

    /// Transform of a drag from `start` to `current` on what was grabbed. `constrain` (Shift): uniform scale /
    /// 15° rotation steps / axis-locked moves.
    func transform(for hit: Hit, from start: Point, to current: Point, constrain: Bool = false) -> AffineTransform {
        switch hit {
        case .inside:
            var dx = current.x - start.x, dy = current.y - start.y
            if constrain { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            return .translation(dx, dy)
        case .handle(.rotate):
            let c = box.center
            let a0 = atan2(start.y - c.y, start.x - c.x)
            let a1 = atan2(current.y - c.y, current.x - c.x)
            var degrees = (a1 - a0) * 180 / .pi
            if constrain { degrees = (degrees / 15).rounded() * 15 }
            return Lasso.gestureTransform(pivot: c, degrees: degrees)
        case .handle(let h):
            let o = pivot(for: h)
            let w0 = start.x - o.x, h0 = start.y - o.y
            var sx = abs(w0) < 1e-6 ? 1 : (current.x - o.x) / w0
            var sy = abs(h0) < 1e-6 ? 1 : (current.y - o.y) / h0
            sx = max(sx, Self.minScale)
            sy = max(sy, Self.minScale)
            if constrain { let s = max(sx, sy); sx = s; sy = s }
            return Lasso.gestureTransform(pivot: o, sx: sx, sy: sy)
        }
    }

    /// Bounds of the box after `t` (axis-aligned box of the transformed corners).
    static func transformedBounds(_ r: Rect, by t: AffineTransform) -> Rect {
        let pts = [Point(r.minX, r.minY), Point(r.maxX, r.minY), Point(r.minX, r.maxY), Point(r.maxX, r.maxY)].map(t.apply)
        return Rect.bounding(pts) ?? r
    }
}

extension AffineTransform {
    var cgAffineTransform: CGAffineTransform {
        CGAffineTransform(a: CGFloat(a), b: CGFloat(b), c: CGFloat(c), d: CGFloat(d), tx: CGFloat(tx), ty: CGFloat(ty))
    }
}

/// Auto-scroll of the canvas while a selection is dragged near its top or bottom edge, so it can be carried to
/// another page at any zoom (docs/SPEC.md "Lasso": «Drag a selection onto another page (thumbnail or scroll)»).
enum DragAutoScroll {
    /// Edge band (view points) where scrolling starts, and the speed at the edge and beyond (view points / s).
    static let band = 56.0
    static let maxSpeed = 1100.0

    /// Vertical speed for a pointer at `y` in a viewport `minY…maxY` (view points, y down; negative = up), growing
    /// with the depth into the band (quadratic, so it starts gently); 0 elsewhere or in a viewport too short.
    static func velocity(y: Double, minY: Double, maxY: Double) -> Double {
        guard maxY - minY > band * 3 else { return 0 }
        if y < minY + band {
            let depth = min(1, (minY + band - y) / band)
            return -maxSpeed * depth * depth
        }
        if y > maxY - band {
            let depth = min(1, (y - (maxY - band)) / band)
            return maxSpeed * depth * depth
        }
        return 0
    }
}
