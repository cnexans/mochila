import Foundation
import CryptoKit

/// The `.libreta` exchange format (docs/SPEC.md "`.libreta` exchange format"; layout in docs/CORE_API.md):
///
/// ```
/// {"assets":[{"data","id","mime"}…],"elements":[…],"format":"libreta","notebook":{…},"pages":[…],"version":1}
/// (version 3 when a paper is a second-generation template: `LibretaVersion.exchange(for:)`)
/// ```
/// Written with `CanonicalJSON` (sorted keys, no whitespace, fixed number format), so exporting the same notebook
/// gives the same bytes on every platform. Order: pages by sort key (then id), elements by page order then z key
/// (then id), assets by first use (cover photo, then per page: background, then its elements). Trashed pages are
/// not exported. Library-local state (folder, favorite, opened, trash, last page) is not exported.
public enum LibretaArchive {
    public static let format = "libreta"
    /// UTI / mime / extension of the file type.
    public static let uti = "dev.libreta.notebook"
    public static let mime = "application/vnd.libreta+json"
    public static let fileExtension = "libreta"

    /// Import caps (`invalid` with a Spanish message past them).
    public static let maxArchiveBytes = 1 << 30
    public static let maxPages = 10_000
    public static let maxElements = 1_000_000
    public static let maxAssets = 10_000
    /// Decoded bytes of one asset (the PDF import limit).
    public static let maxAssetBytes = 500 * 1024 * 1024

    /// Carried images must already follow the rules every stored image follows (docs/SPEC.md "Images" and its
    /// implementation decision): PNG or JPEG, at most 50 MB, no EXIF rotation, longest side ≤ 4096 px (so at most
    /// 100 Mpx). Libreta only ever exports such images; anything else is refused, identically on every platform.
    /// Returns the pixel size.
    static func checkCarriedImage(file: URL, mime: String) throws -> (width: Int, height: Int) {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? Int.max
        guard bytes <= ImageImport.maxInputBytes else {
            throw LibretaError(.invalid, "Una imagen del archivo .libreta es demasiado grande")
        }
        guard mime == "image/png" || mime == "image/jpeg" else { throw notNormalized }
        guard let info = AssetInspector.imageInfo(ofFile: file) else {
            throw LibretaError(.invalid, "Una imagen del archivo .libreta no se puede abrir")
        }
        let (px, overflow) = info.width.multipliedReportingOverflow(by: info.height)
        guard !overflow, px <= ImageImport.maxInputPixels else {
            throw LibretaError(.invalid, "Una imagen del archivo .libreta es demasiado grande")
        }
        guard max(info.width, info.height) <= ImageImport.maxSide, info.orientation == 1 else { throw notNormalized }
        return (info.width, info.height)
    }

    static var notNormalized: LibretaError {
        LibretaError(.invalid, "Una imagen del archivo .libreta no es válida: debe ser PNG o JPEG sin rotación y de hasta 4096 px de lado")
    }

    static func notebookJSON(_ n: Notebook) -> JSONValue {
        .object(["id": .string(n.id), "title": .string(n.title), "cover": n.cover.json, "defaultPaper": n.defaultPaper.json,
                 "createdAt": .int64(n.createdAt), "updatedAt": .int64(n.updatedAt)])
    }

    static func pageJSON(_ p: Page) -> JSONValue {
        .object(["id": .string(p.id), "sortKey": .string(p.sortKey), "paper": p.paper.json, "background": p.background.json,
                 "bookmarked": .bool(p.bookmarked), "createdAt": .int64(p.createdAt), "updatedAt": .int64(p.updatedAt)])
    }
}

/// Outcome of `importNotebook`.
public struct ArchiveImportResult: Hashable, Sendable {
    public var notebook: Notebook
    /// Archive id → new id, for the notebook, pages and elements.
    public var idMap: [String: String]
    public var pageCount: Int
    public var elementCount: Int
    /// Assets carried by the file (already present ones included).
    public var assetCount: Int
}

extension LibretaStore {
    // MARK: Export

    /// The `.libreta` bytes of a notebook (deterministic: see `LibretaArchive`). Holds the whole file in memory:
    /// prefer `exportNotebook(_:to:)` for notebooks with large assets.
    public func exportNotebook(_ id: String) throws -> Data {
        let out = DataArchiveOutput()
        try exportNotebook(id, into: out)
        return out.data
    }

