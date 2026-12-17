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
