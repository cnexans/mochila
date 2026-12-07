import Foundation
import LienzoCore
import UniformTypeIdentifiers

/// A payload resolved into what will be written (file reads and image downloads already done; link
/// previews are fetched after the write, see `AppModel+LinkPreviews`).
enum PreparedInsert {
    case note(String)
    /// `unreachableOrigin`: the image download found that origin unreachable (its preview does not ask it again).
    case link(url: String, unreachableOrigin: String? = nil)
    case image(Asset)
    case ref(boardId: String, itemId: String?)
    case archive(LienzoArchive, fileName: String)

    var kindForSizing: ItemKind {
        switch self {
        case .note: return .note
        case .link(let url, _): return YouTube.videoId(from: url) != nil ? .video : .link
        case .image: return .image
        case .ref, .archive: return .ref
        }
    }
}

/// How cards were inserted (activity intents and messages).
enum InsertGesture {
    case paste, drop, importFile

    var verb: String {
        switch self {
        case .paste: return "Pegar"
        case .drop: return "Soltar"
        case .importFile: return "Importar"
        }
    }
}

/// ⌘V paste, drag and drop onto the canvas, `.lienzo` imports, video playback and link refresh.
extension AppModel {
    /// Cards per row when several cards are inserted at once.
    static let insertRowLength = 4

    /// Runs file / decoding work off the main thread (the store is thread-safe: its SQLite
    /// connection is serialized by a lock), so big images or archives do not freeze the canvas.
    nonisolated static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    // MARK: - Drop

    /// Drop of files, images, URLs, text or `.lienzo` archives at `screenPoint` (canvas coordinates).
    /// Sidebar boards arrive as `lienzo://` strings and become reference cards.
    @discardableResult
    func handleDrop(providers: [NSItemProvider], at screenPoint: CGPoint) -> Bool {
        guard hasBoard, !providers.isEmpty else { return false }
        commitEditing()
        commitLabelEditing()
        let world = canvas.viewport.toWorld(screenPoint)
        Task { await insertDropped(providers, at: world) }
        return true
    }

    /// Reads the dropped items and inserts them at `worldPoint`. Files copied out of the providers
    /// (`.lienzo` archives dropped on the iPad, under `tmp/drops`) are deleted once the insert has
    /// read them, also when it fails.
    func insertDropped(_ providers: [NSItemProvider], at worldPoint: CGPoint) async {
        let payloads = await PasteboardReader.payloads(from: providers)
        defer { payloads.forEach(PasteboardReader.removeDropCopy) }
        guard !payloads.isEmpty else {
            show("No se pudo usar lo que soltaste en el tablero", style: .error)
            return
        }
        await insert(payloads, at: worldPoint, splitLines: false, gesture: .drop)
    }

    // MARK: - Import

    /// Imports `.lienzo` files (and `.json` exports, which are archives too: every file is decoded as
    /// an archive, whatever its extension). With a board open, a reference card per archive is placed
    /// near the center of the canvas; otherwise the first imported board is opened.
    func importArchives(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        if hasBoard {
            await insert(urls.map { .archive($0) }, at: nil, splitLines: false, gesture: .importFile)
            return
        }
        var firstRoot: String?
        for url in urls {
            do {
                let archive = try await Self.decodeArchive(at: url)
                let result = try library.perform("Importar \(url.lastPathComponent)") { w in
                    try w.importArchive(archive, parentId: nil)
                }
                firstRoot = firstRoot ?? result.value.rootBoardId
                noteImportedArchives([(archive, result.value)], batchId: result.batch?.id)
            } catch {
                report(error)
            }
        }
        if let firstRoot { navigate(to: firstRoot) }
    }

    // MARK: - Core insertion

