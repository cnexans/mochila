import LibretaCore
import UIKit

/// The text box being typed on iPad: a UITextView with the Markdown source over the page. It lives in the scroll
/// view's (unzoomed) coordinates with its font scaled by the zoom, so the text stays crisp; the canvas moves it with
/// the page (`layout(pageOrigin:zoom:)`).
///
/// - Scribble: UITextView takes Apple Pencil handwriting natively («Escritura a mano» in text boxes, docs/SPEC.md
///   "Escritura a texto"); the canvas does not take Pencil touches that start on the box.
/// - Formulas are checked while typing: a TeX error shows MathJax's message under the box (CA7).
/// - Esc or ⌘↩ (hardware keyboard), «Listo» in the keyboard bar, or a tap outside ends editing.
final class PadTextBoxEditor: UIView, UITextViewDelegate {
    let textView = BoxTextView()
    private let errorLabel = UILabel()
    private let session: TextEditSession
    private let onChange: (String) -> Void
    private let onFinish: () -> Void
    private var errorWork: DispatchWorkItem?
    private var pageOrigin: CGPoint = .zero
    private var zoom: Double = 1
    private static let pad = 4.0
    /// Called when the box's height changes (a new line, the TeX error note): the canvas keeps it above the keyboard.
    var onGrow: (() -> Void)?

    var text: String { textView.text ?? "" }

    init(session: TextEditSession, paper: PaperColor = .white, onChange: @escaping (String) -> Void,
         onFinish: @escaping () -> Void) {
        self.session = session
        self.onChange = onChange
        self.onFinish = onFinish
        super.init(frame: .zero)
        let data = session.data
        // The paper's color, not white: light ink on «Negra» paper stays readable while typing.
        backgroundColor = UIColor(cgColor: TextEditorChrome.background(paper: paper))
        layer.borderColor = TextEditorChrome.accent(paper: paper)
        layer.borderWidth = 1
        layer.cornerRadius = 4
        textView.text = data.markdown
        // Automatic ink (a paper's default ink) is typed in this paper's, as the page will draw it.
        textView.textColor = UIColor(cgColor: CGDisplayListRenderer.cgColor(
            PaperPalette.resolved(RGBAColor(hex: data.color) ?? .black, on: paper)))
        textView.tintColor = UIColor(cgColor: TextEditorChrome.accent(paper: paper))
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.autocorrectionType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.autocapitalizationType = .sentences
        textView.delegate = self
        textView.onFinish = { [weak self] in self?.onFinish() }
        textView.accessibilityIdentifier = AccessibilityID.textEditor
        textView.accessibilityLabel = "Texto (Markdown)"
        switch data.align {
        case .center: textView.textAlignment = .center
        case .right: textView.textAlignment = .right
        case .justify: textView.textAlignment = .justified
        case .left: textView.textAlignment = .left
        }
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        let done = UIBarButtonItem(title: "Listo", style: .done, target: self, action: #selector(doneTapped))
        done.accessibilityIdentifier = AccessibilityID.textDone
        bar.items = [UIBarButtonItem(systemItem: .flexibleSpace), done]
        textView.inputAccessoryView = bar
        addSubview(textView)
        errorLabel.textColor = UIColor(srgbHex: 0xD0312D)
        errorLabel.numberOfLines = 4
        errorLabel.isHidden = true
        errorLabel.accessibilityIdentifier = "text.mathError"
        addSubview(errorLabel)
        let caret = min(session.caret ?? (data.markdown as NSString).length, (data.markdown as NSString).length)
        textView.selectedRange = NSRange(location: caret, length: 0)
        checkErrors()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func focus() {
        DispatchQueue.main.async { [weak self] in _ = self?.textView.becomeFirstResponder() }
    }

    @objc private func doneTapped() { onFinish() }

    /// Places the box: `pageOrigin` = the page's top-left in the scroll view's coordinates.
    func layout(pageOrigin: CGPoint, zoom: Double) {
        self.pageOrigin = pageOrigin
        self.zoom = max(zoom, 0.05)
        relayout()
    }

    private func relayout() {
        let data = session.data
        let z = CGFloat(zoom)
        let font = CoreTextBoxDrawer.font(data.font, size: data.size * zoom, bold: false, italic: false) as UIFont
        if textView.font != font { textView.font = font }
        errorLabel.font = .systemFont(ofSize: max(11, CGFloat(data.size * 0.75) * z))
        let width = CGFloat(data.frame.w) * z
        let pad = CGFloat(Self.pad) * z
        let fitted = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let h = max(CGFloat(data.size * 1.4) * z, fitted)
        textView.frame = CGRect(x: pad, y: pad, width: width, height: h)
        var total = h + 2 * pad
        if !errorLabel.isHidden {
            let size = errorLabel.sizeThatFits(CGSize(width: width, height: 400))
            errorLabel.frame = CGRect(x: pad, y: total, width: width, height: size.height)
            total += size.height + pad
        }
        let old = frame
        frame = CGRect(x: pageOrigin.x + CGFloat(data.frame.x) * z - pad, y: pageOrigin.y + CGFloat(data.frame.y) * z - pad,
                       width: width + 2 * pad, height: total)
        if abs(old.height - frame.height) > 0.5 { onGrow?() }
    }

    func textViewDidChange(_ textView: UITextView) {
        onChange(text)
        relayout()
        errorWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkErrors() }
        errorWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func checkErrors() {
        if let notes = EditorModel.editingNotes(text, fontSize: session.data.size) {
            errorLabel.text = notes.text
            errorLabel.accessibilityLabel = notes.accessibility
            errorLabel.isHidden = false
        } else {
            errorLabel.isHidden = true
            errorLabel.text = nil
        }
        relayout()
    }
}

/// UITextView that ends editing with Esc or ⌘↩ on a hardware keyboard.
final class BoxTextView: UITextView {
    var onFinish: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(finish))
        esc.wantsPriorityOverSystemBehavior = true
        esc.discoverabilityTitle = "Terminar el texto"
        let done = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(finish))
        done.discoverabilityTitle = "Terminar el texto"
        return [esc, done]
    }

    @objc private func finish() { onFinish?() }
}
