import Foundation

/// Kinds of editor operations (`operations.kind`): what the undo menu names. Free-form strings are allowed for
/// future operations; these are the ones the apps use.
public enum OperationKind: String, CaseIterable, Sendable {
    /// Strokes, text boxes or images added (drawing, typing a new box, pasting, inserting an image).
    case add
    /// Elements removed (stroke eraser, delete, cut).
    case remove
    /// Precise eraser: strokes split into the remaining pieces.
    case erase
    /// Lasso move / scale / rotate, image crop or frame changes.
    case transform
    case recolor
    /// Width / tool / font changes.
    case restyle
    /// Text box content edits.
    case editText = "edit-text"
    case addPage = "page.add"
    case duplicatePage = "page.duplicate"
    case deletePage = "page.delete"
    case movePage = "page.move"
    case bookmark = "page.bookmark"
    case paper = "page.paper"
    /// Anything else (e.g. a batch of mixed changes).
    case other

    /// Spanish label for "Deshacer <label>".
    public var displayName: String {
        switch self {
        case .add: return "añadir"
        case .remove: return "eliminar"
        case .erase: return "borrar"
        case .transform: return "transformar"
        case .recolor: return "cambiar color"
        case .restyle: return "cambiar estilo"
        case .editText: return "editar texto"
        case .addPage: return "añadir página"
        case .duplicatePage: return "duplicar página"
        case .deletePage: return "eliminar página"
        case .movePage: return "mover página"
        case .bookmark: return "marcador"
        case .paper: return "cambiar papel"
        case .other: return "cambio"
        }
    }
}

/// One persisted entry of the operation log.
public struct OperationRecord: Hashable, Sendable {
    public enum Entry: String, Sendable {
        /// An operation performed by the user.
        case op
        /// An undo (its changes are the inverse of `targetSeq`'s).
        case undo
        /// A redo (its changes repeat `targetSeq`'s).
        case redo
    }

    public enum State: String, Sendable {
        /// `op` entries: on the undo stack.
        case done
        /// `op` entries: undone (on the redo stack).
        case undone
        /// `op` entries: undone and then superseded by a new operation (redo no longer possible).
        case discarded
        /// `undo` / `redo` entries.
        case applied
    }

    public var seq: Int64
    public var notebookId: String
    public var sessionId: String
    public var entry: Entry
    public var kind: String
    public var targetSeq: Int64?
    public var state: State
    public var changes: [RowChange]
    public var createdAt: Int64

    /// `{seq, notebookId, sessionId, entry, kind, targetSeq, state, changeCount, tables, createdAt}`; with
    /// `includeChanges`, also `changes` (row snapshots).
    public func json(includeChanges: Bool = false) -> JSONValue {
        var o: [String: JSONValue] = [
            "seq": .int64(seq), "notebookId": .string(notebookId), "sessionId": .string(sessionId),
            "entry": .string(entry.rawValue), "kind": .string(kind), "targetSeq": targetSeq.map(JSONValue.int64) ?? .null,
            "state": .string(state.rawValue), "changeCount": .int(changes.count),
            "elements": .int(changes.filter { $0.table == .elements }.count),
            "pages": .int(changes.filter { $0.table == .pages }.count),
            "createdAt": .int64(createdAt),
        ]
        if includeChanges { o["changes"] = .array(changes.map(\.json)) }
        return .object(o)
    }
}

/// Operation-based undo/redo for one open notebook (docs/SPEC.md "Undo/redo").
///
/// - Every operation is persisted immediately: `perform` runs the store calls of one gesture in ONE transaction and
///   appends one `op` entry holding the row changes it made (pages, elements). A gesture = one undo step.
/// - `undo` applies the inverse changes of the latest `done` op of this session (in one transaction), marks it
///   `undone` and appends an `undo` entry; `redo` re-applies the latest `undone` op and appends a `redo` entry.
/// - A new `perform` after undos marks the undone ops `discarded` (the redo stack is cleared).
/// - The stack is per session (an editor opening of the notebook): unlimited within it. Entries of old sessions
///   are history (`libreta undo-log`) and are pruned after 30 days by `runMaintenance`.
///
/// Not thread-safe by itself: use it from the editor's thread (the store underneath serializes database access).
public final class OperationLog {
    /// What a session may record (A13, «Core additions for Lecturas»).
    public enum Scope: String, Hashable, Sendable {
        /// Every page and element operation (Libreta's own sessions).
        case full
        /// Element operations, plus page changes that keep the page where it is (paper, bookmark): adding,
        /// deleting, trashing, restoring or moving a page is refused, so undo can never add or remove pages behind
        /// an embedding app's back (Lecturas' notes sheets, which it adds and deletes itself).
        case elementsOnly
    }

