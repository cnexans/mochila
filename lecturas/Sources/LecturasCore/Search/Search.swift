import Foundation
@_spi(Lecturas) import LibretaCore

/// Query terms and FTS5 query text (docs/SPEC.md «Library UI» Search, D15; pinned by `pure/search.json`
/// `search.ftsQuery`).
public enum SearchQueryBuilder {
    /// Terms as the `unicode61` tokenizer sees them: maximal runs of letters, digits and marks, NFC. At most 16 (a
    /// query's cap).
    public static func terms(_ text: String) -> [String] { Array(words(text).prefix(16)) }

    /// Every word of a text as `terms` splits it, uncapped: the words of a stored field when naming the fields a
    /// metadata hit matched (a tag past the 16th word matched in round 4 with no field shown).
    public static func words(_ text: String) -> [String] {
        var out: [String] = []
        var cur = String.UnicodeScalarView()
        for u in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            let p = u.properties
            if p.isAlphabetic || p.numericType != nil || p.generalCategory.isMark {
                cur.append(u)
            } else if !cur.isEmpty {
                out.append(String(cur)); cur = String.UnicodeScalarView()
            }
        }
        if !cur.isEmpty { out.append(String(cur)) }
        return out
    }

    /// A query split by the user's quotes (docs/SPEC.md «Search»: «quotes typed by the user make a phrase»;
    /// Implementation decisions «Quoted phrases»). `"`, `“ ”`, `« »` and `„` open and close a quote; an unclosed
    /// quote is ignored. `terms` = every term in order (at most 16), `phrases` = the quoted groups' terms, `loose` =
    /// the terms outside quotes.
    public struct Parsed: Hashable, Sendable {
        public var terms: [String] = []
        public var phrases: [[String]] = []
        public var loose: [String] = []
    }

    static let quoteMarks: Set<Unicode.Scalar> = ["\"", "\u{201C}", "\u{201D}", "\u{00AB}", "\u{00BB}", "\u{201E}"]

    public static func parse(_ text: String) -> Parsed {
        let scalars = Array(text.precomposedStringWithCanonicalMapping.unicodeScalars)
        let marks = scalars.indices.filter { quoteMarks.contains(scalars[$0]) }
        // Only balanced pairs count: with an odd number of marks the last one is plain punctuation.
        let pairs = marks.count / 2
        var out = Parsed()
        var cursor = 0
        func chunk(_ from: Int, _ to: Int) -> String { String(String.UnicodeScalarView(scalars[from..<to])) }
        for k in 0..<pairs {
            let open = marks[2 * k], close = marks[2 * k + 1]
            out.loose += terms(chunk(cursor, open))
            let p = terms(chunk(open + 1, close))
            if !p.isEmpty { out.phrases.append(p) }
            cursor = close + 1
        }
        out.loose += terms(chunk(cursor, scalars.count))
        // At most 16 terms in all, in query order.
        var budget = 16
        out.phrases = out.phrases.compactMap { p in
            let kept = Array(p.prefix(budget)); budget -= kept.count
            return kept.isEmpty ? nil : kept
        }
        out.loose = Array(out.loose.prefix(budget))
        out.terms = Array(terms(text).prefix(16))
        if out.phrases.isEmpty { out.loose = out.terms }
        return out
    }

    /// With quotes: every quoted phrase exactly (`"t1 t2"`, no prefix on its last term) AND every loose term
    /// (`token`); nil without quotes.
    public static func quoted(_ q: Parsed) -> String? {
        guard !q.phrases.isEmpty else { return nil }
        return (q.phrases.map { "\"\($0.joined(separator: " "))\"" } + q.loose.map(token)).joined(separator: " AND ")
    }

    /// Text search runs when a term has ≥ 3 scalars or a quoted phrase has two or more terms.
    public static func searchesText(_ q: Parsed) -> Bool {
        searchesText(q.terms) || q.phrases.contains { $0.count >= 2 }
    }

    /// Terms of ≥ 3 scalars are prefixes (`"term"*`), shorter ones exact tokens (D15).
    static func token(_ t: String) -> String {
        TextKey.scalarCount(t) >= 3 ? "\"\(t)\"*" : "\"\(t)\""
    }

    /// The all-terms query: every term, AND.
    public static func allTerms(_ terms: [String]) -> String? {
        terms.isEmpty ? nil : terms.map(token).joined(separator: " AND ")
    }

    /// The phrase query (terms in order, the last one a prefix when ≥ 3 scalars); nil for fewer than two terms.
    public static func phrase(_ terms: [String]) -> String? {
        guard terms.count >= 2 else { return nil }
        let last = terms[terms.count - 1]
        let body = terms.joined(separator: " ")
        return TextKey.scalarCount(last) >= 3 ? "\"\(body)\"*" : "\"\(body)\""
    }

    /// The full-text part runs only when a term has ≥ 3 scalars.
    public static func searchesText(_ terms: [String]) -> Bool { terms.contains { TextKey.scalarCount($0) >= 3 } }

    /// Fold used by the ñ post-filter: the tag-key rule (keeps ñ, drops other diacritics, lowercases).
    static func fold(_ s: String) -> String { TagRules.key(s) }

    static func hasEnye(_ t: String) -> Bool { t.contains("ñ") || t.contains("Ñ") }
}

