import Foundation
@_spi(Lecturas) import LibretaCore

/// What one undo step of the reader did (the «Deshacer …» name, Spanish).
public enum AnnotationOperation: String, Hashable, Sendable, CaseIterable {
    case highlight, highlightColor = "highlight.color", highlightNote = "highlight.note", highlightDelete = "highlight.delete"
    case marker, markerErase = "marker.erase"
    case sticky, stickyText = "sticky.text", stickyInk = "sticky.ink", stickyMove = "sticky.move", stickyColor = "sticky.color"
    case stickyDelete = "sticky.delete"
    case bookmark, bookmarkRename = "bookmark.rename", bookmarkDelete = "bookmark.delete"
    case other

    /// «Deshacer <displayName>».
    public var displayName: String {
        switch self {
        case .highlight: return "resaltar"
        case .highlightColor, .stickyColor: return "cambiar color"
        case .highlightNote: return "nota del resaltado"
        case .highlightDelete: return "borrar resaltado"
        case .marker: return "marcador libre"
        case .markerErase: return "borrar trazos"
        case .sticky: return "nota adhesiva"
        case .stickyText: return "texto de la nota"
        case .stickyInk: return "escritura de la nota"
        case .stickyMove: return "mover nota"
        case .stickyDelete: return "borrar nota"
        case .bookmark: return "marcar página"
        case .bookmarkRename: return "nombre del marcador"
        case .bookmarkDelete: return "borrar marcador"
        case .other: return "cambio"
        }
    }
}

/// The annotation tables an undo step can touch (`sticky_notes` rows carry their `sticky_strokes`).
enum AnnotationTable: String, Hashable, Sendable {
    case bookmarks, highlights, markerStrokes = "marker_strokes", stickyNotes = "sticky_notes"

    /// `notes_fts.kind` mirrored from the row, if any.
    var ftsKind: String? {
        switch self {
        case .highlights: return "highlight"
        case .stickyNotes: return "sticky"
        default: return nil
        }
    }

    var ftsColumn: String? {
        switch self {
        case .highlights: return "note"
        case .stickyNotes: return "text"
        default: return nil
        }
    }
}

/// A full row image: its columns and, for sticky notes, its strokes (ordered by z, id).
struct AnnotationRowImage: Equatable {
    var columns: [String: SQLValue]
    var children: [[String: SQLValue]]
}

struct AnnotationRowKey: Hashable {
    var table: AnnotationTable
    var id: String
}

/// One row changed by an undo step (`before`/`after` nil = absent).
struct AnnotationChange {
    var key: AnnotationRowKey
    var before: AnnotationRowImage?
    var after: AnnotationRowImage?
}

/// Collects the row images of the rows a write touches (the writers call `touch` before changing a row). Bound for
/// the duration of `AnnotationSession.perform` through a task-local, so the plain `Annotations.*` calls need no
/// session parameter.
final class AnnotationRecorder {
    var order: [AnnotationRowKey] = []
    var before: [AnnotationRowKey: AnnotationRowImage?] = [:]

    @TaskLocal static var current: AnnotationRecorder?
}

extension Library {
    /// Called by every annotation writer before it changes `table`/`id` (inside its write transaction).
    func touchAnnotation(_ table: AnnotationTable, _ id: String) throws {
        guard let rec = AnnotationRecorder.current else { return }
        let key = AnnotationRowKey(table: table, id: id)
        guard rec.before[key] == nil else { return }
        rec.before[key] = .some(try annotationImage(table, id))
        rec.order.append(key)
    }

    func annotationImage(_ table: AnnotationTable, _ id: String) throws -> AnnotationRowImage? {
        guard let row = try db.queryOne("SELECT * FROM \(table.rawValue) WHERE id = ?", [id]) else { return nil }
        var cols: [String: SQLValue] = [:]
        for (name, i) in row.columns { cols[name] = row.values[i] }
        var children: [[String: SQLValue]] = []
        if table == .stickyNotes {
            for s in try db.query("SELECT * FROM sticky_strokes WHERE note_id = ? ORDER BY z, id", [id]) {
                var c: [String: SQLValue] = [:]
                for (name, i) in s.columns { c[name] = s.values[i] }
                children.append(c)
            }
        }
        return AnnotationRowImage(columns: cols, children: children)
    }

