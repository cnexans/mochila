import Foundation
import LibretaCore

/// A pen tap (docs/SPEC.md "Lasso": a tap on a text box or image selects it directly, outside the lasso tool too).
/// A stroke counts as a tap when it lasts under 300 ms and its samples stay within 3 screen points of where it
/// began; such a tap on a text box or image selects it instead of leaving a dot (as on Android).
enum PenTap {
    static let maxDuration = 300.0 // ms
    static let maxTravel = 3.0     // screen points

    static func isTap(_ points: [StrokePoint], zoom: Double) -> Bool {
        guard let first = points.first, let last = points.last else { return false }
        guard last.time - first.time <= maxDuration else { return false }
        let limit = maxTravel / max(zoom, 0.01)
        return points.allSatisfy { hypot($0.x - first.x, $0.y - first.y) <= limit }
    }

    /// The text box or image a tap selects (topmost), nil when the stroke is not a tap or lands on neither.
    @MainActor
    static func target(points: [StrokePoint], zoom: Double, model: EditorModel, pageId: String) -> String? {
        guard isTap(points, zoom: zoom), let p = points.first else { return nil }
        return model.tapTarget(pageId: pageId, at: Point(p.x, p.y), tolerance: 2 / max(zoom, 0.01))?.id
    }
}
