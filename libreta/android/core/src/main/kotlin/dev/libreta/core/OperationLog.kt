package dev.libreta.core

/** Kinds of editor operations (`operations.kind`). */
enum class OperationKind(override val raw: String, val displayName: String) : RawEnum {
    ADD("add", "añadir"),
    REMOVE("remove", "eliminar"),
    ERASE("erase", "borrar"),
    TRANSFORM("transform", "transformar"),
    RECOLOR("recolor", "cambiar color"),
    RESTYLE("restyle", "cambiar estilo"),
    EDIT_TEXT("edit-text", "editar texto"),
    ADD_PAGE("page.add", "añadir página"),
    DUPLICATE_PAGE("page.duplicate", "duplicar página"),
    DELETE_PAGE("page.delete", "eliminar página"),
    MOVE_PAGE("page.move", "mover página"),
    BOOKMARK("page.bookmark", "marcador"),
    PAPER("page.paper", "cambiar papel"),
    OTHER("other", "cambio"),
}

/** One persisted entry of the operation log. */
data class OperationRecord(
    val seq: Long,
    val notebookId: String,
    val sessionId: String,
    val entry: Entry,
    val kind: String,
    val targetSeq: Long?,
    val state: State,
    val changes: List<RowChange>,
    val createdAt: Long,
) {
    enum class Entry(override val raw: String) : RawEnum { OP("op"), UNDO("undo"), REDO("redo") }
    enum class State(override val raw: String) : RawEnum { DONE("done"), UNDONE("undone"), DISCARDED("discarded"), APPLIED("applied") }

    fun json(includeChanges: Boolean = false): JsonValue {
        val o = linkedMapOf(
            "seq" to seq.json, "notebookId" to notebookId.json, "sessionId" to sessionId.json, "entry" to entry.raw.json,
            "kind" to kind.json, "targetSeq" to JsonValue.long(targetSeq), "state" to state.raw.json,
            "changeCount" to changes.size.json,
            "elements" to changes.count { it.table == RowChange.Table.ELEMENTS }.json,
            "pages" to changes.count { it.table == RowChange.Table.PAGES }.json,
            "createdAt" to createdAt.json,
        )
        if (includeChanges) o["changes"] = JsonValue.Arr(changes.map { it.json })
        return JsonValue.Obj(o)
    }

    companion object {
        internal fun of(row: SqlRow): OperationRecord {
            val changes = (JsonValue.parse(row.string("changes_json") ?: "[]").arrayValue ?: emptyList()).map { RowChange.fromJson(it) }
            return OperationRecord(
                row.long("seq") ?: 0, row.string("notebook_id") ?: "", row.string("session_id") ?: "",
                rawEnum<Entry>(row.string("entry") ?: "") ?: Entry.OP, row.string("kind") ?: "other", row.long("target_seq"),
                rawEnum<State>(row.string("state") ?: "") ?: State.DONE, changes, row.long("created_at") ?: 0,
            )
        }
    }
}

/**
 * Operation-based undo/redo for one open notebook (LibretaCore `OperationLog`): every `perform` is one transaction
 * and one persisted undo step; undo/redo per session.
 */
