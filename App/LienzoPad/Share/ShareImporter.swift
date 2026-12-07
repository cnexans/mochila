import Foundation
import ImageIO
import LienzoCore
import UniformTypeIdentifiers

/// Something received by the "Guardar en Lienzo" Share Extension.
enum SharedContent: Equatable, Sendable {
    /// Web URL (YouTube URLs become video cards). `title` = text shared with it (Safari page title).
    case url(String, title: String?)
    /// Image bytes (Photos, Safari "Compartir imagen", screenshots). Read through
    /// `ShareImporter.loadImageData`: memory-mapped from a spooled file, not loaded into memory.
    case image(Data, name: String?)
    /// Plain text (→ note).
    case text(String)
    /// A file shared as an image whose bytes are not an image Lienzo can show (a Photoshop file, a
    /// camera RAW, an icon: their types conform to `public.image`). Listed in the sheet as not
    /// saved; the rest of what was shared is saved without it.
    case unsupported(name: String?)

    var isURL: Bool { if case .url = self { return true } else { return false } }

    /// False for `unsupported` files (never written).
    var isSavable: Bool { if case .unsupported = self { return false } else { return true } }
}

/// Turns Share Extension input into cards. Used by the extension (App/LienzoShare), the app's logic
/// tests and the UI tests (which act as the extension against the app's test library).
///
/// Everything shared in one go is written at once as ONE batch ("Guardar en Lienzo", actor `user`) on
/// the chosen board, cards placed side by side in free space (`Placement.auto` + `.near`); link and
/// video cards start as placeholders and their previews are then written into that same batch
/// (`fillPreviews`), like the apps do. Previews the extension could not finish are left in the
/// `LinkPreviewQueue` (app group defaults) for the app to complete.
enum ShareImporter {
    static let intent = "Guardar en Lienzo"

    // MARK: Reading

