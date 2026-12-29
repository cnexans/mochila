import Foundation
import LibretaCore

/// The «Estante» view (docs/SPEC.md «Library UI» Estante): generated spines and the arrangement of a shelf section in
/// rows, computed entirely in the core so that every platform draws the same shelf. All numbers are whole points (dp
/// on Android); the same input gives the same output in Swift and Kotlin (pinned by `conformance/pure/shelf.json`).
public enum ShelfLayout {
    /// What the layout needs to know about a book.
    public struct Book: Hashable, Sendable {
        public var id: String
        public var title: String
        public var pageCount: Int
        /// `#RRGGBB` of the cover shown (`Book.coverColor`).
        public var coverColor: String

        public init(id: String, title: String, pageCount: Int, coverColor: String) {
            self.id = id
            self.title = title
            self.pageCount = pageCount
            self.coverColor = coverColor
        }
    }

    public enum Placement: String, Hashable, Sendable, CaseIterable {
        /// Upright, spine out.
        case standing
        /// The last upright book of a row, drawn rotated `leanDegrees` clockwise around its bottom-left corner.
        case leaning
        /// Lying flat in a pile, spine out (its title reads horizontally).
        case stacked
        /// Cover out, at the right end of the row.
        case faceOut
    }

    /// Sizes of a shelf: regular (Mac, iPad, wide windows) or compact (phones and narrow windows).
    public struct Metrics: Hashable, Sendable {
        public var scale: Double
        /// Width of a cover shown face out (its height is 1.5 times that).
        public var faceWidth: Double

        public init(scale: Double, faceWidth: Double) {
            self.scale = scale
            self.faceWidth = faceWidth
        }

        public static let regular = Metrics(scale: 1, faceWidth: 122)
        public static let compact = Metrics(scale: 0.86, faceWidth: 104)

        /// The metrics for a shelf `width` points wide: compact below 600.
        public static func forWidth(_ width: Double) -> Metrics { width >= 600 ? .regular : .compact }

        /// Space between the row's edges and its first and last book.
        public var padding: Double { ShelfLayout.whole(16 * scale) }
        /// Height of a cover shown face out.
        public var faceHeight: Double { ShelfLayout.whole(faceWidth * 1.5) }
        /// Height of the tallest thing a row holds (a face-out cover or the tallest spine): what the platform
        /// reserves above the board.
        public var rowHeight: Double { max(faceHeight, ShelfLayout.whole(184 * scale)) }
    }

    /// A generated spine: how thick and tall a book stands, and its colors.
    public struct Spine: Hashable, Sendable {
        public var thickness: Double
        public var height: Double
        /// Decoration: 0 none, 1 a light band at both ends, 2 a dark band at the top.
        public var band: Int
        public var background: String
        public var ink: String
        /// Whether the spine is thick enough to carry the author under the title.
        public var showsAuthor: Bool
    }

    /// One book placed on a row. `x` grows to the right from the row's left edge and `y` is the distance from the
    /// board up to the item's bottom edge (0 except in a pile). `width` × `height` is the box as drawn: a standing or
    /// leaning spine is thin and tall, a stacked one wide and low, a face-out cover 2:3.
    public struct Item: Hashable, Sendable {
        public var bookId: String
        public var placement: Placement
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public var band: Int
        public var background: String
        public var ink: String
        public var showsAuthor: Bool
    }

    public struct Row: Hashable, Sendable {
        /// Left to right: the upright books, then the pile (bottom to top), then the face-out covers.
        public var items: [Item]
    }

    // MARK: Constants

    public static let leanDegrees: Double = 7
    static let gap: Double = 2
    static let faceGap: Double = 12
    static let pileSize = 3
    static let fallbackColor = "#7A6C5D"
    static let darkInk = "#2A2418"
    static let lightInk = "#FFFFFF"

    /// Rounds half up (the values here are never negative): the same result as Kotlin's `floor(x + 0.5)`.
    static func whole(_ v: Double) -> Double { (v + 0.5).rounded(.down) }

    static func hash(_ title: String) -> UInt32 { CoverPalette.fnv1a(TextKey.coverTitleKey(title)) }

    // MARK: Spines