    /// Turns payloads into cards in ONE batch: the first card at `worldPoint` (or the canvas
    /// center), the others in rows of `insertRowLength` (or stacked below each other with
    /// `splitLines`), never overlapping. Image URLs are downloaded first, while a placeholder is
    /// shown; link and video cards are written at once and their previews then fill them in the same
    /// batch (`startLinkPreviews`). Returns the created cards.
    @discardableResult
    func insert(_ payloads: [InsertPayload], at worldPoint: CGPoint?, splitLines: Bool, gesture: InsertGesture) async -> [Item] {
        guard let boardId = navigation.currentBoardId, !payloads.isEmpty else { return [] }
        let firstWidth = CGFloat(Self.estimatedWidth(of: payloads[0]))
        var origin: CGPoint
        if let worldPoint {
            origin = CGPoint(x: (worldPoint.x - firstWidth / 2).rounded(), y: (worldPoint.y - 20).rounded())
        } else {
            origin = creationOrigin(size: CGSize(width: firstWidth, height: 120))
        }

        var pendingId: UUID?
        if payloads.contains(where: \.needsNetwork) {
            let pending = PendingCard(id: UUID(), boardId: boardId,
                                      frame: CGRect(origin: origin, size: CGSize(width: max(firstWidth, 240), height: 96)),
                                      label: payloads.first(where: \.needsNetwork)?.pendingLabel ?? "")
            canvas.pendingCards.append(pending)
            pendingId = pending.id
        }
        let downloads = ImageURLDownloads(deadline: Date().addingTimeInterval(linkPreviewer.totalTimeout))
        let prepared = await prepareAll(payloads, splitLines: splitLines, downloads: downloads)
        if let pendingId { canvas.pendingCards.removeAll { $0.id == pendingId } }
        guard !prepared.isEmpty else { return [] }
        // Without a point, the first card goes to free space near the center, now that its real size
        // is known (an image's aspect ratio, a link's preview) and the canvas may have changed.
        if worldPoint == nil, navigation.currentBoardId == boardId {
            origin = creationOrigin(size: Self.creationSize(of: prepared[0]))
        }
        // The board may have been deleted while fetching.
        guard (try? store.board(boardId)) != nil else {
            show("El tablero ya no existe", style: .error)
            return []
        }

        let title = Self.insertTitle(prepared, gesture: gesture)
        let rowLength = splitLines ? 1 : Self.insertRowLength
        var imports: [(archive: LienzoArchive, result: ArchiveImportResult)] = []
        guard let result = perform(title, { w -> [Item] in
            imports = []
            var created: [Item] = []
            var rowStart: Item?
            for (index, entry) in prepared.enumerated() {
                let placement: Placement
                if index == 0 {
                    placement = .at(x: Double(origin.x), y: Double(origin.y))
                } else if index % rowLength == 0, let rowStart {
                    placement = .near(itemId: rowStart.id, direction: .below)
                } else {
                    placement = .near(itemId: created[created.count - 1].id, direction: .right)
                }
                let item = try Self.create(entry, on: boardId, placement: placement, writer: w, imports: &imports)
                if index % rowLength == 0 { rowStart = item }
                created.append(item)
            }
            return created
        }) else { return [] }

        let created = result.value
        if navigation.currentBoardId == boardId { canvas.setSelection(created.map(\.id)) }
        let unreachable = Set(prepared.compactMap { entry -> String? in
            if case .link(_, let origin) = entry { return origin }
            return nil
        }).union(downloads.unreachableOrigins)
        startLinkPreviews(for: created, continuing: result.batch?.id, unreachableOrigins: unreachable)
        if !imports.isEmpty { noteImportedArchives(imports, batchId: result.batch?.id) }
        let archives = prepared.compactMap { entry -> String? in
            if case .archive(let archive, let name) = entry {
                return archive.boards.first(where: { $0.id == archive.root })?.title ?? name
            }
            return nil
        }
        if !archives.isEmpty {
            show(archives.count == 1 ? "Se importó «\(archives[0])»" : "Se importaron \(archives.count) tableros")
        }
        return created
    }

