import ArgumentParser
import Foundation
import LibretaCore

struct LibretaCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "libreta",
        abstract: "Read and edit a Libreta library (notebooks, pages, strokes) from the terminal.",
        discussion: """
        Notebook references: id, unique id prefix (>= 4 chars) or exact title. Pages: 1-based numbers (--page).
        --json prints one JSON document on stdout; errors are {"error":{"code","message","hint"}} on stderr.
        Exit codes: 0 ok, 1 database, 2 usage, 3 not found, 4 invalid input, 5 io, 6 conflict (nothing done).
        The library is $LIBRETA_HOME (or --home), else ~/Library/Application Support/Libreta.
        """,
        version: LibretaVersion.current,
        subcommands: [
            ListCommand.self, ShowCommand.self, NewCommand.self, ImportCommand.self, ExportCommand.self,
            RenderCommand.self, SearchCommand.self, UndoLogCommand.self, UndoCommand.self, RedoCommand.self,
            CheckCommand.self, VersionCommand.self, SyncCommand.self, MoveCommand.self, RemoveCommand.self, RestoreCommand.self,
        ])
}

struct VersionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "version", abstract: "Print the CLI version.")

    @OptionGroup var common: CommonOptions

    func run() throws {
        let ctx = CLIContext(common)
        ctx.emit(json: .object(["name": .string("libreta"), "version": .string(LibretaVersion.current),
                                "schema": .int(LibretaVersion.schema), "exchange": .int(LibretaVersion.exchange),
                                "home": .string(ctx.location.path)]),
                 text: "libreta \(LibretaVersion.current) (esquema \(LibretaVersion.schema)) · biblioteca \(ctx.location.path)")
    }
}

struct CheckCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check", abstract: "Check the library database (integrity_check + foreign keys); exit 1 when damaged.")

    @OptionGroup var common: CommonOptions

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let integrity = try store.integrityCheck()
        let fk = try store.foreignKeyCheck()
        ctx.emit(json: .object(["integrity": .string(integrity), "foreignKeys": .array(fk.map(JSONValue.string)),
                                "schema": .int(store.schemaVersion)]),
                 text: "integrity_check: \(integrity)\nforeign_key_check: \(fk.isEmpty ? "ok" : fk.joined(separator: ", "))")
        if integrity != "ok" || !fk.isEmpty {
            throw LibretaError(.database, "La base de datos está dañada: \(integrity)")
        }
    }
}
