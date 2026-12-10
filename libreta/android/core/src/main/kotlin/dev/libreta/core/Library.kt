package dev.libreta.core

import dev.libreta.core.LibretaStore.Companion.FOLDER_COLUMNS
import dev.libreta.core.LibretaStore.Companion.NOTEBOOK_COLUMNS
import dev.libreta.core.LibretaStore.Companion.PAGE_COLUMNS

// Library operations on folders and notebooks (LibretaCore `Store+Library.swift`). Each public method is one
// transaction; they are not part of the editor's undo.

// MARK: - Folders: reading

fun LibretaStore.folder(id: String): Folder? =
    db.queryOne("SELECT $FOLDER_COLUMNS FROM folders WHERE id = ?", id)?.let(::folderOf)

fun LibretaStore.requireFolder(id: String): Folder = folder(id) ?: throw LibretaException.notFound("la carpeta", id)

/** Live folders directly under `parentId` (null = root), by manual order. */
fun LibretaStore.folders(parentId: String?): List<Folder> =
    db.query("SELECT $FOLDER_COLUMNS FROM folders WHERE parent_id IS ? AND deleted_at IS NULL ORDER BY sort_key, id", parentId)
        .map(::folderOf)

fun LibretaStore.allFolders(): List<Folder> =
    db.query("SELECT $FOLDER_COLUMNS FROM folders WHERE deleted_at IS NULL ORDER BY parent_id, sort_key, id").map(::folderOf)

internal fun LibretaStore.folderSubtree(id: String): List<String> = db.query(
    "WITH RECURSIVE sub(id) AS (SELECT ? UNION ALL SELECT f.id FROM folders f JOIN sub ON f.parent_id = sub.id)\nSELECT id FROM sub",
    id,
).mapNotNull { it.string("id") }

private fun LibretaStore.liveFolder(id: String?): Folder? {
    if (id == null) return null
    val f = requireFolder(id)
    if (f.deletedAt != null) invalid("La carpeta «${f.title}» está en la Papelera")
    return f
}

internal fun LibretaStore.lastSortKey(sql: String, vararg args: Any?): String? = db.queryOne(sql, *args)?.string("k")

// MARK: - Folders: writing

fun LibretaStore.createFolder(title: String, parentId: String? = null): Folder = write {
    liveFolder(parentId)
    val last = lastSortKey("SELECT MAX(sort_key) AS k FROM folders WHERE parent_id IS ?", parentId)
    val t = now()
    val f = Folder(
        IdGenerator.make(), parentId, Titles.forCreation(title, Titles.UNTITLED_FOLDER), SortKey.between(last, null), t, t,
    )
    db.run(
        "INSERT INTO folders ($FOLDER_COLUMNS) VALUES (?, ?, ?, ?, ?, ?, ?)",
        f.id, f.parentId, f.title, f.sortKey, f.createdAt, f.updatedAt, f.deletedAt,
    )
    f
}

fun LibretaStore.renameFolder(id: String, title: String): Folder = write {
    val f = requireFolder(id).copy(title = Titles.forRename(title), updatedAt = now())
    db.run("UPDATE folders SET title = ?, updated_at = ? WHERE id = ?", f.title, f.updatedAt, id)
    f
}

fun LibretaStore.moveFolder(id: String, parentId: String?): Folder = write {
    val f = requireFolder(id)
    if (parentId != null) {
        liveFolder(parentId)
        if (folderSubtree(id).contains(parentId)) invalid("No se puede mover una carpeta dentro de sí misma")
    }
    if (f.parentId == parentId) return@write f
    val last = lastSortKey("SELECT MAX(sort_key) AS k FROM folders WHERE parent_id IS ?", parentId)
    val moved = f.copy(parentId = parentId, sortKey = SortKey.between(last, null), updatedAt = now())
    db.run("UPDATE folders SET parent_id = ?, sort_key = ?, updated_at = ? WHERE id = ?", moved.parentId, moved.sortKey, moved.updatedAt, id)
    moved
}

