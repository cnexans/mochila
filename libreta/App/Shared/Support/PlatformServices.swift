import Foundation
import UniformTypeIdentifiers

/// Kinds of files the app reads and writes.
enum FileKind {
    case pdf, libreta, image, png, jpeg

    var contentTypes: [UTType] {
        switch self {
        case .pdf: return [.pdf]
        case .libreta: return [Self.libretaType]
        case .image: return [.png, .jpeg, .heic, .heif, .gif, .tiff, .bmp, .webP, .image]
        case .png: return [.png]
        case .jpeg: return [.jpeg]
        }
    }

    var fileExtension: String {
        switch self {
        case .pdf: return "pdf"
        case .libreta: return "libreta"
        case .image, .png: return "png"
        case .jpeg: return "jpg"
        }
    }

    /// `dev.libreta.notebook` (declared by the apps' Info.plist), falling back to a type from the extension.
    static let libretaType = UTType("dev.libreta.notebook") ?? UTType(filenameExtension: "libreta", conformingTo: .json) ?? .json
}

/// What the pasteboard holds for a paste in the editor.
enum PasteboardContents {
    /// In-app elements (`dev.libreta.elements`).
    case elements(Data)
    /// An image from another app (PNG, JPEG, TIFF…).
    case image(Data)
    /// Plain text from another app (pasted as a text box).
    case text(String)
}

/// Platform pieces the shared views and models call: file panels and the pasteboard. macOS implements them with
/// AppKit panels / NSPasteboard; the iPad app with document pickers / UIPasteboard.
///
/// UI tests never drive system file panels: with `LIBRETA_UI_TEST_OPEN=<path>` the next «open» returns that file,
/// and with `LIBRETA_UI_TEST_SAVE_DIR=<dir>` saves go to `<dir>/<suggested name>` (docs/APP_NOTES.md "UI tests").
@MainActor
protocol PlatformServices: AnyObject {
    func chooseFiles(_ kinds: [FileKind], multiple: Bool, prompt: String) async -> [URL]
    /// Saves `data`; returns where (nil when cancelled).
    func save(_ data: Data, suggestedName: String, kind: FileKind) async -> URL?
    /// Saves a file that `write` writes at the chosen place (streamed exports such as `.libreta`, which never hold
    /// the whole file in memory); returns where (nil when cancelled). Errors of `write` are thrown.
    func saveFile(suggestedName: String, kind: FileKind, write: (URL) throws -> Void) async throws -> URL?
    func writePasteboard(elements: Data?, png: Data?, text: String?)
    func readPasteboard() -> PasteboardContents?
}

enum UITestFiles {
    static var openPaths: [URL] {
        guard let v = ProcessInfo.processInfo.environment["LIBRETA_UI_TEST_OPEN"], !v.isEmpty else { return [] }
        return v.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
    }

    static var saveDirectory: URL? {
        guard let v = ProcessInfo.processInfo.environment["LIBRETA_UI_TEST_SAVE_DIR"], !v.isEmpty else { return nil }
        return URL(fileURLWithPath: v, isDirectory: true)
    }

    /// Picks the test file matching `kinds` (by extension).
    static func pick(_ kinds: [FileKind]) -> [URL]? {
        let paths = openPaths
        guard !paths.isEmpty else { return nil }
        let exts = Set(kinds.flatMap { k -> [String] in
            k == .image ? ["png", "jpg", "jpeg", "heic", "gif", "tiff"] : [k.fileExtension]
        })
        return paths.filter { exts.contains($0.pathExtension.lowercased()) }
    }

    static func save(_ data: Data, suggestedName: String) -> URL? {
        try? saveFile(suggestedName: suggestedName) { try data.write(to: $0, options: .atomic) }
    }

    /// `<save dir>/<suggestedName>` written by `write` (nil without a save directory).
    static func saveFile(suggestedName: String, write: (URL) throws -> Void) throws -> URL? {
        guard let dir = saveDirectory else { return nil }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(suggestedName)
        try write(url)
        return url
    }
}