class OperationLog(
    val store: LibretaStore,
    val notebookId: String,
    val sessionId: String = IdGenerator.make(),
    /** What the session may record (A13); Libreta's own sessions use [Scope.FULL]. */
    val scope: Scope = Scope.FULL,
) {
    init {
        store.requireNotebook(notebookId)
    }

    /** What a session may record (A13, «Core additions for Lecturas»; LibretaCore `OperationLog.Scope`). */
    enum class Scope(val raw: String) {
        /** Every page and element operation (Libreta's own sessions). */
        FULL("full"),

        /**
         * Element operations, plus page changes that keep the page where it is (paper, bookmark): adding, deleting,
         * trashing, restoring or moving a page is refused with [PAGE_OPERATION_REFUSED], so undo can never add or
         * remove pages behind an embedding app's back (Lecturas' notes sheets, which it adds and deletes itself).
         */
        ELEMENTS_ONLY("elementsOnly"),
    }

    data class Result<T>(val value: T, val record: OperationRecord?)

    fun <T> perform(kind: OperationKind, body: () -> T): Result<T> = perform(kind.raw, body)

    fun <T> perform(kind: String, body: () -> T): Result<T> = store.write {
        val (value, changes) = store.capturing(body)
        checkScope(changes)
        if (changes.isEmpty()) return@write Result(value, null)
        val t = store.now()
        store.db.run(
            "UPDATE operations SET state = 'discarded' WHERE notebook_id = ? AND session_id = ? AND entry = 'op' AND state = 'undone'",
            notebookId, sessionId,
        )
        Result(value, insert(OperationRecord.Entry.OP, kind, null, OperationRecord.State.DONE, changes, t))
    }

    fun undoCandidate(): OperationRecord? = store.db.queryOne(
        "SELECT * FROM operations WHERE notebook_id = ? AND session_id = ? AND entry = 'op' AND state = 'done'\nORDER BY seq DESC LIMIT 1",
        notebookId, sessionId,
    )?.let { OperationRecord.of(it) }

    fun redoCandidate(): OperationRecord? = store.db.queryOne(
        "SELECT * FROM operations WHERE notebook_id = ? AND session_id = ? AND entry = 'op' AND state = 'undone'\nORDER BY seq ASC LIMIT 1",
        notebookId, sessionId,
    )?.let { OperationRecord.of(it) }

    val canUndo: Boolean get() = runCatching { undoCandidate() }.getOrNull() != null
    val canRedo: Boolean get() = runCatching { redoCandidate() }.getOrNull() != null

    /**
     * Reverts the latest done op of this session (LibretaCore `undo`). When another session changed a row this op
     * touched since, throws `conflict` [UNDO_CONFLICT] and the op leaves the stack (`discarded`); nothing else changes.
     * The same happens when undoing would leave a notebook without live pages.
     */
    fun undo(): OperationRecord {
        val outcome: kotlin.Result<OperationRecord> = store.write {
            val target = undoCandidate() ?: throw LibretaException(LibretaErrorCode.CONFLICT, "No hay nada que deshacer")
            if (!rowsAreAsLeft(target, undoing = true)) {
                store.db.run("UPDATE operations SET state = 'discarded' WHERE seq = ?", target.seq)
                return@write kotlin.Result.failure(LibretaException(LibretaErrorCode.CONFLICT, UNDO_CONFLICT))
            }
            val inverse = target.changes.reversed().map { it.inverse }
            // Another session may have deleted the other pages since (an undone «Añadir página» would then leave the
            // notebook empty): refused like any other conflict.
            if (store.leavesANotebookWithoutPages(inverse) || store.reusesATakenKey(inverse)) {
                store.db.run("UPDATE operations SET state = 'discarded' WHERE seq = ?", target.seq)
                return@write kotlin.Result.failure(LibretaException(LibretaErrorCode.CONFLICT, UNDO_CONFLICT))
            }
            val (_, applied) = store.capturing { store.apply(inverse) }
            store.db.run("UPDATE operations SET state = 'undone' WHERE seq = ?", target.seq)
            kotlin.Result.success(insert(OperationRecord.Entry.UNDO, target.kind, target.seq, OperationRecord.State.APPLIED, applied, store.now()))
        }
        return outcome.getOrThrow()
    }

    /** Re-applies the latest undone op of this session; as [undo], [REDO_CONFLICT] when another session changed its rows. */
    fun redo(): OperationRecord {
        val outcome: kotlin.Result<OperationRecord> = store.write {
            val target = redoCandidate() ?: throw LibretaException(LibretaErrorCode.CONFLICT, "No hay nada que rehacer")
            if (!rowsAreAsLeft(target, undoing = false)) {
                store.db.run("UPDATE operations SET state = 'discarded' WHERE seq = ?", target.seq)
                return@write kotlin.Result.failure(LibretaException(LibretaErrorCode.CONFLICT, REDO_CONFLICT))
            }
            if (store.leavesANotebookWithoutPages(target.changes) || store.reusesATakenKey(target.changes)) {
                store.db.run("UPDATE operations SET state = 'discarded' WHERE seq = ?", target.seq)
                return@write kotlin.Result.failure(LibretaException(LibretaErrorCode.CONFLICT, REDO_CONFLICT))
            }
            val (_, applied) = store.capturing { store.apply(target.changes) }
            store.db.run("UPDATE operations SET state = 'done' WHERE seq = ?", target.seq)
            kotlin.Result.success(insert(OperationRecord.Entry.REDO, target.kind, target.seq, OperationRecord.State.APPLIED, applied, store.now()))
        }
        return outcome.getOrThrow()
    }

    /** Whether every row `op` touched is as it left it (undo: last `after`) or found it (redo: first `before`). */
    private fun rowsAreAsLeft(op: OperationRecord, undoing: Boolean): Boolean {
        val expected = LinkedHashMap<Pair<RowChange.Table, String>, JsonValue?>()
        for (c in op.changes) {
            val key = c.table to c.id
            if (undoing) expected[key] = c.after else if (!expected.containsKey(key)) expected[key] = c.before
        }
        for ((key, image) in expected) {
            val (table, id) = key
            when (table) {
                RowChange.Table.PAGES -> {
                    val current = store.page(id)
                    if (image == null) { if (current != null) return false; continue }
                    val want = runCatching { Page.fromJson(image) }.getOrNull()
                    if (current == null || want != current) return false
                }
                RowChange.Table.ELEMENTS -> {
                    val current = store.element(id)
                    if (image == null) { if (current != null) return false; continue }
                    val want = runCatching { Element.fromJson(image) }.getOrNull()
                    if (current == null || want != current) return false
                }
            }
        }
        return true
    }

    // Convenience operations (one gesture each)

    fun addElements(contents: List<ElementContent>, pageId: String): List<Element> =
        perform(OperationKind.ADD) { store.addElements(contents, pageId) }.value

    fun removeElements(ids: List<String>) {
        perform(OperationKind.REMOVE) { store.removeElements(ids) }
    }

    fun replaceElements(ids: List<String>, contents: List<ElementContent>, pageId: String): List<Element> =
        perform(OperationKind.ERASE) { store.replaceElements(ids, contents, pageId) }.value

    fun updateElements(elements: List<Element>, kind: OperationKind = OperationKind.TRANSFORM): List<Element> =
        perform(kind) { store.updateElements(elements) }.value

    fun addPage(position: PagePosition = PagePosition.End, paper: PaperSpec? = null): Page =
        perform(OperationKind.ADD_PAGE) { store.addPage(notebookId, position, paper) }.value

    fun duplicatePage(id: String): Page = perform(OperationKind.DUPLICATE_PAGE) { store.duplicatePage(id) }.value

    fun deletePages(ids: List<String>) {
        perform(OperationKind.DELETE_PAGE) { store.deletePages(ids) }
    }

    fun movePages(ids: List<String>, position: PagePosition) {
        perform(OperationKind.MOVE_PAGE) { store.movePages(ids, position) }
    }

    fun setBookmarked(pageId: String, bookmarked: Boolean) {
        perform(OperationKind.BOOKMARK) { store.setBookmarked(pageId, bookmarked) }
    }

    fun setPaper(change: PaperChange, pageIds: List<String>) {
        perform(OperationKind.PAPER) { store.setPaper(change, pageIds) }
    }

    fun setPaperForAllPages(change: PaperChange) {
        perform(OperationKind.PAPER) { store.setPaperForAllPages(change, notebookId) }
    }

    private fun checkScope(changes: List<RowChange>) {
        for (c in changes) {
            val snapshot = c.after ?: c.before
            when (c.table) {
                RowChange.Table.PAGES -> {
                    if (snapshot?.get("notebookId")?.stringValue != notebookId) invalid("La operación cambia páginas de otra libreta")
                    if (scope == Scope.ELEMENTS_ONLY) {
                        // Only in-place page changes: the page existed and stays live, in its notebook and place.
                        val before = c.before
                        val after = c.after
                        if (before == null || after == null || before["sortKey"] != after["sortKey"] ||
                            before["notebookId"] != after["notebookId"] ||
                            !(before["deletedAt"]?.isNull ?: true) || !(after["deletedAt"]?.isNull ?: true)
                        ) {
                            invalid(PAGE_OPERATION_REFUSED)
                        }
                    }
                }
                RowChange.Table.ELEMENTS -> for (s in listOfNotNull(c.before, c.after)) {
                    val pid = s["pageId"]?.stringValue
                    if (pid == null || store.notebookIdOfPage(pid) != notebookId) invalid("La operación cambia elementos de otra libreta")
                }
            }
        }
    }

    private fun insert(
        entry: OperationRecord.Entry, kind: String, target: Long?, state: OperationRecord.State, changes: List<RowChange>, t: Long,
    ): OperationRecord {
        val json = CanonicalJson.string(JsonValue.Arr(changes.map { it.json }))
        store.db.run(
            "INSERT INTO operations (notebook_id, session_id, entry, kind, target_seq, state, changes_json, created_at)\nVALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            notebookId, sessionId, entry.raw, kind, target, state.raw, json, t,
        )
        val seq = store.db.scalarLong("SELECT last_insert_rowid()")
        return OperationRecord(seq, notebookId, sessionId, entry, kind, target, state, changes, t)
    }

    companion object {
        const val UNDO_CONFLICT = "Otro cambio impide deshacer"

        /** The refusal of a page operation in an [Scope.ELEMENTS_ONLY] session. */
        const val PAGE_OPERATION_REFUSED = "Esta sesión solo cambia el contenido de las páginas"
        const val REDO_CONFLICT = "Otro cambio impide rehacer"

        /** Entries of a notebook (all sessions unless `sessionId`), newest first. */
        fun entries(store: LibretaStore, notebookId: String, sessionId: String? = null, limit: Int = 100): List<OperationRecord> =
            store.db.query(
                "SELECT * FROM operations WHERE notebook_id = ? AND (? IS NULL OR session_id = ?) ORDER BY seq DESC LIMIT ?",
                notebookId, sessionId, sessionId, maxOf(0, limit),
            ).map { OperationRecord.of(it) }
    }
}
