import Foundation
import LibretaCore

/// Line-flushed output helpers.
enum Console {
    private static let lock = NSLock()

    static func out(_ text: String) {
        write(text.hasSuffix("\n") ? text : text + "\n", to: stdout)
    }

    static func err(_ text: String) {
        write(text.hasSuffix("\n") ? text : text + "\n", to: stderr)
    }

    static func outData(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        data.withUnsafeBytes { buf in
            if let base = buf.baseAddress, buf.count > 0 { _ = fwrite(base, 1, buf.count, stdout) }
        }
        fflush(stdout)
    }

    private static func write(_ text: String, to stream: UnsafeMutablePointer<FILE>) {
        lock.lock(); defer { lock.unlock() }
        fputs(text, stream)
        fflush(stream)
    }
}

/// JSON error on stderr + exit code by error code.
enum ErrorReporter {
    static let usageExitCode: Int32 = 2

    static func report(_ error: LibretaError) -> Never {
        Console.err(CanonicalJSON.string(error.jsonObject))
        exit(error.code.exitCode)
    }

    static func reportUsage(_ message: String) -> Never {
        let inner: JSONValue = .object(["code": .string("usage"),
                                        "message": .string(message.isEmpty ? "Argumentos no válidos" : message),
                                        "hint": .string("libreta --help")])
        Console.err(CanonicalJSON.string(.object(["error": inner])))
        exit(usageExitCode)
    }
}
