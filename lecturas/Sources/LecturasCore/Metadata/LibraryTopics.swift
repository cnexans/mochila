import Foundation

/// Spherical K-means on sparse TF-IDF vectors. Keys are opaque document IDs.
public enum LibraryTopics {
    fileprivate typealias Vector = [String: Double]
    private static func counts(_ text: String) -> [String: Int] {
        var result: [String: Int] = [:]
        var prev = "", before = ""
        for raw in text.split(whereSeparator: { !$0.isLetter }) {
            let word = raw.lowercased()
            guard (3...28).contains(word.count), !topicStopWords.contains(TextKey.key(word)) else { prev = ""; before = ""; continue }
            result[word, default: 0] += 1
            // Mixed-case names and credits may inform similarity but should not name a topic.
            let usable = raw.first?.isLowercase == true || raw.allSatisfy(\.isUppercase)
            if usable && !prev.isEmpty && prev != word {
                result[prev + " " + word, default: 0] += 1
                if !before.isEmpty { result[before + " " + prev + " " + word, default: 0] += 1 }
            }
            before = prev
            prev = usable ? word : ""
        }
        return result.filter { $0.value >= 2 }
    }

    private static func unit(_ v: Vector) -> Vector {
        let length = sqrt(v.values.reduce(0) { $0 + $1 * $1 })
        return length > 0 ? v.mapValues { $0 / length } : [:]
    }

    private static func dot(_ a: Vector, _ b: Vector) -> Double {
        a.reduce(0) { $0 + $1.value * b[$1.key, default: 0] }
    }

    public static func discover(_ samples: [String: String]) -> [String: String] {
        analyze(samples).assignments
    }

    public struct Analysis: Sendable {
        public var assignments: [String: String] = [:]
        public var uncertain = Set<String>()
        public var evidence: [String: String] = [:]

        /// Only recover missing or weak proposals for documents without a saved topic.
        /// A unique title phrase supported by the body can give a more specific name.
        public mutating func recover(_ candidates: [String: String], eligible: Set<String>) {
            for id in eligible where assignments[id] == nil || uncertain.contains(id) {
                guard let topic = candidates[id] else { continue }
                assignments[id] = topic
                uncertain.remove(id)
            }
        }
    }

    public struct Corpus: Sendable {
        fileprivate let ids: [String]
        fileprivate let df: [String: Int]
        fileprivate let vectors: [Vector]
        fileprivate let valid: [Int]
        public var maximum: Int { min(32, valid.count / 3) }
        public var recommended: Int { min(32, max(2, Int(sqrt(2 * Double(valid.count))))) }
    }

    public static func analyze(_ samples: [String: String]) -> Analysis {
        analyze(prepare(samples))
    }

    public static func prepare(_ samples: [String: String]) -> Corpus {
        let ids = samples.keys.sorted()
        var df: [String: Int] = [:]
        let rows = ids.map { id in
            let row = counts(samples[id]!)
            for term in row.keys { df[term, default: 0] += 1 }
            return row
        }
        let vectors = rows.map { row -> Vector in
            var v: Vector = [:]
            for (term, n) in row {
                let freq = df[term]!
                guard freq >= 2 && freq <= max(3, ids.count * 2 / 3) else { continue }
                let idf = 1 + log(Double(ids.count + 1) / Double(freq + 1))
                v[term] = (1 + log(Double(n))) * idf * (term.contains(" ") ? 1.8 : 1)
            }
            return unit(v)
        }
        let valid = vectors.indices.filter { !vectors[$0].isEmpty }
        return Corpus(ids: ids, df: df, vectors: vectors, valid: valid)
    }

