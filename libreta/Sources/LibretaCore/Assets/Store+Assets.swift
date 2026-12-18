import Foundation
import CoreGraphics
import ImageIO

/// Image import rules (docs/SPEC.md "Images").
public enum ImageImport {
    /// Files larger than this are refused before decoding (50 MB).
    public static let maxInputBytes = 50 * 1024 * 1024
    /// Images declaring more pixels are refused before decoding (100 Mpx).
    public static let maxInputPixels = 100_000_000
    /// Longest side of stored images.
    public static let maxSide = 4096
    /// JPEG quality of re-encoded images.
    public static let jpegQuality = 0.9
    /// Formats ImageIO may decode for import.
    public static let acceptedMimes: Set<String> = [
        "image/png", "image/jpeg", "image/gif", "image/webp", "image/heic", "image/heif", "image/avif", "image/tiff", "image/bmp",
    ]
}

extension LibretaStore {
    // MARK: Reading

    public func asset(_ id: String) throws -> Asset? {
        try db.queryOne("SELECT \(assetColumns) FROM assets WHERE id = ?", [id]).map(Asset.init(row:))
    }

    public func requireAsset(_ id: String) throws -> Asset {
        guard let a = try asset(id) else { throw LibretaError.notFound("el recurso", id) }
        return a
    }

    /// File holding the asset bytes (`assets/<aa>/<sha256>`).
    public func assetURL(_ id: String) -> URL { location.assetURL(id) }

    public func assetData(_ id: String) throws -> Data {
        do { return try Data(contentsOf: assetURL(id)) } catch {
            throw LibretaError(.io, "No se puede leer el recurso \(id.prefix(12)): \(error.localizedDescription)")
        }
    }

    // MARK: Storing

