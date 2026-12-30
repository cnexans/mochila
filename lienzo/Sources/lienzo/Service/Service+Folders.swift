import Foundation
import LienzoCore

/// Folders (docs/SPEC.md «Folders»): sidebar containers of boards and folders, with no canvas.
extension LienzoService {
    func folderJSON(_ f: Folder) throws -> JSONValue {
        .object(["id": .string(f.id), "title": .string(f.title), "path": .string(try store.folderPath(of: f.id)),
                 "parentId": .optString(f.parentId)])
    }

    func folders() throws -> Output {
        let list = try store.folderList()
        let json: [JSONValue] = list.map { e in
            .object([
                "id": .string(e.folder.id), "title": .string(e.folder.title), "path": .string(e.path),
                "parentId": .optString(e.folder.parentId), "depth": .int(e.depth), "folderCount": .int(e.folderCount),
                "boardCount": .int(e.boardCount), "updatedBy": .string(e.folder.updatedBy),
                "updatedAt": .number(e.folder.updatedAt.timeIntervalSince1970),
            ])
        }
        var lines = list.map { e in
            "\(String(repeating: "  ", count: e.depth))\(e.folder.title)/  \(Text.id(e.folder.id)) · "
                + "\(e.boardCount) board\(e.boardCount == 1 ? "" : "s") · \(e.folderCount) folder\(e.folderCount == 1 ? "" : "s")"
        }
        if lines.isEmpty { lines = ["(no folders — create one with: lienzo folder new \"Title\")"] }
        return Output(json: .array(json), text: lines.joined(separator: "\n"))
    }

    func createFolder(title: String, parent: String?) throws -> Output {
        let parentFolder = try store.resolveFolderParent(parent)
        let r = try write { w in try w.createFolder(title: title, parentId: parentFolder?.id) }
        let path = try store.folderPath(of: r.value.id)
        return Output(json: envelope(r, ["folder": try folderJSON(r.value)]),
                      text: "Created folder \(path) \(Text.id(r.value.id))" + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func renameFolder(_ ref: String, title: String) throws -> Output {
        let folder = try store.resolveFolder(ref)
        let r = try write { w in try w.renameFolder(folder.id, title: title) }
        return Output(json: envelope(r, ["folder": try folderJSON(r.value)]),
                      text: "Renamed folder to \(try store.folderPath(of: folder.id))" + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func moveFolder(_ ref: String, parent: String) throws -> Output {
        let folder = try store.resolveFolder(ref)
        let target = try store.resolveFolderParent(parent)
        let r = try write { w in try w.moveFolder(folder.id, toParent: target?.id) }
        return Output(json: envelope(r, ["folder": try folderJSON(r.value)]),
                      text: "Moved folder to \(try store.folderPath(of: folder.id))" + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func deleteFolder(_ ref: String) throws -> Output {
        let folder = try store.resolveFolder(ref)
        let path = try store.folderPath(of: folder.id)
        let r = try write { w in try w.deleteFolder(folder.id) }
        let d = r.value
        return Output(json: envelope(r, ["deleted": try .encode(d), "path": .string(path)]),
                      text: "Deleted folder \(path): \(d.folders.count) folder(s), \(d.boards.count) board(s), \(d.items.count) card(s), "
                          + "\(d.connections.count) connection(s)" + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    /// Moves a board into a board (`parent`), to the root (`parent` "/") or into a folder (`folder`): exactly one.
    func moveBoard(_ ref: String, parent: String?, folder: String?) throws -> Output {
        let board = try store.resolveBoard(ref)
        let destination: BoardDestination
        switch (parent, folder) {
        case (nil, nil), (.some, .some):
            throw LienzoError(.invalid, "give either a parent board (or '/' for the root) or a folder",
                              hint: "lienzo mv <board> --parent <board|/>  or  lienzo mv <board> --folder <folder>")
        case (let p?, nil):
            destination = try store.resolveParent(p).map { .board($0.id) } ?? .root
        case (nil, let f?):
            destination = .folder(try store.resolveFolder(f).id)
        }
        let r = try write { w in try w.moveBoard(board.id, to: destination) }
        let path = try store.path(of: board.id)
        var payload: [String: JSONValue] = ["board": try .encode(r.value), "path": .string(path)]
        var text = "Moved board to \(path)"
        if let f = try store.folderOfBoard(r.value) {
            let folderPath = try store.folderPath(of: f)
            payload["folderPath"] = .string(folderPath)
            text += " in folder \(folderPath)"
        }
        return Output(json: envelope(r, payload), text: text + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    /// Text tree of the library as the sidebar shows it: folders (with their folders and boards), then the root boards.
    /// `board` renders one board subtree; `indent` is the indentation of that line.
    func libraryLines(board: (BoardListEntry, String) -> [String]) throws -> [String] {
        let folders = try store.folderList()
        let liveFolders = Set(folders.map(\.folder.id))
        let entries = try store.boardList()
        var lines: [String] = []
        func visit(_ folderId: String?, indent: String) {
            for e in folders where (e.folder.parentId.flatMap { liveFolders.contains($0) ? $0 : nil }) == folderId {
                lines.append("\(indent)\(e.folder.title)/  \(Text.id(e.folder.id)) · folder")
                visit(e.folder.id, indent: indent + "  ")
            }
            for e in entries where e.depth == 0 && (e.board.folderId.flatMap { liveFolders.contains($0) ? $0 : nil }) == folderId {
                lines += board(e, indent)
            }
        }
        visit(nil, indent: "")
        return lines
    }
}
