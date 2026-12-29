import GameController
import LienzoCore
import UIKit
import UniformTypeIdentifiers

/// iPad implementations of the platform hooks called by the shared app code (App/Shared). The macOS
/// app implements the same members in `App/Lienzo/Platform/AppModel+Mac.swift`.
extension AppModel {
    // MARK: - Keyboard focus and modifiers

    /// True when a text field / text view is first responder (inline editors, sidebar rename, palette).
    var isTextInputFocused: Bool {
        UIResponder.lienzoCurrentFirstResponder is UITextInput
    }

    /// ⌘Z while typing: undo / redo inside the text view.
    func forwardUndoToTextInput(redo: Bool) -> Bool {
        guard let responder = UIResponder.lienzoCurrentFirstResponder, responder is UITextInput else { return false }
        guard let manager = responder.undoManager else { return true }
        if redo {
            if manager.canRedo { manager.redo() }
        } else if manager.canUndo {
            manager.undo()
        }
        return true
    }

    var isShiftHeld: Bool {
        pad.heldModifiers.contains(.shift) || Self.hardwareKeyPressed(.leftShift) || Self.hardwareKeyPressed(.rightShift)
    }

    var isCommandHeld: Bool {
        pad.heldModifiers.contains(.command) || Self.hardwareKeyPressed(.leftGUI) || Self.hardwareKeyPressed(.rightGUI)
    }

    private static func hardwareKeyPressed(_ code: GCKeyCode) -> Bool {
        GCKeyboard.coalesced?.keyboardInput?.button(forKeyCode: code)?.isPressed ?? false
    }

    /// The trackpad / mouse pointer in canvas view coordinates while it is over the canvas, else nil
    /// (touch only). Anchor of the keyboard zoom shortcuts, as on the Mac.
    var canvasPointerLocation: CGPoint? {
        (canvasKeyView as? CanvasInputView)?.pointerLocation
    }

    /// ⌘+ / ⌘= (`direction` 1) and ⌘− (-1) from the hardware keyboard: one zoom step around the
    /// pointer when it is over the canvas, else around the center of the view.
    func zoomFromKeyboard(_ direction: Int) {
        if direction > 0 {
            zoomIn(around: canvasPointerLocation)
        } else if direction < 0 {
            zoomOut(around: canvasPointerLocation)
        }
    }

    /// Nothing to do on iPadOS: URLs and files arrive with the app in front.
    func activateApp() {}

    /// Makes the canvas the keyboard target (hardware keyboard shortcuts act on cards) and ends text
    /// input of the sidebar or the palette.
    func endTextFocus() {
        guard let view = canvasKeyView, view.window != nil else { return }
        if !view.isFirstResponder { view.becomeFirstResponder() }
    }

    // MARK: - Pickers, share sheet, Quick Look

    /// "Foto": the Photos picker (several images, one batch).
    func chooseImages() {
        guard hasBoard else { return }
        commitEditing()
        pad.picker = .photos
    }

    /// Image files from Files.
    func chooseImageFiles() {
        guard hasBoard else { return }
        commitEditing()
        pad.picker = .imageFiles
    }

    /// "Importar archivo .lienzo…": Files picker; each archive becomes a new root board with a
    /// reference card on the current board.
    func chooseArchivesToImport() {
        commitEditing()
        pad.picker = .archives
    }

    /// Files picked in Files are security-scoped: they are copied to a temporary folder (the copies
    /// stay readable while the import runs off the main thread).
    func importPickedFiles(_ urls: [URL], as picker: PadState.Picker) {
        let copies = urls.compactMap(Self.temporaryCopy(of:))
        guard !copies.isEmpty else {
            show("No se pudieron leer los archivos elegidos", style: .error)
            return
        }
        Task {
            switch picker {
            case .archives:
                await importArchives(copies)
            case .imageFiles, .photos:
                await addImages(fileURLs: copies, at: nil)
            }
            // Everything was read (archives decoded, images copied into the asset store).
            copies.forEach(Self.removeTemporaryCopy)
        }
    }

