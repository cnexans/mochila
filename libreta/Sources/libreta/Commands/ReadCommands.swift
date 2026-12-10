import ArgumentParser
import Foundation
import LibretaCore

struct ListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list", abstract: "List notebooks (and folders) of the library.")

    @OptionGroup var common: CommonOptions
    @Option(help: "Only notebooks directly in this folder (id or title); use --root for the library root.") var folder: String?
    @Flag(help: "Only notebooks at the library root.") var root = false
    @Flag(help: "Only favorites.") var favorites = false
    @Flag(help: "Recently opened notebooks.") var recent = false
    @Flag(help: "The trash (Papelera).") var trash = false
    @Option(help: "Sort: modified, created, name, manual.") var sort: String = "modified"

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        guard let order = NotebookSort(rawValue: sort) else {
            throw LibretaError(.invalid, "Orden no válido: \(sort) (modified, created, name, manual)")
        }
        let filter: NotebookFilter
        if trash { filter = .trash }
        else if recent { filter = .recent(limit: 20) }
        else if favorites { filter = .favorites }
        else if let folder { filter = .folder(try store.resolveFolder(folder).id) }
        else if root { filter = .folder(nil) }
        else { filter = .all }
        let list = try store.notebooks(filter, sort: order)
        let folders: [Folder]
        switch filter {
        case .all: folders = try store.allFolders()
        case .folder(let f): folders = try store.folders(parentId: f)
        case .trash: folders = try store.trash().folders
        default: folders = []
        }
        let json: JSONValue = .object([
            "folders": .array(folders.map(\.json)),
            "notebooks": .array(list.map { s in
                var o = s.notebook.json.objectValue ?? [:]
                o["pageCount"] = .int(s.pageCount)
                return .object(o)
            }),
        ])
        var lines: [String] = []
        for f in folders { lines.append("▸ \(f.title)  \(f.id)") }
        for s in list {
            let star = s.notebook.favorite ? "★ " : ""
            lines.append("\(star)\(s.notebook.title)  \(s.notebook.id)  · \(s.pageCount) pág. · \(formatDate(s.notebook.updatedAt))")
        }
        ctx.emit(json: json, text: lines.isEmpty ? "(biblioteca vacía)" : lines.joined(separator: "\n"))
    }
}

struct ShowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show", abstract: "Show a notebook (pages) or one page (elements).")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook id, id prefix or title.") var notebook: String
    @Option(help: "Show this page (1-based) with its elements.") var page: Int?
    @Flag(help: "With --page: include stroke points (decoded) in the JSON, as [x, y, pressure|null, tilt, azimuth, ms].") var points = false
    @Flag(help: "Include trashed pages in the page list.") var includeTrashed = false

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let n = try store.resolveNotebook(notebook, includeTrash: true)
        if let number = page {
            let p = try store.resolvePage(notebook: n, number: number)
            let elements = try store.elements(pageId: p.id)
            let json: JSONValue = .object([
                "notebook": n.json, "page": p.json, "pageNumber": .int(number),
                "pdfText": try store.pageText(p.id).map(JSONValue.string) ?? .null,
                "elements": .array(try elements.map { e in
                    var o = e.json.objectValue ?? [:]
                    o["bounds"] = e.bounds.json
                    if case .stroke = e.content {
                        let pts = try e.strokePoints()
                        o["pointCount"] = .int(pts.count)
                        if points {
                            // [x, y, pressure|null, tilt, azimuth, time] per point (the conformance point format).
                            o["points"] = .array(pts.map { p in
                                .array([.number(p.x), .number(p.y), p.pressure.map(JSONValue.number) ?? .null,
                                        .number(p.tilt), .number(p.azimuth), .number(p.time)])
                            })
                        }
                    }
                    return .object(o)
                }),
            ])
            var lines = ["\(n.title) · página \(number) · \(p.paper.template.displayName), \(p.paper.color.displayName), "
                         + "\(p.paper.size.displayName) \(p.paper.orientation.displayName)\(p.bookmarked ? " · ★" : "")"]
            for e in elements {
                switch e.content {
                case .stroke(let s, _): lines.append("  trazo \(e.id) · \(s.tool.displayName) \(s.color) \(s.width) pt")
                case .text(let t): lines.append("  texto \(e.id) · \(t.markdown.prefix(60))")
                case .image(let i): lines.append("  imagen \(e.id) · \(i.assetId.prefix(12))")
                }
            }
            ctx.emit(json: json, text: lines.joined(separator: "\n"))
            return
        }
        let pages = try store.pages(notebookId: n.id, includeDeleted: includeTrashed)
        let json: JSONValue = .object([
            "notebook": n.json,
            "pages": .array(try pages.map { p in
                var o = p.json.objectValue ?? [:]
                o["elementCount"] = .int(try store.elementCount(pageId: p.id))
                return .object(o)
            }),
        ])
        var lines = ["\(n.title)  \(n.id)", "portada \(n.cover.design.rawValue) \(n.cover.color) · \(pages.count) páginas"]
        for (i, p) in pages.enumerated() {
            lines.append("  \(i + 1). \(p.paper.template.rawValue) \(p.paper.color.rawValue) \(p.paper.size.rawValue)"
                         + " · \(try store.elementCount(pageId: p.id)) elementos\(p.bookmarked ? " ★" : "")\(p.deletedAt != nil ? " (papelera)" : "")")
        }
        ctx.emit(json: json, text: lines.joined(separator: "\n"))
    }
}

