package dev.libreta.core

/** Kind of a synced Libreta document (schema v3 `sync_dirty.doc_kind`). LibretaCore `SyncDocumentKind`. */
@LibretaSyncApi
enum class SyncDocumentKind(val raw: String) {
    FOLDER("folder"),
    NOTEBOOK("notebook"),
    ;

    companion object {
        fun of(raw: String?): SyncDocumentKind? = entries.firstOrNull { it.raw == raw }
    }
}

/** One document whose synced rows changed at [generation] (deletions included). */
@LibretaSyncApi
data class SyncDirtyDocument(val kind: SyncDocumentKind, val nativeId: String, val generation: Long)

/** Answer of [syncChanges]: the generation it is consistent with and the documents changed after the asked one. */
@LibretaSyncApi
data class SyncChanges(val generation: Long, val documents: List<SyncDirtyDocument>)

/**
 * Stamps the rows the triggers marked during this outer write with one new generation (schema v3). Runs inside the
 * write's transaction after the touches flush.
 */
internal fun LibretaStore.flushSyncGenerationImpl(db: SqliteDatabase) {
    val bumped = db.run(
        """
        UPDATE sync_generation SET value = value + 1
        WHERE EXISTS (SELECT 1 FROM sync_dirty WHERE generation > (SELECT value FROM sync_generation))
        """.trimIndent(),
    )
    if (bumped > 0) db.run("UPDATE sync_dirty SET born = 0 WHERE born = 1")
}

@LibretaSyncApi
val LibretaStore.isSyncTrackingEnabled: Boolean
    get() = read { (db.queryOne("SELECT enabled FROM sync_tracking")?.long("enabled") ?: 0L) != 0L }

/** Turns tracking on and marks every folder and notebook (trashed ones included) dirty as the baseline. */
@LibretaSyncApi
fun LibretaStore.enableSyncTracking() {
    syncCreateAdapterTables()
    write {
        db.run("UPDATE sync_tracking SET enabled = 1")
        for ((kind, table) in listOf("folder" to "folders", "notebook" to "notebooks")) {
            db.run(
                """
                INSERT INTO sync_dirty (doc_kind, native_id, generation)
                SELECT ?, id, (SELECT value FROM sync_generation) + 1 FROM $table WHERE true
                ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation
                """.trimIndent(),
                kind,
            )
        }
    }
}

/** Turns tracking off; existing marks stay. */
@LibretaSyncApi
fun LibretaStore.disableSyncTracking() {
    write { db.run("UPDATE sync_tracking SET enabled = 0") }
}

/**
 * Runs [body] in one write with the change triggers off, restoring the flag after: for writes a received revision
 * implies but that are not local edits (a remote folder delete moving its live children to the parent first). Marks
 * already present stay, so concurrent local work is still captured.
 */
@LibretaSyncApi
fun <T> LibretaStore.syncUntracked(body: () -> T): T = write {
    val was = db.queryOne("SELECT enabled FROM sync_tracking")?.long("enabled") ?: 0L
    db.run("UPDATE sync_tracking SET enabled = 0")
    try {
        body()
    } finally {
        db.run("UPDATE sync_tracking SET enabled = ?", was)
    }
}

/** The last committed generation. */
@LibretaSyncApi
fun LibretaStore.syncGeneration(): Long = read { db.queryOne("SELECT value FROM sync_generation")?.long("value") ?: 0L }

/** Documents changed after [generation]; runs as a write so marks left by raw SQL paths are stamped first. */
@LibretaSyncApi
fun LibretaStore.syncChanges(since: Long): SyncChanges = write {
    flushSyncGenerationImpl(db)
    val current = db.queryOne("SELECT value FROM sync_generation")?.long("value") ?: 0L
    val docs = db.query(
        """
        SELECT doc_kind, native_id, generation FROM sync_dirty WHERE generation > ? AND generation <= ?
        ORDER BY doc_kind, native_id
        """.trimIndent(),
        since, current,
    ).mapNotNull { r ->
        val kind = SyncDocumentKind.of(r.string("doc_kind")) ?: return@mapNotNull null
        SyncDirtyDocument(kind, r.string("native_id") ?: return@mapNotNull null, r.long("generation") ?: 0L)
    }
    SyncChanges(current, docs)
}

/** Live (not trashed) folders and notebooks, by id (LibretaCore `syncLiveDocuments`). */
@LibretaSyncApi
fun LibretaStore.syncLiveDocuments(): Pair<List<Folder>, List<Notebook>> = read {
    val folders = db.query("SELECT ${LibretaStore.FOLDER_COLUMNS} FROM folders WHERE deleted_at IS NULL ORDER BY id").map(::folderOf)
    val notebooks = db.query("SELECT ${LibretaStore.NOTEBOOK_COLUMNS} FROM notebooks WHERE deleted_at IS NULL ORDER BY id")
        .map(::notebookOf)
    folders to notebooks
}

/**
 * Every folder and notebook, trashed ones included (a grant still covers a document after it went to the trash, so its
 * delete reaches the peer).
 */
@LibretaSyncApi
fun LibretaStore.syncAllDocuments(): Pair<List<Folder>, List<Notebook>> = read {
    val folders = db.query("SELECT ${LibretaStore.FOLDER_COLUMNS} FROM folders ORDER BY id").map(::folderOf)
    val notebooks = db.query("SELECT ${LibretaStore.NOTEBOOK_COLUMNS} FROM notebooks ORDER BY id").map(::notebookOf)
    folders to notebooks
}

/** Approximate synced size of a notebook: element rows plus the distinct assets its live content uses. */
@LibretaSyncApi
fun LibretaStore.syncNotebookBytes(id: String): Long = read {
    val rows = db.queryOne(
        """
        SELECT IFNULL(SUM(length(e.data_json) + IFNULL(length(e.stroke_blob), 0)), 0) AS n
        FROM elements e JOIN pages p ON p.id = e.page_id WHERE p.notebook_id = ? AND p.deleted_at IS NULL
        """.trimIndent(),
        id,
    )?.long("n") ?: 0L
    // Asset IDs from the JSON columns only: decoding every element (stroke blobs included) made ROOTS and the selection
    // screen read the whole library. Only image elements carry an asset.
    val assets = sortedSetOf<String>()
    notebook(id)?.cover?.imageAssetId?.let { assets.add(it) }
    for (r in db.query(
        """
        SELECT background_json AS j FROM pages WHERE notebook_id = ? AND deleted_at IS NULL AND background_json IS NOT NULL
        UNION ALL
        SELECT e.data_json AS j FROM elements e JOIN pages p ON p.id = e.page_id
        WHERE p.notebook_id = ? AND p.deleted_at IS NULL AND e.kind = 'image'
        """.trimIndent(),
        id, id,
    )) {
        r.string("j")?.let { j -> runCatching { JsonValue.parse(j) }.getOrNull()?.get("assetId")?.stringValue }?.let { assets.add(it) }
    }
    rows + assets.sumOf { asset(it)?.byteSize ?: 0L }
}
