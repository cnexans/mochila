import Foundation
import LienzoCore

/// One readable line of a batch in the activity panel ("Añadió nota «Idea»").
struct ActivityLine: Identifiable, Hashable {
    var id: Int
    var symbol: String
    var text: String
    /// Card to focus when the line is clicked (live cards only).
    var itemId: String?
    var boardId: String?
}

/// A batch prepared for the activity panel.
struct ActivityEntry: Identifiable, Hashable {
    var batch: Batch
    var lines: [ActivityLine]
    /// "+3 tarjetas · 2 conexiones · 1 editada".
    var summary: String
    var boardIds: [String]
    /// Agent that authored the content of an imported archive (`ImportProvenance`).
    var importedFrom: String?

    var id: String { batch.id }
    var isAgent: Bool { Actor.isAgent(batch.actor) }

    /// "Claude", "cli", "Otro dispositivo" for a synced change, or "Tú" for the user.
    var actorName: String {
        if Actor.isSync(batch.actor) { return "Otro dispositivo" }
        return isAgent ? AgentEdit(actor: batch.actor, at: batch.createdAt).displayName : "Tú"
    }
}

/// Turns change rows into Spanish descriptions.
enum ActivityDescriber {
    /// Lines shown per batch before "y N cambios más".
    static let maxLines = 40

    /// Most pending batches the activity panel pins (a library never has that many waiting for confirmation).
    static let maxPinnedPending = 500

    /// Batches of the activity panel: every `pending` batch of the library first (newest first), then the
    /// latest `limit` other batches of the scope (`boardId`, or the whole library when nil). Pending batches
    /// wait for Aceptar / Descartar and the panel is the only place that lists them, so they must stay
    /// reachable however many batches come after them and whatever board is open.
    static func panelActivities(store: LienzoStore, boardId: String?, limit: Int) throws -> [BatchActivity] {
        let pending = try store.batches(status: .pending, limit: maxPinnedPending).map { try store.batchActivity($0.id) }
        let pinned = Set(pending.map(\.batch.id))
        let recent = try store.activity(boardId: boardId, limit: limit + pinned.count).filter { !pinned.contains($0.batch.id) }
        return pending + recent.prefix(limit)
    }

    /// Number of `pending` batches in the library (toolbar badge).
    static func pendingCount(store: LienzoStore) -> Int {
        (try? store.batches(status: .pending, limit: maxPinnedPending).count) ?? 0
    }

    /// Builds panel entries; titles of linked boards and connection ends are looked up in `store`.
    static func entries(_ activities: [BatchActivity], store: LienzoStore) -> [ActivityEntry] {
        activities.map { activity in
            ActivityEntry(batch: activity.batch, lines: lines(for: activity.changes, store: store),
                          summary: summary(counts: activity.counts), boardIds: activity.boardIds,
                          importedFrom: Actor.isAgent(activity.batch.actor) ? nil
                              : ImportProvenance.agent(forBatch: activity.batch.id, store: store))
        }
    }

    static func summary(counts: [String: Int]) -> String {
        func n(_ key: String) -> Int { counts[key] ?? 0 }
        func count(_ value: Int, _ singular: String, _ plural: String) -> String { value == 1 ? "1 \(singular)" : "\(value) \(plural)" }
        var parts: [String] = []
        if n("item.create") > 0 { parts.append("+" + count(n("item.create"), "tarjeta", "tarjetas")) }
        if n("connection.create") > 0 { parts.append("+" + count(n("connection.create"), "conexión", "conexiones")) }
        if n("board.create") > 0 { parts.append("+" + count(n("board.create"), "tablero", "tableros")) }
        if n("item.update") > 0 { parts.append(count(n("item.update"), "tarjeta editada", "tarjetas editadas")) }
        let updatesOther = n("connection.update") + n("board.update")
        if updatesOther > 0 { parts.append(count(updatesOther, "cambio", "cambios")) }
        let deleted = n("item.delete") + n("connection.delete") + n("board.delete")
        if deleted > 0 { parts.append(count(deleted, "eliminado", "eliminados")) }
        return parts.joined(separator: " · ")
    }

    static func lines(for changes: [Change], store: LienzoStore) -> [ActivityLine] {
        var result: [ActivityLine] = []
        for (index, change) in changes.prefix(maxLines).enumerated() {
            result.append(line(change, index: index, store: store))
        }
        if changes.count > maxLines {
            let more = changes.count - maxLines
            result.append(ActivityLine(id: maxLines, symbol: "ellipsis", text: more == 1 ? "y 1 cambio más" : "y \(more) cambios más"))
        }
        return result
    }

