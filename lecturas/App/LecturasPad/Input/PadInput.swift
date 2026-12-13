import CoreGraphics
import Foundation
@_spi(Lecturas) import LibretaCore
import UIKit

// The iPad's touch model (docs/SPEC.md «Tools», D28, D29, D30; docs/APP_NOTES.md «iPad»), as plain data so the
// logic tests replay recorded Pencil + palm sequences without UIKit touches. The sample and stroke types follow
// Libreta's iPad input (App/LibretaPad/Input/PencilInput.swift) so ink drawn in Lecturas matches Libreta's.

/// The kind of touch a sample comes from (`UITouch.TouchType` as data).
enum TouchKind: String, Codable, Equatable {
    case pencil, finger, pointer

    init(_ type: UITouch.TouchType) {
        switch type {
        case .pencil: self = .pencil
        case .indirectPointer, .indirect: self = .pointer
        default: self = .finger
        }
    }
}

/// One raw input sample (a coalesced or predicted touch) in the surface's coordinates (points, y down).
struct PencilSample: Codable, Equatable {
    var x: Double
    var y: Double
    var timestamp: Double
    var kind: TouchKind
    var force: Double = 0
    var maximumPossibleForce: Double = 0
    /// Radians: π/2 upright, 0 flat.
    var altitude: Double = .pi / 2
    /// Radians, 0 toward +x, clockwise on screen.
    var azimuth: Double = 0
    var predicted: Bool = false

    init(x: Double, y: Double, timestamp: Double, kind: TouchKind, force: Double = 0, maximumPossibleForce: Double = 0,
         altitude: Double = .pi / 2, azimuth: Double = 0, predicted: Bool = false) {
        self.x = x; self.y = y; self.timestamp = timestamp; self.kind = kind; self.force = force
        self.maximumPossibleForce = maximumPossibleForce; self.altitude = altitude; self.azimuth = azimuth
        self.predicted = predicted
    }

    @MainActor
    init(touch: UITouch, in view: UIView, predicted: Bool = false) {
        let p = touch.preciseLocation(in: view)
        x = Double(p.x)
        y = Double(p.y)
        timestamp = touch.timestamp
        kind = TouchKind(touch.type)
        self.predicted = predicted
        if touch.type == .pencil {
            force = Double(touch.force)
            maximumPossibleForce = Double(touch.maximumPossibleForce)
            altitude = Double(touch.altitudeAngle)
            azimuth = Double(touch.azimuthAngle(in: view))
        }
    }

    var point: CGPoint { CGPoint(x: x, y: y) }
}

/// Touch values → the core's `StrokePoint` in page space (`scale` = surface points per page point): pressure =
/// force ÷ maximum (nil for fingers and pointers), tilt = 90° − altitude, azimuth in degrees, time in ms since the
/// stroke's first sample. Same mapping as Libreta's iPad app.
enum PencilMapping {
    static func strokePoint(_ s: PencilSample, start: Double, scale: Double) -> StrokePoint {
        let k = scale > 0 ? scale : 1
        let x = (s.x / k * 100).rounded() / 100, y = (s.y / k * 100).rounded() / 100
        let time = max(0, (s.timestamp - start) * 1000)
        guard s.kind == .pencil else { return StrokePoint(x: x, y: y, time: time) }
        let pressure = s.maximumPossibleForce > 0 ? min(max(s.force / s.maximumPossibleForce, 0), 1) : nil
        let tilt = min(max(90 - s.altitude * 180 / .pi, 0), 90)
        return StrokePoint(x: x, y: y, pressure: pressure, tilt: tilt, azimuth: degrees(s.azimuth), time: time)
    }

    static func degrees(_ radians: Double) -> Double {
        guard radians.isFinite else { return 0 }
        var d = (radians * 180 / .pi).truncatingRemainder(dividingBy: 360)
        if d < 0 { d += 360 }
        return d >= 360 ? 0 : d
    }
}

/// The wet stroke: coalesced samples go through LibretaCore's `InkStabilizer` (what is stored), predicted samples
/// only extend what is shown until the next real sample.
struct WetStroke {
    let tool: InkTool
    let start: Double
    let scale: Double
    private var stabilizer: InkStabilizer
    private var predicted: [StrokePoint] = []

