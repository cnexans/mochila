import ArgumentParser
import Foundation
import LienzoCore

struct TreeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tree",
        abstract: "Board hierarchy (from the roots or a board) with card counts; reference cards shown as ↗ leaves.")

    @Argument(help: "Start board (default: all root boards).") var path: String?
    @Option(help: "Levels of child boards to show (default: all).") var depth: Int?
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        if let depth, depth < 0 { throw LienzoError(.invalid, "--depth must be >= 0") }
        ctx.emit(try ctx.service().tree(path, depth: depth))
    }
}

struct LsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ls",
        abstract: "Cards of a board: id, kind, title, connection counts (→out ←in), column membership.")

    @Argument(help: "Board reference.") var board: String
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().ls(board))
    }
}

struct CatCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cat",
        abstract: "One card in full: content, board path, deep link and direct neighbors.")

    @Argument(help: "Card reference.") var item: String
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().cat(item))
    }
}

struct NeighborsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "neighbors",
        abstract: "Nodes reachable from a card or board (connections, refs, wiki links, child boards, containment), across boards.")

    @Argument(help: "Card or board reference.") var ref: String
    @Option(help: "Maximum hops.") var depth: Int = 1
    @Option(help: "in | out | both") var dir: TraversalDirection = .both
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().neighbors(ref, depth: depth, direction: dir))
    }
}

struct BacklinksCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backlinks",
        abstract: "Everything pointing at a board or card: ref cards, [[wiki]] links, parent boards, incoming connections.")

    @Argument(help: "Card or board reference.") var ref: String
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().backlinks(ref))
    }
}

struct PathCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "path",
        abstract: "Shortest path between two cards/boards across all edge kinds.")

    @Argument(help: "Start card or board.") var from: String
    @Argument(help: "End card or board.") var to: String
    @Flag(help: "Only follow edges in their direction (default: undirected).") var directed = false
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().path(from: from, to: to, directed: directed))
    }
}

struct SearchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Full-text search over cards and board titles (prefix match, accent/case-insensitive).")

    @Argument(help: "Search text.") var query: String
    @Option(help: "Only this board (and its direct child board titles).") var board: String?
    @Option(help: "Only this card kind: note, link, video, image, board, ref, column.") var kind: ItemKind?
    @Option(help: "Maximum results.") var limit: Int = 50
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().search(query, board: board, kind: kind, limit: limit))
    }
}

struct OpenCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "open",
        abstract: "Open a board or card in the Lienzo app (lienzo:// deep link).")

    @Argument(help: "Board or card reference.") var ref: String
    @Flag(help: "Only print the deep link; do not launch the app.") var dryRun = false
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        let store = try ctx.openStore()
        let url: String
        switch try store.resolve(ref) {
        case .board(let b): url = b.deepLink
        case .item(let i): url = i.deepLink
        case .connection(let c): url = DeepLink.item(boardId: c.boardId, itemId: c.fromId)
        case .root: throw LienzoError(.invalid, "'/' cannot be opened", hint: "pass a board or card")
        }
        let suppressed = dryRun || ["1", "true", "yes"].contains((ctx.environment["LIENZO_NO_OPEN"] ?? "").lowercased())
        if !suppressed {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = [url]
            do { try p.run() } catch { throw LienzoError(.io, "cannot run /usr/bin/open: \(error.localizedDescription)") }
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                throw LienzoError(.io, "open \(url) failed (status \(p.terminationStatus))",
                                  hint: "is the Lienzo app installed? (make install)")
            }
        }
        ctx.emit(Output(json: .object(["url": .string(url), "opened": .bool(!suppressed)]),
                        text: suppressed ? url : "Opened \(url)"))
    }
}
