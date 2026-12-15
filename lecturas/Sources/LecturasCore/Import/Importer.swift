import Foundation
import CoreGraphics
import Darwin
@_spi(Lecturas) import LibretaCore

/// Options of an import batch.
public struct ImportOptions: Sendable {
    /// Category id for the new books (nil → «Libros»).
    public var categoryId: String?
    /// Tags added to every new book, in order.
    public var tags: [String]
    /// Per-file deadline for metadata and cover (docs/SPEC.md «Security» Deadlines).
    public var perFileSeconds: TimeInterval
    /// A copy that would leave less free space than this is refused.
    public var minimumFreeBytes: Int64
    public var rasterizer: PageRasterizer
    public var decoder: ImageDecoder
    public var organizeOffline = false

    public init(categoryId: String? = nil, tags: [String] = [], perFileSeconds: TimeInterval = 120,
                minimumFreeBytes: Int64 = 1 << 30, rasterizer: PageRasterizer = CGPageRasterizer(),
                decoder: ImageDecoder = CGImageDecoder(), organizeOffline: Bool = false) {
        self.organizeOffline = organizeOffline
        self.categoryId = categoryId; self.tags = tags; self.perFileSeconds = perFileSeconds
        self.minimumFreeBytes = minimumFreeBytes; self.rasterizer = rasterizer; self.decoder = decoder
    }
}

/// Status of one file of a batch (docs/SPEC.md «Import pipeline» Batch UI and status).
public enum ImportStatus: String, Hashable, Sendable {
    case loading, added, skipped, rejected, failed, cancelled
}

/// The outcome (or current state) of one file.
public struct ImportResult: Hashable, Sendable {
    public var path: String
    public var status: ImportStatus
    public var book: Book?
    public var duplicateOf: (id: String, title: String)? {
        get { duplicateId.map { ($0, duplicateTitle ?? "") } }
        set { duplicateId = newValue?.id; duplicateTitle = newValue?.title }
    }
    var duplicateId: String?
    var duplicateTitle: String?
    public var error: LibretaError?

    public init(path: String, status: ImportStatus, book: Book? = nil, error: LibretaError? = nil) {
        self.path = path; self.status = status; self.book = book; self.error = error
    }

    public static func == (a: ImportResult, b: ImportResult) -> Bool {
        a.path == b.path && a.status == b.status && a.book == b.book && a.duplicateId == b.duplicateId && a.error?.message == b.error?.message
    }

    public func hash(into h: inout Hasher) { h.combine(path); h.combine(status) }

    /// The row's Spanish label: «Cargando…», «Cargado», «Cargado · sin texto (escaneado)» (PDF; EPUB: «Cargado · sin
    /// texto»), «Omitido · ya está: <título>»,
    /// «Rechazado · <motivo>», «Falló · <motivo>», «Cancelado».
    public var label: String {
        func reason(_ e: LibretaError?) -> String {
            guard let m = e?.message, let first = m.first else { return "error desconocido" }
            // «No es PDF ni EPUB» → «no es PDF ni EPUB»; acronyms («PDF protegido…», «EPUB…») keep their case.
            let second = m.dropFirst().first
            if let second, second.isUppercase { return m }
            return first.lowercased() + m.dropFirst()
        }
        switch status {
        case .loading: return "Cargando…"
        case .added:
            guard book?.textState == TextState.none else { return "Cargado" }
            return book?.format == .epub ? "Cargado · sin texto" : "Cargado · sin texto (escaneado)"
        case .skipped: return "Omitido · ya está: \(duplicateTitle ?? "")"
        case .rejected: return "Rechazado · \(reason(error))"
        case .failed: return "Falló · \(reason(error))"
        case .cancelled: return "Cancelado"
        }
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["path": .string(path), "status": .string(status.rawValue), "label": .string(label)]
        if let book { o["book"] = book.json }
        if let id = duplicateId { o["duplicateOf"] = .object(["id": .string(id), "title": .string(duplicateTitle ?? "")]) }
        if let e = error {
            var err: [String: JSONValue] = ["code": .string(e.code.rawValue), "message": .string(e.message)]
            if let h = e.hint { err["hint"] = .string(h) }
            o["error"] = .object(err)
        }
        return .object(o)
    }
}

/// «n archivos · c cargados · o omitidos · f fallaron».
public struct ImportSummary: Hashable, Sendable {
    public var files = 0, added = 0, skipped = 0, rejected = 0, failed = 0, cancelled = 0

