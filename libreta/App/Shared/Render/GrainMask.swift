import CoreGraphics
import LibretaCore
import QuartzCore

/// The pencil grain (`InkGeometry.grainAlpha`) as alpha images, so the vector layers of wet and just-committed ink
/// (`CAShapeLayer`) show the same texture as the rendered page instead of a flat fill that changes look when the
/// render arrives.
enum GrainMask {
    /// White pixels whose alpha is the grain over `rect` (page points), `resolution` pixels per point (≤ 1024 px a
    /// side).
    static func image(rect: CGRect, texture: GrainTexture, resolution: Double) -> CGImage? {
        guard rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite else { return nil }
        let res = max(0.5, min(8, resolution))
        let pw = max(1, min(1024, Int((Double(rect.width) * res).rounded(.up))))
        let ph = max(1, min(1024, Int((Double(rect.height) * res).rounded(.up))))
        let sx = Double(rect.width) / Double(pw), sy = Double(rect.height) / Double(ph)
        var bytes = [UInt8](repeating: 0, count: pw * ph * 4)
        for j in 0..<ph {
            // Row 0 of a layer's contents is its top (y down in the page).
            let y = Double(rect.minY) + (Double(j) + 0.5) * sy
            for i in 0..<pw {
                let x = Double(rect.minX) + (Double(i) + 0.5) * sx
                let a = UInt8(max(0, min(255, (InkGeometry.grainAlpha(x: x, y: y, texture: texture) * 255).rounded())))
                let k = (j * pw + i) * 4
                bytes[k] = a; bytes[k + 1] = a; bytes[k + 2] = a; bytes[k + 3] = a
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: pw, height: ph, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pw * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A mask layer for a vector layer: the grain over `rect` (page points; the masked layer's bounds are the page).
    static func layer(rect: CGRect, texture: GrainTexture, resolution: Double) -> CALayer {
        let mask = CALayer()
        mask.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        let tile = CALayer()
        tile.actions = mask.actions
        tile.frame = rect
        tile.contentsGravity = .resize
        tile.contents = image(rect: rect, texture: texture, resolution: resolution)
        mask.addSublayer(tile)
        return mask
    }
}

/// Grain mask of the stroke being drawn: square tiles (96 pt) are generated as the stroke reaches them, so a
/// sample costs at most one small tile. The texture has no pressure field (the stroke is still growing); the
/// stored stroke's grain replaces it on commit.
final class WetGrainMask: CALayer {
    static let tileSize = 96.0
    private(set) var texture: GrainTexture?
    private var resolution = 2.0
    private var tiles = Set<[Int]>()

    override init() {
        super.init()
        actions = ["sublayers": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }

    override init(layer: Any) { super.init(layer: layer) }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Starts a new stroke's mask (`texture` nil: no grain).
    func reset(texture: GrainTexture?, resolution: Double) {
        var t = texture
        t?.pressure = nil
        // Same stroke (seed and cell size): keep the tiles. The strength follows the mean tilt and moves a little
        // while drawing; regenerating every tile for it would cost more than it shows.
        if let t, let current = self.texture, t.seed == current.seed, t.scale == current.scale { return }
        self.texture = t
        self.resolution = max(1, min(4, resolution))
        sublayers = nil
        tiles = []
    }

    /// Makes sure the tiles under `rect` (page points) exist.
    func cover(_ rect: CGRect) {
        guard let texture, !rect.isNull, rect.width.isFinite, rect.height.isFinite else { return }
        let s = Self.tileSize
        let c0 = Int((Double(rect.minX) / s).rounded(.down)), c1 = Int((Double(rect.maxX) / s).rounded(.down))
        let r0 = Int((Double(rect.minY) / s).rounded(.down)), r1 = Int((Double(rect.maxY) / s).rounded(.down))
        guard c1 - c0 < 64, r1 - r0 < 64 else { return }
        for r in r0...r1 {
            for c in c0...c1 where !tiles.contains([c, r]) {
                tiles.insert([c, r])
                let frame = CGRect(x: Double(c) * s, y: Double(r) * s, width: s, height: s)
                let tile = CALayer()
                tile.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
                tile.frame = frame
                tile.contentsGravity = .resize
                tile.contents = GrainMask.image(rect: frame, texture: texture, resolution: resolution)
                addSublayer(tile)
            }
        }
    }

    var tileCount: Int { tiles.count }
}
