import Foundation
import CoreGraphics
import ImageIO

// The CoreGraphics renderer of display lists (Apple apps, PDF/PNG export, `libreta render`). Android has its own
// (Canvas) with the same semantics; see docs/CORE_API.md "Render".

/// Where a renderer gets PDF pages and images of the library.
public protocol DisplayListAssets: AnyObject {
    /// Page `index` (0-based) of a PDF asset, nil when missing or unreadable.
    func pdfPage(assetId: String, index: Int) -> CGPDFPage?
    /// A decoded image asset (orientation already applied by the importer), nil when missing or unreadable.
    func image(assetId: String) -> CGImage?
}

/// Draws text boxes and labels: text layout is platform work (CoreText / TextKit on Apple, Android text layout),
/// so the core delegates it. `context` is in page coordinates (points, origin top-left, y down).
public protocol TextBoxDrawing {
    /// A text box: Markdown (or plain) text in `item.data.frame`, with the formulas of `item.data.math` drawn as
    /// vector paths (`MathSVG.items`) and failed formulas as their TeX source in red.
    func draw(_ item: TextBoxItem, in context: CGContext, renderer: CGDisplayListRenderer)
    /// A cover / UI label: `text` centered in `frame`, wrapped to the frame's lines and truncated with "…".
    func drawLabel(_ text: String, frame: Rect, size: Double, color: RGBAColor, weight: Int, in context: CGContext)
}

/// The text drawer used when none is passed explicitly (the CLI and the apps install theirs at launch; LibretaCore
/// itself has no text layout engine, so without one text boxes and labels are left out of PNG/PDF output).
public enum TextBoxDrawers {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: TextBoxDrawing?

    public static var standard: TextBoxDrawing? {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}

/// Assets read from a library, decoded once and cached (per renderer / export).
public final class StoreDisplayListAssets: DisplayListAssets {
    let store: LibretaStore
    private var documents: [String: CGPDFDocument] = [:]
    private var images: [String: CGImage] = [:]
    private var missing: Set<String> = []

    public init(store: LibretaStore) { self.store = store }

    public func pdfDocument(assetId: String) -> CGPDFDocument? {
        if let d = documents[assetId] { return d }
        guard !missing.contains(assetId), let data = try? store.assetData(assetId), let doc = PDFDocumentLoader.open(data) else {
            missing.insert(assetId)
            return nil
        }
        documents[assetId] = doc
        return doc
    }

    public func pdfPage(assetId: String, index: Int) -> CGPDFPage? {
        guard index >= 0, let doc = pdfDocument(assetId: assetId), index < doc.numberOfPages else { return nil }
        return doc.page(at: index + 1)
    }

    public func image(assetId: String) -> CGImage? {
        if let i = images[assetId] { return i }
        guard !missing.contains(assetId), let data = try? store.assetData(assetId), let img = ImageDecoding.cgImage(data) else {
            missing.insert(assetId)
            return nil
        }
        images[assetId] = img
        return img
    }
}

enum ImageDecoding {
    /// First image of the data with the EXIF orientation applied (the importer stores most images already
    /// upright), refusing more than `ImageImport` allows.
    static func cgImage(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0 else { return nil }
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            let (px, overflow) = w.multipliedReportingOverflow(by: h)
            if overflow || px > 100_000_000 { return nil }
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            if orientation != 1 {
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceThumbnailMaxPixelSize: max(w, h)]
                return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            }
        }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

/// Draws display lists with CoreGraphics. The context must be in page coordinates: points, origin top-left, y down
/// (for a bitmap or PDF context: translate by the height and flip y first, as `PageImageExporter` does).
public final class CGDisplayListRenderer {
    public let assets: DisplayListAssets?
    public let textDrawer: TextBoxDrawing?
    /// Device pixels per point, used for the pencil grain mask resolution (bitmap scale; 4 for PDF).
    public var grainResolution: Double = 2

    public init(assets: DisplayListAssets?, textDrawer: TextBoxDrawing? = TextBoxDrawers.standard) {
        self.assets = assets
        self.textDrawer = textDrawer
    }

