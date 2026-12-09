import Foundation

// Rows of the library (docs/SPEC.md "Data model"). Timestamps are milliseconds since the Unix epoch (UTC).

/// A folder of the library (nested via `parentId`).
public struct Folder: Hashable, Sendable, Identifiable {
    public var id: String
    public var parentId: String?
    public var title: String
    public var sortKey: String
    public var createdAt: Int64
    public var updatedAt: Int64
    /// Set when in the trash (Papelera).
    public var deletedAt: Int64?

    public init(id: String, parentId: String?, title: String, sortKey: String, createdAt: Int64, updatedAt: Int64,
                deletedAt: Int64? = nil) {
        self.id = id; self.parentId = parentId; self.title = title; self.sortKey = sortKey
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.deletedAt = deletedAt
    }

    public var json: JSONValue {
        .object(["id": .string(id), "parentId": parentId.map(JSONValue.string) ?? .null, "title": .string(title),
                 "sortKey": .string(sortKey), "createdAt": .int64(createdAt), "updatedAt": .int64(updatedAt),
                 "deletedAt": deletedAt.map(JSONValue.int64) ?? .null])
    }
}

/// A notebook (libreta).
public struct Notebook: Hashable, Sendable, Identifiable {
    public var id: String
    public var folderId: String?
    public var title: String
    public var cover: CoverSpec
    /// Paper of new pages.
    public var defaultPaper: PaperSpec
    public var favorite: Bool
    public var sortKey: String
    public var createdAt: Int64
    /// Bumped by every change to the notebook, its pages or elements ("modified" sort).
    public var updatedAt: Int64
    /// Last time it was opened in the editor ("Recientes").
    public var openedAt: Int64?
    public var deletedAt: Int64?
    /// Page the editor shows when reopening.
    public var lastPageId: String?

    public init(id: String, folderId: String?, title: String, cover: CoverSpec, defaultPaper: PaperSpec, favorite: Bool,
                sortKey: String, createdAt: Int64, updatedAt: Int64, openedAt: Int64?, deletedAt: Int64?, lastPageId: String?) {
        self.id = id; self.folderId = folderId; self.title = title; self.cover = cover; self.defaultPaper = defaultPaper
        self.favorite = favorite; self.sortKey = sortKey; self.createdAt = createdAt; self.updatedAt = updatedAt
        self.openedAt = openedAt; self.deletedAt = deletedAt; self.lastPageId = lastPageId
    }

    public var json: JSONValue {
        .object(["id": .string(id), "folderId": folderId.map(JSONValue.string) ?? .null, "title": .string(title),
                 "cover": cover.json, "defaultPaper": defaultPaper.json, "favorite": .bool(favorite),
                 "sortKey": .string(sortKey), "createdAt": .int64(createdAt), "updatedAt": .int64(updatedAt),
                 "openedAt": openedAt.map(JSONValue.int64) ?? .null, "deletedAt": deletedAt.map(JSONValue.int64) ?? .null,
                 "lastPageId": lastPageId.map(JSONValue.string) ?? .null])
    }
}

/// A page of a notebook.
public struct Page: Hashable, Sendable, Identifiable {
    public var id: String
    public var notebookId: String
    public var sortKey: String
    public var paper: PaperSpec
    public var background: PageBackground
    public var bookmarked: Bool
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(id: String, notebookId: String, sortKey: String, paper: PaperSpec, background: PageBackground = .none,
                bookmarked: Bool = false, createdAt: Int64, updatedAt: Int64, deletedAt: Int64? = nil) {
        self.id = id; self.notebookId = notebookId; self.sortKey = sortKey; self.paper = paper; self.background = background
        self.bookmarked = bookmarked; self.createdAt = createdAt; self.updatedAt = updatedAt; self.deletedAt = deletedAt
    }

    /// Row snapshot (operation log, CLI). Same keys as the `.libreta` page object plus `notebookId`/`deletedAt`.
    public var json: JSONValue {
        .object(["id": .string(id), "notebookId": .string(notebookId), "sortKey": .string(sortKey),
                 "paper": paper.json, "background": background.json, "bookmarked": .bool(bookmarked),
                 "createdAt": .int64(createdAt), "updatedAt": .int64(updatedAt),
                 "deletedAt": deletedAt.map(JSONValue.int64) ?? .null])
    }

    init(json: JSONValue?) throws {
        let r = try JSONReader(json, "página")
        self.init(id: try r.string("id"), notebookId: try r.string("notebookId"), sortKey: try r.string("sortKey"),
                  paper: try PaperSpec(json: r.value("paper")), background: try PageBackground(json: r.value("background")),
                  bookmarked: try r.bool("bookmarked", default: false), createdAt: try r.int64("createdAt"),
                  updatedAt: try r.int64("updatedAt"), deletedAt: try r.optionalInt64("deletedAt"))
    }
}

