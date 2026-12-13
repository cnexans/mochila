import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Frame intervals while something moves (Focus carousel), for `make perf-ui` (docs/APP_NOTES.md «Performance»). A
/// display link runs for one second after the last `motion()` and records the intervals between its callbacks: a
/// callback is late when the main thread could not keep up. Inactive unless `LECTURAS_PERF_LOG` is set.
@MainActor
final class FrameMeter: NSObject {
    static let shared = FrameMeter()
    private var lastMotion = Date.distantPast
    private var lastTick: CFTimeInterval = 0
    #if os(macOS)
    private var link: CADisplayLink?
    #else
    private var link: CADisplayLink?
    #endif

    func motion() {
        guard PerfLog.isEnabled else { return }
        lastMotion = Date()
        guard link == nil else { return }
        lastTick = 0
        #if os(macOS)
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let l = screen.displayLink(target: self, selector: #selector(tick(_:)))
        #else
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        #endif
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        let t = l.timestamp
        if lastTick > 0 { PerfLog.record(.focusFrames, (t - lastTick) * 1000) }
        lastTick = t
        if Date().timeIntervalSince(lastMotion) > 1.0 {
            l.invalidate()
            link = nil
            PerfLog.flush()
        }
    }
}

extension View {
    /// Two-finger horizontal trackpad scrolling over this view (macOS): `dx` per event, `ended` when the fingers lift
    /// (momentum is ignored). No-op on iPad (the drag gesture covers fingers and the pencil).
    func horizontalScroll(_ handler: @escaping (CGFloat, Bool) -> Void) -> some View {
        #if os(macOS)
        return self.background(HorizontalScrollCatcher(handler: handler))
        #else
        return self
        #endif
    }
}

#if os(macOS)
/// Installs a local scroll-wheel monitor while the view is in a window: horizontal trackpad gestures whose position is
/// inside the view go to `handler` and are consumed.
struct HorizontalScrollCatcher: NSViewRepresentable {
    var handler: (CGFloat, Bool) -> Void

    final class CatcherView: NSView {
        var handler: ((CGFloat, Bool) -> Void)?
        private var monitor: Any?
        private var active = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, let w = self.window, e.window === w else { return e }
                let p = self.convert(e.locationInWindow, from: nil)
                guard self.bounds.contains(p) || self.active else { return e }
                if e.momentumPhase != [] { return nil }
                if e.phase == .began { self.active = abs(e.scrollingDeltaX) >= abs(e.scrollingDeltaY) }
                if e.phase == [] && e.momentumPhase == [] {
                    // A mouse wheel: one notch = one item.
                    let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : 0
                    guard d != 0 else { return e }
                    self.handler?(d * 4, false); self.handler?(0, true)
                    return nil
                }
                guard self.active else { return e }
                if e.phase == .ended || e.phase == .cancelled {
                    self.active = false
                    self.handler?(0, true)
                    return nil
                }
                self.handler?(e.scrollingDeltaX * (e.hasPreciseScrollingDeltas ? 1 : 8), false)
                return nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
    }

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.handler = handler
        return v
    }

    func updateNSView(_ v: CatcherView, context: Context) { v.handler = handler }
}
#endif
