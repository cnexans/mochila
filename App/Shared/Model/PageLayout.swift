import CoreGraphics
import Foundation
import LibretaCore

/// Vertical continuous layout of a notebook's pages (docs/SPEC.md "UI": pages stacked, gap 16 pt), in document
/// points at zoom 1. Pages are centered horizontally in a column as wide as the widest page plus the margins.
struct PageLayout: Equatable {
    static let gap: Double = 16
    static let margin: Double = 24

    private(set) var frames: [CGRect] = []
    private(set) var size: CGSize = .zero

    init() {}

    init(sizes: [Size]) {
        let width = (sizes.map(\.width).max() ?? 595.28) + 2 * Self.margin
        var y = Self.margin
        frames.reserveCapacity(sizes.count)
        for s in sizes {
            frames.append(CGRect(x: (width - s.width) / 2, y: y, width: s.width, height: s.height))
            y += s.height + Self.gap
        }
        size = CGSize(width: width, height: max(y - Self.gap + Self.margin, 2 * Self.margin))
    }

    var count: Int { frames.count }

    func frame(_ index: Int) -> CGRect? { frames.indices.contains(index) ? frames[index] : nil }

    /// Index of the page containing `point`, or nil when it falls between pages or outside.
    func pageIndex(at point: CGPoint) -> Int? {
        let i = nearestIndex(y: point.y)
        guard let i, frames[i].contains(point) else { return nil }
        return i
    }

    /// The page whose vertical span (extended to the middle of the gaps) contains `y`.
    func nearestIndex(y: Double) -> Int? {
        guard !frames.isEmpty else { return nil }
        var lo = 0, hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].maxY + Self.gap / 2 < y { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Indices of the pages intersecting `rect` (binary search; O(log n + k)).
    func visibleIndices(in rect: CGRect) -> Range<Int> {
        guard !frames.isEmpty, var first = nearestIndex(y: rect.minY) else { return 0..<0 }
        if frames[first].maxY < rect.minY { first += 1 }
        guard first < frames.count, frames[first].minY <= rect.maxY else { return first..<first }
        var last = first
        while last + 1 < frames.count, frames[last + 1].minY <= rect.maxY { last += 1 }
        return first..<(last + 1)
    }

    /// The page that holds most of `rect` (the «Página n de N» indicator), nil without pages.
    func dominantIndex(in rect: CGRect) -> Int? {
        let range = visibleIndices(in: rect)
        guard !range.isEmpty else { return nearestIndex(y: rect.midY) }
        return range.max { a, b in
            frames[a].intersection(rect).height < frames[b].intersection(rect).height
        }
    }

    /// Converts a document point to page coordinates of page `index`.
    func pagePoint(_ point: CGPoint, page index: Int) -> Point {
        let f = frames[index]
        return Point(Double(point.x - f.minX), Double(point.y - f.minY))
    }

    func documentPoint(_ p: Point, page index: Int) -> CGPoint {
        let f = frames[index]
        return CGPoint(x: f.minX + p.x, y: f.minY + p.y)
    }
}

/// Zoom limits and steps (docs/SPEC.md: 25–800 %, ⌘+ / ⌘− / ⌘0, fit width / page).
enum ZoomSteps {
    static let minimum = 0.25
    static let maximum = 8.0
    static let steps: [Double] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5, 6, 8]

    static func clamp(_ z: Double) -> Double { min(max(z, minimum), maximum) }

    static func zoomIn(from z: Double) -> Double { steps.first { $0 > z + 0.001 } ?? maximum }
    static func zoomOut(from z: Double) -> Double { steps.last { $0 < z - 0.001 } ?? minimum }

    /// «120 %».
    static func label(_ z: Double) -> String { "\(Int((z * 100).rounded())) %" }

    /// Zoom that fits `pageWidth` (+ margins) in `viewWidth`.
    static func fitWidth(pageWidth: Double, viewWidth: Double) -> Double {
        clamp((viewWidth - 2 * PageLayout.margin) / max(pageWidth, 1))
    }

    static func fitPage(pageSize: Size, viewSize: CGSize) -> Double {
        let w = (Double(viewSize.width) - 2 * PageLayout.margin) / max(pageSize.width, 1)
        let h = (Double(viewSize.height) - 2 * PageLayout.margin) / max(pageSize.height, 1)
        return clamp(min(w, h))
    }
}
