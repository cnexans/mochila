import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// App chrome colors (light / dark), taken from the approved mockups (docs/mockups). Paper colors never follow the
/// theme: they come from the core (`PaperPalette`).
enum Theme {
    static let accent = dynamic(light: 0x2B59C3, dark: 0x6F95F0)
    static let chrome = dynamic(light: 0xFBFAF7, dark: 0x232325)
    static let sidebar = dynamic(light: 0xF0EDE7, dark: 0x1C1C1E)
    static let thumbnailRail = dynamic(light: 0xF3F1EC, dark: 0x1E1E20)
    static let desk = dynamic(light: 0xE6E3DD, dark: 0x121213)
    static let libraryBackground = dynamic(light: 0xFBFAF7, dark: 0x19191A)
    static let border = dynamic(light: 0xDDD8CF, dark: 0x3A3A3C)
    static let fieldBorder = dynamic(light: 0xD6D1C7, dark: 0x48484A)
    static let primaryText = dynamic(light: 0x1D1D1F, dark: 0xF2F2F4)
    static let secondaryText = dynamic(light: 0x5F5C58, dark: 0xA1A1A6)
    static let toolSelected = dynamic(light: 0xE3EAF8, dark: 0x2A3550)
    static let segmentBackground = dynamic(light: 0xEEEBE5, dark: 0x2C2C2E)
    static let card = dynamic(light: 0xFFFFFF, dark: 0x2C2C2E)
    static let danger = dynamic(light: 0xB3261E, dark: 0xFF6B60)
    /// Non-blocking failures (TeX error, handwriting not recognized): amber, never the accent's «done».
    static let warning = dynamic(light: 0xB25E00, dark: 0xFFB340)
    static let floating = dynamic(light: 0xFBFAF7, dark: 0x2C2C2E, alpha: 0.95)
    static let selectionBlue = Color(red: 0x2B / 255, green: 0x59 / 255, blue: 0xC3 / 255)

    static func dynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> Color {
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(srgbHex: isDark ? dark : light, alpha: alpha)
        })
        #else
        return Color(uiColor: UIColor { traits in
            UIColor(srgbHex: traits.userInterfaceStyle == .dark ? dark : light, alpha: alpha)
        })
        #endif
    }

    /// `#RRGGBB` / `#RRGGBBAA` → Color (invalid → black).
    static func color(hex: String) -> Color {
        guard let c = RGBA(hex: hex) else { return .black }
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a)
    }

    struct RGBA {
        var r, g, b, a: Double
        init?(hex: String) {
            var s = hex.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("#") { s.removeFirst() }
            guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
            if s.count == 6 {
                r = Double((v >> 16) & 0xFF) / 255; g = Double((v >> 8) & 0xFF) / 255; b = Double(v & 0xFF) / 255; a = 1
            } else {
                r = Double((v >> 24) & 0xFF) / 255; g = Double((v >> 16) & 0xFF) / 255
                b = Double((v >> 8) & 0xFF) / 255; a = Double(v & 0xFF) / 255
            }
        }
    }
}

/// Appearance setting (Ajustes ▸ Apariencia).
enum AppearancePreference: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .system: return "Sistema"
        case .light: return "Claro"
        case .dark: return "Oscuro"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    static let defaultsKey = "libreta.appearance"
}

#if os(macOS)
extension NSColor {
    convenience init(srgbHex hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
#else
extension UIColor {
    convenience init(srgbHex hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
#endif