    /// Writes the `.libreta` of a notebook to `url` (replaced atomically; nothing is left behind on failure).
    /// Streams: memory stays small whatever the size of the assets.
    public func exportNotebook(_ id: String, to url: URL) throws {
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(IDGenerator.make()).tmp")
        guard fm.createFile(atPath: temp.path, contents: nil), let handle = FileHandle(forWritingAtPath: temp.path) else {
            throw LibretaError(.io, "No se puede crear \(url.lastPathComponent)")
        }
        do {
            let out = FileArchiveOutput(handle: handle)
            try exportNotebook(id, into: out)
            try out.flush()
            try handle.close()
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: url)
            }
        } catch {
            try? handle.close()
            try? fm.removeItem(at: temp)
            if let e = error as? LibretaError { throw e }
            throw LibretaError(.io, "No se puede escribir \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// Writes exactly `CanonicalJSON.data(root)` of the archive, piece by piece: root keys in canonical order
    /// (`assets`, `elements`, `format`, `notebook`, `pages`, `version`), each asset's base64 encoded from its file
    /// in chunks while its sha256 is checked.
    func exportNotebook(_ id: String, into out: ArchiveOutput) throws {
        try exportArchive(id, pageIds: nil, append: nil, into: out)
    }

    /// The archive writer shared by `exportNotebook` (every live page, no `append`) and `exportPages` (A11): the
    /// given live pages in notebook order and, when `append` is given, the top-level `append` object (its root key
    /// sorts first: `append` < `assets`).
    func exportArchive(_ id: String, pageIds: [String]?, append: ArchiveAppend?, into out: ArchiveOutput) throws {
        try read {
            let n = try requireNotebook(id)
            var pages = try pages(notebookId: id)
            if let pageIds {
                let live = Set(pages.map(\.id))
                var wanted = Set<String>()
                for pid in pageIds {
                    guard live.contains(pid) else { throw LibretaError.notFound("la página", pid) }
                    wanted.insert(pid)
                }
                pages = pages.filter { wanted.contains($0.id) }
                guard !pages.isEmpty else { throw LibretaError(.invalid, "No hay páginas para exportar") }
            }
            if let append { try append.validate(pageIds: pages.map(\.id)) }
            // A whole notebook that is the live target of a link carries it (`link`; never with `exportPages`).
            let link = pageIds == nil && append == nil ? try exportLink(n, pages: pages) : nil
            // Assets by first use: cover photo, then per page its background and its elements.
            var assetOrder: [String] = []
            var seen = Set<String>()
            func use(_ a: String?) {
                guard let a, !seen.contains(a) else { return }
                seen.insert(a)
                assetOrder.append(a)
            }
            use(n.cover.imageAssetId)
            for p in pages {
                use(p.background.assetId)
                for e in try self.elements(pageId: p.id) { use(e.content.assetId) }
            }
            func text(_ s: String) throws { try out.write(Data(s.utf8)) }
            if let append {
                try text("{\"append\":")
                try out.write(CanonicalJSON.data(append.json))
                try text(",\"assets\":[")
            } else {
                try text("{\"assets\":[")
            }
            for (i, a) in assetOrder.enumerated() {
                let asset = try requireAsset(a)
                try text(i == 0 ? "{\"data\":\"" : ",{\"data\":\"")
                try streamBase64(of: a, into: out)
                try text("\",\"id\":\(CanonicalJSON.string(.string(a))),\"mime\":\(CanonicalJSON.string(.string(asset.mime)))}")
            }
            try text("],\"elements\":[")
            var first = true
            for p in pages {
                for e in try self.elements(pageId: p.id) {
                    try text(first ? "" : ",")
                    first = false
                    try out.write(CanonicalJSON.data(e.json))
                }
            }
            try text("],\"format\":\(CanonicalJSON.string(.string(LibretaArchive.format))),")
            if let link {
                try text("\"link\":")
                try out.write(CanonicalJSON.data(link.json))
                try text(",")
            }
            try text("\"notebook\":")
            try out.write(CanonicalJSON.data(LibretaArchive.notebookJSON(n)))
            try text(",\"pages\":[")
            for (i, p) in pages.enumerated() {
                if i > 0 { try text(",") }
                try out.write(CanonicalJSON.data(LibretaArchive.pageJSON(p)))
            }
            try text("],\"version\":\(CanonicalJSON.string(.int(LibretaVersion.exchange(for: [n.defaultPaper] + pages.map(\.paper)))))}")
        }
    }

    /// Base64 of an asset file in chunks (a multiple of 3 bytes, so the pieces concatenate to the whole encoding),
    /// checking its sha256.
    private func streamBase64(of id: String, into out: ArchiveOutput) throws {
        guard let handle = FileHandle(forReadingAtPath: assetURL(id).path) else {
            throw LibretaError(.io, "No se puede leer el recurso \(id.prefix(12))")
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunk = 3 * (1 << 18)
        var done = false
        while !done {
            // Each chunk in its own pool: FileHandle hands out autoreleased buffers.
            try autoreleasepool {
                let data: Data
                do { data = try handle.read(upToCount: chunk) ?? Data() } catch {
                    throw LibretaError(.io, "No se puede leer el recurso \(id.prefix(12)): \(error.localizedDescription)")
                }
                if data.isEmpty { done = true; return }
                hasher.update(data: data)
                try out.write(data.base64EncodedData())
            }
        }
        guard hasher.finalize().map({ String(format: "%02x", $0) }).joined() == id else {
            throw LibretaError(.io, "El recurso \(id.prefix(12)) está dañado en la biblioteca")
        }
    }

    // MARK: Import

    /// Imports a `.libreta` file as a NEW notebook in `folderId` (new ids for the notebook, pages and elements;
    /// assets keep their sha256 ids). Everything is validated first (format, version, caps, every page/element,
    /// every asset's sha256, that referenced assets are present and that carried images follow the stored-image
    /// rules); any problem throws `invalid` with a Spanish message and leaves the library unchanged (asset files
    /// already written are collected by `collectGarbage`).
    ///
    /// `preservingIds` (restore / conformance): keeps the file's ids and the notebook's timestamps, so exporting the
    /// imported notebook gives back the same bytes for a canonical file. Ids must be well-formed and new to this
    /// library (`invalid` otherwise).
    ///
    /// The file is read as a stream (see `ArchiveStream.swift`): carried assets are decoded into temporary files
    /// inside the library and elements are spooled to one, so memory does not grow with the archive (neither with
    /// its assets nor with its number of strokes).
    @discardableResult
    public func importNotebook(_ data: Data, folderId: String? = nil, preservingIds: Bool = false) throws -> ArchiveImportResult {
        guard data.count <= LibretaArchive.maxArchiveBytes else {
            throw LibretaError(.invalid, "El archivo .libreta es demasiado grande (máximo 1 GB)")
        }
        return try importNotebook(stream: InputStream(data: data), folderId: folderId, idPolicy: preservingIds ? .preserve : .fresh)
    }

    /// `importNotebook` with an explicit id policy (A11): `.fresh` and `.preserve` are `preservingIds` false / true;
    /// `.keepWhenFree` keeps every id of the file that this library does not have (and the notebook's timestamps,
    /// as `.preserve`) and gives new ids to taken ones; `idMap` tells which.
    @discardableResult
    public func importNotebook(_ data: Data, folderId: String? = nil, idPolicy: ArchiveIdPolicy) throws -> ArchiveImportResult {
        guard data.count <= LibretaArchive.maxArchiveBytes else {
            throw LibretaError(.invalid, "El archivo .libreta es demasiado grande (máximo 1 GB)")
        }
        return try importNotebook(stream: InputStream(data: data), folderId: folderId, idPolicy: idPolicy)
    }

    /// `importNotebook` reading the file at `fileURL` as a stream (the way to import large files).
    @discardableResult
    public func importNotebook(fileURL: URL, folderId: String? = nil, preservingIds: Bool = false) throws -> ArchiveImportResult {
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? nil
        if let size, size > LibretaArchive.maxArchiveBytes {
            throw LibretaError(.invalid, "El archivo .libreta es demasiado grande (máximo 1 GB)")
        }
        guard size != nil, let stream = InputStream(url: fileURL) else {
            throw LibretaError(.io, "No se puede leer \(fileURL.lastPathComponent)")
        }
        return try importNotebook(stream: stream, folderId: folderId, idPolicy: preservingIds ? .preserve : .fresh)
    }

    func importNotebook(stream: InputStream, folderId: String?, idPolicy: ArchiveIdPolicy,
                        hooks: ArchiveImportHooks? = nil, restoresLink: Bool = true) throws -> ArchiveImportResult {
        let preservingIds = idPolicy == .preserve
        let keepsTimestamps = idPolicy != .fresh
        let temp = try location.makeTemporaryDirectory(prefix: "import")
        defer { try? FileManager.default.removeItem(at: temp) }
        let parser = try ArchiveJSONParser(input: ArchiveInput(stream: stream, maxBytes: LibretaArchive.maxArchiveBytes),
                                           tempDirectory: temp, maxAssetTextLength: (LibretaArchive.maxAssetBytes / 3 + 1) * 4)
        let root: JSONValue
        do { root = try parser.parseDocument() } catch is ArchiveJSONError {
            throw LibretaError(.invalid, "El archivo no es una libreta válida (.libreta): no es JSON válido")
        }
        guard let obj = root.objectValue, obj["format"]?.stringValue == LibretaArchive.format else {
            throw LibretaError(.invalid, "El archivo no es una libreta (.libreta)")
        }
        guard let version = obj["version"]?.intValue, version >= 1 else {
            throw LibretaError(.invalid, "El archivo .libreta no indica una versión válida")
        }
        guard LibretaVersion.readableExchanges.contains(version) else {
            throw LibretaError(.invalid, "El archivo .libreta es de una versión más nueva (\(version))", hint: "Actualiza Libreta")
        }
        let nbr = try JSONReader(obj["notebook"], "libreta")
        // `elements` was spooled while parsing (an empty array stands in for it).
        guard let pagesJSON = obj["pages"]?.arrayValue, obj["elements"]?.arrayValue != nil,
              let assetsJSON = obj["assets"]?.arrayValue else {
            throw LibretaError(.invalid, "El archivo .libreta está incompleto (faltan pages, elements o assets)")
        }
        let spool = parser.elements
        guard pagesJSON.count <= LibretaArchive.maxPages else {
            throw LibretaError(.invalid, "El archivo .libreta tiene demasiadas páginas (\(pagesJSON.count))")
        }
        guard spool.count <= LibretaArchive.maxElements else {
            throw LibretaError(.invalid, "El archivo .libreta tiene demasiados elementos (\(spool.count))")
        }
        guard assetsJSON.count <= LibretaArchive.maxAssets else {
            throw LibretaError(.invalid, "El archivo .libreta tiene demasiados recursos (\(assetsJSON.count))")
        }

        // Notebook.
        let title = Titles.forCreation(try nbr.string("title"), fallback: Titles.untitledNotebook)
        let cover = try CoverSpec(json: nbr.value("cover"))
        let defaultPaper = try PaperSpec(json: nbr.value("defaultPaper"))
        let oldNotebookId = try nbr.string("id")
        var assigned = Set<String>()
        func newId(_ old: String) throws -> String {
            switch idPolicy {
            case .fresh:
                return IDGenerator.make()
            case .preserve:
                guard IDGenerator.isID(old) else { throw LibretaError(.invalid, "Id no válido en el archivo: \(old)") }
                return old
            case .keepWhenFree:
                if IDGenerator.isID(old), !assigned.contains(old), try !idIsTaken(old) {
                    assigned.insert(old)
                    return old
                }
                var id = IDGenerator.make()
                while assigned.contains(id) { id = IDGenerator.make() }
                assigned.insert(id)
                return id
            }
        }

        // Pages.
        var idMap: [String: String] = [oldNotebookId: try newId(oldNotebookId)]
        var pages: [Page] = []
        for (i, pj) in pagesJSON.enumerated() {
            let r = try JSONReader(pj, "página \(i + 1)")
            let oldId = try r.string("id")
            guard idMap[oldId] == nil else { throw LibretaError(.invalid, "Página repetida en el archivo: \(oldId)") }
            let newId = try newId(oldId)
            idMap[oldId] = newId
            let key = try r.string("sortKey")
            guard SortKey.isValid(key) else { throw r.fail("sortKey", "no válida") }
            pages.append(Page(id: newId, notebookId: idMap[oldNotebookId]!, sortKey: key,
                              paper: try PaperSpec(json: r.value("paper")),
                              background: try PageBackground(json: r.value("background")),
                              bookmarked: try r.bool("bookmarked", default: false),
                              createdAt: try r.int64("createdAt"), updatedAt: try r.int64("updatedAt")))
        }
        guard !pages.isEmpty else { throw LibretaError(.invalid, "El archivo .libreta no tiene páginas") }
        let pageIds = Set(pages.map(\.id))
        // The link of a moved received notebook (`link`), validated with the rest of the file.
        let link = try obj["link"].flatMap { $0.isNull ? nil : try ArchiveLink(json: $0, pageIds: Set(pagesJSON.compactMap { $0["id"]?.stringValue })) }

        // Elements, read back from the spool one at a time: validated and given their ids here, rebuilt (the same
        // way) when they are inserted, so the whole list is never in memory.
        func element(_ ej: JSONValue, _ r: JSONReader, id: String, page: String) throws -> Element {
            guard var mutable = ej.objectValue else { throw r.fail("", "no es un objeto") }
            mutable["id"] = .string(id)
            mutable["pageId"] = .string(page)
            var e = try Element(json: .object(mutable))
            guard SortKey.isValid(e.zKey) else { throw r.fail("zKey", "no válida") }
            // Hostile cached formulas (over the SVG parsing budget) are dropped: typeset again or shown as TeX.
            e.content = e.content.droppingOverBudgetMath()
            // Pencil strokes given a new id keep the grain they were drawn with.
            if let old = ej["id"]?.stringValue, old != id { e.content = e.content.keepingGrain(of: old) }
            return e
        }
        var elementIds: [String] = []
        elementIds.reserveCapacity(spool.count)
        var elementAssets: [String] = []
        var elementAssetSet = Set<String>()
        try spool.forEach { i, ej in
            let r = try JSONReader(ej, "elemento \(i + 1)")
            let oldId = try r.string("id")
            guard idMap[oldId] == nil else { throw LibretaError(.invalid, "Elemento repetido en el archivo: \(oldId)") }
            guard let page = idMap[try r.string("pageId")], pageIds.contains(page) else {
                throw r.fail("pageId", "no es una página del archivo")
            }
            let newId = try newId(oldId)
            idMap[oldId] = newId
            let e = try element(ej, r, id: newId, page: page)
            elementIds.append(newId)
            if let a = e.content.assetId, elementAssetSet.insert(a).inserted { elementAssets.append(a) }
        }

        // Assets: decoded while reading; verify them before writing anything.
        var assetBlobs: [(id: String, mime: String, file: URL)] = []
        for (i, aj) in assetsJSON.enumerated() {
            let r = try JSONReader(aj, "recurso \(i + 1)")
            let id = try r.string("id")
            let mime = try r.string("mime")
            _ = try r.string("data")
            guard let blob = parser.carried[i] else { throw r.fail("data", "no es base64 válido") }
            guard IDGenerator.isAssetID(id) else { throw r.fail("id", "no es un sha256") }
            guard !blob.tooLarge else {
                throw LibretaError(.invalid, "El recurso \(id.prefix(12)) es demasiado grande")
            }
            guard blob.canonical, blob.byteCount > 0 else { throw r.fail("data", "no es base64 válido") }
            guard blob.sha256 == id else {
                throw LibretaError(.invalid, "El recurso \(id.prefix(12)) está dañado (su sha256 no coincide)")
            }
            assetBlobs.append((id, mime, blob.file))
        }
        let carried = Set(assetBlobs.map(\.id))
        var needed: [String] = []
        if let a = cover.imageAssetId { needed.append(a) }
        needed += pages.compactMap(\.background.assetId)
        needed += elementAssets
        for a in needed where !carried.contains(a) {
            if try asset(a) == nil {
                throw LibretaError(.invalid, "Falta un recurso en el archivo .libreta (\(a.prefix(12)))")
            }
        }

        // Check every new asset (PDFs open; images follow the stored-image rules), then store them (files moved
        // into place, deduplicated), then everything else in one transaction.
        var toStore: [(id: String, file: URL, mime: String, width: Int?, height: Int?, pageCount: Int?)] = []
        var checked = Set<String>()
        for blob in assetBlobs where try asset(blob.id) == nil && checked.insert(blob.id).inserted {
            let sniffed = AssetInspector.mimeType(ofFile: blob.file)
            if sniffed == "application/pdf" {
                guard let count = AssetInspector.pdfPageCount(ofFile: blob.file) else {
                    throw LibretaError(.invalid, "Un PDF del archivo .libreta no se puede abrir")
                }
                toStore.append((blob.id, blob.file, sniffed, nil, nil, count))
            } else if sniffed.hasPrefix("image/") {
                let size = try LibretaArchive.checkCarriedImage(file: blob.file, mime: sniffed)
                toStore.append((blob.id, blob.file, sniffed, size.width, size.height, nil))
            } else {
                throw LibretaError(.invalid, "Un recurso del archivo .libreta no es una imagen ni un PDF")
            }
        }
        // The receive side (LibretaArchive+Receive.swift) checks `append` once the whole file is valid, before
        // anything is stored; it may name the notebook to create.
        let titleOverride = try hooks?.inspect(obj, pagesJSON.map { $0["id"]?.stringValue ?? "" })
        for a in toStore {
            try storeAsset(movingFile: a.file, id: a.id, mime: a.mime, width: a.width, height: a.height, pageCount: a.pageCount)
        }

        let result: ArchiveImportResult = try write {
            if let folderId {
                let f = try requireFolder(folderId)
                guard f.deletedAt == nil else { throw LibretaError(.invalid, "La carpeta está en la Papelera") }
            }
            if preservingIds {
                // In file order (notebook, pages, elements) so the error names the same id on every platform.
                for id in [idMap[oldNotebookId]!] + pages.map(\.id) + elementIds {
                    let taken = try db.scalarInt("""
                        SELECT (SELECT COUNT(*) FROM notebooks WHERE id = ?1) + (SELECT COUNT(*) FROM pages WHERE id = ?1)
                             + (SELECT COUNT(*) FROM elements WHERE id = ?1)
                        """, [id])
                    if taken > 0 { throw LibretaError(.invalid, "El id \(id) ya existe en la biblioteca") }
                }
            }
            let last = try db.queryOne("SELECT MAX(sort_key) AS k FROM notebooks WHERE folder_id IS ?", [folderId])?.string("k")
            let t = now()
            let created = keepsTimestamps ? try nbr.int64("createdAt") : t
            let updated = keepsTimestamps ? try nbr.int64("updatedAt") : t
            let n = Notebook(id: idMap[oldNotebookId]!, folderId: folderId, title: titleOverride ?? title, cover: cover, defaultPaper: defaultPaper,
                             favorite: false, sortKey: try SortKey.between(last, nil), createdAt: created, updatedAt: updated,
                             openedAt: nil, deletedAt: nil, lastPageId: nil)
            try insertNotebookRow(n)
            try validate(cover: cover)
            for p in pages {
                try validateBackground(p.background)
                try insertPageRow(p)
            }
            var imageAssets = Set<String>()
            try spool.forEach { i, ej in
                let r = try JSONReader(ej, "elemento \(i + 1)")
                let e = try element(ej, r, id: elementIds[i], page: idMap[try r.string("pageId")]!)
                if let a = e.content.assetId, !imageAssets.contains(a) {
                    guard try asset(a)?.mime.hasPrefix("image/") == true else {
                        throw LibretaError(.invalid, "El recurso \(a.prefix(12)) no es una imagen")
                    }
                    imageAssets.insert(a)
                }
                try insertElementRow(e)
            }
            if keepsTimestamps { untouch(notebook: n.id) }
            // Receive: the staged notebook's pages go where `append` says (inside this transaction).
            let received = try hooks?.finish(n, idMap)
            // A plain import (not a receive) restores the link when no live notebook holds its key.
            if received == nil, restoresLink, let link { try restoreLink(link, notebookId: n.id, idMap: idMap) }
            return ArchiveImportResult(notebook: try requireNotebook(received ?? n.id), idMap: idMap, pageCount: pages.count,
                                       elementCount: elementIds.count, assetCount: assetBlobs.count)
        }
        if hooks?.reindexedInTransaction != true { try reindexPDFText(notebookId: result.notebook.id) }
        return result
    }

    /// Re-extracts the search text of every PDF-backed page of a notebook (after an import). Uses
    /// `PDFTextExtractor` (PDF/); a failure leaves the page without search text.
    func reindexPDFText(notebookId: String) throws {
        var cache: [String: [String]] = [:]
        for p in try pages(notebookId: notebookId) {
            guard case .pdf(let assetId, let index) = p.background else { continue }
            if cache[assetId] == nil {
                // Mapped, not read: the PDF may be hundreds of MB.
                let data = try? Data(contentsOf: assetURL(assetId), options: .alwaysMapped)
                cache[assetId] = data.flatMap { try? PDFTextExtractor.pageTexts(data: $0) } ?? []
            }
            if let texts = cache[assetId], index < texts.count, !texts[index].isEmpty {
                try setPageText(p.id, text: texts[index])
            }
        }
    }
}