    /// A file handed to the app by another app (Files "Abrir en Lienzo", AirDrop, share sheet).
    /// `.lienzo` archives are imported from a temporary copy. The copy is deleted after the import,
    /// and so is the file the system put in `Documents/Inbox` (never purged by iPadOS: every opened
    /// archive would stay there, with its images, forever).
    func openIncomingFile(_ url: URL, documents: URL? = nil) async {
        let copy = Self.temporaryCopy(of: url)
        Self.removeInboxFile(url, documents: documents)
        guard let copy else {
            show("No se pudo leer «\(url.lastPathComponent)»", style: .error)
            return
        }
        defer { Self.removeTemporaryCopy(copy) }
        guard copy.pathExtension.lowercased() == "lienzo" else {
            show("Lienzo solo abre archivos .lienzo", style: .error)
            return
        }
        await importArchives([copy])
    }

    /// The app's `Documents/Inbox`, where iPadOS copies files opened in the app
    /// (`LSSupportsOpeningDocumentsInPlace` NO).
    nonisolated static func inboxDirectory(documents: URL? = nil) -> URL? {
        guard let documents = documents ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return documents.appendingPathComponent("Inbox", isDirectory: true)
    }

    /// Deletes `url` when it is a file inside `Documents/Inbox`; other files (Files, iCloud Drive,
    /// security-scoped URLs) are never touched.
    nonisolated static func removeInboxFile(_ url: URL, documents: URL? = nil) {
        guard url.isFileURL, let inbox = inboxDirectory(documents: documents) else { return }
        let inboxPath = inbox.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard path.hasPrefix(inboxPath + "/") else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Deletes a copy made by `temporaryCopy(of:)` (its own folder under `tmp/picked`).
    nonisolated static func removeTemporaryCopy(_ copy: URL) {
        let folder = copy.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == pickedDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Temporary files of earlier runs (copies of picked / opened / dropped files, exports handed to
    /// the share sheet, Quick Look copies) and files left in `Documents/Inbox` by earlier runs. Called
    /// at launch, before anything uses them.
    nonisolated static func removeStaleTemporaryFiles(documents: URL? = nil, now: Date = Date()) {
        let tmp = FileManager.default.temporaryDirectory
        for folder in [pickedDirectory, PasteboardReader.dropsDirectory,
                       tmp.appendingPathComponent("exports", isDirectory: true),
                       tmp.appendingPathComponent("preview", isDirectory: true)] {
            try? FileManager.default.removeItem(at: folder)
        }
        removeStaleInboxFiles(documents: documents, now: now)
    }

    /// How long a file may sit in `Documents/Inbox` before the launch sweep deletes it.
    nonisolated static let inboxGracePeriod: TimeInterval = 10 * 60

    /// Deletes what earlier runs left in `Documents/Inbox` (opened before the app deleted opened
    /// files, or while it was killed mid-import). A file the system has just put there for this
    /// launch ("Abrir en Lienzo" on a closed app) is about to arrive through `openIncomingFile` and
    /// is kept: the sweep only deletes entries whose inode changed more than `inboxGracePeriod` ago
    /// (the status-change time is set when the system copies the file in, whatever dates the copy
    /// keeps from the original).
    nonisolated static func removeStaleInboxFiles(documents: URL? = nil, now: Date = Date()) {
        guard let inbox = inboxDirectory(documents: documents) else { return }
        let keys: [URLResourceKey] = [.attributeModificationDateKey, .contentModificationDateKey, .creationDateKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: keys) else { return }
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: Set(keys))
            let changed = [values?.attributeModificationDate, values?.contentModificationDate, values?.creationDate]
                .compactMap { $0 }.max() ?? .distantFuture
            if now.timeIntervalSince(changed) > inboxGracePeriod {
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }

    nonisolated static var pickedDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("picked", isDirectory: true)
    }

    /// Photos picked with PhotosPicker (image data), added side by side in one batch.
    func addPickedImages(_ images: [(data: Data, name: String?)]) async {
        guard hasBoard, !images.isEmpty else { return }
        await insert(images.map { .imageData($0.data, name: $0.name) }, at: nil, splitLines: false, gesture: .importFile)
    }

    nonisolated static func temporaryCopy(of url: URL) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dir = pickedDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = dir.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: target)
            return target
        } catch {
            return nil
        }
    }

    /// Exportar: asks whether to include sub-boards (when there are any), then opens the share sheet
    /// (AirDrop, "Guardar en Archivos", Mail…) with the exported file.
    func exportBoard(_ boardId: String? = nil, format: ExportFormat) {
        guard let boardId = boardId ?? navigation.currentBoardId, let entry = library.entry(boardId) else { return }
        commitEditing()
        if entry.childCount > 0 {
            pad.exportRequest = PadState.ExportRequest(boardId: boardId, title: entry.board.title, format: format, hasChildren: true)
        } else {
            Task { await shareExport(boardId: boardId, format: format, withChildren: false) }
        }
    }

    /// Writes the export into a temporary file named after the board and presents the share sheet.
    func shareExport(boardId: String, format: ExportFormat, withChildren: Bool) async {
        guard let entry = library.entry(boardId) else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("exports/\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent(Self.exportFileName(title: entry.board.title, format: format))
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            report(error)
            return
        }
        let store = store
        do {
            try await Self.background {
                let data = try ImportProvenance.export(boardId: boardId, format: format, withChildren: withChildren, store: store)
                try data.write(to: url, options: .atomic)
            }
        } catch {
            report(error)
            return
        }
        pad.noteExported(url)
        pad.share = PadState.FileItem(url: url, title: entry.board.title)
    }

    /// Opens an image card with Quick Look (a copy with the right file extension: assets are stored
    /// without one).
    func openImageFile(_ url: URL, title: String) {
        let mime = (try? store.asset(url.lastPathComponent))?.mime
        let ext = mime.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension } ?? "png"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("preview", isDirectory: true)
        var name = title.replacingOccurrences(of: "/", with: "-")
        if (name as NSString).pathExtension.lowercased() != ext { name += ".\(ext)" }
        let target = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: url, to: target)
            pad.quickLook = target
        } catch {
            report(error)
        }
    }

    // MARK: - Paste

    /// ⌘V (the canvas key view's `paste:`) and ⌥⌘V: cards from the general pasteboard, placed at
    /// `screenPoint` or the center of the canvas. While a text input has the focus the text view
    /// pastes on its own.
    func pasteFromClipboard(splitLines: Bool, at screenPoint: CGPoint? = nil, pasteboard: UIPasteboard = .general) {
        guard !isTextInputFocused, hasBoard else { return }
        commitEditing()
        commitLabelEditing()
        var payloads = PasteboardReader.payloads(from: pasteboard)
        if splitLines, let string = pasteboard.string, !string.isEmpty {
            payloads = [.text(string)]
        }
        guard !payloads.isEmpty else {
            show("El portapapeles no contiene nada que se pueda pegar")
            return
        }
        let world = screenPoint.map { canvas.viewport.toWorld($0) }
        Task { await insert(payloads, at: world, splitLines: splitLines, gesture: .paste) }
    }

    // MARK: - Hardware keyboard

    /// ⌘↩: ends text editing (note, title, connection label).
    func finishEditingFromKeyboard() {
        commitEditing()
        commitLabelEditing()
        endTextFocus()
    }

    /// ⎋: closes the `[[` suggestions, else ends editing, else leaves the touch mode, else what ⎋
    /// does on the canvas (cancel a gesture, clear the selection).
    func escapeFromKeyboard() {
        if palette != nil {
            closePalette()
        } else if canvas.wikiAutocomplete != nil {
            dismissWikiAutocomplete()
        } else if canvas.editing != nil || canvas.labelEditing != nil {
            finishEditingFromKeyboard()
        } else if pad.touchMode != .normal {
            endTouchMode()
        } else {
            escapeKeyPressed()
        }
    }

    // MARK: - Touch modes

    /// "Conectar" on iPad: connects the selected cards when two or more are selected, otherwise
    /// starts the tap-two-cards mode.
    func startConnectMode() {
        commitEditing()
        if canvas.selectionOrder.filter({ document.item($0) != nil }).count >= 2 {
            connectSelection()
            return
        }
        let source = canvas.selectionOrder.count == 1 ? canvas.selectionOrder.first : nil
        pad.touchMode = .connect(sourceId: source)
    }

    func startMultiSelect(with id: String? = nil) {
        commitEditing()
        pad.touchMode = .multiSelect
        if let id { canvas.addToSelection(id) }
    }

    func endTouchMode() {
        pad.touchMode = .normal
    }

    /// Card taps while a touch mode is active (installed as `cardTapInterceptor`).
    func handleTouchModeTap(_ id: String) -> Bool {
        switch pad.touchMode {
        case .normal:
            return false
        case .multiSelect:
            commitEditing()
            canvas.toggleSelection(id)
            return true
        case .connect(let source):
            commitEditing()
            guard let source, document.item(source) != nil else {
                canvas.select(id)
                pad.touchMode = .connect(sourceId: id)
                return true
            }
            guard source != id else { return true }
            pad.touchMode = .normal
            perform("Conectar tarjetas") { try $0.connect(from: source, to: id) }
            canvas.select(id)
            return true
        }
    }

    /// First finger (or Pencil / pointer) on the canvas with none down: one-finger gestures count again.
    func touchSequenceBegan() {
        canvas.isMultiTouch = false
        // SwiftUI may drop a cancelled gesture without its onEnded: the card must not stay stuck.
        canvas.cancelledGestureId = nil
    }

    /// Two fingers on the canvas zoom and pan, nothing else: cancels the one-finger gestures in progress, like
    /// ⎋ does on macOS, and ignores the ones that begin before every finger is lifted (`isMultiTouch`).
    func cancelSingleTouchGestures() {
        canvas.isMultiTouch = true
        if let drag = canvas.drag {
            canvas.cancelledGestureId = drag.anchorId
            canvas.drag = nil
        }
        if let resize = canvas.resize {
            canvas.cancelledGestureId = resize.id
            canvas.resize = nil
        }
        if canvas.connectDrag != nil { cancelConnectDrag() }
        cancelBendDrag()
        if canvas.marquee != nil { marqueeEnded() }
    }
}