    /// Writes one prepared entry.
    private static func create(_ entry: PreparedInsert, on boardId: String, placement: Placement, writer w: Writer,
                               imports: inout [(archive: LienzoArchive, result: ArchiveImportResult)]) throws -> Item {
        switch entry {
        case .note(let text):
            return try w.addNote(to: boardId, text: text, placement: placement)
        case .link(let url, _):
            return try w.addLink(to: boardId, url: url, placement: placement)
        case .image(let asset):
            return try w.addImage(to: boardId, assetId: asset.id, placement: placement)
        case .ref(let target, let item):
            return try w.addRef(to: boardId, targetBoardId: target, targetItemId: item, placement: placement)
        case .archive(let archive, _):
            let result = try w.importArchive(archive, parentId: nil, linkFrom: boardId)
            imports.append((archive, result))
            guard let refId = result.refCardId else {
                throw UserFacingError.app("No se pudo crear la referencia al tablero importado")
            }
            switch placement {
            case .at(let x, let y):
                return try w.moveItems([refId], to: .to(x: x, y: y))[0]
            case .near(let anchor, let direction):
                return try w.moveItems([refId], to: .near(itemId: anchor, direction: direction))[0]
            case .auto:
                return try w.store.requireItem(refId)
            }
        }
    }

    /// Payloads prepared at the same time by one gesture (`prepareAll`).
    static let maxConcurrentPrepares = 4

    /// Prepares the payloads of one gesture, results in payload order. Up to `maxConcurrentPrepares` at a time, so
    /// several pasted image URLs download side by side; `downloads` gives them ONE budget for the whole gesture
    /// (`LinkPreviewer.totalTimeout`, not one per URL) and asks an unreachable origin only once.
    func prepareAll(_ payloads: [InsertPayload], splitLines: Bool, downloads: ImageURLDownloads) async -> [PreparedInsert] {
        var results = [[PreparedInsert]](repeating: [], count: payloads.count)
        await withTaskGroup(of: (Int, [PreparedInsert]).self) { group in
            var next = 0
            func startNext() {
                guard next < payloads.count else { return }
                let index = next, payload = payloads[index]
                next += 1
                group.addTask { @MainActor in (index, await self.prepare(payload, splitLines: splitLines, downloads: downloads)) }
            }
            for _ in 0..<min(Self.maxConcurrentPrepares, payloads.count) { startNext() }
            while let (index, entries) = await group.next() {
                results[index] = entries
                startNext()
            }
        }
        return results.flatMap { $0 }
    }

    /// Resolves a payload: reads files, imports assets (also images behind image URLs), decodes archives.
    /// Failures are reported and skipped. `downloads`: the gesture's shared budget and unreachable origins (a fresh
    /// one with the previewer's budget when nil).
    func prepare(_ payload: InsertPayload, splitLines: Bool, downloads: ImageURLDownloads? = nil) async -> [PreparedInsert] {
        do {
            switch payload {
            case .text(let text):
                guard splitLines else { return [.note(text)] }
                return text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .map { .note($0) }
            case .imageData(let data, let name):
                let store = store
                // Rejected before it is stored: pasted bytes that are not an image leave no orphan asset.
                do {
                    return [.image(try await Self.background { try store.importAsset(data: data, originalName: name, requireImage: true) })]
                } catch let error as LienzoError where error.code == .invalid {
                    throw UserFacingError.app("El contenido pegado no es una imagen")
                }
            case .file(let url):
                return [try await prepareFile(url)]
            case .archive(let url):
                return [.archive(try await Self.decodeArchive(at: url), fileName: url.deletingPathExtension().lastPathComponent)]
            case .url(let string):
                if let link = DeepLink.parse(string) { return [.ref(boardId: link.boardId, itemId: link.itemId)] }
                guard let url = URLTools.normalize(string) else { return [.note(string)] }
                var unreachable: String?
                if YouTube.videoId(from: url) == nil, Self.looksLikeImageURL(url) {
                    let downloads = downloads ?? ImageURLDownloads(deadline: Date().addingTimeInterval(linkPreviewer.totalTimeout))
                    switch await Self.fetchImage(url, previewer: linkPreviewer, downloads: downloads) {
                    case .image(let image):
                        let store = store
                        if let asset = try? await Self.background({
                            try store.importAsset(data: image.data, originalName: image.name, mime: image.mime, requireImage: true)
                        }) {
                            return [.image(asset)]
                        }
                    case .unreachable(let origin):
                        unreachable = origin
                    case .failed:
                        break
                    }
                }
                return [.link(url: url, unreachableOrigin: unreachable)]
            }
        } catch {
            report(error)
            return []
        }
    }

