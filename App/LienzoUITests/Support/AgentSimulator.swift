import Foundation
import LienzoCore
import XCTest

/// Plays the AI agent that edits the library while the app is open.
///
/// Two backends, chosen once per test:
/// - **CLI** (the default): runs the real `lienzo` binary with `--home` pointing at the shared library.
///   This is the "App + agent" suite of docs/SPEC.md: a separate process writes, posts
///   `dev.lienzo.changed`, and the app reloads. The binary is `$LIENZO_CLI`; `make e2e-ui` copies the
///   freshly built CLI to `/private/tmp/lienzo-e2e-cli/lienzo` (inside the runner's sandbox exception,
///   see LienzoUITests.entitlements) and passes that path through `TEST_RUNNER_LIENZO_CLI`.
///   Without `LIENZO_CLI` the runner tries `<repo>/.build/debug/lienzo`.
/// - **Core**: only when `LIENZO_E2E_AGENT=core` is set explicitly. The runner writes through
///   `LienzoStore` itself with the agent actor (same code the CLI runs, same batch actor, same
///   distributed notification), and the CLI output comparisons of CA10 are skipped.
///
/// A CLI that cannot be found or does not start is a setup error (`AgentSimulator.init` throws), never a
/// silent switch to the core backend: otherwise CA1/CA10 would pass without the CLI ever running.
final class AgentSimulator {
    /// `Claude` in the app ("Claude · hace N s", "Claude conectado").
    static let actor = "agent:claude-code"

    enum Backend: CustomStringConvertible {
        case cli(URL)
        case core

        var description: String {
            switch self {
            case .cli(let url): return "CLI (\(url.path))"
            case .core: return "LienzoCore in the test runner"
            }
        }
    }

    /// Result of one agent batch.
    struct BatchResult {
        var batchId: String
        /// Ids of the created entities, in plan order.
        var createdIds: [String]
        /// `$name` → id for named plan ops.
        var refs: [String: String]
    }

    let library: SharedLibrary
    let backend: Backend

    init(library: SharedLibrary) throws {
        self.library = library
        self.backend = try Self.chooseBackend(home: library.home)
    }

    /// True when the core backend was requested with `LIENZO_E2E_AGENT=core`.
    static var coreBackendForced: Bool {
        ProcessInfo.processInfo.environment["LIENZO_E2E_AGENT"]?.lowercased() == "core"
    }

    var usesCLI: Bool {
        if case .cli = backend { return true }
        return false
    }

    // MARK: - Agent operations

    /// `lienzo add note <board> <text>` as the agent. Returns the card id and the batch id.
    func addNote(board: String, text: String, intent: String) throws -> (itemId: String, batchId: String) {
        switch backend {
        case .cli:
            let json = try runCLI(["add", "note", board, text, "--intent", intent])
            guard let id = json["item"]?["id"]?.stringValue, let batch = json["batch"]?.stringValue else {
                throw LienzoError(.invalid, "unexpected `lienzo add note` output: \(json)")
            }
            return (id, batch)
        case .core:
            let result = try library.store.write(actor: Self.actor, intent: intent) { w in
                try w.addNote(to: board, text: text)
            }
            guard let batch = result.batch else { throw LienzoError(.invalid, "the agent write recorded no batch") }
            return (result.value.id, batch.id)
        }
    }

    /// `lienzo apply <board> -f -` as the agent: ONE batch for the whole plan.
    func apply(board: String, plan: JSONValue, intent: String) throws -> BatchResult {
        let result: PlanResult
        switch backend {
        case .cli:
            let data = try LienzoJSON.compactEncoder.encode(plan)
            let json = try runCLI(["apply", board, "-f", "-", "--intent", intent], stdin: data)
            result = try json.decode(PlanResult.self)
        case .core:
            result = try library.store.apply(try Plan.parse(plan), board: board, actor: Self.actor, intent: intent)
        }
        guard let batch = result.batch else { throw LienzoError(.invalid, "the plan recorded no batch") }
        return BatchResult(batchId: batch, createdIds: result.created.map(\.id), refs: result.refs)
    }

