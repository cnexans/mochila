import CoreGraphics
import CoreText
import Foundation
import ImageIO
import LecturasCore
import SwiftUI

/// Draws covers: a book's own image (`covers/<id>.jpg`) or the core's generated `CoverLayout` (docs/SPEC.md «Generated
/// covers», D10). The layout is computed entirely in the core; this only draws it — every cluster at the core's x,
/// kerning and ligatures off, no letter-spacing — so the three platforms place the same glyphs (CA11).
enum CoverRenderer {
    /// Cover aspect (2:3).
    static let aspect: CGFloat = 1.5

    /// Corner radii of the cover shape at `width` points (left, right): the layout's 8 / 16 of 1000 units, at least 2 / 4.
    static func corners(width: CGFloat) -> (left: CGFloat, right: CGFloat) {
        (max(2, width * 8 / 1000 * 2), max(4, width * 16 / 1000 * 2))
    }

    /// The cover outline (y-up or y-down: symmetric vertically).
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

    static func font(named name: String, size: CGFloat) -> CTFont {
        FontRegistry.registerBundledFonts()
        return CTFontCreateWithName(name as CFString, size, nil)
    }

    /// A CTLine of one cluster with kerning and ligatures off.
    static func clusterLine(_ text: String, font: CTFont, color: CGColor) -> CTLine {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTKernAttributeName as String): 0,
            NSAttributedString.Key(kCTLigatureAttributeName as String): 0,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    /// Draws `layout` filling `rect` of a y-up context (CoreGraphics' default), clipped to the cover shape.
    static func draw(_ layout: CoverLayout, in ctx: CGContext, rect: CGRect) {
        let s = rect.width / CGFloat(layout.width)
        let c = (left: CGFloat(layout.cornerLeft) * s, right: CGFloat(layout.cornerRight) * s)
        ctx.saveGState()
        ctx.addPath(shape(rect, left: max(c.left, 1), right: max(c.right, 1.5)))
        ctx.clip()
        ctx.setFillColor(CGColors.color(layout.background))
        ctx.fill(rect)
        ctx.setStrokeColor(CGColors.color(layout.ink))
        ctx.setAlpha(0.16)
        ctx.setLineWidth(rect.width * 0.0035)
        for i in 0..<8 {
            let radius = rect.width * (0.22 + CGFloat(i) * 0.055)
            ctx.strokeEllipse(in: CGRect(x: rect.maxX - radius, y: rect.minY - radius,
                                         width: 2 * radius, height: 2 * radius))
        }
        ctx.setAlpha(1)
        // Spine (left edge).
        ctx.setFillColor(CGColors.color(layout.spineShade))
        ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: CGFloat(layout.spineWidth) * s, height: rect.height))
        ctx.setFillColor(CGColors.color(layout.spineLine))
        ctx.fill(CGRect(x: rect.minX + CGFloat(layout.spineWidth) * s, y: rect.minY, width: CGFloat(layout.spineLineWidth) * s,
                        height: rect.height))
        drawBlock(layout.title, layout: layout, ink: layout.ink, in: ctx, rect: rect, scale: s)
        if let a = layout.author { drawBlock(a, layout: layout, ink: layout.ink, in: ctx, rect: rect, scale: s) }
        ctx.restoreGState()
    }

    static func drawBlock(_ block: CoverLayout.Block, layout: CoverLayout, ink: String, in ctx: CGContext, rect: CGRect, scale s: CGFloat) {
        let font = font(named: block.font, size: CGFloat(block.size) * s)
        let color = CGColors.color(ink, alpha: block.alpha)
        ctx.textMatrix = .identity
        for line in block.lines {
            let y = rect.maxY - CGFloat(line.baseline) * s
            for cluster in line.clusters {
                let l = clusterLine(cluster.text, font: font, color: color)
                ctx.textPosition = CGPoint(x: rect.minX + CGFloat(cluster.x) * s, y: y)
                CTLineDraw(l, ctx)
            }
        }
    }

    /// Measured width (points at `size` = the block's size) of a line drawn cluster by cluster: the sum of each
    /// cluster's typographic width plus the layout's tracking — what CA11 compares with the core's `width`.
    static func measuredWidth(_ line: CoverLayout.Line, block: CoverLayout.Block) -> Double {
        let font = font(named: block.font, size: CGFloat(block.size))
        var total = 0.0
        for c in line.clusters {
            total += CTLineGetTypographicBounds(clusterLine(c.text, font: font, color: CGColors.color("#000000")), nil, nil, nil)
        }
        return total + block.tracking * Double(max(0, line.clusters.count - 1))
    }

    /// A bitmap of the generated cover, `pixelWidth` wide (2:3).
    static func image(_ layout: CoverLayout, pixelWidth: Int) -> CGImage? {
        let w = max(8, pixelWidth), h = Int((CGFloat(w) * aspect).rounded())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        draw(layout, in: ctx, rect: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    static func fittedRect(image: CGSize, slot: CGSize) -> CGRect {
        let k = min(slot.width / image.width, slot.height / image.height)
        let w = image.width * k, h = image.height * k
        return CGRect(x: (slot.width - w) / 2, y: (slot.height - h) / 2, width: w, height: h)
    }

    /// A downsampled bitmap of a stored cover image, clipped to the cover shape at `pixelWidth` (2:3 box, aspect-fit).
    static func bookImage(url: URL, pixelWidth: Int) -> CGImage? {
        let w = max(8, pixelWidth), h = Int((CGFloat(w) * aspect).rounded())
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: max(w, h) * 2,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let rect = fittedRect(image: CGSize(width: thumb.width, height: thumb.height),
                              slot: CGSize(width: w, height: h))
        let c = corners(width: rect.width / 2)
        ctx.addPath(shape(rect, left: c.left, right: c.right))
        ctx.clip()
        ctx.draw(thumb, in: rect)
        return ctx.makeImage()
    }
}

/// Decoded cover thumbnails at displayed size × scale (docs/SPEC.md «Focus carousel» Performance): book covers
/// downsampled once, generated covers drawn once into the same cache. Thread-safe.
final class CoverCache: @unchecked Sendable {
    static let shared = CoverCache()

    private let cache = NSCache<NSString, CGImage>()
    private let queue = DispatchQueue(label: "dev.lecturas.covers", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var waiting: [String: [(CGImage?) -> Void]] = [:]

    init() { cache.countLimit = 900 }

    /// Pixel widths are bucketed so nearby sizes share an entry.
    static func bucket(_ px: Int) -> Int {
        let steps = [48, 80, 112, 160, 220, 320, 440, 600, 800, 1100]
        return steps.first { $0 >= px } ?? 1100
    }

    static func key(_ book: Book, px: Int) -> String {
        "\(book.id)|\(book.updatedAt)|\(book.cover.mode.rawValue)|\(book.cover.color ?? "")|\(book.cover.showAuthor)|\(px)"
    }

    func cached(_ book: Book, pixelWidth: Int) -> CGImage? {
        cache.object(forKey: Self.key(book, px: Self.bucket(pixelWidth)) as NSString)
    }

    /// The cover bitmap (from the cache, or decoded / drawn on a background queue). `completion` runs on the main queue.
    func load(_ book: Book, location: LecturasLocation, pixelWidth: Int, completion: @escaping (CGImage?) -> Void) {
        let px = Self.bucket(pixelWidth)
        let key = Self.key(book, px: px)
        if let img = cache.object(forKey: key as NSString) { completion(img); return }
        lock.lock()
        if waiting[key] != nil { waiting[key]!.append(completion); lock.unlock(); return }
        waiting[key] = [completion]
        lock.unlock()
        queue.async { [weak self] in
            let img = Self.render(book, location: location, pixelWidth: px)
            guard let self else { return }
            if let img { self.cache.setObject(img, forKey: key as NSString) }
            self.lock.lock()
            let callbacks = self.waiting.removeValue(forKey: key) ?? []
            self.lock.unlock()
            DispatchQueue.main.async { callbacks.forEach { $0(img) } }
        }
    }

    /// Synchronous render (tests, prefetch).
    static func render(_ book: Book, location: LecturasLocation, pixelWidth px: Int) -> CGImage? {
        if book.cover.mode == .book, book.cover.source != nil {
            let url = location.coverURL(bookId: book.id)
            if let img = CoverRenderer.bookImage(url: url, pixelWidth: px) { return img }
        }
        let variant = CoverLayout.Variant.forWidth(Double(px) / 2)
        let layout = CoverLayout.make(title: book.title, author: book.author, showAuthor: book.cover.showAuthor,
                                      colorId: book.cover.color, variant: variant)
        return CoverRenderer.image(layout, pixelWidth: px)
    }

    func prefetch(_ books: [Book], location: LecturasLocation, pixelWidth: Int) {
        for b in books where cached(b, pixelWidth: pixelWidth) == nil {
            load(b, location: location, pixelWidth: pixelWidth) { _ in }
        }
    }

    func removeAll() { cache.removeAllObjects() }
}