    private func prepareFile(_ url: URL) async throws -> PreparedInsert {
        let ext = url.pathExtension.lowercased()
        if ext == "lienzo" {
            return .archive(try await Self.decodeArchive(at: url), fileName: url.deletingPathExtension().lastPathComponent)
        }
        if let type = UTType(filenameExtension: ext), type.conforms(to: .image) {
            let store = store
            // A file named like an image that is not one becomes a note below (and is not stored as an asset).
            do {
                return .image(try await Self.background { try store.importAsset(fileURL: url, requireImage: true) })
            } catch let error as LienzoError where error.code == .invalid {}
        }
        // Other files: a note linking to the file (clicking it opens the file).
        let name = url.lastPathComponent.replacingOccurrences(of: "]", with: ")").replacingOccurrences(of: "[", with: "(")
        return .note("[\(name)](\(url.absoluteString))")
    }

    /// Reads and decodes an archive off the main thread. Errors name the file, in Spanish
    /// ("No se pudo importar «plan.json»: No es un archivo .lienzo válido").
    nonisolated static func decodeArchive(at url: URL) async throws -> LienzoArchive {
        do {
            return try await background {
                let data: Data
                do { data = try Data(contentsOf: url) } catch {
                    throw UserFacingError.app("No se pudo leer el archivo")
                }
                return try LienzoArchive.decode(data)
            }
        } catch {
            throw UserFacingError.app("No se pudo importar «\(url.lastPathComponent)»: \(UserFacingError.message(for: error))")
        }
    }

    /// Downloaded bytes of an image URL (`downloadImage`).
    struct DownloadedImage: Sendable {
        var data: Data
        /// Last path component of the final URL (after redirects), else its host.
        var name: String?
        /// `Content-Type` when it is an image type.
        var mime: String?
    }

    /// What fetching a pasted or dropped image URL gave (`fetchImage`).
    enum ImageURLDownload: Sendable {
        case image(DownloadedImage)
        /// The host could not be reached: the URL becomes a link card whose preview does not ask it again.
        case unreachable(origin: String)
        /// Not an image that could be downloaded (error status, too large, refused, too slow, previews off).
        case failed
    }

