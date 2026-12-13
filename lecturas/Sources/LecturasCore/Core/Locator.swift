import Foundation
import LibretaCore

/// A reading position (docs/SPEC.md «Data model» Locators): `progress.locator_json`, `bookmarks.locator_json`,
/// `sheets.ref_json`.
///
/// - PDF: `{"kind":"pdf","page":132}` (1-based physical page) plus `"y"` (0…1, the top of the viewport within the
///   page in continuous mode).
/// - EPUB: `{"kind":"epub","spine":4,"path":[1,0,3],"offset":15,"progression":0.4132}`: `spine` = 0-based index among
///   the linear spine items; `path` = 0-based indexes of element children from `<body>` down to the deepest element
///   containing the position (D26); `offset` = UTF-16 offset into that element's `textContent`; `progression` = the
///   global position 0…1.
public enum Locator: Hashable, Sendable {
    case pdf(page: Int, y: Double?)
    case epub(spine: Int, path: [Int], offset: Int, progression: Double)

    /// Deepest `path` accepted (the XML reader's depth limit).
    public static let maxPathDepth = 256

    public init(json: JSONValue) throws {
        let f = try JSONFields(json, "localizador")
        switch try f.string("kind") {
        case "pdf":
            self = .pdf(page: try f.int("page", in: 1...10_000), y: try f.optionalDouble("y", in: 0...1))
        case "epub":
            self = .epub(spine: try f.int("spine", in: 0...100_000),
                         path: try f.intArray("path", in: 0...1_000_000, maxCount: Self.maxPathDepth),
                         offset: try f.int("offset", in: 0...Int(Int32.max)),
                         progression: try f.double("progression", in: 0...1))
        default:
            throw f.fail("kind", "debe ser «pdf» o «epub»")
        }
    }

    public init(jsonText: String) throws { try self.init(json: try JSONValue.parse(jsonText)) }

    public var json: JSONValue {
        switch self {
        case .pdf(let page, let y):
            var o: [String: JSONValue] = ["kind": .string("pdf"), "page": .int(page)]
            if let y { o["y"] = .number(y) }
            return .object(o)
        case .epub(let spine, let path, let offset, let progression):
            return .object(["kind": .string("epub"), "spine": .int(spine), "path": .array(path.map(JSONValue.int)),
                            "offset": .int(offset), "progression": .number(progression)])
        }
    }

    public var jsonText: String { CanonicalJSON.string(json) }

    /// Ordering inside a book (`position` columns): the page (PDF) or progression × 1e6 (EPUB).
    public var position: Double {
        switch self {
        case .pdf(let page, _): return Double(page)
        case .epub(_, _, _, let progression): return progression * 1_000_000
        }
    }

    /// The PDF page, nil for EPUB.
    public var page: Int? {
        if case .pdf(let page, _) = self { return page }
        return nil
    }

    public var isPDF: Bool { page != nil }
}
