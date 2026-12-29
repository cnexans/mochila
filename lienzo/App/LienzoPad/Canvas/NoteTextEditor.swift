import SwiftUI
import UIKit

/// Plain-text UITextView used to edit note markdown inline on iPad (same interface as the macOS
/// `NoteTextEditor`, so the shared `InlineEditorsLayer` drives both). It grows with its content
/// (`onHeightChange`), takes the focus when it appears and disables smart substitutions that would
/// corrupt markdown.
///
/// Commit: ⎋ or ⌘↩ on a hardware keyboard (menu commands, `PadCommands`), hiding the software
/// keyboard, or tapping the canvas.
/// `[[` autocomplete: text / caret changes report the wiki query (`onWikiQuery`); while suggestions
/// are visible ↑ ↓ ↩ ⇥ ⎋ go to `onWikiCommand` (suggestions can also be tapped).
struct NoteTextEditor: UIViewRepresentable {
    @Environment(AppModel.self) private var app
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
    var onBridgeRemoved: (NoteEditorBridge) -> Void = { _ in }

    /// `LIENZO_UITEST_HARDWARE_KEYBOARD=1` (set only by the hardware-keyboard XCUITests): the editor
    /// behaves as with a hardware keyboard attached, where iPadOS never shows the on-screen keyboard
    /// (an empty input view replaces it). On the simulator, XCUITest's synthesized key presses do not
    /// count as an attached keyboard: the on-screen keyboard slides in at every focus change and
    /// sometimes again after a key, and switching between it and the synthesized keys now and then
    /// left the app without events and never idle (the main thread asleep, no event delivered for
    /// minutes: CA13 failed one run in two). Without the on-screen keyboard iPadOS does not
    /// auto-capitalize, so those tests type capitals with ⇧.
    static let hardwareKeyboardOnly = ProcessInfo.processInfo.environment["LIENZO_UITEST_HARDWARE_KEYBOARD"] == "1"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> NoteUITextView {
        let textView = NoteUITextView()
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.autocorrectionType = .default
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.autocapitalizationType = .sentences
        textView.textContainer.lineFragmentPadding = 0
        // Once: setting it again while typing moves the caret to the start.
        if centered { textView.textAlignment = .center }
        textView.text = text
        textView.accessibilityIdentifier = AccessibilityID.noteEditor
        textView.accessibilityLabel = "Editor de nota"
        if Self.hardwareKeyboardOnly { textView.inputView = UIView(frame: .zero) }
        context.coordinator.textView = textView
        onBridge(context.coordinator)
        apply(to: textView)
        let end = textView.endOfDocument
        textView.selectedTextRange = textView.textRange(from: selectsAll ? textView.beginningOfDocument : end, to: end)
        Self.focus(textView, attempts: 10)
        return textView
    }

    static func dismantleUIView(_ textView: NoteUITextView, coordinator: Coordinator) {
        coordinator.isDismantled = true
        let parent = coordinator.parent
        parent.onBridgeRemoved(coordinator)
        DispatchQueue.main.async { parent.onWikiQuery(nil) }
    }

    func updateUIView(_ textView: NoteUITextView, context: Context) {
        context.coordinator.parent = self
        if textView.text != text {
            let selection = textView.selectedRange
            textView.text = text
            let length = (text as NSString).length
            textView.selectedRange = NSRange(location: min(selection.location, length), length: 0)
        }
        apply(to: textView)
    }

    private func apply(to textView: UITextView) {
        let font = UIFont.systemFont(ofSize: fontSize)
        if textView.font != font { textView.font = font }
        let insets = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        if textView.textContainerInset != insets { textView.textContainerInset = insets }
        let report = onHeightChange
        DispatchQueue.main.async { [weak textView] in
            guard let textView else { return }
            Self.reportHeight(of: textView, onHeightChange: report)
        }
    }

    private static func focus(_ textView: UITextView, attempts: Int) {
        DispatchQueue.main.async { [weak textView] in
            guard let textView else { return }
            if textView.window != nil {
                textView.becomeFirstResponder()
            } else if attempts > 0 {
                focus(textView, attempts: attempts - 1)
            }
        }
    }

