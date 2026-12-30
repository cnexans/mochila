import ArgumentParser
import Foundation
import LienzoCore

struct LienzoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "lienzo",
        abstract: "Read, navigate and edit Lienzo boards (visual maps of notes, links, images and videos).",
        discussion: """
        References: board path (/Research/Launch Q1), id or unique id prefix (>= 4 chars), unique board title,
        <board>#<card title or id>, or a deep link (lienzo://b/<board>[#<card>]).
        Output is JSON when piped (or with --format json); errors are {"error":{"code","message","hint"}} on stderr.
        Exit codes: 0 ok, 1 other, 2 usage/invalid, 3 not found, 4 ambiguous, 5 readonly, 6 cycle, 7 conflict (nothing done).
        Global options (any command): --format json|md|text, --actor <name>, --intent "<text>", --home <dir>.
        """,
        version: LienzoVersion.current,
        subcommands: [
            BoardsCommand.self, BoardCommand.self, FoldersCommand.self, FolderCommand.self, ShowCommand.self,
            AddCommand.self, EditCommand.self, RefreshCommand.self, MoveCommand.self, ConnectCommand.self, DisconnectCommand.self,
            RmCommand.self, LinkCommand.self, MvCommand.self,
            TreeCommand.self, LsCommand.self, CatCommand.self, NeighborsCommand.self, BacklinksCommand.self, PathCommand.self,
            LayoutCommand.self, ApplyCommand.self, ImportCommand.self, ExportCommand.self, SearchCommand.self,
            ActivityCommand.self, UndoCommand.self, BatchesCommand.self, AcceptCommand.self, DiscardCommand.self,
            WatchCommand.self, OpenCommand.self, MCPCommand.self, SkillCommand.self, VersionCommand.self, SyncCommand.self, TrashCommand.self,
        ])
}

struct VersionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "version", abstract: "Print the CLI version.")

    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        let json: JSONValue = .object([
            "name": .string("lienzo"), "version": .string(LienzoVersion.current), "schema": .int(LienzoVersion.schema),
            "home": .string(ctx.location.path),
        ])
        ctx.emit(Output(json: json, text: "lienzo \(LienzoVersion.current) (schema \(LienzoVersion.schema)) · library \(ctx.location.path)"))
    }
}

struct MCPCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the MCP server on stdio (JSON-RPC 2.0, newline-delimited).",
        discussion: """
        Register with Claude Code:  claude mcp add lienzo -- lienzo mcp
        Each tool call is one batch recorded with actor agent:<client name> (override with --actor).
        """)

    @OptionGroup var common: CommonOptions
    @Flag(help: "Do not fetch link previews over the network (refresh_link then fails).") var noFetch = false

    func run() throws {
        let ctx = CLIContext(common, nil)
        let explicitActor = common.actor.map { Actor.normalize($0) }
        let server = MCPServer(location: ctx.location, actorOverride: explicitActor, defaultIntent: common.intent,
                               fetchMetadata: !noFetch)
        server.run()
    }
}

/// Rewrites argv before ArgumentParser sees it:
/// - moves global options written before the subcommand (`lienzo --format json boards`) after it;
/// - protects values that start with `-` (checklists `- [ ] task`, negative numbers `-40,10`), which
///   ArgumentParser would otherwise read as unknown options.
enum ArgumentRewriter {
    /// Options of the CLI that take no value (a `-…` token after them is not their value).
    static let flags: Set<String> = [
        "--directed", "--dry-run", "--full", "--no-fetch", "--out", "--with-assets", "--with-board", "--with-children",
        "--help", "-h", "--version",
    ]

    /// Full rewrite used by `main.swift`.
    static func rewrite(_ args: [String]) -> [String] {
        protectDashValues(hoistGlobalOptions(args))
    }

