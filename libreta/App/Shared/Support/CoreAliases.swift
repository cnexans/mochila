import Foundation
import LibretaCore

/// Core names that clash with Foundation's (Foundation.AffineTransform): the app always means LibretaCore's.
typealias AffineTransform = LibretaCore.AffineTransform
typealias StrokeStyle = LibretaCore.StrokeStyle

/// Centers of the core's `Rect` (page points), which the core leaves to the platforms.
extension Rect {
    var midX: Double { x + w / 2 }
    var midY: Double { y + h / 2 }
}
