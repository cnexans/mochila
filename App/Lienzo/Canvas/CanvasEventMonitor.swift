import AppKit
import SwiftUI
import WebKit

/// Invisible AppKit view placed behind the canvas. It never takes clicks (`hitTest` returns nil);
/// it gives the canvas an NSView coordinate system, becomes first responder when the user clicks
/// the canvas (so the sidebar outline lets go of the keyboard), and installs a local `NSEvent`
/// monitor for what SwiftUI gestures cannot do well on macOS:
///
/// - two-finger scroll / mouse wheel → pan; ⌘ + wheel → zoom around the cursor
/// - pinch (magnify) → zoom around the cursor
/// - space + drag and middle-button drag → pan
/// - canvas keys while no text input has focus: ⌫/⌦ delete, ↩ edit, ⎋ commit/deselect, arrows nudge,
///   ⌘A select all, ⌘= zoom in around the pointer (⌘+ / ⌘− / ⌘0 are menu shortcuts, also anchored
///   at the pointer through `AppModel.canvasPointerLocation`)
/// - ⌘V / ⌥⌘V (no text input focused) → paste cards at the pointer (one note per line with ⌥)
/// - ⎋ / ⌘↩ while the inline editors are open → commit (⎋ first closes the `[[` suggestions)
struct CanvasEventMonitor: NSViewRepresentable {
    let app: AppModel

    func makeNSView(context: Context) -> CanvasEventView {
        let view = CanvasEventView()
        view.app = app
        app.canvasKeyView = view
        return view
    }

    func updateNSView(_ view: CanvasEventView, context: Context) {
        view.app = app
        if app.canvasKeyView !== view { app.canvasKeyView = view }
    }

    static func dismantleNSView(_ view: CanvasEventView, coordinator: ()) {
        view.removeMonitor()
    }
}

/// Carries an `NSEvent` through `MainActor.assumeIsolated` (always used on the main thread).
private struct EventBox: @unchecked Sendable {
    let event: NSEvent?
}

final class CanvasEventView: NSView {
    weak var app: AppModel?
    private var monitor: Any?
    private var spaceDown = false
    private var panning = false
    private var cursorPushes = 0
    private var windowObservers: [NSObjectProtocol] = []

