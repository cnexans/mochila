import ArgumentParser
import Foundation
import LibretaCore

/// A notebook or a folder named on the command line: a live notebook is tried first (id, id prefix or title), then a
/// folder (id or title).
private enum LibraryItem {
    case notebook(Notebook)
    case folder(Folder)

    static func resolve(_ ref: String, in store: LibretaStore) throws -> LibraryItem {
        do {
            return .notebook(try store.resolveNotebook(ref))
        } catch let e as LibretaError where e.code == .notFound {
            return .folder(try store.resolveFolder(ref))
        }
    }

    /// A notebook or folder in the Papelera, by id or exact title.
    static func trashed(_ ref: String, in store: LibretaStore) throws -> LibraryItem {
        let trash = try store.trash()
        let notebooks = trash.notebooks.filter { $0.id == ref || $0.title.compare(ref, options: .caseInsensitive) == .orderedSame }
        let folders = trash.folders.filter { $0.id == ref || $0.title.compare(ref, options: .caseInsensitive) == .orderedSame }
        switch (notebooks.count, folders.count) {
        case (1, 0): return .notebook(notebooks[0])
        case (0, 1): return .folder(folders[0])
        case (0, 0): throw LibretaError(.notFound, "No hay nada en la Papelera con la referencia: \(ref)")
        default:
            throw LibretaError(.invalid, "La referencia «\(ref)» coincide con varios elementos de la Papelera",
                               hint: "Usa el id: " + (notebooks.map(\.id) + folders.map(\.id)).joined(separator: ", "))
        }
    }

    var json: JSONValue {
        switch self {
        case .notebook(let n): return .object(["notebook": n.json])
        case .folder(let f): return .object(["folder": f.json])
        }
    }

    var label: String {
        switch self {
        case .notebook(let n): return "Libreta «\(n.title)»  \(n.id)"
        case .folder(let f): return "Carpeta «\(f.title)»  \(f.id)"
        }
    }
}

struct MoveCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mv", abstract: "Move a notebook or a folder into a folder, or to the library root.")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook (id, id prefix or title) or, when no notebook matches, folder (id or title).") var item: String
    @Option(help: "Destination folder (id or title).") var folder: String?
    @Flag(help: "Move to the library root.") var root = false

    func run() throws {
        guard (folder == nil) != !root else { throw LibretaError(.invalid, "Indica --folder <carpeta> o --root") }
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let destination = try folder.map { try store.resolveFolder($0).id }
        let moved: LibraryItem
        switch try LibraryItem.resolve(item, in: store) {
        case .notebook(let n): moved = .notebook(try store.moveNotebook(n.id, to: destination))
        case .folder(let f): moved = .folder(try store.moveFolder(f.id, to: destination))
        }
        ctx.emit(json: moved.json, text: "Movido: \(moved.label)")
    }
}

struct RemoveCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rm", abstract: "Move a notebook, or a folder with everything inside, to the Papelera.")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook (id, id prefix or title) or, when no notebook matches, folder (id or title).") var item: String

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let target = try LibraryItem.resolve(item, in: store)
        switch target {
        case .notebook(let n): try store.trashNotebook(n.id)
        case .folder(let f): try store.trashFolder(f.id)
        }
        ctx.emit(json: target.json, text: "En la Papelera: \(target.label)")
    }
}

struct RestoreCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "restore", abstract: "Restore a notebook or a folder from the Papelera (see list --trash).")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Id or exact title of a notebook or folder in the Papelera.") var item: String

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let restored: LibraryItem
        switch try LibraryItem.trashed(item, in: store) {
        case .notebook(let n):
            try store.restoreNotebook(n.id)
            restored = .notebook(try store.requireNotebook(n.id))
        case .folder(let f):
            try store.restoreFolder(f.id)
            restored = .folder(try store.requireFolder(f.id))
        }
        ctx.emit(json: restored.json, text: "Restaurado: \(restored.label)")
    }
}
