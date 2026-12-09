import Foundation
import LienzoCore

/// Result of a CLI command / MCP tool: machine JSON plus human renderings.
struct Output {
    /// Machine-readable result (CLI `--format json`, MCP tool results).
    var json: JSONValue
    /// Human-readable text (CLI `--format text`).
    var text: String
    /// Markdown rendering when the command has a natural one (`show`, `export`); `--format md`
    /// falls back to `text` otherwise.
    var markdown: String?

    init(json: JSONValue, text: String, markdown: String? = nil) {
        self.json = json
        self.text = text
        self.markdown = markdown
    }

    /// Output whose JSON is an encodable model.
    init<T: Encodable>(_ value: T, text: String, markdown: String? = nil) throws {
        self.init(json: try JSONValue.from(value), text: text, markdown: markdown)
    }
}

extension JSONValue {
    /// Convenience for building JSON objects from encodable values.
    static func encode<T: Encodable>(_ value: T) throws -> JSONValue { try JSONValue.from(value) }

    static func int(_ v: Int) -> JSONValue { .number(Double(v)) }

    static func optString(_ v: String?) -> JSONValue { v.map { .string($0) } ?? .null }

    /// Merges the keys of `other` into this object (no-op for non-objects).
    func merging(_ other: [String: JSONValue]) -> JSONValue {
        guard case .object(var o) = self else { return self }
        for (k, v) in other { o[k] = v }
        return .object(o)
    }
}

/// Helpers for human-readable output.
enum Text {
    /// `` `id` ``
    static func id(_ id: String) -> String { "`\(id)`" }

    static func number(_ v: Double) -> String {
        v.rounded() == v && abs(v) < 1e15 ? String(Int64(v)) : String(format: "%.1f", v)
    }

    static func position(_ x: Double, _ y: Double) -> String { "(\(number(x)), \(number(y)))" }

    static func quote(_ s: String) -> String { "\"\(s)\"" }

    /// Single-line, truncated text.
    static func line(_ s: String, max: Int = 70) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard flat.count > max else { return flat }
        return String(flat.prefix(max - 1)) + "…"
    }

    static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
    }

    static func date(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: d)
    }

    /// Suffix describing the batch of a write.
    static func batchSuffix(batch: Batch?, changes: Int) -> String {
        guard let batch else { return " (no changes)" }
        var s = " · batch \(batch.id) · \(changes) change\(changes == 1 ? "" : "s")"
        if batch.status == .pending { s += " · PENDING: the board asks for confirmation; the user accepts or discards it in the app" }
        return s
    }

    static func counts(_ counts: [String: Int]) -> String {
        counts.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: " ")
    }
}
