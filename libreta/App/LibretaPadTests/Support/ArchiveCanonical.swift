import Foundation

/// Id-independent form of a `.libreta` file (CA10: "imports identically"). Importing creates new ids for the
/// notebook, pages and elements and stamps the notebook with the import time, so two files of the same notebook
/// are compared after:
/// - every id of the notebook, its pages and its elements is replaced by its ordinal (`#0`, `#1`, … in file
///   order), wherever it appears (ids, `pageId` references);
/// - the notebook's `createdAt` / `updatedAt` are removed.
/// Everything else — titles, cover, paper, sort and z keys, stroke blobs (base64), text, images, assets (sha256
/// ids and bytes) — must be equal. Shared by the iPad logic tests and UI tests.
enum ArchiveCanonical {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func canonical(_ data: Data) throws -> Data {
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["format"] as? String == "libreta" else {
            throw Failure(description: "not a .libreta file")
        }
        var ids: [String: String] = [:]
        func add(_ id: Any?) {
            guard let id = id as? String, ids[id] == nil else { return }
            ids[id] = "#\(ids.count)"
        }
        var notebook = root["notebook"] as? [String: Any] ?? [:]
        add(notebook["id"])
        for p in root["pages"] as? [[String: Any]] ?? [] { add(p["id"]) }
        for e in root["elements"] as? [[String: Any]] ?? [] { add(e["id"]) }
        notebook["createdAt"] = nil
        notebook["updatedAt"] = nil
        root["notebook"] = notebook
        let renamed = rename(root, ids)
        return try JSONSerialization.data(withJSONObject: renamed, options: [.sortedKeys])
    }

    private static func rename(_ value: Any, _ ids: [String: String]) -> Any {
        switch value {
        case let s as String: return ids[s] ?? s
        case let a as [Any]: return a.map { rename($0, ids) }
        case let o as [String: Any]: return o.mapValues { rename($0, ids) }
        default: return value
        }
    }

    /// Counts of a `.libreta` file (for failure messages).
    static func summary(_ data: Data) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "not JSON" }
        let title = (root["notebook"] as? [String: Any])?["title"] as? String ?? "?"
        return "«\(title)»: \((root["pages"] as? [Any])?.count ?? 0) pages, \((root["elements"] as? [Any])?.count ?? 0) elements, "
            + "\((root["assets"] as? [Any])?.count ?? 0) assets"
    }

    /// The first difference between the canonical forms (nil when equal).
    static func difference(_ a: Data, _ b: Data) throws -> String? {
        let ca = try canonical(a), cb = try canonical(b)
        guard ca != cb else { return nil }
        let sa = String(decoding: ca, as: UTF8.self), sb = String(decoding: cb, as: UTF8.self)
        let prefix = zip(sa, sb).prefix { $0 == $1 }.count
        let start = max(0, prefix - 80)
        func around(_ s: String) -> String {
            let chars = Array(s)
            return String(chars[min(start, chars.count)..<min(prefix + 120, chars.count)])
        }
        return "differ at \(prefix): …\(around(sa))… vs …\(around(sb))… (\(summary(a)) / \(summary(b)))"
    }
}
