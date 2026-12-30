import ArgumentParser
import Foundation
import LienzoCore

struct AddCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Add a card to a board (auto-placed without overlapping unless --at/--near/--in).",
        subcommands: [Note.self, Link.self, Image.self, Board.self, Column.self])

    struct Note: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "note",
            abstract: "Add a markdown note. First line = title. '[[Board]]' / '[[Board#Card]]' create wiki links.",
            discussion: "Elements (--element): \(ElementPreset.ids.joined(separator: ", ")).")

        @Argument(help: "Board reference.") var board: String
        @Argument(help: "Markdown text ('-' reads stdin).") var text: String
        @Option(name: .customLong("in"), help: ArgumentHelp("Put the card inside this column.", valueName: "column"))
        var column: String?
        @Option(help: "Draw it as a sticky note, free text, a shape or a system piece (queue, database…; list below).")
        var element: String?
        @Option(name: .customLong("font-size"),
                help: ArgumentHelp("Size of the letters of free text (8…400, default 18; implies --element text). Good for headings.", valueName: "n"))
        var fontSize: Double?
        @Option(help: "Width in px (default 220, or the element's own).") var w: Double?
        @OptionGroup var placement: PlacementOptions
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            let body = text == "-" ? String(decoding: try Parse.readInput("-"), as: UTF8.self)
                .trimmingCharacters(in: .newlines) : text
            ctx.emit(try ctx.service().addNote(board: board, text: body, element: element, fontSize: fontSize, input: try placement.cardInput(column: column, w: w)))
        }
    }

    struct Link: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "link",
            abstract: "Add a link card with a preview (title, summary, image or site icon, fetched from the page). YouTube URLs become video cards.",
            discussion: """
            The card is written at once; the preview is fetched (8 s per request) and stored in the same batch, so
            `lienzo undo <batch>` removes both. Images are kept in the library (offline, inside .lienzo exports).
            Pages that cannot be read get a title made from the URL. Re-fetch later with `lienzo refresh <card>`.
            """)

        @Argument(help: "Board reference.") var board: String
        @Argument(help: "URL (https:// added when missing).") var url: String
        @Option(help: "Card title (kept; the rest of the preview is still fetched).") var title: String?
        @Flag(help: "Do not fetch the preview over the network (the card keeps only its URL and host).") var noFetch = false
        @Option(name: .customLong("in"), help: ArgumentHelp("Put the card inside this column.", valueName: "column"))
        var column: String?
        @Option(help: "Width in px.") var w: Double?
        @OptionGroup var placement: PlacementOptions
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service(fetchMetadata: !noFetch)
                .addLink(board: board, url: url, title: title, input: try placement.cardInput(column: column, w: w)))
        }
    }

    struct Image: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "image",
            abstract: "Add an image card from a local file or an http(s) URL (stored in the library).")

        @Argument(help: "Board reference.") var board: String
        @Argument(help: "Image file path or http(s) URL.") var source: String
        @Option(help: "Caption/title.") var title: String?
        @Option(name: .customLong("in"), help: ArgumentHelp("Put the card inside this column.", valueName: "column"))
        var column: String?
        @Option(help: "Width in px (height follows the aspect ratio).") var w: Double?
        @OptionGroup var placement: PlacementOptions
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().addImage(board: board, source: source, title: title,
                                                input: try placement.cardInput(column: column, w: w)))
        }
    }

    struct Board: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "board",
            abstract: "Add a child board (creates the board and its card on this board).")

        @Argument(help: "Parent board reference.") var board: String
        @Argument(help: "Title of the new child board.") var title: String
        @OptionGroup var placement: PlacementOptions
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().createBoard(title: title, parent: board, input: try placement.cardInput()))
        }
    }

    struct Column: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "column",
            abstract: "Add a column (a titled stack of cards; put cards in it with --in or 'move --in').")

        @Argument(help: "Board reference.") var board: String
        @Argument(help: "Column title.") var title: String
        @Option(help: "Width in px (default 260).") var w: Double?
        @OptionGroup var placement: PlacementOptions
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().addColumn(board: board, title: title, input: try placement.cardInput(w: w)))
        }
    }
}

struct LinkCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "link",
        abstract: "Add a reference card (↗) on a board pointing to another board or to a card in it. Cycles are fine.")

    @Argument(help: "Board that receives the reference card.") var board: String
    @Option(help: ArgumentHelp("Target: board reference, or <board>#<card title or id>, or a card id.", valueName: "target"))
    var to: String
    @OptionGroup var placement: PlacementOptions
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().link(board: board, to: to, input: try placement.cardInput()))
    }
}

struct RefreshCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "refresh",
        abstract: "Fetch the preview of a link or video card again (title, summary, image, site icon) as one batch.",
        discussion: """
        Replaces the card's preview with what the page has now. If the page cannot be read, the card keeps its data.
        """)

    @Argument(help: "Link or video card reference.") var card: String
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().refreshLink(card))
    }
}
