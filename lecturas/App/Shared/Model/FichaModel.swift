import Foundation
import LecturasCore
import LibretaCore

/// Editing state of one ficha (docs/SPEC.md «Library UI» Ficha, mockup Ficha): the fields as typed, the category,
/// the tag tokens with autocomplete, validation messages and the «Se guardará como …» preview.
@MainActor
final class FichaModel: ObservableObject {
    let library: Library
    @Published private(set) var book: Book
    @Published var title: String
    @Published var author: String
    @Published var year: String
    @Published var publisher: String
    @Published var isbn: String
    @Published var language: String
    @Published var categoryId: String
    @Published var tags: [String]
    @Published var tagInput = ""
    @Published var error: String?
    @Published var warning: String?

    init(library: Library, book: Book) {
        self.library = library
        self.book = book
        title = book.title
        author = book.author
        year = book.year.map(String.init) ?? ""
        publisher = book.publisher
        isbn = book.isbn
        language = book.language
        categoryId = book.category.id
        tags = book.tags
    }

    func refresh() {
        if let b = try? library.book(id: book.id) { book = b }
    }

    /// Year field: «» → nil; else a number (validation of the range is the core's).
    var parsedYear: Int?? {
        let t = year.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return .some(nil) }
        if let v = Int(t) { return .some(v) }
        return nil
    }

    /// «Nilsson, Riedel - Circuitos eléctricos (2015).pdf» while editing.
    var saveAsName: String {
        let y = (parsedYear ?? nil) ?? nil
        return FileNaming.name(author: author, title: title.isEmpty ? MetadataRules.untitled : title, year: y,
                               ext: book.format.fileExtension)
    }

    var isDirty: Bool {
        title != book.title || author != book.author || year != (book.year.map(String.init) ?? "") || publisher != book.publisher
            || isbn != book.isbn || language != book.language || categoryId != book.category.id || tags != book.tags
    }

    // MARK: Tags

    /// Existing tags whose key starts with what is typed (with counts); «Crear «Parc»» when nothing matches.
    var suggestions: [TagCount] {
        let t = tagInput.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return [] }
        let have = Set(tags.map(TagRules.key))
        return ((try? library.tagSuggestions(prefix: t, limit: 8)) ?? []).filter { !have.contains(TagRules.key($0.tag.name)) }
    }

    var canCreateTyped: Bool {
        let t = TagRules.clean(tagInput)
        guard !t.isEmpty else { return false }
        // «Crear «Parc»» only when nothing matches (an existing tag with that key, or with that prefix, is offered instead).
        return suggestions.isEmpty && (try? library.findTag(t)) == nil && !tags.contains { TagRules.key($0) == TagRules.key(t) }
    }

    /// ⏎ or «,» commits what is typed (an existing tag with the same key is reused: its spelling wins).
    func commitTag(_ name: String? = nil) {
        let raw = name ?? tagInput
        let parts = raw.split(separator: ",").map { TagRules.clean(String($0)) }.filter { !$0.isEmpty }
        for p in parts {
            let existing = (try? library.findTag(p)) ?? nil
            let shown = existing?.name ?? p
            if !tags.contains(where: { TagRules.key($0) == TagRules.key(shown) }) { tags.append(shown) }
        }
        tagInput = ""
    }

    func removeTag(_ name: String) { tags.removeAll { TagRules.key($0) == TagRules.key(name) } }

    // MARK: Saving

    /// Saves every changed field (one edit: validation, ISBN warning, rename of the stored file).
    @discardableResult
    func save() -> Bool {
        error = nil
        warning = nil
        if !tagInput.trimmingCharacters(in: .whitespaces).isEmpty { commitTag() }
        guard let y = parsedYear else {
            error = "El año tiene que ser un número entre 1000 y 2999"
            return false
        }
        var e = BookEdit()
        if title != book.title { e.title = title }
        if author != book.author { e.author = author }
        if y != book.year { e.year = .some(y) }
        if publisher != book.publisher { e.publisher = publisher }
        if isbn != book.isbn { e.isbn = isbn }
        if language != book.language { e.language = language }
        if categoryId != book.category.id { e.category = categoryId }
        let oldKeys = Set(book.tags.map(TagRules.key)), newKeys = Set(tags.map(TagRules.key))
        e.addTags = tags.filter { !oldKeys.contains(TagRules.key($0)) }
        e.removeTags = book.tags.filter { !newKeys.contains(TagRules.key($0)) }
        do {
            let r = try library.edit(book.id, e)
            book = r.book
            title = r.book.title; author = r.book.author; year = r.book.year.map(String.init) ?? ""
            publisher = r.book.publisher; isbn = r.book.isbn; language = r.book.language
            categoryId = r.book.category.id; tags = r.book.tags
            warning = r.warnings.first
            return true
        } catch {
            self.error = UserFacing.message(error)
            return false
        }
    }

    func revert() {
        title = book.title; author = book.author; year = book.year.map(String.init) ?? ""; publisher = book.publisher
        isbn = book.isbn; language = book.language; categoryId = book.category.id; tags = book.tags; tagInput = ""
        error = nil; warning = nil
    }

    // MARK: Facts

    /// «864 páginas · Índice: 18 capítulos · Texto: indexando… 41 %».
    func facts(indexing: (Int, Int)?) -> [String] {
        var out: [String] = []
        if book.format == .pdf {
            out.append("\(Format.number(book.pageCount)) \(book.pageCount == 1 ? "página" : "páginas")")
        } else {
            if let c = book.chapterCount { out.append("Capítulos: \(Format.number(c))") }
            out.append("≈ \(Format.number(book.pageCount)) p.")
        }
        if book.format == .epub, book.tocCount > 0, book.tocCount == book.chapterCount {
            // The same count twice read like a mistake (review round 3): one line says both.
            out[0] = "Capítulos: \(Format.number(book.tocCount)) (en el índice)"
        } else {
            out.append(book.tocCount > 0 ? "Índice: \(Format.number(book.tocCount)) \(book.tocCount == 1 ? "entrada" : "capítulos")" : "Sin índice")
        }
        switch book.textState {
        case .done: out.append("Texto: indexado")
        case .none: out.append("Sin texto (escaneado)")
        case .failed: out.append("Texto: falló · \(book.textError ?? "")")
        case .pending: out.append("Texto: en espera")
        case .indexing:
            if let (d, t) = indexing, t > 0 { out.append("Texto: indexando… \(Int(Double(d) / Double(t) * 100)) %") } else {
                let pct = book.pageCount > 0 ? Int(Double(book.textUnitsDone) / Double(max(book.pageCount, 1)) * 100) : 0
                out.append("Texto: indexando… \(min(pct, 99)) %")
            }
        }
        return out
    }

    var coverMissingText: String { book.format == .pdf ? "El PDF no trae portada" : "El EPUB no trae portada" }
}
