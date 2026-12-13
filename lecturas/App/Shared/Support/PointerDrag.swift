import CoreGraphics
@_spi(Lecturas) import LibretaCore
import SwiftUI

/// One pointer drag in a view's coordinates, whatever produced it: SwiftUI's `DragGesture` (Mac mouse and trackpad)
/// or the iPad's touch surface (Pencil, finger, pointer; App/LecturasPad/Input). The shared page, sheet and sticky
/// views handle these, so the tools behave the same on both platforms.
struct PointerDrag {
    var start: CGPoint
    var location: CGPoint
    var translation: CGSize
    var predictedEndTranslation: CGSize
    /// The gesture navigates whatever the active tool is (iPad: a finger, docs/SPEC.md «Tools»).
    var navigates = false
    /// The surface draws the wet ink itself (iPad): the view keeps no live points.
    var wetInk = false
    /// The stabilized ink to store, in page (or sheet) points (iPad, on the end of a tool gesture).
    var ink: [StrokePoint]?
    /// iPad: 1 = a tap, 2 = the second tap of a double tap; nil = decided by the distance moved (Mac).
    var tapCount: Int?
    /// Points per second at this moment (the interactive page turn's release velocity).
    var velocity: CGSize = .zero

    init(start: CGPoint, location: CGPoint, translation: CGSize, predictedEndTranslation: CGSize) {
        self.start = start
        self.location = location
        self.translation = translation
        self.predictedEndTranslation = predictedEndTranslation
    }

    init(_ v: DragGesture.Value) {
        self.init(start: v.startLocation, location: v.location, translation: v.translation,
                  predictedEndTranslation: v.predictedEndTranslation)
        velocity = v.velocity
    }

    /// Keep hit testing local, but measure navigation relative to the stationary viewport.
    func compensatingPageMotion(_ offset: CGFloat) -> PointerDrag {
        var result = self
        result.translation.width += offset
        result.predictedEndTranslation.width += offset
        return result
    }

    var distance: CGFloat { hypot(translation.width, translation.height) }
    var isTap: Bool { tapCount.map { $0 > 0 } ?? (distance < 5) }
    /// Still within a tap's travel (a page turn starts following only past it, so taps never nudge the page).
    var isTapLike: Bool { distance < 5 }
}
