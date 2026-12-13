import Foundation
import LibretaCore

/// Line-flushed output helpers.
enum Console {
    private static let lock = NSLock()

    static func out(_ text: String) { write(text.hasSuffix("\n") ? text : text + "\n", to: stdout) }

    static func err(_ text: String) { write(text.hasSuffix("\n") ? text : text + "\n", to: errStream) }

    /// A question on stderr without a newline (`confirm`).
    static func prompt(_ text: String) { write(text, to: errStream) }

    /// Where our own stderr lines go: `stderr`, or with `--json` a copy of it taken before [quietSystemStderr].
    nonisolated(unsafe) private static var errStream: UnsafeMutablePointer<FILE> = stderr

    /// With `--json`, stderr carries only our JSON error line: CoreGraphics' own diagnostics («CoreGraphics PDF has
    /// logged an error…», written straight to file descriptor 2 while a damaged PDF is read) would break a reader that
    /// parses it. Our lines keep going to the original stderr through a duplicate; descriptor 2 goes to /dev/null.
    static func quietSystemStderr() {
        let saved = dup(STDERR_FILENO)
        guard saved >= 0, let stream = fdopen(saved, "w") else { return }
        let null = open("/dev/null", O_WRONLY)
        guard null >= 0 else { fclose(stream); return }
        fflush(stderr)
        dup2(null, STDERR_FILENO)
        close(null)
        lock.lock(); errStream = stream; lock.unlock()
    }

    /// A status line on a terminal's stderr, rewritten in place (`nil` clears it). Cut to 100 characters so it never
    /// wraps on a common terminal.
    static func errLine(_ text: String?) {
        let t = text.map { $0.count > 100 ? String($0.prefix(99)) + "…" : $0 } ?? ""
        write("\r\u{1B}[K" + t, to: errStream)
    }

    private static func write(_ text: String, to stream: UnsafeMutablePointer<FILE>) {
        lock.lock(); defer { lock.unlock() }
        fputs(text, stream)
        fflush(stream)
    }
}

/// Errors on stderr + exit code by error code: with `--json` one JSON line `{"error":{code, message, hint?}}`; without
/// it «Error: <mensaje>» and the hint's lines (Implementation decisions «CLI human errors»).
enum ErrorReporter {
    static let usageExitCode: Int32 = 2
    static let partialExitCode: Int32 = 7

    /// Whether this invocation asked for JSON (`--json` anywhere before a `--`).
    static let json: Bool = {
        let args = CommandLine.arguments.dropFirst()
        return args.prefix { $0 != "--" }.contains("--json")
    }()

    static func report(_ error: LibretaError) -> Never {
        write(error.jsonObject, message: error.message, hint: error.hint)
        exit(error.code.exitCode)
    }

    static func reportUsage(_ message: String, hint: String = "lecturas --help") -> Never {
        let text = message.isEmpty ? "Argumentos no válidos" : message
        let inner: JSONValue = .object(["code": .string("usage"), "message": .string(text), "hint": .string(hint)])
        write(.object(["error": inner]), message: text, hint: hint)
        exit(usageExitCode)
    }

    static func write(_ object: JSONValue, message: String, hint: String?) {
        if json { Console.err(CanonicalJSON.string(object)); return }
        Console.err(humanText(message: message, hint: hint))
    }

    /// «Error: <mensaje>» then each hint line indented.
    static func humanText(message: String, hint: String?) -> String {
        var lines = ["Error: " + message.trimmingCharacters(in: .whitespacesAndNewlines)]
        for l in (hint ?? "").split(whereSeparator: \.isNewline) where !l.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.append("  " + l)
        }
        return lines.joined(separator: "\n")
    }
}

/// SIGINT: the first one sets the flag (batches stop between steps and the process exits 130); a second one exits at
/// once.
enum Interrupt {
    private static var flag: sig_atomic_t = 0
    private static var source: DispatchSourceSignal?

    static var isSet: Bool { flag != 0 }

    static func install() {
        signal(SIGINT, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        s.setEventHandler {
            if flag != 0 { exit(130) }
            flag = 1
        }
        s.resume()
        source = s
    }
}