    public let store: LibretaStore
    public let notebookId: String
    public let sessionId: String
    public let scope: Scope

    /// Opens a session for `notebookId`. `sessionId` defaults to a new random id (one per editor opening); the CLI
    /// uses the fixed session `cli`. `scope` (A13) restricts what the session may record; Libreta's own sessions
    /// use `.full`.
    public init(store: LibretaStore, notebookId: String, sessionId: String = IDGenerator.make(), scope: Scope = .full) throws {
        _ = try store.requireNotebook(notebookId)
        self.store = store
        self.notebookId = notebookId
        self.sessionId = sessionId
        self.scope = scope
    }

    /// The refusal of a page operation in an `.elementsOnly` session.
    public static let pageOperationRefused = "Esta sesión solo cambia el contenido de las páginas"

    /// Runs `body` (any store page/element calls) as ONE undoable operation. Changes outside this notebook are
    /// refused (rolled back). Returns the body's value and the recorded entry (nil when nothing changed).
    @discardableResult
    public func perform<T>(_ kind: OperationKind, _ body: () throws -> T) throws -> (value: T, record: OperationRecord?) {
        try perform(kind: kind.rawValue, body)
    }

    @discardableResult
    public func perform<T>(kind: String, _ body: () throws -> T) throws -> (value: T, record: OperationRecord?) {
        try store.write {
            let (value, changes) = try store.capturing(body)
            try checkScope(changes)
            guard !changes.isEmpty else { return (value, nil) }
            let t = store.now()
            try store.db.run("""
                UPDATE operations SET state = 'discarded' WHERE notebook_id = ? AND session_id = ? AND entry = 'op' AND state = 'undone'
                """, [notebookId, sessionId])
            let rec = try insert(entry: .op, kind: kind, target: nil, state: .done, changes: changes, at: t)
            return (value, rec)
        }
    }

    /// The op `undo` would revert, if any.
    public func undoCandidate() throws -> OperationRecord? {
        try store.db.queryOne("""
            SELECT * FROM operations WHERE notebook_id = ? AND session_id = ? AND entry = 'op' AND state = 'done'
            ORDER BY seq DESC LIMIT 1
            """, [notebookId, sessionId]).map(OperationRecord.init(row:))
    }

    /// The op `redo` would re-apply, if any: the most recently undone one, i.e. the oldest `undone` op (undone ops
    /// always form the tail of the session's ops, since a new op discards them).
    public func redoCandidate() throws -> OperationRecord? {
        try store.db.queryOne("""
            SELECT * FROM operations WHERE notebook_id = ? AND session_id = ? AND entry = 'op' AND state = 'undone'
            ORDER BY seq ASC LIMIT 1
            """, [notebookId, sessionId]).map(OperationRecord.init(row:))
    }

    public var canUndo: Bool { ((try? undoCandidate()) ?? nil) != nil }
    public var canRedo: Bool { ((try? redoCandidate()) ?? nil) != nil }

    public static let undoConflict = "Otro cambio impide deshacer"
    public static let redoConflict = "Otro cambio impide rehacer"

