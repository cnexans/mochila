import Foundation

/// Library version string reported by the CLI/MCP server.
public enum LienzoVersion {
    public static let current = "0.2.0"
    /// Current schema version (`PRAGMA user_version`).
    public static let schema = 3
}

/// Random short ids: 10 chars from an alphabet without ambiguous glyphs (no l, o, 0, 1).
public enum IDGenerator {
    public static let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")
    public static let length = 10

    public static func make() -> String {
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet[Int(rng.next(upperBound: UInt64(alphabet.count)))] })
    }

    /// True when `s` looks like a full id (10 chars of the alphabet).
    public static func isID(_ s: String) -> Bool {
        s.count == length && s.allSatisfy { alphabet.contains($0) }
    }

    /// True when `s` could be an id prefix (>= 4 chars of the alphabet).
    public static func isPrefix(_ s: String) -> Bool {
        s.count >= 4 && s.count <= length && s.allSatisfy { alphabet.contains($0) }
    }
}

/// Actor strings: `user` for the app, `agent:<name>` for CLI/MCP, `sync:<peer>` for changes another of the user's
/// devices sent (local sync applier).
public enum Actor {
    public static let user = "user"
    public static let defaultCLI = "agent:cli"

    /// Agents are every actor that is not the human user (`user` or `user:<name>`) nor a synced device (`sync:…`):
    /// synced edits are the user's own work from another device, never agent presence or highlights.
    public static func isAgent(_ actor: String) -> Bool {
        !(actor == user || actor.hasPrefix("user:") || isSync(actor))
    }

    /// Changes applied from another of the user's devices by local sync.
    public static func isSync(_ actor: String) -> Bool { actor.hasPrefix("sync:") }

    /// Normalizes CLI input: `claude` -> `agent:claude`, `user` stays `user`, empty -> `agent:cli`.
    public static func normalize(_ raw: String?) -> String {
        let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return defaultCLI }
        if s == user || s.hasPrefix("user:") || s.hasPrefix("agent:") { return s }
        return "agent:\(s)"
    }

    /// Human name: `agent:claude-code` -> `claude-code`, `user` -> `user`.
    public static func displayName(_ actor: String) -> String {
        if actor.hasPrefix("agent:") { return String(actor.dropFirst(6)) }
        if actor.hasPrefix("user:") { return String(actor.dropFirst(5)) }
        return actor
    }
}
