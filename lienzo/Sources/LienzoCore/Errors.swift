import Foundation

/// Stable, machine-readable error codes. CLI exit codes and MCP error payloads derive from these.
public enum LienzoErrorCode: String, Codable, Sendable, CaseIterable {
    /// A reference (path, id, prefix, title, deep link) matched nothing.
    case notFound = "not_found"
    /// A reference matched more than one entity; `candidates` lists them.
    case ambiguous
    /// An agent tried to write to a board whose permission is `readonly`.
    case readonly
    /// Reparenting would make a board its own ancestor.
    case cycle
    /// Invalid input (bad value, wrong kind, malformed plan, illegal state transition).
    case invalid
    /// File system error (library dir, assets, import/export files).
    case io
    /// SQLite error (including busy timeouts).
    case database
    /// Network error while fetching link metadata or downloading assets.
    case network
    /// Nothing was done because every entity involved changed later (e.g. `undo` where every change
    /// conflicts). The state is unchanged.
    case conflict

    /// Process exit code used by the CLI for this error code.
    public var exitCode: Int32 {
        switch self {
        case .notFound: return 3
        case .ambiguous: return 4
        case .readonly: return 5
        case .cycle: return 6
        case .conflict: return 7
        case .invalid: return 2
        case .io, .database, .network: return 1
        }
    }
}

/// A candidate listed by an `ambiguous` error.
public struct Candidate: Codable, Hashable, Sendable {
    public var id: String
    /// `board`, `item` or `connection`.
    public var entity: String
    public var title: String
    /// Board path (for boards) or path of the containing board (for items).
    public var path: String?

    public init(id: String, entity: String, title: String, path: String?) {
        self.id = id; self.entity = entity; self.title = title; self.path = path
    }
}

/// The single error type thrown by LienzoCore.
public struct LienzoError: Error, Codable, Hashable, Sendable, CustomStringConvertible, LocalizedError {
    public var code: LienzoErrorCode
    public var message: String
    public var hint: String?
    public var candidates: [Candidate]?

    public init(_ code: LienzoErrorCode, _ message: String, hint: String? = nil, candidates: [Candidate]? = nil) {
        self.code = code
        self.message = message
        self.hint = hint
        self.candidates = candidates
    }

    public var description: String { "\(code.rawValue): \(message)" }
    public var errorDescription: String? { message }

    /// `{"error":{"code","message","hint","candidates"}}` as used by the CLI (stderr) and MCP.
    public var jsonObject: JSONValue {
        var inner: [String: JSONValue] = ["code": .string(code.rawValue), "message": .string(message)]
        if let hint { inner["hint"] = .string(hint) }
        if let candidates {
            inner["candidates"] = .array(candidates.map { c in
                var o: [String: JSONValue] = ["id": .string(c.id), "entity": .string(c.entity), "title": .string(c.title)]
                if let p = c.path { o["path"] = .string(p) }
                return .object(o)
            })
        }
        return .object(["error": .object(inner)])
    }

    /// Wraps any error into a `LienzoError` (non-Lienzo errors become `io`/`invalid`).
    public static func wrap(_ error: Error) -> LienzoError {
        if let e = error as? LienzoError { return e }
        if error is DecodingError { return LienzoError(.invalid, "malformed JSON: \(error)") }
        if let url = error as? URLError { return LienzoError(.network, url.localizedDescription) }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain || ns.domain == NSPOSIXErrorDomain {
            return LienzoError(.io, ns.localizedDescription)
        }
        return LienzoError(.invalid, String(describing: error))
    }

    static func notFound(_ what: String, _ ref: String, hint: String? = nil) -> LienzoError {
        LienzoError(.notFound, "\(what) not found: \(ref)", hint: hint)
    }
}