extension PasteboardReader {
    /// Image types read from the iPad pasteboard, in order of preference.
    static let iPadImageTypes: [UTType] = [.png, .jpeg, .heic, .gif, .webP, .tiff]

    /// Payloads on the iPad pasteboard: image (unless there is real text besides one URL), text /
    /// URLs, then file URLs.
    @MainActor
    static func payloads(from pasteboard: UIPasteboard) -> [InsertPayload] {
        let string = pasteboard.hasStrings ? pasteboard.string?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        if string.map(isSingleURL) ?? true, pasteboard.hasImages, let image = imageData(from: pasteboard) {
            return [image]
        }
        if let string, !string.isEmpty {
            return InsertPayload.classify(text: string)
        }
        if pasteboard.hasURLs, let url = pasteboard.url {
            return url.isFileURL ? [.file(url)] : [.url(url.absoluteString)]
        }
        return []
    }

    @MainActor
    private static func imageData(from pasteboard: UIPasteboard) -> InsertPayload? {
        for type in iPadImageTypes {
            if let data = pasteboard.data(forPasteboardType: type.identifier), !data.isEmpty {
                return .imageData(data, name: nil)
            }
        }
        if let image = pasteboard.image, let data = image.pngData() {
            return .imageData(data, name: nil)
        }
        return nil
    }
}

extension UIResponder {
    private static weak var foundFirstResponder: UIResponder?

    /// Current first responder of the app (nil in logic tests, which run without an application).
    @MainActor
    static var lienzoCurrentFirstResponder: UIResponder? {
        guard PadEnvironment.hasApplication else { return nil }
        foundFirstResponder = nil
        UIApplication.shared.sendAction(#selector(lienzoCaptureFirstResponder), to: nil, from: nil, for: nil)
        return foundFirstResponder
    }

    @objc private func lienzoCaptureFirstResponder() {
        UIResponder.foundFirstResponder = self
    }
}

/// Facts about the process the iPad code runs in.
enum PadEnvironment {
    /// False inside the host-less logic tests (no `UIApplication`).
    static let hasApplication: Bool = Bundle.main.bundleURL.pathExtension == "app"
}
