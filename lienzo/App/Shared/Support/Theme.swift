import LienzoCore
import SwiftUI

/// Visual constants of the app (see docs/SPEC.md "Visual style"). Every color adapts to dark mode.
enum Theme {
    // MARK: Brand colors

    /// Selection blue #0A66D9.
    static let selection = Color.adaptive(light: 0x0A66D9, dark: 0x4A94FF)
    /// Agent purple #6E4BD8.
    static let agent = Color.adaptive(light: 0x6E4BD8, dark: 0x9B7BFF)
    /// Reference card blue (dashed border, "↗ REFERENCIA").
    static let reference = Color.adaptive(light: 0x0A66D9, dark: 0x5AA0FF)

    // MARK: Canvas

    /// Warm light gray canvas #F5F4F1.
    static let canvasBackground = Color.adaptive(light: 0xF5F4F1, dark: 0x1C1C1E)
    static let canvasDot = Color.adaptive(light: 0xCFCBC3, dark: 0x3A3A3D)
    static let dotSpacing: CGFloat = 24

    // MARK: Cards

    static let cardRadius: CGFloat = 10
    static let cardPadding: CGFloat = 12
    static let cardBackground = Color.adaptive(light: 0xFFFFFF, dark: 0x2B2B2E)
    static let cardBorder = Color.adaptive(light: 0xE4E1DA, dark: 0x3D3D41)
    static let cardShadow = Color.black.opacity(0.10)
    static let columnBackground = Color.adaptive(light: 0xEBE9E4, dark: 0x252527)
    static let secondaryText = Color.platformSecondaryLabel
    static let connection = Color.adaptive(light: 0x8E8A82, dark: 0x8D8D93)
    /// Default-colored card in the minimap and the board map.
    static let minimapCard = Color.adaptive(light: 0xBDB8AE, dark: 0x5E5E64)
    /// Avatar color of the user in the activity panel.
    static let userAvatar = Color.adaptive(light: 0x5B8DEF, dark: 0x5B8DEF)

    /// Body font size of note cards at 100 % zoom.
    static let noteFontSize: CGFloat = 13

    /// Card fill for a named color (nil = default white card). The colors are built once: a dynamic
    /// color allocated on every call would be a new value for SwiftUI each time a card is evaluated.
    static func cardFill(_ color: ItemColor?) -> Color {
        guard let color else { return cardBackground }
        return cardFills[color] ?? cardBackground
    }

    private static let cardFills: [ItemColor: Color] = [
        .white: cardBackground,
        .yellow: Color.adaptive(light: 0xFFF5C7, dark: 0x463F1E),
        .green: Color.adaptive(light: 0xDDF4E1, dark: 0x1F3A27),
        .blue: Color.adaptive(light: 0xDDEAFF, dark: 0x1E2F4A),
        .red: Color.adaptive(light: 0xFFE1DE, dark: 0x4A2523),
        .purple: Color.adaptive(light: 0xECE4FF, dark: 0x33284B),
    ]

    /// Fill of a sticky note, more vivid than a card (nil = yellow).
    static func stickyFill(_ color: ItemColor?) -> Color { stickyFills[color ?? .yellow] ?? cardBackground }

    private static let stickyFills: [ItemColor: Color] = [
        .white: Color.adaptive(light: 0xFFFFFF, dark: 0x3A3A3E),
        .yellow: Color.adaptive(light: 0xFFE88A, dark: 0x6B5A14),
        .green: Color.adaptive(light: 0xB7EBC0, dark: 0x245C36),
        .blue: Color.adaptive(light: 0xB5D8FF, dark: 0x1F4A80),
        .red: Color.adaptive(light: 0xFFB8B0, dark: 0x7A332E),
        .purple: Color.adaptive(light: 0xD9C6FF, dark: 0x4B3A80),
    ]

    /// Saturated accent of a named color (swatches, connection strokes, mini previews).
    static func accent(_ color: ItemColor?) -> Color {
        guard let color else { return defaultAccent }
        return accents[color] ?? defaultAccent
    }

    private static let defaultAccent = Color.adaptive(light: 0xC9C5BD, dark: 0x55555A)
    private static let accents: [ItemColor: Color] = [
        .white: Color.adaptive(light: 0xD9D6CF, dark: 0x6A6A70),
        .yellow: Color.adaptive(light: 0xF2C230, dark: 0xE0B530),
        .green: Color.adaptive(light: 0x34A853, dark: 0x4CC26B),
        .blue: Color.adaptive(light: 0x0A66D9, dark: 0x4A94FF),
        .red: Color.adaptive(light: 0xE5534B, dark: 0xFF6B63),
        .purple: Color.adaptive(light: 0x6E4BD8, dark: 0x9B7BFF),
    ]

    /// Stroke color of a connection.
    static func connectionColor(_ color: ItemColor?) -> Color {
        color == nil ? connection : accent(color)
    }

    /// Spanish display name of a color (context menu).
    static func colorName(_ color: ItemColor?) -> String {
        guard let color else { return "Predeterminado" }
        switch color {
        case .white: return "Blanco"
        case .yellow: return "Amarillo"
        case .green: return "Verde"
        case .blue: return "Azul"
        case .red: return "Rojo"
        case .purple: return "Morado"
        }
    }
}
