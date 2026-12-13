import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: Style

/// How pages turn in page-by-page mode (Ajustes «Pasar página», like Books' Deslizar / Curvar / Desplazamiento; docs/SPEC.md
/// «Implementation decisions» D-turn). «Scroll» is the continuous strip (`reader.continuous`).
enum PageTurnStyle: String, CaseIterable {
    /// The page follows the finger, Pencil, mouse or two trackpad fingers and settles with a spring (default).
    case slide
    /// iPad: the page curls like paper (UIPageViewController's page curl), following the finger.
    case curl

    static let defaultsKey = "reader.turnStyle"

    /// The remembered style; the curl exists on iPad only.
    static var current: PageTurnStyle {
        let raw = AppDefaults.store.string(forKey: defaultsKey) ?? ""
        let s = PageTurnStyle(rawValue: raw) ?? .slide
        #if os(iOS)
        return s
        #else
        return .slide
        #endif
    }

    static func caption(continuous: Bool, style: String) -> String {
        if continuous { return "Las páginas en una tira vertical" }
        switch PageTurnStyle(rawValue: style) ?? .slide {
        case .slide: return "La página sigue al dedo y se desliza"
        // The curl is drawn between PDF pages; EPUB pages slide (they are laid out by a web view, page by page).
        case .curl: return "La página se curva como el papel (en PDF; los EPUB se deslizan)"
        }
    }
}

/// The three choices of «Pasar página» (Curvar on iPad only).
enum PageTurnChoice: Hashable {
    case slide, curl, scroll

    static var allCases: [PageTurnChoice] {
        #if os(iOS)
        return [.slide, .curl, .scroll]
        #else
        return [.slide, .scroll]
        #endif
    }

    init(continuous: Bool, style: String) {
        if continuous { self = .scroll; return }
        #if os(iOS)
        self = PageTurnStyle(rawValue: style) == .curl ? .curl : .slide
        #else
        self = .slide
        #endif
    }

    var title: String {
        switch self {
        case .slide: return "Deslizar"
        case .curl: return "Curvar"
        case .scroll: return "Scroll"
        }
    }

    var style: PageTurnStyle { self == .curl ? .curl : .slide }
}

// MARK: Physics

/// The interactive turn's physics (pure, unit-tested in ReaderModelTests): the decision at release, the rubber band at
/// the first and last page, and a damped spring that starts at the gesture's velocity.
enum PageTurnPhysics {
    /// A drag shorter than this (pt) that is not a fling settles back (docs/SPEC.md «Turning pages»: ≥ 40 pt).
    static let commitDistance: CGFloat = 40
    /// A fling faster than this (pt/s) turns in its direction whatever the distance; against the drag it cancels.
    static let flingVelocity: CGFloat = 300

    /// −1 = previous, 1 = next, 0 = settle back. `translation` and `velocity` are horizontal (negative = towards the
    /// left = the next page).
    static func decide(translation: CGFloat, velocity: CGFloat, canPrevious: Bool, canNext: Bool) -> Int {
        let side: Int
        if translation < 0 { side = 1 } else if translation > 0 { side = -1 } else { side = velocity < 0 ? 1 : velocity > 0 ? -1 : 0 }
        guard side != 0 else { return 0 }
        var dir = 0
        if abs(velocity) > flingVelocity {
            let flung = velocity < 0 ? 1 : -1
            dir = flung == side ? side : 0
        } else if abs(translation) >= commitDistance {
            dir = side
        }
        if dir == 1 && !canNext { return 0 }
        if dir == -1 && !canPrevious { return 0 }
        return dir
    }

    /// UIScrollView's rubber band: the farther past the end, the less the page follows (`dimension` = page width).
    static func rubberBand(_ x: CGFloat, dimension d: CGFloat) -> CGFloat {
        guard d > 0, x != 0 else { return 0 }
        let c: CGFloat = 0.55
        let r = (1 - 1 / (abs(x) * c / d + 1)) * d
        return x < 0 ? -r : r
    }

