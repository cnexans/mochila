package dev.libreta.core

import java.io.File

/**
 * A received notebook in native IDs, validated and written by [syncApplyNotebook] (LibretaCore `SyncNotebookImage`).
 * Favorite, opened time, last page and trash state stay local.
 */
@LibretaSyncApi
class SyncNotebookImage(val notebook: Notebook, val pages: List<Page>, val elements: List<Element>) {
    companion object {
        private fun exactKeys(j: JsonValue, keys: Set<String>, what: String) {
            val o = j.objectValue
            if (o == null || o.keys != keys) throw LibretaException.invalid("$what: campos no válidos")
        }

        /** Decodes payloads whose IDs the adapter already translated, with the import readers. */
        fun decode(notebook: JsonValue, pages: List<JsonValue>, elements: List<JsonValue>): SyncNotebookImage {
            exactKeys(notebook, setOf("id", "title", "cover", "defaultPaper", "createdAt", "updatedAt", "sortKey", "folderId"), "libreta")
            val r = JsonReader(notebook, "libreta")
            val folder = notebook["folderId"]
            val n = Notebook(
                id = r.string("id"),
                folderId = if (folder == null || folder.isNull) null else folder.stringValue ?: throw r.fail("folderId", "debe ser un texto"),
                title = r.string("title"), cover = CoverSpec.fromJson(r.value("cover")),
                defaultPaper = PaperSpec.fromJson(r.value("defaultPaper")), favorite = false, sortKey = r.string("sortKey"),
                createdAt = r.long("createdAt"), updatedAt = r.long("updatedAt"), openedAt = null, deletedAt = null, lastPageId = null,
            )
            val ps = pages.map {
                exactKeys(it, setOf("id", "notebookId", "sortKey", "paper", "background", "bookmarked", "createdAt", "updatedAt"), "página")
                Page.fromJson(it)
            }
            val allowed = setOf("id", "pageId", "kind", "zKey", "data", "createdAt", "updatedAt", "stroke")
            val es = elements.map {
                val o = it.objectValue
                if (o == null || !allowed.containsAll(o.keys)) throw LibretaException.invalid("elemento: campos no válidos")
                Element.fromJson(it)
            }
            return SyncNotebookImage(n, ps, es)
        }
    }
}

/** An asset a revision needs that may not be in the library yet: a verified private file (sync staging). */
@LibretaSyncApi
data class SyncIncomingAsset(val id: String, val mime: String, val file: File)

/** Private staging directory for incoming sync objects: same volume as the assets, outside the tmp sweep. */
@LibretaSyncApi
val LibretaStore.syncStagingDir: File get() = File(location.root, "sync-staging")

/** Removes staged files no pending transfer keeps (called on start). */
@LibretaSyncApi
fun LibretaStore.syncCleanStaging(keeping: Set<String>) {
    syncStagingDir.listFiles()?.forEach { if (it.name !in keeping) it.deleteRecursively() }
}

/** Creates the adapter's pin table (on enable, never at migration: Lecturas stores never get it). */
@LibretaSyncApi
fun LibretaStore.syncCreateAdapterTables() {
    write {
        db.exec(
            """
            CREATE TABLE IF NOT EXISTS libreta_sync_pins (
                asset_id TEXT NOT NULL,
                reason TEXT NOT NULL,
                PRIMARY KEY (asset_id, reason)
            )
            """.trimIndent(),
        )
    }
}

private val LibretaStore.hasSyncPins: Boolean
    get() = db.queryOne("SELECT 1 AS x FROM sqlite_master WHERE type = 'table' AND name = 'libreta_sync_pins'") != null

@LibretaSyncApi
fun LibretaStore.syncPinAssets(ids: List<String>, reason: String) {
    syncCreateAdapterTables()
    write { for (id in ids) db.run("INSERT OR IGNORE INTO libreta_sync_pins (asset_id, reason) VALUES (?, ?)", id, reason) }
}

@LibretaSyncApi
fun LibretaStore.syncUnpinAssets(reason: String) {
    if (!hasSyncPins) return
    write { db.run("DELETE FROM libreta_sync_pins WHERE reason = ?", reason) }
}

internal fun LibretaStore.syncPinnedAssetIds(): Set<String> =
    if (!hasSyncPins) emptySet() else db.query("SELECT asset_id FROM libreta_sync_pins").mapNotNull { it.string("asset_id") }.toSet()

