import Foundation
import CryptoKit
import CoreGraphics
import ImageIO

/// Content sniffing and inspection of asset bytes.
public enum AssetInspector {
    /// Mime type from magic bytes (the file name is never trusted): png, jpeg, gif, webp, heic/heif, avif, tiff,
    /// bmp, pdf; `application/octet-stream` otherwise.
    public static func mimeType(of data: Data) -> String {
        let b = [UInt8](data.prefix(16))
        func starts(_ sig: [UInt8], at offset: Int = 0) -> Bool {
            b.count >= offset + sig.count && Array(b[offset..<offset + sig.count]) == sig
        }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if starts(Array("GIF87a".utf8)) || starts(Array("GIF89a".utf8)) { return "image/gif" }
        if starts(Array("RIFF".utf8)) && starts(Array("WEBP".utf8), at: 8) { return "image/webp" }
        if starts(Array("ftyp".utf8), at: 4) {
            let brand = b.count >= 12 ? String(bytes: b[8..<12], encoding: .ascii) ?? "" : ""
            if ["heic", "heix", "hevc", "hevx", "heim", "heis"].contains(brand) { return "image/heic" }
            if ["mif1", "msf1"].contains(brand) { return "image/heif" }
            if brand == "avif" || brand == "avis" { return "image/avif" }
        }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "image/tiff" }
        if starts([0x42, 0x4D]) { return "image/bmp" }
        if starts(Array("%PDF-".utf8)) { return "application/pdf" }
        return "application/octet-stream"
    }

    /// `mimeType(of:)` of a file's first bytes.
    public static func mimeType(ofFile url: URL) -> String {
        guard let h = FileHandle(forReadingAtPath: url.path) else { return "application/octet-stream" }
        defer { try? h.close() }
        return mimeType(of: (try? h.read(upToCount: 16)) ?? Data())
    }

    /// Stored pixel size (orientation not applied) and EXIF orientation of an image file, read from its header.
    public static func imageInfo(ofFile url: URL) -> (width: Int, height: Int, orientation: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0 else { return nil }
        return (w, h, (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
    }

    /// `pdfPageCount(of:)` of a file (read through CoreGraphics' data provider, not loaded into memory).
    public static func pdfPageCount(ofFile url: URL) -> Int? {
        guard let provider = CGDataProvider(url: url as CFURL), let doc = CGPDFDocument(provider) else { return nil }
        return readablePageCount(doc)
    }

    /// Page count of an open document; nil when it needs a password, or (as `PDFImporter.open`) has at most 2000
    /// pages and one of them cannot be read.
    static func readablePageCount(_ doc: CGPDFDocument) -> Int? {
        if doc.isEncrypted && !doc.isUnlocked { _ = doc.unlockWithPassword("") }
        if doc.isEncrypted && !doc.isUnlocked { return nil }
        let count = doc.numberOfPages
        if count > 0, count <= PDFLimits.maxPages {
            for i in 1...count where doc.page(at: i) == nil { return nil }
        }
        return count
    }

    /// Lowercase hex sha256 (the asset id).
    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Pixel size with the EXIF orientation applied (90° orientations swap), nil when not decodable.
    public static func imageSize(of data: Data) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0 else { return nil }
        if let o = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (5...8).contains(o) { return (h, w) }
        return (w, h)
    }

    /// EXIF orientation (1 when absent).
    static func orientation(of data: Data) -> Int {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return 1 }
        return (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    }

    /// Page count of a PDF (nil when it cannot be opened; encrypted PDFs that need a password count as unreadable).
    public static func pdfPageCount(of data: Data) -> Int? {
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else { return nil }
        return readablePageCount(doc)
    }
}