    /// The drag offset shown for a finger `translation` from `base`: free towards an existing neighbour, rubber-banded
    /// towards a missing one, and never more than one page.
    static func offset(base: CGFloat, translation: CGFloat, width: CGFloat, canPrevious: Bool, canNext: Bool) -> CGFloat {
        let x = base + translation
        if x < 0 { return canNext ? max(x, -width) : rubberBand(x, dimension: width) }
        if x > 0 { return canPrevious ? min(x, width) : rubberBand(x, dimension: width) }
        return 0
    }

    /// The settle spring: response 0.38 s, damping ratio 0.88 (Books-like: quick, a trace of overshoot only after a
    /// fast fling). Mass 1.
    struct Spring: Equatable {
        var stiffness: CGFloat
        var damping: CGFloat

        static let turn = Spring(response: 0.38, dampingRatio: 0.88)

        init(stiffness: CGFloat, damping: CGFloat) {
            self.stiffness = stiffness
            self.damping = damping
        }

        init(response: CGFloat, dampingRatio: CGFloat) {
            let w = 2 * CGFloat.pi / response
            stiffness = w * w
            damping = 2 * dampingRatio * w
        }

        /// Advances (position, velocity) towards `target` by `dt` seconds (semi-implicit Euler in ≤ 4 ms substeps).
        func step(x: CGFloat, v: CGFloat, target: CGFloat, dt: CGFloat) -> (x: CGFloat, v: CGFloat) {
            var x = x, v = v
            var left = max(0, min(dt, 0.1))
            while left > 0 {
                let h = min(left, 0.004)
                let a = -stiffness * (x - target) - damping * v
                v += a * h
                x += v * h
                left -= h
            }
            return (x, v)
        }

        /// At rest: within half a point and slower than 8 pt/s.
        static func settled(x: CGFloat, v: CGFloat, target: CGFloat) -> Bool { abs(x - target) < 0.5 && abs(v) < 8 }
    }
}

/// Recent samples of a 1-D gesture → velocity (pt/s) over the last 80 ms (trackpad scrolls, where the system gives
/// deltas but no velocity).
struct VelocityTracker {
    private var samples: [(t: TimeInterval, x: CGFloat)] = []

    mutating func reset() { samples = [] }

    mutating func add(_ x: CGFloat, at t: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        samples.append((t, x))
        samples.removeAll { t - $0.t > 0.12 }
    }

    func velocity(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CGFloat {
        let recent = samples.filter { now - $0.t <= 0.08 }
        guard let a = recent.first, let b = recent.last, b.t - a.t > 0.004 else { return 0 }
        return (b.x - a.x) / CGFloat(b.t - a.t)
    }
}

// MARK: Test log

/// Debug builds: the turner's drags and turns, one line each, appended to `LECTURAS_UI_TEST_TURN_LOG` (the UI tests
/// read it: a turn that slid in a neighbour mid-drag, N flings = N turns).
enum TurnLog {
    static func write(_ line: String) {
        #if DEBUG
        guard let path = ProcessInfo.processInfo.environment["LECTURAS_UI_TEST_TURN_LOG"], !path.isEmpty else { return }
        let data = Data((line + "\n").utf8)
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: data)
        }
        #endif
    }
}

// MARK: Driver

/// Calls `tick(dt)` once per display frame until it returns false.
@MainActor
final class FrameDriver: NSObject {
    private var link: CADisplayLink?
    /// Without a screen (logic tests on a headless Mac): a 120 Hz timer.
    private var timer: Timer?
    private var last: CFTimeInterval = 0
    private var tick: ((CGFloat) -> Bool)?

    var running: Bool { link != nil || timer != nil }