    init(tool: InkTool, start: Double, scale: Double) {
        self.tool = tool
        self.start = start
        self.scale = scale
        stabilizer = InkStabilizer(tool: tool)
    }

    mutating func add(_ samples: [PencilSample], predicted next: [PencilSample] = []) {
        for s in samples where !s.predicted { stabilizer.add(PencilMapping.strokePoint(s, start: start, scale: scale)) }
        predicted = next.map { PencilMapping.strokePoint($0, start: start, scale: scale) }
    }

    /// Stabilized points plus the predicted continuation (page space).
    var displayPoints: [StrokePoint] {
        guard !predicted.isEmpty else { return stabilizer.points }
        var copy = stabilizer
        for p in predicted { copy.add(p) }
        return copy.points
    }

    /// The points to store.
    mutating func finish() -> [StrokePoint] {
        predicted = []
        return stabilizer.finish()
    }
}

/// Palm rejection (D28): finger contacts are ignored while the Pencil touches and for 300 ms after it lifts; a
/// contact with `majorRadius` ≥ 40 pt is a palm. A Pencil stroke is never cancelled by a finger or a palm.
struct PalmGuard: Equatable {
    static let grace: TimeInterval = 0.3
    /// A fingertip pressed flat reaches about 33 pt (the simulator's synthesized touches report 32.7 pt).
    static let palmRadius = 40.0

    private(set) var pencilDown = false
    private(set) var lastPencilUp: TimeInterval = -.infinity

    mutating func pencilBegan() { pencilDown = true }

    mutating func pencilEnded(at time: TimeInterval) {
        pencilDown = false
        lastPencilUp = time
    }

    func pencilBusy(at time: TimeInterval) -> Bool { pencilDown || time - lastPencilUp < Self.grace }

    func acceptsFinger(at time: TimeInterval, majorRadius: Double) -> Bool {
        !pencilBusy(at: time) && majorRadius < Self.palmRadius
    }
}

/// What a gesture does on a surface: the active tool, or navigation (Mano: turn, scroll, zoom, open).
enum SurfaceRole: Equatable { case tool, navigate }

/// Who does what (docs/SPEC.md «Tools»): the Pencil and pointers do what the active tool says (Mano navigates);
/// one finger navigates unless «Anotar con el dedo» is on (D29: then one finger uses the tool, two navigate).
struct SurfacePolicy: Equatable {
    /// The active tool is Mano (or the calco's Mano).
    var handTool: Bool
    /// D29 «Anotar con el dedo».
    var fingerAnnotates: Bool = false
    /// Surfaces where a finger always uses the tool (the sticky note's ink canvas).
    var fingerAlwaysTool: Bool = false

    func role(for kind: TouchKind) -> SurfaceRole {
        if handTool { return .navigate }
        switch kind {
        case .pencil, .pointer: return .tool
        case .finger: return fingerAnnotates || fingerAlwaysTool ? .tool : .navigate
        }
    }

    /// One-finger scrolling of an enclosing scroll view is off while one finger uses the tool.
    var scrollTouchesRequired: Int { !handTool && (fingerAnnotates || fingerAlwaysTool) ? 2 : 1 }
}

/// One contact as the router sees it.
struct Contact: Equatable {
    var id: Int
    var kind: TouchKind
    var location: CGPoint
    var time: TimeInterval
    var majorRadius: Double = 20
    /// Coalesced samples of this event (the last one is `location`) and the predicted ones.
    var samples: [PencilSample] = []
    var predicted: [PencilSample] = []
}

/// A tracked one-contact gesture.
struct SurfaceDrag: Equatable {
    var kind: TouchKind
    var role: SurfaceRole
    var start: CGPoint
    var location: CGPoint
    var startTime: TimeInterval
    var time: TimeInterval
    /// Every coalesced sample so far, and the latest predicted ones.
    var samples: [PencilSample] = []
    var predicted: [PencilSample] = []
    /// Farthest distance from `start`.
    var travel: CGFloat = 0
    /// Points per second, from the samples of the last 0.1 s.
    var velocity: CGVector = .zero
    /// 1 = a tap, 2 = the second tap of a double tap (navigate role), 0 = a drag.
    var tapCount = 0

