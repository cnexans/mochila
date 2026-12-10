import Foundation
import LibretaCore
import UIKit

/// The kind of touch a sample comes from (`UITouch.TouchType`, as data so it can be recorded and replayed).
enum TouchKind: String, Codable, Equatable {
    /// Apple Pencil (or another stylus reporting as one).
    case pencil
    /// A finger on the screen.
    case finger
    /// Trackpad or mouse pointer (draws like the Mac's mouse).
    case pointer

    init(_ type: UITouch.TouchType) {
        switch type {
        case .pencil: self = .pencil
        case .indirectPointer, .indirect: self = .pointer
        default: self = .finger
        }
    }
}

/// One raw input sample as UIKit reports it (a coalesced or a predicted touch), already in page coordinates.
/// Angles are UIKit's (radians); `PencilMapping` turns them into the core's `StrokePoint`.
///
/// Recorded Pencil fixtures (`LibretaPadTests/Fixtures/pencil-strokes.json`) are arrays of these, so the tests
/// replay exactly what the canvas receives.
struct PencilSample: Codable, Equatable {
    /// Page coordinates (points, y down).
    var x: Double
    var y: Double
    /// `UITouch.timestamp` (seconds since boot).
    var timestamp: Double
    var kind: TouchKind
    /// `UITouch.force` and `maximumPossibleForce` (0 / 0 for fingers and pointers).
    var force: Double = 0
    var maximumPossibleForce: Double = 0
    /// `UITouch.altitudeAngle` (radians: π/2 = upright, 0 = flat on the screen).
    var altitude: Double = .pi / 2
    /// `UITouch.azimuthAngle(in:)` (radians; 0 = toward +x, clockwise on screen).
    var azimuth: Double = 0
    /// `UITouch.rollAngle` (radians, Apple Pencil Pro barrel roll; nil on other Pencils and iPadOS < 17.5).
    var roll: Double?
    /// A predicted touch (shown on the wet stroke only, never stored).
    var predicted: Bool = false

    /// Reads a touch (location in `view`, which shows the page at its own scale: pass `pageOrigin` to convert).
    @MainActor
    init(touch: UITouch, in view: UIView, pageOrigin: CGPoint, predicted: Bool = false) {
        let p = touch.preciseLocation(in: view)
        x = Double(p.x - pageOrigin.x)
        y = Double(p.y - pageOrigin.y)
        timestamp = touch.timestamp
        kind = TouchKind(touch.type)
        self.predicted = predicted
        if touch.type == .pencil {
            force = Double(touch.force)
            maximumPossibleForce = Double(touch.maximumPossibleForce)
            altitude = Double(touch.altitudeAngle)
            azimuth = Double(touch.azimuthAngle(in: view))
            if #available(iOS 17.5, *) { roll = Double(touch.rollAngle) }
        }
    }

    init(x: Double, y: Double, timestamp: Double, kind: TouchKind, force: Double = 0, maximumPossibleForce: Double = 0,
         altitude: Double = .pi / 2, azimuth: Double = 0, roll: Double? = nil, predicted: Bool = false) {
        self.x = x; self.y = y; self.timestamp = timestamp; self.kind = kind; self.force = force
        self.maximumPossibleForce = maximumPossibleForce; self.altitude = altitude; self.azimuth = azimuth
        self.roll = roll; self.predicted = predicted
    }
}

/// UIKit touch values → the core's `StrokePoint` (docs/SPEC.md "Stroke point encoding", docs/CORE_API.md "Ink").
///
/// - pressure = force ÷ maximum possible force, clamped to 0…1 (nil for fingers and pointers: the core's taper and
///   default width factor apply, like the Mac's mouse);
/// - tilt = 90° − altitude (0° = upright, 90° = flat): the pencil's shading grows with it;
/// - azimuth = the azimuth angle in degrees, 0…360, clockwise from +x (page y points down, like UIKit);
/// - highlighter: the azimuth slot stores the Pencil Pro barrel roll (degrees, 0 without roll), which rotates the
///   chisel (docs/SPEC.md "Highlighter"). Every other tool stores the real azimuth: the fountain pen's nib is round
///   in the core, so the roll does not change it;
/// - time = milliseconds since the first sample of the stroke.
enum PencilMapping {
    static func strokePoint(_ s: PencilSample, start: Double, tool: InkTool) -> StrokePoint {
        let time = max(0, (s.timestamp - start) * 1000)
        guard s.kind == .pencil else { return StrokePoint(x: s.x, y: s.y, time: time) }
        let pressure = s.maximumPossibleForce > 0 ? min(max(s.force / s.maximumPossibleForce, 0), 1) : nil
        let tilt = min(max(90 - s.altitude * 180 / .pi, 0), 90)
        let angle = tool == .highlighter ? (s.roll ?? 0) : s.azimuth
        return StrokePoint(x: s.x, y: s.y, pressure: pressure, tilt: tilt, azimuth: normalizedDegrees(angle), time: time)
    }

