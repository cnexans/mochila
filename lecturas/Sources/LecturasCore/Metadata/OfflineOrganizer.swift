import Foundation
@_spi(Lecturas) import LibretaCore

/// Sparse multilingual prototypes. New imports and optional suggestions for existing books.
public struct OfflineOrganization: Equatable, Sendable {
    public var category: String?
    public var tags: [String]
    public var title: String?
    public var author: String?
    public var language: String?

    /// Some TeX fonts emit the accent glyph separately and use dotless i.
    static func repair(_ raw: String) -> String {
        guard raw.contains("´") || raw.contains("˜") else { return raw }
        var text = raw
        for (base, accented) in zip("aeiouıAEIOU", "áéíóúíÁÉÍÓÚ") {
            text = text.replacingOccurrences(of: "´" + String(base), with: String(accented))
        }
        return text.replacingOccurrences(of: "˜n", with: "ñ").replacingOccurrences(of: "˜N", with: "Ñ")
    }

    static func tokens(_ value: String) -> [String] {
        TextKey.key(value).split { !$0.isLetter }.map(String.init)
    }

    static func features(_ words: [String]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for i in words.indices {
            for length in 1...min(4, words.count - i) {
                counts[words[i..<(i + length)].joined(separator: " "), default: 0] += 1
            }
        }
        return counts
    }

    public static func predict(_ text: String, metadata: BookMetadata, pages: Int) -> Self {
        let lines = repair(String(text.prefix(24000))).split(whereSeparator: \.isNewline).map { TextKey.collapse(String($0)) }
        let heading = lines.prefix(12).first { line in
            let words = tokens(line)
            return (5...120).contains(line.count) && (2...16).contains(words.count)
                && !line.contains("@") && !line.contains("://") && !line.hasSuffix(".")
                && !["universidad", "facultad", "departamento", "escuela", "por", "prof", "by", "copyright", "profesor", "autor", "isbn"].contains(words[0])
        }
        let author = lines.prefix(15).compactMap { line -> String? in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, ["autor", "autora", "author", "autores", "authors"].contains(TextKey.key(String(parts[0]))) else { return nil }
            return TextKey.collapse(String(parts[1]))
        }.first
        let body = features(tokens(lines.joined(separator: " ")))
        let lead = features(tokens(metadata.title + " " + lines.prefix(3).joined(separator: " ")))
        var scores: [(String, Int)] = []
        for (label, terms) in offlineSeeds {
            var score = 0
            for term in terms {
                let n = body[term, default: 0], head = lead[term] != nil
                if n > 0 || head {
                    score += (head ? 4 : 0) + min(n, 3) + (term.contains(" ") ? 4 : 0)
                }
            }
            if label == "@guias-practicas" && ["t p", "tp", "trabajo practico", "guia practica"].contains(where: { lead[$0] != nil }) { score += 12 }
            if label == "@apuntes" && body["nota de clase"] != nil { score += 12 }
            if label == "@papers" && pages > 100 { score /= 3 }
            if label == "@libros-de-texto" && pages < 60 { score /= 4 }
            if label == "@ejercicios" && pages > 90 { score /= 4 }
            if score >= 4 { scores.append((label, score)) }
        }
        scores.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        let classes = scores.filter { $0.0.hasPrefix("@") }
        let category = classes.first.flatMap { first -> String? in
            guard first.1 >= 5, first.1 > (classes.dropFirst().first?.1 ?? 0) else { return nil }
            return String(first.0.dropFirst())
        }
        let tags = scores.filter { !$0.0.hasPrefix("@") }.prefix(3).map { $0.0 }
        let langs = [("es", ["de", "el", "la", "que", "los", "las", "para", "una", "del"]),
                     ("en", ["the", "of", "and", "to", "for", "is", "with", "are", "this"]),
                     ("fr", ["les", "des", "est", "une", "dans", "pour", "avec", "sur", "du"])]
        let ranked = langs.map { (lang, terms) in
            (lang, terms.reduce(0) { $0 + body[$1, default: 0] })
        }.sorted { $0.1 > $1.1 }
        return Self(category: category, tags: tags, title: heading, author: author,
                    language: ranked[0].1 >= ranked[1].1 + 4 ? ranked[0].0 : nil)
    }
}

extension Library {
    /// Review existing imports (including WST archives) without replacing curated metadata.
    public func offlineSuggestions(for book: Book) throws -> OfflineOrganization {
        let rows = try db.query("SELECT substr(text, 1, 8000) AS sample FROM page_text WHERE book_id = ? ORDER BY unit LIMIT 3", [book.id])
        let sample = rows.compactMap { $0.string("sample") }.joined(separator: "\n")
        return OfflineOrganization.predict(sample, metadata: BookMetadata(title: book.title, author: book.author), pages: book.pageCount)
    }
}

extension OfflineOrganization {
    /// Deliberately independent of file names, imported subjects, titles and tags.
    public static func reviewSubject(title: String, text: String) -> String? {
        let heading = features(tokens(repair(title)))
        let matches = heading.keys.filter { $0.contains(" ") && spanishTopicNames[$0] != nil }
        let specific = matches.filter { term in
            !matches.contains { $0 != term && (" " + $0 + " ").contains(" " + term + " ") }
        }
        if specific.count == 1, let term = specific.first {
            let body = features(tokens(repair(String(text.prefix(24000)))))
            if body[term, default: 0] >= 2 { return spanishTopicNames[term] }
        }
        return subject(text: text)
    }

    public static func subject(text: String) -> String? {
        let counts = features(tokens(repair(String(text.prefix(24000)))))
        var best: String?
        var high = 0, second = 0
        for (name, terms) in subjectSeeds {
            var score = 0
            for term in terms {
                guard let n = counts[term] else { continue }
                score += min(n, 5) + (term.contains(" ") ? 5 : 1)
            }
            if score > high { second = high; high = score; best = name }
            else { second = max(second, score) }
        }
        return high >= 6 && high - second >= 2 ? best : nil
    }
}

extension Library {
    /// Sample the opening and the body, skipping blank scan pages. Bounded even for long books.
    public func topicSample(_ book: Book) throws -> String {
        let rows = try db.query("""
            SELECT substr(text, 1, 2400) AS sample FROM page_text
            WHERE book_id = ? AND (unit < 5 OR unit % ? = 0) AND length(trim(text)) >= 20
            ORDER BY unit LIMIT 10
            """, [book.id, max(1, book.textUnitsDone / 7)])
        return OfflineOrganization.repair(rows.compactMap { $0.string("sample") }.joined(separator: "\n"))
    }

    public func indexedSubject(_ book: Book) throws -> String? {
        OfflineOrganization.subject(text: try topicSample(book))
    }
}