    /// Stores bytes as an asset (deduplicated by sha256): the file is written durably first (temporary file,
    /// `F_FULLFSYNC`, rename, directory sync), then the row. Metadata is given by the caller (images:
    /// `importImage`; PDFs: the PDF importer). Returns the stored asset.
    @discardableResult
    public func storeAsset(data: Data, mime: String, width: Int? = nil, height: Int? = nil, pageCount: Int? = nil) throws -> Asset {
        guard !data.isEmpty else { throw LibretaError(.invalid, "El archivo está vacío") }
        let id = AssetInspector.sha256(data)
        let file = assetURL(id)
        if !hasAssetFile(id, size: data.count) {
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let temp = file.deletingLastPathComponent().appendingPathComponent(".\(id).\(IDGenerator.make()).tmp")
                guard FileManager.default.createFile(atPath: temp.path, contents: nil),
                      let h = FileHandle(forWritingAtPath: temp.path) else {
                    throw LibretaError(.io, "No se puede crear \(temp.lastPathComponent)")
                }
                do {
                    try h.write(contentsOf: data)
                    try h.close()
                } catch {
                    try? h.close()
                    try? FileManager.default.removeItem(at: temp)
                    throw error
                }
                try Self.durablyMove(temp, to: file)
            } catch {
                throw LibretaError(.io, "No se puede guardar el recurso: \(error.localizedDescription)")
            }
        }
        return try insertAssetRow(id: id, mime: mime, byteSize: data.count, width: width, height: height, pageCount: pageCount)
    }

    /// Stores a file whose sha256 the caller already checked (`id`) by moving it into place (it must be on the
    /// library's volume, e.g. under `LibraryLocation.temporaryURL`). Same durability as `storeAsset(data:…)`.
    @discardableResult
    func storeAsset(movingFile source: URL, id: String, mime: String, width: Int? = nil, height: Int? = nil,
                    pageCount: Int? = nil) throws -> Asset {
        let size = (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int) ?? 0
        guard size > 0 else { throw LibretaError(.invalid, "El archivo está vacío") }
        if !hasAssetFile(id, size: size) {
            do {
                try FileManager.default.createDirectory(at: assetURL(id).deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.durablyMove(source, to: assetURL(id))
            } catch {
                throw LibretaError(.io, "No se puede guardar el recurso: \(error.localizedDescription)")
            }
        }
        return try insertAssetRow(id: id, mime: mime, byteSize: size, width: width, height: height, pageCount: pageCount)
    }

    private func hasAssetFile(_ id: String, size: Int) -> Bool {
        ((try? FileManager.default.attributesOfItem(atPath: assetURL(id).path)[.size] as? Int) ?? -1) == size
    }

    private func insertAssetRow(id: String, mime: String, byteSize: Int, width: Int?, height: Int?, pageCount: Int?) throws -> Asset {
        try write {
            if let existing = try asset(id) { return existing }
            let a = Asset(id: id, mime: mime, byteSize: byteSize, width: width, height: height, pageCount: pageCount, createdAt: now())
            try db.run("INSERT INTO assets (\(assetColumns)) VALUES (?, ?, ?, ?, ?, ?, ?)",
                       [a.id, a.mime, a.byteSize, a.width, a.height, a.pageCount, a.createdAt])
            return a
        }
    }

    /// Flushes `source` to stable storage (`F_FULLFSYNC`: a plain fsync does not empty the drive's cache on Apple
    /// platforms), renames it over `destination` and syncs the directory, so a committed row never points at a
    /// missing or empty file after a power loss.
    static func durablyMove(_ source: URL, to destination: URL) throws {
        try fullSync(path: source.path, directory: false)
        guard rename(source.path, destination.path) == 0 else {
            let message = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: source)
            throw LibretaError(.io, "No se puede mover el recurso a su lugar: \(message)")
        }
        try fullSync(path: destination.deletingLastPathComponent().path, directory: true)
    }

    static func fullSync(path: String, directory: Bool) throws {
        let fd = open(path, directory ? O_RDONLY : O_RDWR)
        guard fd >= 0 else { throw LibretaError(.io, "No se puede abrir \(path): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) == -1, fsync(fd) == -1, !directory {
            throw LibretaError(.io, "No se puede sincronizar \(path): \(String(cString: strerror(errno)))")
        }
    }

    /// Imports an image for an image element or a cover photo (docs/SPEC.md "Images"):
    /// - refuses files over 50 MB, content that is not a decodable image (sniffed, the name is not trusted) and
    ///   images declaring more than 100 Mpx — before decoding pixels;
    /// - PNG and JPEG with the longest side ≤ 4096 px and no EXIF rotation are stored byte for byte;
    /// - everything else is re-encoded once with the orientation applied and the longest side ≤ 4096 px: PNG stays
    ///   PNG (alpha kept), HEIC/HEIF/AVIF/JPEG become JPEG 0.9, other formats become PNG when they have alpha and
    ///   JPEG 0.9 otherwise.
    @discardableResult
    public func importImage(data: Data) throws -> Asset {
        guard data.count <= ImageImport.maxInputBytes else {
            throw LibretaError(.invalid, "La imagen supera el máximo de 50 MB")
        }
        let mime = AssetInspector.mimeType(of: data)
        guard ImageImport.acceptedMimes.contains(mime), let size = AssetInspector.imageSize(of: data) else {
            throw LibretaError(.invalid, "El archivo no es una imagen compatible",
                               hint: "Formatos: PNG, JPEG, HEIC, GIF, WebP, TIFF, BMP")
        }
        let (pixels, overflow) = size.width.multipliedReportingOverflow(by: size.height)
        guard !overflow, pixels <= ImageImport.maxInputPixels else {
            throw LibretaError(.invalid, "La imagen es demasiado grande (\(size.width)×\(size.height) píxeles, máximo 100 megapíxeles)")
        }
        let longest = max(size.width, size.height)
        let orientation = AssetInspector.orientation(of: data)
        if (mime == "image/png" || mime == "image/jpeg") && longest <= ImageImport.maxSide && orientation == 1 {
            return try storeAsset(data: data, mime: mime, width: size.width, height: size.height)
        }
        let (encoded, outMime, w, h) = try reencode(data, sourceMime: mime, maxSide: min(longest, ImageImport.maxSide))
        return try storeAsset(data: encoded, mime: outMime, width: w, height: h)
    }

    @discardableResult
    public func importImage(fileURL: URL) throws -> Asset {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        if let size = attrs?[.size] as? Int, size > ImageImport.maxInputBytes {
            throw LibretaError(.invalid, "La imagen supera el máximo de 50 MB")
        }
        let data: Data
        do { data = try Data(contentsOf: fileURL) } catch {
            throw LibretaError(.io, "No se puede leer \(fileURL.lastPathComponent): \(error.localizedDescription)")
        }
        return try importImage(data: data)
    }

    private func reencode(_ data: Data, sourceMime: String, maxSide: Int) throws -> (Data, String, Int, Int) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw LibretaError(.invalid, "No se puede decodificar la imagen")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            throw LibretaError(.invalid, "No se puede decodificar la imagen")
        }
        let alpha: Bool
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: alpha = false
        default: alpha = true
        }
        let toJPEG: Bool
        switch sourceMime {
        case "image/png": toJPEG = false
        case "image/jpeg", "image/heic", "image/heif", "image/avif": toJPEG = true
        default: toJPEG = !alpha
        }
        let type = toJPEG ? "public.jpeg" : "public.png"
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, type as CFString, 1, nil) else {
            throw LibretaError(.io, "No se puede codificar la imagen")
        }
        var props: [CFString: Any] = [:]
        if toJPEG { props[kCGImageDestinationLossyCompressionQuality] = ImageImport.jpegQuality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw LibretaError(.io, "No se puede codificar la imagen") }
        return (out as Data, toJPEG ? "image/jpeg" : "image/png", image.width, image.height)
    }

    // MARK: Garbage collection

    /// Ids of every asset referenced by the library: element data, page backgrounds, covers and the operation log
    /// (so undo can bring back a deleted image).
    func referencedAssetIds() throws -> Set<String> {
        var ids = Set<String>()
        for r in try db.query("SELECT data_json FROM elements WHERE kind = 'image'") {
            if let s = r.string("data_json"), let a = try? JSONValue.parse(s)["assetId"]?.stringValue { ids.insert(a) }
        }
        for r in try db.query("SELECT background_json FROM pages WHERE background_json IS NOT NULL") {
            if let s = r.string("background_json"), let a = try? JSONValue.parse(s)["assetId"]?.stringValue { ids.insert(a) }
        }
        for r in try db.query("SELECT cover_json FROM notebooks") {
            if let s = r.string("cover_json"), let a = try? JSONValue.parse(s)["imageAssetId"]?.stringValue { ids.insert(a) }
        }
        // Personal-device sync: staged transfers, review inputs and retained deletion payloads (schema-free when off).
        ids.formUnion(try syncPinnedAssetIds())
        return ids
    }

    /// Deletes assets nothing references, and asset files without a row that are older than a day (left by a
    /// crash between the file write and the row insert). Returns the number of asset rows deleted.
    @discardableResult
    public func collectGarbage() throws -> Int {
        var deleted: [String] = []
        try write {
            let referenced = try referencedAssetIds()
            for r in try db.query("SELECT id FROM assets") {
                guard let id = r.string("id"), !referenced.contains(id) else { continue }
                // Still mentioned by the operation log (undo of a removal)?
                if try db.scalarInt("SELECT COUNT(*) FROM operations WHERE instr(changes_json, ?) > 0", [id]) > 0 { continue }
                try db.run("DELETE FROM assets WHERE id = ?", [id])
                deleted.append(id)
            }
        }
        let fm = FileManager.default
        for id in deleted { try? fm.removeItem(at: assetURL(id)) }
        let known = Set(try db.query("SELECT id FROM assets").compactMap { $0.string("id") })
        let dayAgo = Date().addingTimeInterval(-86_400)
        if let dirs = try? fm.contentsOfDirectory(at: location.assetsURL, includingPropertiesForKeys: nil) {
            for dir in dirs {
                guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
                for f in files where !known.contains(f.lastPathComponent) {
                    let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                    if date < dayAgo { try? fm.removeItem(at: f) }
                }
            }
        }
        // Scratch directories of imports interrupted by a crash.
        if let leftovers = try? fm.contentsOfDirectory(at: location.temporaryURL, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for f in leftovers {
                let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                if date < dayAgo { try? fm.removeItem(at: f) }
            }
        }
        return deleted.count
    }
}
