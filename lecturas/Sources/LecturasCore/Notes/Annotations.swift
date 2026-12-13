import Foundation
@_spi(Lecturas) import LibretaCore

/// The four highlight / sticky colors (docs/SPEC.md «Tools»).
public enum AnnotationColor: String, Hashable, Sendable, CaseIterable {
    case yellow, green, blue, pink
}

/// `bookmarks` row.
public struct Bookmark: Hashable, Sendable {
    public var id: String
    public var bookId: String
    public var locator: Locator
    public var position: Double
    public var name: String
    public var createdAt: Int64
    public var updatedAt: Int64

    /// `.lecturas` / CLI form.
    public var json: JSONValue {
        .object(["id": .string(id), "locator": locator.json, "position": .number(position), "name": .string(name),
                 "createdAt": .int64(createdAt), "updatedAt": .int64(updatedAt)])
    }
}

/// `highlights` row.
public struct Highlight: Hashable, Sendable {
    public var id: String
    public var bookId: String
    public var anchor: HighlightAnchor
    public var position: Double
    public var color: AnnotationColor
    public var text: String
    public var note: String
    public var createdAt: Int64
    public var updatedAt: Int64

    public var json: JSONValue {
        .object(["id": .string(id), "anchor": anchor.json, "position": .number(position), "color": .string(color.rawValue),
                 "text": .string(text), "note": .string(note), "createdAt": .int64(createdAt), "updatedAt": .int64(updatedAt)])
    }
}

/// `marker_strokes` row: `anchor` and `style` as stored JSON, `stroke` the LibretaCore LBS1 blob.
public struct MarkerStroke: Hashable, Sendable {
    public var id: String
    public var bookId: String
    public var anchor: JSONValue
    public var position: Double
    public var style: JSONValue
    public var stroke: Data
    public var createdAt: Int64
    public var updatedAt: Int64

    public var json: JSONValue {
        .object(["id": .string(id), "anchor": anchor, "position": .number(position), "style": style,
                 "stroke": .string(stroke.base64EncodedString()), "createdAt": .int64(createdAt), "updatedAt": .int64(updatedAt)])
    }
}

/// `sticky_notes` row with its ink (`sticky_strokes`).
public struct StickyNote: Hashable, Sendable {
    public struct Stroke: Hashable, Sendable {
        public var id: String
        public var z: Int
        public var style: JSONValue
        public var stroke: Data
    }

    public var id: String
    public var bookId: String
    public var anchor: JSONValue
    public var position: Double
    public var color: AnnotationColor
    public var text: String
    public var strokes: [Stroke]
    public var createdAt: Int64
    public var updatedAt: Int64

    public var json: JSONValue {
        .object(["id": .string(id), "anchor": anchor, "position": .number(position), "color": .string(color.rawValue),
                 "text": .string(text),
                 "strokes": .array(strokes.map { .object(["z": .int($0.z), "style": $0.style, "stroke": .string($0.stroke.base64EncodedString())]) }),
                 "createdAt": .int64(createdAt), "updatedAt": .int64(updatedAt)])
    }
}

/// Send state of a sheet (docs/SPEC.md «Notes» All notes).
public enum SheetSendState: String, Hashable, Sendable {
    case never, sent, changed
}

/// `sheets` row: a page of the book's notes notebook (LibretaCore page id) with its reference.
public struct Sheet: Hashable, Sendable {
    public var pageId: String
    public var bookId: String
    /// `{"kind":"pdf","page"}` / `{"kind":"epub","spine","chapter"}` or nil.
    public var ref: JSONValue?
    public var refLabel: String
    public var position: Double
    public var createdAt: Int64
    public var calcoOffset: (dx: Double, dy: Double) { (calcoDX, calcoDY) }
    public var calcoDX: Double
    public var calcoDY: Double

    public var json: JSONValue {
        .object(["pageId": .string(pageId), "ref": ref ?? .null, "refLabel": .string(refLabel), "position": .number(position),
                 "createdAt": .int64(createdAt)])
    }
}

// MARK: Read side (implemented: `show` and `.lecturas` need it)

extension Library {
    static func position(_ r: SQLRow) -> Double { r.double("position") ?? 0 }

    /// Sort used everywhere annotations are listed and exported: (position, createdAt, id).
    static func annotationOrder(_ a: (Double, Int64, String), _ b: (Double, Int64, String)) -> Bool {
        if a.0 != b.0 { return a.0 < b.0 }
        if a.1 != b.1 { return a.1 < b.1 }
        return a.2.utf16.lexicographicallyPrecedes(b.2.utf16)
    }

