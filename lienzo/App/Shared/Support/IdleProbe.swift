import Foundation
import QuartzCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// UI-test diagnostic of app idleness, enabled only when the app runs with `LIENZO_IDLE_PROBE_LOG=<file>`
/// (the idle tests set it; `PadUITestCase` / `LienzoUITestCase` also pass it on, one file per test, from
/// the runner's `TEST_RUNNER_LIENZO_IDLE_PROBE_LOG=<dir>`). Users never get it.
///
/// XCUITest waits before every action until the app is idle: the main run loop asleep and its animations
/// finished. A repeating animation, a display-link driven `TimelineView(.animation)` or a busy main queue
/// makes it wait 60 s per action ("App animations complete notification not received"), and costs battery
/// for the person using the app. Once a second the probe appends one line to the file:
///
///     <unix time> wakeups=<n> animations=<n> glass=<n> tenths=<n,…,n>[ <layer>/<delegate> <key> d=<duration> r=<repeats> | …]
///
/// `wakeups`: main run loop wake-ups in the last second (the probe's own timer included); `tenths`: the
/// same wake-ups counted per tenth of that second (ten numbers, oldest first), so a burst can be placed
/// next to the events below. `animations`:
/// Core Animation animations attached to any layer of the app's windows (the on-screen keyboard included);
/// `glass`: how many of them are iOS 26 Liquid Glass position tracking (`match-*` keys with infinite
/// duration, attached by UIKit to glass toolbar items for as long as they are on screen; XCTest does not
/// wait for them). The others are listed (up to 12).
///
/// The app also notes the moments that start or end something on screen (`IdleProbe.mark`), one line each:
///
///     <unix time> event=<name>[ <detail>]
///
/// (`agentToast.shown`, `agentToast.dismissed`, `agentHighlight.started`, `agentHighlight.ended`), so a
/// busy second can be traced to what ran just before it. `IdleProbeSample` skips those lines;
/// `IdleProbeEvent` reads them.
@MainActor
final class IdleProbe {
    static let logPath: String? = {
        let path = ProcessInfo.processInfo.environment["LIENZO_IDLE_PROBE_LOG"] ?? ""
        return path.isEmpty ? nil : path
    }()

    private static var shared: IdleProbe?

    /// Starts the probe once per process when `LIENZO_IDLE_PROBE_LOG` is set (no-op otherwise).
    static func startIfEnabled() {
        guard shared == nil, let logPath else { return }
        shared = IdleProbe(path: logPath)
    }

    /// True for the system's Liquid Glass tracking animations (`match-bounds`, `match-position`, …).
    nonisolated static func isGlassTracking(key: String) -> Bool { key.hasPrefix("match-") }

    /// Appends `<time> event=<name>[ <detail>]` to the probe file (no-op when the probe is off).
    static func mark(_ name: String, _ detail: String = "") {
        guard let shared else { return }
        var line = String(format: "%.3f event=%@", Date().timeIntervalSince1970, name)
        if !detail.isEmpty { line += " " + detail }
        shared.handle?.write(Data((line + "\n").utf8))
    }

    private let handle: FileHandle?
    private var wakeups = 0
    /// Wake-ups per tenth of the current second (`tenths=`).
    private var tenths = [Int](repeating: 0, count: 10)
    private var secondStart = Date().timeIntervalSince1970
    private var observer: CFRunLoopObserver?
    private var timer: Timer?

    private init(path: String) {
        FileManager.default.createFile(atPath: path, contents: nil)
        handle = FileHandle(forWritingAtPath: path)
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.noteWakeup() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func noteWakeup() {
        wakeups += 1
        let tenth = Int((Date().timeIntervalSince1970 - secondStart) * 10)
        tenths[max(0, min(9, tenth))] += 1
    }

    private func tick() {
        let animations = Self.runningAnimations()
        let others = animations.filter { !Self.isGlassTracking(key: $0.key) }
        let now = Date().timeIntervalSince1970
        var line = String(format: "%.3f wakeups=%d animations=%d glass=%d tenths=%@", now, wakeups,
                          animations.count, animations.count - others.count,
                          tenths.map(String.init).joined(separator: ","))
        if !others.isEmpty {
            line += " " + others.prefix(12).map(\.description).joined(separator: " | ")
        }
        wakeups = 0
        tenths = [Int](repeating: 0, count: 10)
        secondStart = now
        handle?.write(Data((line + "\n").utf8))
    }

    private struct RunningAnimation {
        let key: String
        let description: String
    }

    private static func rootLayers() -> [CALayer] {
        #if os(macOS)
        return NSApp.windows.filter(\.isVisible).compactMap { $0.contentView?.superview?.layer ?? $0.contentView?.layer }
        #else
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { !$0.isHidden }
            .map(\.layer)
        #endif
    }

    private static func runningAnimations() -> [RunningAnimation] {
        var found: [RunningAnimation] = []
        var stack = rootLayers()
        while let layer = stack.popLast() {
            if let keys = layer.animationKeys(), !keys.isEmpty {
                let delegate = layer.delegate.map { String(describing: type(of: $0)) } ?? "-"
                for key in keys {
                    let animation = layer.animation(forKey: key)
                    let text = String(format: "%@/%@ %@ d=%.2f r=%.0f", String(describing: type(of: layer)), delegate, key,
                                      animation?.duration ?? 0, animation?.repeatCount ?? 0)
                    found.append(RunningAnimation(key: key, description: text))
                }
            }
            stack.append(contentsOf: layer.sublayers ?? [])
        }
        return found
    }
}
