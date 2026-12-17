import Foundation

/// One field of a diagnostics line. Only these shapes exist, so callers cannot pass free text: peers and IDs become
/// ephemeral tags, codes must look like identifiers, and every line is scrubbed again before it leaves.
public enum SyncDiagnosticValue: Sendable {
    /// A peer pin, written as a per-session tag (`peer-3fa1`).
    case peer(SHA256Hex)
    /// A document, plan, revision or epoch UUID, written as a per-session tag (`id-07c2`).
    case id(WireUUID)
    case count(Int)
    case flag(Bool)
    /// An enumeration value or error code (`[A-Za-z0-9_.-]`, at most 40 characters); anything else becomes `?`.
    case code(String)
}

/// The redacting diagnostics logger (RFC «Connection lifecycle»; e2e artifacts collect its lines). It never writes
/// titles, contents, keys, endpoints or persistent IDs: peers and IDs map to random tags that live only as long as this
/// instance (one app session), and `redact` removes any digest, UUID, long hex run or IP address that slips through.
/// Kotlin twin: SyncDiagnostics.kt.
public final class SyncDiagnostics: @unchecked Sendable {
    public static let capacity = 500

    private let lock = NSLock()
    private let sink: @Sendable (String) -> Void
    private let random: SyncRandom
    private var tags: [String: String] = [:]
    private var lines: [String] = []

    public init(random: SyncRandom = SyncSystemRandom(), sink: @escaping @Sendable (String) -> Void = { _ in }) {
        self.random = random
        self.sink = sink
    }

    /// The most recent lines (bounded), for the redacted diagnostics export.
    public var recent: [String] { lock.withLock { lines } }

    public func tag(peer: SHA256Hex) -> String { tag(key: "p:" + peer.string, prefix: "peer") }
    public func tag(id: WireUUID) -> String { tag(key: "i:" + id.string, prefix: "id") }

    public func record(_ event: String, _ fields: [(String, SyncDiagnosticValue)] = []) {
        var line = "sync " + Self.code(event)
        for (key, value) in fields {
            line += " " + Self.code(key) + "="
            switch value {
            case .peer(let pin): line += tag(peer: pin)
            case .id(let id): line += tag(id: id)
            case .count(let n): line += String(n)
            case .flag(let b): line += b ? "1" : "0"
            case .code(let c): line += Self.code(c)
            }
        }
        line = Self.redact(line)
        lock.withLock {
            lines.append(line)
            if lines.count > Self.capacity { lines.removeFirst(lines.count - Self.capacity) }
        }
        sink(line)
    }

    private func tag(key: String, prefix: String) -> String {
        lock.withLock {
            if let t = tags[key] { return t }
            var t: String
            repeat { t = prefix + "-" + random.hex(4) } while tags.values.contains(t)
            tags[key] = t
            return t
        }
    }

    static func code(_ s: String) -> String {
        guard !s.isEmpty, s.count <= 40,
              s.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || "_.-".unicodeScalars.contains($0) })
        else { return "?" }
        return s
    }

    private static let patterns: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"), "<uuid>"),
        (try! NSRegularExpression(pattern: "[0-9A-Fa-f]{12,}"), "<hex>"),
        (try! NSRegularExpression(pattern: "\\b\\d{1,3}(\\.\\d{1,3}){3}\\b"), "<ip>"),
        (try! NSRegularExpression(pattern: "\\b[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,7}\\b"), "<ip>"),
    ]

    /// Removes UUIDs, digests and other long hex runs, and IPv4/IPv6 addresses.
    public static func redact(_ line: String) -> String {
        var out = line
        for (re, replacement) in patterns {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: replacement)
        }
        return out
    }
}
