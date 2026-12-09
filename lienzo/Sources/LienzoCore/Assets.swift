import Foundation
import CryptoKit
#if canImport(ImageIO)
import ImageIO
#endif

/// Mime detection and image inspection for assets.
public enum AssetInspector {
    /// Detects the mime type from magic bytes, falling back to the file extension.
    public static func mimeType(of data: Data, fileName: String? = nil) -> String {
        let b = [UInt8](data.prefix(16))
        func starts(_ sig: [UInt8], at offset: Int = 0) -> Bool {
            b.count >= offset + sig.count && Array(b[offset..<offset + sig.count]) == sig
        }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if starts([0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
        if starts([0x52, 0x49, 0x46, 0x46]) && starts([0x57, 0x45, 0x42, 0x50], at: 8) { return "image/webp" }
        if starts([0x66, 0x74, 0x79, 0x70], at: 4) {
            let brand = b.count >= 12 ? String(bytes: b[8..<12], encoding: .ascii) ?? "" : ""
            if ["heic", "heix", "hevc", "heim", "heis", "mif1", "msf1"].contains(brand) { return "image/heic" }
            if brand == "avif" { return "image/avif" }
        }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "image/tiff" }
        if starts([0x42, 0x4D]) { return "image/bmp" }
        if starts([0x25, 0x50, 0x44, 0x46]) { return "application/pdf" }
        if isICO(data) { return "image/x-icon" }
        if let head = String(data: data.prefix(512), encoding: .utf8), head.contains("<svg") { return "image/svg+xml" }
        let ext = (fileName.map { ($0 as NSString).pathExtension.lowercased() }) ?? ""
        let byExt: [String: String] = [
            "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
            "heic": "image/heic", "heif": "image/heif", "tif": "image/tiff", "tiff": "image/tiff", "bmp": "image/bmp",
            "svg": "image/svg+xml", "pdf": "application/pdf", "txt": "text/plain", "md": "text/markdown", "ico": "image/x-icon",
        ]
        return byExt[ext] ?? "application/octet-stream"
    }

    /// Windows icon (`.ico`): reserved 0, type 1, 1…255 images, and the directory fits in the data.
    static func isICO(_ data: Data) -> Bool {
        let b = [UInt8](data.prefix(6))
        guard b.count == 6, b[0] == 0, b[1] == 0, b[2] == 1, b[3] == 0 else { return false }
        let count = Int(b[4]) | Int(b[5]) << 8
        return count > 0 && data.count >= 6 + 16 * count
    }

    /// Largest entry of an icon directory (width/height byte 0 means 256).
    static func icoSize(_ data: Data) -> (width: Int, height: Int)? {
        guard isICO(data) else { return nil }
        let b = [UInt8](data.prefix(6 + 16 * 255))
        let count = Int(b[4]) | Int(b[5]) << 8
        var best: (width: Int, height: Int)?
        for i in 0..<count {
            let o = 6 + 16 * i
            let w = b[o] == 0 ? 256 : Int(b[o]), h = b[o + 1] == 0 ? 256 : Int(b[o + 1])
            if best == nil || w * h > best!.width * best!.height { best = (w, h) }
        }
        return best
    }

    /// Pixel size of an image (nil when not decodable). Icons (`.ico`) report their largest entry.
    public static func imageSize(of data: Data) -> (width: Int, height: Int)? {
        if let ico = icoSize(data) { return ico }
        #if canImport(ImageIO)
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        // EXIF orientations 5-8 rotate by 90 degrees.
        if let o = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (5...8).contains(o) { return (h, w) }
        return (w, h)
        #else
        return nil
        #endif
    }

    /// Declared pixels (width × height) an image card may have (128 Mi ≈ 134 megapixels: a 100-megapixel photo fits).
    /// Decoding an image costs memory in proportion to its pixels, not its bytes: a 2 MB PNG can declare 140000 × 140000
    /// one-bit pixels (20 GB to decode), so `importAsset(…, requireImage: true)` refuses larger ones, and apps should not
    /// decode an asset past it (`fitsImageBudget`).
    public static let maxImagePixels = 1 << 27

    /// True when an image of `width` × `height` pixels is within `maxImagePixels` (false for a non-positive side).
    public static func fitsImageBudget(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        let (px, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && px <= maxImagePixels
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension LienzoStore {
    /// Asset metadata by id (sha256 hex).
    public func asset(_ id: String) throws -> Asset? {
        try db.queryOne("SELECT * FROM assets WHERE id = ?", [id]).map(Asset.init(row:))
    }

    /// All assets ordered by creation.
    public func assets() throws -> [Asset] {
        try db.query("SELECT * FROM assets ORDER BY created_at").map(Asset.init(row:))
    }

    /// File URL of the asset bytes.
    public func assetURL(_ id: String) -> URL { location.assetURL(id) }

    /// Bytes of an asset.
    public func assetData(_ id: String) throws -> Data {
        do { return try Data(contentsOf: assetURL(id)) } catch {
            throw LienzoError(.io, "cannot read asset \(id): \(error.localizedDescription)")
        }
    }

    /// Stores bytes as an asset (deduplicated by sha256). Writes `assets/<sha256>` atomically and
    /// records mime, size, original name and image pixel size. Not part of the change log.
    /// With `requireImage`, content whose bytes are not an image (magic bytes / SVG markup: the file name
    /// and a declared mime are not trusted), or an image that declares more than `AssetInspector.maxImagePixels`
    /// pixels (an image bomb), throws `invalid` BEFORE anything is stored, so a failed `add image` / paste leaves no
    /// orphan asset behind (assets are never collected).
    @discardableResult
    public func importAsset(data: Data, originalName: String? = nil, mime: String? = nil,
                            requireImage: Bool = false) throws -> Asset {
        guard !data.isEmpty else { throw LienzoError(.invalid, "empty file") }
        let id = AssetInspector.sha256(data)
        if requireImage {
            let sniffed = AssetInspector.mimeType(of: data)
            guard sniffed.hasPrefix("image/") else {
                throw Self.notAnImage(originalName, mime: mime ?? AssetInspector.mimeType(of: data, fileName: originalName))
            }
            if let size = AssetInspector.imageSize(of: data), !AssetInspector.fitsImageBudget(width: size.width, height: size.height) {
                throw Self.imageTooLarge(originalName, width: size.width, height: size.height)
            }
        }
        let file = assetURL(id)
        if !FileManager.default.fileExists(atPath: file.path) {
            do {
                try FileManager.default.createDirectory(at: location.assetsURL, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            } catch {
                throw LienzoError(.io, "cannot write asset: \(error.localizedDescription)")
            }
        }
        if let existing = try asset(id) { return existing }
        let detected = mime ?? AssetInspector.mimeType(of: data, fileName: originalName)
        let size = detected.hasPrefix("image/") ? AssetInspector.imageSize(of: data) : nil
        let asset = Asset(id: id, mime: detected, size: data.count, originalName: originalName,
                          width: size?.width, height: size?.height)
        try db.writeTransaction {
            try db.run("INSERT OR IGNORE INTO assets (id, mime, size, original_name, width, height, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                       [asset.id, asset.mime, asset.size, asset.originalName, asset.width, asset.height, asset.createdAt])
        }
        return try self.asset(id) ?? asset
    }

    /// `mime`: the type the name or the caller claimed (shown unless it claims an image).
    static func notAnImage(_ name: String?, mime: String) -> LienzoError {
        let detail = mime.hasPrefix("image/") ? "its content is not image data" : mime
        return LienzoError(.invalid, "\(name ?? "the content") is not an image (\(detail))",
                           hint: "supported: png, jpeg, gif, webp, heic, avif, tiff, bmp, svg")
    }

    /// An image past `AssetInspector.maxImagePixels`.
    static func imageTooLarge(_ name: String?, width: Int, height: Int) -> LienzoError {
        LienzoError(.invalid, "\(name ?? "the image") is too large: \(width)×\(height) pixels (at most \(AssetInspector.maxImagePixels / 1_000_000) megapixels)",
                    hint: "scale the image down before adding it")
    }

    /// Imports a local file as an asset (`requireImage`: see `importAsset(data:)`).
    @discardableResult
    public func importAsset(fileURL: URL, requireImage: Bool = false) throws -> Asset {
        let data: Data
        do { data = try Data(contentsOf: fileURL) } catch {
            throw LienzoError(.io, "cannot read \(fileURL.path): \(error.localizedDescription)")
        }
        return try importAsset(data: data, originalName: fileURL.lastPathComponent, requireImage: requireImage)
    }

    /// Downloads a remote image (http/https) and imports it as an asset, under the link previewer's transport rules
    /// (`LinkPreviewer.download`): no cookies or cache, `Accept-Encoding: identity` (no decompression bomb), at most
    /// `LinkPreviewer.maxImageBytes` (5 MB) read, redirects followed by hand (≤ `maxRedirects`, each hop checked), private
    /// network addresses refused unless the URL itself is on the user's network, 8 s per request within 20 s, and
    /// recorded fixtures (`LIENZO_HTTP_FIXTURES`) in tests. A `file://` URL imports the local file. Throws `network`
    /// when the download fails or previews are disabled (`LIENZO_NO_NETWORK`), `invalid` for other schemes and for
    /// content that is not an acceptable image (with `requireImage`).
    @discardableResult
    public func importAsset(remoteURL: URL, using previewer: LinkPreviewer = LinkPreviewer(),
                            requireImage: Bool = false) async throws -> Asset {
        guard let scheme = remoteURL.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            if remoteURL.isFileURL { return try importAsset(fileURL: remoteURL, requireImage: requireImage) }
            throw LienzoError(.invalid, "unsupported URL: \(remoteURL.absoluteString)")
        }
        guard previewer.isEnabled else {
            throw LienzoError(.network, "network disabled (LIENZO_NO_NETWORK)",
                              hint: "download the image and pass its file path, or unset LIENZO_NO_NETWORK")
        }
        let file: RemoteFile
        switch await previewer.download(remoteURL.absoluteString, accept: LinkPreviewer.acceptImage, maxBytes: LinkPreviewer.maxImageBytes) {
        case .success(let f): file = f
        case .failure(let e):
            throw LienzoError(.network, "download failed: \(e.description)",
                              hint: e == .tooLarge ? "download the image and pass its file path" : nil)
        }
        let final = URL(string: file.url) ?? remoteURL
        let name = final.lastPathComponent.isEmpty || final.lastPathComponent == "/" ? final.host : final.lastPathComponent
        let mime = file.response.mimeType.flatMap { $0.hasPrefix("image/") ? $0 : nil }
        return try importAsset(data: file.response.body, originalName: name, mime: mime, requireImage: requireImage)
    }
}
