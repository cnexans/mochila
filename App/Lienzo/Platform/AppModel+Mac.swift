import AppKit
import Foundation
import LienzoCore
import UniformTypeIdentifiers

/// macOS implementations of the platform hooks called by the shared app code (App/Shared):
/// focus and modifier keys, open/save panels, the general pasteboard, Finder and app activation.
/// The iPad app implements the same members in `App/LienzoPad/Platform/AppModel+Pad.swift`.
extension AppModel {
    // MARK: - Keyboard focus and modifiers

    /// True when a text field / text view of the key window is first responder.
    var isTextInputFocused: Bool {
        NSApp?.keyWindow?.firstResponder is NSText
    }

    /// Sends `undo:`/`redo:` through the responder chain when a text view has the focus.
    func forwardUndoToTextInput(redo: Bool) -> Bool {
        guard isTextInputFocused else { return false }
        return NSApp?.sendAction(Selector((redo ? "redo:" : "undo:")), to: nil, from: nil) ?? false
    }

    /// The pointer in canvas view coordinates when it is over the canvas, else nil. Anchor of the
    /// keyboard zoom shortcuts (⌘+ / ⌘= / ⌘− / ⌘0 zoom around the cursor, like pinch and ⌘+wheel);
    /// a menu chosen with the mouse has the pointer in the menu bar, so it zooms around the center.
    var canvasPointerLocation: CGPoint? {
        (canvasKeyView as? CanvasEventView)?.pointerLocation()
    }

    var isShiftHeld: Bool { NSEvent.modifierFlags.contains(.shift) }
    var isCommandHeld: Bool { NSEvent.modifierFlags.contains(.command) }

    /// Brings the app to the front (deep links and files opened from other apps).
    func activateApp() {
        if NSApp?.isRunning == true { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Opens an image card's asset in Preview.
    func openImageFile(_ url: URL, title: String) {
        ExternalOpener.open(file: url, preferringApp: "com.apple.Preview")
    }

    /// Makes the canvas the keyboard target: ends text input and takes the focus away from the
    /// sidebar outline, so ⌫, arrows, ⌘A and ⌘V act on cards after a click on the canvas.
    func endTextFocus() {
        guard let window = NSApp?.keyWindow else { return }
        let responder = window.firstResponder
        guard responder is NSText || responder is NSTableView else { return }
        if let canvasView = canvasKeyView, canvasView.window === window {
            window.makeFirstResponder(canvasView)
        } else {
            window.makeFirstResponder(nil)
        }
    }

    /// "Imagen": lets the user pick image files and adds them side by side.
    func chooseImages() {
        guard hasBoard else { return }
        commitEditing()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Añadir"
        panel.message = "Elige las imágenes que quieres añadir al tablero"
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.addImages(fileURLs: urls, at: nil) }
            }
        }
        if let window = NSApp?.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(panel.runModal())
        }
    }

    // MARK: - Paste

    /// ⌘V (or ⌥⌘V with `splitLines`: one note per line) when no text input has the focus. Cards are
    /// placed at `screenPoint` (the pointer, when it is over the canvas) or the canvas center.
    func pasteFromClipboard(splitLines: Bool, at screenPoint: CGPoint? = nil, pasteboard: NSPasteboard = .general) {
        // Inside a text field the menu shortcut is a plain text paste.
        if isTextInputFocused {
            NSApp?.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
            return
        }
        guard hasBoard else { return }
        commitEditing()
        commitLabelEditing()
        var payloads = PasteboardReader.payloads(from: pasteboard)
        if splitLines, let string = pasteboard.string(forType: .string), !string.isEmpty {
            payloads = [.text(string)]
        }
        guard !payloads.isEmpty else {
            show("El portapapeles no contiene nada que se pueda pegar")
            return
        }
        let world = screenPoint.map { canvas.viewport.toWorld($0) }
        Task { await insert(payloads, at: world, splitLines: splitLines, gesture: .paste) }
    }

    /// Archivo ▸ Importar: lets the user pick `.lienzo` files; each is imported as a new root board
    /// and a reference card to it is left on the current board.
    func chooseArchivesToImport() {
        commitEditing()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "lienzo") ?? .json, .json]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Importar"
        panel.message = "Elige archivos .lienzo exportados desde Lienzo"
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.importArchives(urls) }
            }
        }
        if let window = NSApp?.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(panel.runModal())
        }
    }


    func revealImageInFinder(_ id: String) {
        guard let url = document.images[id]?.assetURL else { return }
        ExternalOpener.reveal(url)
    }

    /// Asks where to save the export (with an "Incluir sub-tableros" option) and writes it.
    func exportBoard(_ boardId: String? = nil, format: ExportFormat) {
        guard let boardId = boardId ?? navigation.currentBoardId, let entry = library.entry(boardId) else { return }
        commitEditing()
        let panel = NSSavePanel()
        panel.title = "Exportar «\(entry.board.title)»"
        panel.message = "Exportar como \(Self.exportFormatTitle(format))"
        panel.prompt = "Exportar"
        panel.nameFieldStringValue = Self.exportFileName(title: entry.board.title, format: format)
        panel.allowedContentTypes = [Self.exportContentType(format)]
        panel.canCreateDirectories = true
        let includeChildren = NSButton(checkboxWithTitle: "Incluir sub-tableros", target: nil, action: nil)
        includeChildren.state = entry.childCount > 0 ? .on : .off
        includeChildren.isEnabled = entry.childCount > 0
        includeChildren.setAccessibilityIdentifier(AccessibilityID.exportIncludeChildren)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 32))
        includeChildren.frame.origin = NSPoint(x: 12, y: 8)
        accessory.addSubview(includeChildren)
        panel.accessoryView = accessory

        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let withChildren = includeChildren.state == .on
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.writeExport(boardId: boardId, format: format, withChildren: withChildren, to: url) }
            }
        }
        if let window = NSApp?.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(panel.runModal())
        }
    }
}