/// A metadata hit: the book and the fields that matched.
public struct MetadataHit: Hashable, Sendable {
    public var book: Book
    /// «title», «author», «tags», «publisher», «isbn».
    public var fields: [String]

    public var json: JSONValue { .object(["book": book.json, "fields": .array(fields.map(JSONValue.string))]) }
}

/// A full-text hit: a page (PDF, 1-based) or spine item (EPUB, 0-based) with a snippet and the match ranges in it
/// (UTF-16 offsets into `text`).
public struct TextHit: Hashable, Sendable {
    public var bookId: String
    public var title: String
    public var unit: Int
    public var page: Int?
    public var pageLabel: String?
    public var chapter: String?
    public var text: String
    public var matches: [[Int]]

    public var json: JSONValue {
        var o: [String: JSONValue] = ["bookId": .string(bookId), "title": .string(title), "unit": .int(unit), "text": .string(text),
                                      "matches": .array(matches.map { .array($0.map(JSONValue.int)) })]
        if let page { o["page"] = .int(page) }
        if let pageLabel { o["pageLabel"] = .string(pageLabel) }
        if let chapter { o["chapter"] = .string(chapter) }
        return .object(o)
    }
}

/// A hit in the user's notes (`notes_fts`).
public struct NoteHit: Hashable, Sendable {
    public var bookId: String
    public var kind: String
    public var refId: String
    public var text: String
    public var matches: [[Int]]

    public var json: JSONValue {
        .object(["bookId": .string(bookId), "kind": .string(kind), "refId": .string(refId), "text": .string(text),
                 "matches": .array(matches.map { .array($0.map(JSONValue.int)) })])
    }
}

public struct SearchResults: Hashable, Sendable {
    public var metadata: [MetadataHit] = []
    public var text: [TextHit] = []
    /// Matching pages, capped at `Search.countCap` (`textCapped` true above it).
    public var textPages = 0
    public var textBooks = 0
    public var textCapped = false
    /// The query had no term of ≥ 3 letters: only metadata was searched.
    public var shortQuery = false
    public var notes: [NoteHit] = []

    /// «Escribí al menos 3 letras para buscar dentro de los libros» / «12 páginas en 3 libros» / «más de 1 000 páginas…».
    public var textHeader: String {
        if shortQuery { return "Escribí al menos 3 letras para buscar dentro de los libros" }
        let pages = textCapped ? "más de \(Format.number(Search.countCap)) páginas" : "\(Format.number(textPages)) \(textPages == 1 ? "página" : "páginas")"
        return "\(pages) en \(Format.number(textBooks)) \(textBooks == 1 ? "libro" : "libros")"
    }

    public var json: JSONValue {
        .object(["metadata": .array(metadata.map(\.json)), "text": .array(text.map(\.json)), "textPages": .int(textPages),
                 "textBooks": .int(textBooks), "textCapped": .bool(textCapped), "shortQuery": .bool(shortQuery),
                 "notes": .array(notes.map(\.json))])
    }
}

/// Library search mixing metadata and full-text hits (docs/SPEC.md «Library UI» Search, D15).
public enum Search {
    public static let countCap = 1000
    public static let recencyThreshold = 5000
    static let snippetTokens = 16
    static let open = "\u{1}", close = "\u{2}"

