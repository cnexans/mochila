import Foundation
import LibretaCore

/// Placement of sticky-note icons and the ink canvas (docs/SPEC.md «Data model» Sticky notes, D31). Plain arithmetic
/// so the three platforms draw the icons at the same place (pinned in `pure/sticky.json`).
public enum StickyLayout {
    /// The icon: a 22 pt rounded square (radius 4).
    public static let iconSize = 22.0
    public static let iconRadius = 4.0
    /// Points within this distance of the left / right edge keep their icon on the point.
    public static let edgeZone = 40.0
    /// Margin icons: their outer edge 16 pt inside the nearest side edge (centre 27 pt from it).
    public static let marginInset = 16.0
    /// Stacked margin icons are at least this far apart (icon 22 + 4).
    public static let stackStep = 26.0
    /// The ink canvas (D31).
    public static let canvasWidth = 226.0
    public static let canvasMinHeight = 170.0
    public static let canvasGrowth = 120.0
    public static let canvasGrowMargin = 24.0
    public static let canvasMaxHeight = 1010.0

    /// The centre of a PDF note's icon in displayed page space (nil for non-PDF anchors): on the point when it is
    /// `pinned` or within 40 pt of the left or right edge; otherwise at the same y with its outer edge 16 pt inside the
    /// nearest side edge. Clamped so the icon stays on the page.
    public static func iconCenter(anchor: JSONValue, pageWidth w: Double, pageHeight h: Double) -> (x: Double, y: Double)? {
        guard anchor["kind"]?.stringValue == "pdf", let x = anchor["x"]?.doubleValue, let y = anchor["y"]?.doubleValue else { return nil }
        let pinned = anchor["pinned"]?.boolValue ?? false
        var cx = x
        if !pinned && x > edgeZone && x < w - edgeZone {
            cx = x <= w / 2 ? marginInset + iconSize / 2 : w - marginInset - iconSize / 2
        }
        return (clamp(cx, w), clamp(y, h))
    }

    /// Whether a note's icon sits in a margin (not pinned, not near an edge), and on which side.
    static func marginSide(anchor: JSONValue, pageWidth w: Double) -> Int? {
        guard let x = anchor["x"]?.doubleValue, !(anchor["pinned"]?.boolValue ?? false), x > edgeZone, x < w - edgeZone else { return nil }
        return x <= w / 2 ? 0 : 1
    }

    static func clamp(_ v: Double, _ extent: Double) -> Double {
        let half = iconSize / 2
        guard extent > iconSize else { return extent / 2 }
        return round2(min(max(v, half), extent - half))
    }

    /// The icon centres of a page's notes (D31): margin icons on the same side are sorted by y (then created, then id)
    /// and each placed at max(its y, previous y + 26), clamped to the page; pinned and edge icons are not moved.
    public static func iconCenters(_ notes: [StickyNote], pageWidth w: Double, pageHeight h: Double) -> [String: (x: Double, y: Double)] {
        var out: [String: (x: Double, y: Double)] = [:]
        var sides: [Int: [(StickyNote, (x: Double, y: Double))]] = [:]
        for n in notes {
            guard let c = iconCenter(anchor: n.anchor, pageWidth: w, pageHeight: h) else { continue }
            if let side = marginSide(anchor: n.anchor, pageWidth: w) { sides[side, default: []].append((n, c)) } else { out[n.id] = c }
        }
        for (_, list) in sides {
            let sorted = list.sorted { a, b in
                if a.1.y != b.1.y { return a.1.y < b.1.y }
                if a.0.createdAt != b.0.createdAt { return a.0.createdAt < b.0.createdAt }
                return a.0.id.utf16.lexicographicallyPrecedes(b.0.id.utf16)
            }
            var previous: Double?
            for (n, c) in sorted {
                let y = clamp(previous.map { max(c.y, $0 + stackStep) } ?? c.y, h)
                out[n.id] = (c.x, y)
                previous = y
            }
        }
        return out
    }

    /// The ink canvas height for strokes reaching `maxY`: max(170, 170 + 120 × ⌈(maxY + 24 − 170) ÷ 120⌉), at most 1010.
    public static func canvasHeight(maxY: Double?) -> Double {
        guard let maxY, maxY.isFinite else { return canvasMinHeight }
        let steps = ((maxY + canvasGrowMargin - canvasMinHeight) / canvasGrowth).rounded(.up)
        return min(canvasMaxHeight, max(canvasMinHeight, canvasMinHeight + canvasGrowth * steps))
    }

    /// The canvas height of a note (from its strokes' points).
    public static func canvasHeight(_ note: StickyNote) -> Double {
        let ys = note.strokes.flatMap { s in ((try? StrokeBlob.decode(s.stroke).points) ?? []).map(\.y) }
        return canvasHeight(maxY: ys.max())
    }

    /// The accessibility label: «Nota adhesiva: <first words>» / «Nota adhesiva manuscrita».
    public static func accessibilityLabel(_ note: StickyNote) -> String {
        let t = TextKey.collapse(note.text)
        if t.isEmpty { return note.strokes.isEmpty ? "Nota adhesiva" : "Nota adhesiva manuscrita" }
        return "Nota adhesiva: " + Format.ellipsize(t, 40)
    }
}
