import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UIKit input layer of the iPad canvas, placed under the cards (empty canvas areas reach it).
///
/// On the empty canvas (this view):
/// - tap: deselect (or select the connection under the finger); double tap: new note there;
/// - one-finger drag: pans (finger and Apple Pencil, which acts like a finger: SPEC-MOBILE), or
///   draws a selection marquee (trackpad / mouse pointer, like a mouse drag on macOS);
/// - long press: menu (Nueva nota aquí, Pegar, Seleccionar todo).
///
/// Everywhere on the canvas, cards included (recognizers installed on the hosting view and
/// filtered to this view's bounds):
/// - pinch (touch or trackpad): zoom around the fingers;
/// - two-finger drag: pan; trackpad two-finger scroll: pan (⌘ + scroll zooms, like macOS).
/// From the second finger until every finger is lifted, cards and arrows ignore their own drags.
///
/// It is also the canvas key view (`AppModel.canvasKeyView`): while no text input has the focus,
/// hardware keys act on cards (⌫ delete, ↩ edit, ⎋ cancel/deselect, arrows nudge 1 pt / ⇧ 10 pt,
/// ⌘A select all, ⌘V paste) and ⌘+ / ⌘= / ⌘− zoom (`zoomKeyCommands`, and `zoomDirection(for:)`
/// in `pressesBegan`: the menu items alone never received them). Other ⌘
/// shortcuts identical to macOS come from `PadCommands`. A trackpad or mouse pointer over the canvas
/// is tracked (`pointerLocation`) so keyboard zoom happens around it, as on the Mac.
struct CanvasInputLayer: UIViewRepresentable {
    let app: AppModel

    func makeUIView(context: Context) -> CanvasInputView {
        let view = CanvasInputView()
        view.app = app
        app.canvasKeyView = view
        return view
    }

    func updateUIView(_ view: CanvasInputView, context: Context) {
        view.app = app
        if app.canvasKeyView !== view { app.canvasKeyView = view }
    }

    static func dismantleUIView(_ view: CanvasInputView, coordinator: ()) {
        view.uninstallHostRecognizers()
    }
}

