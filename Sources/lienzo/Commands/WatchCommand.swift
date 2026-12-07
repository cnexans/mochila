import ArgumentParser
import Foundation
import LienzoCore

struct WatchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "watch",
        abstract: "Stream changes as they happen: one JSON line per change (runs until killed).",
        discussion: """
        Wakes up on the dev.lienzo.changed notification and polls the change log every 200 ms, so it sees
        writes from the app, other CLI invocations and MCP servers. Each line is a change:
        {"seq","batchId","boardId","entity","entityId","op","actor","before","after","at"}.
        """)

    @Argument(help: "Only changes affecting this board.") var board: String?
    @Option(help: "Start after this change seq (default: only new changes). 0 replays the whole log.") var since: Int?
    @Option(help: "Exit after printing this many changes.") var count: Int?
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    final class Counter: @unchecked Sendable { var value = 0 }

    func validate() throws {
        if let count, count < 1 { throw ValidationError("--count must be >= 1") }
        if let since, since < 0 { throw ValidationError("--since must be >= 0") }
    }

    func run() throws {
        let ctx = CLIContext(common, output)
        let store = try ctx.openStore()
        let boardId = try board.map { try store.resolveBoard($0).id }
        let service = LienzoService(store: store, actor: ctx.actor)
        let human = ctx.format == .text || ctx.format == .md
        let printed = Counter()
        let limit = count
        let observer = ChangeObserver(store: store, since: since, boardId: boardId, pollInterval: 0.2, queue: .main) { changes in
            for change in changes {
                let line: String
                if human {
                    let s = service.changeSummary(change)
                    let title = s["title"]?.stringValue.map { " " + Text.quote(Text.line($0, max: 60)) } ?? ""
                    line = "#\(change.seq) \(change.actor) \(change.op.rawValue) \(change.entity.rawValue) \(change.entityId)\(title)"
                } else {
                    line = Console.jsonLine((try? JSONValue.from(change)) ?? .null)
                }
                guard Console.tryOut(line) else { Foundation.exit(0) }
                printed.value += 1
                if let limit, printed.value >= limit { Foundation.exit(0) }
            }
        }
        observer.start()
        withExtendedLifetime(observer) {
            while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
        }
    }
}
