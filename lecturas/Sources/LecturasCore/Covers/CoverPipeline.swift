import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@_spi(Lecturas) import LibretaCore

/// Rules of the import cover step (docs/SPEC.md «Import pipeline» step 5; `pure/cover.json`).
public enum CoverRules {
    public static let maxLetters = 400
    public static let minCoverage = 0.5
    /// Cover images stored at most this tall (px), JPEG quality 0.85.
    public static let maxPixels = 1200
    public static let jpegQuality = 0.85
    /// Image inputs: ≤ 50 MB and ≤ 100 Mpx (docs/SPEC.md «Security»).
    public static let maxImageBytes = 50_000_000
    public static let maxImagePixels = 100_000_000

    /// A full-page image (a scanned cover with OCR noise) allows this many letters.
    public static let maxLettersFullPage = 1200
    public static let fullPageCoverage = 0.95
    /// Share of non-white pixels of page 1 drawn small that makes it a cover (vector art, coloured backgrounds).
    public static let minInk = 0.4
    /// Height (px) of the small drawing `inkCoverage` measures.
    public static let inkProbePixels = 64

    /// Page 1 looks like a cover (docs/SPEC.md step 5, amended in Implementation decisions «Cover heuristic»): few
    /// letters and either a large image or mostly ink (`ink`: `inkCoverage` of the page drawn small, 0 when not
    /// measured); or a full-page image with up to 1200 letters (OCR noise of a scanned cover).
    public static func looksLikeCover(letters: Int, largestImageCoverage: Double, ink: Double = 0) -> Bool {
        if letters <= maxLetters && (largestImageCoverage >= minCoverage || ink >= minInk) { return true }
        return letters <= maxLettersFullPage && largestImageCoverage >= fullPageCoverage
    }

    /// Whether drawing page 1 small to measure its ink could change the answer.
    public static func needsInk(letters: Int, largestImageCoverage: Double) -> Bool {
        letters <= maxLetters && !looksLikeCover(letters: letters, largestImageCoverage: largestImageCoverage)
    }

    /// Share (0…1, rounded to 0.0001) of pixels of `image`, drawn on white at 48 × 64, that are not near-white (any
    /// channel below 232).
    public static func inkCoverage(_ image: CGImage) -> Double {
        let w = 48, h = 64
        var buf = [UInt8](repeating: 255, count: w * h * 4)
        let ok: Bool = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return 0 }
        var inked = 0
        for p in 0..<(w * h) where buf[p * 4] < 232 || buf[p * 4 + 1] < 232 || buf[p * 4 + 2] < 232 { inked += 1 }
        return (Double(inked) / Double(w * h) * 10_000).rounded() / 10_000
    }
}

/// Renders a PDF page to an image (Apple: CoreGraphics; Android: `PdfRenderer`).
public protocol PageRasterizer: Sendable {
    /// The page (0-based) drawn on white, `height` px tall (width by the page's aspect), nil when it cannot be drawn.
    func render(document: CGPDFDocument, pageIndex: Int, height: Int) -> CGImage?
}

/// Decodes cover images (platform decoder, sRGB), bounded.
public protocol ImageDecoder: Sendable {
    /// The image downsampled so its longest side is ≤ `maxPixels`; `invalid` when it is not an image or over the limits.
    func decode(_ data: Data, maxPixels: Int) throws -> CGImage
}

/// CoreGraphics page rasterizer.
public struct CGPageRasterizer: PageRasterizer {
    public init() {}

    public func render(document: CGPDFDocument, pageIndex: Int, height: Int) -> CGImage? {
        guard let page = document.page(at: pageIndex + 1) else { return nil }
        let size = PDFImporter.pageSize(page)
        guard size.width > 0, size.height > 0 else { return nil }
        let h = max(1, height)
        let w = max(1, Int((Double(h) * size.width / size.height).rounded()))
        guard w <= 8 * h, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let box = page.getBoxRect(.cropBox)
        let rotated = abs(Int(page.rotationAngle) % 180) == 90
        let pageW = rotated ? box.height : box.width, pageH = rotated ? box.width : box.height
        // getDrawingTransform never scales up: draw at the page's size in a context scaled to the target.
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: Double(w) / pageW, y: Double(h) / pageH)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: pageW, height: pageH), rotate: 0,
                                                 preserveAspectRatio: true))
        ctx.clip(to: box)
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }
}

/// ImageIO decoder (JPEG, PNG, GIF, WebP).
public struct CGImageDecoder: ImageDecoder {
    public init() {}

    public func decode(_ data: Data, maxPixels: Int) throws -> CGImage {
        let bad = LibretaError(.invalid, "La imagen no se puede leer (JPEG, PNG, GIF o WebP)")
        guard data.count <= CoverRules.maxImageBytes else { throw LibretaError(.invalid, "La imagen supera 50 MB") }
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(src) as String?,
              [UTType.jpeg.identifier, UTType.png.identifier, UTType.gif.identifier, UTType.webP.identifier].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? Int, let ph = props[kCGImagePropertyPixelHeight] as? Int,
              pw > 0, ph > 0 else { throw bad }
        guard pw * ph <= CoverRules.maxImagePixels else { throw LibretaError(.invalid, "La imagen supera 100 megapíxeles") }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                     kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { throw bad }
        return img
    }
}

/// Writing covers and their mean color.
public enum CoverImages {
    /// JPEG (quality 0.85) of `image` scaled so it is at most `CoverRules.maxPixels` tall, on white.
    public static func jpeg(_ image: CGImage) throws -> Data {
        let scale = min(1, Double(CoverRules.maxPixels) / Double(max(image.height, 1)))
        let w = max(1, Int((Double(image.width) * scale).rounded())), h = max(1, Int((Double(image.height) * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw LibretaError(.io, "No se puede preparar la portada") }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let flat = ctx.makeImage() else { throw LibretaError(.io, "No se puede preparar la portada") }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LibretaError(.io, "No se puede escribir la portada")
        }
        CGImageDestinationAddImage(dest, flat, [kCGImageDestinationLossyCompressionQuality: CoverRules.jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw LibretaError(.io, "No se puede escribir la portada") }
        return out as Data
    }

    /// Mean color over a 16 × 24 downsample, «#RRGGBB».
    public static func meanColor(_ image: CGImage) -> String {
        let w = 16, h = 24
        var buf = [UInt8](repeating: 255, count: w * h * 4)
        let ok: Bool = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return "#3A3A3C" }
        var r = 0, g = 0, b = 0
        for i in 0..<(w * h) { r += Int(buf[i * 4]); g += Int(buf[i * 4 + 1]); b += Int(buf[i * 4 + 2]) }
        let n = w * h
        func avg(_ v: Int) -> Int { (v + n / 2) / n }
        return String(format: "#%02X%02X%02X", avg(r), avg(g), avg(b))
    }

    /// Writes the cover JPEG atomically and returns its mean color.
    static func store(_ image: CGImage, at url: URL) throws -> String {
        let data = try jpeg(image)
        do { try data.write(to: url, options: .atomic) } catch {
            throw LibretaError(.io, "No se puede guardar la portada: \(SystemErrorText.spanish(error))")
        }
        return meanColor(image)
    }
}
