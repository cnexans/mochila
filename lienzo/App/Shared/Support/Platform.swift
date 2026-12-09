import SwiftUI

// Platform type aliases for the code shared by the macOS app (App/Lienzo) and the iPad app
// (App/LienzoPad). Shared files import AppKit or UIKit only inside `#if os(...)`: platform-specific
// behavior lives in each app's `Platform/` folder as `AppModel` extensions with the same signatures
// (see docs/APP_NOTES.md "Architecture" and docs/MOBILE_NOTES.md "iPad").
#if os(macOS)
import AppKit
typealias PlatformView = NSView
typealias PlatformImage = NSImage
typealias PlatformColor = NSColor

extension Image {
    init(platformImage: PlatformImage) { self.init(nsImage: platformImage) }
}
#else
import UIKit
typealias PlatformView = UIView
typealias PlatformImage = UIImage
typealias PlatformColor = UIColor

extension Image {
    init(platformImage: PlatformImage) { self.init(uiImage: platformImage) }
}
#endif

extension PlatformColor {
    /// sRGB color from a 0xRRGGBB literal.
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255, g = CGFloat((hex >> 8) & 0xFF) / 255, b = CGFloat(hex & 0xFF) / 255
        #if os(macOS)
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
        #else
        self.init(red: r, green: g, blue: b, alpha: alpha)
        #endif
    }

    /// Color that resolves to `light` or `dark` according to the current appearance.
    static func adaptive(light: UInt32, dark: UInt32) -> PlatformColor {
        #if os(macOS)
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        }
        #else
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        }
        #endif
    }
}

extension Color {
    /// Adaptive color (light / dark) from 0xRRGGBB literals.
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        #if os(macOS)
        Color(nsColor: .adaptive(light: light, dark: dark))
        #else
        Color(uiColor: .adaptive(light: light, dark: dark))
        #endif
    }

    /// Secondary label color of the platform.
    static var platformSecondaryLabel: Color {
        #if os(macOS)
        Color(nsColor: .secondaryLabelColor)
        #else
        Color(uiColor: .secondaryLabel)
        #endif
    }
}
