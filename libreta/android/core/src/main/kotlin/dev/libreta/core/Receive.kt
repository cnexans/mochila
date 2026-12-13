package dev.libreta.core

import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.io.InputStream

// Receiving notes from another app (docs/SPEC.md «Receiving notes from Lecturas"; LibretaCore
// `LibretaArchive+Receive.swift`): a `.libreta` with a top-level `append` object lands in ONE notebook per
// `append.notebookKey`, created the first time and growing at the end; items already received are skipped. Plain
// `.libreta` files keep importing as new notebooks ([openArchive]).

/**
 * The top-level `append` object of a `.libreta` written for Libreta's receive side (LibretaCore `ArchiveAppend`):
 * which notebook the pages go to, its title when it has to be created, the sending app and one idempotency key per
 * page. Unknown keys are ignored.
 */
data class ArchiveAppend(val notebookKey: String, val title: String, val source: String, val items: List<Item>) {
    data class Item(val pageId: String, val key: String) {
        val json: JsonValue get() = jsonObj("pageId" to pageId.json, "key" to key.json)
    }

    val json: JsonValue
        get() = jsonObj(
            "notebookKey" to notebookKey.json, "title" to title.json, "source" to source.json,
            "items" to JsonValue.Arr(items.map { it.json }),
        )

    /** The rules of «The `append` object» against the archive's pages (in file order). */
    fun validate(pageIds: List<String>) {
        if (!isValidKey(notebookKey, MAX_NOTEBOOK_KEY)) throw invalid("append.notebookKey no es válido")
        val sourceCount = source.codePointCount(0, source.length)
        if (sourceCount < 1 || sourceCount > MAX_SOURCE) throw invalid("append.source no es válido")
        if (items.size != pageIds.size || items.zip(pageIds).any { (i, p) -> i.pageId != p }) {
            throw invalid("append.items no coincide con las páginas del archivo")
        }
        val seen = HashSet<String>()
        items.forEachIndexed { i, item ->
            if (!isValidKey(item.key, MAX_ITEM_KEY)) throw invalid("append.items[$i].key no es válida")
            if (!seen.add(item.key)) throw invalid("append.items tiene claves repetidas")
        }
    }

    companion object {
        const val MAX_NOTEBOOK_KEY = 200
        const val MAX_ITEM_KEY = 300
        const val MAX_SOURCE = 64

        /** Reads an `append` object (unknown keys ignored). Shape errors use the receive side's wording. */
        fun fromJson(json: JsonValue): ArchiveAppend {
            val o = json.objectValue ?: throw invalid("append no es un objeto")
            val key = o["notebookKey"]?.stringValue ?: throw invalid("append.notebookKey no es válido")
            val title = o["title"]?.stringValue ?: throw invalid("append.title no es válido")
            val source = o["source"]?.stringValue ?: throw invalid("append.source no es válido")
            val items = o["items"]?.arrayValue ?: throw invalid("append.items no coincide con las páginas del archivo")
            val parsed = items.mapIndexed { i, item ->
                val pageId = item["pageId"]?.stringValue ?: throw invalid("append.items no coincide con las páginas del archivo")
                val k = item["key"]?.stringValue ?: throw invalid("append.items[$i].key no es válida")
                Item(pageId, k)
            }
            return ArchiveAppend(key, title, source, parsed)
        }

        /** `A–Z a–z 0–9 . _ : @ -`, 1…`max` characters. */
        fun isValidKey(s: String, max: Int): Boolean {
            if (s.isEmpty() || s.codePointCount(0, s.length) > max) return false
            return s.all { c -> c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' || c == '.' || c == '_' || c == ':' || c == '@' || c == '-' }
        }

        internal fun invalid(what: String) = LibretaException(LibretaErrorCode.INVALID, "El archivo .libreta no es válido: $what")
    }
}

/** Outcome of [receiveArchive] (LibretaCore `ArchiveReceiveResult`). */
data class ArchiveReceiveResult(
    /** The notebook the pages went to (created or found through `notebook_links`). */
    val notebook: Notebook,
    /** The notebook was created by this receive (no link, or the linked one is in the Papelera or gone). */
    val created: Boolean,
    /** Ids of the pages added, in file order (empty when every item had already arrived). */
    val appendedPageIds: List<String>,
    /** Items of the file already received into that notebook. */
    val skippedCount: Int,
    /** `append.source`: the sending app's display name. */
    val source: String,
) {
    /**
     * The confirmation the apps and the CLI show (identical in both cores): «Se creó «Notas — X» con 2 páginas de
     * Lecturas», «Se agregaron 2 páginas de Lecturas a «Notas — X»», «Ya estaban en «Notas — X»: 3 páginas de
     * Lecturas» (singular «1 página», «Se agregó 1 página…»).
     */
    val message: String
        get() {
            val from = Titles.sanitize(source) ?: "otra app"
            fun pages(n: Int) = if (n == 1) "1 página" else "$n páginas"
            if (created) return "Se creó «${notebook.title}» con ${pages(appendedPageIds.size)} de $from"
            if (appendedPageIds.isNotEmpty()) {
                val verb = if (appendedPageIds.size == 1) "Se agregó" else "Se agregaron"
                return "$verb ${pages(appendedPageIds.size)} de $from a «${notebook.title}»"
            }
            return "Ya estaban en «${notebook.title}»: ${pages(skippedCount)} de $from"
        }

    /** The page to show after receiving: the first appended page, or null (then: the notebook's last live page). */
    val firstAppendedPageId: String? get() = appendedPageIds.firstOrNull()

    val json: JsonValue
        get() = jsonObj(
            "notebook" to notebook.json, "created" to created.json,
            "appendedPageIds" to JsonValue.Arr(appendedPageIds.map { it.json }), "skippedCount" to skippedCount.json,
            "source" to source.json, "message" to message.json,
        )
}

/** What [openArchive] did with a `.libreta`. */
sealed class ArchiveOpenResult {
    abstract val notebook: Notebook