    /// Radians → degrees in [0, 360).
    static func normalizedDegrees(_ radians: Double) -> Double {
        guard radians.isFinite else { return 0 }
        var d = (radians * 180 / .pi).truncatingRemainder(dividingBy: 360)
        if d < 0 { d += 360 }
        return d >= 360 ? 0 : d
    }

    /// The inverse, for recorded fixtures: the touch values a Pencil reports for a stroke point.
    static func sample(for p: StrokePoint, start: Double, tool: InkTool, maximumPossibleForce: Double = 4.166_666_666_666_667) -> PencilSample {
        let radians = p.azimuth * .pi / 180
        return PencilSample(x: p.x, y: p.y, timestamp: start + p.time / 1000,
                            kind: p.pressure == nil ? .finger : .pencil,
                            force: (p.pressure ?? 0) * maximumPossibleForce, maximumPossibleForce: maximumPossibleForce,
                            altitude: (90 - p.tilt) * .pi / 180,
                            azimuth: tool == .highlighter ? 0 : radians,
                            roll: tool == .highlighter ? radians : nil)
    }
}

/// The wet stroke being drawn from touch samples: coalesced samples go through the core's `InkStabilizer` (what is
/// stored), predicted samples only extend what is shown until the next real sample arrives.
struct WetStroke {
    let tool: InkTool
    let start: Double
    private(set) var stabilizer: InkStabilizer
    /// Predicted samples of the latest event (replaced on every event).
    private(set) var predicted: [StrokePoint] = []
    private(set) var lastSample: StrokePoint?
    private(set) var sampleCount = 0

    init(tool: InkTool, strength: Double, start: Double) {
        self.tool = tool
        self.start = start
        stabilizer = InkStabilizer(tool: tool, strength: strength)
    }

    /// Adds the coalesced samples of one event, then its predicted samples (which replace the previous ones).
    mutating func add(_ samples: [PencilSample], predicted next: [PencilSample] = []) {
        for s in samples where !s.predicted {
            let p = PencilMapping.strokePoint(s, start: start, tool: tool)
            stabilizer.add(p)
            lastSample = p
            sampleCount += 1
        }
        predicted = next.map { PencilMapping.strokePoint($0, start: start, tool: tool) }
    }

    /// What the wet layer shows: the stabilized points plus the predicted continuation.
    var displayPoints: [StrokePoint] {
        guard !predicted.isEmpty else { return stabilizer.points }
        var copy = stabilizer
        for p in predicted { copy.add(p) }
        return copy.points
    }

    /// The points to store (predictions dropped).
    mutating func finish() -> [StrokePoint] {
        predicted = []
        return stabilizer.finish()
    }

    /// Stabilized points so far (draw-and-hold looks at them).
    var points: [StrokePoint] { stabilizer.points }
}

/// Palm rejection (docs/SPEC.md "Input ▸ iPad"): the Pencil always draws; fingers pan and zoom once a Pencil touch
/// was seen, unless «Dibujar con el dedo» is on. Before any Pencil touch, fingers draw so an iPad without a Pencil
/// works — unless the system setting «Solo dibujar con el Apple Pencil» says otherwise. A trackpad or mouse draws
/// like the Mac's mouse.
struct TouchPolicy: Equatable {
    /// A Pencil touch was seen on this iPad (remembered across launches).
    var pencilSeen = false
    /// «Dibujar con el dedo» chosen by the user (nil = automatic).
    var fingerDrawing: Bool?
    /// `UIPencilInteraction.prefersPencilOnlyDrawing` (the system's own setting).
    var systemPrefersPencilOnly = false

