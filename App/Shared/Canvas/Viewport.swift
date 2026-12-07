import CoreGraphics

/// Transform between board ("world") coordinates and canvas ("screen") coordinates.
///
/// `screen = world * scale + offset`. Board coordinates are LienzoCore coordinates (top-left
/// origin, y grows downward); screen coordinates are the canvas view's local points.
struct Viewport: Equatable {
    /// Screen position of the world origin.
    var offset: CGPoint = CGPoint(x: 80, y: 80)
    var scale: CGFloat = 1

    static let minScale: CGFloat = 0.1
    static let maxScale: CGFloat = 4
    /// Factor applied by ⌘+ / ⌘−.
    static let zoomStep: CGFloat = 1.25

    func toScreen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * scale + offset.x, y: p.y * scale + offset.y)
    }

    func toWorld(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - offset.x) / scale, y: (p.y - offset.y) / scale)
    }

    func toScreen(_ r: CGRect) -> CGRect {
        CGRect(origin: toScreen(r.origin), size: CGSize(width: r.width * scale, height: r.height * scale))
    }

    func toWorld(_ r: CGRect) -> CGRect {
        CGRect(origin: toWorld(r.origin), size: CGSize(width: r.width / scale, height: r.height / scale))
    }

    /// World rectangle visible in a canvas of `size`.
    func visibleWorldRect(in size: CGSize) -> CGRect {
        toWorld(CGRect(origin: .zero, size: size))
    }

    mutating func pan(by delta: CGSize) {
        offset.x += delta.width
        offset.y += delta.height
    }

    /// Zooms to `newScale` (clamped) keeping the world point under `anchor` (screen) fixed.
    mutating func zoom(to newScale: CGFloat, around anchor: CGPoint) {
        let clamped = min(Self.maxScale, max(Self.minScale, newScale))
        guard clamped != scale, clamped.isFinite else { return }
        let world = toWorld(anchor)
        scale = clamped
        offset = CGPoint(x: anchor.x - world.x * clamped, y: anchor.y - world.y * clamped)
    }

    /// Multiplies the scale by `factor` around `anchor`.
    mutating func zoom(by factor: CGFloat, around anchor: CGPoint) {
        zoom(to: scale * factor, around: anchor)
    }

    /// Centers `worldPoint` in a canvas of `size`.
    mutating func center(on worldPoint: CGPoint, in size: CGSize) {
        offset = CGPoint(x: size.width / 2 - worldPoint.x * scale, y: size.height / 2 - worldPoint.y * scale)
    }

    /// Viewport showing `content` in a canvas of `size`: zoom to fit (between `minFitScale` and 1)
    /// with `margin` points around, centered.
    static func fitting(_ content: CGRect, in size: CGSize, margin: CGFloat = 60, minFitScale: CGFloat = 0.4) -> Viewport {
        guard size.width > 0, size.height > 0, content.width > 0, content.height > 0 else { return Viewport() }
        let sx = (size.width - margin * 2) / content.width
        let sy = (size.height - margin * 2) / content.height
        let scale = min(1, max(minFitScale, min(sx, sy)))
        var v = Viewport(offset: .zero, scale: scale)
        if content.width * scale <= size.width - margin * 2 && content.height * scale <= size.height - margin * 2 {
            v.center(on: CGPoint(x: content.midX, y: content.midY), in: size)
        } else {
            // Too big even at the minimum fit scale: start at the top-left corner of the content.
            v.offset = CGPoint(x: margin - content.minX * scale, y: margin - content.minY * scale)
        }
        return v
    }
}
