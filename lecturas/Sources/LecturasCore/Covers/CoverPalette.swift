import Foundation

/// The generated-cover palette (docs/SPEC.md «Generated covers»; pinned by `covers/*.json` and `pure/cover.json`).
public enum CoverPalette {
    public struct Entry: Hashable, Sendable {
        public let index: Int
        public let id: String
        /// Spanish name (swatch accessibility label).
        public let name: String
        public let background: String
        public let ink: String
    }

    public static let entries: [Entry] = [
        Entry(index: 0, id: "verde", name: "Verde", background: "#2F5D50", ink: "#FFFFFF"),
        Entry(index: 1, id: "terracota", name: "Terracota", background: "#B5532F", ink: "#FFFFFF"),
        Entry(index: 2, id: "azul", name: "Azul", background: "#3D5A80", ink: "#FFFFFF"),
        Entry(index: 3, id: "marino", name: "Marino", background: "#1F3B66", ink: "#FFFFFF"),
        Entry(index: 4, id: "ciruela", name: "Ciruela", background: "#6B4C8A", ink: "#FFFFFF"),
        Entry(index: 5, id: "ocre", name: "Ocre", background: "#D9B44A", ink: "#2A2418"),
        Entry(index: 6, id: "oliva", name: "Oliva", background: "#8C8A3E", ink: "#FFFFFF"),
        Entry(index: 7, id: "topo", name: "Topo", background: "#7A6C5D", ink: "#FFFFFF"),
        Entry(index: 8, id: "grafito", name: "Grafito", background: "#3A3A3C", ink: "#FFFFFF"),
        Entry(index: 9, id: "granate", name: "Granate", background: "#8E2C3E", ink: "#FFFFFF"),
    ]

    public static func entry(id: String) -> Entry? { entries.first { $0.id == id } }

    /// FNV-1a 32-bit over the UTF-8 bytes of `s`.
    public static func fnv1a(_ s: String) -> UInt32 {
        var h: UInt32 = 0x811C_9DC5
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 0x0100_0193 }
        return h
    }

    /// Automatic color index: FNV-1a of `TextKey.coverTitleKey(title)` mod 10.
    public static func automaticIndex(title: String) -> Int { Int(fnv1a(TextKey.coverTitleKey(title)) % 10) }

    /// The palette entry a cover uses: the explicit `colorId` when valid, else the automatic one.
    public static func color(title: String, colorId: String?) -> Entry {
        if let colorId, let e = entry(id: colorId) { return e }
        return entries[automaticIndex(title: title)]
    }
}

/// The Focus background tint (docs/SPEC.md «Generated covers» Focus tint; `pure/tint.json`): to HSL; s' = min(s, 0.45);
/// l' = clamp(0.72 × l, 0.14, 0.30); back to sRGB rounded to integers (half away from zero).
public enum FocusTint {
    public static func background(_ hex: String) -> String {
        guard let (r, g, b) = parse(hex) else { return "#2B2A28" }
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        var h = 0.0, s = 0.0
        let d = mx - mn
        if d > 0 {
            s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
            if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
            h /= 6
        }
        let s2 = min(s, 0.45)
        let l2 = min(0.30, max(0.14, 0.72 * l))
        let (r2, g2, b2) = hslToRGB(h, s2, l2)
        return String(format: "#%02X%02X%02X", channel(r2), channel(g2), channel(b2))
    }

    static func channel(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded(.toNearestOrAwayFromZero)) }

    static func parse(_ hex: String) -> (Double, Double, Double)? {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt32(s.prefix(6), radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    static func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        guard s > 0 else { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func hue(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 1.0 / 2 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return (hue(h + 1.0 / 3), hue(h), hue(h - 1.0 / 3))
    }
}