// MARK: - Notebooks: reading

fun LibretaStore.notebook(id: String): Notebook? =
    db.queryOne("SELECT $NOTEBOOK_COLUMNS FROM notebooks WHERE id = ?", id)?.let(::notebookOf)

fun LibretaStore.requireNotebook(id: String): Notebook = notebook(id) ?: throw LibretaException.notFound("la libreta", id)

fun LibretaStore.notebooks(filter: NotebookFilter = NotebookFilter.All, sort: NotebookSort = NotebookSort.MODIFIED): List<NotebookSummary> = read {
    var rows: List<Notebook> = when (filter) {
        NotebookFilter.All -> db.query("SELECT $NOTEBOOK_COLUMNS FROM notebooks WHERE deleted_at IS NULL").map(::notebookOf)
        is NotebookFilter.InFolder ->
            db.query("SELECT $NOTEBOOK_COLUMNS FROM notebooks WHERE folder_id IS ? AND deleted_at IS NULL", filter.folderId).map(::notebookOf)
        NotebookFilter.Favorites ->
            db.query("SELECT $NOTEBOOK_COLUMNS FROM notebooks WHERE favorite = 1 AND deleted_at IS NULL").map(::notebookOf)
        is NotebookFilter.Recent -> db.query(
            "SELECT $NOTEBOOK_COLUMNS FROM notebooks WHERE opened_at IS NOT NULL AND deleted_at IS NULL\nORDER BY opened_at DESC, id LIMIT ?",
            maxOf(0, filter.limit),
        ).map(::notebookOf)
        NotebookFilter.Trash ->
            db.query("SELECT $NOTEBOOK_COLUMNS FROM notebooks WHERE deleted_at IS NOT NULL ORDER BY deleted_at DESC, id").map(::notebookOf)
    }
    if (filter !is NotebookFilter.Recent && filter != NotebookFilter.Trash) rows = sortedNotebooks(rows, sort)
    rows.map { n ->
        val first = db.queryOne(
            "SELECT $PAGE_COLUMNS FROM pages WHERE notebook_id = ? AND deleted_at IS NULL ORDER BY sort_key, id LIMIT 1", n.id,
        )?.let(::pageOf)
        val count = db.scalarInt("SELECT COUNT(*) FROM pages WHERE notebook_id = ? AND deleted_at IS NULL", n.id)
        NotebookSummary(n, count, first)
    }
}

internal fun sortedNotebooks(rows: List<Notebook>, sort: NotebookSort): List<Notebook> = when (sort) {
    NotebookSort.MODIFIED -> rows.sortedWith { a, b ->
        when {
            a.updatedAt != b.updatedAt -> b.updatedAt.compareTo(a.updatedAt)
            a.createdAt != b.createdAt -> b.createdAt.compareTo(a.createdAt)
            else -> utf8Compare(a.id, b.id)
        }
    }
    NotebookSort.CREATED -> rows.sortedWith { a, b ->
        if (a.createdAt != b.createdAt) b.createdAt.compareTo(a.createdAt) else utf8Compare(a.id, b.id)
    }
    NotebookSort.NAME -> rows.sortedWith { a, b ->
        Titles.nameOrder.compare(Titles.NameKey(a.title, a.createdAt, a.id), Titles.NameKey(b.title, b.createdAt, b.id))
    }
    NotebookSort.MANUAL -> rows.sortedWith { a, b ->
        if (a.sortKey != b.sortKey) utf8Compare(a.sortKey, b.sortKey) else utf8Compare(a.id, b.id)
    }
}

// MARK: - Notebooks: writing

