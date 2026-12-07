import Foundation

/// Axis-aligned rectangle in board coordinates (origin top-left, y grows downward).
public struct Rect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    public var maxX: Double { x + w }
    public var maxY: Double { y + h }

    /// Grows the rect by `d` on every side.
    public func inset(by d: Double) -> Rect { Rect(x: x - d, y: y - d, w: w + 2 * d, h: h + 2 * d) }

    /// Strict overlap (touching edges do not intersect).
    public func intersects(_ o: Rect) -> Bool {
        x < o.maxX && o.x < maxX && y < o.maxY && o.y < maxY
    }

    public func union(_ o: Rect) -> Rect {
        let nx = min(x, o.x), ny = min(y, o.y)
        return Rect(x: nx, y: ny, w: max(maxX, o.maxX) - nx, h: max(maxY, o.maxY) - ny)
    }

    public static func boundingBox(_ rects: [Rect]) -> Rect? {
        guard var r = rects.first else { return nil }
        for o in rects.dropFirst() { r = r.union(o) }
        return r
    }
}

/// Where to place a new or moved card.
public enum Placement: Hashable, Sendable {
    /// First free slot of the board grid (see `Geometry.findSlot`).
    case auto
    /// Exact position.
    case at(x: Double, y: Double)
    /// Next to another card with a 60 px gap, avoiding overlap.
    case near(itemId: String, direction: PlacementDirection)
}

public enum PlacementDirection: String, Codable, CaseIterable, Sendable {
    case right, below
}

/// Layout geometry shared by placement, auto layout and the app.
public enum Geometry {
    /// Gap between a card and the `near` anchor.
    public static let nearGap: Double = 60
    /// Gap between grid cells.
    public static let gridGap: Double = 40
    /// Minimum free padding around existing cards.
    public static let padding: Double = 30
    /// Minimum grid row width.
    public static let minRowWidth: Double = 1400
    /// Column layout constants.
    public static let columnHeader: Double = 44
    public static let columnSpacing: Double = 8
    public static let columnInset: Double = 12
    /// Largest accepted absolute card coordinate. Positions beyond it are rejected (`invalid`) so
    /// placement math stays fast and exact.
    public static let maxCoordinate: Double = 10_000_000
    /// Largest accepted card width/height.
    public static let maxSize: Double = 1_000_000
    /// Largest accepted absolute value of integer fields coming from JSON (`z`, column `index`, …).
    public static let maxIntegerField: Double = 1_000_000_000
    /// Upper bound of grid columns scanned by `findSlot`.
    static let maxGridColumns = 2_000

    /// Throws `invalid` unless `v` is a finite coordinate within ±`maxCoordinate`.
    public static func validateCoordinate(_ v: Double, _ name: String = "coordinate") throws {
        guard v.isFinite, abs(v) <= maxCoordinate else {
            throw LienzoError(.invalid, "\(name) must be a finite number between -\(Int(maxCoordinate)) and \(Int(maxCoordinate)) (got \(v))")
        }
    }

    /// Throws `invalid` unless `v` is a positive finite size up to `maxSize`.
    public static func validateSize(_ v: Double, _ name: String) throws {
        guard v.isFinite, v > 0, v <= maxSize else {
            throw LienzoError(.invalid, "\(name) must be positive and at most \(Int(maxSize)) (got \(v))")
        }
    }

    /// Width of the cards inside a column.
    public static func columnInnerWidth(_ column: Item) -> Double {
        max(40, column.w - columnInset * 2)
    }

    /// Estimated height of a card shown inside `column` (at the column's inner width): images keep
    /// their aspect ratio, other cards use `estimatedHeight`.
    public static func childHeight(_ child: Item, in column: Item) -> Double {
        if child.kind == .image, let h = child.h, child.w > 0 { return h * columnInnerWidth(column) / child.w }
        return child.estimatedHeight
    }