    /// Reverts the latest done op of this session. Throws `conflict` when there is nothing to undo, or when a row
    /// it needs (its page or notebook) is gone; nothing changes then. When another session (another window, device
    /// or the CLI) changed a row this op touched since, undoing would overwrite that change: it throws `conflict`
    /// "Otro cambio impide deshacer", and the op leaves the undo stack (`discarded`) so the next undo reaches the
    /// one before; nothing else changes. The same happens when undoing would leave a notebook without live pages
    /// (another session deleted the others since): a notebook always keeps at least one; and when it would give a
    /// page or element a sort key that another row of its notebook or page holds now (`reusesATakenKey`).
    @discardableResult
    public func undo() throws -> OperationRecord {
        let outcome: Result<OperationRecord, LibretaError> = try store.write {
            guard let target = try undoCandidate() else { throw LibretaError(.conflict, "No hay nada que deshacer") }
            guard try rowsAreAsLeft(by: target, undoing: true) else {
                try store.db.run("UPDATE operations SET state = 'discarded' WHERE seq = ?", [target.seq])
                return .failure(LibretaError(.conflict, Self.undoConflict))
            }
            let inverse = target.changes.reversed().map(\.inverse)
            // Another session may have deleted the other pages since (an undone «Añadir página» would then leave
            // the notebook empty): refused like any other conflict.
            // … or taken the sort key the op vacated (a page moved into the gap): restoring it would tie two rows.
            guard try !store.leavesANotebookWithoutPages(inverse), try !store.reusesATakenKey(inverse) else {
                try store.db.run("UPDATE operations SET state = 'discarded' WHERE seq = ?", [target.seq])
                return .failure(LibretaError(.conflict, Self.undoConflict))
            }
            let (_, applied) = try store.capturing { try store.apply(inverse) }
            try store.db.run("UPDATE operations SET state = 'undone' WHERE seq = ?", [target.seq])
            return .success(try insert(entry: .undo, kind: target.kind, target: target.seq, state: .applied, changes: applied, at: store.now()))
        }
        return try outcome.get()
    }

    /// Re-applies the latest undone op of this session. Throws `conflict` when there is nothing to redo, or, as
    /// `undo`, "Otro cambio impide rehacer" (the op is then `discarded`) when another session changed its rows.
    @discardableResult
    public func redo() throws -> OperationRecord {
        let outcome: Result<OperationRecord, LibretaError> = try store.write {
            guard let target = try redoCandidate() else { throw LibretaError(.conflict, "No hay nada que rehacer") }
            guard try rowsAreAsLeft(by: target, undoing: false) else {
                try store.db.run("UPDATE operations SET state = 'discarded' WHERE seq = ?", [target.seq])
                return .failure(LibretaError(.conflict, Self.redoConflict))
            }
            guard try !store.leavesANotebookWithoutPages(target.changes), try !store.reusesATakenKey(target.changes) else {
                try store.db.run("UPDATE operations SET state = 'discarded' WHERE seq = ?", [target.seq])
                return .failure(LibretaError(.conflict, Self.redoConflict))
            }
            let (_, applied) = try store.capturing { try store.apply(target.changes) }
            try store.db.run("UPDATE operations SET state = 'done' WHERE seq = ?", [target.seq])
            return .success(try insert(entry: .redo, kind: target.kind, target: target.seq, state: .applied, changes: applied, at: store.now()))
        }
        return try outcome.get()
    }

    /// Whether every row `op` touched is still as `op` left it (undo: its last `after` image of the row) or found it
    /// (redo: its first `before`), i.e. no other change landed on those rows since.
    func rowsAreAsLeft(by op: OperationRecord, undoing: Bool) throws -> Bool {
        var expected: [String: (RowChange.Table, JSONValue?)] = [:]
        for c in op.changes {
            let key = c.table.rawValue + ":" + c.id
            if undoing { expected[key] = (c.table, c.after) } else if expected[key] == nil { expected[key] = (c.table, c.before) }
        }
        for (key, (table, image)) in expected {
            let id = String(key.drop(while: { $0 != ":" }).dropFirst())
            switch table {
            case .pages:
                let current = try store.page(id)
                guard let image else { if current != nil { return false }; continue }
                guard let current, let want = try? Page(json: image), want == current else { return false }
            case .elements:
                let current = try store.element(id)
                guard let image else { if current != nil { return false }; continue }
                guard let current, let want = try? Element(json: image), want == current else { return false }
            }
        }
        return true
    }

    /// Entries of this notebook (all sessions unless `sessionId`), newest first.
    public static func entries(store: LibretaStore, notebookId: String, sessionId: String? = nil, limit: Int = 100) throws -> [OperationRecord] {
        try store.db.query("""
            SELECT * FROM operations WHERE notebook_id = ? AND (? IS NULL OR session_id = ?) ORDER BY seq DESC LIMIT ?
            """, [notebookId, sessionId, sessionId, max(0, limit)]).map(OperationRecord.init(row:))
    }

    // MARK: Convenience operations (one gesture each)

    @discardableResult
    public func addElements(_ contents: [ElementContent], pageId: String) throws -> [Element] {
        try perform(.add) { try store.addElements(contents, pageId: pageId) }.value
    }

