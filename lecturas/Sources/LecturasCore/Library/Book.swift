import Foundation
@_spi(Lecturas) import LibretaCore

public enum BookFormat: String, Hashable, Sendable, CaseIterable {
    case pdf, epub

    public var fileExtension: String { rawValue }
}

/// Text indexing state of a book (docs/SPEC.md «Import pipeline» step 7).
public enum TextState: String, Hashable, Sendable, CaseIterable {
    case pending, indexing, done, none, failed
}

/// Length buckets (docs/SPEC.md «Length»; pinned by `pure/length.json`): Corto < 100, Medio 100–300, Largo > 300.
public enum LengthBucket: String, Hashable, Sendable, CaseIterable {
    case corto, medio, largo

    public init(pages: Int) {
        if pages < 100 { self = .corto } else if pages <= 300 { self = .medio } else { self = .largo }
    }

    /// «Corto», «Medio», «Largo».
    public var label: String {
        switch self {
        case .corto: return "Corto"
        case .medio: return "Medio"
        case .largo: return "Largo"
        }
    }

    /// The selected chip: «Corto · <100 p.», «Medio · 100–300 p.», «Largo · 300+ p.».
    public var selectedLabel: String {
        switch self {
        case .corto: return "Corto · <100 p."
        case .medio: return "Medio · 100–300 p."
        case .largo: return "Largo · 300+ p."
        }
    }
}

/// `books.cover_json` (docs/SPEC.md «Data model»): what is shown (`mode`), where `covers/<id>.jpg` came from
/// (`source`, nil when the book has no cover image, then `mode` is always `generated`), the PDF page for `pdf-page`,
/// the palette color (nil = automatic, from the title) and whether the generated cover shows the author.
public struct BookCover: Hashable, Sendable {
    public enum Mode: String, Hashable, Sendable { case book, generated }
    public enum Source: String, Hashable, Sendable { case epub, pdfPage = "pdf-page", image }

    public var mode: Mode
    public var source: Source?
    public var page: Int?
    public var color: String?
    public var showAuthor: Bool

    public init(mode: Mode, source: Source?, page: Int? = nil, color: String? = nil, showAuthor: Bool = true) {
        self.mode = source == nil ? .generated : mode
        self.source = source
        self.page = source == .pdfPage ? page : nil
        self.color = color
        self.showAuthor = showAuthor
    }

    /// A book without a cover image.
    public static let generated = BookCover(mode: .generated, source: nil)

    public init(json: JSONValue) throws {
        let f = try JSONFields(json, "portada")
        guard let mode = Mode(rawValue: try f.string("mode")) else { throw f.fail("mode", "debe ser «book» o «generated»") }
        var source: Source?
        if let s = try f.optionalString("source") {
            guard let v = Source(rawValue: s) else { throw f.fail("source", "debe ser «epub», «pdf-page» o «image»") }
            source = v
        }
        let color = try f.optionalString("color")
        if let color, CoverPalette.entry(id: color) == nil { throw f.fail("color", "no es un color de la paleta") }
        self.init(mode: mode, source: source, page: try f.optionalInt("page", in: 1...10_000), color: color,
                  showAuthor: try f.bool("showAuthor", default: true))
    }

    public var json: JSONValue {
        .object(["mode": .string(mode.rawValue), "source": .optionalString(source?.rawValue), "page": .optionalInt(page),
                 "color": .optionalString(color), "showAuthor": .bool(showAuthor)])
    }
}

/// Reading progress of a book (docs/SPEC.md «Reader» Progress, D21).
public struct BookProgress: Hashable, Sendable {
    public var locator: Locator
    /// 0…1.
    public var fraction: Double
    /// PDF page (1-based), nil for EPUB.
    public var page: Int?
    /// EPUB chapter label, nil for PDF.
    public var chapter: String?
    public var updatedAt: Int64
    /// Set when the book was finished (D21); nil = not finished.
    public var finishedAt: Int64?

    public var finished: Bool { finishedAt != nil }
}

/// One book of the library, as listings and the ficha show it.
public struct Book: Hashable, Sendable {
    public var id: String
    public var sha256: String
    public var format: BookFormat
    /// Name of the stored copy inside `books/`.
    public var fileName: String
    /// File name it was loaded from (no directory).
    public var originalName: String
    public var byteSize: Int64
    public var title: String
    public var author: String
    public var year: Int?
    public var publisher: String
    public var isbn: String
    public var language: String
    public var category: Category
    /// Tag names in book order.
    public var tags: [String]
    /// PDF pages; EPUB: the estimate ⌈letters ÷ 1800⌉.
    public var pageCount: Int
    /// EPUB chapters (top-level TOC entries, else linear spine items), nil for PDF.
    public var chapterCount: Int?
    public var tocCount: Int
    /// PDF page-label ranges (A6, D20) as stored, nil when the book has none.
    public var pageLabels: JSONValue?
    public var cover: BookCover
    /// `#RRGGBB` of the cover shown (the Focus tint derives from it).
    public var coverColor: String
    public var textState: TextState
    public var textUnitsDone: Int
    public var textError: String?
    public var titleKey: String
    public var authorKey: String
    public var addedAt: Int64
    public var updatedAt: Int64
    public var openedAt: Int64?
    /// Set while a deletion can still be undone (D16); listings never show such books.
    public var deletedAt: Int64?
    public var progress: BookProgress?

