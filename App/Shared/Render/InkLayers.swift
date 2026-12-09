import LibretaCore
import QuartzCore

/// The vector ink layers both page views share (macOS `PageView`, iPad `PadPageView`): the wet stroke and the
/// strokes just committed, drawn from the core's outline with the pencil grain of the rendered page.
enum InkLayers {
    /// Shows the stroke being drawn (nil hides it): highlighter ink goes to the multiplying layer; pencil ink is
    /// masked by the grain, tile by tile as the stroke grows (`resolution` = pixels per point).
    static func setWet(path: CGPath?, paint: Paint?, wet: CAShapeLayer, highlighter: CAShapeLayer, grain: WetGrainMask,
                       resolution: Double) {
        guard let path, let paint else {
            wet.path = nil
            highlighter.path = nil
            wet.mask = nil
            grain.reset(texture: nil, resolution: 1)
            return
        }
        let target = paint.blend == .multiply ? highlighter : wet
        let other = paint.blend == .multiply ? wet : highlighter
        other.path = nil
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
    static func pending(path: CGPath, paint: Paint, frame: CGRect, contentsScale: CGFloat, actions: [String: CAAction],
                        resolution: Double) -> CAShapeLayer {
        let l = CAShapeLayer()
        l.actions = actions
        l.frame = frame
        l.contentsScale = contentsScale
        l.path = path
        l.fillColor = CGDisplayListRenderer.cgColor(paint.color, alpha: Double(paint.color.a) / 255 * paint.opacity)
        if paint.blend == .multiply { l.compositingFilter = "multiplyBlendMode" }
        if let texture = paint.grain, texture.strength > 0 {
            l.mask = GrainMask.layer(rect: path.boundingBoxOfPath, texture: texture, resolution: min(4, resolution))
        }
        return l
    }
}