    /// True for tokens that can name an option: `--name`, `--name=value`, `-x`, `-xy`.
    static func isOptionName(_ a: String) -> Bool {
        if a.hasPrefix("--") {
            let name = a.dropFirst(2).prefix { $0 != "=" }
            guard let first = name.first, first.isASCII, first.isLetter else { return false }
            return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
        guard a.hasPrefix("-") else { return false }
        let rest = a.dropFirst()
        return !rest.isEmpty && rest.allSatisfy { $0.isASCII && $0.isLetter }
    }

    /// A token starting with `-` that cannot be an option (`- [ ] x`, `-5 grados`, `-40,10`).
    static func isDashValue(_ a: String) -> Bool {
        a.hasPrefix("-") && a != "-" && a != "--" && !isOptionName(a)
    }

    /// After a value-taking long option the token becomes `--option=value`; as a positional it is
    /// moved behind a `--` terminator (keeping the order of positionals), so `lienzo add note B
    /// "- [ ] x" --color yellow` and `lienzo edit c --text "- [x] done"` parse as intended.
    static func protectDashValues(_ args: [String]) -> [String] {
        var out: [String] = []
        var positionals: [String] = []
        for (i, a) in args.enumerated() {
            if a == "--" {
                return out + ["--"] + positionals + args[(i + 1)...]
            }
            guard isDashValue(a) else { out.append(a); continue }
            if let prev = out.last, prev.hasPrefix("--"), isOptionName(prev), !prev.contains("="), !flags.contains(prev) {
                out[out.count - 1] = prev + "=" + a
            } else if let prev = out.last, !prev.hasPrefix("--"), isOptionName(prev), !flags.contains(prev) {
                out.append(a)   // value of a short option (`-o`, `-f`): left as is
            } else {
                positionals.append(a)
            }
        }
        return positionals.isEmpty ? out : out + ["--"] + positionals
    }

    /// `lienzo <sub> [<sub>…]` prefix of `args` naming real (sub)commands, for usage hints.
    static func commandPath(_ args: [String]) -> [String] {
        var path: [String] = []
        var current: [ParsableCommand.Type] = LienzoCommand.configuration.subcommands
        for a in args where !a.hasPrefix("-") {
            guard let match = current.first(where: { $0._commandName == a }) else { break }
            path.append(a)
            current = match.configuration.subcommands
        }
        return path
    }

    static let globalOptions: Set<String> = ["--format", "--actor", "--intent", "--home"]

    static func hoistGlobalOptions(_ args: [String]) -> [String] {
        var hoisted: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            guard a.hasPrefix("--") else { break }
            let name = a.split(separator: "=", maxSplits: 1).first.map(String.init) ?? a
            guard globalOptions.contains(name) else { break }
            hoisted.append(a)
            if !a.contains("="), i + 1 < args.count {
                hoisted.append(args[i + 1])
                i += 2
            } else {
                i += 1
            }
        }
        guard !hoisted.isEmpty, i < args.count else { return args }
        var rest = Array(args[i...])
        // Right after the (sub)command path, so an option of the same name written after the subcommand still wins
        // (the last value of an option is the one kept).
        var current: [ParsableCommand.Type] = LienzoCommand.configuration.subcommands
        var path: [String] = []
        for a in rest {
            guard let match = current.first(where: { $0._commandName == a }) else { break }
            path.append(a)
            current = match.configuration.subcommands
        }
        // `export` has a --format of its own (md|json|lienzo, the file's format): a global --format written before the
        // subcommand only says how the command reports, so it becomes the hidden --output-format there.
        if path == ["export"] {
            var k = 0
            while k < hoisted.count {
                if hoisted[k] == "--format" { hoisted[k] = "--output-format" }
                else if hoisted[k].hasPrefix("--format=") { hoisted[k] = "--output-format=" + hoisted[k].dropFirst("--format=".count) }
                k += hoisted[k].contains("=") ? 1 : 2
            }
        }
        rest.insert(contentsOf: hoisted, at: path.count)
        return rest
    }
}