    public var length: LengthBucket { LengthBucket(pages: pageCount) }


    /// The CLI's `Book` object (docs/SPEC.md «CLI»): keys sorted, timestamps in ms.
    public var json: JSONValue {
        var progressJSON: JSONValue = .null
        if let p = progress {
            var o: [String: JSONValue] = ["fraction": .number(p.fraction), "page": .optionalInt(p.page),
                                          "chapter": .optionalString(p.chapter), "finished": .bool(p.finished)]
            if let page = p.page { o["pageLabel"] = .string(PageLabels.label(pageLabels, page: page)) }
            progressJSON = .object(o)
        }
        return .object([
            "id": .string(id), "title": .string(title), "author": .string(author), "year": .optionalInt(year),
            "publisher": .string(publisher), "isbn": .string(isbn), "language": .string(language),
            "format": .string(format.rawValue), "category": category.refJSON, "tags": .array(tags.map(JSONValue.string)),
            "pages": .int(pageCount), "chapters": .optionalInt(chapterCount), "toc": .int(tocCount),
            "length": .string(length.rawValue), "fileName": .string(fileName), "originalName": .string(originalName),
            "sha256": .string(sha256), "bytes": .int64(byteSize), "addedAt": .int64(addedAt), "updatedAt": .int64(updatedAt),
            "openedAt": .optionalInt64(openedAt), "progress": progressJSON, "cover": cover.json,
            "coverColor": .string(coverColor), "text": .string(textState.rawValue),
        ])
    }
}

extension Book {
    /// SELECT list joining what a `Book` needs (categories `c`, files `f`, progress `p`).
    static let selectSQL = """
        SELECT b.*, f.format AS f_format, f.file_name AS f_file_name, f.byte_size AS f_byte_size,
               c.id AS c_id, c.name AS c_name, c.builtin AS c_builtin, c.sort_key AS c_sort_key,
               c.created_at AS c_created_at, c.updated_at AS c_updated_at,
               p.locator_json AS p_locator, p.fraction AS p_fraction, p.page AS p_page, p.chapter AS p_chapter,
               p.updated_at AS p_updated_at, p.finished_at AS p_finished_at
        FROM books b
        JOIN files f ON f.sha256 = b.file_sha256
        JOIN categories c ON c.id = b.category_id
        LEFT JOIN progress p ON p.book_id = b.id
        """

    init(row r: SQLRow, tags: [String]) {
        let category = Category(id: r.string("c_id") ?? "", name: r.string("c_name") ?? "", builtin: r.string("c_builtin"),
                                sortKey: r.string("c_sort_key") ?? "a0", createdAt: r.int64("c_created_at") ?? 0,
                                updatedAt: r.int64("c_updated_at") ?? 0)
        var progress: BookProgress?
        if let text = r.string("p_locator"), let loc = try? Locator(jsonText: text) {
            progress = BookProgress(locator: loc, fraction: r.double("p_fraction") ?? 0, page: r.int("p_page"),
                                    chapter: r.string("p_chapter"), updatedAt: r.int64("p_updated_at") ?? 0,
                                    finishedAt: r.int64("p_finished_at"))
        }
        let cover = (r.string("cover_json").flatMap { try? JSONValue.parse($0) }).flatMap { try? BookCover(json: $0) } ?? .generated
        self.init(id: r.string("id") ?? "", sha256: r.string("file_sha256") ?? "",
                  format: BookFormat(rawValue: r.string("f_format") ?? "pdf") ?? .pdf,
                  fileName: r.string("f_file_name") ?? "", originalName: r.string("original_name") ?? "",
                  byteSize: r.int64("f_byte_size") ?? 0, title: r.string("title") ?? "", author: r.string("author") ?? "",
                  year: r.int("year"), publisher: r.string("publisher") ?? "", isbn: r.string("isbn") ?? "",
                  language: r.string("language") ?? "", category: category, tags: tags, pageCount: r.int("page_count") ?? 0,
                  chapterCount: r.int("chapter_count"), tocCount: r.int("toc_count") ?? 0,
                  pageLabels: r.string("page_labels_json").flatMap { try? JSONValue.parse($0) },
                  cover: cover, coverColor: r.string("cover_color") ?? "#3A3A3C",
                  textState: TextState(rawValue: r.string("text_state") ?? "pending") ?? .pending,
                  textUnitsDone: r.int("text_units_done") ?? 0, textError: r.string("text_error"),
                  titleKey: r.string("title_key") ?? "", authorKey: r.string("author_key") ?? "",
                  addedAt: r.int64("added_at") ?? 0, updatedAt: r.int64("updated_at") ?? 0, openedAt: r.int64("opened_at"),
                  deletedAt: r.int64("deleted_at"), progress: progress)
    }
}