    /// Contents of the extension's input items, in order.
    static func contents(from items: [NSExtensionItem]) async -> [SharedContent] {
        var providers: [NSItemProvider] = []
        var texts: [String] = []
        for item in items {
            providers.append(contentsOf: item.attachments ?? [])
            if let text = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                texts.append(text)
            }
        }
        return await contents(from: providers, extraTexts: texts)
    }

    /// Contents of item providers. Images win over the URL of the same provider (Safari "Compartir
    /// imagen"); text that only names a shared URL (Safari page title) becomes that link's title.
    static func contents(from providers: [NSItemProvider], extraTexts: [String] = []) async -> [SharedContent] {
        var urls: [SharedContent] = []
        var images: [SharedContent] = []
        var unsupported: [SharedContent] = []
        var texts: [String] = extraTexts
        for provider in providers {
            var rejectedImage = false
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               let data = await loadImageData(provider) {
                if isImage(data) {
                    images.append(.image(data, name: provider.suggestedName))
                    continue
                }
                // Not image data (PSD, RAW, ICO…): the provider's URL or text may still be usable.
                rejectedImage = true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = await loadURL(provider), !url.isFileURL,
               let normalized = URLTools.normalize(url.absoluteString) {
                urls.append(.url(normalized, title: nil))
                continue
            }
            var loadedText = false
            for type in [UTType.utf8PlainText, .plainText, .text] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                if let text = await loadText(provider, type: type) { texts.append(text); loadedText = true }
                break
            }
            if rejectedImage, !loadedText { unsupported.append(.unsupported(name: provider.suggestedName)) }
        }
        // Texts that are links become link cards (YouTube's share sheet sends the URL as text).
        var notes: [String] = []
        for raw in texts {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if lines.allSatisfy(URLTools.looksLikeURL) {
                for line in lines {
                    guard let url = URLTools.normalize(line) else { continue }
                    if !urls.contains(where: { if case .url(let u, _) = $0 { return u == url } else { return false } }) {
                        urls.append(.url(url, title: nil))
                    }
                }
            } else {
                notes.append(text)
            }
        }
        // One link + one single-line text (the page title): the text titles the link.
        if urls.count == 1, notes.count == 1, !notes[0].contains("\n"), notes[0].count <= 200, case .url(let url, _) = urls[0] {
            urls[0] = .url(url, title: notes[0])
            notes = []
        }
        // Duplicate texts (attributedContentText repeated as a text attachment) are dropped.
        var seen = Set<String>()
        notes = notes.filter { seen.insert($0).inserted }
        return images + urls + notes.map(SharedContent.text) + unsupported
    }

    /// True when the bytes are an image the core accepts as an image card (the same magic-byte test
    /// as `importAsset(requireImage:)`; the file name and the provider's type are not trusted).
    static func isImage(_ data: Data) -> Bool {
        AssetInspector.mimeType(of: data).hasPrefix("image/")
    }

    // MARK: Writing

    /// What `write` stored: the cards (in order) and the batch they belong to.
    struct Saved: Sendable {
        var items: [Item]
        var batchId: String?
        /// Link and video cards, whose previews are still to be filled.
        var linkIds: [String] { items.filter { $0.kind == .link || $0.kind == .video }.map(\.id) }
    }

    /// Writes `contents` on `boardId` as one batch, without waiting for the network: links and videos
    /// are placeholders (URL, site = host; a title shared with the URL is kept). `unsupported` entries are
    /// skipped. Nothing is written when it throws: the board is checked and every image is validated
    /// (`requireImage`) before an asset is stored, so a failed save leaves no orphan asset and can be retried.
    static func write(_ contents: [SharedContent], to boardId: String, store: LienzoStore) async throws -> Saved {
        let contents = contents.filter(\.isSavable)
        guard !contents.isEmpty else { return Saved(items: [], batchId: nil) }
        _ = try store.requireBoard(boardId)
        for case .image(let data, let name) in contents where !isImage(data) {
            throw LienzoError(.invalid, "\(name ?? "the content") is not an image")
        }
        // Asset files first, never inside the write.
        var prepared: [(SharedContent, Asset?)] = []
        for content in contents {
            switch content {
            case .image(let data, let name):
                prepared.append((content, try store.importAsset(data: data, originalName: name, requireImage: true)))
            case .url, .text, .unsupported:
                prepared.append((content, nil))
            }
        }
        _ = try store.requireBoard(boardId)
        let result = try store.write(actor: Actor.user, intent: intent) { w -> [Item] in
            var created: [Item] = []
            for (content, asset) in prepared {
                let placement: Placement = created.last.map { .near(itemId: $0.id, direction: .right) } ?? .auto
                switch content {
                case .url(let url, let title):
                    created.append(try w.addLink(to: boardId, url: url, title: sharedTitle(title, url: url), placement: placement))
                case .image:
                    guard let asset else { continue }
                    created.append(try w.addImage(to: boardId, assetId: asset.id, placement: placement))
                case .text(let text):
                    created.append(try w.addNote(to: boardId, text: text, placement: placement))
                case .unsupported:
                    continue
                }
            }
            return created
        }
        return Saved(items: result.value, batchId: result.batch?.id)
    }

    /// Title shared with a URL (Safari sends the page title), kept as the card's title (the preview
    /// does not replace a given title). YouTube's " - YouTube" suffix is dropped.
    static func sharedTitle(_ title: String?, url: String) -> String? {
        guard var title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        if YouTube.videoId(from: url) != nil, title.hasSuffix(" - YouTube") {
            title = String(title.dropLast(" - YouTube".count)).trimmingCharacters(in: .whitespaces)
        }
        return title.isEmpty ? nil : title
    }

    /// Fills the previews of the link / video cards of `saved` into its batch (one undo step with the
    /// cards). They are recorded in `queue` first and removed once written, so the app completes them if
    /// the extension is closed before the pages load. With `budget`, returns after at most that many
    /// seconds (the fill keeps running while the process lives). Returns true when the previews were
    /// written (or there were none).
    @discardableResult
    static func fillPreviews(_ saved: Saved, store: LienzoStore, previewer: LinkPreviewer, queue: LinkPreviewQueue?,
                             budget: TimeInterval? = nil) async -> Bool {
        let ids = saved.linkIds
        guard !ids.isEmpty, previewer.isEnabled else { return true }
        let library = store.location.path
        queue?.add(ids, batchId: saved.batchId, library: library)
        let fill = Task.detached(priority: .userInitiated) { () -> Bool in
            do {
                _ = try await store.fillLinkPreviews(itemIds: ids, actor: Actor.user, continuing: saved.batchId,
                                                     intent: intent, using: previewer)
                queue?.remove(ids, library: library)
                return true
            } catch {
                return false
            }
        }
        guard let budget else { return await fill.value }
        // Whichever comes first: the fill, or the end of the budget (the fill is not cancelled).
        let race = FirstResult()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            Task.detached {
                let done = await fill.value
                if race.claim() { continuation.resume(returning: done) }
            }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(max(0, budget) * 1_000_000_000))
                if race.claim() { continuation.resume(returning: false) }
            }
        }
    }

    /// Lets only the first of two racing tasks resume a continuation.
    private final class FirstResult: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }

    /// `write` then `fillPreviews` (waiting for them). Returns the cards as they are after their previews.
    @discardableResult
    static func save(_ contents: [SharedContent], to boardId: String, store: LienzoStore,
                     previewer: LinkPreviewer = LinkPreviewer(), queue: LinkPreviewQueue? = nil) async throws -> [Item] {
        let saved = try await write(contents, to: boardId, store: store)
        await fillPreviews(saved, store: store, previewer: previewer, queue: queue)
        return saved.items.map { (try? store.item($0.id)) ?? $0 }
    }

    /// Spanish summary for the extension UI ("1 enlace", "2 imágenes y 1 nota").
    static func summary(of contents: [SharedContent]) -> String {
        var links = 0, videos = 0, images = 0, notes = 0
        for content in contents {
            switch content {
            case .url(let url, _): if YouTube.videoId(from: url) != nil { videos += 1 } else { links += 1 }
            case .image: images += 1
            case .text: notes += 1
            case .unsupported: continue
            }
        }
        func count(_ n: Int, _ one: String, _ many: String) -> String? { n == 0 ? nil : (n == 1 ? "1 \(one)" : "\(n) \(many)") }
        let parts = [count(links, "enlace", "enlaces"), count(videos, "video", "videos"),
                     count(images, "imagen", "imágenes"), count(notes, "nota", "notas")].compactMap { $0 }
        guard !parts.isEmpty else { return "Nada que guardar" }
        if parts.count == 1 { return parts[0] }
        return parts.dropLast().joined(separator: ", ") + " y " + parts[parts.count - 1]
    }

    // MARK: Images (the extension's memory limit)
    //
    // Share extensions are killed at about 120 MB on device. A 12 MP photo is ~48 MB decoded, and up
    // to 20 images can be shared at once, so the extension never decodes a full image and never keeps
    // the files' bytes in memory: images are spooled to files and memory-mapped (clean pages the
    // system can drop), and the previews are small ImageIO thumbnails.

    /// Where shared images are spooled (the extension's own temporary directory).
    static var spoolDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("shared-images", isDirectory: true)
    }

    /// Deletes the spooled images (mapped `Data` stays readable until it is released).
    static func removeSpooledImages() {
        try? FileManager.default.removeItem(at: spoolDirectory)
    }

    /// Image bytes of `provider`, memory-mapped from a spooled copy of its file representation; the
    /// in-memory data representation when there is no file.
    static func loadImageData(_ provider: NSItemProvider) async -> Data? {
        let type = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.first { $0.conforms(to: .image) } ?? .image
        if let data = await loadMappedFile(provider, type: type) { return data }
        return await loadData(provider, type: type)
    }

    static func loadMappedFile(_ provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                // `url` is deleted when this handler returns: copy it first.
                guard let url else { return continuation.resume(returning: nil) }
                let folder = spoolDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                let copy = folder.appendingPathComponent(url.lastPathComponent.isEmpty ? "image" : url.lastPathComponent)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: copy)
                    let data = try Data(contentsOf: copy, options: .alwaysMapped)
                    continuation.resume(returning: data.isEmpty ? nil : data)
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Preview of an image: at most `maxPixelSize` pixels on its longest side (EXIF orientation
    /// applied), decoded by ImageIO without decoding the full image.
    static func thumbnail(of data: Data, maxPixelSize: Int = 132) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) != nil, CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: Item providers

    static func loadURL(_ provider: NSItemProvider) async -> URL? {
        // The object API decodes the archived NSURL that `loadItem` hands back as property-list data.
        if provider.canLoadObject(ofClass: NSURL.self) {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    continuation.resume(returning: (object as? NSURL).map { $0 as URL })
                }
            }
            if let url { return url }
        }
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data {
                    continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                } else if let string = item as? String {
                    continuation.resume(returning: URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    static func loadData(_ provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data.flatMap { $0.isEmpty ? nil : $0 })
            }
        }
    }

    static func loadText(_ provider: NSItemProvider, type: UTType) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                if let string = item as? String {
                    continuation.resume(returning: string)
                } else if let data = item as? Data {
                    continuation.resume(returning: String(data: data, encoding: .utf8))
                } else if let attributed = item as? NSAttributedString {
                    continuation.resume(returning: attributed.string)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