    /// Downloads the image at `url` (an image URL pasted or dropped on the canvas) through the link previewer's
    /// transport, like preview images (`RemoteFetch`): an ephemeral session without cookies or cache, redirects
    /// followed (at most `LinkPreviewer.maxRedirects`), `LinkPreviewer.timeout` per request within the gesture's
    /// budget (`downloads.deadline`: `LinkPreviewer.totalTimeout` for ALL the image URLs of one paste or drop, so the
    /// pending placeholder never stays longer), and at most `LinkPreviewer.maxImageBytes` (a larger image is not
    /// downloaded: the URL becomes a link card). Private network addresses are refused unless the URL itself is on
    /// the user's network, decided as the previewer decides (`LinkPreviewer.isOnPrivateNetwork`: a private literal,
    /// or a name whose every address is private, such as an intranet or Tailscale name), so such an image URL
    /// becomes an image card like a public one. An origin `downloads` already found unreachable is not asked again,
    /// and while one request finds out whether an origin answers, the others for it wait. `failed` when previews are
    /// disabled (`LIENZO_NO_NETWORK`); tests replay recorded fixtures (`LIENZO_HTTP_FIXTURES`).
    nonisolated static func fetchImage(_ url: String, previewer: LinkPreviewer, downloads: ImageURLDownloads? = nil) async -> ImageURLDownload {
        guard previewer.isEnabled, URL(string: url)?.host != nil else { return .failed }
        let downloads = downloads ?? ImageURLDownloads(deadline: Date().addingTimeInterval(previewer.totalTimeout))
        let origin = URLTools.origin(of: url) ?? url
        guard await downloads.admit(origin) else { return .unreachable(origin: origin) }
        let allowPrivate = await previewer.isOnPrivateNetwork(url, deadline: downloads.deadline)
        let remaining = downloads.deadline.timeIntervalSinceNow
        let result: Result<(url: String, response: HTTPResponse), RemoteFetch.Failure>
        if remaining > 0.05 {
            result = await RemoteFetch.get(url, transport: previewer.transport, accept: LinkPreviewer.acceptImage,
                                           maxBytes: LinkPreviewer.maxImageBytes, allowPrivateNetwork: allowPrivate,
                                           timeout: previewer.timeout, totalTimeout: remaining)
        } else {
            result = .failure(.failed)
        }
        if case .failure(.unreachable(let dead)) = result {
            downloads.finish(dead, reachable: false)
            if dead != origin { downloads.finish(origin, reachable: true) }
        } else {
            downloads.finish(origin, reachable: true)
        }
        switch result {
        case .success(let fetched):
            let final = URL(string: fetched.url)
            let name = final.map { $0.lastPathComponent.isEmpty || $0.lastPathComponent == "/" ? $0.host : $0.lastPathComponent } ?? nil
            let mime = fetched.response.mimeType.flatMap { $0.hasPrefix("image/") ? $0 : nil }
            return .image(DownloadedImage(data: fetched.response.body, name: name, mime: mime))
        case .failure(.unreachable(let origin)):
            return .unreachable(origin: origin)
        case .failure(.failed):
            return .failed
        }
    }

    /// The downloaded image of `fetchImage`, nil when there is none.
    nonisolated static func downloadImage(_ url: String, previewer: LinkPreviewer) async -> DownloadedImage? {
        if case .image(let image) = await fetchImage(url, previewer: previewer) { return image }
        return nil
    }

    /// URL whose path ends with an image extension (downloaded as an image card).
    nonisolated static func looksLikeImageURL(_ url: String) -> Bool {
        guard let path = URL(string: url)?.path.lowercased() else { return false }
        return ["png", "jpg", "jpeg", "gif", "webp", "heic", "avif", "bmp", "tif", "tiff", "svg"]
            .contains { path.hasSuffix("." + $0) }
    }

