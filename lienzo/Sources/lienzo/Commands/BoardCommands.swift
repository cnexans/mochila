import ArgumentParser
import Foundation
import LienzoCore

struct BoardsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "boards",
        abstract: "List all boards in tree order with card counts.")

    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().boards())
    }
}

struct BoardCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "board",
        abstract: "Create, rename, delete boards and set their agent permission.",
        subcommands: [New.self, Rename.self, Remove.self, Permission.self, Info.self])

    struct New: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "new",
            abstract: "Create a board (a root board, or a child board with its card in --parent).")

        @Argument(help: "Board title (single line, no '/').") var title: String
        @Option(help: ArgumentHelp("Parent board (path, id, title or lienzo:// link). Omit or '/' for a root board.", valueName: "board"))
        var parent: String?
        @Option(help: ArgumentHelp("Folder for a new top-level board (folder path /A/B, id or title). Not with --parent.", valueName: "folder"))
        var folder: String?
        @OptionGroup var placement: PlacementOptions
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().createBoard(title: title, parent: parent, folder: folder, input: try placement.cardInput()))
        }
    }

    struct Rename: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "rename", abstract: "Rename a board.")
        @Argument(help: "Board reference.") var board: String
        @Argument(help: "New title.") var title: String
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().renameBoard(board, title: title))
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "rm",
            abstract: "Delete a board, its sub-boards and all their cards (soft delete; undoable with 'lienzo undo').")
        @Argument(help: "Board reference.") var board: String
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().deleteBoard(board))
        }
    }

    struct Permission: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "permission",
            abstract: "Set what agents may do on a board: free (edit), confirm (batches wait for approval), readonly.")
        @Argument(help: "Board reference.") var board: String
        @Argument(help: "free | confirm | readonly") var permission: BoardPermission
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().setPermission(board, permission))
        }
    }

    struct Info: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "info",
            abstract: "Board summary: path, children, boards/cards linking here, and what it links to.")
        @Argument(help: "Board reference.") var board: String
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().boardInfo(board))
        }
    }
}

struct MvCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mv",
        abstract: "Move a board into another board (its card moves to the new parent), into a folder, or to the root. Rejects cycles.")

    @Argument(help: "Board to move.") var board: String
    @Option(help: ArgumentHelp("New parent board, or '/' for the root (outside any folder).", valueName: "board|/"))
    var parent: String?
    @Option(help: ArgumentHelp("Folder to put the board in (folder path /A/B, id or title); it becomes a top-level board.", valueName: "folder"))
    var folder: String?
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().moveBoard(board, parent: parent, folder: folder))
    }
}

struct FoldersCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "folders",
        abstract: "List all folders in tree order with their board and folder counts.")

    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().folders())
    }
}

struct FolderCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "folder",
        abstract: "Create, rename, move and delete folders (sidebar containers of boards; they have no canvas).",
        subcommands: [New.self, Rename.self, Move.self, Remove.self])

    struct New: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "new", abstract: "Create a folder (at the root, or inside --parent).")
        @Argument(help: "Folder title (single line, no '/').") var title: String
        @Option(help: ArgumentHelp("Parent folder (folder path /A/B, id or title). Omit or '/' for the root.", valueName: "folder"))
        var parent: String?
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().createFolder(title: title, parent: parent))
        }
    }

    struct Rename: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "rename", abstract: "Rename a folder.")
        @Argument(help: "Folder reference (folder path /A/B, id or title).") var folder: String
        @Argument(help: "New title.") var title: String
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().renameFolder(folder, title: title))
        }
    }

    struct Move: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "mv", abstract: "Move a folder into another folder, or to the root. Rejects cycles.")
        @Argument(help: "Folder reference (folder path /A/B, id or title).") var folder: String
        @Option(help: ArgumentHelp("New parent folder, or '/' for the root.", valueName: "folder|/"))
        var parent: String
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().moveFolder(folder, parent: parent))
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "rm",
            abstract: "Delete a folder with the folders and boards inside it (soft delete; undoable with 'lienzo undo' or 'lienzo trash restore').")
        @Argument(help: "Folder reference (folder path /A/B, id or title).") var folder: String
        @OptionGroup var common: CommonOptions
        @OptionGroup var output: FormatOptions

        func run() throws {
            let ctx = CLIContext(common, output)
            ctx.emit(try ctx.service().deleteFolder(folder))
        }
    }
}

struct ShowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Read a whole board: markdown outline (cards by column, connections, ids) or JSON.")

    @Argument(help: "Board reference (path, id, title, lienzo:// link).") var board: String
    @Option(help: "Also include linked child/ref boards up to this many levels.") var depth: Int = 0
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().show(board, depth: depth), preferMarkdown: true)
    }
}

extension PlacementOptions {
    func cardInput(column: String? = nil, w: Double? = nil, h: Double? = nil) throws -> CardInput {
        var input = CardInput()
        if let at { input.at = try Parse.pair(at, flag: "--at") }
        input.near = near
        input.dir = dir
        input.color = try parsedColor()
        input.column = column
        input.w = try Parse.positive(w, flag: "--w")
        input.h = try Parse.positive(h, flag: "--h")
        if input.at != nil && input.near != nil { throw LienzoError(.invalid, "use either --at or --near, not both") }
        if column != nil && (input.at != nil || input.near != nil) {
            throw LienzoError(.invalid, "--in places the card inside the column; do not combine it with --at/--near")
        }
        return input
    }
}
