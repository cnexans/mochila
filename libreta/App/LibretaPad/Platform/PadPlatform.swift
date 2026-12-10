import LibretaCore
import UIKit
import UniformTypeIdentifiers

/// Document pickers, the share sheet, the camera and UIPasteboard on iPad (`PlatformServices`).
///
/// UI tests never drive system pickers: with `LIBRETA_UI_TEST_OPEN=<path>[:<path>…]` the next pick returns those
/// files (filtered by type) and with `LIBRETA_UI_TEST_SAVE_DIR=<dir>` exports and shares are written to
/// `<dir>/<suggested name>` (docs/APP_NOTES.md "UI tests").
@MainActor
final class PadPlatform: NSObject, PlatformServices, UIDocumentPickerDelegate, UIImagePickerControllerDelegate,
                         UINavigationControllerDelegate, UIAdaptivePresentationControllerDelegate {
    private var pickContinuation: CheckedContinuation<[URL], Never>?
    private var cameraContinuation: CheckedContinuation<Data?, Never>?

    /// The view controller to present from (the topmost presented one).
    var presenter: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    // MARK: Files

    func chooseFiles(_ kinds: [FileKind], multiple: Bool, prompt: String) async -> [URL] {
        if let urls = UITestFiles.pick(kinds) { return multiple ? urls : Array(urls.prefix(1)) }
        guard let presenter, pickContinuation == nil else { return [] }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: kinds.flatMap(\.contentTypes), asCopy: true)
        picker.allowsMultipleSelection = multiple
        picker.delegate = self
        picker.presentationController?.delegate = self
        return await withCheckedContinuation { cont in
            pickContinuation = cont
            presenter.present(picker, animated: true)
        }
    }

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        MainActor.assumeIsolated { finishPick(urls) }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        MainActor.assumeIsolated { finishPick([]) }
    }

    nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        MainActor.assumeIsolated { finishPick([]) }
    }

    private func finishPick(_ urls: [URL]) {
        pickContinuation?.resume(returning: urls)
        pickContinuation = nil
    }

    /// «Guardar en Archivos» (the export picker). Exports from the editor use `share` instead.
    func save(_ data: Data, suggestedName: String, kind: FileKind) async -> URL? {
        if UITestFiles.saveDirectory != nil { return UITestFiles.save(data, suggestedName: suggestedName) }
        guard let url = Self.temporaryFile(data, name: suggestedName), let presenter, pickContinuation == nil else { return nil }
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = self
        let urls: [URL] = await withCheckedContinuation { cont in
            pickContinuation = cont
            presenter.present(picker, animated: true)
        }
        return urls.first
    }

    /// «Guardar en Archivos» of a file that `write` writes (streamed `.libreta`): written to a temporary file first,
    /// then exported with the picker.
    func saveFile(suggestedName: String, kind: FileKind, write: (URL) throws -> Void) async throws -> URL? {
        if UITestFiles.saveDirectory != nil { return try UITestFiles.saveFile(suggestedName: suggestedName, write: write) }
        guard let presenter, pickContinuation == nil else { return nil }
        let url = try Self.temporaryFile(name: suggestedName, write: write)
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = self
        let urls: [URL] = await withCheckedContinuation { cont in
            pickContinuation = cont
            presenter.present(picker, animated: true)
        }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        return urls.first
    }

    /// The share sheet with `data` as a file named `name` (PDF, PNG, JPEG): AirDrop, Files, Mail…
    /// Returns false when nothing could be presented. `anchor` is the popover's source rect in window coordinates.
    @discardableResult
    func share(_ data: Data, name: String, anchor: CGRect? = nil) -> Bool {
        if UITestFiles.saveDirectory != nil { return UITestFiles.save(data, suggestedName: name) != nil }
        guard let url = Self.temporaryFile(data, name: name) else { return false }
        return present(shareSheetFor: url, anchor: anchor)
    }

    /// The share sheet with a file named `name` that `write` writes (streamed `.libreta`: never whole in memory).
    /// Errors of `write` are thrown; false when nothing could be presented.
    @discardableResult
    func shareFile(name: String, anchor: CGRect? = nil, write: (URL) throws -> Void) throws -> Bool {
        if UITestFiles.saveDirectory != nil { return try UITestFiles.saveFile(suggestedName: name, write: write) != nil }
        return present(shareSheetFor: try Self.temporaryFile(name: name, write: write), anchor: anchor)
    }

    /// The share sheet with a file already written in its own temporary folder (`AppModel.exportPDFToTemporaryFile`);
    /// the folder is removed when the sheet closes. UI tests: the file moves to the save directory.
    @discardableResult
    func share(fileAt url: URL, anchor: CGRect? = nil) -> Bool {
        if let dir = UITestFiles.saveDirectory {
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            return (try? FileManager.default.moveItem(at: url, to: dest)) != nil
        }
        return present(shareSheetFor: url, anchor: anchor)
    }

    private func present(shareSheetFor url: URL, anchor: CGRect?) -> Bool {
        guard let presenter else {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            return false
        }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = presenter.view
            let fallback = CGRect(x: presenter.view.bounds.maxX - 120, y: presenter.view.safeAreaInsets.top + 20, width: 1, height: 1)
            popover.sourceRect = anchor.map { presenter.view.convert($0, from: nil) } ?? fallback
            popover.permittedArrowDirections = [.up, .down]
        }
        sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        presenter.present(sheet, animated: true)
        return true
    }

    /// Writes `data` into a fresh temporary folder (the file keeps its name in the share sheet).
    static func temporaryFile(_ data: Data, name: String) -> URL? {
        try? temporaryFile(name: name) { try data.write(to: $0, options: .atomic) }
    }

    /// A file named `name` in a fresh temporary folder, written by `write` (the folder is removed on failure).
    static func temporaryFile(name: String, write: (URL) throws -> Void) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try write(url)
            return url
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    // MARK: Camera

    static var cameraAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    /// Takes a photo (JPEG data), nil when cancelled or without a camera.
    func takePhoto() async -> Data? {
        guard Self.cameraAvailable, let presenter, cameraContinuation == nil else { return nil }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = self
        return await withCheckedContinuation { cont in
            cameraContinuation = cont
            presenter.present(picker, animated: true)
        }
    }

    nonisolated func imagePickerController(_ picker: UIImagePickerController,
                                           didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        MainActor.assumeIsolated {
            let image = info[.originalImage] as? UIImage
            picker.dismiss(animated: true)
            cameraContinuation?.resume(returning: image?.jpegData(compressionQuality: 0.9))
            cameraContinuation = nil
        }
    }

    nonisolated func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        MainActor.assumeIsolated {
            picker.dismiss(animated: true)
            cameraContinuation?.resume(returning: nil)
            cameraContinuation = nil
        }
    }

    // MARK: Pasteboard

    func writePasteboard(elements: Data?, png: Data?, text: String?) {
        var item: [String: Any] = [:]
        if let elements { item[Lasso.pasteboardType] = elements }
        if let png { item[UTType.png.identifier] = png }
        if let text { item[UTType.plainText.identifier] = text }
        UIPasteboard.general.items = item.isEmpty ? [] : [item]
    }

    func readPasteboard() -> PasteboardContents? {
        let pb = UIPasteboard.general
        if pb.contains(pasteboardTypes: [Lasso.pasteboardType]), let d = pb.data(forPasteboardType: Lasso.pasteboardType) {
            return .elements(d)
        }
        if pb.hasImages {
            if let d = pb.data(forPasteboardType: UTType.png.identifier) { return .image(d) }
            if let d = pb.data(forPasteboardType: UTType.jpeg.identifier) { return .image(d) }
            if let image = pb.image, let d = image.pngData() { return .image(d) }
        }
        if pb.hasStrings, let s = pb.string, !s.isEmpty { return .text(s) }
        return nil
    }

    /// Without reading the pasteboard (reading may show the system's paste prompt).
    var pasteboardHasContents: Bool {
        let pb = UIPasteboard.general
        return pb.contains(pasteboardTypes: [Lasso.pasteboardType]) || pb.hasImages || pb.hasStrings
    }
}

extension AppModel {
    /// «Exportar PDF» on iPad: the PDF is written in the background into a temporary file (progress banner with
    /// «Cancelar»), then offered through the share sheet. Returns the message to show (nil when nothing to say).
    func exportPDFAndShare(notebookId: String, pageIds: [String]?, name: String) async -> UserMessage? {
        guard exportActivity == nil else { return .warning("Ya hay una exportación en curso") }
        do {
            let url = try await exportPDFToTemporaryFile(notebookId: notebookId, pageIds: pageIds, name: name)
            guard let pad = platform as? PadPlatform, pad.share(fileAt: url) else {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                return nil
            }
            return UITestFiles.saveDirectory != nil ? .notice("Exportado: \(name)") : nil
        } catch is CancellationError {
            return .notice("Exportación cancelada")
        } catch {
            return .error(error, context: "No se pudo exportar")
        }
    }
}
