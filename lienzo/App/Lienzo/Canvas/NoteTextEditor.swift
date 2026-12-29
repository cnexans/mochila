import AppKit
import SwiftUI

/// Plain-text NSTextView used to edit note markdown inline. It grows with its content (reported
/// through `onHeightChange`), takes keyboard focus when it appears and disables smart
/// substitutions that would corrupt markdown. ⎋ / ⌘↩ are handled by `CanvasEventMonitor`.
///
/// `[[` autocomplete: every text or caret change reports the wiki query under the caret
/// (`onWikiQuery`); while suggestions are visible ↑ ↓ ↩ ⇥ go to `onWikiCommand`. The coordinator is
/// the `NoteEditorBridge` used to insert the chosen link (undoable).
struct NoteTextEditor: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat
    var inset: CGFloat
    /// Shapes center their text.
    var centered = false
    /// The text starts selected (a new element with its default name).
    var selectsAll = false
    var onHeightChange: (CGFloat) -> Void
    var onWikiQuery: (WikiQuery?) -> Void = { _ in }
    var onWikiCommand: (WikiEditorCommand) -> Bool = { _ in false }
    var onBridge: (NoteEditorBridge?) -> Void = { _ in }
    /// Called when this editor goes away with its own bridge: the owner clears its reference only if
    /// it still points at this editor (a new editor may already have registered).
    var onBridgeRemoved: (NoteEditorBridge) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.textContainer?.lineFragmentPadding = 0
        // Once: setting it again while typing moves the caret to the start.
        if centered { textView.alignment = .center }
        textView.string = text
        textView.setAccessibilityIdentifier(AccessibilityID.noteEditor)
        textView.setAccessibilityLabel("Editor de nota")

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        onBridge(context.coordinator)
        apply(to: textView)
        let length = (text as NSString).length
        textView.setSelectedRange(selectsAll ? NSRange(location: 0, length: length) : NSRange(location: length, length: 0))
        Self.focus(textView, attempts: 10)
        return scrollView
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        let parent = coordinator.parent
        parent.onBridgeRemoved(coordinator)
        // Not during the view update: the callback mutates observed state.
        DispatchQueue.main.async { parent.onWikiQuery(nil) }
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        if textView.string != text {
            let selection = textView.selectedRanges
            textView.string = text
            textView.selectedRanges = selection
        }
        apply(to: textView)
    }

    private func apply(to textView: NSTextView) {
        let font = NSFont.systemFont(ofSize: fontSize)
        if textView.font != font {
            textView.font = font
            textView.typingAttributes[.font] = font
        }
        let size = NSSize(width: inset, height: inset)
        if textView.textContainerInset != size { textView.textContainerInset = size }
        DispatchQueue.main.async { [weak textView] in
            guard let textView else { return }
            Self.reportHeight(of: textView, onHeightChange: onHeightChange)
        }
    }

    /// Makes the text view first responder once it is in a window (retrying a few run loop turns).
    private static func focus(_ textView: NSTextView, attempts: Int) {
        DispatchQueue.main.async { [weak textView] in
            guard let textView else { return }
            if let window = textView.window {
                window.makeFirstResponder(textView)
            } else if attempts > 0 {
                focus(textView, attempts: attempts - 1)
            }
        }
    }

    static func reportHeight(of textView: NSTextView, onHeightChange: (CGFloat) -> Void) {
        guard let container = textView.textContainer, let layoutManager = textView.layoutManager else { return }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container).height
        let lineHeight = layoutManager.defaultLineHeight(for: textView.font ?? .systemFont(ofSize: 13))
        onHeightChange(ceil(max(used, lineHeight) + textView.textContainerInset.height * 2))
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NoteEditorBridge {
        var parent: NoteTextEditor
        weak var textView: NSTextView?
        weak var scrollView: NSScrollView?

        init(_ parent: NoteTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            NoteTextEditor.reportHeight(of: textView, onHeightChange: parent.onHeightChange)
            reportWikiQuery()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            reportWikiQuery()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let command: WikiEditorCommand?
            switch selector {
            case #selector(NSResponder.moveUp(_:)): command = .up
            case #selector(NSResponder.moveDown(_:)): command = .down
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): command = .accept
            case #selector(NSResponder.cancelOperation(_:)): command = .cancel
            default: command = nil
            }
            guard let command else { return false }
            return parent.onWikiCommand(command)
        }

        /// Wiki query under the caret (nil when there is a selection or no open `[[`). Reported on
        /// the next run loop turn: selection changes also happen while SwiftUI updates the view.
        private func reportWikiQuery() {
            guard let textView else { return }
            let selection = textView.selectedRange()
            var query: WikiQuery?
            if selection.length == 0, let match = WikiAutocomplete.query(in: textView.string, caret: selection.location) {
                query = WikiQuery(query: match.query, range: match.range, caretRect: caretRect(at: selection.location))
            }
            let report = parent.onWikiQuery
            DispatchQueue.main.async { report(query) }
        }

        /// Caret rectangle in the scroll view's (= editor's) coordinates.
        private func caretRect(at location: Int) -> CGRect {
            guard let textView, let scrollView else { return .zero }
            var rect = CGRect.zero
            if let window = textView.window {
                let screenRect = textView.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
                let windowRect = window.convertFromScreen(screenRect)
                rect = scrollView.convert(windowRect, from: nil)
            }
            if rect.height <= 0, let layoutManager = textView.layoutManager, let container = textView.textContainer {
                let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: max(0, location - 1), length: location > 0 ? 1 : 0),
                                                      actualCharacterRange: nil)
                var bounds = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
                bounds.origin.x += textView.textContainerOrigin.x + (location > 0 ? bounds.width : 0)
                bounds.origin.y += textView.textContainerOrigin.y
                bounds.size.width = 1
                rect = scrollView.convert(bounds, from: textView)
            }
            return rect
        }

        // MARK: NoteEditorBridge

        func replaceCharacters(in range: NSRange, with string: String) {
            guard let textView else { return }
            let length = (textView.string as NSString).length
            guard range.location + range.length <= length else { return }
            if textView.shouldChangeText(in: range, replacementString: string) {
                textView.textStorage?.replaceCharacters(in: range, with: string)
                textView.didChangeText()
                textView.setSelectedRange(NSRange(location: range.location + (string as NSString).length, length: 0))
            }
            // A click on the suggestion popover must not leave the canvas with the keyboard.
            if let window = textView.window, window.firstResponder !== textView { window.makeFirstResponder(textView) }
        }
    }
}
