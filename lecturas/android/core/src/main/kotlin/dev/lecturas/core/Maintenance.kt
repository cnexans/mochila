@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.LibretaStore
import dev.libreta.core.NotebookFilter
import dev.libreta.core.notebook
import dev.libreta.core.notebooks
import dev.libreta.core.pages
import dev.libreta.core.purgeNotebook

// `Library.check` (Library/Library+Covers.swift) and `NotesNotebook.reconcile` (Notes/NotesNotebook.swift) of
// LecturasCore: «Revisar biblioteca» and `lecturas check` (D52), and the repair of what an interrupted two-store write
// left (D38.4). Pinned by conformance/notes/scenarios/sheets.json and the Swift CLI cross-checks.

/** One finding of [check] / [NotesReconcile.reconcile] (Swift `CheckProblem`). */
data class CheckProblem(val kind: String, val message: String, val bookId: String? = null) {
    val json: JsonValue
        get() {
            val o = linkedMapOf<String, JsonValue>("kind" to JsonValue.Str(kind), "message" to JsonValue.Str(message))
            bookId?.let { o["bookId"] = JsonValue.Str(it) }
            return JsonValue.Obj(o)
        }

    companion object {
        /** The Spanish name of a finding's kind, for human output («Falta el archivo», «Archivo de más»…). */
        fun kindLabel(kind: String): String = when (kind) {
            "integrity" -> "Base dañada"
            "foreign-key" -> "Referencia rota"
            "missing-file" -> "Falta el archivo"
            "file-name-form" -> "Nombre de archivo"
            "changed-file" -> "Archivo cambiado"
            "orphan-row" -> "Fila suelta"
            "stray-file" -> "Archivo de más"
            "stray-cover" -> "Portada de más"
            "stale-claim" -> "Indexado interrumpido"
            "pending-deletion" -> "Eliminación pendiente"
            "sheet-deleted" -> "Hoja borrada"
            "orphan-notebook" -> "Cuaderno suelto"
            "sheet-missing-page" -> "Hoja sin página"
            "sheet-orphan-page" -> "Página sin hoja"
            "sheet-missing-notebook" -> "Falta el cuaderno"
            "sheet-order" -> "Orden de las hojas"
            else -> kind
        }
    }
}

/**
 * Integrity, foreign keys, files without rows, rows without files, covers without books, stale claims, pending
 * deletions and the notes reconciliation; `deep` re-hashes every book; `repair` fixes what maintenance can (stale claims
 * → pending, stray files and covers removed, pending deletions purged, notes reconciled). Swift also reports
 * `file-name-form` (APFS decomposed names, R10), which cannot happen on Android.
 */
fun Library.check(deep: Boolean = false, repair: Boolean = false): List<CheckProblem> {
    val out = ArrayList<CheckProblem>()
    val integrity = integrityCheck()
    if (integrity != "ok") out += CheckProblem("integrity", "La base de datos está dañada: $integrity")
    for (fk in foreignKeyCheck()) out += CheckProblem("foreign-key", "Referencia rota: $fk")
    val rows = db.query("SELECT f.file_name, f.sha256, b.id FROM files f LEFT JOIN books b ON b.file_sha256 = f.sha256")
    val known = HashSet<String>()
    for (r in rows) {
        val name = r.string("file_name") ?: ""
        known += TextKey.fileNameKey(name)
        val f = location.bookFile(name)
        if (!f.isFile) {
            out += CheckProblem("missing-file", "Falta el archivo «$name»", r.string("id"))
        } else if (deep) {
            val sha = r.string("sha256")
            if (sha != null && runCatching { Hashing.sha256(f) }.getOrNull() != sha) {
                out += CheckProblem("changed-file", "El archivo «$name» cambió (sha256 distinto)", r.string("id"))
            }
        }
        if (r.string("id") == null) out += CheckProblem("orphan-row", "«$name» no pertenece a ningún libro")
    }
    for (name in (location.booksDir.list() ?: emptyArray()).sorted()) {
        if (name.startsWith(".")) continue
        if (TextKey.fileNameKey(name) !in known) {
            out += CheckProblem("stray-file", "«$name» está en books/ sin un libro")
            if (repair) location.bookFile(name).delete()
        }
    }
    val ids = db.query("SELECT id FROM books").mapNotNull { it.string("id") }.toHashSet()
    for (name in (location.coversDir.list() ?: emptyArray()).sorted()) {
        if (!name.endsWith(".jpg")) continue
        if (name.dropLast(4) !in ids) {
            out += CheckProblem("stray-cover", "La portada «$name» no pertenece a ningún libro")
            if (repair) java.io.File(location.coversDir, name).delete()
        }
    }
    val stale = db.query(
        "SELECT id FROM books WHERE text_state = 'indexing' AND (text_heartbeat IS NULL OR text_heartbeat < ?)",
        now() - Indexer.STALE_AFTER_MS,
    )
    for (r in stale) out += CheckProblem("stale-claim", "Indexado interrumpido", r.string("id"))
    if (repair && stale.isNotEmpty()) Indexer(this, "check").releaseStaleClaims()
    val pending = pendingDeletions()
    for (id in pending) out += CheckProblem("pending-deletion", "Eliminación sin confirmar", id)
    if (repair && pending.isNotEmpty()) purge(pending)
    out += NotesReconcile.reconcile(this, repair)
    return out
}

