import Foundation
import CoreGraphics
import LibretaCore

/// Where an outline entry goes.
public enum OutlineTarget: Hashable, Sendable {
    /// A PDF page (1-based) and an optional point in page space (points, origin top-left).
    case pdf(page: Int, x: Double?, y: Double?)
    /// An EPUB position.
    case epub(Locator)
}

/// One entry of a book's table of contents (PDF outline or EPUB nav/NCX).
public struct OutlineEntry: Hashable, Sendable {
    public var title: String
    /// nil: «Sin destino» (dimmed).
    public var target: OutlineTarget?
    /// 1 = top level.
    public var level: Int
    public var children: [OutlineEntry]

    public init(title: String, target: OutlineTarget?, level: Int, children: [OutlineEntry] = []) {
        self.title = title; self.target = target; self.level = level; self.children = children
    }
}

/// The Índice panel's data (docs/SPEC.md «Reader» Índice panel, CA6).
public enum BookOutline {
    /// Number of top-level outline entries of a PDF (`books.toc_count`): LibretaCore `PDFOutline.read` (A4), so both
    /// cores count the same entries.
    public static func pdfTopLevelCount(document: CGPDFDocument) -> Int {
        PDFOutline.topLevelCount(document: document)
    }

    /// The whole outline of a book (PDF through A4, EPUB nav/NCX), nested, bounded (10 000 entries, 16 levels).
    public static func read(library: Library, bookId: String) throws -> [OutlineEntry] {
        let book = try library.requireBook(bookId)
        switch book.format {
        case .pdf: return try PDFBook(library: library, bookId: bookId).outline()
        case .epub: return try EPUBBook(library: library, bookId: bookId).outline()
        }
    }

    /// Whether a target is at or before a position: PDF by page (an entry's point inside the page does not count);
    /// EPUB by (spine index, progression).
    static func atOrBefore(_ t: OutlineTarget, _ locator: Locator) -> Bool {
        switch (t, locator) {
        case let (.pdf(page, _, _), .pdf(current, _)): return page <= current
        case let (.epub(.epub(s, _, _, p)), .epub(cs, _, _, cp)): return s < cs || (s == cs && p <= cp)
        default: return false
        }
    }

    /// The current section for a position (docs/SPEC.md «Reader» Índice panel): the last entry in document order
    /// (depth-first, parents before children) whose target is at or before `locator` — so the deepest such entry. The
    /// path of indexes from the top; nil when no entry is at or before it (or none has a target). `maxLevel` limits the
    /// levels considered (D27 uses 2).
    public static func current(_ entries: [OutlineEntry], at locator: Locator, maxLevel: Int = .max) -> [Int]? {
        var best: [Int]?
        func walk(_ list: [OutlineEntry], _ path: [Int], _ level: Int) {
            guard level <= maxLevel else { return }
            for (i, e) in list.enumerated() {
                let p = path + [i]
                if let t = e.target, atOrBefore(t, locator) { best = p }
                walk(e.children, p, level + 1)
            }
        }
        walk(entries, [], 1)
        return best
    }

    /// The entry at a path of `current`.
    public static func entry(_ entries: [OutlineEntry], at path: [Int]) -> OutlineEntry? {
        var list = entries
        var e: OutlineEntry?
        for i in path {
            guard i >= 0, i < list.count else { return nil }
            e = list[i]
            list = list[i].children
        }
        return e
    }

    /// The chapter of a position (D27): the deepest entry within the first two levels at or before it, nil when none.
    public static func chapter(_ entries: [OutlineEntry], at locator: Locator) -> OutlineEntry? {
        current(entries, at: locator, maxLevel: 2).flatMap { entry(entries, at: $0) }
    }

    /// Every entry, depth first (parents before children).
    public static func flatten(_ entries: [OutlineEntry]) -> [OutlineEntry] {
        var out: [OutlineEntry] = []
        func walk(_ l: [OutlineEntry]) { for e in l { out.append(e); walk(e.children) } }
        walk(entries)
        return out
    }
}

extension OutlineTarget {
    public var json: JSONValue {
        switch self {
        case let .pdf(page, x, y):
            var o: [String: JSONValue] = ["kind": .string("pdf"), "page": .int(page)]
            if let x { o["x"] = .number(round2(x)) }
            if let y { o["y"] = .number(round2(y)) }
            return .object(o)
        case .epub(let l): return l.json
        }
    }
}

extension OutlineEntry {
    /// `{"title", "level", "target": {…} | null, "children": […]}` (CLI `show --toc`, conformance).
    public var json: JSONValue {
        .object(["title": .string(title), "level": .int(level), "target": target?.json ?? .null,
                 "children": .array(children.map(\.json))])
    }
}