    /// Runs a search. `bookId` restricts it to one book; `filter` to the books it matches; `limit` caps the text hits.
    public static func run(_ library: Library, query: String, filter: BookFilter = .none, bookId: String? = nil,
                           limit: Int = 200) throws -> SearchResults {
        let parsed = SearchQueryBuilder.parse(query)
        let terms = parsed.terms
        let quoted = SearchQueryBuilder.quoted(parsed)
        var out = SearchResults()
        guard !terms.isEmpty else { out.shortQuery = !query.isEmpty; return out }
        let enye = terms.filter(SearchQueryBuilder.hasEnye).map(SearchQueryBuilder.fold)
        let all = try library.books(filter: filter)
        let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        var allowed: Set<String>? = filter.isEmpty ? nil : Set(byId.keys)
        if let bookId { allowed = (allowed ?? Set([bookId])).intersection([bookId]) }
        return try library.read {
            // Metadata.
            if let q = quoted ?? SearchQueryBuilder.allTerms(terms) {
                let rows = try library.db.query("SELECT book_id, title, author, tags, publisher, isbn FROM meta_fts WHERE meta_fts MATCH ? ORDER BY rank LIMIT 1000", [q])
                for r in rows {
                    guard let id = r.string("book_id"), let book = byId[id], allowed?.contains(id) ?? true else { continue }
                    var fields: [String] = []
                    for f in ["title", "author", "tags", "publisher", "isbn"] {
                        let words = SearchQueryBuilder.words(r.string(f) ?? "").map(SearchQueryBuilder.fold)
                        if terms.contains(where: { t in
                            let ft = SearchQueryBuilder.fold(t)
                            return words.contains { TextKey.scalarCount(t) >= 3 ? $0.hasPrefix(ft) : $0 == ft }
                        }) { fields.append(f) }
                    }
                    if !enye.isEmpty {
                        let folded = SearchQueryBuilder.fold([r.string("title"), r.string("author"), r.string("tags"), r.string("publisher")].compactMap { $0 }.joined(separator: " "))
                        guard enye.allSatisfy({ folded.contains($0) }) else { continue }
                    }
                    out.metadata.append(MetadataHit(book: book, fields: fields))
                }
            }
            guard SearchQueryBuilder.searchesText(parsed) else { out.shortQuery = true; return out }
            // Full text: phrase pass, then all-terms pass.
            var seen = Set<String>()
            var pages = 0
            var books = Set<String>()
            var capped = false
            let restrict: String
            var restrictArgs: [SQLBindable] = []
            if let allowed {
                restrict = " AND pt.book_id IN (\(allowed.map { _ in "?" }.joined(separator: ",")))"
                restrictArgs = allowed.sorted().map { $0 as SQLBindable }
            } else { restrict = "" }
            // With the user's quotes only their phrases (and the other terms) count: one pass.
            let passes = quoted.map { [$0] } ?? [SearchQueryBuilder.phrase(terms), SearchQueryBuilder.allTerms(terms)].compactMap { $0 }
            var chapters = ChapterLookup(library: library)
            for q in passes {
                let from = """
                    FROM text_fts JOIN page_text pt ON pt.rowid = text_fts.rowid JOIN books b ON b.id = pt.book_id
                    WHERE text_fts MATCH ? AND b.deleted_at IS NULL AND b.text_state <> 'none'\(restrict)
                    """
                let countRows = try library.db.query("SELECT pt.book_id AS id, pt.unit AS unit \(from) LIMIT \(recencyThreshold + 1)", [q] + restrictArgs)
                let recency = countRows.count > recencyThreshold
                for r in countRows {
                    let key = "\(r.string("id") ?? "")#\(r.int("unit") ?? 0)"
                    if !seen.contains(key) && pages < countCap + 1 { pages += 1; books.insert(r.string("id") ?? "") }
                    if pages > countCap { capped = true }
                }
                guard out.text.count < limit else {
                    for r in countRows { seen.insert("\(r.string("id") ?? "")#\(r.int("unit") ?? 0)") }
                    continue
                }
                let rows: [(id: String, unit: Int, snippet: String)]
                if recency {
                    rows = try recencyRows(library, query: q, books: all, allowed: allowed, count: limit + seen.count)
                } else {
                    rows = try library.db.query("""
                        SELECT pt.book_id AS id, pt.unit AS unit, snippet(text_fts, 0, char(1), char(2), '…', \(snippetTokens)) AS s \(from)
                        ORDER BY rank LIMIT ?
                        """, [q] + restrictArgs + [limit + seen.count]).map { ($0.string("id") ?? "", $0.int("unit") ?? 0, $0.string("s") ?? "") }
                }
                for r in rows {
                    let id = r.id, unit = r.unit
                    let key = "\(id)#\(unit)"
                    guard seen.insert(key).inserted, out.text.count < limit, let book = byId[id] ?? (try? library.book(id: id)).flatMap({ $0 }) else { continue }
                    var (text, matches) = parseSnippet(r.snippet)
                    if !enye.isEmpty {
                        matches = matches.filter { m in
                            let u = Array(text.utf16)
                            let piece = String(decoding: u[m[0]..<min(u.count, m[1] + 8)], as: UTF16.self)
                            let f = SearchQueryBuilder.fold(piece)
                            return enye.contains { f.hasPrefix($0) }
                        }
                        if matches.isEmpty { continue }
                    }
                    text = text.isEmpty ? "" : text
                    let isPDF = book.format == .pdf
                    out.text.append(TextHit(bookId: id, title: book.title, unit: unit, page: isPDF ? unit : nil,
                                            pageLabel: isPDF ? PageLabels.label(book.pageLabels, page: unit) : nil,
                                            chapter: isPDF ? nil : chapters.title(book: book, unit: unit), text: text, matches: matches))
                }
            }
            out.textPages = min(pages, countCap)
            out.textCapped = capped
            out.textBooks = books.count
            // Notes.
            if let q = quoted ?? SearchQueryBuilder.allTerms(terms) {
                let rows = try library.db.query("""
                    SELECT book_id, kind, ref_id, snippet(notes_fts, 3, char(1), char(2), '…', \(snippetTokens)) AS s
                    FROM notes_fts WHERE notes_fts MATCH ? ORDER BY rank LIMIT 200
                    """, [q])
                for r in rows {
                    guard let id = r.string("book_id"), byId[id] != nil, allowed?.contains(id) ?? true else { continue }
                    let (text, matches) = parseSnippet(r.string("s") ?? "")
                    out.notes.append(NoteHit(bookId: id, kind: r.string("kind") ?? "", refId: r.string("ref_id") ?? "", text: text, matches: matches))
                }
            }
            return out
        }
    }

