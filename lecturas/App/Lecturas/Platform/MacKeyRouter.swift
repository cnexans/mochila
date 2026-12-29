import AppKit
import LecturasCore
import SwiftUI

/// Plain keys of the library and the reader (docs/SPEC.md «Library UI», «Reader», «Tools»), from a local event
/// monitor so they work whatever SwiftUI view has the focus. Keys typed into a text field, and keys while a sheet or
/// menu is open, are left alone. Menu shortcuts (⌘F, ⌘L, ⌘1–⌘4…) are in `LecturasCommands`.
///
/// Library: ←/→ move the Focus carousel (Cuadrícula: ←/→/↑/↓ move the selection), ⌘I opens the ficha, Enter or ⌘↓ opens the
/// reader. Reader: ←/→, PgUp/PgDn and Space / ⇧Space turn pages (a Space press released within 300 ms without a drag);
/// Space held longer is the temporary Mano until it is released; Esc closes the open panel, then the search.
@MainActor
final class MacKeyRouter {
    private weak var holder: AppHolder?
    private var monitor: Any?
    private var spaceDown: Date?
    private var spaceTimer: Timer?

    init(holder: AppHolder) {
        self.holder = holder
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDragged]) { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) ?? e }
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func handle(_ e: NSEvent) -> NSEvent? {
        guard let app = holder?.app else { return e }
        if e.type == .leftMouseDragged {
            // A drag during the Space press makes it the temporary Mano at once.
            if spaceDown != nil, let r = app.reader, !r.temporaryHand { r.temporaryHand = true }
            return e
        }
        guard let window = e.window, window.isKeyWindow, window.attachedSheet == nil, NSApp.modalWindow == nil else { return e }
        if let tv = window.firstResponder as? NSTextView, tv.isEditable {
            // A field editor left behind by a field that is no longer shown (the library's search under the reader)
            // must not swallow the reader's keys: resign it and route the key.
            if Self.isStale(tv, reader: app.reader, window: window) { window.makeFirstResponder(nil) } else { return e }
        }
        if window.firstResponder is NSTextField { return e }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if let reader = app.reader {
            return handleReader(e, reader, mods)
        }
        guard e.type == .keyDown, app.opening == nil, !app.showSettings, app.libraryModel.ficha == nil,
              app.libraryModel.importBatch == nil else { return e }
        return handleLibrary(e, app.libraryModel, window: window, mods: mods)
    }

    /// A field editor left behind under the reader: the library's search field (it stays in the hierarchy at zero
    /// opacity under the reader), or a field gone from the window or hidden while none of the reader's own text inputs
    /// is open. SwiftUI's multi-line fields (sticky note, highlight note, sheet text box) do not report their hosting
    /// view reliably, so while one of them is open the editor is always theirs; with the library on screen it is never
    /// stale (review round 1: a too-broad check resigned the sticky note's field on its first key).
    static func isStale(_ tv: NSTextView, reader: ReaderModel?, window: NSWindow) -> Bool {
        guard tv.isFieldEditor, let reader else { return false }
        let field = tv.delegate as? NSView
        return isStale(inWindow: field?.window === window, hidden: field?.isHiddenOrHasHiddenAncestor ?? false,
                       identifier: field?.accessibilityIdentifier() ?? "", readerOpen: true,
                       readerTextInput: hasTextInput(reader))
    }

    /// One of the reader's text inputs is open (where a field editor legitimately has the keyboard).
    static func hasTextInput(_ r: ReaderModel) -> Bool {
        r.openSticky != nil || r.highlightMenu != nil || r.showSearch || r.showGoTo || (r.notes.visible && r.notes.tool == .text)
    }

    static func isStale(inWindow: Bool, hidden: Bool, identifier: String, readerOpen: Bool, readerTextInput: Bool) -> Bool {
        guard readerOpen else { return false }
        if identifier == AXID.searchField { return true }
        if readerTextInput { return false }
        return !inWindow || hidden
    }

    private func handleLibrary(_ e: NSEvent, _ model: LibraryModel, window: NSWindow, mods: NSEvent.ModifierFlags) -> NSEvent? {
        guard model.trimmedQuery.isEmpty, !model.books.isEmpty else { return e }
        let grid = model.viewMode == .grid
        if model.viewMode == .shelf, mods.isEmpty {
            // Estante: the arrows walk the shelf, Space opens or closes the selected book's card, Escape closes it.
            switch Int(e.keyCode) {
            case 123: model.shelfMove(dx: -1); return nil // ←
            case 124: model.shelfMove(dx: 1); return nil // →
            case 126: model.shelfMove(dy: -1); return nil // ↑
            case 125: model.shelfMove(dy: 1); return nil // ↓
            case 49: // Space
                if model.shelfCard != nil { model.shelfCard = nil } else if let id = model.focusedBook?.id { model.openShelfCard(id) }
                return nil
            case 53 where model.shelfCard != nil: model.shelfCard = nil; return nil // Esc
            default: break
            }
        }
        switch Int(e.keyCode) {
        case 123 where mods.isEmpty: FocusCarousel.step(model, by: -1); return nil // ←
        case 124 where mods.isEmpty: FocusCarousel.step(model, by: 1); return nil // →
        case 126 where grid && mods.isEmpty: model.focus(index: model.focusIndex - gridColumns(window)); return nil // ↑
        case 125 where grid && mods.isEmpty: model.focus(index: model.focusIndex + gridColumns(window)); return nil // ↓
        case 125 where mods == .command, 36 where mods.isEmpty, 76 where mods.isEmpty: // ⌘↓ or Enter
            if let id = model.focusedBook?.id { PerfMarks.readTapped = Date(); holder?.app?.openReader(id) }
            return nil
        case 34 where mods == .command: // ⌘I
            if let id = model.focusedBook?.id { model.ficha = .init(bookIds: [id], index: 0, afterImport: false) }
            return nil
        case 53 where mods.isEmpty && !model.gridSelection.isEmpty: model.gridSelection = []; return nil // Esc
        default: return e
        }
    }

    /// Columns of the Cuadrícula at this window width (`BookGridView`'s adaptive grid).
    private func gridColumns(_ window: NSWindow) -> Int {
        let w = window.contentLayoutRect.width
        let avail = w - 40 - (w >= 1000 ? 281 : 0)
        return max(1, Int((avail + 18) / 138))
    }

    private func handleReader(_ e: NSEvent, _ r: ReaderModel, _ mods: NSEvent.ModifierFlags) -> NSEvent? {
        if r.showGoTo || r.showSearch && e.keyCode != 53 { return e }
        let code = Int(e.keyCode)
        if code == 49 && (mods.isEmpty || mods == .shift) { // Space
            if e.type == .keyDown {
                if e.isARepeat { return nil }
                spaceDown = Date()
                spaceTimer?.invalidate()
                spaceTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak r] _ in
                    MainActor.assumeIsolated { r?.temporaryHand = true }
                }
            } else {
                spaceTimer?.invalidate()
                let quick = spaceDown.map { Date().timeIntervalSince($0) < 0.3 } ?? false
                spaceDown = nil
                if r.temporaryHand {
                    r.temporaryHand = false
                } else if quick {
                    mods.contains(.shift) ? r.previous() : r.next()
                }
            }
            return nil
        }
        guard e.type == .keyDown else { return e }
        switch code {
        case 123 where mods.isEmpty, 116 where mods.isEmpty: r.previous(); return nil // ←, PgUp
        case 124 where mods.isEmpty, 121 where mods.isEmpty: r.next(); return nil // →, PgDn
        case 115 where mods.isEmpty: r.jump(to: 1); return nil // Home
        case 119 where mods.isEmpty: r.jump(to: r.pageCount); return nil // End
        case 51 where mods.isEmpty, 117 where mods.isEmpty: // Delete, ⌦: the Lazo's selection on the sheet
            if r.notes.visible && !r.notes.selection.isEmpty { r.notes.deleteSelection(); return nil }
            return e
        case 53: // Esc
            if r.notes.visible && !r.notes.selection.isEmpty { r.notes.clearSelection(); return nil }
            if r.openSticky != nil { r.closeSticky(); return nil }
            if r.highlightMenu != nil { r.highlightMenu = nil; return nil }
            if r.showSearch { r.showSearch = false; return nil }
            if r.notes.visible { r.notes.hide(); return nil }
            if r.panelVisible { r.panelVisible = false; return nil }
            if r.chromeHidden { r.chromeHidden = false; return nil }
            return e
        default: return e
        }
    }
}
