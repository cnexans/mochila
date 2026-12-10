import AppKit
import LibretaCore
import UniformTypeIdentifiers

/// File panels and the pasteboard on macOS. UI tests replace the panels with `LIBRETA_UI_TEST_OPEN` /
/// `LIBRETA_UI_TEST_SAVE_DIR` (system panels are out of process and slow to drive).
@MainActor
final class MacPlatform: PlatformServices {
    static let elementsType = NSPasteboard.PasteboardType(Lasso.pasteboardType)

    func chooseFiles(_ kinds: [FileKind], multiple: Bool, prompt: String) async -> [URL] {
        if let urls = UITestFiles.pick(kinds) { return multiple ? urls : Array(urls.prefix(1)) }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = kinds.flatMap(\.contentTypes)
        panel.allowsMultipleSelection = multiple
        panel.canChooseDirectories = false
        panel.prompt = prompt
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        return response == .OK ? panel.urls : []
    }

    func save(_ data: Data, suggestedName: String, kind: FileKind) async -> URL? {
        if UITestFiles.saveDirectory != nil { return UITestFiles.save(data, suggestedName: suggestedName) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = kind.contentTypes.prefix(1).map { $0 }
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        guard response == .OK, let url = panel.url else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    /// The save panel alone: where the file goes (nil when cancelled). The caller writes it (the background PDF
    /// export streams into it). UI tests: `<save dir>/<suggestedName>`.
    func chooseSaveURL(suggestedName: String, kind: FileKind) async -> URL? {
        if let dir = UITestFiles.saveDirectory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent(suggestedName)
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = kind.contentTypes.prefix(1).map { $0 }
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        return response == .OK ? panel.url : nil
    }

    func saveFile(suggestedName: String, kind: FileKind, write: (URL) throws -> Void) async throws -> URL? {
        if UITestFiles.saveDirectory != nil { return try UITestFiles.saveFile(suggestedName: suggestedName, write: write) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = kind.contentTypes.prefix(1).map { $0 }
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        guard response == .OK, let url = panel.url else { return nil }
        try write(url)
        return url
    }

    func writePasteboard(elements: Data?, png: Data?, text: String?) {
        let pb = NSPasteboard.general
        pb.clearContents()
        var types: [NSPasteboard.PasteboardType] = []
        if elements != nil { types.append(Self.elementsType) }
        if png != nil { types.append(.png) }
        if text != nil { types.append(.string) }
        pb.declareTypes(types, owner: nil)
        if let elements { pb.setData(elements, forType: Self.elementsType) }
        if let png { pb.setData(png, forType: .png) }
        if let text { pb.setString(text, forType: .string) }
    }

    func readPasteboard() -> PasteboardContents? {
        let pb = NSPasteboard.general
        if let d = pb.data(forType: Self.elementsType) { return .elements(d) }
        if let d = pb.data(forType: .png) { return .image(d) }
        if let d = pb.data(forType: .tiff) { return .image(d) }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first, let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
           let d = try? Data(contentsOf: url) {
            return .image(d)
        }
        if let s = pb.string(forType: .string), !s.isEmpty { return .text(s) }
        return nil
    }
}

extension AppModel {
    /// «Exportar PDF…» on macOS: the save panel, then the PDF streamed into the chosen file in the background
    /// (`exportPDF(notebookId:pageIds:to:)`, progress banner with «Cancelar»). Returns the message to show (nil when
    /// the panel was cancelled).
    func exportPDF(notebookId: String, pageIds: [String]?, suggestedName: String) async -> UserMessage? {
        guard exportActivity == nil else { return .warning("Ya hay una exportación en curso") }
        guard let url = await (platform as? MacPlatform)?.chooseSaveURL(suggestedName: suggestedName, kind: .pdf) else { return nil }
        do {
            try await exportPDF(notebookId: notebookId, pageIds: pageIds, to: url)
            return .notice("Exportado: \(url.lastPathComponent)")
        } catch is CancellationError {
            return .notice("Exportación cancelada")
        } catch {
            return .error(error, context: "No se pudo exportar")
        }
    }
}