/** Swift `NotesNotebook.reconcile` (D38.4). */
object NotesReconcile {
    /**
     * Repairs (with `repair`) or only reports what an interrupted two-store write left: `sheets` rows without a page
     * (deleted), live pages without a row (adopted: no reference, after the last sheet), notebooks without a
     * `book_notebooks` row (purged), soft-deleted rows (purged), notebook page order ≠ `position` order (re-aligned);
     * text boxes re-mirrored into `notes_fts` (D39).
     */
    fun reconcile(library: Library, repair: Boolean = true): List<CheckProblem> {
        val hasStore = java.io.File(library.location.notesDir, "libreta.sqlite").exists()
        val hasRows = library.db.scalarInt("SELECT (SELECT COUNT(*) FROM sheets) + (SELECT COUNT(*) FROM book_notebooks)") > 0
        if (!hasStore && !hasRows) return emptyList()
        val out = ArrayList<CheckProblem>()
        val store = library.notesStore()
        // Soft-deleted rows.
        val deleted = library.db.query("SELECT page_id, book_id FROM sheets WHERE deleted_at IS NOT NULL")
        for (r in deleted) out += CheckProblem("sheet-deleted", "Hoja borrada sin eliminar", r.string("book_id"))
        if (repair && deleted.isNotEmpty()) NotesSheets.purgeDeleted(library)
        val links = library.db.query("SELECT book_id, notebook_id FROM book_notebooks")
        val linkedNotebooks = links.mapNotNull { it.string("notebook_id") }.toHashSet()
        // Notebooks without a row.
        for (nb in (store.notebooks(NotebookFilter.All) + store.notebooks(NotebookFilter.Trash)).map { it.notebook }) {
            if (nb.id in linkedNotebooks) continue
            out += CheckProblem("orphan-notebook", "Cuaderno de notas «${nb.title}» sin libro")
            if (repair) store.purgeNotebook(nb.id)
        }
        for (link in links) {
            val bookId = link.string("book_id") ?: continue
            val nbId = link.string("notebook_id") ?: continue
            val pages = runCatching { store.pages(nbId) }.getOrDefault(emptyList())
            val pageIds = pages.map { it.id }.toHashSet()
            val rows = library.db.query("SELECT page_id, deleted_at FROM sheets WHERE book_id = ?", bookId)
            val rowIds = rows.filter { it.long("deleted_at") == null }.mapNotNull { it.string("page_id") }.toHashSet()
            val anyRowIds = rows.mapNotNull { it.string("page_id") }.toHashSet()
            // Rows without a page.
            for (id in (rowIds - pageIds).sorted()) {
                out += CheckProblem("sheet-missing-page", "Hoja $id sin página en el cuaderno", bookId)
                if (repair) library.write {
                    library.db.run("DELETE FROM sheets WHERE page_id = ?", id)
                    library.db.run("DELETE FROM notes_fts WHERE kind = 'sheet' AND ref_id = ?", id)
                }
            }
            // Pages without a row (adopted).
            for (p in pages) {
                if (p.id in anyRowIds) continue
                out += CheckProblem("sheet-orphan-page", "Página ${p.id} del cuaderno sin hoja", bookId)
                if (repair) library.write {
                    val last = library.db.queryOne("SELECT MAX(position) AS m FROM sheets WHERE book_id = ?", bookId)?.double("m") ?: 0.0
                    library.db.run(
                        "INSERT INTO sheets (page_id, book_id, ref_json, ref_label, position, created_at) VALUES (?, ?, NULL, '', ?, ?)",
                        p.id, bookId, last, library.now(),
                    )
                }
            }
            val rowCount = library.db.scalarInt("SELECT COUNT(*) FROM sheets WHERE book_id = ?", bookId)
            if (pages.isEmpty() || (repair && rowCount == 0)) {
                if (pages.isEmpty()) out += CheckProblem("sheet-missing-notebook", "El cuaderno de notas no está", bookId)
                if (repair) {
                    library.write {
                        library.db.run("DELETE FROM sheets WHERE book_id = ?", bookId)
                        library.db.run("DELETE FROM book_notebooks WHERE book_id = ?", bookId)
                    }
                    if (store.notebook(nbId) != null) store.purgeNotebook(nbId)
                }
                continue
            }
            // Order.
            val wanted = library.sheets(bookId).map { it.pageId }.filter { it in pageIds }
            if (realignOrder(library, store, nbId, bookId, repair)) {
                out += CheckProblem("sheet-order", "El orden del cuaderno no sigue al libro", bookId)
            }
            if (repair) library.write { for (id in wanted) NotesSheets.mirrorText(library, store, id, bookId) }
        }
        return out
    }

    /** Whether the notebook's sheet pages are out of `sheets.position` order; `repair` moves them into it. */
    internal fun realignOrder(library: Library, store: LibretaStore, notebookId: String, bookId: String, repair: Boolean): Boolean {
        if (repair) return NotesExport.realignOrder(library, store, notebookId, bookId)
        val pages = store.pages(notebookId).map { it.id }
        val present = pages.toHashSet()
        val wanted = library.sheets(bookId).map { it.pageId }.filter { it in present }
        val wantedSet = wanted.toHashSet()
        return wanted != pages.filter { it in wantedSet }
    }
}