    /// Runs a read-only CLI command and returns its JSON output, or nil with the core backend (only
    /// possible with `LIENZO_E2E_AGENT=core`).
    func cliJSON(_ arguments: [String]) throws -> JSONValue? {
        guard usesCLI else { return nil }
        return try runCLI(arguments)
    }

    // MARK: - CLI process

    private static func chooseBackend(home: URL) throws -> Backend {
        let environment = ProcessInfo.processInfo.environment
        if coreBackendForced { return .core }
        guard let binary = locateCLI(environment: environment) else {
            throw LienzoError(.notFound, "the `lienzo` CLI was not found (LIENZO_CLI=\(environment["LIENZO_CLI"] ?? "unset"))",
                              hint: "run the suite with `make e2e-ui`, or set LIENZO_E2E_AGENT=core to use the core backend")
        }
        // Probe: the binary must start and open the shared library (a read) from inside the runner sandbox.
        let probe: Execution
        do {
            probe = try execute(binary, ["boards"], home: home, stdin: nil, timeout: 20)
        } catch {
            throw LienzoError(.io, "the `lienzo` CLI at \(binary.path) cannot be started from the UI test runner: \(error)",
                              hint: "the sandboxed runner can only run binaries under /private/tmp (`make e2e-ui` copies it there)")
        }
        guard probe.status == 0 else {
            throw LienzoError(.io, "`lienzo boards` (\(binary.path)) exited \(probe.status) in the UI test runner: \(probe.stderr)",
                              hint: "the sandboxed runner can only run binaries under /private/tmp (`make e2e-ui` copies it there)")
        }
        return .cli(binary)
    }

    private static func locateCLI(environment: [String: String]) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let path = environment["LIENZO_CLI"], !path.isEmpty { candidates.append(URL(fileURLWithPath: path)) }
        // <repo>/App/LienzoUITests/Support/AgentSimulator.swift → <repo>/.build/debug/lienzo
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(repo.appendingPathComponent(".build/debug/lienzo"))
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    private struct Execution {
        var status: Int32
        var stdout: Data
        var stderr: String
    }

    private func runCLI(_ arguments: [String], stdin: Data? = nil) throws -> JSONValue {
        guard case .cli(let binary) = backend else { throw LienzoError(.invalid, "CLI backend not available") }
        let result = try Self.execute(binary, arguments + ["--actor", Self.actor], home: library.home, stdin: stdin, timeout: 60)
        guard result.status == 0 else {
            throw LienzoError(.invalid, "`lienzo \(arguments.joined(separator: " "))` exited \(result.status): \(result.stderr)")
        }
        do {
            return try LienzoJSON.decoder.decode(JSONValue.self, from: result.stdout)
        } catch {
            throw LienzoError(.invalid, "`lienzo \(arguments.joined(separator: " "))` printed non-JSON output: "
                              + String(decoding: result.stdout, as: UTF8.self))
        }
    }

    private static func execute(_ binary: URL, _ arguments: [String], home: URL, stdin: Data?,
                                timeout: TimeInterval) throws -> Execution {
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--home", home.path, "--format", "json"] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LIENZO_HOME"] = home.path
        environment["LIENZO_NO_NETWORK"] = "1"
        environment["LIENZO_NO_OPEN"] = "1"
        environment.removeValue(forKey: "LIENZO_ACTOR")
        process.environment = environment
        let output = Pipe(), errors = Pipe(), input = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input
        try process.run()

        var errorData = Data()
        let errorsRead = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errorData = errors.fileHandleForReading.readDataToEndOfFile()
            errorsRead.signal()
        }
        if let stdin { input.fileHandleForWriting.write(stdin) }
        try? input.fileHandleForWriting.close()
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        errorsRead.wait()
        return Execution(status: process.terminationStatus, stdout: outputData,
                         stderr: String(decoding: errorData, as: UTF8.self))
    }
}