    /// The chapter of EPUB text hits (Implementation decisions «EPUB hits carry their chapter»): the title of the
    /// TOC entry within the first two levels at or before the start of the spine item (`BookOutline.chapter`, as the
    /// reader shows it), nil when none. Each book's outline is read once per search, with item-start targets only
    /// (`EPUBBook.itemOutline`: only the spine item of a target matters here).
    struct ChapterLookup {
        let library: Library
        var outlines: [String: [OutlineEntry]] = [:]

        init(library: Library) { self.library = library }

        mutating func title(book: Book, unit: Int) -> String? {
            let outline: [OutlineEntry]
            if let o = outlines[book.id] { outline = o } else {
                outline = (try? EPUBBook(library: library, bookId: book.id).itemOutline()) ?? []
                outlines[book.id] = outline
            }
            return Self.title(outline, unit: unit)
        }

        /// The chapter of a whole spine item (a text hit knows its item, not its offset): the first entry of the first
        /// two levels whose target is in that item, else the chapter at the item's start (D27). Targets with a
        /// fragment start after the item's offset 0, so the start alone would name the previous chapter.
        static func title(_ outline: [OutlineEntry], unit: Int) -> String? {
            var first: OutlineEntry?
            func walk(_ list: [OutlineEntry], _ level: Int) {
                guard level <= 2, first == nil else { return }
                for e in list where first == nil {
                    if case let .epub(l)? = e.target, case let .epub(spine, _, _, _) = l, spine == unit { first = e; return }
                    walk(e.children, level + 1)
                }
            }
            walk(outline, 1)
            return (first ?? BookOutline.chapter(outline, at: .epub(spine: unit, path: [], offset: 0, progression: 0)))?.title
        }
    }

