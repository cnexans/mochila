import Foundation

/// Stable, machine-readable error codes. CLI exit codes derive from these (docs/SPEC.md "Architecture").
public enum LibretaErrorCode: String, Codable, Sendable, CaseIterable {
    /// A reference (id, title, page number) matched nothing.
    case notFound = "not_found"
    /// Invalid input: bad value, malformed file, illegal state transition (e.g. a folder moved into itself).
    case invalid
    /// File system error (library directory, assets, import/export files).
    case io
    /// SQLite error (including busy timeouts) and other internal failures.
    case database
    /// Nothing to do: undo with an empty stack, redo after a new operation.
    case conflict

    /// Process exit code used by the CLI: 0 ok, 1 database/internal, 2 usage (ArgumentParser), 3 not found,
    /// 4 invalid input, 5 io, 6 conflict (nothing done).
    public var exitCode: Int32 {
        switch self {
        case .notFound: return 3
        case .invalid: return 4
        case .io: return 5
        case .database: return 1
        case .conflict: return 6
        }
    }
}

/// The single error type thrown by LibretaCore. `message` is Spanish and meant for users; `code` is for programs.
public struct LibretaError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
    public var code: LibretaErrorCode
    /// Spanish, user-facing.
    public var message: String
    /// Optional Spanish hint (what to do next).
    public var hint: String?

    public init(_ code: LibretaErrorCode, _ message: String, hint: String? = nil) {
        self.code = code
        self.message = message
        self.hint = hint
    }

    public var description: String { "\(code.rawValue): \(message)" }
    public var errorDescription: String? { message }

    /// `{"error":{"code","message","hint"?}}` as printed by the CLI on stderr and recorded by the conformance runners.
    public var jsonObject: JSONValue {
        var inner: [String: JSONValue] = ["code": .string(code.rawValue), "message": .string(message)]
        if let hint { inner["hint"] = .string(hint) }
        return .object(["error": .object(inner)])
    }

    /// Wraps any error into a `LibretaError` (non-Libreta errors become `io` / `invalid`).
    public static func wrap(_ error: Error) -> LibretaError {
        if let e = error as? LibretaError { return e }
        if error is DecodingError { return LibretaError(.invalid, "JSON no válido: \(error.localizedDescription)") }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain || ns.domain == NSPOSIXErrorDomain {
            return LibretaError(.io, ns.localizedDescription)
        }
        return LibretaError(.invalid, String(describing: error))
    }

    static func notFound(_ what: String, _ ref: String) -> LibretaError {
        LibretaError(.notFound, "No se encontró \(what): \(ref)")
    }

    static func invalid(_ message: String, hint: String? = nil) -> LibretaError {
        LibretaError(.invalid, message, hint: hint)
    }
}