@LibretaSyncApi
fun LibretaStore.syncHasAsset(id: String): Boolean = asset(id) != null

/** Stores incoming assets (hash, PDF page count and carried-image rules checked) inside the caller's write. */
@LibretaSyncApi
fun LibretaStore.syncStoreIncomingAssets(assets: List<SyncIncomingAsset>) {
    write {
        for (a in assets) {
            if (asset(a.id) != null) continue
            if (!IdGenerator.isAssetId(a.id)) throw LibretaException.invalid("Recurso con un id no válido")
            // Hashed and parsed from the file, never read whole (a PDF background may be larger than the heap). A read
            // failure is an `io` error, not a hash mismatch; running out of memory is «too large», never a mismatch.
            if (AssetInspector.sha256(a.file) != a.id) throw LibretaException.invalid("Un recurso recibido no coincide con su sha256")
            var width: Int? = null
            var height: Int? = null
            var pageCount: Int? = null
            when {
                a.mime == "application/pdf" ->
                    pageCount = MemoryBudget.guard("Un PDF recibido") { AssetInspector.pdfPageCount(a.file) }
                        ?: throw LibretaException.invalid("Un PDF recibido no se puede abrir")
                a.mime.startsWith("image/") -> {
                    val (w, h) = LibretaArchive.checkCarriedImage(a.file, a.mime)
                    width = w
                    height = h
                }
                else -> throw LibretaException.invalid("Un recurso recibido no es una imagen ni un PDF")
            }
            // The staged file stays for a retry if this write rolls back (a later refusal, or the engine's commit
            // failing): a hard link to it (a copy where linking fails) moves into the library (Swift twin).
            val link = File(a.file.parentFile, ".apply-" + IdGenerator.make())
            try {
                try {
                    java.nio.file.Files.createLink(link.toPath(), a.file.toPath())
                } catch (_: Exception) {
                    a.file.copyTo(link, overwrite = true)
                }
                storeAsset(link, a.id, a.mime, width, height, pageCount)
            } catch (e: java.io.IOException) {
                throw LibretaException(LibretaErrorCode.IO, "No se puede guardar el recurso: ${e.message}")
            } finally {
                link.delete() // gone once moved; only a failed move leaves it
            }
        }
    }
}

private fun LibretaStore.syncValidate(image: SyncNotebookImage) {
    val n = image.notebook
    if (!IdGenerator.isId(n.id)) throw LibretaException.invalid("Libreta recibida con un id no válido")
    if (image.pages.isEmpty()) throw LibretaException.invalid("Una libreta necesita al menos una página")
    if (!SortKey.isValid(n.sortKey)) throw LibretaException.invalid("Clave de orden no válida: ${n.sortKey}")
    n.folderId?.let { if (folder(it)?.let { f -> f.deletedAt == null } != true) throw LibretaException.invalid("La carpeta de la libreta recibida no existe o está en la Papelera") }
    n.cover.imageAssetId?.let { if (asset(it) == null) throw LibretaException.invalid("La portada recibida no está en la biblioteca") }
    val pageIds = HashSet<String>()
    for (p in image.pages) {
        if (!IdGenerator.isId(p.id) || !pageIds.add(p.id)) throw LibretaException.invalid("Página recibida con un id no válido")
        if (!SortKey.isValid(p.sortKey)) throw LibretaException.invalid("Clave de orden no válida: ${p.sortKey}")
        page(p.id)?.let { if (it.notebookId != n.id) throw LibretaException.invalid("Una página recibida pertenece a otra libreta") }
        validateBackground(p.background)
    }
    val elementIds = HashSet<String>()
    for (e in image.elements) {
        if (!IdGenerator.isId(e.id) || !elementIds.add(e.id)) throw LibretaException.invalid("Elemento recibido con un id no válido")
        if (e.pageId !in pageIds) throw LibretaException.invalid("Un elemento recibido no tiene su página")
        if (!SortKey.isValid(e.zKey)) throw LibretaException.invalid("Clave de orden no válida: ${e.zKey}")
        e.content.assetId?.let {
            val a = asset(it)
            if (a == null || !a.mime.startsWith("image/")) throw LibretaException.invalid("Una imagen recibida no está en la biblioteca")
        }
        element(e.id)?.let { if (notebookIdOfPage(it.pageId) != n.id) throw LibretaException.invalid("Un elemento recibido pertenece a otra libreta") }
    }
}

