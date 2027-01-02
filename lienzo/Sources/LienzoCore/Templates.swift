import Foundation

// The template bank (docs/SPEC.md «Templates»): ready-made boards in Spanish and English, generated from `templates/`
// by scripts/generate-templates.py. A template is a `.lienzo` archive; using one imports it, so what lands on the board
// are ordinary cards, columns, connections and sub-boards, in the caller's write (one batch, one undo).

/// Languages the bank is written in.
public enum TemplateLanguage: String, CaseIterable, Codable, Sendable {
    case es, en
}

public struct LocalizedText: Hashable, Sendable {
    public let es: String
    public let en: String

    public init(_ es: String, _ en: String) {
        self.es = es; self.en = en
    }

    public subscript(language: TemplateLanguage) -> String { language == .es ? es : en }
}

public struct TemplateCategory: Hashable, Identifiable, Sendable {
    public let id: String
    public let title: LocalizedText
}

public struct TemplatePreset: Hashable, Identifiable, Sendable {
    public let id: String
    public let category: String
    /// Offered first, on an empty board.
    public let featured: Bool
    public let title: LocalizedText
    public let summary: LocalizedText
    let keywords: LocalizedText
    /// The `.lienzo` archive (compact JSON) in each language.
    let archive: LocalizedText
}

/// One card of a template's picture, in the unit square of its bounding box.
public struct TemplatePreviewShape: Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let w: Double
    public let h: Double
    public let kind: ItemKind
    public let look: String?
    public let color: ItemColor?
    /// In a column: drawn inside it.
    public let inColumn: Bool
}

public struct TemplatePreview: Hashable, Sendable {
    /// Width / height of the whole template.
    public let aspect: Double
    public let shapes: [TemplatePreviewShape]
}

/// Where a template goes: onto a board that exists, or onto a new one.
public enum TemplateTarget: Hashable, Sendable {
    case board(String)
    case new(title: String? = nil, parentId: String? = nil)
}

public struct TemplateUse: Hashable, Sendable {
    public let templateId: String
    /// The board that got the cards (the new one, or the target).
    public let boardId: String
    public let createdBoard: Bool
    public let result: ArchiveImportResult
}

public enum Templates {
    public static var all: [TemplatePreset] { generatedTemplates }

    /// Categories that have templates, in catalogue order.
    public static var categories: [TemplateCategory] {
        let used = Set(generatedTemplates.map(\.category))
        return generatedTemplateCategories.filter { used.contains($0.id) }
    }

    public static var featured: [TemplatePreset] { generatedTemplates.filter(\.featured) }

    public static func inCategory(_ categoryId: String) -> [TemplatePreset] { generatedTemplates.filter { $0.category == categoryId } }

    public static func named(_ id: String) -> TemplatePreset? { generatedTemplates.first { $0.id == id } }

    public static func required(_ id: String) throws -> TemplatePreset {
        guard let t = named(id) else { throw LienzoError.notFound("template", id) }
        return t
    }

    /// Templates whose title, summary, keywords, id or category contain every word of `query`, in either language
    /// (case and accents ignored); an empty query gives them all.
    public static func search(_ query: String) -> [TemplatePreset] {
        func folded(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
        let words = folded(query).split(whereSeparator: \.isWhitespace)
        let categories = Dictionary(uniqueKeysWithValues: generatedTemplateCategories.map { ($0.id, $0) })
        return generatedTemplates.filter { t in
            let c = categories[t.category]
            let parts = [t.id] + TemplateLanguage.allCases.flatMap { l in [t.title[l], t.summary[l], t.keywords[l], c?.title[l] ?? ""] }
            let text = folded(parts.joined(separator: " "))
            return words.allSatisfy { text.contains($0) }
        }
    }

    /// The template's archive in `language`.
    public static func archive(_ id: String, _ language: TemplateLanguage) throws -> LienzoArchive {
        try LienzoArchive.decode(Data(required(id).archive[language].utf8))
    }

    /// What the template's own board looks like, for a small picture of it.
    public static func preview(_ id: String) throws -> TemplatePreview {
        let archive = try archive(id, .es)
        let items = archive.items.filter { $0.boardId == archive.root }
        let frames = Geometry.frames(of: items)
        guard let box = Rect.boundingBox(Array(frames.values)), box.w > 0, box.h > 0 else { return TemplatePreview(aspect: 1, shapes: []) }
        var shapes: [TemplatePreviewShape] = []
        func add(_ i: Item, _ r: Rect, _ inColumn: Bool) {
            shapes.append(TemplatePreviewShape(x: (r.x - box.x) / box.w, y: (r.y - box.y) / box.h, w: r.w / box.w, h: r.h / box.h,
                                               kind: i.kind, look: i.content.look, color: i.color, inColumn: inColumn))
        }
        // Archive order: the same picture on every platform.
        for i in items {
            guard let r = frames[i.id] else { continue }
            add(i, r, false)
            guard i.kind == .column else { continue }
            let children = items.filter { $0.parentItemId == i.id }.sorted { $0.sortIndex < $1.sortIndex }
            let byId = Dictionary(children.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for p in Geometry.columnChildPositions(column: i, children: children) {
                guard let child = byId[p.id] else { continue }
                add(child, Rect(x: p.x, y: p.y, w: max(40, i.w - Geometry.columnInset * 2), h: Geometry.childHeight(child, in: i)), true)
            }
        }
        return TemplatePreview(aspect: box.w / box.h, shapes: shapes)
    }
}

public extension Writer {
    /// Puts a template on a board, below what the board holds, or on a new board (titled as the template unless a
    /// title is given). Everything is written in this writer's batch.
    @discardableResult
    func useTemplate(_ id: String, language: TemplateLanguage, target: TemplateTarget) throws -> TemplateUse {
        var archive = try Templates.archive(id, language)
        switch target {
        case .board(let boardId):
            let result = try importArchive(archive, parentId: nil, into: boardId)
            return TemplateUse(templateId: id, boardId: boardId, createdBoard: false, result: result)
        case .new(let title, let parentId):
            if let title {
                let valid = try Self.validateTitle(title)
                archive.boards = archive.boards.map { b in
                    var b = b
                    if b.id == archive.root { b.title = valid }
                    return b
                }
            }
            let result = try importArchive(archive, parentId: parentId)
            return TemplateUse(templateId: id, boardId: result.rootBoardId, createdBoard: true, result: result)
        }
    }
}