    var translation: CGSize { CGSize(width: location.x - start.x, height: location.y - start.y) }
    /// Where a fling would end (0.25 s of the current velocity), like SwiftUI's `predictedEndTranslation`.
    var predictedEndTranslation: CGSize {
        CGSize(width: translation.width + velocity.dx * 0.25, height: translation.height + velocity.dy * 0.25)
    }
    var isTap: Bool { tapCount > 0 }
}

enum SurfaceEvent: Equatable {
    case began(SurfaceDrag)
    case changed(SurfaceDrag)
    case ended(SurfaceDrag)
    case cancelled
    /// Two-finger tap (2) = deshacer, three-finger tap (3) = rehacer (D30).
    case multiTap(Int)
}

/// The surface's decisions, without UIKit: which contact is followed, its role, taps and double taps, multi-finger
/// taps, palm rejection. `TouchSurfaceView` feeds it the touches; the logic tests feed it recorded sequences.
struct TouchRouter {
    static let tapTravel: CGFloat = 8
    static let tapDuration: TimeInterval = 0.5
    static let doubleTapInterval: TimeInterval = 0.3
    static let multiTapDuration: TimeInterval = 0.3
    static let multiTapTravel: CGFloat = 10

    var policy: SurfacePolicy
    private(set) var palm = PalmGuard()
    private(set) var tracked: (id: Int, drag: SurfaceDrag)?
    /// Contacts that never count (palms, fingers during or just after the Pencil).
    private(set) var ignored: Set<Int> = []
    private var fingers: [Int: (start: CGPoint, time: TimeInterval)] = [:]
    private var multi: (count: Int, start: TimeInterval, valid: Bool)?
    private var lastTap: (time: TimeInterval, point: CGPoint)?

    init(policy: SurfacePolicy) { self.policy = policy }

    var isTracking: Bool { tracked != nil }

    /// Whether a finger contact may drive a pinch or the scroll view now.
    func acceptsFinger(at time: TimeInterval, majorRadius: Double) -> Bool { palm.acceptsFinger(at: time, majorRadius: majorRadius) }

    mutating func began(_ c: Contact) -> [SurfaceEvent] {
        var out: [SurfaceEvent] = []
        switch c.kind {
        case .pencil, .pointer:
            if c.kind == .pencil { palm.pencilBegan() }
            if let t = tracked, t.drag.kind == .finger {
                tracked = nil
                out.append(.cancelled)
            }
            guard tracked == nil else { return out }
            multi = nil
            out.append(start(c))
        case .finger:
            guard palm.acceptsFinger(at: c.time, majorRadius: c.majorRadius) else {
                ignored.insert(c.id)
                return out
            }
            fingers[c.id] = (c.location, c.time)
            if fingers.count == 1 {
                multi = (1, c.time, true)
            } else if var m = multi {
                m.count = max(m.count, fingers.count)
                if c.time - m.start > Self.multiTapDuration { m.valid = false }
                multi = m
            }
            if let t = tracked {
                if t.drag.kind == .finger {
                    // A second finger: a two-finger gesture (pinch, pan, undo tap); the one-finger gesture ends.
                    tracked = nil
                    out.append(.cancelled)
                }
                return out
            }
            if fingers.count == 1 { out.append(start(c)) }
        }
        return out
    }

    private mutating func start(_ c: Contact) -> SurfaceEvent {
        var d = SurfaceDrag(kind: c.kind, role: policy.role(for: c.kind), start: c.location, location: c.location,
                            startTime: c.time, time: c.time)
        d.samples = c.samples.isEmpty ? [sample(c)] : c.samples
        d.predicted = c.predicted
        tracked = (c.id, d)
        return .began(d)
    }

    private func sample(_ c: Contact) -> PencilSample {
        PencilSample(x: Double(c.location.x), y: Double(c.location.y), timestamp: c.time, kind: c.kind)
    }

