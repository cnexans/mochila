import CoreGraphics
import LienzoCore

/// World-space frames of every card of the current board, plus draw order and column membership.
///
/// Built from the board's items and the heights measured by the rendered cards (auto-height notes,
/// links and refs). Columns stack their children (header 44, spacing 8, inset 12 — the same
/// constants as `LienzoCore.Geometry`), so the app and the CLI agree on approximate positions.
struct CanvasLayout {
    /// Frame of every live card, including cards inside columns.
    private(set) var frames: [String: CGRect] = [:]
    /// Back-to-front order: top-level cards by z, each column immediately followed by its children.
    private(set) var drawOrder: [String] = []
    /// Column id of each card inside a column.
    private(set) var columnOf: [String: String] = [:]
    /// Ordered children of each column.
    private(set) var childrenOf: [String: [String]] = [:]
    /// Bounding box of all cards (nil for an empty board).
    private(set) var contentBounds: CGRect?
    /// Rendering groups of the cards (`CardTile`), in no particular order.
    private(set) var tiles: [CardTile] = []

    static let empty = CanvasLayout()

    static let columnHeader = CGFloat(Geometry.columnHeader)
    static let columnSpacing = CGFloat(Geometry.columnSpacing)
    static let columnInset = CGFloat(Geometry.columnInset)
    static let minColumnHeight: CGFloat = 120

    /// Computes the layout. `measured` holds rendered heights (world points) of auto-height cards.
    init(items: [Item], measured: [String: CGFloat]) {
        let ids = Set(items.map(\.id))
        var children: [String: [Item]] = [:]
        var topLevel: [Item] = []
        for item in items {
            if let parent = item.parentItemId, ids.contains(parent) {
                children[parent, default: []].append(item)
            } else {
                topLevel.append(item)
            }
        }
        // `items` arrive ordered by z then creation; keep that order for top-level cards.
        for item in topLevel {
            let width = CGFloat(item.w)
            if item.kind == .column {
                let kids = (children[item.id] ?? []).sorted { ($0.sortIndex, $0.createdAt) < ($1.sortIndex, $1.createdAt) }
                let innerWidth = max(40, width - Self.columnInset * 2)
                var y = CGFloat(item.y) + Self.columnHeader
                var kidIds: [String] = []
                for kid in kids {
                    let h = Self.height(of: kid, width: innerWidth, measured: measured[kid.id])
                    frames[kid.id] = CGRect(x: CGFloat(item.x) + Self.columnInset, y: y, width: innerWidth, height: h)
                    y += h + Self.columnSpacing
                    kidIds.append(kid.id)
                    columnOf[kid.id] = item.id
                }
                let stacked = max(Self.minColumnHeight, y - CGFloat(item.y) + Self.columnInset)
                let height = item.h.map { CGFloat($0) } ?? stacked
                frames[item.id] = CGRect(x: CGFloat(item.x), y: CGFloat(item.y), width: width, height: height)
                childrenOf[item.id] = kidIds
                drawOrder.append(item.id)
                drawOrder.append(contentsOf: kidIds)
            } else {
                let h = Self.height(of: item, width: width, measured: measured[item.id])
                frames[item.id] = CGRect(x: CGFloat(item.x), y: CGFloat(item.y), width: width, height: h)
                drawOrder.append(item.id)
            }
        }
        contentBounds = frames.values.reduce(nil as CGRect?) { acc, r in acc.map { $0.union(r) } ?? r }
        tiles = CardTile.group(drawOrder: drawOrder, frames: frames, columnOf: columnOf)
    }

    private init() {}

    /// Height of a non-column card rendered at `width`.
    static func height(of item: Item, width: CGFloat, measured: CGFloat?) -> CGFloat {
        if let fixed = CardMetrics.fixedHeight(of: item, width: width) { return fixed }
        if let measured, measured > 0 { return measured }
        var sized = item
        sized.w = Double(width)
        return CGFloat(sized.estimatedHeight)
    }

    // MARK: Queries

    func frame(of id: String) -> CGRect? { frames[id] }

    /// Cards (any level) whose frame intersects `rect`, in draw order.
    func ids(intersecting rect: CGRect) -> [String] {
        drawOrder.filter { frames[$0]?.intersects(rect) ?? false }
    }

    /// Ids to render for a visible world rect: every card intersecting it, plus the children of
    /// visible columns. Keeps draw order.
    func visibleIds(in rect: CGRect) -> [String] {
        var result: [String] = []
        result.reserveCapacity(min(drawOrder.count, 256))
        for id in drawOrder {
            guard let f = frames[id] else { continue }
            if let column = columnOf[id] {
                if frames[column]?.intersects(rect) ?? false { result.append(id) }
            } else if f.intersects(rect) {
                result.append(id)
            }
        }
        return result
    }

    /// Tiles with a card intersecting `rect`.
    func tiles(intersecting rect: CGRect) -> [CardTile] {
        tiles.filter { $0.bounds.intersects(rect) }
    }

    /// Topmost card containing `point`, skipping `excluded` ids and cards rejected by `accept`.
    func topmostItem(at point: CGPoint, excluding excluded: Set<String> = [], accept: (String) -> Bool = { _ in true }) -> String? {
        for id in drawOrder.reversed() where !excluded.contains(id) {
            if let column = columnOf[id], excluded.contains(column) { continue }
            guard let f = frames[id], f.contains(point), accept(id) else { continue }
            return id
        }
        return nil
    }