    func start(_ tick: @escaping (CGFloat) -> Bool) {
        self.tick = tick
        guard !running else { return }
        last = 0
        #if os(macOS)
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.tick?(1.0 / 120) != true { self.stop() }
                }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            return
        }
        let l = screen.displayLink(target: self, selector: #selector(frame(_:)))
        #else
        let l = CADisplayLink(target: self, selector: #selector(frame(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        #endif
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() {
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
        tick = nil
    }

    @objc private func frame(_ l: CADisplayLink) {
        let t = l.timestamp
        let dt = last == 0 ? CGFloat(1.0 / 120) : CGFloat(t - last)
        last = t
        if tick?(dt) != true { stop() }
    }
}

// MARK: Turner

/// The interactive page turn of page-by-page mode (PDF and EPUB, iPad and Mac; docs/APP_NOTES.md «Turning pages»).
///
/// `offset` is how far the current page is moved (negative = towards the next page). A drag moves it with the finger
/// (rubber band at the first and last page); the release settles it with a spring that starts at the gesture's
/// velocity, either on the neighbour (then `perform` turns the model and the offset returns to 0 in the same frame, so
/// the neighbour, now current, stays where it is) or back on the page. Edge taps and keys animate the same way.
/// Turning again while a turn settles finishes the first one at once.
@MainActor
final class PageTurner: ObservableObject {
    @Published private(set) var offset: CGFloat = 0
    /// The distance between the current page and its neighbours (the page area's width plus the gap).
    var width: CGFloat = 800
    var canPrevious: () -> Bool = { false }
    var canNext: () -> Bool = { false }
    /// Turns the model one page (or spread) without animation.
    var perform: (Int) -> Void = { _ in }
    /// Whether the neighbour in a direction can slide in (EPUB: the next screen page of the same chapter is in the
    /// web view; the next chapter is not). Without it a drag rubber-bands and a turn happens in place.
    var hasNeighbour: (Int) -> Bool = { _ in true }
    /// The offset moved (EPUB: the web view scrolls with it).
    var onOffset: ((CGFloat) -> Void)?
    /// No movement (Reduce Motion): drags and taps turn at once.
    var reduceMotion = false

    private let driver = FrameDriver()
    private var velocity: CGFloat = 0
    private var target: CGFloat = 0
    private var pending = 0
    private var dragBase: CGFloat?
    private var scrollTranslation: CGFloat = 0
    private var scrollVelocity = VelocityTracker()

    var isDragging: Bool { dragBase != nil }

    /// The model turns (every turn goes through here; UI tests count them in `LECTURAS_UI_TEST_TURN_LOG`).
    private func turn(_ dir: Int) {
        TurnLog.write("turn \(dir)")
        perform(dir)
    }

    /// The drag's direction was logged (once per drag).
    private var loggedDrag = false
    var isSettling: Bool { driver.running }

    private func set(_ x: CGFloat) {
        guard x != offset else { return }
        offset = x
        onOffset?(x)
    }

    /// Ends a settling turn at once (its page turn happens now).
    func finishPending() {
        guard driver.running || pending != 0 else { return }
        driver.stop()
        let dir = pending
        pending = 0
        if dir != 0 {
            turn(dir)
            // The neighbour became the current page: keep it where it was on screen.
            set(offset + CGFloat(dir) * width)
            if abs(offset) < 1 { set(0) }
        }
        velocity = 0
    }

    // MARK: Drags (finger, Pencil, mouse)

    /// `translation`: horizontal, from where the drag started, in a frame that does not move with the page.
    func dragChanged(translation: CGFloat) {
        if dragBase == nil {
            finishPending()
            // A drag that catches a page settling back continues from where it is.
            driver.stop()
            dragBase = offset
        }
        if !loggedDrag, abs(translation) > 12 {
            loggedDrag = true
            let d = translation < 0 ? 1 : -1
            TurnLog.write("drag \(d) neighbour=\(hasNeighbour(d) ? 1 : 0)")
        }
        guard !reduceMotion else { return }
        set(PageTurnPhysics.offset(base: dragBase ?? 0, translation: translation, width: width,
                                   canPrevious: canPrevious() && hasNeighbour(-1), canNext: canNext() && hasNeighbour(1)))
    }

    func dragEnded(translation: CGFloat, velocity v: CGFloat) {
        dragBase = nil
        loggedDrag = false
        // This gesture's own direction decides (a drag that caught a settling turn starts off-centre).
        let dir = PageTurnPhysics.decide(translation: translation, velocity: v, canPrevious: canPrevious(), canNext: canNext())
        if reduceMotion {
            set(0)
            if dir != 0 { turn(dir) }
            return
        }
        settle(dir, velocity: v)
    }

    /// A gesture was taken over by something else (pinch, palm): back to the page.
    func dragCancelled() {
        guard dragBase != nil else { return }
        dragBase = nil
        loggedDrag = false
        settle(0, velocity: 0)
    }

    // MARK: Trackpad (two-finger horizontal scroll, Mac)

    func scrollChanged(_ dx: CGFloat) {
        if dragBase == nil { scrollTranslation = 0; scrollVelocity.reset() }
        scrollTranslation += dx
        scrollVelocity.add(scrollTranslation)
        dragChanged(translation: scrollTranslation)
    }

    func scrollEnded() {
        guard dragBase != nil else { return }
        dragEnded(translation: scrollTranslation, velocity: scrollVelocity.velocity())
        scrollTranslation = 0
        scrollVelocity.reset()
    }

    // MARK: Taps and keys

    /// An edge tap, an arrow key, Space: the same slide as a released drag. Returns false when there is no page there.
    @discardableResult
    func animateTurn(_ dir: Int) -> Bool {
        finishPending()
        guard dir == 1 ? canNext() : canPrevious() else { return false }
        if reduceMotion || !hasNeighbour(dir) { turn(dir); return true }
        settle(dir, velocity: CGFloat(-dir) * 900)
        return true
    }

    private func settle(_ dir: Int, velocity v: CGFloat) {
        var dir = dir
        if dir != 0 && !hasNeighbour(dir) {
            // The neighbour is not on screen (the next EPUB chapter): turn now, the page springs back into place.
            turn(dir)
            dir = 0
        }
        pending = dir
        target = CGFloat(-dir) * width
        velocity = v
        let spring = PageTurnPhysics.Spring.turn
        FrameMeter.shared.motion()
        driver.start { [weak self] dt in
            guard let self else { return false }
            var s = spring.step(x: self.offset, v: self.velocity, target: self.target, dt: dt)
            // A turn never shows past the neighbour (no bounce off the page edge).
            if self.pending != 0, (self.target < 0 ? s.x < self.target : s.x > self.target) { s = (self.target, 0) }
            self.velocity = s.v
            if PageTurnPhysics.Spring.settled(x: s.x, v: s.v, target: self.target) {
                let dir = self.pending
                self.pending = 0
                if dir != 0 {
                    self.turn(dir)
                }
                self.set(0)
                self.velocity = 0
                return false
            }
            self.set(s.x)
            return true
        }
    }
}

/// While a turn settles, the incoming page is a neighbour that takes no input, and the page that does is sliding
/// away: a quick second fling or tap would land on nothing and be lost (review round 3: 6 flings 0.5 s apart turned 4
/// pages). This layer covers the page area only while a turn settles (and for the gesture it catches): a drag finishes
/// the settling turn at once and continues from the new page, a tap at an edge turns again, a tap elsewhere just lands
/// the turn.
struct TurnCatcher: ViewModifier {
    @ObservedObject var turner: PageTurner
    let width: CGFloat
    @State private var catching = false

    func body(content: Content) -> some View {
        content.overlay {
            if catching || (turner.offset != 0 && !turner.isDragging) {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            catching = true
                            if turner.isDragging || abs(v.translation.width) > 6 { turner.dragChanged(translation: v.translation.width) }
                        }
                        .onEnded { v in
                            catching = false
                            if turner.isDragging {
                                turner.dragEnded(translation: v.translation.width, velocity: v.velocity.width)
                            } else {
                                let fx = v.location.x / max(width, 1)
                                if fx < 0.18 { turner.animateTurn(-1) } else if fx > 0.82 { turner.animateTurn(1) } else { turner.finishPending() }
                            }
                        })
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct PageTurnerKey: EnvironmentKey {
    static let defaultValue: PageTurner? = nil
}

extension EnvironmentValues {
    /// The page area's turner (page-by-page mode); the page views feed it their navigating drags.
    var pageTurner: PageTurner? {
        get { self[PageTurnerKey.self] }
        set { self[PageTurnerKey.self] = newValue }
    }
}