    /// Sets a row to `image` (nil deletes it), keeping `notes_fts` in step. Inside a write.
    func applyAnnotationImage(_ key: AnnotationRowKey, _ image: AnnotationRowImage?) throws {
        let table = key.table.rawValue
        if key.table == .stickyNotes { try db.run("DELETE FROM sticky_strokes WHERE note_id = ?", [key.id]) }
        try db.run("DELETE FROM \(table) WHERE id = ?", [key.id])
        if let kind = key.table.ftsKind { try db.run("DELETE FROM notes_fts WHERE kind = ? AND ref_id = ?", [kind, key.id]) }
        guard let image else { return }
        func insert(_ table: String, _ cols: [String: SQLValue]) throws {
            let names = cols.keys.sorted()
            try db.run("INSERT INTO \(table) (\(names.joined(separator: ", "))) VALUES (\(names.map { _ in "?" }.joined(separator: ", ")))",
                       names.map { cols[$0]! })
        }
        try insert(table, image.columns)
        for c in image.children { try insert("sticky_strokes", c) }
        if let kind = key.table.ftsKind, let col = key.table.ftsColumn, case .text(let text)? = image.columns[col], !text.isEmpty,
           case .text(let book)? = image.columns["book_id"] {
            try db.run("INSERT INTO notes_fts (book_id, kind, ref_id, text) VALUES (?, ?, ?, ?)", [book, kind, key.id, text])
        }
    }
}

/// Undo / redo of the reader's annotation actions (docs/SPEC.md «Tools»: ⌘Z / ⇧⌘Z undo / redo annotation actions of
/// **this reader session**; D30, D32 «one gesture = one undo step»), the same model as LibretaCore's `OperationLog`:
/// each `perform` is one transaction and one step holding the before/after images of every row it changed. An undo
/// applies the before images only when every row is still as the step left it; otherwise (another window, device or
/// the CLI changed it since) it throws `conflict` «Otro cambio impide deshacer», the step leaves the stack and nothing
/// changes. The history lives as long as the session (one opening of a book in the reader), not across relaunches.
///
/// Not thread-safe: use it from the reader's thread.
public final class AnnotationSession {
    public let library: Library
    public let bookId: String

    struct Step {
        var operation: AnnotationOperation
        var changes: [AnnotationChange]
    }

    private var undoStack: [Step] = []
    private var redoStack: [Step] = []

    public init(library: Library, bookId: String) throws {
        _ = try library.requireBook(bookId)
        self.library = library
        self.bookId = bookId
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    /// What `undo` would revert («Deshacer resaltar»).
    public var undoOperation: AnnotationOperation? { undoStack.last?.operation }
    public var redoOperation: AnnotationOperation? { redoStack.last?.operation }

    /// Runs the `Annotations.*` calls of one gesture as one transaction and one undo step. Changes to other books
    /// are refused (rolled back). A gesture that changed nothing records no step.
    @discardableResult
    public func perform<T>(_ operation: AnnotationOperation, _ body: () throws -> T) throws -> T {
        let rec = AnnotationRecorder()
        let value: T = try library.write {
            let v = try AnnotationRecorder.$current.withValue(rec) { try body() }
            var changes: [AnnotationChange] = []
            for key in rec.order {
                let before = rec.before[key] ?? nil
                let after = try library.annotationImage(key.table, key.id)
                guard before != after else { continue }
                for image in [before, after].compactMap({ $0 }) {
                    guard case .text(bookId)? = image.columns["book_id"] else {
                        throw LibretaError(.invalid, "La operación cambia anotaciones de otro libro")
                    }
                }
                changes.append(AnnotationChange(key: key, before: before, after: after))
            }
            if !changes.isEmpty {
                undoStack.append(Step(operation: operation, changes: changes))
                redoStack.removeAll()
            }
            return v
        }
        return value
    }

    public static let undoConflict = "Otro cambio impide deshacer"
    public static let redoConflict = "Otro cambio impide rehacer"

    /// Reverts the latest step; returns it.
    @discardableResult
    public func undo() throws -> AnnotationOperation {
        guard let step = undoStack.popLast() else { throw LibretaError(.conflict, "No hay nada que deshacer") }
        do {
            try apply(step, undoing: true)
        } catch let e as LibretaError where e.message == Self.undoConflict {
            throw e
        } catch {
            undoStack.append(step)
            throw error
        }
        redoStack.append(step)
        return step.operation
    }

    /// Re-applies the latest undone step; returns it.
    @discardableResult
    public func redo() throws -> AnnotationOperation {
        guard let step = redoStack.popLast() else { throw LibretaError(.conflict, "No hay nada que rehacer") }
        do {
            try apply(step, undoing: false)
        } catch let e as LibretaError where e.message == Self.redoConflict {
            throw e
        } catch {
            redoStack.append(step)
            throw error
        }
        undoStack.append(step)
        return step.operation
    }

    private func apply(_ step: Step, undoing: Bool) throws {
        try library.write {
            for c in step.changes {
                let expected = undoing ? c.after : c.before
                guard try library.annotationImage(c.key.table, c.key.id) == expected else {
                    throw LibretaError(.conflict, undoing ? Self.undoConflict : Self.redoConflict)
                }
            }
            let ordered = undoing ? Array(step.changes.reversed()) : step.changes
            for c in ordered { try library.applyAnnotationImage(c.key, undoing ? c.before : c.after) }
            try library.db.run("UPDATE books SET updated_at = max(updated_at, ?) WHERE id = ?", [library.now(), bookId])
        }
    }
}
