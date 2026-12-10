import AppKit
import LibretaCore

/// The text box being typed: a plain NSTextView with the Markdown source, placed over the page inside the document
/// view (so it zooms with the page). Formulas are checked while typing; a TeX error shows MathJax's message under the
/// box (CA7). Esc or ⌘↩ (or a click outside) ends editing; the box is then rendered as Markdown on the page.
final class TextBoxEditor: NSView, NSTextViewDelegate {
    private let textView: BoxTextView
    private let errorLabel = NSTextField(labelWithString: "")
    private var session: TextEditSession
    var pageOrigin: CGPoint { didSet { layoutBox() } }
    private let onChange: (String) -> Void
    private let onFinish: () -> Void
    private var errorWork: DispatchWorkItem?

    override var isFlipped: Bool { true }

    var text: String { textView.string }

    init(session: TextEditSession, pageOrigin: CGPoint, paper: PaperColor = .white, onChange: @escaping (String) -> Void, onFinish: @escaping () -> Void) {
        self.session = session
        self.pageOrigin = pageOrigin
        self.onChange = onChange
        self.onFinish = onFinish
        textView = BoxTextView(frame: NSRect(x: 0, y: 0, width: session.data.frame.w, height: max(24, session.data.frame.h)))
        super.init(frame: .zero)
        let data = session.data
        textView.string = data.markdown
        textView.font = CoreTextBoxDrawer.font(data.font, size: data.size, bold: false, italic: false) as NSFont
        // Automatic ink (a paper's default ink) is typed in this paper's, as the page will draw it.
        let ink = PaperPalette.resolved(RGBAColor(hex: data.color) ?? .black, on: paper)
        textView.textColor = NSColor(cgColor: CGDisplayListRenderer.cgColor(ink)) ?? .black
        textView.insertionPointColor = NSColor(cgColor: TextEditorChrome.accent(paper: paper)) ?? .controlAccentColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = .zero
        textView.delegate = self
        textView.onFinish = { [weak self] in self?.onFinish() }
        textView.setAccessibilityIdentifier(AccessibilityID.textEditor)
        textView.setAccessibilityLabel("Texto (Markdown)")
        switch data.align {
        case .center: textView.alignment = .center
        case .right: textView.alignment = .right
        case .justify: textView.alignment = .justified
        case .left: textView.alignment = .left
        }
        wantsLayer = true
        layer?.backgroundColor = TextEditorChrome.background(paper: paper)
        layer?.borderColor = TextEditorChrome.accent(paper: paper)
        layer?.borderWidth = 1
        layer?.cornerRadius = 4
        addSubview(textView)
        errorLabel.textColor = NSColor(srgbHex: 0xD0312D)
        errorLabel.font = .systemFont(ofSize: max(9, data.size * 0.75))
        errorLabel.lineBreakMode = .byWordWrapping
        errorLabel.maximumNumberOfLines = 4
        errorLabel.isHidden = true
        errorLabel.setAccessibilityIdentifier("text.mathError")
        addSubview(errorLabel)
        layoutBox()
        if let caret = session.caret {
            textView.setSelectedRange(NSRange(location: min(caret, (data.markdown as NSString).length), length: 0))
        } else {
            textView.setSelectedRange(NSRange(location: (data.markdown as NSString).length, length: 0))
        }
        checkErrors()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func focus() { window?.makeFirstResponder(textView) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { DispatchQueue.main.async { [weak self] in self?.focus() } }
    }

    private func layoutBox() {
        let data = session.data
        let pad = 4.0
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let used = textView.layoutManager?.usedRect(for: textView.textContainer!).height ?? 0
        let h = max(CGFloat(data.size * 1.4), used + 2)
        textView.frame = NSRect(x: pad, y: pad, width: data.frame.w, height: h)
        var total = h + 2 * pad
        if !errorLabel.isHidden {
            let size = errorLabel.sizeThatFits(NSSize(width: data.frame.w, height: 200))
            errorLabel.frame = NSRect(x: pad, y: total, width: data.frame.w, height: size.height)
            total += size.height + pad
        }
        frame = NSRect(x: pageOrigin.x + data.frame.x - pad, y: pageOrigin.y + data.frame.y - pad,
                       width: data.frame.w + 2 * pad, height: total)
    }

    func textDidChange(_ notification: Notification) {
        onChange(textView.string)
        layoutBox()
        errorWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkErrors() }
        errorWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func checkErrors() {
        if let notes = EditorModel.editingNotes(textView.string, fontSize: session.data.size) {
            errorLabel.stringValue = notes.text
            errorLabel.isHidden = false
            errorLabel.setAccessibilityLabel(notes.accessibility)
        } else {
            errorLabel.isHidden = true
        }
        layoutBox()
    }
}

/// NSTextView that ends editing on Esc and ⌘↩.
final class BoxTextView: NSTextView {
    var onFinish: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onFinish?(); return }
        if event.keyCode == 36, event.modifierFlags.contains(.command) { onFinish?(); return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onFinish?() }
}