    /// Insertion index inside `columnId` for a card dropped at world `y`, ignoring `excluded` cards.
    func insertionIndex(inColumn columnId: String, atY y: CGFloat, excluding excluded: Set<String>) -> Int {
        let kids = (childrenOf[columnId] ?? []).filter { !excluded.contains($0) }
        var index = 0
        for kid in kids {
            guard let f = frames[kid] else { continue }
            if y > f.midY { index += 1 } else { break }
        }
        return index
    }

    /// World y of the insertion line drawn for `index` in a column (drop indicator).
    func insertionLineY(inColumn columnId: String, index: Int, excluding excluded: Set<String>) -> CGFloat? {
        guard let column = frames[columnId] else { return nil }
        let kids = (childrenOf[columnId] ?? []).filter { !excluded.contains($0) }.compactMap { frames[$0] }
        if kids.isEmpty { return column.minY + Self.columnHeader - Self.columnSpacing / 2 }
        if index < kids.count { return kids[index].minY - Self.columnSpacing / 2 }
        return kids[kids.count - 1].maxY + Self.columnSpacing / 2
    }
}

/// A group of cards rendered as one unit (CA6): the canvas culls whole tiles and, when the culled set
/// changes, SwiftUI only visits the tiles that enter, leave or change, not every card on screen.
///
/// Cards are grouped by where they lie on a fixed world grid (`size`), so tiles keep their identity while
/// panning and zooming. Cards that overlap (with a small margin for shadows and outlines) always share a
/// tile, and so do a column and its cards: drawing tiles in any order then keeps the board's z-order, because
/// cards of different tiles never overlap. A group of overlapping cards belongs to the tile of its first card
/// in draw order.
struct CardTile: Equatable {
    struct Key: Hashable {
        var x: Int
        var y: Int
    }

    /// World size of a grid cell.
    static let size: CGFloat = 512
    /// Cards closer than this are treated as overlapping.
    static let overlapMargin: CGFloat = 8

    var key: Key
    /// Members in draw order (columns followed by their cards).
    var ids: [String]
    /// Union of the members' frames.
    var bounds: CGRect

    static func cell(of point: CGPoint) -> Key {
        Key(x: Int((point.x / size).rounded(.down)), y: Int((point.y / size).rounded(.down)))
    }

    static func group(drawOrder: [String], frames: [String: CGRect], columnOf: [String: String]) -> [CardTile] {
        // Units: top-level cards; a column's cards belong to their column's unit.
        var unitIndex: [String: Int] = [:]
        var unitFrames: [CGRect] = []
        for id in drawOrder {
            guard let frame = frames[id] else { continue }
            if let column = columnOf[id], let unit = unitIndex[column] {
                unitIndex[id] = unit
                unitFrames[unit] = unitFrames[unit].union(frame)
            } else {
                unitIndex[id] = unitFrames.count
                unitFrames.append(frame)
            }
        }
        // Union-find of overlapping units, through a spatial hash on the tile grid.
        var parent = Array(unitFrames.indices)
        func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        var buckets: [Key: [Int]] = [:]
        for (unit, frame) in unitFrames.enumerated() {
            let padded = frame.insetBy(dx: -overlapMargin, dy: -overlapMargin)
            let low = cell(of: padded.origin), high = cell(of: CGPoint(x: padded.maxX, y: padded.maxY))
            for x in low.x...max(low.x, high.x) {
                for y in low.y...max(low.y, high.y) {
                    let key = Key(x: x, y: y)
                    for other in buckets[key, default: []]
                    where unitFrames[other].insetBy(dx: -overlapMargin, dy: -overlapMargin).intersects(padded) {
                        let a = find(unit), b = find(other)
                        // The root is the earliest unit in draw order: it names the group's tile.
                        if a != b { parent[max(a, b)] = min(a, b) }
                    }
                    buckets[key, default: []].append(unit)
                }
            }
        }
        var tiles: [Key: CardTile] = [:]
        var order: [Key] = []
        for id in drawOrder {
            guard let unit = unitIndex[id], let frame = frames[id] else { continue }
            let key = cell(of: unitFrames[find(unit)].origin)
            if var tile = tiles[key] {
                tile.ids.append(id)
                tile.bounds = tile.bounds.union(frame)
                tiles[key] = tile
            } else {
                tiles[key] = CardTile(key: key, ids: [id], bounds: frame)
                order.append(key)
            }
        }
        return order.compactMap { tiles[$0] }
    }
}

/// Size rules shared by the layout and the card views.
enum CardMetrics {
    /// Height of cards whose height does not depend on their rendered content; nil = auto height
    /// (measured after rendering: notes, links, references).
    static func fixedHeight(of item: Item, width: CGFloat) -> CGFloat? {
        // Images keep their aspect ratio when shown narrower (inside a column): same rule as
        // `Geometry.childHeight` in the core.
        if item.kind == .image, let h = item.h, item.w > 0 { return CGFloat(h) * width / CGFloat(item.w) }
        // The stored height of an element is a minimum: it grows when its text does not fit.
        if item.look != nil { return nil }
        if let h = item.h { return CGFloat(h) }
        switch item.kind {
        case .board: return 140
        case .video: return width * 9 / 16 + 56
        case .image: return width * 0.75
        case .note, .link, .ref, .column: return nil
        }
    }

    /// Minimum and maximum card widths for the resize handle.
    static let minWidth: CGFloat = 120
    static let maxWidth: CGFloat = 1600
    /// Smallest side of an element.
    static let minElementSide: CGFloat = 40

    /// Minimum rendered height of an auto-height card.
    static let minAutoHeight: CGFloat = 40
}
