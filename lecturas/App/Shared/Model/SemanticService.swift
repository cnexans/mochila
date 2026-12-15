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
    private struct Labels: Decodable { let names: [String] }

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

    func prepare(_ samples: [String: String]) async throws {
        let cache = Self.directory.appendingPathComponent("embedding-small-512-v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        var pending = [(id: String, text: String, file: URL)]()
        for (id, sample) in samples {
            let clean = sample.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            guard !clean.isEmpty else { continue }
            let text = String(decoding: clean.utf8.prefix(1596), as: UTF8.self)
            examples[id] = String(decoding: text.utf8.prefix(220), as: UTF8.self)
            let file = cache.appendingPathComponent(SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined())
            if let data = try? Data(contentsOf: file),
               let vector = try? JSONDecoder().decode([Double].self, from: data), vector.count == 512 {
                vectors[id] = vector
            } else { pending.append((id, text, file)) }
        }
        while !pending.isEmpty {
            let batch = pending.prefix(12)
            let response: Embeddings = try await post("embeddings", ["texts": batch.map(\.text)])
            guard response.vectors.count == batch.count else { throw Failure.unavailable }
            for (item, vector) in zip(batch, response.vectors) {
                guard vector.count == 512 else { throw Failure.unavailable }
                vectors[item.id] = vector
                try? JSONEncoder().encode(vector).write(to: item.file, options: .atomic)
            }
            pending.removeFirst(batch.count)
        }
    }

    func analyze(_ count: Int, ids: Set<String>? = nil, profile: String = "general") async throws -> LibraryTopics.Analysis {
        let subset = ids.map { keys in vectors.filter { keys.contains($0.key) } } ?? vectors
        let groups = LibraryTopics.semanticGroups(subset, count: count)
        guard !groups.isEmpty else { throw Failure.unavailable }
        let inputs = groups.map { group in group.prefix(4).compactMap { examples[$0] } }
        struct Request: Encodable {
            let groups: [[String]]
            let profile: String
        }
        let labels: Labels = try await post("categories", Request(groups: inputs, profile: profile))
        guard labels.names.count == groups.count else { throw Failure.unavailable }
        return LibraryTopics.namedGroups(groups, names: labels.names)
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
