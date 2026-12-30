package dev.lienzo.app

import dev.lienzo.core.Actor
import dev.lienzo.core.EntityType
import dev.lienzo.core.Item
import dev.lienzo.core.Json
import dev.lienzo.core.JsonValue
import dev.lienzo.core.LienzoArchive
import dev.lienzo.core.jsonObject
import java.io.File

/** Who wrote an imported card on the Mac: shown as "Claude · importado (.lienzo)" while the card is untouched. */
data class AgentMark(
    val actor: String,
    /** Version of the card right after the import; any later edit bumps it and ends the mark. */
    val version: Int,
    /** The import batch (Activity groups the marks under it). */
    val batchId: String,
    val importedAt: Double,
)

/**
 * Agent authorship of imported content. A `.lienzo` carries each board's, card's and connection's `updatedBy`,
 * but importing writes them in the user's import batch (the core stamps the writer's actor), so the original
 * agent authorship is kept here, in a small sidecar file of the library (`android-provenance.json`; the shared
 * SQLite schema is not touched). Exporting restores `updatedBy` for entities that are still untouched, so an
 * agent's boards, cards and connections stay agent-authored when they travel Mac → Android → Mac. Only cards
 * are shown as Claude's on screen (badge, Activity); boards and connections are kept for the round trip.
 *
 * The app uses one instance per library in the process, [shared]: MainActivity can run twice (a `.lienzo` opened
 * from another app's task starts a second one next to the user's), and each instance would otherwise save its own
 * maps over the other's records. Every instance also re-reads the file when it changed on disk since it last read
 * or wrote it (before answering and before saving), so even separate instances never drop each other's marks.
 */
class Provenance(private val file: File) {
    /** Cards, by library id. */
    private val marks = LinkedHashMap<String, AgentMark>()
    private val connectionMarks = LinkedHashMap<String, AgentMark>()
    private val boardMarks = LinkedHashMap<String, AgentMark>()

    /** (last modified, length) of the file as this instance last read or wrote it; null when there was none. */
    private var diskStamp: Pair<Long, Long>? = null

    /**
     * Import batches whose marks are recorded but whose write transaction has not committed yet ([recordImport]
     * with `uncommitted`): their entities are not visible to other connections, so [prune] must not take them for
     * deleted ones.
     */
    private val uncommittedBatches = HashSet<String>()

    init {
        sync()
    }

    private fun stamp(): Pair<Long, Long>? = if (file.isFile) file.lastModified() to file.length() else null

    /** Reloads the maps when the file is not what this instance last read or wrote. */
    @Synchronized
    private fun sync() {
        val now = stamp()
        if (now == diskStamp) return
        diskStamp = now
        marks.clear()
        connectionMarks.clear()
        boardMarks.clear()
        if (now == null) return
        val root = runCatching { Json.parse(file.readBytes()) }.getOrNull()?.objectValue ?: return
        read(root["items"], marks)
        read(root["connections"], connectionMarks)
        read(root["boards"], boardMarks)
    }

    private fun read(section: JsonValue?, into: MutableMap<String, AgentMark>) {
        for ((id, v) in section?.objectValue.orEmpty()) {
            val o = v.objectValue ?: continue
            val actor = o["actor"]?.stringValue ?: continue
            into[id] = AgentMark(
                actor = actor,
                version = o["version"]?.doubleValue?.toInt() ?: continue,
                batchId = o["batchId"]?.stringValue ?: "",
                importedAt = o["importedAt"]?.doubleValue ?: 0.0,
            )
        }
    }

    @Synchronized
    private fun save() {
        fun section(marks: Map<String, AgentMark>): JsonValue {
            val out = LinkedHashMap<String, JsonValue>()
            for ((id, m) in marks) {
                out[id] = jsonObject("actor" to m.actor, "version" to m.version, "batchId" to m.batchId, "importedAt" to m.importedAt)
            }
            return JsonValue.Obj(out)
        }
        file.parentFile?.mkdirs()
        val tmp = File(file.parentFile, file.name + ".tmp")
        tmp.writeText(Json.encode(jsonObject(
            "version" to 2, "items" to section(marks), "connections" to section(connectionMarks), "boards" to section(boardMarks),
        )))
        if (!tmp.renameTo(file)) {
            file.delete()
            tmp.renameTo(file)
        }
        diskStamp = stamp()
    }

