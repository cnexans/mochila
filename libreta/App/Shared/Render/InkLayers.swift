import LibretaCore
import QuartzCore

/// The vector ink layers both page views share (macOS `PageView`, iPad `PadPageView`): the wet stroke and the
/// strokes just committed, drawn from the core's outline with the pencil grain of the rendered page.
enum InkLayers {
    /// Shows the stroke being drawn (nil hides it) as it will look on `page` (`PageScene.paint`: automatic ink
    /// resolved, the page's highlighter blend): highlighter ink goes to the highlighter layer, which multiplies only
    /// where the page's highlighter layer does (not on «Negra» paper); pencil ink is masked by the grain, tile by tile
    /// as the stroke grows (`resolution` = pixels per point).
    static func setWet(path: CGPath?, paint stored: Paint?, page: Page, wet: CAShapeLayer, highlighter: CAShapeLayer,
                       grain: WetGrainMask, resolution: Double) {
        guard let path, let stored else {
            wet.path = nil
            highlighter.path = nil
            wet.mask = nil
            grain.reset(texture: nil, resolution: 1)
            return
        }
        let isHighlighter = stored.blend == .multiply
        let paint = PageScene.paint(stored, highlighter: isHighlighter, on: page)
        let target = isHighlighter ? highlighter : wet
        let other = isHighlighter ? wet : highlighter
        other.path = nil
        if isHighlighter { setBlend(paint.blend, on: highlighter) }
        target.fillColor = CGDisplayListRenderer.cgColor(paint.color, alpha: Double(paint.color.a) / 255 * paint.opacity)
        target.fillRule = .nonZero
        if let texture = paint.grain, texture.strength > 0, target === wet {
            grain.reset(texture: texture, resolution: resolution)
            grain.cover(path.boundingBoxOfPath)
            if wet.mask !== grain { wet.mask = grain }
        } else if wet.mask != nil {
            wet.mask = nil
        }
        target.path = path
    }

    /// A just-committed stroke, kept until the render that contains it arrives. Pencil ink carries the grain the
    /// render will draw (the outline must be seeded with the stored element's id), so nothing changes look.
    static func pending(path: CGPath, paint stored: Paint, page: Page, frame: CGRect, contentsScale: CGFloat,
                        actions: [String: CAAction], resolution: Double) -> CAShapeLayer {
        let paint = PageScene.paint(stored, highlighter: stored.blend == .multiply, on: page)
        let l = CAShapeLayer()
        l.actions = actions
        l.frame = frame
        l.contentsScale = contentsScale
        l.path = path
        l.fillColor = CGDisplayListRenderer.cgColor(paint.color, alpha: Double(paint.color.a) / 255 * paint.opacity)
        setBlend(paint.blend, on: l)
        if let texture = paint.grain, texture.strength > 0 {
            l.mask = GrainMask.layer(rect: path.boundingBoxOfPath, texture: texture, resolution: min(4, resolution))
        }
        return l
    }

    /// Core Animation's filter for a paint's blend (`nil` = normal).
    static func compositingFilter(for blend: BlendMode) -> String? {
        blend == .multiply ? "multiplyBlendMode" : nil
    }

    static func setBlend(_ blend: BlendMode, on layer: CALayer) {
        let filter = compositingFilter(for: blend)
        if (layer.compositingFilter as? String) != filter { layer.compositingFilter = filter }
    }
}
