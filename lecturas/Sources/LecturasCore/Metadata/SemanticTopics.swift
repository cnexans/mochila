import Foundation

/// Online review uses only the title and distributed windows of the local text index.
public enum SemanticTopics {
    public static func sample(title: String, text: String) -> String {
        let clean = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let chars = Array(clean.unicodeScalars)
        let parts = chars.count <= 1225 ? [clean] : [14, 31, 49, 69, 86].map { percent in
            String(String.UnicodeScalarView(chars.dropFirst(chars.count * percent / 100).prefix(245)))
        }
        let combined = clean.isEmpty ? title : ([title] + parts).joined(separator: " | ")
        return String(decoding: combined.utf8.prefix(1596), as: UTF8.self)
    }

    public static func examples(_ group: [String]) -> [String] {
        group.count <= 8 ? group : (0..<8).map { group[$0 * (group.count - 1) / 7] }
    }

    private static func dot(_ a: [Double], _ b: [Double]) -> Double {
        var sum = 0.0
        for i in a.indices { sum += a[i] * b[i] }
        return sum
    }

    private static func unit(_ v: [Double]) -> [Double] {
        let norm = sqrt(dot(v, v))
        return norm > 1e-12 ? v.map { $0 / norm } : v
    }

    public static func blend(title: [Double], sample: [Double]) -> [Double] {
        guard title.count == sample.count else { return [] }
        return unit(zip(unit(title), unit(sample)).map { 0.75 * $0 + 0.25 * $1 })
    }

    public static func cluster(_ input: [String: [Double]], count: Int) -> (groups: [[String]], pending: Set<String>) {
        let ids = input.keys.sorted(), n = ids.count
        guard let dimension = input.values.first?.count, dimension > 0,
              input.values.allSatisfy({ $0.count == dimension }) else { return ([], []) }
        if n == 1 { return ([ids], Set(ids)) }
        let vectors = ids.map { unit(input[$0]!) }
        var mean = Array(repeating: 0.0, count: dimension)
        for v in vectors {
            for d in v.indices { mean[d] += v[d] / Double(n) }
        }
        let x = vectors.map { unit(zip($0, mean).map(-)) }
        if x.allSatisfy({ dot($0, $0) < 1e-12 }) { return ([ids], []) }
        // Keep quadratic memory bounded on mobile. Large pools use centered spherical K-means.
        if n > 512 {
            let groups = LibraryTopics.semanticGroups(Dictionary(uniqueKeysWithValues: zip(ids, x)), count: count)
            return (groups, Set(groups.filter { $0.count == 1 }.flatMap { $0 }))
        }
        var sim = Array(repeating: Array(repeating: -Double.infinity, count: n), count: n)
        for i in ids.indices {
            if Task.isCancelled { return ([], []) }
            for j in 0..<i {
                let score = dot(x[i], x[j])
                sim[i][j] = score
                sim[j][i] = score
            }
        }
        let peers = ids.indices.map { i in
            ids.indices.filter { $0 != i }.sorted { sim[i][$0] > sim[i][$1] }.prefix(3)
        }
        var bins = ids.indices.map { [$0] }
        var active = Array(ids.indices)
        while active.count > max(1, min(32, count)) {
            if Task.isCancelled { return ([], []) }
            var best = -Double.infinity, a = 0, b = 0
            for i in active {
                for j in active where j > i && sim[i][j] > best {
                    best = sim[i][j]
                    a = i
                    b = j
                }
            }
            let left = Double(bins[a].count), right = Double(bins[b].count)
            active.removeAll { $0 == b }
            for j in active where j != a {
                let score = (sim[a][j] * left + sim[b][j] * right) / (left + right)
                sim[a][j] = score
                sim[j][a] = score
            }
            bins[a].append(contentsOf: bins[b])
        }
        var pending = Set<String>()
        let groups = active.map { index -> [String] in
            let members = bins[index], set = Set(members)
            var sum = Array(repeating: 0.0, count: dimension)
            for i in members {
                if set.isDisjoint(with: peers[i]) { pending.insert(ids[i]) }
                for j in sum.indices { sum[j] += x[i][j] }
            }
            return members.sorted { dot(x[$0], sum) > dot(x[$1], sum) }.map { ids[$0] }
        }
        return (groups, pending)
    }
}
