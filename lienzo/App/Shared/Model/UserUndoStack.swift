import Foundation

/// Local undo/redo history of the user's own operations.
///
/// Every user gesture is one LienzoCore batch. Undo = `Writer.undoBatch(batchId)`, which records a
/// new batch restoring the previous state; that batch id goes on the redo stack. Redo = undoing
/// that undo batch (the core re-applies the original changes), and its id goes back on the undo
/// stack. Agent batches are never part of this history (they are undone from the activity panel).
struct UserUndoStack {
    struct Entry: Hashable {
        /// Batch to undo (for the redo stack: the undo batch to revert).
        var batchId: String
        /// Spanish description shown in the Edit menu ("Deshacer Mover tarjetas").
        var title: String
    }

    private(set) var undoEntries: [Entry] = []
    private(set) var redoEntries: [Entry] = []
    let limit = 200

    var canUndo: Bool { !undoEntries.isEmpty }
    var canRedo: Bool { !redoEntries.isEmpty }
    var undoTitle: String? { undoEntries.last?.title }
    var redoTitle: String? { redoEntries.last?.title }

    /// Records a new user operation (clears the redo history).
    mutating func record(batchId: String, title: String) {
        undoEntries.append(Entry(batchId: batchId, title: title))
        if undoEntries.count > limit { undoEntries.removeFirst(undoEntries.count - limit) }
        redoEntries.removeAll()
    }

    /// Next entry to undo / redo (left in place until the write succeeds).
    var nextUndo: Entry? { undoEntries.last }
    var nextRedo: Entry? { redoEntries.last }

    @discardableResult mutating func popUndo() -> Entry? { undoEntries.popLast() }
    @discardableResult mutating func popRedo() -> Entry? { redoEntries.popLast() }

    /// After undoing `entry`, remember the batch that performed the undo so it can be redone.
    mutating func pushRedo(_ entry: Entry) { redoEntries.append(entry) }

    /// After redoing, the redo batch becomes undoable again (without clearing the redo stack).
    mutating func pushUndoKeepingRedo(_ entry: Entry) { undoEntries.append(entry) }

    /// Forgets a batch (e.g. the creation of a note that was abandoned empty).
    mutating func remove(batchId: String) {
        undoEntries.removeAll { $0.batchId == batchId }
        redoEntries.removeAll { $0.batchId == batchId }
    }

    mutating func clear() {
        undoEntries.removeAll()
        redoEntries.removeAll()
    }
}