/** Creates a notebook (last in manual order of its folder) with one first page of `paper`. */
fun LibretaStore.createNotebook(
    title: String, folderId: String? = null, cover: CoverSpec = CoverSpec.default, paper: PaperSpec = PaperSpec.default,
): Notebook = write {
    liveFolder(folderId)
    validateCover(cover)
    val p = PaperSpec.fromJson(paper.json)
    val last = lastSortKey("SELECT MAX(sort_key) AS k FROM notebooks WHERE folder_id IS ?", folderId)
    val t = now()
    val n = Notebook(
        IdGenerator.make(), folderId, Titles.forCreation(title, Titles.UNTITLED_NOTEBOOK), cover, p, false,
        SortKey.between(last, null), t, t, null, null, null,
    )
    insertNotebookRow(n)
    insertPageRow(Page(IdGenerator.make(), n.id, SortKey.between(null, null), p, createdAt = t, updatedAt = t))
    n
}

internal fun LibretaStore.insertNotebookRow(n: Notebook) {
    db.run(
        "INSERT INTO notebooks ($NOTEBOOK_COLUMNS) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        n.id, n.folderId, n.title, CanonicalJson.string(n.cover.json), CanonicalJson.string(n.defaultPaper.json),
        n.favorite, n.sortKey, n.createdAt, n.updatedAt, n.openedAt, n.deletedAt, n.lastPageId,
    )
    reindex(n)
}

internal fun LibretaStore.validateCover(cover: CoverSpec) {
    cover.validate()
    val a = cover.imageAssetId ?: return
    val found = asset(a) ?: invalid("La imagen de la portada no está en la biblioteca")
    if (!found.mime.startsWith("image/")) invalid("La portada no es una imagen")
}

private fun LibretaStore.updateNotebook(id: String, change: (Notebook) -> Notebook): Notebook = write {
    val n = change(requireNotebook(id)).copy(updatedAt = now())
    db.run(
        "UPDATE notebooks SET folder_id = ?, title = ?, cover_json = ?, default_paper_json = ?, favorite = ?,\n    sort_key = ?, updated_at = ? WHERE id = ?",
        n.folderId, n.title, CanonicalJson.string(n.cover.json), CanonicalJson.string(n.defaultPaper.json),
        n.favorite, n.sortKey, n.updatedAt, id,
    )
    reindex(n)
    n
}

fun LibretaStore.renameNotebook(id: String, title: String): Notebook {
    val t = Titles.forRename(title)
    return updateNotebook(id) { it.copy(title = t) }
}

fun LibretaStore.setCover(id: String, cover: CoverSpec): Notebook = write {
    validateCover(cover)
    updateNotebook(id) { it.copy(cover = cover) }
}

fun LibretaStore.setDefaultPaper(id: String, paper: PaperSpec): Notebook {
    val p = PaperSpec.fromJson(paper.json)
    return updateNotebook(id) { it.copy(defaultPaper = p) }
}

fun LibretaStore.setFavorite(id: String, favorite: Boolean): Notebook = updateNotebook(id) { it.copy(favorite = favorite) }

fun LibretaStore.moveNotebook(id: String, folderId: String?): Notebook = write {
    liveFolder(folderId)
    val current = requireNotebook(id)
    if (current.folderId == folderId) return@write current
    val last = lastSortKey("SELECT MAX(sort_key) AS k FROM notebooks WHERE folder_id IS ?", folderId)
    val key = SortKey.between(last, null)
    updateNotebook(id) { it.copy(folderId = folderId, sortKey = key) }
}

/** Records that the editor opened the notebook (at `pageId`). Does not change `updatedAt`. */
fun LibretaStore.markOpened(id: String, pageId: String? = null) {
    write {
        requireNotebook(id)
        if (pageId != null && notebookIdOfPage(pageId) != id) throw LibretaException.notFound("la página", pageId)
        db.run("UPDATE notebooks SET opened_at = ?, last_page_id = COALESCE(?, last_page_id) WHERE id = ?", now(), pageId, id)
    }
}