/**
 * Writes [image] over the local notebook of the same id (or creates it) through the row writers; live pages missing
 * from the image are trashed; the remote `updatedAt` is kept (LibretaCore `syncApplyNotebook`).
 */
@LibretaSyncApi
fun LibretaStore.syncApplyNotebook(image: SyncNotebookImage) {
    write {
        syncValidate(image)
        val n = image.notebook
        if (notebook(n.id) != null) {
            db.run(
                """
                UPDATE notebooks SET folder_id = ?, title = ?, cover_json = ?, default_paper_json = ?, sort_key = ?,
                    created_at = ?, updated_at = ?, deleted_at = NULL WHERE id = ?
                """.trimIndent(),
                n.folderId, n.title, CanonicalJson.string(n.cover.json), CanonicalJson.string(n.defaultPaper.json), n.sortKey,
                n.createdAt, n.updatedAt, n.id,
            )
        } else {
            db.run(
                """
                INSERT INTO notebooks (id, folder_id, title, cover_json, default_paper_json, favorite, sort_key, created_at,
                    updated_at, opened_at, deleted_at, last_page_id) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, NULL, NULL, NULL)
                """.trimIndent(),
                n.id, n.folderId, n.title, CanonicalJson.string(n.cover.json), CanonicalJson.string(n.defaultPaper.json), n.sortKey,
                n.createdAt, n.updatedAt,
            )
        }
        reindex(notebook(n.id)!!)
        var newPdfPages = false
        val wanted = image.pages.map { it.id }.toSet()
        for (incoming in image.pages) {
            val p = incoming.copy(notebookId = n.id, deletedAt = null)
            val before = page(p.id)
            if (before != null) {
                if (p.background is PageBackground.Pdf && p.background != before.background) newPdfPages = true
                updatePageRow(p, before)
            } else {
                if (p.background is PageBackground.Pdf) newPdfPages = true
                insertPageRow(p)
            }
        }
        val t = now()
        for (p in pages(n.id)) if (p.id !in wanted) updatePageRow(p.copy(deletedAt = t), p)
        val keep = image.elements.map { it.id }.toSet()
        for (e in image.elements) {
            val before = element(e.id)
            if (before != null) updateElementRow(e, before) else insertElementRow(e)
        }
        for (pid in wanted) for (e in elements(pid)) if (e.id !in keep) deleteElementRow(e)
        if (newPdfPages) reindexPdfText(n.id)
        untouch(n.id)
    }
}

/** Creates or updates a folder from a received root; a cycle or a missing parent is refused. */
@LibretaSyncApi
fun LibretaStore.syncApplyFolder(id: String, title: String, parentId: String?) {
    write {
        if (!IdGenerator.isId(id)) throw LibretaException.invalid("Carpeta recibida con un id no válido")
        if (parentId != null) {
            if (folder(parentId)?.let { it.deletedAt == null } != true) throw LibretaException.invalid("La carpeta padre recibida no existe o está en la Papelera")
            if (parentId == id || parentId in folderSubtree(id)) throw LibretaException.invalid("Mover la carpeta recibida haría un ciclo")
        }
        val t = now()
        val name = Titles.forCreation(title, Titles.UNTITLED_FOLDER)
        val local = folder(id)
        fun lastKey() = db.queryOne("SELECT MAX(sort_key) AS k FROM folders WHERE parent_id IS ?", parentId)?.string("k")
        if (local != null) {
            if (local.title == name && local.parentId == parentId && local.deletedAt == null) return@write
            val sortKey = if (local.parentId != parentId) SortKey.between(lastKey(), null) else local.sortKey
            db.run(
                "UPDATE folders SET title = ?, parent_id = ?, sort_key = ?, updated_at = ?, deleted_at = NULL WHERE id = ?",
                name, parentId, sortKey, t, id,
            )
        } else {
            db.run(
                "INSERT INTO folders (id, parent_id, title, sort_key, created_at, updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, NULL)",
                id, parentId, name, SortKey.between(lastKey(), null), t, t,
            )
        }
    }
}