    /// The first `count` matching units in recency order (D15, more than `recencyThreshold` matches: books by
    /// `opened_at` descending with never-opened ones last, then `added_at` descending, then id; units ascending)
    /// with their snippets. The matching rowids are read once; the books are walked in that order through the
    /// `(book_id, unit)` index until enough units match; snippets are made only for those (Implementation decisions
    /// «Search: recency path»). Sorting every match with its snippet took 0.5 s at 500 books.
    static func recencyRows(_ library: Library, query q: String, books: [Book], allowed: Set<String>?,
                            count: Int) throws -> [(id: String, unit: Int, snippet: String)] {
        guard count > 0 else { return [] }
        var matched = Set<Int64>()
        for r in try library.db.query("SELECT rowid AS r FROM text_fts WHERE text_fts MATCH ?", [q]) {
            if let v = r.int64("r") { matched.insert(v) }
        }
        // «Sin texto (escaneado)» books are found by their metadata only (CA21): their stray letters never hit.
        let ordered = books.filter { (allowed?.contains($0.id) ?? true) && $0.textState != .none }.sorted { a, b in
            if (a.openedAt == nil) != (b.openedAt == nil) { return a.openedAt != nil }
            if let x = a.openedAt, let y = b.openedAt, x != y { return x > y }
            if a.addedAt != b.addedAt { return a.addedAt > b.addedAt }
            return a.id < b.id
        }
        var picked: [(rowid: Int64, id: String, unit: Int)] = []
        outer: for b in ordered {
            for r in try library.db.query("SELECT rowid AS r, unit FROM page_text WHERE book_id = ? ORDER BY unit", [b.id]) {
                guard let rid = r.int64("r"), matched.contains(rid) else { continue }
                picked.append((rid, b.id, r.int("unit") ?? 0))
                if picked.count >= count { break outer }
            }
        }
        guard !picked.isEmpty else { return [] }
        // Snippets by rowid ranges (runs of picked rowids at most 64 apart): FTS5 sets up a prefix query once per
        // range, but once per value of a `rowid IN (…)` list (50 × the setup of «para»*).
        var snippets: [Int64: String] = [:]
        let wanted = Set(picked.map(\.rowid))
        let sortedIds = wanted.sorted()
        var runStart = 0
        for k in 0..<sortedIds.count where k == sortedIds.count - 1 || sortedIds[k + 1] - sortedIds[k] > 64 {
            let rows = try library.db.query("""
                SELECT rowid AS r, snippet(text_fts, 0, char(1), char(2), '…', \(snippetTokens)) AS s FROM text_fts
                WHERE text_fts MATCH ? AND rowid BETWEEN ? AND ?
                """, [q, sortedIds[runStart], sortedIds[k]])
            for r in rows { if let v = r.int64("r"), wanted.contains(v) { snippets[v] = r.string("s") ?? "" } }
            runStart = k + 1
        }
        return picked.map { ($0.id, $0.unit, snippets[$0.rowid] ?? "") }
    }

    /// Removes the \u{1}/\u{2} markers, returning the text and the marked ranges (UTF-16 offsets, end exclusive).
    public static func parseSnippet(_ s: String) -> (String, [[Int]]) {
        var text: [UInt16] = []
        var ranges: [[Int]] = []
        var start: Int?
        for u in s.utf16 {
            if u == 1 { start = text.count; continue }
            if u == 2 { if let st = start, text.count > st { ranges.append([st, text.count]) }; start = nil; continue }
            text.append(u)
        }
        return (String(decoding: text, as: UTF16.self).replacingOccurrences(of: "\n", with: " "), ranges)
    }
}

/// The text rows shown before «Ver las n páginas restantes» (D15): at most `rows`, at most `perBook` per book, round
/// robin over the books in order of their best hit; `more[bookId]` = hits of that book not shown.
public enum SearchPreview {
    public static func rows(_ hits: [TextHit], rows: Int = 4, perBook: Int = 2) -> (rows: [TextHit], more: [String: Int]) {
        var order: [String] = []
        var byBook: [String: [TextHit]] = [:]
        for h in hits {
            if byBook[h.bookId] == nil { order.append(h.bookId) }
            byBook[h.bookId, default: []].append(h)
        }
        var taken: [String: Int] = [:]
        var out: [TextHit] = []
        var round = 0
        while out.count < rows && round < perBook {
            var any = false
            for b in order where out.count < rows {
                let list = byBook[b] ?? []
                if round < list.count { out.append(list[round]); taken[b, default: 0] += 1; any = true }
            }
            if !any { break }
            round += 1
        }
        var more: [String: Int] = [:]
        for b in order {
            let n = (byBook[b]?.count ?? 0) - (taken[b] ?? 0)
            if n > 0 && taken[b] != nil { more[b] = n }
        }
        // Rows grouped by book in book order, as displayed.
        let grouped = order.flatMap { b in out.filter { $0.bookId == b } }
        return (grouped, more)
    }
}
