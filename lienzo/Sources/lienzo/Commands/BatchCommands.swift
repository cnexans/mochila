import ArgumentParser
import Foundation
import LienzoCore

struct ActivityCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "activity",
        abstract: "Recent batches (who changed what, with intent), newest first, with their changes.")

    @Option(help: "Only changes touching this board.") var board: String?
    @Option(help: "Only changes with seq greater than this.") var since: Int = 0
    @Option(help: "Maximum number of batches.") var limit: Int = 20
    @Flag(help: "Include full before/after snapshots of every change.") var full = false
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().activity(board: board, since: since, limit: limit, full: full))
    }
}

struct BatchesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "batches",
        abstract: "List batches (newest first), e.g. --status pending for batches awaiting approval.")

    @Option(help: "applied | pending | undone | discarded") var status: BatchStatus?
    @Option(name: .customLong("by"), help: ArgumentHelp("Only batches by this actor.", valueName: "actor")) var byActor: String?
    @Option(help: "Only batches touching this board.") var board: String?
    @Option(help: "Maximum number of batches.") var limit: Int = 50
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().batches(status: status, actor: byActor, board: board, limit: limit))
    }
}

struct UndoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "undo",
        abstract: "Undo a whole batch (as a new batch). Entities edited later by someone else are reported as conflicts; if every entity conflicts nothing is undone (exit 7, code conflict).")

    @Argument(help: "Batch id or unique prefix.") var batch: String
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().undo(batch))
    }
}

struct AcceptCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "accept",
        abstract: "Accept a pending batch (for the human user only).",
        discussion: """
        Pending batches are agent changes on boards with permission 'confirm'; accepting them is the user's \
        decision. Agents get exit 5 (readonly) and must ask the user to accept the batch in the Lienzo app \
        (activity panel). The user can also accept from their own terminal with '--actor user'.
        """)

    @Argument(help: "Batch id or unique prefix.") var batch: String
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().accept(batch))
    }
}

struct DiscardCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "discard",
        abstract: "Discard a pending batch (undoes its changes and marks it discarded).")

    @Argument(help: "Batch id or unique prefix.") var batch: String
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        ctx.emit(try ctx.service().discard(batch))
    }
}
