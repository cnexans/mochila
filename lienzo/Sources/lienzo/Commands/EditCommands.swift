import ArgumentParser
import Foundation
import LienzoCore

struct EditCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "edit",
        abstract: "Change a card: text (notes), title, url, color, size, font size (text elements), position or column.")

    @Argument(help: "Card reference (id, prefix, <board>#<title>, lienzo:// link).") var item: String
    @Option(help: "New markdown text (notes; '-' reads stdin).") var text: String?
    @Option(help: "New title (link/video/image/column; on a board card renames the board).") var title: String?
    @Option(help: "New URL (link/video).") var url: String?
    @Option(help: "New summary (link).") var summary: String?
    @Option(help: "Turn a note into an element: sticky, text, a shape or a system piece (list in 'add note --help'); 'note' for the plain card.")
    var element: String?
    @Option(name: .customLong("font-size"),
            help: ArgumentHelp("Size of the letters of a text element (8…400; default 18), or 'default'.", valueName: "n|default"))
    var fontSize: String?
    @Option(help: "Color: white, yellow, green, blue, red, purple, or default to clear.") var color: String?
    @Option(help: "Width in px.") var w: Double?
    @Option(help: ArgumentHelp("Height in px, or 'auto'.", valueName: "n|auto")) var h: String?
    @Option(help: "X position (takes the card out of its column).") var x: Double?
    @Option(help: "Y position (takes the card out of its column).") var y: Double?
    @Option(name: .customLong("in"), help: ArgumentHelp("Move the card into this column.", valueName: "column"))
    var column: String?
    @Option(help: "Position inside the column (0 = top; default append).") var index: Int?
    @Flag(help: "With --url: do not fetch the new page's preview (the card keeps only its URL and host).") var noFetch = false
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        var patch = ItemPatch()
        if let text {
            patch.text = text == "-" ? String(decoding: try Parse.readInput("-"), as: UTF8.self).trimmingCharacters(in: .newlines) : text
        }
        patch.title = title
        patch.url = url
        patch.summary = summary
        patch.element = try element.map(ElementPreset.required)
        patch.fontSize = try Parse.fontSize(fontSize)
        patch.color = try Parse.color(color)
        patch.w = try Parse.positive(w, flag: "--w")
        patch.h = try Parse.height(h)
        patch.x = x
        patch.y = y
        ctx.emit(try ctx.service(fetchMetadata: !noFetch).edit(item, patch: patch, column: column, columnIndex: index))
    }
}

struct MoveCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "move",
        abstract: "Move cards: to a position, by an offset, next to a card, into/out of a column, or to another board.")

    @Argument(help: "Cards to move (the first one anchors --to).") var items: [String]
    @Option(help: ArgumentHelp("Put the first card at x,y (others keep their offsets).", valueName: "x,y")) var to: String?
    @Option(help: ArgumentHelp("Translate by dx,dy.", valueName: "dx,dy")) var by: String?
    @Option(help: ArgumentHelp("Place next to this card.", valueName: "item")) var near: String?
    @Option(help: ArgumentHelp("Side of --near: right or below.", valueName: "right|below")) var dir: PlacementDirection = .right
    @Option(name: .customLong("in"), help: ArgumentHelp("Into this column.", valueName: "column")) var column: String?
    @Option(help: "Position inside the column (0 = top; default append).") var index: Int?
    @Flag(help: "Take the cards out of their column.") var out = false
    @Option(help: ArgumentHelp("Move the cards to another board.", valueName: "board")) var board: String?
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func validate() throws {
        let chosen = [to != nil, by != nil, near != nil, column != nil, out, board != nil].filter { $0 }.count
        guard chosen == 1 else {
            throw ValidationError("choose exactly one of --to, --by, --near, --in, --out, --board")
        }
        guard !items.isEmpty else { throw ValidationError("give at least one card") }
    }

    func run() throws {
        let ctx = CLIContext(common, output)
        let spec: MoveSpec
        if let to { let p = try Parse.pair(to, flag: "--to"); spec = .to(p.0, p.1) }
        else if let by { let p = try Parse.pair(by, flag: "--by"); spec = .by(p.0, p.1) }
        else if let near { spec = .near(near, dir) }
        else if let column { spec = .into(column, index) }
        else if let board { spec = .board(board) }
        else { spec = .out }
        ctx.emit(try ctx.service().move(items, to: spec))
    }
}

struct ConnectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "connect",
        abstract: "Draw an arrow between two cards of the same board (updates the label if it already exists).")

    @Argument(help: "From card.") var from: String
    @Argument(help: "To card (titles are looked up on the from card's board).") var to: String
    @Option(help: "Arrow label.") var label: String?
    @Option(help: "Arrow color.") var color: String?
    @Option(help: "solid | dashed | dotted") var style: ConnectionStyle?
    @Option(help: "straight | curved | elbow") var shape: ConnectionShape?
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().connect(from: from, to: to, label: label, color: try Parse.color(color) ?? nil, style: style,
                                           shape: shape))
    }
}

struct DisconnectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "disconnect",
        abstract: "Remove a connection: by connection id, or by its two cards.")

    @Argument(help: "Connection id, or the from card.") var first: String
    @Argument(help: "The to card (when the first argument is a card).") var second: String?
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().disconnect(first, second))
    }
}

struct RmCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rm",
        abstract: "Delete cards and/or connections (their connections go too). Undo with 'lienzo undo <batch>'.")

    @Argument(help: "Card or connection references.") var ids: [String]
    @Flag(help: "When deleting a board card, also delete the child board it opens.") var withBoard = false
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func validate() throws {
        guard !ids.isEmpty else { throw ValidationError("give at least one card or connection") }
    }

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().delete(ids, withBoards: withBoard))
    }
}

struct LayoutCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "layout",
        abstract: "Arrange cards: grid (rows), tree (follow connections left→right), cluster (group by color).")

    @Argument(help: "Board reference.") var board: String
    @Option(help: "grid | tree | cluster") var mode: LayoutMode = .grid
    @Option(parsing: .upToNextOption, help: "Only these cards (default: every card on the board).") var items: [String] = []
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().layout(board: board, mode: mode, items: items.isEmpty ? nil : items))
    }
}