    /// Estimated height of a column holding `children` (ordered).
    public static func columnHeight(_ column: Item, children: [Item]) -> Double {
        if let h = column.h { return h }
        let content = children.reduce(0.0) { $0 + childHeight($1, in: column) + columnSpacing }
        return max(120, columnHeader + content + columnInset)
    }

    /// Estimated frame of each top-level item (items inside columns are excluded; columns include
    /// their children's height). Keyed by item id.
    public static func frames(of items: [Item]) -> [String: Rect] {
        var children: [String: [Item]] = [:]
        for i in items where i.parentItemId != nil {
            children[i.parentItemId!, default: []].append(i)
        }
        var result: [String: Rect] = [:]
        let ids = Set(items.map(\.id))
        for i in items {
            // Items in a (live) column are drawn inside it.
            if let p = i.parentItemId, ids.contains(p) { continue }
            let h: Double = i.kind == .column
                ? columnHeight(i, children: (children[i.id] ?? []).sorted { $0.sortIndex < $1.sortIndex })
                : i.estimatedHeight
            result[i.id] = Rect(x: i.x, y: i.y, w: i.w, h: h)
        }
        return result
    }

    /// Stacked positions of column children (canvas coordinates), in order.
    public static func columnChildPositions(column: Item, children: [Item]) -> [(id: String, x: Double, y: Double)] {
        var y = column.y + columnHeader
        var result: [(String, Double, Double)] = []
        for c in children {
            result.append((c.id, column.x + columnInset, y))
            y += childHeight(c, in: column) + columnSpacing
        }
        return result
    }

    static func overlaps(_ r: Rect, _ occupied: [Rect]) -> Rect? {
        let padded = r.inset(by: padding)
        return occupied.first { padded.intersects($0) }
    }

    /// Finds a position for a `w`×`h` card.
    ///
    /// - With `near`: starts next to the anchor (`right`: anchor.maxX + 60, same y; `below`: same x,
    ///   anchor.maxY + 60) and scans downward (right) or rightward (below) until no existing card is
    ///   within 30 px.
    /// - Otherwise: empty board -> (0,0); else scans a grid row-major starting at the content
    ///   bounding box origin, cell = card size + 40 px, row width = max(1400, bbox width), returning
    ///   the first cell free of overlap (30 px padding).
    public static func findSlot(w: Double, h: Double, occupied: [Rect], near: Rect? = nil,
                                direction: PlacementDirection = .right) -> (x: Double, y: Double) {
        if let a = near {
            var candidate = direction == .right
                ? Rect(x: a.maxX + nearGap, y: a.y, w: w, h: h)
                : Rect(x: a.x, y: a.maxY + nearGap, w: w, h: h)
            for _ in 0..<10_000 {
                guard let hit = overlaps(candidate, occupied) else { return (candidate.x, candidate.y) }
                if direction == .right {
                    candidate.y = max(candidate.y + 1, hit.maxY + padding + 0.5)
                } else {
                    candidate.x = max(candidate.x + 1, hit.maxX + padding + 0.5)
                }
            }
            return (candidate.x, candidate.y)
        }
        guard let bbox = Rect.boundingBox(occupied) else { return (0, 0) }
        let cellW = w + gridGap, cellH = h + gridGap
        let rowWidth = max(minRowWidth, bbox.w)
        // Clamped: a card with extreme coordinates must not make the scan explode (or trap).
        let cols = min(maxGridColumns, max(1, Int(clamping: (rowWidth / cellW).rounded(.down))))
        let below = (bbox.x, bbox.maxY + gridGap + padding)
        // Bounded scan: past this many cells (sparse boards with far-away cards) go below the content.
        var budget = 20_000
        var row = 0
        while true {
            let y = bbox.y + Double(row) * cellH
            for col in 0..<cols {
                let x = bbox.x + Double(col) * cellW
                let r = Rect(x: x, y: y, w: w, h: h)
                if overlaps(r, occupied) == nil { return (x, y) }
                budget -= 1
                if budget <= 0 { return below }
            }
            row += 1
            // Below the bounding box every cell is free; this terminates.
            if y > bbox.maxY + cellH * 2 { return below }
        }
    }
}