/// An element of a page: stroke, text box or image.
public struct Element: Hashable, Sendable, Identifiable {
    public var id: String
    public var pageId: String
    /// Stacking order within the page (sort key; larger = on top).
    public var zKey: String
    public var content: ElementContent
    /// Hit-testing / culling box (`min_x…max_y`), maintained by the store from `content`.
    public var bounds: Rect
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: String, pageId: String, zKey: String, content: ElementContent, bounds: Rect, createdAt: Int64, updatedAt: Int64) {
        self.id = id; self.pageId = pageId; self.zKey = zKey; self.content = content; self.bounds = bounds
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    public var kind: ElementKind { content.kind }

    /// Decoded stroke points (strokes only; empty otherwise).
    public func strokePoints() throws -> [StrokePoint] {
        guard let blob = content.strokeBlob else { return [] }
        return try StrokeBlob.decode(blob).points
    }

    /// Row snapshot: `{id, pageId, kind, zKey, data, stroke?(base64), createdAt, updatedAt}` (operation log, CLI;
    /// the `.libreta` element object has the same keys).
    public var json: JSONValue {
        var o: [String: JSONValue] = ["id": .string(id), "pageId": .string(pageId), "kind": .string(kind.rawValue),
                                      "zKey": .string(zKey), "data": content.dataJSON,
                                      "createdAt": .int64(createdAt), "updatedAt": .int64(updatedAt)]
        if let b = content.strokeBlob { o["stroke"] = .string(b.base64EncodedString()) }
        return .object(o)
    }

    init(json: JSONValue?) throws {
        let r = try JSONReader(json, "elemento")
        let kind = try r.enumValue("kind", ElementKind.self)
        var blob: Data?
        if kind == .stroke {
            let b64 = try r.string("stroke")
            guard Base64Text.isCanonical(b64), let d = Data(base64Encoded: b64) else { throw r.fail("stroke", "no es base64 válido") }
            blob = d
        }
        let content = try ElementContent(kind: kind, data: r.value("data"), strokeBlob: blob)
        self.init(id: try r.string("id"), pageId: try r.string("pageId"), zKey: try r.string("zKey"), content: content,
                  bounds: try content.bounds(), createdAt: try r.int64("createdAt"), updatedAt: try r.int64("updatedAt"))
    }
}

/// A stored file (image, PDF), deduplicated by sha256. Bytes under `assets/<aa>/<sha256>`.
public struct Asset: Hashable, Sendable, Identifiable {
    /// sha256 hex of the bytes.
    public var id: String
    public var mime: String
    public var byteSize: Int
    /// Pixel size (images; orientation applied).
    public var width: Int?
    public var height: Int?
    /// Page count (PDFs).
    public var pageCount: Int?
    public var createdAt: Int64

    public init(id: String, mime: String, byteSize: Int, width: Int?, height: Int?, pageCount: Int?, createdAt: Int64) {
        self.id = id; self.mime = mime; self.byteSize = byteSize; self.width = width; self.height = height
        self.pageCount = pageCount; self.createdAt = createdAt
    }

    public var json: JSONValue {
        .object(["id": .string(id), "mime": .string(mime), "byteSize": .int(byteSize),
                 "width": width.map(JSONValue.int) ?? .null, "height": height.map(JSONValue.int) ?? .null,
                 "pageCount": pageCount.map(JSONValue.int) ?? .null, "createdAt": .int64(createdAt)])
    }
}

/// Base64 accepted in `.libreta` files and row snapshots, identical on Swift and Kotlin: standard alphabet, length a
/// multiple of 4, `=` padding only at the end (at most two).
public enum Base64Text {
    public static func isCanonical(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard bytes.count % 4 == 0 else { return false }
        var padding = 0
        for b in bytes {
            if b == UInt8(ascii: "=") {
                padding += 1
                if padding > 2 { return false }
            } else if padding > 0 || !isAlphabet(b) {
                return false
            }
        }
        return true
    }

    static func isAlphabet(_ b: UInt8) -> Bool {
        (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 43 || b == 47
    }
}

/// Library sort orders (docs/SPEC.md "UI": modified, created, name).
public enum NotebookSort: String, CaseIterable, Sendable {
    /// Most recently modified first.
    case modified
    /// Most recently created first.
    case created
    /// By title (case- and accent-insensitive, Spanish collation), then id.
    case name
    /// Manual order (`sortKey`).
    case manual
}

/// Notebook list filters of the library sidebar.
public enum NotebookFilter: Hashable, Sendable {
    /// Every notebook not in the trash.
    case all
    /// Notebooks directly in a folder (nil = library root).
    case folder(String?)
    case favorites
    /// Opened at least once, most recently opened first (sort ignored).
    case recent(limit: Int)
    /// In the trash, most recently deleted first (sort ignored).
    case trash
}

/// A notebook as listed in the library: the row plus page count and first page (cover previews).
public struct NotebookSummary: Hashable, Sendable {
    public var notebook: Notebook
    public var pageCount: Int
    public var firstPage: Page?
}
