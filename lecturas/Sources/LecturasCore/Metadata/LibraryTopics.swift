import Foundation

/// Spherical K-means on sparse TF-IDF vectors. Keys are opaque document IDs.
public enum LibraryTopics {
    private typealias Vector = [String: Double]
    private static let stop = Set("""
    task specific batch size open domain continuously news article conference annual workshop section appendix pages baselines experiments experiments dataset datasets benchmark
    she had him they was were them his her said did not then than too just have seen never back away before again went could been
    all any among because before book books can com copyright did don edition end even every example figure find get good his her however https include including introduction isbn its like make many much must need now number only over possible press provide same set should show since suppose time two way well where would chapter free page pdf publisher publishing series theorem proof prove let example figure
    hasta pero tiempo páginas mediante número ejemplo teorema demostrar tenemos puede caso siendo dado cada ejercicios problema luego ahora tanto ello hecho hace están sido estaba serán puede pues serán tienen menos será precio com net libre pdf ejemplo
    about after also among and are arxiv based been before between both but can chapter could data each else et figure first for from given has have here how http https into its like may more most new not one only other our out over page pages paper press proceedings results section see shown some such table than that the their them then there these they this through two under use used using was were what when where which while will with within without work www you your doi university copyright rights reserved isbn edition volume international journal conference author authors
    como con cuando del desde donde dos esta este estos estas entre para por que las los una uno unos unas sus han hay mas muy nos pues sea ser sin son sobre tambien todo todos tiene caso cada mismo puede asi tal otro otra forma ejemplo siguiente parte entonces si solo todos pag pagina capitulo universidad facultad departamento curso practico trabajo edicion autor libro derechos reservados
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static func counts(_ text: String) -> [String: Int] {
        var result: [String: Int] = [:]
        var prev = "", before = ""
        for raw in text.split(whereSeparator: { !$0.isLetter }) {
            let word = raw.lowercased()
            guard (3...28).contains(word.count), !stop.contains(TextKey.key(word)) else { prev = ""; before = ""; continue }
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
        let ids = samples.keys.sorted()
        guard ids.count >= 3 else { return [:] }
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
        guard valid.count >= 3 else { return [:] }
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
        let k = min(32, max(2, Int(sqrt(2 * Double(valid.count)))))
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
            if Task.isCancelled { return [:] }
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
        var output: [String: String] = [:]
        for j in centers.indices {
            let members = valid.filter { assignments[$0] == j && scores[$0] >= 0.18 }
            guard members.count >= 3 else { continue }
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
            guard let term = labels.keys.sorted().max(by: { labels[$0]! < labels[$1]! }) else { continue }
            let label = String(term.prefix(1)).uppercased() + term.dropFirst()
            for i in members {
                // Leave the document itself out when judging cohesion.
                let projection = dot(vectors[i], sum)
                let similarity = (projection - 1) / sqrt(max(1, normSquared - 2 * projection + 1))
                if vectors[i][term] != nil || similarity >= 0.32 { output[ids[i]] = label }
            }
        }
        return output
    }
}
