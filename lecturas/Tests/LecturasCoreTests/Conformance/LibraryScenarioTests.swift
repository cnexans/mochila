import XCTest
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// Library scenarios (`conformance/scenarios/*.json`, written by `scripts/corpus/make-scenarios.py`): steps run on a
/// fresh library and the normalized output of each step is pinned (ids → `@idN` in order of first appearance, times →
/// `@t`, paths → file names, image-cover colours → `@color`). The Kotlin `LibraryScenarioTest` runs the same files.
/// `LECTURAS_RECORD=1 swift test --filter LibraryScenarioTests` records missing / changed outputs.
final class LibraryScenarioTests: XCTestCase {
    static let names = ["import", "naming", "tags", "categories", "filters", "search", "indexing", "cli_refs"]

    func testScenarios() throws {
        for name in Self.names { try run(name) }
    }

    func run(_ name: String) throws {
        let url = ConformanceTests.root.appendingPathComponent("scenarios/\(name).json")
        guard var steps = try JSONValue.parse(try Data(contentsOf: url)).objectValue?["steps"]?.arrayValue else {
            return XCTFail("\(name): sin steps")
        }
        let t = try TempLibrary()
        var ids: [String: String] = [:]
        var changed = false
        for i in steps.indices {
            guard var step = steps[i].objectValue, let action = step["do"] else { continue }
            let got = Self.normalize(Self.perform(t.library, action), ids: &ids)
            // Byte comparison: Swift's String equality ignores NFC / NFD differences, the Kotlin runner does not.
            if step["out"].map({ Array(CanonicalJSON.string($0).utf8) }) != Array(CanonicalJSON.string(got).utf8) {
                if ConformanceTests.recording { step["out"] = got; steps[i] = .object(step); changed = true }
                else { XCTFail("scenarios/\(name).json paso \(i) \(CanonicalJSON.string(action)): esperado \(step["out"].map(CanonicalJSON.string) ?? "—"), obtenido \(CanonicalJSON.string(got))") }
            }
        }
        if changed {
            let lines = steps.map { "  " + CanonicalJSON.string($0) }
            try Data(("{\"steps\": [\n" + lines.joined(separator: ",\n") + "\n]}\n").utf8).write(to: url)
        }
    }