    public func bookmarks(bookId: String) throws -> [Bookmark] {
        try db.query("SELECT * FROM bookmarks WHERE book_id = ?", [bookId]).compactMap { r -> Bookmark? in
            guard let loc = r.string("locator_json").flatMap({ try? Locator(jsonText: $0) }) else { return nil }
            return Bookmark(id: r.string("id") ?? "", bookId: bookId, locator: loc, position: Self.position(r), name: r.string("name") ?? "",
                            createdAt: r.int64("created_at") ?? 0, updatedAt: r.int64("updated_at") ?? 0)
        }.sorted { Self.annotationOrder(($0.position, $0.createdAt, $0.id), ($1.position, $1.createdAt, $1.id)) }
    }

    public func highlights(bookId: String) throws -> [Highlight] {
        try db.query("SELECT * FROM highlights WHERE book_id = ?", [bookId]).compactMap { r -> Highlight? in
            guard let anchor = r.string("anchor_json").flatMap({ try? JSONValue.parse($0) }).flatMap({ try? HighlightAnchor(json: $0) }),
                  let color = AnnotationColor(rawValue: r.string("color") ?? "") else { return nil }
            return Highlight(id: r.string("id") ?? "", bookId: bookId, anchor: anchor, position: Self.position(r), color: color,
                             text: r.string("text") ?? "", note: r.string("note") ?? "", createdAt: r.int64("created_at") ?? 0,
                             updatedAt: r.int64("updated_at") ?? 0)
        }.sorted { Self.annotationOrder(($0.position, $0.createdAt, $0.id), ($1.position, $1.createdAt, $1.id)) }
    }

    public func markerStrokeCount(bookId: String) throws -> Int {
        try db.scalarInt("SELECT COUNT(*) FROM marker_strokes WHERE book_id = ?", [bookId]) ?? 0
    }

    public func markerStrokes(bookId: String) throws -> [MarkerStroke] {
        try db.query("SELECT * FROM marker_strokes WHERE book_id = ?", [bookId]).compactMap { r -> MarkerStroke? in
            guard let anchor = r.string("anchor_json").flatMap({ try? JSONValue.parse($0) }),
                  let style = r.string("data_json").flatMap({ try? JSONValue.parse($0) }) else { return nil }
            return MarkerStroke(id: r.string("id") ?? "", bookId: bookId, anchor: anchor, position: Self.position(r), style: style,
                                stroke: r.blob("stroke_blob") ?? Data(), createdAt: r.int64("created_at") ?? 0,
                                updatedAt: r.int64("updated_at") ?? 0)
        }.sorted { Self.annotationOrder(($0.position, $0.createdAt, $0.id), ($1.position, $1.createdAt, $1.id)) }
    }

    public func stickyNotes(bookId: String) throws -> [StickyNote] {
        try db.query("SELECT * FROM sticky_notes WHERE book_id = ?", [bookId]).compactMap { r -> StickyNote? in
            guard let anchor = r.string("anchor_json").flatMap({ try? JSONValue.parse($0) }),
                  let color = AnnotationColor(rawValue: r.string("color") ?? "") else { return nil }
            let id = r.string("id") ?? ""
            let strokes = try db.query("SELECT * FROM sticky_strokes WHERE note_id = ? ORDER BY z, id", [id]).compactMap { s -> StickyNote.Stroke? in
                guard let style = s.string("data_json").flatMap({ try? JSONValue.parse($0) }) else { return nil }
                return StickyNote.Stroke(id: s.string("id") ?? "", z: s.int("z") ?? 0, style: style, stroke: s.blob("stroke_blob") ?? Data())
            }
            return StickyNote(id: id, bookId: bookId, anchor: anchor, position: Self.position(r), color: color, text: r.string("text") ?? "",
                              strokes: strokes, createdAt: r.int64("created_at") ?? 0, updatedAt: r.int64("updated_at") ?? 0)
        }.sorted { Self.annotationOrder(($0.position, $0.createdAt, $0.id), ($1.position, $1.createdAt, $1.id)) }
    }

    /// Live sheets (not deleted), in (position, createdAt, pageId) order.
    public func sheets(bookId: String) throws -> [Sheet] {
        try db.query("SELECT * FROM sheets WHERE book_id = ? AND deleted_at IS NULL", [bookId]).map { r in
            Sheet(pageId: r.string("page_id") ?? "", bookId: bookId, ref: r.string("ref_json").flatMap { try? JSONValue.parse($0) },
                  refLabel: r.string("ref_label") ?? "", position: Self.position(r), createdAt: r.int64("created_at") ?? 0,
                  calcoDX: r.double("calco_dx") ?? 0, calcoDY: r.double("calco_dy") ?? 0)
        }.sorted { Self.annotationOrder(($0.position, $0.createdAt, $0.pageId), ($1.position, $1.createdAt, $1.pageId)) }
    }
}