/** Deep copy titled "<title> (copia)", right after the original. */
fun LibretaStore.duplicateNotebook(id: String): Notebook = write {
    val src = requireNotebook(id)
    val next = lastSortKey(
        "SELECT MIN(sort_key) AS k FROM notebooks WHERE folder_id IS ? AND sort_key > ?", src.folderId, src.sortKey,
    )
    val t = now()
    var title = src.title + Titles.COPY_SUFFIX
    if (title.codePointCount(0, title.length) > Limits.MAX_TITLE_LENGTH) title = Titles.sanitize(title) ?: src.title
    val copy = Notebook(
        IdGenerator.make(), src.folderId, title, src.cover, src.defaultPaper, false, SortKey.between(src.sortKey, next),
        t, t, null, null, null,
    )
    insertNotebookRow(copy)
    for (p in pages(id)) copyPage(p, copy.id, p.sortKey, t)
    copy
}

internal fun LibretaStore.copyPage(p: Page, notebookId: String, sortKey: String, t: Long): Page {
    val np = Page(IdGenerator.make(), notebookId, sortKey, p.paper, p.background, p.bookmarked, t, t)
    insertPageRow(np)
    for (e in elements(p.id)) {
        insertElementRow(Element(IdGenerator.make(), np.id, e.zKey, e.content.keepingGrain(e.id), e.bounds, t, t))
    }
    pageText(p.id)?.let { setPageText(np.id, it) }
    return np
}

// MARK: - Trash

/** What the Papelera shows: items trashed on their own. */
data class TrashContents(val folders: List<Folder>, val notebooks: List<Notebook>, val pages: List<Page>)

data class MaintenanceReport(
    val purgedFolders: Int, val purgedNotebooks: Int, val purgedPages: Int, val prunedOperations: Int, val deletedAssets: Int,
)

fun LibretaStore.trashFolder(id: String) {
    write {
        val f = requireFolder(id)
        if (f.deletedAt != null) return@write
        val t = now()
        for (fid in folderSubtree(id)) {
            db.run("UPDATE folders SET deleted_at = ?, updated_at = ? WHERE id = ? AND deleted_at IS NULL", t, t, fid)
            db.run("UPDATE notebooks SET deleted_at = ? WHERE folder_id = ? AND deleted_at IS NULL", t, fid)
        }
    }
}

fun LibretaStore.restoreFolder(id: String) {
    write {
        val f = requireFolder(id)
        val stamp = f.deletedAt ?: return@write
        val t = now()
        for (fid in folderSubtree(id)) {
            db.run("UPDATE folders SET deleted_at = NULL, updated_at = ? WHERE id = ? AND deleted_at = ?", t, fid, stamp)
            db.run("UPDATE notebooks SET deleted_at = NULL WHERE folder_id = ? AND deleted_at = ?", fid, stamp)
        }
        val p = f.parentId
        if (p != null && folder(p)?.deletedAt != null) {
            val last = lastSortKey("SELECT MAX(sort_key) AS k FROM folders WHERE parent_id IS NULL")
            db.run("UPDATE folders SET parent_id = NULL, sort_key = ? WHERE id = ?", SortKey.between(last, null), id)
        }
    }
}

fun LibretaStore.trashNotebook(id: String) {
    write {
        val n = requireNotebook(id)
        if (n.deletedAt != null) return@write
        db.run("UPDATE notebooks SET deleted_at = ? WHERE id = ?", now(), id)
    }
}

fun LibretaStore.restoreNotebook(id: String) {
    write {
        val n = requireNotebook(id)
        if (n.deletedAt == null) return@write
        var folderId = n.folderId
        var sortKey = n.sortKey
        if (folderId != null && folder(folderId)?.deletedAt != null) {
            folderId = null
            val last = lastSortKey("SELECT MAX(sort_key) AS k FROM notebooks WHERE folder_id IS NULL")
            sortKey = SortKey.between(last, null)
        }
        db.run("UPDATE notebooks SET deleted_at = NULL, folder_id = ?, sort_key = ? WHERE id = ?", folderId, sortKey, id)
    }
}

private fun prefixed(columns: String, alias: String) = columns.split(",").joinToString(", ") { "$alias." + it.trim() }