struct SearchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search", abstract: "Search notebook titles, typed text and PDF text.")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Words to search (prefix match, all must match).") var query: String
    @Option(help: "Maximum number of results.") var limit: Int = 50

    func run() throws {
        let ctx = CLIContext(common)
        let hits = try ctx.openStore().search(query, limit: limit)
        ctx.emit(json: .object(["hits": .array(hits.map(\.json))]),
                 text: hits.isEmpty ? "(sin resultados)" : hits.map { h in
                     "\(h.notebookTitle)\(h.pageNumber.map { " · p. \($0)" } ?? "") — \(Self.shown(h, bold: isatty(STDOUT_FILENO) != 0))"
                 }.joined(separator: "\n"))
    }

    /// A hit's text for a person: the matches in bold on a terminal, else the text as is (markers such as « » would
    /// be confused with the user's own guillemets).
    static func shown(_ hit: SearchHit, bold: Bool) -> String {
        guard bold else { return hit.text }
        let units = Array(hit.text.utf16)
        var out = "", cursor = 0
        for m in hit.matches where m.lowerBound >= cursor && m.upperBound <= units.count {
            out += String(decoding: units[cursor..<m.lowerBound], as: UTF16.self)
            out += "\u{1B}[1m" + String(decoding: units[m], as: UTF16.self) + "\u{1B}[0m"
            cursor = m.upperBound
        }
        return out + String(decoding: units[min(cursor, units.count)...], as: UTF16.self)
    }
}

struct UndoLogCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "undo-log", abstract: "Show the operation log (undo history) of a notebook, newest first.")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook id, id prefix or title.") var notebook: String
    @Option(help: "Only this session (the CLI writes as session 'cli').") var session: String?
    @Option(help: "Maximum number of entries.") var limit: Int = 100
    @Flag(help: "Include the row changes of every entry.") var changes = false

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let n = try store.resolveNotebook(notebook, includeTrash: true)
        let entries = try OperationLog.entries(store: store, notebookId: n.id, sessionId: session, limit: limit)
        ctx.emit(json: .object(["notebookId": .string(n.id), "entries": .array(entries.map { $0.json(includeChanges: changes) })]),
                 text: entries.isEmpty ? "(sin operaciones)" : entries.map { e in
                     "#\(e.seq) \(e.entry.rawValue) \(e.kind) [\(e.state.rawValue)] sesión \(e.sessionId) · \(e.changes.count) cambios"
                         + (e.targetSeq.map { " → #\($0)" } ?? "")
                 }.joined(separator: "\n"))
    }
}

struct UndoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "undo", abstract: "Undo the latest operation of a session (default: the CLI's).")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook id, id prefix or title.") var notebook: String
    @Option(help: "Session to undo in.") var session: String = cliSession

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let log = try OperationLog(store: store, notebookId: store.resolveNotebook(notebook).id, sessionId: session)
        let r = try log.undo()
        ctx.emit(json: r.json(), text: "Deshecho: \(OperationKind(rawValue: r.kind)?.displayName ?? r.kind) (#\(r.targetSeq ?? 0))")
    }
}

struct RedoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "redo", abstract: "Redo the latest undone operation of a session (default: the CLI's).")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook id, id prefix or title.") var notebook: String
    @Option(help: "Session to redo in.") var session: String = cliSession

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let log = try OperationLog(store: store, notebookId: store.resolveNotebook(notebook).id, sessionId: session)
        let r = try log.redo()
        ctx.emit(json: r.json(), text: "Rehecho: \(OperationKind(rawValue: r.kind)?.displayName ?? r.kind) (#\(r.targetSeq ?? 0))")
    }
}
