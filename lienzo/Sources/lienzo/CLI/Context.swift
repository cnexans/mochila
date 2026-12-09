import Foundation
import LienzoCore

/// Per-invocation state: library, actor, output format.
struct CLIContext {
    let common: CommonOptions
    let format: OutputFormat?

    init(_ common: CommonOptions, _ format: FormatOptions? = nil) {
        self.common = common
        self.format = format?.format
    }

    var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// `--actor` > `$LIENZO_ACTOR` > `agent:cli`.
    var actor: String { Actor.normalize(common.actor ?? environment["LIENZO_ACTOR"]) }

    var location: LibraryLocation { LibraryLocation.resolve(home: common.home) }

    func openStore() throws -> LienzoStore {
        try LienzoStore(location: location)
    }

    func service(fetchMetadata: Bool = true) throws -> LienzoService {
        LienzoService(store: try openStore(), actor: actor, intent: common.intent, fetchMetadata: fetchMetadata)
    }

    /// Effective format: explicit `--format`, else text on a terminal and JSON when piped.
    var effectiveFormat: OutputFormat {
        if let format { return format }
        return Console.stdoutIsTTY ? .text : .json
    }

    /// Prints a command result in the effective format.
    func emit(_ output: Output, preferMarkdown: Bool = false) {
        switch effectiveFormat {
        case .json:
            Console.out(Console.stdoutIsTTY ? Console.jsonPretty(output.json) : Console.jsonLine(output.json))
        case .md:
            Console.out(output.markdown ?? output.text)
        case .text:
            Console.out(preferMarkdown ? (output.markdown ?? output.text) : output.text)
        }
    }
}
