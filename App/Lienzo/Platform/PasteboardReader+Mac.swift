import AppKit
import Foundation
import LienzoCore
import UniformTypeIdentifiers

/// ⌘V on macOS: insert payloads from the general pasteboard.
extension PasteboardReader {
    /// Image types accepted as raw data, in order of preference.
    static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier), NSPasteboard.PasteboardType(UTType.heic.identifier),
        NSPasteboard.PasteboardType(UTType.gif.identifier), NSPasteboard.PasteboardType(UTType.webP.identifier),
    ]

    /// Payloads on `pasteboard`: copied Finder files first, then text / URLs, then image data.
    static func payloads(from pasteboard: NSPasteboard) -> [InsertPayload] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return urls.map { .file($0) }
        }
        let string = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        // "Copiar imagen" in a browser puts the image AND its URL on the pasteboard: the image wins
        // unless there is real text besides a single URL.
        if string.map(isSingleURL) ?? true, let image = imageData(from: pasteboard) {
            return [image]
        }
        if let string, !string.isEmpty {
            return InsertPayload.classify(text: string)
        }
        if let url = pasteboard.readObjects(forClasses: [NSURL.self], options: nil)?.first as? URL {
            return [.url(url.absoluteString)]
        }
        return imageData(from: pasteboard).map { [$0] } ?? []
    }

    private static func imageData(from pasteboard: NSPasteboard) -> InsertPayload? {
        for type in imageTypes {
            if let data = pasteboard.data(forType: type), !data.isEmpty {
                return .imageData(data, name: nil)
            }
        }
        return nil
    }
}