    public static func analyze(_ corpus: Corpus, count: Int? = nil) -> Analysis {
        let valid = corpus.valid, ids = corpus.ids, vectors = corpus.vectors, df = corpus.df
        guard valid.count >= 3 else { return Analysis() }
        func center(_ members: [Int]) -> Vector {
            var sum: Vector = [:]
            for i in members {
                for (key, weight) in vectors[i] { sum[key, default: 0] += weight }
            }
            return unit(sum)
        }
        let mean = center(valid)
        let density = vectors.map { sqrt(sqrt(dot($0, mean))) }
        var priority = density
        var centers: [Vector] = []
        let k = min(32, max(2, count ?? corpus.recommended))
        for _ in 0..<k {
            guard let i = valid.max(by: { priority[$0] < priority[$1] }), priority[i] > 0.00001 else { break }
            centers.append(vectors[i])
            for j in valid {
                let distance = 1 - dot(vectors[j], vectors[i])
                priority[j] = min(priority[j], density[j] * distance * distance)
            }
        }
        var assignments = Array(repeating: -1, count: ids.count)
        var scores = Array(repeating: 0.0, count: ids.count)
        for _ in 0..<15 {
            if Task.isCancelled { return Analysis() }
            var changed = false
            for i in valid {
                var best = 0, high = -1.0
                for j in centers.indices {
                    let score = dot(vectors[i], centers[j])
                    if score > high + 1e-9 { best = j; high = score }
                }
                scores[i] = high
                if assignments[i] != best { assignments[i] = best; changed = true }
            }
            if !changed { break }
            for j in centers.indices { centers[j] = center(valid.filter { assignments[$0] == j }) }
        }
        var output = Analysis()
        for j in centers.indices {
            let members = valid.filter { assignments[$0] == j && (count != nil || scores[$0] >= 0.18) }
            guard members.count >= (count == nil ? 3 : 1) else { continue }
            var sum: Vector = [:], supportCounts: [String: Int] = [:]
            for i in members {
                for (term, weight) in vectors[i] {
                    sum[term, default: 0] += weight
                    supportCounts[term, default: 0] += 1
                }
            }
            let normSquared = dot(sum, sum)
            let centroid = unit(sum)
            var labels: Vector = [:]
            for (term, weight) in centroid where term.contains(" ") {
                let support = supportCounts[term]!
                guard support >= max(3, members.count / 4) else { continue }
                labels[term] = weight * sqrt(Double(support) / Double(df[term]!)) * (term.split(separator: " ").count == 3 ? 1.6 : 1)
            }
            let terms = centroid.keys.sorted {
                centroid[$0] == centroid[$1] ? $0 < $1 : centroid[$0]! > centroid[$1]!
            }.prefix(8)
            // Broad partitions rarely share a phrase across a quarter of their documents.
            // Keep the full partition for comparison. Weak matches start deselected.
            let fallback = count == nil ? nil : (terms.first { $0.contains(" ") && supportCounts[$0]! >= 2 } ?? terms.first)
            guard let term = labels.keys.sorted().max(by: { labels[$0]! < labels[$1]! }) ?? fallback else { continue }
            let label = String(term.prefix(1)).uppercased() + term.dropFirst()
            output.evidence[label] = terms.joined(separator: ", ")
            for i in members {
                // Leave the document itself out when judging cohesion.
                let projection = dot(vectors[i], sum)
                let similarity = (projection - 1) / sqrt(max(1, normSquared - 2 * projection + 1))
                let confident = members.count >= 3 && (similarity >= 0.32 ||
                    (term.contains(" ") && vectors[i][term] != nil && supportCounts[term]! >= 3))
                if confident || count != nil { output.assignments[ids[i]] = label }
                // A broad centroid can group unrelated subclusters. Check label evidence separately.
                let sharesLabel = vectors[i][term] != nil || term.split(separator: " ").contains { vectors[i][String($0)] != nil }
                if count != nil && (!confident || !sharesLabel) { output.uncertain.insert(ids[i]) }
            }
        }
        return output
    }
}

/// The generator only sees centroid terms. No document IDs or imported metadata leave the classifier.
public enum TopicNaming {
    public static func suggest(evidence: [String: String], saved: [String: String],
                               generate: (String) async -> String?) async -> [String: String] {
        let terms = evidence.keys.sorted()
        var names = Dictionary(uniqueKeysWithValues: terms.map { ($0, saved[$0] ?? spanishTopicNames[$0.lowercased()] ?? $0) })
        let pending = terms.filter { saved[$0] == nil }
        for start in stride(from: 0, to: pending.count, by: 6) {
            if Task.isCancelled { return names }
            let batch = Array(pending.dropFirst(start).prefix(6))
            let rows = batch.enumerated().map { "\($0.offset)|\(names[$0.element]!)|\(evidence[$0.element]!)" }
            let prompt = "Cada fila tiene índice, nombre de referencia y términos. Traduce o mejora el nombre en español conservando su significado, sin siglas aisladas. Escribe una línea por fila con el índice exacto.\n" + rows.joined(separator: "\n")
            guard let answer = await generate(prompt) else { continue }
            var candidates: [Int: String] = [:]
            for line in answer.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "|")
                guard parts.count == 2, let i = Int(parts[0].trimmingCharacters(in: .whitespaces)), batch.indices.contains(i), candidates[i] == nil else { candidates.removeAll(); break }
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                candidates[i] = value
            }
            guard candidates.count == batch.count else { continue }
            for (i, value) in candidates {
                guard value.count <= 60, value.contains(where: \.isLowercase),
                      (2...7).contains(value.split(whereSeparator: \.isWhitespace).count) else { continue }
                // A generated refinement must retain the meaning of a known translation.
                if let known = spanishTopicNames[batch[i].lowercased()],
                   !TextKey.key(value).contains(TextKey.key(known)) { continue }
                names[batch[i]] = value
            }
        }
        guard terms.count > 1, !pending.isEmpty, !Task.isCancelled else { return names }
        let rows = terms.enumerated().map { "\($0.offset)|\($0.element)|\(names[$0.element]!)" }
        let prompt = "Cada fila contiene número, término original y materia propuesta. Une únicamente traducciones o sinónimos exactos del mismo tema, nunca temas solo relacionados. Devuelve pares de índices origen|destino, uno por línea. Si no hay equivalencias devuelve NINGUNO.\n" + rows.joined(separator: "\n")
        if let answer = await generate(prompt) {
            let lines = answer.split(whereSeparator: \.isNewline)
            // A noisy model can enumerate every adjacent pair. Require independent lexical
            // evidence in the translated names and reject malformed or cascading batches.
            guard lines.count <= max(1, terms.count / 3) else { return names }
            var used = Set<Int>(), pairs: [(Int, Int)] = []
            for line in lines {
                let pair = line.split(separator: "|").map { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard pair.count == 2, let i = pair[0], let j = pair[1], terms.indices.contains(i), terms.indices.contains(j),
                      used.insert(i).inserted, used.insert(j).inserted else { return names }
                pairs.append((i, j))
            }
            for (i, j) in pairs {
                let source = terms[i], target = terms[j]
                guard saved[source] == nil, spanishTopicNames[source.lowercased()] == nil else { continue }
                let first = TextKey.key(names[source]!).split(separator: " ").filter { $0.count > 3 }
                let second = TextKey.key(names[target]!).split(separator: " ").filter { $0.count > 3 }
                if !Set(first).isDisjoint(with: second) { names[source] = names[target] }
            }
        }
        return names
    }
}

