import Foundation
import Observation
import UIKit

/// iPad input settings (Más ▸ «Dibujar con el dedo»), persisted in UserDefaults except under UI tests.
///
/// UI tests start from a known state: `LIBRETA_UI_TEST_FINGER_DRAWING=1` turns «Dibujar con el dedo» on (the
/// simulator has no Pencil), `=0` off; `LIBRETA_UI_TEST_PENCIL_SEEN=1` behaves as if a Pencil had been used;
/// `LIBRETA_UI_TEST_HINT_SECONDS=<s>` sets how long the input hint chip stays (`hintSeconds`).
@MainActor
@Observable
final class PadSettings {
    private(set) var policy: TouchPolicy
    /// The Pencil's preferred double-tap action (follows the system setting; refreshed when the app activates).
    private(set) var tapAction: PencilAction

    @ObservationIgnored private let defaults: UserDefaults?
    /// How long the input hint chip shows when the editor opens or the input mode changes (review round 5: a
    /// permanent chip covered the page's bottom-left corner). It also goes away at the first stroke.
    let hintSeconds: Double
    static let defaultHintSeconds = 6.0
    static let pencilSeenKey = "libreta.pad.pencilSeen"
    static let fingerDrawingKey = "libreta.pad.fingerDrawing"

    init(defaults: UserDefaults? = .standard, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let testing = environment["LIBRETA_UI_TESTING"] == "1"
        self.defaults = testing ? nil : defaults
        var policy = TouchPolicy()
        if testing {
            policy.pencilSeen = environment["LIBRETA_UI_TEST_PENCIL_SEEN"] == "1"
            switch environment["LIBRETA_UI_TEST_FINGER_DRAWING"] {
            case "1": policy.fingerDrawing = true
            case "0": policy.fingerDrawing = false
            default: break
            }
        } else if let defaults {
            policy.pencilSeen = defaults.bool(forKey: Self.pencilSeenKey)
            if defaults.object(forKey: Self.fingerDrawingKey) != nil {
                policy.fingerDrawing = defaults.bool(forKey: Self.fingerDrawingKey)
            }
            policy.systemPrefersPencilOnly = UIPencilInteraction.prefersPencilOnlyDrawing
        }
        self.policy = policy
        hintSeconds = testing ? (environment["LIBRETA_UI_TEST_HINT_SECONDS"].flatMap(Double.init) ?? Self.defaultHintSeconds)
            : Self.defaultHintSeconds
        tapAction = testing ? .toggleEraser : PencilAction.from(UIPencilInteraction.preferredTapAction)
    }

    var fingersDraw: Bool { policy.fingersDraw }

    /// A Pencil touched the screen: from now on fingers pan (unless «Dibujar con el dedo» is on).
    func notePencil() {
        guard !policy.pencilSeen else { return }
        policy.pencilSeen = true
        defaults?.set(true, forKey: Self.pencilSeenKey)
    }

    /// «Dibujar con el dedo».
    func setFingerDrawing(_ on: Bool) {
        policy.fingerDrawing = on
        defaults?.set(on, forKey: Self.fingerDrawingKey)
    }

    /// The system Pencil settings may change while the app is in the background.
    func refreshSystemSettings() {
        guard defaults != nil else { return }
        policy.systemPrefersPencilOnly = UIPencilInteraction.prefersPencilOnlyDrawing
        tapAction = PencilAction.from(UIPencilInteraction.preferredTapAction)
    }

    /// «Solo el Pencil dibuja · doble toque: goma» (bottom-left of the canvas, as in the mockup).
    var hint: String {
        let mode = fingersDraw ? "El dedo también dibuja · dos dedos: mover y zoom" : "Solo el Pencil dibuja"
        guard let tap = tapAction.hint, policy.pencilSeen || !fingersDraw else { return mode }
        return mode + " · " + tap
    }
}
