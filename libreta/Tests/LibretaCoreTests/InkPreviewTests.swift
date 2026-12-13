import XCTest
import Foundation
import CoreGraphics
import ImageIO
@_spi(Lecturas) @testable import LibretaCore

/// Opt-in visual check of the Ink corpus: `LIBRETA_INK_PREVIEW=/some/dir swift test --filter InkPreviewTests`
/// writes one PNG per `ink.outline` case of conformance/ink/outlines.json (outline filled with its paint over the
/// centerline in red, pencil grain applied) plus a contact sheet. Skipped when the variable is unset.
final class InkPreviewTests: XCTestCase {
    func test_writePreviews() throws {
        guard let dir = ProcessInfo.processInfo.environment["LIBRETA_INK_PREVIEW"], !dir.isEmpty else {
            throw XCTSkip("LIBRETA_INK_PREVIEW not set")
        }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let corpus = ConformanceTests.root.appendingPathComponent("ink/outlines.json")
        let cases = try JSONValue.parse(Data(contentsOf: corpus))["cases"]?.arrayValue ?? []
        for c in cases where c["fn"]?.stringValue == "ink.outline" {
            let name = c["name"]?.stringValue ?? "case"
            let input = c["in"] ?? .null
            let style = try StrokeStyle(json: input["style"])
            let pts = try StoragePure.points(input["points"])
            let outline = InkGeometry.outline(points: pts, style: style, seed: try InkConformance.seed(input["seed"]))
            guard !outline.paths.isEmpty, outline.bounds.w < 5000, outline.bounds.h < 5000 else { continue }
            let png = try Self.render(outline, centerline: pts.map(\.point), scale: 4)
            try png.write(to: out.appendingPathComponent("\(name).png"))
        }
    }

    static func render(_ o: InkOutline, centerline: [Point], scale: Double) throws -> Data {
        let b = o.bounds.outsetBy(4)
        let w = Int((b.w * scale).rounded(.up)), h = Int((b.h * scale).rounded(.up))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw LibretaError(.io, "ctx") }
        ctx.setFillColor(CGColor(red: 1, green: 0.99, blue: 0.96, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Page coordinates (y down) → bitmap.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        ctx.translateBy(x: -CGFloat(b.x), y: -CGFloat(b.y))
        let path = CGMutablePath()
        for p in o.paths {
            for cmd in p.commands {
                switch cmd {
                case .move(let q): path.move(to: CGPoint(x: q.x, y: q.y))
                case .line(let q): path.addLine(to: CGPoint(x: q.x, y: q.y))
                case .quad(let c1, let q): path.addQuadCurve(to: CGPoint(x: q.x, y: q.y), control: CGPoint(x: c1.x, y: c1.y))
                case .cubic(let c1, let c2, let q):
                    path.addCurve(to: CGPoint(x: q.x, y: q.y), control1: CGPoint(x: c1.x, y: c1.y), control2: CGPoint(x: c2.x, y: c2.y))
                case .close: path.closeSubpath()
                }
            }
        }
        let c = o.paint.color
        let alpha = Double(c.a) / 255 * o.paint.opacity
        if o.paint.blend == .multiply { ctx.setBlendMode(.multiply) }
        if let grain = o.paint.grain {
            // Grain: fill into a mask modulated per device pixel.
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip(using: .winding)
            let step = 1 / scale
            var y = b.minY
            while y < b.maxY {
                var x = b.minX
                while x < b.maxX {
                    let a = InkGeometry.grainAlpha(x: x, y: y, texture: grain) * alpha
                    ctx.setFillColor(CGColor(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255, alpha: a))
                    ctx.fill(CGRect(x: x, y: y, width: step, height: step))
                    x += step
                }
                y += step
            }
            ctx.restoreGState()
        } else {
            ctx.setFillColor(CGColor(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255, alpha: alpha))
            ctx.addPath(path)
            ctx.fillPath(using: .winding)
        }
        ctx.setBlendMode(.normal)
        ctx.setStrokeColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 0.6))
        ctx.setLineWidth(0.6 / scale)
        if let f = centerline.first {
            ctx.move(to: CGPoint(x: f.x, y: f.y))
            for p in centerline.dropFirst() { ctx.addLine(to: CGPoint(x: p.x, y: p.y)) }
            ctx.strokePath()
        }
        guard let img = ctx.makeImage() else { throw LibretaError(.io, "img") }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw LibretaError(.io, "png") }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }
}