    mutating func moved(_ c: Contact) -> [SurfaceEvent] {
        if let f = fingers[c.id], var m = multi, hypot(c.location.x - f.start.x, c.location.y - f.start.y) > Self.multiTapTravel {
            m.valid = false
            multi = m
        }
        guard var t = tracked, t.id == c.id else { return [] }
        update(&t.drag, c)
        tracked = t
        return [.changed(t.drag)]
    }

    private func update(_ d: inout SurfaceDrag, _ c: Contact) {
        d.location = c.location
        d.time = c.time
        d.samples += c.samples.isEmpty ? [sample(c)] : c.samples
        d.predicted = c.predicted
        d.travel = max(d.travel, hypot(c.location.x - d.start.x, c.location.y - d.start.y))
        let recent = d.samples.filter { !$0.predicted && c.time - $0.timestamp <= 0.1 }
        if let first = recent.first, let last = recent.last, last.timestamp - first.timestamp > 0.008 {
            let dt = last.timestamp - first.timestamp
            d.velocity = CGVector(dx: (last.x - first.x) / dt, dy: (last.y - first.y) / dt)
        } else if c.time - (d.samples.last?.timestamp ?? c.time) > 0.1 {
            d.velocity = .zero
        }
    }

    mutating func ended(_ c: Contact) -> [SurfaceEvent] {
        var out: [SurfaceEvent] = []
        if c.kind == .pencil { palm.pencilEnded(at: c.time) }
        if ignored.remove(c.id) != nil { return out }
        let wasFinger = fingers.removeValue(forKey: c.id) != nil
        if var t = tracked, t.id == c.id {
            update(&t.drag, c)
            t.drag.predicted = []
            tracked = nil
            if t.drag.travel < Self.tapTravel && c.time - t.drag.startTime < Self.tapDuration {
                t.drag.tapCount = 1
                if t.drag.role == .navigate {
                    if let last = lastTap, c.time - last.time < Self.doubleTapInterval,
                       hypot(c.location.x - last.point.x, c.location.y - last.point.y) < 40 {
                        t.drag.tapCount = 2
                        lastTap = nil
                    } else {
                        lastTap = (c.time, c.location)
                    }
                }
            } else {
                lastTap = nil
            }
            out.append(.ended(t.drag))
        }
        if wasFinger, fingers.isEmpty, let m = multi {
            multi = nil
            if m.valid, m.count >= 2, m.count <= 3, c.time - m.start <= Self.multiTapDuration + 0.05 {
                out.append(.multiTap(m.count))
            }
        }
        return out
    }

    mutating func cancelled(_ c: Contact) -> [SurfaceEvent] {
        if c.kind == .pencil { palm.pencilEnded(at: c.time) }
        ignored.remove(c.id)
        fingers.removeValue(forKey: c.id)
        if fingers.isEmpty { multi = nil }
        if let t = tracked, t.id == c.id {
            tracked = nil
            return [.cancelled]
        }
        return []
    }

    /// A system gesture took over (pinch, the scroll view): the followed gesture ends without effect.
    mutating func cancelTracked() -> [SurfaceEvent] {
        multi = nil
        guard tracked != nil else { return [] }
        tracked = nil
        return [.cancelled]
    }
}

/// Space on a hardware keyboard (docs/SPEC.md «Tools», CA20): a press released within 300 ms without a drag turns
/// the page (⇧ backwards); held longer, or when a drag starts during the press, it is Mano until released.
struct SpaceKey {
    static let holdThreshold: TimeInterval = 0.3
    private(set) var downAt: TimeInterval?
    private(set) var holding = false

    enum Result: Equatable { case none, startHand, endHand, turn }

    mutating func down(at t: TimeInterval) -> Result {
        if downAt == nil { downAt = t; holding = false }
        return .none
    }

    /// Called while the key stays down (key repeat) or when a drag starts during the press.
    mutating func still(at t: TimeInterval, dragging: Bool = false) -> Result {
        guard let d = downAt, !holding else { return .none }
        if dragging || t - d >= Self.holdThreshold {
            holding = true
            return .startHand
        }
        return .none
    }

    mutating func up(at t: TimeInterval) -> Result {
        defer { downAt = nil; holding = false }
        guard let d = downAt else { return .none }
        if holding { return .endHand }
        return t - d < Self.holdThreshold ? .turn : .none
    }
}