extension LibraryTopics {
    /// Spherical K-means for dense signed embeddings. Closest examples come first.
    public static func semanticGroups(_ input: [String: [Double]], count: Int) -> [[String]] {
        let ids = input.keys.sorted()
        guard let first = ids.first, let dimension = input[first]?.count, dimension > 0 else { return [] }
        func dot(_ a: [Double], _ b: [Double]) -> Double {
            var result = 0.0
            for i in a.indices { result += a[i] * b[i] }
            return result
        }
        func unit(_ v: [Double]) -> [Double] {
            let length = sqrt(dot(v, v))
            return length.isFinite && length > 0 ? v.map { $0 / length } : []
        }
        let vectors = ids.map { unit(input[$0]!) }
        guard vectors.allSatisfy({ $0.count == dimension }) else { return [] }
        func center(_ members: [Int]) -> [Double] {
            var sum = Array(repeating: 0.0, count: dimension)
            for i in members {
                for d in sum.indices { sum[d] += vectors[i][d] }
            }
            let normalized = unit(sum)
            return normalized.isEmpty ? vectors[members[0]] : normalized
        }
        let indices = Array(ids.indices)
        let mean = center(indices)
        var centers = [[Double]]()
        var priority = vectors.map { 1 + dot($0, mean) }
        for _ in 0..<min(32, max(1, count)) {
            guard let i = indices.max(by: { priority[$0] < priority[$1] }),
                  priority[i] > 1e-9 else { break }
            centers.append(vectors[i])
            for j in indices {
                let distance = 1 - dot(vectors[j], vectors[i])
                priority[j] = centers.count == 1 ? distance : min(priority[j], distance)
            }
        }
        var previous = [[Int]]()
        for _ in 0..<20 {
            if Task.isCancelled { return [] }
            var groups = Array(repeating: [Int](), count: centers.count)
            for i in indices {
                var best = 0, score = -Double.infinity
                for j in centers.indices {
                    let value = dot(vectors[i], centers[j])
                    if value > score { best = j; score = value }
                }
                groups[best].append(i)
            }
            groups.removeAll { $0.isEmpty }
            if previous == groups { break }
            previous = groups
            centers = groups.map(center)
        }
        return previous.enumerated().map { j, members in
            members.sorted { dot(vectors[$0], centers[j]) > dot(vectors[$1], centers[j]) }.map { ids[$0] }
        }
    }

    public static func namedGroups(_ groups: [[String]], names: [String]) -> Analysis {
        var result = Analysis()
        guard groups.count == names.count else { return result }
        for (members, name) in zip(groups, names) {
            for id in members { result.assignments[id] = name }
        }
        return result
    }
}

/// Independent semantic corpora. Small types share a pool, never a larger type's centroids.
public struct TopicPool: Sendable {
    public let type: String?
    public let ids: Set<String>
    public let recommended: Int
    public var maximum: Int { min(32, ids.count) }

    public static func plan(_ types: [String: String], books: String, minimum: Int = 12) -> [TopicPool] {
        let partitions = Dictionary(grouping: types.keys) { types[$0]! }
        var result = [TopicPool]()
        var small = Set<String>()
        func pool(_ type: String?, _ ids: Set<String>) -> TopicPool {
            let k = Int(sqrt(Double(ids.count) * (type == books ? 1 : 2)))
            return TopicPool(type: type, ids: ids, recommended: min(32, ids.count, max(2, k, (ids.count * 2 + 10) / 11)))
        }
        for type in partitions.keys.sorted() {
            let ids = partitions[type]!
            if ids.count >= minimum { result.append(pool(type, Set(ids))) }
            else { small.formUnion(ids) }
        }
        if !small.isEmpty {
            let labels = Set(small.compactMap { types[$0] })
            result.append(pool(labels.count == 1 ? labels.first : nil, small))
        }
        return result
    }
}
