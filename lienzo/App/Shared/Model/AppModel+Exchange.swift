import Foundation
import LienzoCore
import UniformTypeIdentifiers

/// Archivo ▸ Exportar tablero (Markdown, JSON, `.lienzo`). Import lives in `AppModel+Insert`.
extension AppModel {
    /// Spanish name of an export format (menus, panel titles).
    static func exportFormatTitle(_ format: ExportFormat) -> String {
        switch format {
        case .md: return "Markdown"
        case .json: return "JSON"
        case .lienzo: return "Archivo Lienzo"
        }
    }

    static func exportContentType(_ format: ExportFormat) -> UTType {
        switch format {
        case .md: return UTType(filenameExtension: "md") ?? .plainText
        case .json: return .json
        case .lienzo: return UTType(filenameExtension: "lienzo") ?? .data
        }
    }

    /// Longest base name (UTF-8 bytes, before the extension) of an export file. File systems allow
    /// 255 bytes per name; board titles have no length limit (agents, `import --as`, the share sheet).
    static let exportBaseNameMaxBytes = 200

    /// File name for an export: board title (without characters that are invalid in file names,
    /// cut to `exportBaseNameMaxBytes` on a character boundary, with "…") plus the format's extension.
    static func exportFileName(title: String, format: ExportFormat) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.newlines).union(.controlCharacters)
        let cleaned = title.components(separatedBy: invalid).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        let base = cleaned.isEmpty ? "Tablero" : truncatedFileBaseName(cleaned, maxBytes: exportBaseNameMaxBytes)
        let ext: String
        switch format {
        case .md: ext = "md"
        case .json: ext = "json"
        case .lienzo: ext = "lienzo"
        }
        return "\(base).\(ext)"
    }

    /// `name` when it fits in `maxBytes` UTF-8 bytes; otherwise its longest prefix of whole
    /// characters (grapheme clusters: accents and emoji are never split) that fits with a trailing
    /// "…", without trailing spaces. Sizes are counted decomposed (NFD, as HFS+ and some file
    /// providers store names: "ó" is 3 bytes there), so the name fits however it is stored.
    static func truncatedFileBaseName(_ name: String, maxBytes: Int) -> String {
        func size(_ text: String) -> Int { max(text.utf8.count, text.decomposedStringWithCanonicalMapping.utf8.count) }
        guard size(name) > maxBytes else { return name }
        let ellipsis = "…"
        let budget = maxBytes - ellipsis.utf8.count
        var prefix = ""
        var used = 0
        for character in name {
            let characterSize = size(String(character))
            if used + characterSize > budget { break }
            prefix.append(character)
            used += characterSize
        }
        return prefix.trimmingCharacters(in: .whitespaces) + ellipsis
    }

    /// Exported bytes of a board (`withChildren` includes every sub-board). Cards an agent wrote that
    /// arrived in an imported archive keep the agent as `updatedBy` while untouched (`ImportProvenance`).
    func exportData(boardId: String, format: ExportFormat, withChildren: Bool) throws -> Data {
        try ImportProvenance.export(boardId: boardId, format: format, withChildren: withChildren, store: store)
    }

    /// Serializes and writes the export off the main thread (big libraries take a while).
    func writeExport(boardId: String, format: ExportFormat, withChildren: Bool, to url: URL) async {
        let store = store
        do {
            try await Self.background {
                let data = try ImportProvenance.export(boardId: boardId, format: format, withChildren: withChildren, store: store)
                try data.write(to: url, options: .atomic)
            }
            show("Exportado a \(url.lastPathComponent)")
        } catch {
            report(error)
        }
    }
}
