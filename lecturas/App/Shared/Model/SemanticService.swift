import Foundation
import LecturasCore
import CryptoKit

/// Private beta. The installation credential is provisioned outside the build.
actor SemanticService {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        return base.appendingPathComponent("dev.lecturas.Lecturas", isDirectory: true)
        #else
        return base
        #endif
    }()
    static let credential = directory.appendingPathComponent("semantic-device.key")
    static var available: Bool {
        #if DEBUG
        FileManager.default.fileExists(atPath: credential.path)
        #else
        false
        #endif
    }

    enum Failure: LocalizedError {
        case access, quota, unavailable
        var errorDescription: String? {
            switch self {
            case .access: return "La credencial de la beta no está habilitada."
            case .quota: return "Se alcanzó el límite temporal. Volvé a intentarlo más tarde."
            case .unavailable: return "No se pudo completar el análisis en línea. Podés volver a intentarlo o usar el modo sin conexión."
            }
        }
    }
    private struct Embeddings: Decodable { let vectors: [[Double]] }
    private struct Labels: Decodable {
        let names: [String]
        let pending: [[Int]]
    }

    private func post<Input: Encodable, Output: Decodable>(_ route: String, _ body: Input) async throws -> Output {
        try Task.checkCancellation()
        guard Self.available else { throw Failure.access }
        let token = try String(contentsOf: Self.credential, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: URL(string: "https://api.mochila.page/api/v1/" + route)!, timeoutInterval: 55)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try JSONDecoder().decode(Output.self, from: data)
        case 401: throw Failure.access
        case 429: throw Failure.quota
        default: throw Failure.unavailable
        }
    }

    private var vectors = [String: [Double]]()
    private var examples = [String: String]()

    func prepare(_ titles: [String: String], samples: [String: String] = [:]) async throws {
        let cache = Self.directory.appendingPathComponent("embedding-small-512-v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        var pending = [(text: String, file: URL)]()
        var seen = Set<String>(), inputs = [String: (String, String)]()
        var encoded = [String: [Double]]()
        for (id, raw) in titles {
            try Task.checkCancellation()
            let title = String(decoding: raw.trimmingCharacters(in: .whitespacesAndNewlines).utf8.prefix(400), as: UTF8.self)
            let text = SemanticTopics.sample(title: title, text: samples[id] ?? "")
            guard !text.isEmpty else { continue }
            let headline = title.isEmpty ? text : title
            examples[id] = String(decoding: headline.utf8.prefix(140), as: UTF8.self)
            inputs[id] = (headline, text)
            for value in [headline, text] where seen.insert(value).inserted {
                let file = cache.appendingPathComponent(SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined())
                if let data = try? Data(contentsOf: file),
                   let vector = try? JSONDecoder().decode([Double].self, from: data),
                   vector.count == 512, vector.contains(where: { $0 != 0 }) {
                    encoded[value] = vector
                } else { pending.append((value, file)) }
            }
        }
        for start in stride(from: 0, to: pending.count, by: 16) {
            let batch = pending.dropFirst(start).prefix(16)
            let response: Embeddings = try await post("embeddings", ["texts": batch.map(\.text)])
            guard response.vectors.count == batch.count else { throw Failure.unavailable }
            for (item, vector) in zip(batch, response.vectors) {
                guard vector.count == 512 else { throw Failure.unavailable }
                encoded[item.text] = vector
                try? JSONEncoder().encode(vector).write(to: item.file, options: .atomic)
            }
        }
        vectors = try inputs.mapValues { pair in
            guard let title = encoded[pair.0], let sample = encoded[pair.1] else { throw Failure.unavailable }
            return SemanticTopics.blend(title: title, sample: sample)
        }
    }

    func analyze(_ count: Int, ids: Set<String>? = nil, profile: String = "general") async throws -> LibraryTopics.Analysis {
        let subset = ids.map { keys in vectors.filter { keys.contains($0.key) } } ?? vectors
        let (groups, pending) = SemanticTopics.cluster(subset, count: count)
        guard !groups.isEmpty else { throw Failure.unavailable }
        let chosen = groups.map(SemanticTopics.examples)
        let inputs = chosen.map { group in group.compactMap { examples[$0] } }
        struct Request: Encodable {
            let groups: [[String]]
            let profile: String
            let review = true
        }
        let labels: Labels = try await post("categories", Request(groups: inputs, profile: profile))
        guard labels.names.count == groups.count else { throw Failure.unavailable }
        var result = LibraryTopics.namedGroups(groups, names: labels.names)
        result.uncertain = pending
        for pair in labels.pending where pair.count == 2 && chosen.indices.contains(pair[0]) && chosen[pair[0]].indices.contains(pair[1]) {
            result.uncertain.insert(chosen[pair[0]][pair[1]])
        }
        return result
    }
    #if DEBUG
    static func smokeTestIfRequested() async {
        guard ProcessInfo.processInfo.environment["LECTURAS_SEMANTIC_SMOKE"] == "1" else { return }
        let service = SemanticService()
        let report = SemanticService.directory.appendingPathComponent("semantic-result.txt")
        var status = "failed"
        do {
            try await service.prepare(["a":"Matrix algebra and linear transformations",
                                       "b":"Álgebra lineal y matrices",
                                       "c":"Pastelería y recetas de tortas",
                                       "d":"Cake recipes and baking techniques"])
            let result = try await service.analyze(2).assignments
            if result.count == 4 && result["a"] == result["b"] &&
                result["c"] == result["d"] && result["a"] != result["d"] {
                status = "PASS " + Set(result.values).sorted().joined(separator: ", ")
            }
        } catch { status = error.localizedDescription }
        try? status.write(to: report, atomically: true, encoding: .utf8)
    }
    #endif
}
