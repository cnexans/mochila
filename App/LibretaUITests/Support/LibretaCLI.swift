import Foundation
import XCTest

/// The `libreta` CLI as a second process on the same library (CA2: what the app stored, read by another program).
/// `make e2e-ui` copies the debug build to /private/tmp/libreta-e2e-cli (the sandboxed runner may only execute
/// files there) and passes its path in `LIBRETA_CLI`.
struct LibretaCLI {
    let executable: URL
    let home: URL

    init(home: URL) throws {
        let env = ProcessInfo.processInfo.environment["LIBRETA_CLI"].flatMap { $0.isEmpty ? nil : $0 } ?? "/private/tmp/libreta-e2e-cli/libreta"
        guard FileManager.default.isExecutableFile(atPath: env) else {
            throw XCTSkip("libreta CLI not found at \(env) (run through `make e2e-ui`)")
        }
        executable = URL(fileURLWithPath: env)
        self.home = home
    }

    /// Runs `libreta <arguments> --home <home> --json` and returns the parsed JSON.
    func json(_ arguments: [String]) throws -> Any {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments + ["--home", home.path, "--json"]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "libreta-cli", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: errData, as: UTF8.self)])
        }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// The base64 point blobs of the strokes of a page, in z order (`libreta show <nb> --page N --json`).
    func strokeBlobs(_ notebook: String, page: Int) throws -> [String] {
        let doc = try json(["show", notebook, "--page", "\(page)"]) as? [String: Any]
        let elements = (doc?["elements"] as? [[String: Any]]) ?? (doc?["page"] as? [String: Any])?["elements"] as? [[String: Any]] ?? []
        return elements.compactMap { $0["stroke"] as? String }
    }
}