    /// Fills the background color (unless clear) and draws every layer in order.
    public func draw(_ list: DisplayList, in ctx: CGContext, fillBackground: Bool = true) {
        if fillBackground, list.background.a > 0 {
            ctx.setFillColor(cgColor(list.background))
            ctx.fill(CGRect(x: 0, y: 0, width: list.size.width, height: list.size.height))
        }
        for layer in DisplayLayer.allCases {
            for item in list.layers[layer] ?? [] { draw(item, in: ctx) }
        }
    }

    public func draw(_ items: [DisplayItem], in ctx: CGContext) {
        for item in items { draw(item, in: ctx) }
    }

    public func draw(_ item: DisplayItem, in ctx: CGContext) {
        switch item {
        case .fill(let path, let paint):
            fill(path, paint: paint, in: ctx)
        case .stroke(let path, let style):
            ctx.saveGState()
            ctx.addPath(Self.cgPath(path))
            ctx.setStrokeColor(cgColor(style.color))
            ctx.setLineWidth(style.width)
            ctx.setLineCap(.butt)
            if !style.dash.isEmpty { ctx.setLineDash(phase: 0, lengths: style.dash.map { CGFloat($0) }) }
            ctx.strokePath()
            ctx.restoreGState()
        case .pdfPage(let assetId, let index, let rect):
            guard let page = assets?.pdfPage(assetId: assetId, index: index) else { return }
            Self.drawPDFPage(page, in: rect, context: ctx)
        case .image(let assetId, let frame, let rotation, let crop):
            guard let image = assets?.image(assetId: assetId) else { return }
            Self.drawImage(image, frame: frame, rotation: rotation, crop: crop, in: ctx)
        case .text(let t):
            textDrawer?.draw(t, in: ctx, renderer: self)
        case .label(let text, let frame, let size, let color, let weight):
            textDrawer?.drawLabel(text, frame: frame, size: size, color: color, weight: weight, in: ctx)
        case .clipped(let path, let items):
            ctx.saveGState()
            ctx.addPath(Self.cgPath(path))
            ctx.clip(using: path.fillRule == .evenOdd ? .evenOdd : .winding)
            for i in items { draw(i, in: ctx) }
            ctx.restoreGState()
        }
    }

    func fill(_ path: VectorPath, paint: Paint, in ctx: CGContext) {
        guard !path.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if paint.blend == .multiply { ctx.setBlendMode(.multiply) }
        var color = paint.color
        let alpha = Double(color.a) / 255 * max(0, min(1, paint.opacity))
        color.a = 255
        ctx.setFillColor(cgColor(color, alpha: alpha))
        let cg = Self.cgPath(path)
        let rule: CGPathFillRule = path.fillRule == .evenOdd ? .evenOdd : .winding
        if let grain = paint.grain, grain.strength > 0, let mask = grainMask(for: path, texture: grain) {
            ctx.addPath(cg)
            ctx.clip(using: rule)
            ctx.clip(to: mask.rect, mask: mask.image)
            ctx.addRect(mask.rect)
            ctx.fillPath()
            return
        }
        ctx.addPath(cg)
        ctx.fillPath(using: rule)
    }

    /// Alpha mask of the pencil grain over the path's bounds (`InkGeometry.grainAlpha` sampled at pixel centers,
    /// `grainResolution` pixels per point, at most 2048 px a side).
    func grainMask(for path: VectorPath, texture: GrainTexture) -> (image: CGImage, rect: CGRect)? {
        guard let b = path.controlBounds, b.w > 0, b.h > 0 else { return nil }
        let res = max(0.25, min(8, grainResolution))
        let pw = max(1, min(2048, Int((b.w * res).rounded(.up)))), ph = max(1, min(2048, Int((b.h * res).rounded(.up))))
        var bytes = [UInt8](repeating: 0, count: pw * ph)
        let sx = b.w / Double(pw), sy = b.h / Double(ph)
        for j in 0..<ph {
            // `clip(to:mask:)` puts the image's first row at the rect's maxY: the bottom of a y-down context.
            let y = b.maxY - (Double(j) + 0.5) * sy
            for i in 0..<pw {
                let x = b.x + (Double(i) + 0.5) * sx
                let a = InkGeometry.grainAlpha(x: x, y: y, texture: texture)
                bytes[j * pw + i] = UInt8(max(0, min(255, (a * 255).rounded())))
            }
        }
        // A gray (not mask) image: its values act as alpha (255 = painted).
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: pw, height: ph, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: pw,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return (image, CGRect(x: b.x, y: b.y, width: b.w, height: b.h))
    }

