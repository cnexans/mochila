import Foundation
import LienzoCore

/// Unbuffered-by-line output helpers. Every line is flushed immediately so that long-running
/// commands (`watch`, `mcp`) are usable through pipes.
enum Console {
    static let stdoutIsTTY: Bool = isatty(STDOUT_FILENO) != 0
    private static let lock = NSLock()

    /// Writes `text` to stdout followed by a newline (unless it already ends with one) and flushes.
    static func out(_ text: String) {
        write(text.hasSuffix("\n") ? text : text + "\n", to: stdout)
    }

    /// Writes a line to stdout; returns false when stdout is gone (closed pipe).
    @discardableResult
    static func tryOut(_ text: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let line = text.hasSuffix("\n") ? text : text + "\n"
        guard fputs(line, stdout) >= 0 else { return false }
        return fflush(stdout) == 0
    }

    /// Writes raw bytes to stdout and flushes.
    static func outData(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        data.withUnsafeBytes { buf in
            if let base = buf.baseAddress, buf.count > 0 { _ = fwrite(base, 1, buf.count, stdout) }
        }
        fflush(stdout)
    }

    /// Writes `text` to stderr followed by a newline and flushes.
    static func err(_ text: String) {
        write(text.hasSuffix("\n") ? text : text + "\n", to: stderr)
    }

    private static func write(_ text: String, to stream: UnsafeMutablePointer<FILE>) {
        lock.lock(); defer { lock.unlock() }
        fputs(text, stream)
        fflush(stream)
    }

    /// Compact (single line) JSON text with sorted keys and unix-second dates.
    static func jsonLine(_ value: JSONValue) -> String {
        value.description
    }

    /// Pretty-printed JSON text.
    static func jsonPretty(_ value: JSONValue) -> String {
        (try? LienzoJSON.string(value, pretty: true)) ?? value.description
    }
}

/// Error reporting shared by the CLI entry point: JSON `{"error":{...}}` on stderr, exit code by error code.
enum ErrorReporter {
    /// Exit code for usage errors (bad flags/arguments).
    static let usageExitCode: Int32 = 2

    static func report(_ error: LienzoError) -> Never {
        Console.err(Console.jsonLine(error.jsonObject))
        exit(error.code.exitCode)
    }

    static func reportUsage(message: String, hint: String?) -> Never {
        var inner: [String: JSONValue] = ["code": .string("usage"), "message": .string(message)]
        if let hint { inner["hint"] = .string(hint) }
        Console.err(Console.jsonLine(.object(["error": .object(inner)])))
        exit(usageExitCode)
    }
}