    public func removeElements(_ ids: [String]) throws {
        try perform(.remove) { try store.removeElements(ids) }
    }

    /// Precise eraser: `ids` replaced by their remaining pieces.
    @discardableResult
    public func replaceElements(_ ids: [String], with contents: [ElementContent], pageId: String) throws -> [Element] {
        try perform(.erase) { try store.replaceElements(ids, with: contents, pageId: pageId) }.value
    }

    @discardableResult
    public func updateElements(_ elements: [Element], kind: OperationKind = .transform) throws -> [Element] {
        try perform(kind) { try store.updateElements(elements) }.value
    }

    @discardableResult
    public func addPage(at position: PagePosition = .end, paper: PaperSpec? = nil) throws -> Page {
        try perform(.addPage) { try store.addPage(notebookId: notebookId, at: position, paper: paper) }.value
    }

    @discardableResult
    public func duplicatePage(_ id: String) throws -> Page {
        try perform(.duplicatePage) { try store.duplicatePage(id) }.value
    }

    public func deletePages(_ ids: [String]) throws {
        try perform(.deletePage) { try store.deletePages(ids) }
    }

    public func movePages(_ ids: [String], to position: PagePosition) throws {
        try perform(.movePage) { try store.movePages(ids, to: position) }
    }

    public func setBookmarked(_ pageId: String, _ bookmarked: Bool) throws {
        try perform(.bookmark) { try store.setBookmarked(pageId, bookmarked) }
    }

    public func setPaper(_ change: PaperChange, pageIds: [String]) throws {
        try perform(.paper) { try store.setPaper(change, pageIds: pageIds) }
    }

    public func setPaperForAllPages(_ change: PaperChange) throws {
        try perform(.paper) { try store.setPaperForAllPages(change, notebookId: notebookId) }
    }

    // MARK: Internals

    private func checkScope(_ changes: [RowChange]) throws {
        for c in changes {
            let snapshot = c.after ?? c.before
            switch c.table {
            case .pages:
                guard snapshot?["notebookId"]?.stringValue == notebookId else {
                    throw LibretaError(.invalid, "La operación cambia páginas de otra libreta")
                }
                if scope == .elementsOnly {
                    // Only in-place page changes: the page existed and stays live, in its notebook and place.
                    guard let before = c.before, let after = c.after,
                          before["sortKey"] == after["sortKey"], before["notebookId"] == after["notebookId"],
                          before["deletedAt"]?.isNull ?? true, after["deletedAt"]?.isNull ?? true else {
                        throw LibretaError(.invalid, Self.pageOperationRefused)
                    }
                }
            case .elements:
                for s in [c.before, c.after].compactMap({ $0 }) {
                    guard let pid = s["pageId"]?.stringValue, try store.notebookId(ofPage: pid) == notebookId else {
                        throw LibretaError(.invalid, "La operación cambia elementos de otra libreta")
                    }
                }
            }
        }
    }

    private func insert(entry: OperationRecord.Entry, kind: String, target: Int64?, state: OperationRecord.State,
                        changes: [RowChange], at t: Int64) throws -> OperationRecord {
        let json = CanonicalJSON.string(.array(changes.map(\.json)))
        try store.db.run("""
            INSERT INTO operations (notebook_id, session_id, entry, kind, target_seq, state, changes_json, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, [notebookId, sessionId, entry.rawValue, kind, target, state.rawValue, json, t])
        let seq = Int64(try store.db.scalarInt("SELECT last_insert_rowid()"))
        return OperationRecord(seq: seq, notebookId: notebookId, sessionId: sessionId, entry: entry, kind: kind,
                               targetSeq: target, state: state, changes: changes, createdAt: t)
    }
}

extension OperationRecord {
    init(row: SQLRow) throws {
        let changes = try (JSONValue.parse(row.string("changes_json") ?? "[]").arrayValue ?? []).map(RowChange.init(json:))
        self.init(seq: row.int64("seq") ?? 0, notebookId: row.string("notebook_id") ?? "", sessionId: row.string("session_id") ?? "",
                  entry: Entry(rawValue: row.string("entry") ?? "") ?? .op, kind: row.string("kind") ?? "other",
                  targetSeq: row.int64("target_seq"), state: State(rawValue: row.string("state") ?? "") ?? .done,
                  changes: changes, createdAt: row.int64("created_at") ?? 0)
    }
}
