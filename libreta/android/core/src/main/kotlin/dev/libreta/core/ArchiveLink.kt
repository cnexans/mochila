package dev.libreta.core

// The link of a received notebook carried by its `.libreta` export (LibretaCore `LibretaArchive+Link.swift`;
// docs/SPEC.md «Implementation decisions», «The link when Libreta moves to a new device»): `exportNotebook` of a
// notebook that is the live target of a `notebook_links` row writes an optional top-level `link` object, and
// `importNotebook` / `openArchive` restore the link and the received keys when no live notebook holds that key.

/**
 * The top-level `link` object of a `.libreta`: the sender's notebook key, its display name and the items already
 * received into the exported pages (page ids are the file's own).
 */
data class ArchiveLink(val key: String, val source: String, val receivedItems: List<Item>) {
    data class Item(val key: String, val pageId: String) {
        val json: JsonValue get() = jsonObj("key" to key.json, "pageId" to pageId.json)
    }

    val json: JsonValue
        get() = jsonObj("key" to key.json, "source" to source.json, "receivedItems" to JsonValue.Arr(receivedItems.map { it.json }))

    companion object {
        /**
         * Reads and validates a `link` object against the file's page ids (unknown keys ignored). Errors: `invalid`
         * «El archivo .libreta no es válido: link…».
         */
        fun fromJson(json: JsonValue, pageIds: Set<String>): ArchiveLink {
            val o = json.objectValue ?: throw ArchiveAppend.invalid("link no es un objeto")
            val key = o["key"]?.stringValue?.takeIf { ArchiveAppend.isValidKey(it, ArchiveAppend.MAX_NOTEBOOK_KEY) }
                ?: throw ArchiveAppend.invalid("link.key no es válido")
            val source = o["source"]?.stringValue?.takeIf { it.codePointCount(0, it.length) in 1..ArchiveAppend.MAX_SOURCE }
                ?: throw ArchiveAppend.invalid("link.source no es válido")
            val items = o["receivedItems"]?.arrayValue ?: throw ArchiveAppend.invalid("link.receivedItems no es válido")
            val seen = HashSet<String>()
            val parsed = items.mapIndexed { i, item ->
                val k = item["key"]?.stringValue?.takeIf { ArchiveAppend.isValidKey(it, ArchiveAppend.MAX_ITEM_KEY) }
                    ?: throw ArchiveAppend.invalid("link.receivedItems[$i].key no es válida")
                val pageId = item["pageId"]?.stringValue?.takeIf { it in pageIds }
                    ?: throw ArchiveAppend.invalid("link.receivedItems[$i].pageId no es una página del archivo")
                if (!seen.add(k)) throw ArchiveAppend.invalid("link.receivedItems tiene claves repetidas")
                Item(k, pageId)
            }
            return ArchiveLink(key, source, parsed)
        }
    }
}

/**
 * The `link` to write for an export of `notebook` with `pages` (notebook order): null unless the notebook is live and
 * some `notebook_links` row points at it (the most recently updated one, then by key). Items: the received items whose
 * page is exported, in page order (then key).
 */
internal fun LibretaStore.exportLink(notebook: Notebook, pages: List<Page>): ArchiveLink? {
    if (notebook.deletedAt != null) return null
    val row = db.queryOne(
        "SELECT key, source FROM notebook_links WHERE notebook_id = ? ORDER BY updated_at DESC, key LIMIT 1", notebook.id,
    ) ?: return null
    val key = row.string("key") ?: return null
    val source = row.string("source") ?: return null
    val order = HashMap<String, Int>()
    pages.forEachIndexed { i, p -> order[p.id] = i }
    val items = db.query("SELECT item_key, page_id FROM received_items WHERE notebook_id = ? AND page_id IS NOT NULL", notebook.id)
        .mapNotNull { r ->
            val k = r.string("item_key") ?: return@mapNotNull null
            val p = r.string("page_id") ?: return@mapNotNull null
            val i = order[p] ?: return@mapNotNull null
            i to ArchiveLink.Item(k, p)
        }
        .sortedWith(compareBy<Pair<Int, ArchiveLink.Item>> { it.first }.thenBy { it.second.key })
        .map { it.second }
    return ArchiveLink(key, source, items)
}

/**
 * Inside an import's transaction: restores `link` onto `notebookId` when no live notebook holds its key (a trashed or
 * vanished target is replaced), with its received items mapped through `idMap`. Returns whether it was restored.
 */
internal fun LibretaStore.restoreLink(link: ArchiveLink, notebookId: String, idMap: Map<String, String>): Boolean {
    if (linkedLiveNotebook(link.key) != null) return false
    val t = now()
    db.run(
        """
        INSERT INTO notebook_links (key, notebook_id, source, created_at, updated_at) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET notebook_id = excluded.notebook_id, source = excluded.source,
            updated_at = excluded.updated_at
        """.trimIndent(),
        link.key, notebookId, link.source, t, t,
    )
    for (item in link.receivedItems) {
        val pageId = idMap[item.pageId] ?: continue
        db.run("INSERT OR IGNORE INTO received_items (notebook_id, item_key, page_id, received_at) VALUES (?, ?, ?, ?)", notebookId, item.key, pageId, t)
    }
    return true
}