    // MARK: Primitives

    public static func cgPath(_ path: VectorPath) -> CGPath {
        let p = CGMutablePath()
        for c in path.commands {
            switch c {
            case .move(let a): p.move(to: CGPoint(x: a.x, y: a.y))
            case .line(let a): p.addLine(to: CGPoint(x: a.x, y: a.y))
            case .quad(let c1, let a): p.addQuadCurve(to: CGPoint(x: a.x, y: a.y), control: CGPoint(x: c1.x, y: c1.y))
            case .cubic(let c1, let c2, let a):
                p.addCurve(to: CGPoint(x: a.x, y: a.y), control1: CGPoint(x: c1.x, y: c1.y), control2: CGPoint(x: c2.x, y: c2.y))
            case .close: p.closeSubpath()
            }
        }
        return p
    }

    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    public func cgColor(_ c: RGBAColor, alpha: Double? = nil) -> CGColor {
        Self.cgColor(c, alpha: alpha)
    }

    public static func cgColor(_ c: RGBAColor, alpha: Double? = nil) -> CGColor {
        let comps: [CGFloat] = [CGFloat(c.r) / 255, CGFloat(c.g) / 255, CGFloat(c.b) / 255, CGFloat(alpha ?? Double(c.a) / 255)]
        return CGColor(colorSpace: sRGB, components: comps)!
    }

    /// A PDF page (crop box, rotation applied) scaled into `rect` of a y-down context, as vectors.
    public static func drawPDFPage(_ page: CGPDFPage, in rect: Rect, context ctx: CGContext) {
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0, rect.w > 0, rect.h > 0 else { return }
        let rotation = ((Int(page.rotationAngle) % 360) + 360) % 360
        let rotated = rotation == 90 || rotation == 270
        let pw = rotated ? box.height : box.width, ph = rotated ? box.width : box.height
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: CGRect(x: rect.x, y: rect.y, width: rect.w, height: rect.h))
        // Into a y-up box of the rotated page size whose origin is the rect's bottom-left.
        ctx.translateBy(x: rect.x, y: rect.y + rect.h)
        ctx.scaleBy(x: rect.w / pw, y: -rect.h / ph)
        // Rotation (PDF /Rotate is clockwise).
        switch rotation {
        case 90: ctx.translateBy(x: 0, y: ph); ctx.rotate(by: -.pi / 2)
        case 180: ctx.translateBy(x: pw, y: ph); ctx.rotate(by: .pi)
        case 270: ctx.translateBy(x: pw, y: 0); ctx.rotate(by: .pi / 2)
        default: break
        }
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.clip(to: box)
        ctx.interpolationQuality = .high
        ctx.drawPDFPage(page)
    }

    /// An image into `frame` rotated by `rotation` degrees (clockwise) about its center, showing `crop` (image px,
    /// origin top-left) or the whole image.
    public static func drawImage(_ image: CGImage, frame: Rect, rotation: Double, crop: Rect?, in ctx: CGContext) {
        var img = image
        if let crop {
            let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let r = CGRect(x: crop.x, y: crop.y, width: crop.w, height: crop.h).intersection(full).integral
            guard !r.isEmpty, let c = image.cropping(to: r) else { return }
            img = c
        }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: frame.center.x, y: frame.center.y)
        if rotation != 0 { ctx.rotate(by: rotation * .pi / 180) }
        // Images draw y-up: flip locally.
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: -frame.w / 2, y: -frame.h / 2, width: frame.w, height: frame.h))
    }
}

/// Opens PDF data with CoreGraphics (unlocking with the empty password when the file only has an owner password).
enum PDFDocumentLoader {
    static func open(_ data: Data) -> CGPDFDocument? {
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else { return nil }
        if doc.isEncrypted && !doc.isUnlocked { _ = doc.unlockWithPassword("") }
        return doc.isUnlocked ? doc : nil
    }
}
