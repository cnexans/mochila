import ArgumentParser
import Foundation
import LienzoCore

/// Output formats of the CLI.
enum OutputFormat: String, ExpressibleByArgument, CaseIterable {
    case json, md, text
}

/// Options accepted by every command (`--actor`, `--intent`, `--home`).
struct CommonOptions: ParsableArguments {
    @Option(help: ArgumentHelp("Actor recorded on changes (default: $LIENZO_ACTOR or agent:cli). 'claude' becomes 'agent:claude'.",
                               valueName: "name"))
    var actor: String?

    @Option(help: ArgumentHelp("Intent recorded on the batch created by this command (shown in the app's activity panel).",
                               valueName: "text"))
    var intent: String?

    @Option(help: ArgumentHelp("Library directory (default: $LIENZO_HOME or ~/Library/Application Support/Lienzo).",
                               valueName: "dir"))
    var home: String?
}

/// `--format json|md|text`.
struct FormatOptions: ParsableArguments {
    @Option(help: ArgumentHelp("Output format: json, md or text (default: text on a terminal, json when piped).",
                               valueName: "json|md|text"))
    var format: OutputFormat?
}

/// Placement flags shared by commands that create cards.
struct PlacementOptions: ParsableArguments {
    @Option(help: ArgumentHelp("Exact position of the card's top-left corner.", valueName: "x,y"))
    var at: String?

    @Option(help: ArgumentHelp("Place next to this card (id, id prefix, title or lienzo:// link).", valueName: "item"))
    var near: String?

    @Option(help: ArgumentHelp("Side of --near: right or below.", valueName: "right|below"))
    var dir: PlacementDirection = .right

    @Option(help: ArgumentHelp("Card color: white, yellow, green, blue, red, purple (or default).", valueName: "color"))
    var color: String?

    func parsedColor() throws -> ItemColor? {
        try Parse.color(color) ?? nil
    }
}

extension PlacementDirection: ExpressibleByArgument {}
extension LayoutMode: ExpressibleByArgument {}
extension TraversalDirection: ExpressibleByArgument {}
extension BoardPermission: ExpressibleByArgument {}
extension BatchStatus: ExpressibleByArgument {}
extension ConnectionStyle: ExpressibleByArgument {}
extension ConnectionShape: ExpressibleByArgument {}
extension MarkdownImportMode: ExpressibleByArgument {}
extension ExportFormat: ExpressibleByArgument {}
extension ItemKind: ExpressibleByArgument {}

/// Small parsers shared by the CLI and the MCP server.
enum Parse {
    /// `"x,y"` -> (x, y).
    static func pair(_ raw: String, flag: String) throws -> (Double, Double) {
        let parts = raw.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let x = parts[0], let y = parts[1], x.isFinite, y.isFinite else {
            throw LienzoError(.invalid, "\(flag) expects two numbers separated by a comma, got '\(raw)'",
                              hint: "example: \(flag) 120,-40")
        }
        return (x, y)
    }

    /// Color name -> `.some(color)`, `default`/`none` -> `.some(nil)`, nil -> nil. Unknown names throw.
    static func color(_ raw: String?) throws -> ItemColor?? {
        guard let raw else { return nil }
        guard let parsed = ItemColor.parse(raw) else {
            throw LienzoError(.invalid, "unknown color '\(raw)'",
                              hint: "use white, yellow, green, blue, red, purple or default")
        }
        return .some(parsed)
    }

    /// Height flag: a number, or `auto` to clear.
    static func height(_ raw: String?) throws -> Double?? {
        guard let raw else { return nil }
        if ["auto", "none", "null", ""].contains(raw.lowercased()) { return .some(nil) }
        guard let v = Double(raw), v > 0, v.isFinite else {
            throw LienzoError(.invalid, "--h expects a positive number or 'auto', got '\(raw)'")
        }
        return .some(v)
    }

    /// `--font-size`: a number (8…400) or `default`.
    static func fontSize(_ raw: String?) throws -> Double?? {
        guard let raw else { return nil }
        if ["default", "auto", "none", "null", ""].contains(raw.lowercased()) { return .some(nil) }
        guard let v = Double(raw), v.isFinite else {
            throw LienzoError(.invalid, "--font-size expects a number or 'default', got '\(raw)'")
        }
        return .some(v)
    }

    static func positive(_ value: Double?, flag: String) throws -> Double? {
        guard let value else { return nil }
        guard value > 0, value.isFinite else { throw LienzoError(.invalid, "\(flag) must be a positive number") }
        return value
    }

    /// Reads a file argument; `-` reads stdin.
    static func readInput(_ path: String) throws -> Data {
        if path == "-" {
            return FileHandle.standardInput.readDataToEndOfFile()
        }
        let url = fileURL(path)
        do { return try Data(contentsOf: url) } catch {
            throw LienzoError(.io, "cannot read \(url.path): \(error.localizedDescription)")
        }
    }

    /// Expands `~` and makes relative paths absolute against the current directory.
    static func fileURL(_ path: String) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(expanded).standardizedFileURL
    }

    /// True for http(s) URLs.
    static func isRemoteURL(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.hasPrefix("http://") || l.hasPrefix("https://")
    }
}