    /// `#RRGGBB` in upper case, or the fallback (Topo) when `hex` is not a color.
    public static func background(_ hex: String) -> String {
        var s = Substring(hex)
        if s.hasPrefix("#") { s = s.dropFirst() }
        // Hex digits only: `UInt32(_:radix:)` alone would also take a sign.
        guard s.utf8.count == 6, s.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102) }),
              let v = UInt32(s, radix: 16) else { return fallbackColor }
        return "#" + hexByte(v >> 16) + hexByte(v >> 8) + hexByte(v)
    }

    private static func hexByte(_ v: UInt32) -> String {
        let digits = Array("0123456789ABCDEF")
        return String([digits[Int((v >> 4) & 0xF)], digits[Int(v & 0xF)]])
    }

    /// The text color over `background`: dark on light colors (integer luma ≥ 150 of 255), else white.
    public static func ink(on background: String) -> String {
        let v = UInt32(background.dropFirst(), radix: 16) ?? 0
        let luma = (299 * ((v >> 16) & 0xFF) + 587 * ((v >> 8) & 0xFF) + 114 * (v & 0xFF)) / 1000
        return luma >= 150 ? darkInk : lightInk
    }

    /// The spine of a book. Thickness follows the page count (22 pt up to 133 pages, 60 pt from 978); the height
    /// (160, 172 or 184 pt) and the band come from the hash of the title that also picks the automatic cover color.
    public static func spine(title: String, pageCount: Int, coverColor: String, scale: Double = 1) -> Spine {
        let h = hash(title)
        let thickness = whole(min(60, max(22, 16 + 0.045 * Double(max(0, pageCount)))) * scale)
        let bg = background(coverColor)
        return Spine(thickness: thickness, height: whole((160 + 12 * Double((h >> 8) % 3)) * scale), band: Int((h >> 12) % 3),
                     background: bg, ink: ink(on: bg), showsAuthor: thickness >= whole(30 * scale))
    }

    // MARK: Rows

    /// How many covers a row shows face out: by the room between the paddings, one more on a featured shelf
    /// («Leyendo») while they take at most 66 % of it.
    static func facesPerRow(inner: Double, metrics: Metrics, featured: Bool) -> Int {
        let base = inner >= 900 ? 3 : inner >= 520 ? 2 : inner >= 300 ? 1 : 0
        guard featured else { return base }
        let more = Double(base + 1) * metrics.faceWidth + Double(base) * faceGap
        return more <= inner * 0.66 ? base + 1 : base
    }

    /// Arranges `books` (in the order the library sorted them) in rows `width` points wide. Each row takes, in order:
    /// its face-out covers (the first books left), a pile of three lying flat (rows at least 700 pt wide between the
    /// paddings with nine or more books left, when the hash of the next title is even) and as many upright spines as
    /// fit; the last upright book leans when the row has four or more. Every book is placed exactly once.
    public static func rows(_ books: [Book], width: Double, metrics: Metrics, featured: Bool = false) -> [Row] {
        let s = metrics.scale
        let pad = metrics.padding
        let inner = max(width - 2 * pad, 0)
        let perRow = facesPerRow(inner: inner, metrics: metrics, featured: featured)
        let faceHeight = metrics.faceHeight
        let pileWidth = whole(176 * s)
        let leanReserve = whole(26 * s)
        var rows: [Row] = []
        var next = 0
        while next < books.count {
            let faces = Array(books[next..<min(books.count, next + perRow)])
            next += faces.count
            var pile: [Book] = []
            if inner >= 700, books.count - next >= pileSize + 6, hash(books[next].title) % 2 == 0 {
                pile = Array(books[next..<next + pileSize])
                next += pileSize
            }
            let facesWidth = faces.isEmpty ? 0 : Double(faces.count) * metrics.faceWidth + Double(faces.count - 1) * faceGap
            var budget = inner - leanReserve
            if !faces.isEmpty { budget -= facesWidth + 18 }
            if !pile.isEmpty { budget -= pileWidth + 6 + 16 }

            var items: [Item] = []
            var x = pad
            var used = 0.0
            var standing = 0
            while next < books.count {
                let b = books[next]
                let sp = spine(title: b.title, pageCount: b.pageCount, coverColor: b.coverColor, scale: s)
                let need = sp.thickness + (standing > 0 ? gap : 0)
                // A row always holds at least one book, however narrow.
                let forced = standing == 0 && faces.isEmpty && pile.isEmpty
                if used + need > budget && !forced { break }
                x += standing > 0 ? gap : 0
                items.append(Item(bookId: b.id, placement: .standing, x: x, y: 0, width: sp.thickness, height: sp.height,
                                  band: sp.band, background: sp.background, ink: sp.ink, showsAuthor: sp.showsAuthor))
                x += sp.thickness
                used += need
                standing += 1
                next += 1
            }
            if standing >= 4 {
                items[items.count - 1].placement = .leaning
                x += leanReserve
            }
            if !pile.isEmpty {
                let left = x + (standing > 0 ? 16 : 0)
                var y = 0.0
                for (j, b) in pile.enumerated() {
                    let sp = spine(title: b.title, pageCount: b.pageCount, coverColor: b.coverColor, scale: s)
                    let h = whole(min(34, max(22, 14 + 0.022 * Double(max(0, b.pageCount)))) * s)
                    items.append(Item(bookId: b.id, placement: .stacked, x: left + Double(6 * (j % 2)), y: y,
                                      width: whole((176 - 14 * Double(j)) * s), height: h, band: sp.band,
                                      background: sp.background, ink: sp.ink, showsAuthor: false))
                    y += h
                }
            }
            var fx = pad + inner - facesWidth
            for b in faces {
                let bg = background(b.coverColor)
                items.append(Item(bookId: b.id, placement: .faceOut, x: fx, y: 0, width: metrics.faceWidth, height: faceHeight,
                                  band: 0, background: bg, ink: ink(on: bg), showsAuthor: true))
                fx += metrics.faceWidth + faceGap
            }
            rows.append(Row(items: items))
        }
        return rows
    }
}

// MARK: Conformance form

extension ShelfLayout.Spine {
    public var json: JSONValue {
        .object(["thickness": .number(thickness), "height": .number(height), "band": .int(band),
                 "background": .string(background), "ink": .string(ink), "author": .bool(showsAuthor)])
    }
}

extension ShelfLayout.Item {
    public var json: JSONValue {
        .object(["book": .string(bookId), "placement": .string(placement.rawValue), "x": .number(x), "y": .number(y),
                 "width": .number(width), "height": .number(height), "band": .int(band),
                 "background": .string(background), "ink": .string(ink), "author": .bool(showsAuthor)])
    }
}

extension ShelfLayout.Row {
    public var json: JSONValue { .array(items.map(\.json)) }
}
