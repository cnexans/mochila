import ArgumentParser
import Foundation
import LienzoCore

/// `lienzo trash list|restore`: recoverable deletions (a board with its subtree, a card with its connections, or a folder
/// with the folders and boards inside it).
struct TrashCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "trash",
        abstract: "List or restore deleted boards, cards and folders.",
        subcommands: [TrashListCommand.self, TrashRestoreCommand.self])
}

enum TrashOutput {
    static func json(_ e: TrashEntry) -> JSONValue {
        .object([
            "id": .string(e.id), "entity": .string(e.entity.rawValue), "entityId": .string(e.entityId),
            "boardId": .string(e.boardId), "parentId": e.parentId.map(JSONValue.string) ?? .null,
            "title": .string(e.title), "batchId": .string(e.batchId), "actor": .string(e.actor),
            "deletedAt": .string(ISO8601DateFormatter().string(from: e.deletedAt)),
        ])
    }

    static func line(_ e: TrashEntry) -> String {
        "\(e.id)  \(["board": "tablero", "folder": "carpeta"][e.entity.rawValue] ?? "tarjeta")  \(e.title)  (\(e.actor), \(ISO8601DateFormatter().string(from: e.deletedAt)))"
    }
}

struct TrashListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List restorable deletions, newest first.")
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        let entries = try ctx.openStore().trashList()
        ctx.emit(Output(json: .object(["entries": .array(entries.map(TrashOutput.json))]),
                        text: entries.isEmpty ? "(papelera vacía)" : entries.map(TrashOutput.line).joined(separator: "\n")))
    }
}

struct TrashRestoreCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "restore",
        abstract: "Restore a trash entry (or the latest entry of a deleted board, card or folder id). A board or folder returns under its old parent (or into its folder) when that still exists, else at the root.")
    @Argument(help: "Trash entry id, or a deleted board, card or folder id.") var id: String
    @OptionGroup var common: CommonOptions
    @OptionGroup var output: FormatOptions

    func run() throws {
        let ctx = CLIContext(common, output)
        let store = try ctx.openStore()
        guard let entry = try store.trashEntry(id).flatMap({ $0.restoredAt == nil && $0.purgedAt == nil ? $0 : nil })
                ?? store.trashEntry(forEntity: id) else {
            throw LienzoError(.notFound, "no restorable trash entry \(id)")
        }
        let restored = try store.write(actor: ctx.actor, intent: common.intent ?? "restaurar de la papelera") { try $0.restoreTrash(entry.id) }.value
        ctx.emit(Output(json: .object(["restored": TrashOutput.json(restored)]), text: "restaurado: " + TrashOutput.line(restored)))
    }
}