    private static func estimatedWidth(of payload: InsertPayload) -> Double {
        switch payload {
        case .text: return ItemKind.note.defaultWidth
        case .imageData: return ItemKind.image.defaultWidth
        case .archive: return ItemKind.ref.defaultWidth
        case .file(let url):
            if url.pathExtension.lowercased() == "lienzo" { return ItemKind.ref.defaultWidth }
            if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) { return ItemKind.image.defaultWidth }
            return ItemKind.note.defaultWidth
        case .url(let s):
            if DeepLink.parse(s) != nil { return ItemKind.ref.defaultWidth }
            if YouTube.videoId(from: s) != nil { return ItemKind.video.defaultWidth }
            return ItemKind.link.defaultWidth
        }
    }

    /// Spanish intent for the batch ("Pegar enlace", "Soltar 5 imágenes", "Importar tablero").
    static func insertTitle(_ prepared: [PreparedInsert], gesture: InsertGesture) -> String {
        let n = prepared.count
        func noun(_ singular: String, _ plural: String) -> String { n == 1 ? singular : "\(n) \(plural)" }
        let kinds = Set(prepared.map { entry -> String in
            switch entry {
            case .note: return "note"
            case .link(let url, _): return YouTube.videoId(from: url) != nil ? "video" : "link"
            case .image: return "image"
            case .ref: return "ref"
            case .archive: return "archive"
            }
        })
        let object: String
        if kinds.count == 1, let kind = kinds.first {
            switch kind {
            case "note": object = noun("nota", "notas")
            case "video": object = noun("video", "videos")
            case "link": object = noun("enlace", "enlaces")
            case "image": object = noun("imagen", "imágenes")
            case "ref": object = noun("referencia", "referencias")
            default: object = noun("tablero", "tableros")
            }
        } else {
            object = "\(n) tarjetas"
        }
        return "\(gesture.verb) \(object)"
    }

    // MARK: - Video, links, images

    /// Opens the inline YouTube player over a video card.
    func playVideo(_ id: String) {
        guard let item = document.item(id), item.kind == .video else { return }
        commitEditing()
        canvas.select(id)
        canvas.playingVideoId = id
    }

    func closeVideo() {
        canvas.playingVideoId = nil
    }

    /// Opens a link in the browser, or a video on youtube.com.
    func openItemExternally(_ id: String) {
        guard let item = document.item(id) else { return }
        switch item.kind {
        case .video:
            if canvas.playingVideoId == id { canvas.playingVideoId = nil }
            openExternal(item.content.videoId.map(YouTube.watchURL) ?? item.content.url)
        case .link:
            openExternal(item.content.url)
        default:
            openItem(id)
        }
    }
}

/// The image URL downloads of one paste or drop (`AppModel.prepareAll` / `fetchImage`): ONE deadline for all of them,
/// and what is known about each origin. The first request to an origin finds out whether it answers; the others for
/// that origin wait for it, then go (it answered) or give up at once (`unreachable`: a dead host is asked only once,
/// and the link previews of those URLs do not ask it again either, `unreachableOrigins`).
final class ImageURLDownloads: @unchecked Sendable {
    let deadline: Date
    private enum State {
        case probing([CheckedContinuation<Bool, Never>])
        case reachable
        case unreachable
    }
    private let lock = NSLock()
    private var states: [String: State] = [:]

    init(deadline: Date) { self.deadline = deadline }

    /// True when a request may go to `origin` (the first one, or once it answered); false when it is unreachable.
    /// Waits while another request is finding out.
    func admit(_ origin: String) async -> Bool {
        await withCheckedContinuation { continuation in enqueue(origin, continuation) }
    }

    private func enqueue(_ origin: String, _ continuation: CheckedContinuation<Bool, Never>) {
        lock.withLock {
            switch states[origin] {
            case nil:
                states[origin] = .probing([])
                continuation.resume(returning: true)
            case .reachable?:
                continuation.resume(returning: true)
            case .unreachable?:
                continuation.resume(returning: false)
            case .probing(let waiting)?:
                states[origin] = .probing(waiting + [continuation])
            }
        }
    }

    /// Records the answer for `origin` and lets the waiting requests go (or give up). An unreachable origin stays so.
    func finish(_ origin: String, reachable: Bool) {
        let (waiting, admitted): ([CheckedContinuation<Bool, Never>], Bool) = lock.withLock {
            let waiting: [CheckedContinuation<Bool, Never>]
            if case .probing(let w)? = states[origin] { waiting = w } else { waiting = [] }
            if case .unreachable? = states[origin] { return (waiting, false) }
            states[origin] = reachable ? .reachable : .unreachable
            return (waiting, reachable)
        }
        waiting.forEach { $0.resume(returning: admitted) }
    }

    /// Origins found unreachable so far.
    var unreachableOrigins: Set<String> {
        lock.withLock { Set(states.compactMap { if case .unreachable = $0.value { return $0.key } else { return nil } }) }
    }
}