    /** No `append` object: imported as a new notebook. */
    data class Imported(val result: ArchiveImportResult) : ArchiveOpenResult() {
        override val notebook: Notebook get() = result.notebook
    }

    /** With `append`: received. */
    data class Received(val result: ArchiveReceiveResult) : ArchiveOpenResult() {
        override val notebook: Notebook get() = result.notebook
    }

    val receive: ArchiveReceiveResult? get() = (this as? Received)?.result
}

/** A row of `notebook_links`. */
data class NotebookLink(val key: String, val notebookId: String, val source: String, val createdAt: Long, val updatedAt: Long) {
    val json: JsonValue
        get() = jsonObj(
            "key" to key.json, "notebookId" to notebookId.json, "source" to source.json,
            "createdAt" to createdAt.json, "updatedAt" to updatedAt.json,
        )
}

/** A row of `received_items` (`pageId` null once the page was deleted for good). */
data class ReceivedItem(val notebookId: String, val key: String, val pageId: String?, val receivedAt: Long) {
    val json: JsonValue
        get() = jsonObj(
            "notebookId" to notebookId.json, "key" to key.json, "pageId" to JsonValue.str(pageId),
            "receivedAt" to receivedAt.json,
        )
}

/**
 * Receives a `.libreta` carrying an `append` object: validates the whole file as [importNotebook] does plus the
 * `append` rules before writing anything, then in one transaction finds the notebook linked to `append.notebookKey`
 * (or creates it in `folderId`, titled `append.title`), skips the items it already received and appends the others
 * after its last page. A file without `append` is `invalid` (use [openArchive] to accept both).
 */
fun LibretaStore.receiveArchive(file: File, folderId: String? = null): ArchiveReceiveResult =
    openFile(file) { receive(it, folderId, dispatch = false).receive!! }

/** [receiveArchive] from a stream (e.g. a content URI), read once; the stream is not closed. */
fun LibretaStore.receiveArchive(input: InputStream, folderId: String? = null): ArchiveReceiveResult =
    receive(input, folderId, dispatch = false).receive!!

/** [receiveArchive] from bytes. */
fun LibretaStore.receiveArchive(data: ByteArray, folderId: String? = null): ArchiveReceiveResult {
    if (data.size > LibretaArchive.MAX_ARCHIVE_BYTES) invalid("El archivo .libreta es demasiado grande (máximo 1 GB)")
    return receiveArchive(ByteArrayInputStream(data), folderId)
}

/**
 * The way every `.libreta` from outside (the app, share targets) is opened: receives when the file has an `append`
 * object, imports it as a new notebook otherwise. One read of the file.
 */
fun LibretaStore.openArchive(file: File, folderId: String? = null): ArchiveOpenResult =
    openFile(file) { receive(it, folderId, dispatch = true) }

/** [openArchive] from a stream (e.g. a content URI), read once; the stream is not closed. */
fun LibretaStore.openArchive(input: InputStream, folderId: String? = null): ArchiveOpenResult =
    receive(input, folderId, dispatch = true)

/** [openArchive] from bytes. */
fun LibretaStore.openArchive(data: ByteArray, folderId: String? = null): ArchiveOpenResult {
    if (data.size > LibretaArchive.MAX_ARCHIVE_BYTES) invalid("El archivo .libreta es demasiado grande (máximo 1 GB)")
    return openArchive(ByteArrayInputStream(data), folderId)
}

/** Every `notebook_links` row, by key. */
fun LibretaStore.notebookLinks(): List<NotebookLink> =
    db.query("SELECT key, notebook_id, source, created_at, updated_at FROM notebook_links ORDER BY key").map { r ->
        NotebookLink(
            r.string("key") ?: "", r.string("notebook_id") ?: "", r.string("source") ?: "",
            r.long("created_at") ?: 0, r.long("updated_at") ?: 0,
        )
    }

/** `received_items` rows (of one notebook, or all), in the order they were received (then by key). */
fun LibretaStore.receivedItems(notebookId: String? = null): List<ReceivedItem> {
    val sql = "SELECT notebook_id, item_key, page_id, received_at FROM received_items" +
        (if (notebookId == null) "" else " WHERE notebook_id = ?") + " ORDER BY received_at, item_key"
    val rows = if (notebookId == null) db.query(sql) else db.query(sql, notebookId)
    return rows.map { r ->
        ReceivedItem(r.string("notebook_id") ?: "", r.string("item_key") ?: "", r.string("page_id"), r.long("received_at") ?: 0)
    }
}

private fun <T> openFile(file: File, body: (InputStream) -> T): T {
    if (file.length() > LibretaArchive.MAX_ARCHIVE_BYTES) invalid("El archivo .libreta es demasiado grande (máximo 1 GB)")
    val input = try {
        FileInputStream(file)
    } catch (e: IOException) {
        throw LibretaException(LibretaErrorCode.IO, "No se puede leer ${file.name}: ${e.message}")
    }
    return input.use(body)
}

private fun LibretaStore.receive(input: InputStream, folderId: String?, dispatch: Boolean): ArchiveOpenResult {
    val hooks = ArchiveImportHooks(this, dispatch)
    val imported = try {
        importNotebook(input, folderId, ArchiveIdPolicy.FRESH, hooks)
    } catch (t: Throwable) {
        // Every item had already arrived: nothing was written (the transaction, if any, rolled back).
        val id = hooks.nothingNewIn
        val append = hooks.append
        if (id == null || append == null) throw t
        if (hooks.droppedStagedPages) runCatching { collectGarbage() }
        return ArchiveOpenResult.Received(ArchiveReceiveResult(requireNotebook(id), false, emptyList(), append.items.size, append.source))
    }
    // Assets of pages that had already arrived (stored before the transaction) are collected at once.
    if (hooks.droppedStagedPages) runCatching { collectGarbage() }
    val append = hooks.append ?: return ArchiveOpenResult.Imported(imported)
    return ArchiveOpenResult.Received(
        ArchiveReceiveResult(imported.notebook, hooks.created, hooks.appended, hooks.skipped, append.source),
    )
}

/** The live notebook `key` points at (null without a link, or when it is in the Papelera). */
internal fun LibretaStore.linkedLiveNotebook(key: String): Notebook? {
    val id = db.queryOne("SELECT notebook_id FROM notebook_links WHERE key = ?", key)?.string("notebook_id") ?: return null
    return notebook(id)?.takeIf { it.deletedAt == null }
}

internal fun LibretaStore.receivedKeys(notebookId: String): Set<String> =
    db.query("SELECT item_key FROM received_items WHERE notebook_id = ?", notebookId).mapNotNull { it.string("item_key") }.toSet()

/**
 * [importNotebook]'s receive hooks (LibretaCore `ArchiveImportHooks`): the file is parsed, validated and staged as a
 * new notebook by the ordinary import; [inspect] checks `append` once the whole file is valid (before any asset is
 * stored) and [finish] moves the staged pages where `append` says, inside the import's transaction.
 */
internal class ArchiveImportHooks(private val store: LibretaStore, private val dispatch: Boolean) {
    var append: ArchiveAppend? = null
        private set
    private var archivePageIds: List<String> = emptyList()
    var created = false
        private set
    var appended: List<String> = emptyList()
        private set
    var skipped = 0
        private set
    /** Set when every item had already arrived in this notebook (the import is then stopped, nothing written). */
    var nothingNewIn: String? = null
        private set
    /** [finish] re-extracted the PDF search text of the received pages itself. */
    var reindexedInTransaction = false
        private set
    /** [finish] dropped staged pages that had already arrived (their assets may be unreferenced; collected after). */
    var droppedStagedPages = false
        private set

