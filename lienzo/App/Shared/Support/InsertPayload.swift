import Foundation
import LienzoCore
import UniformTypeIdentifiers

/// Something pasted (⌘V) or dropped on the canvas, before it becomes cards.
enum InsertPayload: Equatable, Sendable {
    /// A local file: image (→ image card), `.lienzo` archive (→ import + ref card), anything else
    /// (→ note linking to the file).
    case file(URL)
    /// A file chosen with "Importar archivo .lienzo…": always decoded as an archive (→ import + ref
    /// card), whatever its extension (JSON exports are archives without image data).
    case archive(URL)
    /// Raw image bytes (screenshots, images copied from other apps).
    case imageData(Data, name: String?)
    /// A web URL (→ link or YouTube video card; image URLs are downloaded as images) or a
    /// `lienzo://` deep link (→ reference card).
    case url(String)
    /// Plain text (→ note; one note per line with ⌥⌘V).
    case text(String)

    /// Builds payloads from pasted / dropped text: deep links and URLs (one per line when every line
    /// is a link), otherwise one text payload.
    static func classify(text raw: String) -> [InsertPayload] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A folder dragged from the sidebar: folders have no card, so the canvas takes nothing.
        guard !trimmed.isEmpty, !SidebarItem.isFolderDragText(trimmed) else { return [] }
        let lines = trimmed.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if !lines.isEmpty, lines.allSatisfy(isLink) {
            return lines.map { .url(normalizedLink($0)) }
        }
        return [.text(trimmed)]
    }

    /// True for `lienzo://` deep links and web URLs.
    static func isLink(_ line: String) -> Bool {
        DeepLink.parse(line) != nil || URLTools.looksLikeURL(line)
    }

    private static func normalizedLink(_ line: String) -> String {
        if DeepLink.parse(line) != nil { return line }
        return URLTools.normalize(line) ?? line
    }

    /// True when inserting the payload needs the network BEFORE its card is written (a URL to an image
    /// is downloaded into an image card). Links are written at once; their previews arrive later.
    var needsNetwork: Bool {
        guard case .url(let s) = self, DeepLink.parse(s) == nil, let url = URLTools.normalize(s) else { return false }
        return YouTube.videoId(from: url) == nil && AppModel.looksLikeImageURL(url)
    }

    /// Short label for the placeholder shown while the payload is prepared.
    var pendingLabel: String {
        switch self {
        case .url(let s): return LinkDisplay.domain(of: s) ?? s
        case .file(let url), .archive(let url): return url.lastPathComponent
        case .imageData(_, let name): return name ?? "Imagen"
        case .text: return "Nota"
        }
    }
}

/// Reads insert payloads from drag-and-drop item providers (and, in each app's `Platform/` folder,
/// from the general pasteboard).
enum PasteboardReader {
    /// Empty, or one URL without any other text.
    static func isSingleURL(_ text: String) -> Bool {
        text.isEmpty || (!text.contains(where: \.isWhitespace) && URLTools.looksLikeURL(text))
    }

    /// Type identifiers the canvas accepts as drops.
    #if os(macOS)
    static let dropTypes: [UTType] = [.fileURL, .url, .image, .utf8PlainText, .plainText]
    #else
    /// iPad: files dragged from Files arrive with their own type (no file URL), `.lienzo` archives as
    /// `dev.lienzo.board`.
    static let dropTypes: [UTType] = [.lienzoBoard, .fileURL, .url, .image, .utf8PlainText, .plainText, .pdf, .item]
    #endif

    /// Loads one payload per item provider (files, URLs, images, text), preserving order.
    static func payloads(from providers: [NSItemProvider]) async -> [InsertPayload] {
        var result: [InsertPayload] = []
        for provider in providers {
            if let payload = await payload(from: provider) { result.append(contentsOf: payload) }
        }
        return result
    }

    static func payload(from provider: NSItemProvider) async -> [InsertPayload]? {
        #if os(iOS)
        if let payload = await iPadPayload(from: provider) { return payload }
        #endif
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = await loadURL(provider, type: .fileURL), url.isFileURL {
            return [.file(url)]
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = await loadURL(provider, type: .url) {
            if url.isFileURL { return [.file(url)] }
            return [.url(url.absoluteString)]
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
           let data = await loadData(provider, type: .image) {
            return [.imageData(data, name: provider.suggestedName)]
        }
        for type in [UTType.utf8PlainText, .plainText] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            if let text = await loadText(provider, type: type) { return InsertPayload.classify(text: text) }
        }
        return nil
    }

    #if os(iOS)
    /// Drops from Files, Photos and Safari on iPad: `.lienzo` files and images first (Safari image
    /// drags also carry the page URL; the image wins), then URLs and text in `payload(from:)`. Files
    /// are copied out of the provider's temporary location (it is deleted when loading returns).
    private static func iPadPayload(from provider: NSItemProvider) async -> [InsertPayload]? {
        let isArchive = provider.hasItemConformingToTypeIdentifier(UTType.lienzoBoard.identifier)
            || (provider.suggestedName?.lowercased().hasSuffix(".lienzo") ?? false)
        if isArchive {
            let type = provider.registeredTypeIdentifiers.first ?? UTType.data.identifier
            if let url = await loadFileCopy(provider, typeIdentifier: type, preferredName: provider.suggestedName, ext: "lienzo") {
                return [.file(url)]
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return nil }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
           let data = await loadData(provider, type: .image) {
            return [.imageData(data, name: provider.suggestedName)]
        }
        return nil
    }

    /// Copies the file representation of `provider` to a temporary file that outlives the load (its
    /// own folder under `tmp/drops`; `removeDropCopy` deletes it once the insert has read it).
    static func loadFileCopy(_ provider: NSItemProvider, typeIdentifier: String, preferredName: String?, ext: String) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else { return continuation.resume(returning: nil) }
                let dir = dropsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                var name = preferredName ?? url.deletingPathExtension().lastPathComponent
                if !name.lowercased().hasSuffix("." + ext) { name += "." + ext }
                let target = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: target)
                    continuation.resume(returning: target)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
    #endif

    /// Where dropped files are copied while they are inserted (`tmp/drops/<uuid>/<name>`).
    static var dropsDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("drops", isDirectory: true)
    }

    /// Deletes the temporary copy behind a dropped `.file` payload (its own folder under `tmp/drops`).
    /// Files anywhere else (the user's files, Finder drops on macOS) are never touched.
    static func removeDropCopy(_ payload: InsertPayload) {
        guard case .file(let url) = payload, url.isFileURL else { return }
        let folder = url.deletingLastPathComponent().standardizedFileURL
        let drops = dropsDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        guard folder.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == drops else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    static func loadURL(_ provider: NSItemProvider, type: UTType) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data {
                    continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil)
                                        ?? String(data: data, encoding: .utf8).flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) })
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

extension UTType {
    /// `.lienzo` archives (docs/SPEC.md "`.lienzo` file format"): exported type `dev.lienzo.board`,
    /// MIME `application/vnd.lienzo+json`, declared by both apps (Info.plist from App/project.yml).
    static let lienzoBoard = UTType(exportedAs: "dev.lienzo.board", conformingTo: .json)
}