final class CanvasInputView: UIView, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    weak var app: AppModel?

    private let tap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private let backgroundPan = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let twoFingerPan = UIPanGestureRecognizer()
    private let scrollPan = UIPanGestureRecognizer()
    private let hover = UIHoverGestureRecognizer()
    /// Follows the touches on the canvas, cards included (it never recognizes anything).
    let touchTracker = CanvasTouchTracker()
    private weak var host: UIView?

    /// The trackpad / mouse pointer in this view's coordinates while it hovers over the canvas
    /// (cards included), else nil. Anchor of the keyboard zoom shortcuts (`AppModel.canvasPointerLocation`).
    private(set) var pointerLocation: CGPoint?

    /// What a one-finger (or Pencil / pointer) drag on the empty canvas does.
    enum BackgroundDrag: Equatable {
        case pan, marquee
    }

    /// Finger and Apple Pencil pan ("Apple Pencil: tap/drag like a finger", SPEC-MOBILE); a trackpad
    /// or mouse pointer draws a selection marquee, like a mouse drag on macOS.
    static func backgroundDrag(for touchType: UITouch.TouchType) -> BackgroundDrag {
        touchType == .indirectPointer ? .marquee : .pan
    }

    /// Kind of the last touch that started on the empty canvas (finger, Pencil, pointer).
    private(set) var lastTouchType: UITouch.TouchType = .direct
    /// Background drag mode decided when the drag begins (nil while no drag is running).
    private(set) var backgroundDrag: BackgroundDrag?
    private var marqueeStart: CGPoint = .zero
    /// Location of the last long press (context menu actions place cards there).
    private var menuLocation: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        accessibilityIdentifier = AccessibilityID.padCanvasInput
        isAccessibilityElement = false

        tap.addTarget(self, action: #selector(handleTap(_:)))
        tap.delegate = self
        doubleTap.numberOfTapsRequired = 2
        doubleTap.addTarget(self, action: #selector(handleDoubleTap(_:)))
        doubleTap.delegate = self
        backgroundPan.maximumNumberOfTouches = 1
        backgroundPan.addTarget(self, action: #selector(handleBackgroundPan(_:)))
        backgroundPan.delegate = self
        [tap, doubleTap, backgroundPan].forEach(addGestureRecognizer)

        pinch.addTarget(self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.addTarget(self, action: #selector(handleTwoFingerPan(_:)))
        twoFingerPan.delegate = self
        // Trackpad / mouse wheel scrolling only (no touches).
        scrollPan.allowedScrollTypesMask = .all
        scrollPan.allowedTouchTypes = []
        scrollPan.addTarget(self, action: #selector(handleScroll(_:)))
        scrollPan.delegate = self
        hover.addTarget(self, action: #selector(handleHover(_:)))
        hover.delegate = self
        touchTracker.delegate = self
        touchTracker.onSecondFinger = { [weak self] in
            guard let self, let app = self.app else { return }
            self.beginMultiTouch(app)
        }

        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Host recognizers

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            uninstallHostRecognizers()
        } else {
            installHostRecognizers()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, !(UIResponder.lienzoCurrentFirstResponder is UITextInput) else { return }
                self.becomeFirstResponder()
            }
        }
    }

    /// Pinch and two-finger pans must work over cards too: they are installed on the root view of
    /// the view controller hosting the canvas and filtered to this view's bounds.
    private func installHostRecognizers() {
        guard let target = hostingRootView(), target !== host else { return }
        uninstallHostRecognizers()
        host = target
        [touchTracker, pinch, twoFingerPan, scrollPan, hover].forEach(target.addGestureRecognizer)
    }

    func uninstallHostRecognizers() {
        guard let host else { return }
        [touchTracker, pinch, twoFingerPan, scrollPan, hover].forEach(host.removeGestureRecognizer)
        self.host = nil
        pointerLocation = nil
    }

    private func hostingRootView() -> UIView? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller.view }
            responder = current.next
        }
        return window
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if recognizer === touchTracker {
            guard acceptsHostTouch(at: touch.location(in: self), view: touch.view) else { return false }
            // Asked before any recognizer gets the touch: a drag that starts with it already counts.
            if touchTracker.isIdle { app?.touchSequenceBegan() }
            return true
        }
        if recognizer === pinch || recognizer === twoFingerPan {
            return acceptsHostTouch(at: touch.location(in: self), view: touch.view)
        }
        if recognizer === tap || recognizer === doubleTap || recognizer === backgroundPan {
            lastTouchType = touch.type
        }
        return true
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
        if recognizer === scrollPan, event.type == .scroll {
            return acceptsHostTouch(at: recognizer.location(in: self), view: nil)
        }
        return true
    }

    private func acceptsHostTouch(at location: CGPoint, view: UIView?) -> Bool {
        guard bounds.contains(location), window != nil else { return false }
        // The inline video player keeps its own gestures.
        var current = view
        while let v = current, v !== self {
            if String(describing: type(of: v)).contains("WKContentView") { return false }
            current = v.superview
        }
        return true
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let multiTouch: Set<UIGestureRecognizer> = [pinch, twoFingerPan]
        if multiTouch.contains(recognizer) && multiTouch.contains(other) { return true }
        if recognizer === tap && other === doubleTap || recognizer === doubleTap && other === tap { return true }
        // SwiftUI's own recognizers (card drags, taps) keep working next to the host recognizers
        // until a two-finger gesture begins (`cancelSingleTouchGestures`).
        return !([tap, doubleTap, backgroundPan, pinch, twoFingerPan, scrollPan, hover, touchTracker] as [UIGestureRecognizer]).contains(other)
    }

    // MARK: Background gestures

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        backgroundTapped(at: recognizer.location(in: self))
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        app?.backgroundDoubleTapped(at: recognizer.location(in: self))
    }

    /// Tap on the empty canvas (finger, Pencil or pointer alike).
    func backgroundTapped(at point: CGPoint) {
        guard let app else { return }
        app.backgroundTapped(at: point)
        if app.pad.touchMode != .normal { app.endTouchMode() }
        becomeFirstResponder()
    }

    /// The canvas's own recognizers (tests feed touches through the delegate).
    var backgroundRecognizers: (tap: UIGestureRecognizer, doubleTap: UIGestureRecognizer, pan: UIGestureRecognizer) {
        (tap, doubleTap, backgroundPan)
    }

    @objc private func handleBackgroundPan(_ recognizer: UIPanGestureRecognizer) {
        // The two-finger pan already moves the canvas.
        if app?.canvas.isMultiTouch == true {
            backgroundDragEnded()
            return
        }
        let location = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            backgroundDragBegan(at: location, translation: recognizer.translation(in: self))
            recognizer.setTranslation(.zero, in: self)
        case .changed:
            backgroundDragChanged(at: location, translation: recognizer.translation(in: self))
            recognizer.setTranslation(.zero, in: self)
        case .ended, .cancelled, .failed:
            backgroundDragEnded()
        default:
            break
        }
    }

    /// Start of a one-finger / Pencil / pointer drag on the empty canvas (`translation` = distance
    /// already covered when the recognizer began). The mode follows the touch that started it.
    func backgroundDragBegan(at location: CGPoint, translation: CGPoint) {
        guard let app else { return }
        let drag = Self.backgroundDrag(for: lastTouchType)
        backgroundDrag = drag
        marqueeStart = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
        switch drag {
        case .marquee: app.marqueeChanged(start: marqueeStart, current: location)
        case .pan: app.pan(by: CGSize(width: translation.x, height: translation.y))
        }
    }

    /// `translation` = movement since the previous call.
    func backgroundDragChanged(at location: CGPoint, translation: CGPoint) {
        guard let app, let drag = backgroundDrag else { return }
        switch drag {
        case .marquee: app.marqueeChanged(start: marqueeStart, current: location)
        case .pan: app.pan(by: CGSize(width: translation.x, height: translation.y))
        }
    }

    func backgroundDragEnded() {
        if backgroundDrag == .marquee { app?.marqueeEnded() }
        backgroundDrag = nil
    }

    /// A second finger turns any one-finger gesture into a two-finger one.
    private func beginMultiTouch(_ app: AppModel) {
        app.cancelSingleTouchGestures()
        if backgroundPan.state == .began || backgroundPan.state == .changed {
            backgroundPan.isEnabled = false
            backgroundPan.isEnabled = true
        }
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        guard let app else { return }
        switch recognizer.state {
        case .began:
            beginMultiTouch(app)
            fallthrough
        case .changed:
            let anchor = recognizer.location(in: self)
            if recognizer.scale.isFinite, recognizer.scale > 0 {
                app.zoom(by: recognizer.scale, around: anchor)
            }
            recognizer.scale = 1
        default:
            break
        }
    }

    @objc private func handleTwoFingerPan(_ recognizer: UIPanGestureRecognizer) {
        guard let app else { return }
        switch recognizer.state {
        case .began:
            beginMultiTouch(app)
            fallthrough
        case .changed:
            let translation = recognizer.translation(in: self)
            app.pan(by: CGSize(width: translation.x, height: translation.y))
            recognizer.setTranslation(.zero, in: self)
        default:
            break
        }
    }

    @objc private func handleScroll(_ recognizer: UIPanGestureRecognizer) {
        guard let app, recognizer.state == .began || recognizer.state == .changed else { return }
        let translation = recognizer.translation(in: self)
        if recognizer.modifierFlags.contains(.command) {
            // ⌘ + scroll zooms around the pointer (macOS behavior).
            app.zoom(by: exp(-translation.y / 200), around: recognizer.location(in: self))
        } else {
            app.pan(by: CGSize(width: translation.x, height: translation.y))
        }
        recognizer.setTranslation(.zero, in: self)
    }

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            pointerMoved(to: recognizer.location(in: self))
        default:
            pointerMoved(to: nil)
        }
    }

    /// Pointer hover over the host view (`location` in this view's coordinates, nil when it left):
    /// only points inside the canvas count.
    func pointerMoved(to location: CGPoint?) {
        if let location, bounds.contains(location) {
            pointerLocation = location
        } else {
            pointerLocation = nil
        }
    }

    // MARK: Context menu (long press on the empty canvas)

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let app, app.hasBoard else { return nil }
        menuLocation = location
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let note = UIAction(title: "Nueva nota aquí", image: UIImage(systemName: "note.text")) { _ in
                guard let self, let app = self.app else { return }
                app.createNote(at: app.canvas.viewport.toWorld(self.menuLocation ?? location))
            }
            let paste = UIAction(title: "Pegar aquí", image: UIImage(systemName: "doc.on.clipboard")) { _ in
                guard let self, let app = self.app else { return }
                app.pasteFromClipboard(splitLines: false, at: self.menuLocation ?? location)
            }
            let selectAll = UIAction(title: "Seleccionar todo", image: UIImage(systemName: "checkmark.circle")) { _ in
                self?.app?.selectAll()
            }
            return UIMenu(children: [note, paste, selectAll])
        }
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }

    /// ↩, ⌫ and the arrows as key commands with priority over the system: iPadOS otherwise uses
    /// them for keyboard focus navigation before `pressesBegan` sees them. (⎋ is the "Cancelar" menu
    /// command, `PadCommands`.) `pressesBegan` stays as the fallback and tracks modifiers.
    override var keyCommands: [UIKeyCommand]? {
        var commands: [UIKeyCommand] = [
            UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(keyReturn)),
            UIKeyCommand(input: "\u{8}", modifierFlags: [], action: #selector(keyDelete)),
            UIKeyCommand(input: UIKeyCommand.inputDelete, modifierFlags: [], action: #selector(keyDelete)),
        ]
        for flags: UIKeyModifierFlags in [[], .shift] {
            commands += [
                UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: flags, action: #selector(keyArrow(_:))),
                UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: flags, action: #selector(keyArrow(_:))),
                UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: flags, action: #selector(keyArrow(_:))),
                UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: flags, action: #selector(keyArrow(_:))),
            ]
        }
        commands += Self.zoomKeyCommands(action: #selector(keyZoom(_:)))
        for command in commands { command.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    /// ⌘+ / ⌘= (with or without ⇧: layouts where + needs ⇧ send ⌘⇧= or ⌘⇧+) zoom in, ⌘− zooms out,
    /// like the macOS canvas. Key commands with priority over the system: iPadOS binds ⌘+ / ⌘− to
    /// its standard Bigger / Smaller text commands, which shadow the "Acercar" / "Alejar" menu items
    /// (`PadCommands`). The note editor has the same commands (`NoteUITextView`), so the keys zoom
    /// while typing too, as the macOS menu items do.
    static func zoomKeyCommands(action: Selector) -> [UIKeyCommand] {
        var commands: [UIKeyCommand] = []
        for flags: UIKeyModifierFlags in [.command, [.command, .shift]] {
            for input in ["+", "="] {
                commands.append(UIKeyCommand(input: input, modifierFlags: flags, action: action))
            }
        }
        commands.append(UIKeyCommand(input: "-", modifierFlags: .command, action: action))
        for command in commands { command.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    /// Zoom step of a hardware key press: ⌘ with "+" / "=" (+1) or "-" (-1), whatever the layout puts
    /// on the key; else, by position, ⌘ with the keys right of 0 on a US keyboard (= and -) or the
    /// keypad's + and -. The position also covers layouts where those keys type something else
    /// (Spanish: ¡ and '), and XCUITest, which sends US key codes. nil for other keys.
    static func zoomDirection(for key: UIKey) -> Int? {
        guard key.modifierFlags.intersection([.command, .alternate, .control]) == .command else { return nil }
        if let direction = zoomDirection(forKeyInput: key.charactersIgnoringModifiers) { return direction }
        switch key.keyCode {
        case .keyboardEqualSign, .keypadPlus: return 1
        case .keyboardHyphen, .keypadHyphen: return -1
        default: return nil
        }
    }

    /// Zoom step of a zoom key (`zoomKeyCommands`): +1 in, -1 out, nil for other keys.
    static func zoomDirection(forKeyInput input: String?) -> Int? {
        switch input {
        case "+", "=": return 1
        case "-": return -1
        default: return nil
        }
    }

    @objc private func keyZoom(_ command: UIKeyCommand) {
        guard let app, let direction = Self.zoomDirection(forKeyInput: command.input) else { return }
        app.zoomFromKeyboard(direction)
    }

    // The system's Bigger / Smaller commands (⌘+ / ⌘− when no key command takes them) zoom the canvas.
    override func increaseSize(_ sender: Any?) { app?.zoomFromKeyboard(1) }
    override func decreaseSize(_ sender: Any?) { app?.zoomFromKeyboard(-1) }

    @objc private func keyReturn() {
        guard let app, app.hasBoard else { return }
        app.returnKeyPressed()
    }

    @objc private func keyDelete() {
        guard let app, app.hasBoard else { return }
        app.deleteSelection()
    }

    @objc private func keyArrow(_ command: UIKeyCommand) {
        guard let app, app.hasBoard else { return }
        let step: CGFloat = command.modifierFlags.contains(.shift) ? 10 : 1
        switch command.input {
        case UIKeyCommand.inputLeftArrow: app.nudgeSelection(dx: -step, dy: 0)
        case UIKeyCommand.inputRightArrow: app.nudgeSelection(dx: step, dy: 0)
        case UIKeyCommand.inputUpArrow: app.nudgeSelection(dx: 0, dy: -step)
        case UIKeyCommand.inputDownArrow: app.nudgeSelection(dx: 0, dy: step)
        default: break
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            app?.pad.heldModifiers = key.modifierFlags
            if handle(key) { handled = true }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        app?.pad.heldModifiers = presses.compactMap(\.key).last.map { key in
            // The released key's own modifier no longer counts.
            var flags = key.modifierFlags
            switch key.keyCode {
            case .keyboardLeftShift, .keyboardRightShift: flags.remove(.shift)
            case .keyboardLeftGUI, .keyboardRightGUI: flags.remove(.command)
            case .keyboardLeftAlt, .keyboardRightAlt: flags.remove(.alternate)
            default: break
            }
            return flags
        } ?? []
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        app?.pad.heldModifiers = []
        super.pressesCancelled(presses, with: event)
    }

    /// Canvas keys (only while this view is first responder, i.e. no text input has the focus).
    private func handle(_ key: UIKey) -> Bool {
        guard let app, app.hasBoard else { return false }
        if let direction = Self.zoomDirection(for: key) {
            app.zoomFromKeyboard(direction)
            return true
        }
        let flags = key.modifierFlags.intersection([.command, .shift, .alternate, .control])
        let step: CGFloat = flags.contains(.shift) ? 10 : 1
        switch key.keyCode {
        case .keyboardDeleteOrBackspace, .keyboardDeleteForward:
            guard flags.isEmpty else { return false }
            app.deleteSelection()
        case .keyboardReturnOrEnter, .keypadEnter:
            guard flags.isEmpty else { return false }
            app.returnKeyPressed()
        case .keyboardEscape:
            if app.pad.touchMode != .normal { app.endTouchMode() } else { app.escapeKeyPressed() }
        case .keyboardLeftArrow:
            guard flags.subtracting(.shift).isEmpty else { return false }
            app.nudgeSelection(dx: -step, dy: 0)
        case .keyboardRightArrow:
            guard flags.subtracting(.shift).isEmpty else { return false }
            app.nudgeSelection(dx: step, dy: 0)
        case .keyboardUpArrow:
            guard flags.subtracting(.shift).isEmpty else { return false }
            app.nudgeSelection(dx: 0, dy: -step)
        case .keyboardDownArrow:
            guard flags.subtracting(.shift).isEmpty else { return false }
            app.nudgeSelection(dx: 0, dy: step)
        case .keyboardA:
            guard flags == .command else { return false }
            app.selectAll()
        default:
            return false
        }
        return true
    }

    // MARK: Paste (⌘V reaches the first responder as the standard `paste:` action)

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) { return app?.hasBoard ?? false }
        if action == #selector(increaseSize(_:)) || action == #selector(decreaseSize(_:)) { return app != nil }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        app?.pasteFromClipboard(splitLines: false)
    }

    // MARK: Undo
    //
    // The system's Undo / Redo (⌘Z / ⇧⌘Z, three-finger swipes, the Edit menu) act on the first
    // responder's `undoManager`: the canvas hands out one backed by the library's undo history.

    private lazy var libraryUndoManager = LibraryUndoManager(owner: self)

    override var undoManager: UndoManager? { libraryUndoManager }

    fileprivate var libraryUndo: (canUndo: Bool, canRedo: Bool, undoTitle: String?, redoTitle: String?) {
        guard let app else { return (false, false, nil, nil) }
        let stack = app.library.undoStack
        return (stack.canUndo, stack.canRedo, stack.undoTitle, stack.redoTitle)
    }

    fileprivate func performLibraryUndo(redo: Bool) {
        if redo { app?.redo() } else { app?.undo() }
    }
}

/// Reports the second finger on the canvas as soon as it lands. The pinch and the two-finger pan only begin
/// once the fingers have moved, and by then (or later) a card under either finger may have begun its drag.
/// Only fingers count: a palm resting next to the Pencil does not cancel what the Pencil drags.
final class CanvasTouchTracker: UIGestureRecognizer {
    var onSecondFinger: () -> Void = {}
    private var active: Set<UITouch> = []

    /// No touch is down on the canvas.
    var isIdle: Bool { active.isEmpty }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        active.formUnion(touches)
        if touches.contains(where: { $0.type == .direct }), active.filter({ $0.type == .direct }).count >= 2 { onSecondFinger() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { remove(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { remove(touches) }

    private func remove(_ touches: Set<UITouch>) {
        active.subtract(touches)
        if active.isEmpty { state = .failed }
    }

    override func reset() {
        super.reset()
        active = []
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}

/// `UndoManager` facade over the library's user undo history (`UserUndoStack`), so the system's
/// undo gestures and menu items undo canvas changes.
private final class LibraryUndoManager: UndoManager {
    private weak var owner: CanvasInputView?

    init(owner: CanvasInputView) {
        self.owner = owner
        super.init()
    }

    override var canUndo: Bool { owner?.libraryUndo.canUndo ?? false }
    override var canRedo: Bool { owner?.libraryUndo.canRedo ?? false }
    override var undoActionName: String { owner?.libraryUndo.undoTitle ?? "" }
    override var redoActionName: String { owner?.libraryUndo.redoTitle ?? "" }
    override var undoMenuItemTitle: String { undoActionName.isEmpty ? "Deshacer" : "Deshacer \(undoActionName)" }
    override var redoMenuItemTitle: String { redoActionName.isEmpty ? "Rehacer" : "Rehacer \(redoActionName)" }
    override func undo() { owner?.performLibraryUndo(redo: false) }
    override func redo() { owner?.performLibraryUndo(redo: true) }
}
