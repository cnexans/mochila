import CoreGraphics
import CoreText
import Foundation
import ImageIO
@_spi(Lecturas) import LibretaCore
import LecturasCore
import UniformTypeIdentifiers

/// `lecturas cover <libro> --png <out> [--width px]`: draws the book's cover as the apps do (docs/SPEC.md «Generated
/// covers»): the generated `CoverLayout` cluster by cluster at the core's x (kerning and ligatures off), or the book's
/// own image (`covers/<id>.jpg`) aspect-filled into the 2:3 box. The cover fonts (`shared/fonts/`) are looked up in
/// `LECTURAS_FONTS`, then `<prefix>/share/lecturas/fonts` next to the installed binary (`make install` copies them),
/// then the source tree.
enum CoverPNG {
    static let aspect = 1.5

    static func fontDirectory() -> URL? {
        var dirs: [URL] = []
        if let env = ProcessInfo.processInfo.environment["LECTURAS_FONTS"], !env.isEmpty { dirs.append(URL(fileURLWithPath: env)) }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        dirs.append(exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("share/lecturas/fonts"))
        // Sources/lecturas/CLI/CoverPNG.swift → <repo>/shared/fonts
        dirs.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("shared/fonts"))
        let needed = ["STIXTwoText-SemiBold.ttf", "Inter-Medium.ttf"]
        return dirs.first { d in needed.allSatisfy { FileManager.default.fileExists(atPath: d.appendingPathComponent($0).path) } }
    }

    static var registered = false

    static func registerFonts() throws {
        guard !registered else { return }
        guard let dir = fontDirectory() else {
            throw LibretaError(.notFound, "No encuentro las fuentes de las portadas",
                               hint: "Indicá la carpeta shared/fonts de Lecturas con LECTURAS_FONTS")
        }
        for name in ["STIXTwoText-SemiBold.ttf", "Inter-Medium.ttf"] {
            CTFontManagerRegisterFontsForURL(dir.appendingPathComponent(name) as CFURL, .process, nil)
        }
        registered = true
    }

    static func color(_ hex: String, alpha: Double? = nil) -> CGColor {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0
        let r, g, b, a: Double
        if s.count == 8 {
            r = Double((v >> 24) & 0xFF) / 255; g = Double((v >> 16) & 0xFF) / 255; b = Double((v >> 8) & 0xFF) / 255; a = Double(v & 0xFF) / 255
        } else {
            r = Double((v >> 16) & 0xFF) / 255; g = Double((v >> 8) & 0xFF) / 255; b = Double(v & 0xFF) / 255; a = 1
        }
        return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha ?? a)
    }

    static func shape(_ r: CGRect, left: CGFloat, right: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + left, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - right, y: r.minY))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + right), radius: right)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - right))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - right, y: r.maxY), radius: right)
        p.addLine(to: CGPoint(x: r.minX + left, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - left), radius: left)
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + left))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + left, y: r.minY), radius: left)
        p.closeSubpath()
        return p
    }

    static func context(width w: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: Int((Double(w) * aspect).rounded()), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// The generated cover `width` pixels wide.
    static func generated(_ layout: CoverLayout, width: Int) throws -> CGImage? {
        try registerFonts()
        guard let ctx = context(width: width) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height)
        let s = rect.width / CGFloat(layout.width)
        ctx.addPath(shape(rect, left: max(CGFloat(layout.cornerLeft) * s, 1), right: max(CGFloat(layout.cornerRight) * s, 1.5)))
        ctx.clip()
        ctx.setFillColor(color(layout.background)); ctx.fill(rect)
        ctx.setFillColor(color(layout.spineShade))
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(layout.spineWidth) * s, height: rect.height))
        ctx.setFillColor(color(layout.spineLine))
        ctx.fill(CGRect(x: CGFloat(layout.spineWidth) * s, y: 0, width: CGFloat(layout.spineLineWidth) * s, height: rect.height))
        for block in [layout.title] + (layout.author.map { [$0] } ?? []) {
            let font = CTFontCreateWithName(block.font as CFString, CGFloat(block.size) * s, nil)
            let ink = color(layout.ink, alpha: block.alpha)
            ctx.textMatrix = .identity
            for line in block.lines {
                for cluster in line.clusters {
                    let attrs: [NSAttributedString.Key: Any] = [
                        NSAttributedString.Key(kCTFontAttributeName as String): font,
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
                        NSAttributedString.Key(kCTKernAttributeName as String): 0,
                        NSAttributedString.Key(kCTLigatureAttributeName as String): 0,
                    ]
                    let l = CTLineCreateWithAttributedString(NSAttributedString(string: cluster.text, attributes: attrs))
                    ctx.textPosition = CGPoint(x: CGFloat(cluster.x) * s, y: rect.maxY - CGFloat(line.baseline) * s)
                    CTLineDraw(l, ctx)
                }
            }
        }
        return ctx.makeImage()
    }

    /// The book's own cover image aspect-filled into the 2:3 box, clipped to the cover shape.
    static func bookImage(_ url: URL, width: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let ctx = context(width: width) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height)
        ctx.interpolationQuality = .high
        ctx.addPath(shape(rect, left: max(2, rect.width * 0.016), right: max(4, rect.width * 0.032)))
        ctx.clip()
        let scale = max(rect.width / CGFloat(img.width), rect.height / CGFloat(img.height))
        let w = CGFloat(img.width) * scale, h = CGFloat(img.height) * scale
        ctx.draw(img, in: CGRect(x: (rect.width - w) / 2, y: (rect.height - h) / 2, width: w, height: h))
        return ctx.makeImage()
    }

    static func write(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LibretaError(.io, "No se pudo escribir \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw LibretaError(.io, "No se pudo escribir \(url.lastPathComponent)") }
    }
}