    override var isFlipped: Bool { true }
    /// Canvas clicks make this view first responder (keys are handled by the monitor).
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Keys the monitor did not handle: swallow them quietly instead of beeping up the chain.
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            super.keyDown(with: event)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        if window == nil {
            removeMonitor()
        } else {
            installMonitor()
            installWindowObservers()
        }
    }

    /// Space held while the window loses focus (⌘-Tab) never sends its keyUp here: forget it.
    private func installWindowObservers() {
        let center = NotificationCenter.default
        let reset: (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.resetSpacePan() }
        }
        windowObservers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main, using: reset))
        windowObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: reset))
    }

    private func removeWindowObservers() {
        for o in windowObservers { NotificationCenter.default.removeObserver(o) }
        windowObservers.removeAll()
    }

    @MainActor
    private func resetSpacePan() {
        spaceDown = false
        if panning {
            panning = false
            app?.canvas.isPanning = false
        }
        resetCursor()
    }

    /// True when the space bar is physically down right now.
    private static var spaceIsPressed: Bool {
        CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(Key.space))
    }

    /// True when the first responder is (inside) a web view, e.g. the inline YouTube player: its
    /// keys (space = play/pause, arrows = seek) belong to it.
    private static func isWebContent(_ responder: NSResponder?) -> Bool {
        var view = responder as? NSView
        while let v = view {
            if v is WKWebView { return true }
            view = v.superview
        }
        return false
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.scrollWheel, .magnify, .keyDown, .keyUp, .leftMouseDown, .leftMouseDragged,
                                           .leftMouseUp, .otherMouseDown, .otherMouseDragged, .otherMouseUp]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            // Local monitors run on the main thread; NSEvent is not Sendable, so box it across the
            // isolation assertion.
            let box = EventBox(event: event)
            return MainActor.assumeIsolated { EventBox(event: self?.handle(box.event!) ?? box.event) }.event
        }
    }

    func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        resetCursor()
        spaceDown = false
        panning = false
    }

    // MARK: Event routing

    @MainActor
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let app, let window, event.window === window, window.attachedSheet == nil else { return event }
        switch event.type {
        case .scrollWheel: return handleScroll(event, app: app)
        case .magnify: return handleMagnify(event, app: app)
        case .keyDown: return handleKeyDown(event, app: app)
        case .keyUp: return handleKeyUp(event, app: app)
        case .leftMouseDown, .otherMouseDown: return handleMouseDown(event, app: app)
        case .leftMouseDragged, .otherMouseDragged: return handleMouseDragged(event, app: app)
        case .leftMouseUp, .otherMouseUp: return handleMouseUp(event, app: app)
        default: return event
        }
    }

    private func localPoint(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    /// Pointer in canvas coordinates when it is over the canvas (paste target, keyboard zoom anchor).
    func pointerLocation() -> CGPoint? {
        guard let window, !isHiddenOrHasHiddenAncestor else { return nil }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(point) ? point : nil
    }

    private func isInside(_ event: NSEvent) -> Bool {
        bounds.contains(localPoint(event))
    }

    /// True when the view under the pointer is a scroll view that can actually scroll (a long
    /// note editor): let it scroll instead of panning.
    private func pointerIsOverScrollableContent(_ event: NSEvent) -> Bool {
        guard let hit = window?.contentView?.hitTest(event.locationInWindow), let scrollView = hit.enclosingScrollView,
              let document = scrollView.documentView else { return false }
        return document.frame.height > scrollView.contentView.bounds.height + 1
    }

    // MARK: Scroll / pinch

    @MainActor
    private func handleScroll(_ event: NSEvent, app: AppModel) -> NSEvent? {
        guard isInside(event), !pointerIsOverScrollableContent(event) else { return event }
        let point = localPoint(event)
        if event.modifierFlags.contains(.command) {
            let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.01 : 0.08
            app.zoom(by: exp(event.scrollingDeltaY * sensitivity), around: point)
        } else {
            let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            var dx = event.scrollingDeltaX * factor
            var dy = event.scrollingDeltaY * factor
            // Shift + mouse wheel scrolls horizontally.
            if !event.hasPreciseScrollingDeltas, event.modifierFlags.contains(.shift), dx == 0 { swap(&dx, &dy) }
            app.pan(by: CGSize(width: dx, height: dy))
        }
        return nil
    }

    @MainActor
    private func handleMagnify(_ event: NSEvent, app: AppModel) -> NSEvent? {
        guard isInside(event) else { return event }
        app.zoom(by: 1 + event.magnification, around: localPoint(event))
        return nil
    }

    // MARK: Keyboard

    private enum Key {
        static let space: UInt16 = 49
        static let delete: UInt16 = 51
        static let forwardDelete: UInt16 = 117
        static let returnKey: UInt16 = 36
        static let enter: UInt16 = 76
        static let escape: UInt16 = 53
        static let left: UInt16 = 123
        static let right: UInt16 = 124
        static let down: UInt16 = 125
        static let up: UInt16 = 126
    }

    @MainActor
    private func handleKeyDown(_ event: NSEvent, app: AppModel) -> NSEvent? {
        guard let window, window.isKeyWindow else { return event }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let textFocused = window.firstResponder is NSText

        // `[[` suggestions: ⎋ closes them and keeps editing.
        if app.canvas.wikiAutocomplete != nil, event.keyCode == Key.escape {
            app.dismissWikiAutocomplete()
            return nil
        }
        // Inline editors: ⎋ and ⌘↩ commit (before the text view sees them).
        if app.canvas.editing != nil || app.canvas.labelEditing != nil {
            if event.keyCode == Key.escape || ((event.keyCode == Key.returnKey || event.keyCode == Key.enter) && modifiers.contains(.command)) {
                app.escapeKeyPressed()
                return nil
            }
        }
        if textFocused { return event }
        // The inline YouTube player handles its own keys.
        if Self.isWebContent(window.firstResponder) { return event }
        // The palette owns the keyboard while it is open.
        if app.palette != nil { return event }
        // Lists (sidebar) keep their own keyboard handling.
        if window.firstResponder is NSTableView { return event }

        if modifiers.contains(.command) {
            switch event.charactersIgnoringModifiers {
            case "=":
                app.zoomIn(around: pointerLocation())
                return nil
            case "a" where !modifiers.contains(.shift):
                app.selectAll()
                return nil
            case "v" where !modifiers.contains(.shift) && !modifiers.contains(.control):
                guard app.hasBoard else { return event }
                app.pasteFromClipboard(splitLines: modifiers.contains(.option), at: pointerLocation())
                return nil
            default:
                return event
            }
        }
        let plain = modifiers.subtracting([.shift, .numericPad, .function]).isEmpty
        guard plain else { return event }
        switch event.keyCode {
        case Key.space:
            if !spaceDown {
                spaceDown = true
                pushCursor(.openHand)
            }
            return nil
        case Key.delete, Key.forwardDelete:
            app.deleteSelection()
            return nil
        case Key.returnKey, Key.enter:
            app.returnKeyPressed()
            return nil
        case Key.escape:
            app.escapeKeyPressed()
            return nil
        case Key.left, Key.right, Key.up, Key.down:
            guard !app.canvas.selection.isEmpty else { return event }
            let step: CGFloat = modifiers.contains(.shift) ? 10 : 1
            switch event.keyCode {
            case Key.left: app.nudgeSelection(dx: -step, dy: 0)
            case Key.right: app.nudgeSelection(dx: step, dy: 0)
            case Key.up: app.nudgeSelection(dx: 0, dy: -step)
            default: app.nudgeSelection(dx: 0, dy: step)
            }
            return nil
        default:
            return event
        }
    }

    @MainActor
    private func handleKeyUp(_ event: NSEvent, app: AppModel) -> NSEvent? {
        guard event.keyCode == Key.space, spaceDown else { return event }
        spaceDown = false
        if !panning { resetCursor() }
        return nil
    }

    // MARK: Pan with space+drag / middle button

    @MainActor
    private func handleMouseDown(_ event: NSEvent, app: AppModel) -> NSEvent? {
        let middle = event.type == .otherMouseDown
        // A space keyUp may have been missed (focus changes): trust the hardware state.
        if spaceDown, !Self.spaceIsPressed { resetSpacePan() }
        guard (spaceDown || middle), isInside(event) else { return event }
        panning = true
        app.canvas.isPanning = true
        pushCursor(.closedHand)
        return nil
    }

    @MainActor
    private func handleMouseDragged(_ event: NSEvent, app: AppModel) -> NSEvent? {
        guard panning else { return event }
        app.pan(by: CGSize(width: event.deltaX, height: event.deltaY))
        return nil
    }

    @MainActor
    private func handleMouseUp(_ event: NSEvent, app: AppModel) -> NSEvent? {
        guard panning else { return event }
        panning = false
        app.canvas.isPanning = false
        resetCursor()
        if spaceDown { pushCursor(.openHand) }
        return nil
    }

    // MARK: Cursor

    private func pushCursor(_ cursor: NSCursor) {
        cursor.push()
        cursorPushes += 1
    }

    private func resetCursor() {
        while cursorPushes > 0 {
            NSCursor.pop()
            cursorPushes -= 1
        }
    }
}