    /**
     * Records the agent-authored boards, cards and connections of an imported archive. `idMap` maps archive ids to
     * library ids (`ArchiveImportResult.idMap`); `version` gives an imported entity's current version by library id
     * (null when it is not there). Returns the number of agent cards recorded.
     *
     * `version` may read the store: it is called without holding this object's lock (the view model reads marks
     * inside store reads, so holding both the other way round would deadlock).
     *
     * The app records the marks inside the import's own write transaction (`uncommitted` = true, `version` reading
     * through the writer), so they are on disk before the imported rows become visible: an export or a refresh
     * that sees the rows also sees who wrote them, and a process killed between the two cannot lose them (a
     * rolled-back import leaves marks of ids that do not exist, which [prune] drops). Call [importCommitted] once
     * the write returns, or [importFailed] if it threw.
     */
    fun recordImport(
        archive: LienzoArchive, idMap: Map<String, String>, batchId: String, at: Double,
        uncommitted: Boolean = false,
        version: (EntityType, String) -> Int?,
    ): Int {
        class Entry(val entity: EntityType, val id: String, val mark: AgentMark)
        fun entry(entity: EntityType, archiveId: String, actor: String): Entry? {
            if (!Actor.isAgent(actor)) return null
            val id = idMap[archiveId] ?: return null
            val v = version(entity, id) ?: return null
            return Entry(entity, id, AgentMark(actor, v, batchId, at))
        }
        val entries = archive.items.mapNotNull { entry(EntityType.ITEM, it.id, it.updatedBy) } +
            archive.connections.mapNotNull { entry(EntityType.CONNECTION, it.id, it.updatedBy) } +
            archive.boards.mapNotNull { entry(EntityType.BOARD, it.id, it.updatedBy) }
        if (entries.isEmpty()) return 0
        synchronized(this) {
            sync()
            if (uncommitted) uncommittedBatches += batchId
            for (e in entries) map(e.entity)[e.id] = e.mark
            save()
        }
        return entries.count { it.entity == EntityType.ITEM }
    }

    /** The import write that recorded `batchId`'s marks committed: [prune] may judge them from now on. */
    @Synchronized
    fun importCommitted(batchId: String) {
        uncommittedBatches -= batchId
    }

    /** The import write that recorded `batchId`'s marks rolled back: its marks name nothing and are dropped. */
    @Synchronized
    fun importFailed(batchId: String) {
        uncommittedBatches -= batchId
        sync()
        var removed = false
        for (e in EntityType.entries) removed = map(e).values.removeAll { it.batchId == batchId } || removed
        // Best effort: marks left on disk name ids that were never committed, and the next prune drops them.
        if (removed) runCatching { save() }
    }

    private fun map(entity: EntityType): MutableMap<String, AgentMark> = when (entity) {
        EntityType.ITEM -> marks
        EntityType.CONNECTION -> connectionMarks
        EntityType.BOARD -> boardMarks
        // Folders are never imported from archives: they carry no agent marks.
        EntityType.FOLDER -> HashMap()
    }

    /** Marks still valid for these cards (card not edited, moved or deleted since the import). */
    @Synchronized
    fun active(items: List<Item>): Map<String, AgentMark> {
        sync()
        val out = HashMap<String, AgentMark>()
        for (i in items) {
            val m = marks[i.id] ?: continue
            if (!i.deleted && i.version == m.version) out[i.id] = m
        }
        return out
    }

    /** Agent cards recorded for an import batch (whether or not they are still untouched). */
    @Synchronized
    fun forBatch(batchId: String): Map<String, AgentMark> {
        sync()
        return marks.filterValues { it.batchId == batchId }
    }

    /**
     * Drops marks of entities that are gone or were edited (keeps the file small). `version` gives the current
     * version of a live entity, null when it is deleted or missing; it is called without holding this object's
     * lock (see [recordImport]). Marks of an import whose write has not committed yet are left alone.
     */
    fun prune(version: (EntityType, String) -> Int?) {
        val recorded = synchronized(this) {
            sync()
            EntityType.entries.flatMap { e -> map(e).filterValues { it.batchId !in uncommittedBatches }.map { (id, m) -> Triple(e, id, m) } }
        }
        val stale = recorded.filter { (e, id, m) -> version(e, id) != m.version }
        if (stale.isEmpty()) return
        synchronized(this) {
            sync()
            // Only marks not replaced meanwhile (a new import of the same id records a new mark).
            for ((e, id, m) in stale) if (map(e)[id] == m) map(e).remove(id)
            save()
        }
    }

    /** The archive with `updatedBy` restored to the agent for boards, cards and connections that are still untouched. */
    @Synchronized
    fun restoreAuthorship(archive: LienzoArchive): LienzoArchive {
        sync()
        if (marks.isEmpty() && connectionMarks.isEmpty() && boardMarks.isEmpty()) return archive
        fun actor(map: Map<String, AgentMark>, id: String, version: Int): String? = map[id]?.takeIf { it.version == version }?.actor
        return archive.copy(
            items = archive.items.map { i -> actor(marks, i.id, i.version)?.let { i.copy(updatedBy = it) } ?: i },
            connections = archive.connections.map { c -> actor(connectionMarks, c.id, c.version)?.let { c.copy(updatedBy = it) } ?: c },
            boards = archive.boards.map { b -> actor(boardMarks, b.id, b.version)?.let { b.copy(updatedBy = it) } ?: b },
        )
    }

    companion object {
        const val FILE_NAME = "android-provenance.json"

        private val instances = HashMap<String, Provenance>()

        /** The process's one instance for `file` (every view model of the same library shares it). */
        fun shared(file: File): Provenance {
            val key = runCatching { file.canonicalPath }.getOrElse { file.absoluteFile.normalize().path }
            return synchronized(instances) { instances.getOrPut(key) { Provenance(file) } }
        }

        /** Current version of a live entity of `store`, null when it is deleted or missing (for [recordImport] / [prune]). */
        fun liveVersion(store: dev.lienzo.core.LienzoStore, entity: EntityType, id: String): Int? = when (entity) {
            EntityType.ITEM -> store.item(id)?.version
            EntityType.CONNECTION -> store.connection(id)?.version
            EntityType.BOARD -> store.board(id)?.version
            EntityType.FOLDER -> null
        }
    }
}
