import Foundation

/// Spherical K-means over a bounded neighborhood. Fit only on other books.
/// Keep a label only when two independent neighbors in the cluster support it.
enum TopicClusters {
    typealias Vector = [String: Double]

    static func vector(_ text: String) -> Vector {
        let tokens = OfflineOrganization.tokens(text).filter { $0.count >= 5 }
        return normalize(Dictionary(tokens.map { ($0, 1.0) }, uniquingKeysWith: +))
    }

    static func normalize(_ v: Vector) -> Vector {
        let length = sqrt(v.values.reduce(0) { $0 + $1 * $1 })
        return length > 0 ? v.mapValues { $0 / length } : [:]
    }

    static func similarity(_ x: Vector, _ y: Vector) -> Double {
        x.reduce(0) { $0 + $1.value * y[$1.key, default: 0] }
    }

    static func infer(_ title: String, examples: [(String, [String])]) -> [String] {
        let query = vector(title)
        guard !query.isEmpty else { return [] }
        let rows = examples.compactMap { text, tags -> (Vector, [String])? in
            let v = vector(text)
            return !tags.isEmpty && similarity(query, v) > 0.12 ? (v, tags) : nil
        }
        guard rows.count >= 2 else { return [] }
        let k = min(6, Int(sqrt(Double(rows.count))))
        var centers = (0..<k).map { rows[$0 * rows.count / k].0 }
        func nearest(_ v: Vector) -> Int {
            var best = 0, score = -1.0
            for i in centers.indices {
                let s = similarity(v, centers[i])
                if s > score + 1e-8 { best = i; score = s }
            }
            return best
        }
        for _ in 0..<5 {
            var sums = Array(repeating: Vector(), count: k)
            for (v, _) in rows {
                let i = nearest(v)
                for (key, value) in v { sums[i][key, default: 0] += value }
            }
            for i in centers.indices where !sums[i].isEmpty { centers[i] = normalize(sums[i]) }
        }
        let target = nearest(query)
        var votes: [String: Int] = [:]
        var matched = 0
        for (v, tags) in rows where nearest(v) == target && similarity(v, query) >= 0.42 {
            matched += 1
            for tag in Set(tags) { votes[tag, default: 0] += 1 }
        }
        return votes.keys.filter { votes[$0]! >= max(2, (2 * matched + 2) / 3) }.sorted()
    }
}