    public init(_ results: [ImportResult]) {
        files = results.count
        for r in results {
            switch r.status {
            case .added: added += 1
            case .skipped: skipped += 1
            case .rejected: rejected += 1
            case .failed: failed += 1
            case .cancelled: cancelled += 1
            case .loading: break
            }
        }
    }

    public var header: String { Format.batchHeader(files: files, added: added, skipped: skipped, failed: failed, rejected: rejected) }
}

/// The import pipeline (docs/SPEC.md «Import pipeline»).
public enum Importer {
    public static let pdfLimits = PDFLimits(maxBytes: 2 << 30, maxPages: 10_000)
    public static let maxEPUBBytes: Int64 = 1 << 30
    static let extensions: Set<String> = ["pdf", "epub"]

    // MARK: Walk

    /// The files of a batch: files as given (any extension: detection decides), folders walked recursively keeping
    /// `.pdf`/`.epub` (any case), hidden entries and dot-folders skipped, directory symlinks not followed; each
    /// folder's files in code-unit order of their relative paths.
    public static func collect(_ paths: [URL]) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for p in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p.path, isDirectory: &isDir) else { out.append(p); continue }
            if !isDir.boolValue { out.append(p); continue }
            var found: [(String, URL)] = []
            var stack: [(URL, String)] = [(p, "")]
            while let (dir, rel) = stack.popLast() {
                guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) else { continue }
                for item in items {
                    let name = item.lastPathComponent
                    if name.hasPrefix(".") { continue }
                    let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    let r = rel.isEmpty ? name : rel + "/" + name
                    if values?.isSymbolicLink == true {
                        // File symlinks are followed; directory symlinks are not.
                        var d: ObjCBool = false
                        if fm.fileExists(atPath: item.path, isDirectory: &d), d.boolValue { continue }
                    } else if values?.isDirectory == true {
                        stack.append((item, r))
                        continue
                    }
                    if extensions.contains(item.pathExtension.lowercased()) { found.append((r, item)) }
                }
            }
            found.sort { $0.0.utf16.lexicographicallyPrecedes($1.0.utf16) }
            out.append(contentsOf: found.map(\.1))
        }
        return out
    }

    // MARK: Run

    /// Imports a batch. `progress(index, result)` is called when a file starts («Cargando…») and when it ends.
    /// Cancelling stops between steps: the file in progress rolls back, files not started become «Cancelado».
    public static func run(_ library: Library, paths: [URL], options: ImportOptions = ImportOptions(),
                           progress: (Int, ImportResult) -> Void = { _, _ in },
                           isCancelled: @escaping () -> Bool = { false }) -> [ImportResult] {
        let files = collect(paths)
        var results: [ImportResult] = []
        var batchHashes: [String: (String, String)] = [:]
        for (i, url) in files.enumerated() {
            if isCancelled() {
                let r = ImportResult(path: url.path, status: .cancelled)
                results.append(r); progress(i, r); continue
            }
            progress(i, ImportResult(path: url.path, status: .loading))
            var r: ImportResult
            do {
                r = try importFile(library, url: url, options: options, batchHashes: &batchHashes, isCancelled: isCancelled)
            } catch let e as LibretaError {
                if e.isCancellation { r = ImportResult(path: url.path, status: .cancelled) }
                else { r = ImportResult(path: url.path, status: rejectionMessages.contains(e.message) ? .rejected : .failed, error: e) }
            } catch {
                r = ImportResult(path: url.path, status: .failed, error: LibretaError(.io, SystemErrorText.spanish(error)))
            }
            results.append(r)
            progress(i, r)
        }
        return results
    }

    static let notPDFOrEPUB = "No es PDF ni EPUB"
    static let damagedEPUB = "El EPUB está dañado"
    /// A file that starts with `%PDF-` whose structure cannot be read (no repair is attempted: Implementation
    /// decisions «Damaged PDFs»).
    public static let damagedPDF = "El PDF está dañado"
    public static let damagedPDFHint = "Volvé a descargarlo, o guardalo de nuevo como PDF desde el programa que lo creó"
    static let passwordMessage = "PDF protegido con contraseña"
    static let rejectionMessages: Set<String> = [notPDFOrEPUB, EPUBPackage.drmError.message, passwordMessage]
    static let timeoutError = LibretaError(.io, "El archivo tardó demasiado")

    enum Kind { case pdf, epub }

    /// What detection and metadata produced for one file, before copying.
    struct Prepared {
        var format: BookFormat
        var metadata: BookMetadata
        var pageCount: Int
        var chapterCount: Int?
        var tocCount: Int
        var pageLabels: JSONValue?
        var cover: CGImage?
        var coverSource: BookCover.Source?
        var sample = ""
    }

    static func detect(_ url: URL) throws -> Kind {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw LibretaError(.notFound, "No existe «\(url.lastPathComponent)»")
        }
        guard !isDir.boolValue, fm.isReadableFile(atPath: url.path) else { throw LibretaError(.io, "No se puede leer «\(url.lastPathComponent)»") }
        let head: Data
        do {
            let h = try FileHandle(forReadingFrom: url)
            defer { try? h.close() }
            head = try h.read(upToCount: 1024) ?? Data()
        } catch { throw LibretaError(.io, "No se puede leer «\(url.lastPathComponent)»: \(SystemErrorText.spanish(error))") }
        if head.range(of: Data("%PDF-".utf8)) != nil { return .pdf }
        if head.starts(with: [0x50, 0x4B]) { return .epub }
        throw LibretaError(.invalid, notPDFOrEPUB)
    }

    static func importFile(_ library: Library, url: URL, options: ImportOptions, batchHashes: inout [String: (String, String)],
                           isCancelled: @escaping () -> Bool) throws -> ImportResult {
        let deadline = Date().addingTimeInterval(options.perFileSeconds)
        let stop: () -> Bool = { isCancelled() || Date() > deadline }
        func check() throws {
            if isCancelled() { throw LibretaErrorFactory.cancelled }
            if Date() > deadline { throw timeoutError }
        }
        // A file symlink is read through its target (URL resource values and LibretaCore's `PDFImporter.open` do not
        // follow links: a linked PDF failed as «dañado» in round 4); the link's own name stays the original name.
        let file = url.resolvingSymlinksInPath()
        let kind = try detect(file)
        // 2. Duplicates.
        let sha: String
        do { sha = try Hashing.sha256(fileAt: file, isCancelled: stop) } catch let e as LibretaError where e.isCancellation {
            try check(); throw e
        }
        if let existing = try library.book(sha256: sha) {
            var r = ImportResult(path: url.path, status: .skipped)
            r.duplicateOf = (existing.id, existing.title)
            return r
        }
        if let (id, title) = batchHashes[sha] {
            var r = ImportResult(path: url.path, status: .skipped)
            r.duplicateOf = (id, title)
            return r
        }
        try check()
        // 3–5. Metadata, pages, cover.
        let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        var prepared: Prepared
        switch kind {
        case .pdf: prepared = try preparePDF(file, options: options, stop: stop)
        case .epub:
            guard size <= maxEPUBBytes else { throw LibretaError(.invalid, "El EPUB supera el máximo de 1 GB") }
            prepared = try prepareEPUB(file, options: options)
        }
        try check()
        var options = options
        if options.organizeOffline {
            let guess = OfflineOrganization.predict(prepared.sample, metadata: prepared.metadata, pages: prepared.pageCount)
            if options.categoryId == nil { options.categoryId = Category.builtins.first { $0.slug == guess.category }?.id }
            let vocabulary = Set(offlineSeeds.map { $0.0 }.filter { !$0.hasPrefix("@") })
            let samples = (try? library.loadBooks(where: "b.deleted_at IS NULL ORDER BY b.added_at DESC, b.file_sha256 LIMIT 256", [])) ?? []
            let neighbors = samples.map { ($0.title, $0.tags.filter { vocabulary.contains($0) }) }
            let title = prepared.metadata.title.isEmpty ? guess.title ?? "" : prepared.metadata.title
            let related = TopicClusters.infer(title, examples: neighbors).filter { !guess.tags.contains($0) }
            options.tags += (guess.tags + related).prefix(3)
            if prepared.metadata.title.isEmpty { prepared.metadata.title = guess.title ?? "" }
            if prepared.metadata.author.isEmpty { prepared.metadata.author = guess.author ?? "" }
            if prepared.metadata.language.isEmpty { prepared.metadata.language = guess.language ?? "" }
        }
        prepared.metadata = prepared.metadata.completed(fileName: url.lastPathComponent)
        // 6. Copy and commit.
        let book = try commit(library, source: file, originalName: url.lastPathComponent, sha: sha, size: size, prepared: prepared, options: options, isCancelled: isCancelled)
        batchHashes[sha] = (book.id, book.title)
        return ImportResult(path: url.path, status: .added, book: book)
    }

    static func preparePDF(_ url: URL, options: ImportOptions, stop: @escaping () -> Bool) throws -> Prepared {
        let doc: CGPDFDocument
        do { doc = try PDFImporter.open(url: url, limits: pdfLimits) } catch let e as LibretaError {
            if e.message == PDFImporter.encrypted { throw LibretaError(.invalid, passwordMessage) }
            // Detection already saw `%PDF-`: a file that still cannot be opened is a damaged PDF (round 3).
            if e.message == PDFImporter.notAPDF { throw LibretaError(.invalid, damagedPDF, hint: damagedPDFHint) }
            throw e
        }
        let count = doc.numberOfPages
        guard count > 0 else { throw LibretaError(.invalid, "El PDF no tiene páginas") }
        guard count <= pdfLimits.maxPages else { throw LibretaError(.invalid, "demasiadas páginas (\(count))") }
        var limits = ExtractionLimits.lecturas
        limits.perDocumentSeconds = 60
        let session = PDFTextExtractor.session(document: doc, limits: limits)
        var texts: [Int: String] = [:]
        func text(_ i: Int) -> String {
            if stop() { session.cancel() }
            if let t = texts[i] { return t }
            let native = session.text(i)
            let t = options.organizeOffline && i < 3 && !stop() ? OfflineOCR.text(native, document: doc, index: i) : native
            texts[i] = t
            return t
        }
        let metadata = PDFBookMetadata.read(document: doc, file: url, text: text)
        var cover: CGImage?
        if !stop() {
            let facts = PDFPageFacts.facts(document: doc, pageIndex: 0, text: text(0), limits: limits)
            var ink = 0.0
            if CoverRules.needsInk(letters: facts.letters, largestImageCoverage: facts.largestImageCoverage), !stop(),
               let probe = options.rasterizer.render(document: doc, pageIndex: 0, height: CoverRules.inkProbePixels) {
                ink = CoverRules.inkCoverage(probe)
            }
            if CoverRules.looksLikeCover(letters: facts.letters, largestImageCoverage: facts.largestImageCoverage, ink: ink) {
                cover = options.rasterizer.render(document: doc, pageIndex: 0, height: CoverRules.maxPixels)
            }
        }
        return Prepared(format: .pdf, metadata: metadata, pageCount: count, chapterCount: nil,
                        tocCount: BookOutline.pdfTopLevelCount(document: doc), pageLabels: PageLabels.read(document: doc),
                        cover: cover, coverSource: cover == nil ? nil : .pdfPage,
                        sample: options.organizeOffline ? (0..<min(3, count)).map { String(text($0).prefix(8000)) }.joined(separator: "\n") : "")
    }

    static func prepareEPUB(_ url: URL, options: ImportOptions) throws -> Prepared {
        let pkg: EPUBPackage
        do { pkg = try EPUBPackage(url: url) } catch let e as LibretaError {
            if e.message == EPUBPackage.drmError.message { throw e }
            if e.message.hasPrefix("El EPUB no es un zip") || e.message == notPDFOrEPUB { throw LibretaError(.invalid, notPDFOrEPUB) }
            throw e
        }
        var letters = 0
        var sample = ""
        var damaged = 0
        let spine = pkg.linearSpine
        for item in spine {
            // A chapter that cannot be read (zip error: CRC, size, ratio, missing) or recovered (placeholder) is damaged.
            guard let data = try? pkg.data(path: item.path),
                  let doc = try? EPUBSanitizer.sanitize(data, href: "", manifest: nil), !doc.placeholder else { damaged += 1; continue }
            if options.organizeOffline && sample.count < 24000 {
                sample += String(doc.blocks.joined(separator: "\n").prefix(24000 - sample.count)) + "\n"
            }
            letters += doc.blocks.reduce(0) { $0 + EPUBText.letters($1) }
        }
        // Every linear chapter damaged: nothing of the book can be shown (Implementation decisions «Damaged EPUBs»).
        if !spine.isEmpty, damaged == spine.count { throw LibretaError(.invalid, damagedEPUB) }
        let toc = pkg.tocTopLevelCount()
        var cover: CGImage?
        if let path = pkg.resolvedCoverPath(), let data = try? pkg.data(path: path, maxBytes: CoverRules.maxImageBytes) {
            cover = try? options.decoder.decode(data, maxPixels: CoverRules.maxPixels)
        }
        return Prepared(format: .epub, metadata: pkg.bookMetadata, pageCount: EPUBText.estimatedPages(letters: letters),
                        chapterCount: toc ?? spine.count, tocCount: toc ?? 0, pageLabels: nil, cover: cover,
                        coverSource: cover == nil ? nil : .epub, sample: sample)
    }

    // MARK: Copy

    /// Copies `source` to `dest` (APFS clone when possible), verifies its sha256 and flushes it.
    static func copyVerified(_ source: URL, to dest: URL, sha: String, isCancelled: () -> Bool) throws {
        try? FileManager.default.removeItem(at: dest)
        if copyfile(source.path, dest.path, nil, copyfile_flags_t(COPYFILE_CLONE)) != 0 {
            throw LibretaError(.io, "No se puede copiar «\(source.lastPathComponent)»: \(String(cString: strerror(errno)))")
        }
        let copied = try Hashing.sha256(fileAt: dest, isCancelled: isCancelled)
        guard copied == sha else { throw LibretaError(.io, "La copia de «\(source.lastPathComponent)» no coincide con el original") }
        try fullSync(dest)
    }

    static func fullSync(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw LibretaError(.io, "No se puede abrir \(url.lastPathComponent)") }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0 { _ = fsync(fd) }
    }

    static func freeBytes(at url: URL) -> Int64? {
        // Restricted processes can get zero for the important-usage estimate on a non-full volume.
        let estimate = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let estimate, estimate > 0 { return estimate }
        let available = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
        return available.map { Int64($0) } ?? estimate
    }

    static func commit(_ library: Library, source: URL, originalName: String, sha: String, size: Int64, prepared p: Prepared, options: ImportOptions,
                       isCancelled: () -> Bool) throws -> Book {
        let loc = library.location
        if let free = freeBytes(at: loc.booksURL), free - size < options.minimumFreeBytes {
            throw LibretaError(.io, "No hay espacio suficiente")
        }
        let id = IDGenerator.make()
        let tmp = loc.tmpURL.appendingPathComponent("\(id).part")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try copyVerified(source, to: tmp, sha: sha, isCancelled: isCancelled)
        if isCancelled() { throw LibretaErrorFactory.cancelled }
        // Cover file first (a leftover cover without a row is swept by `check --repair`).
        var coverJSON = BookCover.generated
        var coverColor = CoverPalette.color(title: p.metadata.title, colorId: nil).background
        let coverURL = loc.coverURL(bookId: id)
        if let image = p.cover, let source = p.coverSource {
            if let color = try? CoverImages.store(image, at: coverURL) {
                let generated = Category.builtins.contains { $0.id == options.categoryId && ($0.slug == "papers" || Category.guideSlugs.contains($0.slug) || ["apuntes", "ejercicios"].contains($0.slug)) }
                coverJSON = BookCover(mode: generated ? .generated : .book, source: source, page: source == .pdfPage ? 1 : nil)
                if !generated { coverColor = color }
            }
        }
        let m = p.metadata
        let ext = p.format.fileExtension
        var placed: String?
        do {
            try library.write {
                let name = try library.freeFileName(FileNaming.name(author: m.author, title: m.title, year: m.year, ext: ext), excluding: nil)
                let dest = loc.bookPath(fileName: name)
                let now = library.now()
                try library.db.run("INSERT INTO files (sha256, format, file_name, name_key, byte_size, added_at) VALUES (?, ?, ?, ?, ?, ?)",
                                   [sha, p.format.rawValue, name, TextKey.fileNameKey(name), size, now])
                let category = options.categoryId ?? Category.defaultId
                try library.db.run("""
                    INSERT INTO books (id, file_sha256, original_name, title, author, year, publisher, isbn, language, category_id,
                        page_count, chapter_count, toc_count, page_labels_json, cover_json, cover_color, text_state, title_key,
                        author_key, added_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?, ?)
                    """, [id, sha, originalName.precomposedStringWithCanonicalMapping, m.title, m.author, m.year, m.publisher,
                          m.isbn, m.language, category, p.pageCount, p.chapterCount, p.tocCount,
                          p.pageLabels.map { CanonicalJSON.string($0) }, CanonicalJSON.string(coverJSON.json), coverColor,
                          Titles.collationKey(m.title), Titles.collationKey(m.author), now, now])
                if !options.tags.isEmpty { try library.addTags(options.tags, to: id) }
                try library.rewriteMetaIndex(id)
                if rename(tmp.path, dest) != 0 {
                    throw LibretaError(.io, "No se puede guardar «\(name)»: \(String(cString: strerror(errno)))")
                }
                placed = dest
                try fullSync(loc.booksURL)
            }
        } catch {
            if let placed { _ = rename(placed, tmp.path) }
            try? FileManager.default.removeItem(at: coverURL)
            throw error
        }
        return try library.requireBook(id)
    }
}