    static func normalize(_ v: JSONValue, ids: inout [String: String]) -> JSONValue {
        switch v {
        case .object(let o):
            let imageCover = o["cover"]?.objectValue?["mode"]?.stringValue == "book"
            var out: [String: JSONValue] = [:]
            for k in o.keys.sorted() {
                let value = o[k]!
                if (k.hasSuffix("At") || k == "at"), value.intValue != nil || value.doubleValue != nil { out[k] = .string("@t") }
                else if k == "path", let s = value.stringValue { out[k] = .string((s as NSString).lastPathComponent.precomposedStringWithCanonicalMapping) }
                else if imageCover && k == "coverColor" { out[k] = .string("@color") }
                else { out[k] = normalize(value, ids: &ids) }
            }
            return .object(out)
        case .array(let a):
            return .array(a.map { normalize($0, ids: &ids) })
        case .string(let s):
            guard s.count == 16, s.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) }) else { return v }
            if let n = ids[s] { return .string(n) }
            let n = "@id\(ids.count + 1)"
            ids[s] = n
            return .string(n)
        default:
            return v
        }
    }

    static func perform(_ library: Library, _ action: JSONValue) -> JSONValue {
        func f(_ k: String) -> JSONValue? { action.objectValue?[k] }
        func strings(_ k: String) -> [String] { f(k)?.arrayValue?.compactMap(\.stringValue) ?? [] }
        func bookId(_ title: String) throws -> String {
            let deleted = try library.pendingDeletions().compactMap { try library.book(id: $0) }
            guard let b = (try library.books() + deleted).first(where: { $0.title == title }) else {
                throw LibretaError(.notFound, "No hay ningún libro «\(title)»")
            }
            return b.id
        }
        func filter() throws -> BookFilter {
            BookFilter(categoryIds: Set(try strings("categories").map { try library.requireCategory($0).id }),
                       lengths: Set(strings("lengths").compactMap(LengthBucket.init(rawValue:))), tags: strings("tags"))
        }
        func booksJSON(_ books: [Book]) -> JSONValue { .object(["books": .array(books.map(\.json))]) }
        func tagsJSON() throws -> JSONValue { .array(try library.tags().map(\.json)) }
        func categoriesJSON() throws -> JSONValue { .array(try library.categories().map(\.json)) }
        do {
            switch f("op")?.stringValue ?? "" {
            case "import":
                var options = ImportOptions(tags: strings("tags"), minimumFreeBytes: 0)
                if let c = f("category")?.stringValue { options.categoryId = try library.requireCategory(c).id }
                let paths = strings("files").map { ConformanceTests.root.appendingPathComponent($0) }
                return .object(["results": .array(Importer.run(library, paths: paths, options: options).map(\.json))])
            case "index":
                let done = try Indexer(library: library, owner: "scenario").runAll()
                return .object(["indexed": .int(done.count), "books": booksJSON(try library.books(sort: .titulo))["books"]!])
            case "list":
                let sort = try f("sort")?.stringValue.map { s in
                    guard let v = BookSort(rawValue: s) else { throw LibretaError(.invalid, "orden") }
                    return v
                } ?? .default
                return booksJSON(try library.books(filter: try filter(), sort: sort, reverse: f("reverse")?.boolValue ?? false,
                                                   limit: f("limit")?.intValue))
            case "search":
                let book = try f("book")?.stringValue.map(bookId)
                return try Search.run(library, query: f("q")?.stringValue ?? "", filter: try filter(), bookId: book).json
            case "facets":
                let c = try library.facetCounts(filter: try filter())
                let names = Dictionary(uniqueKeysWithValues: try library.categories().map { ($0.category.id, $0.category.name) })
                return .object([
                    "categories": .array(c.categories.map { (names[$0.key] ?? $0.key, $0.value) }.sorted { $0.0 < $1.0 }
                        .map { .object(["name": .string($0.0), "books": .int($0.1)]) }),
                    "lengths": .object(Dictionary(uniqueKeysWithValues: c.lengths.map { ($0.key.rawValue, JSONValue.int($0.value)) })),
                    "tags": .object(c.tags.mapValues { .int($0) }),
                ])
            case "edit":
                var e = BookEdit(title: f("title")?.stringValue, author: f("author")?.stringValue, publisher: f("publisher")?.stringValue,
                                 isbn: f("isbn")?.stringValue, language: f("language")?.stringValue, category: f("category")?.stringValue,
                                 addTags: strings("addTags"), removeTags: strings("removeTags"))
                if let y = f("year")?.intValue { e.year = .some(y) }
                if f("clearYear")?.boolValue == true { e.year = .some(nil) }
                let r = try library.edit(try bookId(f("book")?.stringValue ?? ""), e)
                return .object(["book": r.book.json, "renamedFrom": r.renamedFrom.map(JSONValue.string) ?? .null,
                                "warnings": .array(r.warnings.map(JSONValue.string))])
            case "apply":
                let books = try library.apply(bookIds: try strings("books").map(bookId), category: f("category")?.stringValue,
                                              addTags: strings("addTags"), removeTags: strings("removeTags"))
                return booksJSON(books)
            case "delete":
                try library.markDeleted(try strings("books").map(bookId))
                return .object(["pending": .int(try library.pendingDeletions().count)])
            case "restore":
                try library.restore(try strings("books").map(bookId))
                return .object(["pending": .int(try library.pendingDeletions().count)])
            case "purge":
                try library.purgeDeleted()
                return .object(["books": .int(try library.bookCount())])
            case "ref":
                // `BookRef.resolve` (the CLI's <libro>): `q`, or the id of the book titled `idOf` (its first `prefix`
                // characters when given).
                var q = f("q")?.stringValue ?? ""
                if let title = f("idOf")?.stringValue {
                    let id = try bookId(title)
                    q = f("prefix")?.intValue.map { String(id.prefix($0)) } ?? id
                }
                do {
                    let b = try BookRef.resolve(library, q)
                    return .object(["book": .object(["id": .string(b.id), "title": .string(b.title)])])
                } catch let e as LibretaError {
                    // A random id inside the message reads «@ref».
                    let message = f("idOf") == nil ? e.message : e.message.replacingOccurrences(of: "«\(q)»", with: "«@ref»")
                    return .object(["error": .string(e.code.rawValue), "message": .string(message)])
                }
            case "tags": return .object(["tags": try tagsJSON()])
            case "tag.create":
                _ = try library.createTag(f("name")?.stringValue ?? "")
                return .object(["tags": try tagsJSON()])
            case "tag.rename":
                _ = try library.renameTag(f("from")?.stringValue ?? "", to: f("to")?.stringValue ?? "", merge: f("merge")?.boolValue ?? false)
                return .object(["tags": try tagsJSON()])
            case "tag.delete":
                let d = try library.deleteTag(f("name")?.stringValue ?? "")
                return .object(["deleted": d.json, "tags": try tagsJSON()])
            case "tag.deleteUnused":
                return .object(["deleted": .int(try library.deleteUnusedTags()), "tags": try tagsJSON()])
            case "categories": return .object(["categories": try categoriesJSON()])
            case "category.create":
                _ = try library.createCategory(f("name")?.stringValue ?? "")
                return .object(["categories": try categoriesJSON()])
            case "category.rename":
                _ = try library.renameCategory(f("from")?.stringValue ?? "", to: f("to")?.stringValue ?? "")
                return .object(["categories": try categoriesJSON()])
            case "category.delete":
                let d = try library.deleteCategory(f("name")?.stringValue ?? "")
                return .object(["moved": .int(d.moved), "categories": try categoriesJSON()])
            case let op:
                return .object(["error": .string("unknown op \(op)")])
            }
        } catch { return ConformanceTests.err(error) }
    }
}
