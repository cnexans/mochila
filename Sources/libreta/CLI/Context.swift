import ArgumentParser
import Foundation
import LibretaCore

/// Options every command accepts.
struct CommonOptions: ParsableArguments {
    @Option(name: .long, help: "Library directory (default: $LIBRETA_HOME, else ~/Library/Application Support/Libreta).")
    var home: String?

    @Flag(name: .long, help: "Print JSON (one canonical JSON document on stdout).")
    var json = false
}

/// Per-invocation state.
struct CLIContext {
    let common: CommonOptions

    init(_ common: CommonOptions) { self.common = common }

    var location: LibraryLocation { LibraryLocation.resolve(home: common.home) }

    func openStore() throws -> LibretaStore { try LibretaStore(location: location) }

    /// Prints `json` with --json, else `text`.
    func emit(json: JSONValue, text: @autoclosure () -> String) {
        if common.json { Console.out(CanonicalJSON.string(json)) } else { Console.out(text()) }
    }
}

/// The CLI's undo session: every CLI write is one operation of session `cli`, so `libreta undo` reverts them.
let cliSession = "cli"

extension LibretaStore {
    /// Resolves a notebook reference: full id, unique id prefix (≥ 4 chars) or exact title (case-insensitive) of a
    /// live notebook. Ambiguous references are `invalid` and list the candidates.
    func resolveNotebook(_ ref: String, includeTrash: Bool = false) throws -> Notebook {
        if IDGenerator.isID(ref), let n = try notebook(ref) { return n }
        let all = try notebooks(.all, sort: .name).map(\.notebook) + (includeTrash ? notebooks(.trash).map(\.notebook) : [])
        var matches = all.filter { $0.id.hasPrefix(ref) && ref.count >= 4 }
        if matches.isEmpty {
            matches = all.filter { $0.title.compare(ref, options: [.caseInsensitive]) == .orderedSame }
        }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty { throw LibretaError(.notFound, "No se encontró la libreta: \(ref)") }
        throw LibretaError(.invalid, "La referencia «\(ref)» coincide con varias libretas",
                           hint: "Usa el id: " + matches.map { "\($0.id) (\($0.title))" }.joined(separator: ", "))
    }

    /// Resolves a folder by id or exact title.
    func resolveFolder(_ ref: String) throws -> Folder {
        if let f = try folder(ref) { return f }
        let matches = try allFolders().filter { $0.title.compare(ref, options: [.caseInsensitive]) == .orderedSame }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty { throw LibretaError(.notFound, "No se encontró la carpeta: \(ref)") }
        throw LibretaError(.invalid, "La referencia «\(ref)» coincide con varias carpetas",
                           hint: "Usa el id: " + matches.map(\.id).joined(separator: ", "))
    }

    /// Live page by 1-based number (default: last page).
    func resolvePage(notebook: Notebook, number: Int?) throws -> Page {
        let n = try number ?? pageCount(notebookId: notebook.id)
        guard let p = try page(notebookId: notebook.id, number: n) else {
            throw LibretaError(.notFound, "La libreta «\(notebook.title)» no tiene página \(n)")
        }
        return p
    }
}

/// Parses `x,y` into a point.
func parsePoint(_ s: String) throws -> Point {
    let parts = s.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == 2, let x = parts[0], let y = parts[1], x.isFinite, y.isFinite else {
        throw LibretaError(.invalid, "Punto no válido: \(s) (se espera x,y)")
    }
    return Point(x, y)
}

/// Text output of a timestamp (local time).
func formatDate(_ ms: Int64) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "es")
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
}