    /** Validates `append` and returns the title of the notebook to create (null for a plain import). */
    fun inspect(root: Map<String, JsonValue>, pageIds: List<String>): String? {
        val raw = root["append"]
        if (raw == null || raw.isNull) {
            if (dispatch) return null
            throw ArchiveAppend.invalid("falta append")
        }
        val a = ArchiveAppend.fromJson(raw)
        a.validate(pageIds)
        append = a
        archivePageIds = pageIds
        store.linkedLiveNotebook(a.notebookKey)?.let { n ->
            val recorded = store.receivedKeys(n.id)
            if (a.items.all { recorded.contains(it.key) }) throw nothingNew(n.id)
        }
        val fileTitle = Titles.forCreation(root["notebook"]?.get("title")?.stringValue, Titles.UNTITLED_NOTEBOOK)
        return Titles.forCreation(a.title, fileTitle)
    }

    /** Inside the import's write transaction, with `staged` inserted. Returns where the pages ended (null: plain import). */
    fun finish(staged: Notebook, idMap: Map<String, String>): String? {
        val a = append ?: return null
        val db = store.db
        val t = store.now()
        val stagedPages = archivePageIds.map { idMap.getValue(it) }
        // Looked up again inside the transaction: a concurrent receive of the same key is serialized here.
        val target = store.linkedLiveNotebook(a.notebookKey)
        val recorded = target?.let { store.receivedKeys(it.id) } ?: emptySet()
        val keep = ArrayList<Pair<String, String>>()
        for ((item, pageId) in a.items.zip(stagedPages)) {
            if (recorded.contains(item.key)) {
                skipped++
                droppedStagedPages = true
                db.run("DELETE FROM pages WHERE id = ?", pageId)
            } else {
                keep.add(item.key to pageId)
            }
        }
        if (keep.isEmpty() && target != null) throw nothingNew(target.id)
        // Search text of PDF-backed pages, while they are still in the staged notebook.
        store.reindexPdfText(staged.id)
        reindexedInTransaction = true
        val notebookId = target?.id ?: staged.id
        // After every page of the target (its Papelera's too, as addPage at the end): visibly after the last live
        // page, and a trashed page restored later never shares a sort key with a received one.
        val last = target?.let { db.queryOne("SELECT MAX(sort_key) AS k FROM pages WHERE notebook_id = ?", it.id)?.string("k") }
        val keys = SortKey.between(last, null, keep.size)
        keep.forEachIndexed { i, (_, pageId) ->
            val before = store.requirePage(pageId)
            store.updatePageRow(before.copy(notebookId = notebookId, sortKey = keys[i]), before)
        }
        if (target != null) {
            db.run("UPDATE search_docs SET notebook_id = ? WHERE notebook_id = ? AND page_id IS NOT NULL", target.id, staged.id)
            db.run("DELETE FROM notebooks WHERE id = ?", staged.id)
            db.run("UPDATE notebook_links SET source = ?, updated_at = ? WHERE key = ?", a.source, t, a.notebookKey)
            store.touch(target.id)
        } else {
            created = true
            db.run(
                """
                INSERT INTO notebook_links (key, notebook_id, source, created_at, updated_at) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET notebook_id = excluded.notebook_id, source = excluded.source,
                    updated_at = excluded.updated_at
                """.trimIndent(),
                a.notebookKey, staged.id, a.source, t, t,
            )
        }
        for ((key, pageId) in keep) {
            db.run("INSERT INTO received_items (notebook_id, item_key, page_id, received_at) VALUES (?, ?, ?, ?)", notebookId, key, pageId, t)
        }
        appended = keep.map { it.second }
        return notebookId
    }

    private fun nothingNew(notebookId: String): LibretaException {
        nothingNewIn = notebookId
        skipped = append?.items?.size ?: 0
        return LibretaException(LibretaErrorCode.CONFLICT, "Nada nuevo que recibir")
    }
}