    var fingersDraw: Bool { fingerDrawing ?? (!pencilSeen && !systemPrefersPencilOnly) }

    func draws(_ kind: TouchKind) -> Bool {
        switch kind {
        case .pencil, .pointer: return true
        case .finger: return fingersDraw
        }
    }

    /// The scroll view's one-finger pan is off while fingers draw (two fingers still pan and zoom).
    var panTouchesRequired: Int { fingersDraw ? 2 : 1 }
}

/// What a Pencil double tap or squeeze does (`UIPencilInteraction.preferredTapAction` / `preferredSqueezeAction`).
enum PencilAction: Equatable {
    /// «Cambiar a la goma»: eraser ↔ the tool before it.
    case toggleEraser
    /// «Cambiar a la herramienta anterior».
    case previousTool
    /// «Mostrar paleta de colores».
    case showColors
    /// «Mostrar atributos de tinta» (width).
    case showInkAttributes
    /// «Mostrar paleta contextual» (squeeze): tools and colors near the Pencil.
    case showToolPalette
    case none

    static func from(_ preferred: UIPencilPreferredAction) -> PencilAction {
        switch preferred {
        case .switchEraser: return .toggleEraser
        case .switchPrevious: return .previousTool
        case .showColorPalette: return .showColors
        case .showInkAttributes: return .showInkAttributes
        case .ignore: return .none
        default:
            if #available(iOS 17.5, *), preferred == .showContextualPalette { return .showToolPalette }
            return .none
        }
    }

    /// Applies the tool switches (palettes are shown by the editor). Returns true when the tool changed.
    @discardableResult
    func apply(to tools: ToolState) -> Bool {
        switch self {
        case .toggleEraser:
            if tools.tool == .eraser { tools.switchToPrevious() } else { tools.tool = .eraser }
            return true
        case .previousTool:
            tools.switchToPrevious()
            return true
        default:
            return false
        }
    }

    /// The hint shown at the bottom of the canvas («doble toque: goma»).
    var hint: String? {
        switch self {
        case .toggleEraser: return "doble toque: goma"
        case .previousTool: return "doble toque: herramienta anterior"
        case .showColors: return "doble toque: colores"
        case .showInkAttributes: return "doble toque: grosor"
        case .showToolPalette: return "doble toque: paleta"
        case .none: return nil
        }
    }
}

/// Two-finger tap = undo, three-finger tap = redo (docs/SPEC.md "Input ▸ iPad").
enum MultiFingerTap: Int {
    case undo = 2
    case redo = 3
}

/// Palm rejection while the Pencil writes (docs/SPEC.md "Input ▸ iPad", CA4): the hand resting on the screen and
/// stray fingers touch it during and just after a Pencil stroke. Those contacts must not tap-select, open the edit
/// menu, undo / redo (two- and three-finger taps), scroll or zoom, and never cancel the stroke being drawn.
/// A finger contact counts only when no Pencil stroke is in progress, at least `grace` seconds after the Pencil
/// lifted, and when it is finger-sized (`majorRadius` under `palmRadius`).
struct PalmGuard: Equatable {
    static let grace: TimeInterval = 0.3
    /// UITouch.majorRadius (points) above which a contact is a palm.
    /// 40 pt: a fingertip pressed flat reaches about 33 pt (the simulator's synthesized touches report 32.7 pt),
    /// a resting palm is far larger.
    static let palmRadius = 40.0

    private(set) var pencilDown = false
    private(set) var lastPencilUp: TimeInterval = -.infinity

    mutating func pencilBegan() { pencilDown = true }

    mutating func pencilEnded(at time: TimeInterval) {
        pencilDown = false
        lastPencilUp = time
    }

    /// True while the Pencil draws or lifted less than `grace` ago.
    func pencilBusy(at time: TimeInterval) -> Bool { pencilDown || time - lastPencilUp < Self.grace }

    /// Whether a finger contact (at `time`, `majorRadius` points) may drive taps, the edit menu or the scroll view.
    func acceptsFinger(at time: TimeInterval, majorRadius: Double) -> Bool {
        !pencilBusy(at: time) && majorRadius < Self.palmRadius
    }
}