    static func reportHeight(of textView: UITextView, onHeightChange: (CGFloat) -> Void) {
        let width = textView.bounds.width > 0 ? textView.bounds.width : 220
        let size = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let line = (textView.font ?? .systemFont(ofSize: 13)).lineHeight
        onHeightChange(ceil(max(size.height, line + textView.textContainerInset.top + textView.textContainerInset.bottom)))
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, NoteEditorBridge {
        var parent: NoteTextEditor
        weak var textView: NoteUITextView?
        var isDismantled = false

        init(_ parent: NoteTextEditor) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            NoteTextEditor.reportHeight(of: textView, onHeightChange: parent.onHeightChange)
            reportWikiQuery()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            reportWikiQuery()
        }

        /// The software keyboard was dismissed (or the focus moved elsewhere): save the note, unless
        /// the editor is going away anyway.
        func textViewDidEndEditing(_ textView: UITextView) {
            let app = parent.app
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isDismantled, self.textView?.isFirstResponder == false else { return }
                // A suggestion tap or a sheet may steal the focus briefly: only commit when nothing
                // else is being typed into.
                if !app.isTextInputFocused { app.commitEditing() }
            }
        }

        /// ⌘+ / ⌘= / ⌘− while typing (`NoteUITextView`): zoom the canvas.
        func zoomFromKeyboard(_ direction: Int) {
            parent.app.zoomFromKeyboard(direction)
        }

        /// Hardware keys: ⎋ and ⌘↩ commit; ↑ ↓ ↩ ⇥ ⎋ drive the `[[` suggestions when visible.
        func handleKey(_ key: UIKey) -> Bool {
            if let direction = CanvasInputView.zoomDirection(for: key) {
                zoomFromKeyboard(direction)
                return true
            }
            let command: WikiEditorCommand?
            switch key.keyCode {
            case .keyboardUpArrow: command = .up
            case .keyboardDownArrow: command = .down
            case .keyboardReturnOrEnter, .keypadEnter:
                if key.modifierFlags.contains(.command) {
                    parent.app.commitEditing()
                    return true
                }
                command = .accept
            case .keyboardTab: command = key.modifierFlags.isEmpty ? .accept : nil
            case .keyboardEscape: command = .cancel
            default: command = nil
            }
            if let command, parent.onWikiCommand(command) { return true }
            if key.keyCode == .keyboardEscape {
                parent.app.commitEditing()
                return true
            }
            return false
        }

        private func reportWikiQuery() {
            guard let textView else { return }
            let selection = textView.selectedRange
            var query: WikiQuery?
            if selection.length == 0, let match = WikiAutocomplete.query(in: textView.text, caret: selection.location) {
                var caret = CGRect.zero
                if let position = textView.selectedTextRange?.end {
                    caret = textView.caretRect(for: position)
                }
                query = WikiQuery(query: match.query, range: match.range, caretRect: caret)
            }
            // No autocorrection inside `[[…`: it would rewrite board titles being typed.
            let correction: UITextAutocorrectionType = query == nil ? .default : .no
            if textView.autocorrectionType != correction {
                textView.autocorrectionType = correction
                textView.spellCheckingType = query == nil ? .default : .no
                if textView.isFirstResponder { textView.reloadInputViews() }
            }
            let report = parent.onWikiQuery
            DispatchQueue.main.async { report(query) }
        }

        // MARK: NoteEditorBridge

        func replaceCharacters(in range: NSRange, with string: String) {
            guard let textView else { return }
            let length = (textView.text as NSString).length
            guard range.location + range.length <= length,
                  let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                  let end = textView.position(from: start, offset: range.length),
                  let textRange = textView.textRange(from: start, to: end) else { return }
            // `replace(_:withText:)` registers with the text view's undo manager.
            textView.replace(textRange, withText: string)
            let caret = range.location + (string as NSString).length
            textView.selectedRange = NSRange(location: caret, length: 0)
            if !textView.isFirstResponder { textView.becomeFirstResponder() }
        }
    }
}

/// Text view forwarding hardware keys to the coordinator before the text system sees them
/// (`[[` suggestion navigation). ⎋ and ⌘↩ are menu commands (`PadCommands`).
final class NoteUITextView: UITextView {
    weak var coordinator: NoteTextEditor.Coordinator?

    /// ⌘+ / ⌘= / ⌘− zoom the canvas while typing, as the macOS menu items do (the text is plain:
    /// there is no font size to change).
    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + CanvasInputView.zoomKeyCommands(action: #selector(keyZoom(_:)))
    }

    @objc private func keyZoom(_ command: UIKeyCommand) {
        guard let direction = CanvasInputView.zoomDirection(forKeyInput: command.input) else { return }
        coordinator?.zoomFromKeyboard(direction)
    }

    override func increaseSize(_ sender: Any?) { coordinator?.zoomFromKeyboard(1) }
    override func decreaseSize(_ sender: Any?) { coordinator?.zoomFromKeyboard(-1) }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key, coordinator?.handleKey(key) == true { handled = true }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }
}
