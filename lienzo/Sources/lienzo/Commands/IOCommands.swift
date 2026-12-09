import ArgumentParser
import Foundation
import LienzoCore

struct ApplyCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apply",
        abstract: "Apply a JSON plan of ops in ONE transaction and ONE batch; any failure writes nothing.",
        discussion: """
        Plan: [op, ...] or {"intent": "...", "board": "<ref>", "ops": [op, ...]}.
        Ops: add, edit, move, connect, disconnect, rm, link, board_new, rename_board, layout.
        Name created things with "ref": "x" and use "$x" later (e.g. "near": "$x", "from": "$x").
        Example: [{"op":"add","text":"Idea","ref":"a","color":"yellow"},
                  {"op":"add","text":"Detail","ref":"b","near":"$a","dir":"right"},
                  {"op":"connect","from":"$a","to":"$b","label":"explains"}]
        Output: {"batch","status","refs":{"name":"id"},"created":[...],"changes"}.
        """)

    @Argument(help: "Plan board (optional when the plan has \"board\").") var board: String?
    @Option(name: [.short, .customLong("file")], help: ArgumentHelp("Plan file, or '-' for stdin.", valueName: "plan.json|-"))
    var file: String
    @Flag(help: "Validate and report what would happen, then roll back (nothing is written).") var dryRun = false
    @Flag(help: "Do not fetch link metadata over the network.") var noFetch = false
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        let plan = try Plan.parse(try Parse.readInput(file))
        ctx.emit(try ctx.service(fetchMetadata: !noFetch).apply(plan, board: board, dryRun: dryRun))
    }
}

struct ImportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: "Import markdown (as a connected mind map or a grid of notes) or a .lienzo file.",
        discussion: """
        Markdown: headings and bullets become notes. --as mindmap connects parent -> child and lays out a tree;
        --as notes makes one note per heading section. Without --board a new board is created (titled by the
        first '# ' heading or --title) under --parent (default: root).
        .lienzo: boards, cards, connections and images are imported with new ids under --parent; --link-from
        adds a reference card to the imported root on that board.
        """)

    @Argument(help: "File to import (.md / .markdown / .txt, .lienzo, or '-' for markdown on stdin).") var file: String
    @Option(help: "Markdown: import into this existing board.") var board: String?
    @Option(name: .customLong("as"), help: "Markdown mode: mindmap | notes.") var mode: MarkdownImportMode = .mindmap
    @Option(help: "Markdown: title of the new board.") var title: String?
    @Option(help: "Parent board of the new/imported board ('/' = root).") var parent: String?
    @Option(help: ".lienzo: add a reference card to the imported board on this board.") var linkFrom: String?
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        let data = try Parse.readInput(file)
        let service = try ctx.service()
        if Self.isArchive(path: file, data: data) {
            if board != nil {
                throw LienzoError(.invalid, "--board applies to markdown imports", hint: "use --parent and --link-from for .lienzo files")
            }
            ctx.emit(try service.importArchive(data, parent: parent, linkFrom: linkFrom))
        } else {
            if linkFrom != nil { throw LienzoError(.invalid, "--link-from applies to .lienzo imports") }
            guard let text = String(data: data, encoding: .utf8) else {
                throw LienzoError(.invalid, "\(file) is not UTF-8 text", hint: "import markdown (.md) or .lienzo files")
            }
            ctx.emit(try service.importMarkdown(text, board: board, title: title, parent: parent, mode: mode))
        }
    }

    /// `.lienzo` extension, or a JSON document declaring `"format": "lienzo"`.
    static func isArchive(path: String, data: Data) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "lienzo" { return true }
        guard ext == "json" || ext.isEmpty || path == "-" else { return false }
        guard let first = data.first(where: { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09) }), first == UInt8(ascii: "{") else {
            return false
        }
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        return head.contains("\"format\":\"lienzo\"") || head.contains("\"format\" : \"lienzo\"") || head.contains("\"format\": \"lienzo\"")
    }
}

struct ExportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Export a board as markdown, JSON (structure without image bytes) or .lienzo (with images).")

    @Argument(help: "Board reference.") var board: String
    @Option(help: ArgumentHelp("md | json | lienzo (default: from the -o extension, else md).", valueName: "md|json|lienzo"))
    var format: ExportFormat?
    @Flag(help: "Include all descendant boards.") var withChildren = false
    @Option(name: [.short, .customLong("output")], help: ArgumentHelp("Write to this file instead of stdout.", valueName: "file"))
    var outputFile: String?
    @OptionGroup var common: CommonOptions
    /// A global `--format` written before `export` (`lienzo --format json export …`), moved here by `ArgumentRewriter`:
    /// how the summary of a written file is reported, never the file's format.
    @Option(name: .customLong("output-format"), help: .hidden) var outputFormat: OutputFormat?

    func run() throws {
        let ctx = CLIContext(common, nil)
        var fmt = format
        if fmt == nil, let outputFile {
            switch (outputFile as NSString).pathExtension.lowercased() {
            case "lienzo": fmt = .lienzo
            case "json": fmt = .json
            default: fmt = .md
            }
        }
        let exportFormat = fmt ?? .md
        let service = try ctx.service()
        let (b, data) = try service.export(board: board, format: exportFormat, withChildren: withChildren)
        guard let outputFile else {
            Console.outData(data)
            if exportFormat == .md, data.last != UInt8(ascii: "\n") { Console.outData(Data("\n".utf8)) }
            return
        }
        let url = Parse.fileURL(outputFile)
        do { try data.write(to: url, options: .atomic) } catch {
            throw LienzoError(.io, "cannot write \(url.path): \(error.localizedDescription)")
        }
        let json: JSONValue = .object(["path": .string(url.path), "format": .string(exportFormat.rawValue),
                                       "bytes": .int(data.count), "board": .string(b.id),
                                       "withChildren": .bool(withChildren)])
        let out = Output(json: json, text: "Exported \(service.boardPath(b.id)) as \(exportFormat.rawValue) to \(url.path) (\(data.count) bytes)")
        let asJSON = outputFormat.map { $0 == .json } ?? !Console.stdoutIsTTY
        Console.out(asJSON ? Console.jsonLine(out.json) : out.text)
    }
}
