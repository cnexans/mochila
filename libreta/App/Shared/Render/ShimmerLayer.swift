import LibretaCore
import QuartzCore

/// The subtle shimmer over handwriting while «Escritura a texto» recognizes it (docs/SPEC.md): a soft highlight
/// sweeps across the ink's bounds; the ink itself stays visible under it. Hidden when idle.
final class ShimmerLayer: CALayer {
    private let sweep = CAGradientLayer()
    private static let key = "libreta.shimmer"

    override init() {
        super.init()
        isHidden = true
        cornerRadius = 4
        masksToBounds = true
        backgroundColor = CGColor(srgbRed: 0.17, green: 0.35, blue: 0.76, alpha: 0.06)
        let clear = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)
        let light = CGColor(srgbRed: 0.55, green: 0.7, blue: 1, alpha: 0.35)
        sweep.colors = [clear, light, clear]
        sweep.startPoint = CGPoint(x: 0, y: 0.5)
        sweep.endPoint = CGPoint(x: 1, y: 0.5)
        sweep.locations = [0, 0.15, 0.3]
        addSublayer(sweep)
        actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "frame": NSNull()]
        sweep.actions = actions
    }

    override init(layer: Any) { super.init(layer: layer) }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// True while it is shown (tests).
    var isShimmering: Bool { !isHidden }

    /// Shows the shimmer over `rect` (page points), or hides it.
    func show(_ rect: Rect?) {
        guard let rect else {
            isHidden = true
            sweep.removeAnimation(forKey: Self.key)
            return
        }
        let r = rect.outsetBy(4)
        frame = CGRect(x: r.x, y: r.y, width: r.w, height: r.h)
        sweep.frame = bounds
        isHidden = false
        guard sweep.animation(forKey: Self.key) == nil else { return }
        let a = CABasicAnimation(keyPath: "locations")
        a.fromValue = [-0.3, -0.15, 0]
        a.toValue = [1, 1.15, 1.3]
        a.duration = 1.1
        a.repeatCount = .infinity
        sweep.add(a, forKey: Self.key)
    }
}
