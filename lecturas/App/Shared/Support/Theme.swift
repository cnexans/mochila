import SwiftUI
#if canImport(AppKit)
import AppKit
typealias PlatformColor = NSColor
#else
import UIKit
typealias PlatformColor = UIColor
#endif

/// The look of docs/SPEC.md «Architecture» (light / dark), shared by the Mac and iPad apps.
enum Theme {
    static let ground = Color.dynamic(light: 0xE9E6E0, dark: 0x1C1B19)
    static let bar = Color.dynamic(light: 0xFBFAF7, dark: 0x262523)
    static let surface = Color.dynamic(light: 0xF4F1EB, dark: 0x2C2B28)
    static let chip = Color.dynamic(light: 0xECE8E0, dark: 0x34322F)
    static let border = Color.dynamic(light: 0xDDD8CF, dark: 0x3A3835)
    static let chipBorder = Color.dynamic(light: 0xD6D0C5, dark: 0x45423E)
    static let text = Color.dynamic(light: 0x1D1D1F, dark: 0xF2EFE9)
    static let text2 = Color.dynamic(light: 0x5F5C58, dark: 0xA8A39A)
    static let accent = Color.dynamic(light: 0x2B59C3, dark: 0x6E93E6)
    static let accentText = Color.dynamic(light: 0x1E428F, dark: 0xA9C1F2)
    static let accentSoft = Color.dynamic(light: 0xE3EAF8, dark: 0x2A3450)
    static let card = Color.dynamic(light: 0xF9F8F4, dark: 0x2A2927)
    static let paper = Color.dynamic(light: 0xFFFFFF, dark: 0x2F2E2B)
    static let danger = Color.dynamic(light: 0xC0392B, dark: 0xF07A6A)
    /// Search match marks (yellow at 60 %).
    static let mark = Color(hex: 0xF5D547).opacity(0.6)

    /// Leading room for the window's traffic lights on macOS (the bars are drawn in the hidden title bar).
    #if os(macOS)
    static let titlebarLeading: CGFloat = 70
    #else
    static let titlebarLeading: CGFloat = 0
    #endif

    /// Accent as RGB for CoreGraphics overlays.
    static let accentRGB = (r: 0x2B / 255.0, g: 0x59 / 255.0, b: 0xC3 / 255.0)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }

    /// `#RRGGBB` / `#RRGGBBAA` (nil when malformed).
    init?(hexString: String) {
        var s = hexString
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        if s.count == 6 {
            self.init(hex: UInt32(v))
        } else {
            self.init(hex: UInt32(v >> 8), alpha: Double(v & 0xFF) / 255)
        }
    }

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        #if canImport(AppKit)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return PlatformColor.fromHex(isDark ? dark : light)
        })
        #else
        return Color(uiColor: UIColor { traits in
            PlatformColor.fromHex(traits.userInterfaceStyle == .dark ? dark : light)
        })
        #endif
    }
}

extension PlatformColor {
    static func fromHex(_ hex: UInt32, alpha: CGFloat = 1) -> PlatformColor {
        PlatformColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                      blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

#if canImport(UIKit)
extension UIColor {
    convenience init(srgbRed r: CGFloat, green g: CGFloat, blue b: CGFloat, alpha a: CGFloat) {
        self.init(red: r, green: g, blue: b, alpha: a)
    }
}
#endif

/// CoreGraphics colors from hex strings (`#RRGGBB`, `#RRGGBBAA`).
enum CGColors {
    static func color(_ hex: String, alpha: Double? = nil) -> CGColor {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0
        let r, g, b, a: Double
        if s.count == 8 {
            r = Double((v >> 24) & 0xFF) / 255; g = Double((v >> 16) & 0xFF) / 255; b = Double((v >> 8) & 0xFF) / 255
            a = Double(v & 0xFF) / 255
        } else {
            r = Double((v >> 16) & 0xFF) / 255; g = Double((v >> 8) & 0xFF) / 255; b = Double(v & 0xFF) / 255; a = 1
        }
        return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha ?? a)
    }
}

/// Bundled fonts (docs/SPEC.md «Architecture»: Inter for the UI, STIX Two Text for titles and reading, Caveat for
/// handwriting-style text boxes).
enum AppFont {
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        Font.custom("InterVariable", size: size).weight(weight)
    }

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .semibold, italic: Bool = false) -> Font {
        return Font.custom(italic ? "STIXTwoText-Italic" : "STIXTwoText", size: size).weight(weight)
    }

    static func hand(_ size: CGFloat) -> Font { Font.custom("Caveat-Regular", size: size) }

    /// Relative-size UI font that follows Dynamic Type / the accessibility text size.
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle) -> Font {
        Font.custom("InterVariable", size: size, relativeTo: style).weight(weight)
    }
}
