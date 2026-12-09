import SwiftUI

/// A system font of `size` points at the default text size that follows Dynamic Type on iPad (the size scales with
/// the `relativeTo` text style, like `@ScaledMetric`); on the Mac it stays at `size`.
struct ScaledFont: ViewModifier {
    @ScaledMetric private var size: Double
    private let weight: Font.Weight

    init(size: Double, weight: Font.Weight, relativeTo style: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}

extension View {
    /// Chrome text that grows with the user's text size (see `ScaledFont`).
    func scaledFont(_ size: Double, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> some View {
        modifier(ScaledFont(size: size, weight: weight, relativeTo: style))
    }
}