    static func line(_ change: Change, index: Int, store: LienzoStore) -> ActivityLine {
        let row = change.after ?? change.before
        switch change.entity {
        case .item:
            let kind = row?["kind"]?.stringValue.flatMap(ItemKind.init(rawValue:)) ?? .note
            let name = "\(noun(kind)) «\(itemTitle(row, kind: kind, store: store))»"
            let text: String
            switch change.op {
            case .create: text = "Añadió \(name)"
            case .delete: text = "Eliminó \(name)"
            case .update: text = "\(updateVerb(before: change.before, after: change.after)) \(name)"
            }
            let live = change.op != .delete && ((try? store.item(change.entityId)) ?? nil) != nil
            return ActivityLine(id: index, symbol: CardIcon.symbol(for: kind), text: text,
                                itemId: live ? change.entityId : nil, boardId: change.boardId)
        case .connection:
            let from = row?["fromId"]?.stringValue.flatMap { cardTitle($0, store: store) } ?? "?"
            let to = row?["toId"]?.stringValue.flatMap { cardTitle($0, store: store) } ?? "?"
            let label = row?["label"]?.stringValue.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
            let verb: String
            switch change.op {
            case .create: verb = "Conectó"
            case .delete: verb = "Desconectó"
            case .update: verb = "Editó la conexión"
            }
            return ActivityLine(id: index, symbol: "arrow.right", text: "\(verb) «\(from)» → «\(to)»\(label)",
                                boardId: change.boardId)
        case .board:
            let title = row?["title"]?.stringValue ?? "tablero"
            let text: String
            switch change.op {
            case .create: text = "Creó el tablero «\(title)»"
            case .delete: text = "Eliminó el tablero «\(title)»"
            case .update:
                let before = change.before, after = change.after
                if before?["title"] != after?["title"] {
                    text = "Renombró «\(before?["title"]?.stringValue ?? "")» a «\(title)»"
                } else if before?["permission"] != after?["permission"] {
                    let permission = after?["permission"]?.stringValue.flatMap(BoardPermission.init(rawValue:)) ?? .free
                    text = "Permisos de «\(title)»: \(AppModel.permissionTitle(permission))"
                } else if before?["parentId"] != after?["parentId"] || before?["folderId"] != after?["folderId"] {
                    text = "Movió el tablero «\(title)»"
                } else {
                    text = "Editó el tablero «\(title)»"
                }
            }
            return ActivityLine(id: index, symbol: "square.grid.2x2", text: text, boardId: change.entityId)
        case .folder:
            let title = row?["title"]?.stringValue ?? "carpeta"
            let text: String
            switch change.op {
            case .create: text = "Creó la carpeta «\(title)»"
            case .delete: text = "Eliminó la carpeta «\(title)»"
            case .update:
                let before = change.before, after = change.after
                if before?["title"] != after?["title"] {
                    text = "Renombró la carpeta «\(before?["title"]?.stringValue ?? "")» a «\(title)»"
                } else if before?["deleted"] != after?["deleted"] {
                    text = "Restauró la carpeta «\(title)»"
                } else {
                    text = "Movió la carpeta «\(title)»"
                }
            }
            return ActivityLine(id: index, symbol: "folder", text: text)
        }
    }

    static func noun(_ kind: ItemKind) -> String {
        switch kind {
        case .note: return "nota"
        case .link: return "enlace"
        case .video: return "video"
        case .image: return "imagen"
        case .board: return "tablero"
        case .ref: return "referencia"
        case .column: return "columna"
        }
    }

    /// Verb for an item update: move, resize, recolor, or edit.
    static func updateVerb(before: JSONValue?, after: JSONValue?) -> String {
        guard let before = before?.objectValue, let after = after?.objectValue else { return "Editó" }
        let ignored: Set<String> = ["updatedAt", "updatedBy", "version"]
        let changed = Set(before.keys).union(after.keys).filter { !ignored.contains($0) && before[$0] != after[$0] }
        if changed.isEmpty { return "Editó" }
        if changed.isSubset(of: ["x", "y", "z", "parentItemId", "sortIndex", "boardId"]) { return "Movió" }
        if changed == ["color"] { return "Cambió el color de" }
        if changed.isSubset(of: ["w", "h"]) { return "Cambió el tamaño de" }
        if changed.contains("deleted") { return "Restauró" }
        return "Editó"
    }

    private static func itemTitle(_ row: JSONValue?, kind: ItemKind, store: LienzoStore) -> String {
        let content = row?["content"]
        switch kind {
        case .note:
            let text = content?["text"]?.stringValue ?? ""
            let title = MarkdownText.firstLineTitle(text, maxLength: 48) ?? ""
            return title.isEmpty ? "vacía" : title
        case .board, .ref:
            if let target = content?["linkedBoardId"]?.stringValue, let board = (try? store.board(target, includeDeleted: true)) ?? nil {
                return board.title
            }
            return content?["title"]?.stringValue ?? "?"
        default:
            let title = content?["title"]?.stringValue ?? content?["url"]?.stringValue ?? ""
            return title.count > 48 ? String(title.prefix(47)) + "…" : (title.isEmpty ? "sin título" : title)
        }
    }

    private static func cardTitle(_ id: String, store: LienzoStore) -> String? {
        guard let item = (try? store.item(id, includeDeleted: true)) ?? nil else { return nil }
        let title = (try? store.displayTitle(of: item)) ?? item.intrinsicTitle ?? ""
        return title.count > 32 ? String(title.prefix(31)) + "…" : title
    }
}