fun LibretaStore.trash(): TrashContents = read {
    val folders = db.query(
        "SELECT ${prefixed(FOLDER_COLUMNS, "f")}\nFROM folders f LEFT JOIN folders p ON p.id = f.parent_id\n" +
            "WHERE f.deleted_at IS NOT NULL AND (p.id IS NULL OR p.deleted_at IS NULL OR p.deleted_at <> f.deleted_at)\n" +
            "ORDER BY f.deleted_at DESC, f.id",
    ).map(::folderOf)
    val notebooks = db.query(
        "SELECT ${prefixed(NOTEBOOK_COLUMNS, "n")}\nFROM notebooks n LEFT JOIN folders f ON f.id = n.folder_id\n" +
            "WHERE n.deleted_at IS NOT NULL AND (f.id IS NULL OR f.deleted_at IS NULL OR f.deleted_at <> n.deleted_at)\n" +
            "ORDER BY n.deleted_at DESC, n.id",
    ).map(::notebookOf)
    val pages = db.query(
        "SELECT ${prefixed(PAGE_COLUMNS, "p")}\nFROM pages p JOIN notebooks n ON n.id = p.notebook_id\n" +
            "WHERE p.deleted_at IS NOT NULL AND n.deleted_at IS NULL\nORDER BY p.deleted_at DESC, p.id",
    ).map(::pageOf)
    TrashContents(folders, notebooks, pages)
}

private const val ONLY_FROM_TRASH = "Solo se puede eliminar definitivamente desde la Papelera"

fun LibretaStore.deleteFolderForever(id: String) {
    write {
        val f = requireFolder(id)
        if (f.deletedAt == null) invalid(ONLY_FROM_TRASH)
        purgeFolderTree(id)
    }
}

fun LibretaStore.deleteNotebookForever(id: String) {
    write {
        val n = requireNotebook(id)
        if (n.deletedAt == null) invalid(ONLY_FROM_TRASH)
        db.run("DELETE FROM notebooks WHERE id = ?", id)
    }
}

fun LibretaStore.deletePagesForever(ids: List<String>) {
    write {
        for (id in ids) {
            val p = requirePage(id)
            if (p.deletedAt == null) invalid(ONLY_FROM_TRASH)
            db.run("DELETE FROM pages WHERE id = ?", id)
        }
    }
}

private fun LibretaStore.purgeFolderTree(id: String) {
    val ids = folderSubtree(id)
    for (fid in ids.reversed()) db.run("DELETE FROM notebooks WHERE folder_id = ?", fid)
    db.run("DELETE FROM folders WHERE id = ?", id)
}

/** Run at launch: purges trash > 30 days, prunes the log > 30 days, collects unreferenced assets. */
fun LibretaStore.runMaintenance(): MaintenanceReport {
    val limit = now() - LibretaStore.TRASH_RETENTION_DAYS * MILLISECONDS_PER_DAY
    val opsLimit = now() - LibretaStore.OPERATION_RETENTION_DAYS * MILLISECONDS_PER_DAY
    var purgedPages = 0
    var purgedNotebooks = 0
    var purgedFolders = 0
    var pruned = 0
    write {
        purgedPages = db.run("DELETE FROM pages WHERE deleted_at IS NOT NULL AND deleted_at <= ?", limit)
        purgedNotebooks = db.run("DELETE FROM notebooks WHERE deleted_at IS NOT NULL AND deleted_at <= ?", limit)
        val before = db.scalarInt("SELECT COUNT(*) FROM folders")
        val folders = db.query("SELECT id FROM folders WHERE deleted_at IS NOT NULL AND deleted_at <= ?", limit)
            .mapNotNull { it.string("id") }
        for (id in folders) if (folder(id) != null) purgeFolderTree(id)
        purgedFolders = before - db.scalarInt("SELECT COUNT(*) FROM folders")
        pruned = db.run("DELETE FROM operations WHERE created_at <= ?", opsLimit)
    }
    val deleted = collectGarbage()
    return MaintenanceReport(purgedFolders, purgedNotebooks, purgedPages, pruned, deleted)
}
