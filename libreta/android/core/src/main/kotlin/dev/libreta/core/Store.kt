package dev.libreta.core

import java.io.File
import java.io.IOException

/** Location of a library on disk: `<root>/libreta.sqlite` and `<root>/assets/<aa>/<sha256>`. */
class LibraryLocation(root: File) {
    val root: File = root.absoluteFile.normalize()

    val databaseFile: File get() = File(root, "libreta.sqlite")
    val assetsDir: File get() = File(root, "assets")

    /** `assets/<aa>/<sha256>`. */
    fun assetFile(id: String): File = File(File(assetsDir, id.take(2)), id)

    /** Scratch space for imports (same volume as the assets); crash leftovers are removed by `collectGarbage`. */
    val tempDir: File get() = File(root, "tmp")

    /** A new empty directory under [tempDir]. */
    fun makeTemporaryDir(prefix: String): File {
        val dir = File(tempDir, "$prefix-${IdGenerator.make()}")
        if (!dir.mkdirs()) throw LibretaException(LibretaErrorCode.IO, "No se puede crear un directorio temporal en la biblioteca")
        return dir
    }

    val path: String get() = root.path

    fun ensureExists() {
        if (!(root.isDirectory || root.mkdirs()) || !(assetsDir.isDirectory || assetsDir.mkdirs())) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede crear la biblioteca en ${root.path}")
        }
    }

    override fun equals(other: Any?) = other is LibraryLocation && other.root == root
    override fun hashCode() = root.hashCode()

    companion object {
        /**
         * `$LIBRETA_HOME` when set (tests), else `default` (the app passes `filesDir/libreta`). There is no implicit
         * fallback: a JVM process without either refuses to guess.
         */
        fun resolve(default: File? = null, environment: Map<String, String> = System.getenv()): LibraryLocation {
            environment["LIBRETA_HOME"]?.takeIf { it.isNotEmpty() }?.let {
                val expanded = if (it.startsWith("~/")) System.getProperty("user.home") + it.substring(1) else it
                return LibraryLocation(File(expanded))
            }
            return LibraryLocation(default ?: throw LibretaException(LibretaErrorCode.IO, "No se indicó la carpeta de la biblioteca"))
        }
    }
}

/** One row change recorded while a write runs (pages and elements): the unit of the operation log. */
data class RowChange(val table: Table, val id: String, val before: JsonValue?, val after: JsonValue?) {
    enum class Table(override val raw: String) : RawEnum { PAGES("pages"), ELEMENTS("elements") }

    val inverse: RowChange get() = RowChange(table, id, after, before)

    val json: JsonValue
        get() = jsonObj(
            "table" to table.raw.json, "id" to id.json, "before" to (before ?: JsonValue.Null),
            "after" to (after ?: JsonValue.Null),
        )

    companion object {
        fun fromJson(json: JsonValue): RowChange {
            val r = JsonReader(json, "cambio")
            val t = rawEnum<Table>(r.string("table")) ?: throw r.fail("table", "no válida")
            return RowChange(
                t, r.string("id"), if (r.has("before")) r.value("before") else null,
                if (r.has("after")) r.value("after") else null,
            )
        }
    }
}

/**
 * Entry point of the core: one open library (SQLite connection + assets directory). LibretaCore `LibretaStore`.
 *
 * Threading: one connection guarded by a reentrant lock; every public mutating method is one transaction;
 * [write] groups several into one.
 */
class LibretaStore(val location: LibraryLocation, val clock: LibretaClock = LibretaClock.system) : AutoCloseable {
    @LibretaInternalApi
    val db: SqliteDatabase

    private var writeDepth = 0
    private val pendingTouches = sortedSetOf<String>()
    private var captured: MutableList<RowChange>? = null

    init {
        location.ensureExists()
        db = SqliteDatabase(location.databaseFile.path)
        try {
            Schema.migrate(db)
        } catch (t: Throwable) {
            db.close()
            throw t
        }
    }

    constructor(home: File, clock: LibretaClock = LibretaClock.system) : this(LibraryLocation(home), clock)

    override fun close() = db.close()

    @LibretaInternalApi
    fun now(): Long = clock.now()

    // MARK: Transactions

    /** One write transaction (nested calls join it); touched notebooks get `updated_at` bumped once at commit. */
    fun <T> write(body: () -> T): T = db.lock.withLockCompat {
        val outer = writeDepth == 0
        writeDepth++
        try {
            db.writeTransaction {
                val v = body()
                if (outer) {
                    flushTouches()
                    flushSyncGeneration()
                }
                v
            }
        } catch (t: Throwable) {
            throw if (t is Error) t else LibretaException.wrap(t)
        } finally {
            writeDepth--
            if (outer) pendingTouches.clear()
        }
    }

    fun <T> read(body: () -> T): T = try {
        db.readTransaction(body)
    } catch (t: Throwable) {
        throw if (t is Error) t else LibretaException.wrap(t)
    }

    /** Runs `body` in a write transaction and returns the row changes it made. */
    internal fun <T> capturing(body: () -> T): Pair<T, List<RowChange>> = write {
        val saved = captured
        captured = ArrayList()
        try {
            val v = body()
            val mine = captured ?: ArrayList()
            captured = saved?.let { (it + mine).toMutableList() }
            v to mine
        } catch (t: Throwable) {
            captured = saved
            throw t
        }
    }

    private fun record(change: RowChange) {
        captured?.add(change)
    }

    internal fun touch(notebookId: String) {
        pendingTouches.add(notebookId)
    }

    internal fun untouch(notebookId: String) {
        pendingTouches.remove(notebookId)
    }

    private fun flushSyncGeneration() = flushSyncGenerationImpl(db)

    private fun flushTouches() {
        if (pendingTouches.isEmpty()) return
        val t = now()
        for (id in pendingTouches.toList()) db.run("UPDATE notebooks SET updated_at = ? WHERE id = ?", t, id)
        pendingTouches.clear()
    }

    // MARK: Maintenance

    fun integrityCheck(): String = db.integrityCheck()

    fun foreignKeyCheck(): List<String> = db.query("PRAGMA foreign_key_check").map { r ->
        "${r.string("table") ?: "?"}:${r.string("rowid") ?: "?"}:${r.string("parent") ?: "?"}"
    }

    fun dataVersion(): Int = db.dataVersion()

    val schemaVersion: Int get() = db.userVersion

    // MARK: Row writers

    internal fun insertPageRow(p: Page) {
        db.run(
            """
            INSERT INTO pages (id, notebook_id, sort_key, paper_json, background_json, bookmarked, created_at, updated_at, deleted_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """.trimIndent(),
            p.id, p.notebookId, p.sortKey, CanonicalJson.string(p.paper.json),
            if (p.background == PageBackground.None) null else CanonicalJson.string(p.background.json),
            p.bookmarked, p.createdAt, p.updatedAt, p.deletedAt,
        )
        record(RowChange(RowChange.Table.PAGES, p.id, null, p.json))
        touch(p.notebookId)
    }

    internal fun updatePageRow(p: Page, before: Page) {
        if (p == before) return
        db.run(
            """
            UPDATE pages SET notebook_id = ?, sort_key = ?, paper_json = ?, background_json = ?, bookmarked = ?,
                created_at = ?, updated_at = ?, deleted_at = ? WHERE id = ?
            """.trimIndent(),
            p.notebookId, p.sortKey, CanonicalJson.string(p.paper.json),
            if (p.background == PageBackground.None) null else CanonicalJson.string(p.background.json),
            p.bookmarked, p.createdAt, p.updatedAt, p.deletedAt, p.id,
        )
        record(RowChange(RowChange.Table.PAGES, p.id, before.json, p.json))
        touch(p.notebookId)
    }

    internal fun deletePageRow(p: Page) {
        for (e in elements(p.id).reversed()) deleteElementRow(e)
        db.run("DELETE FROM pages WHERE id = ?", p.id)
        record(RowChange(RowChange.Table.PAGES, p.id, p.json, null))
        touch(p.notebookId)
    }

    internal fun insertElementRow(e: Element) {
        val b = e.bounds
        db.run(
            """
            INSERT INTO elements (id, page_id, kind, z_key, data_json, stroke_blob, min_x, min_y, max_x, max_y, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """.trimIndent(),
            e.id, e.pageId, e.kind.raw, e.zKey, CanonicalJson.string(e.content.dataJson), e.content.strokeBlob,
            b.minX, b.minY, b.maxX, b.maxY, e.createdAt, e.updatedAt,
        )
        record(RowChange(RowChange.Table.ELEMENTS, e.id, null, e.json))
        reindex(e)
        notebookIdOfPage(e.pageId)?.let { touch(it) }
    }

    internal fun updateElementRow(e: Element, before: Element) {
        if (e == before) return
        val b = e.bounds
        db.run(
            """
            UPDATE elements SET page_id = ?, kind = ?, z_key = ?, data_json = ?, stroke_blob = ?, min_x = ?, min_y = ?,
                max_x = ?, max_y = ?, created_at = ?, updated_at = ? WHERE id = ?
            """.trimIndent(),
            e.pageId, e.kind.raw, e.zKey, CanonicalJson.string(e.content.dataJson), e.content.strokeBlob,
            b.minX, b.minY, b.maxX, b.maxY, e.createdAt, e.updatedAt, e.id,
        )
        record(RowChange(RowChange.Table.ELEMENTS, e.id, before.json, e.json))
        reindex(e)
        notebookIdOfPage(e.pageId)?.let { touch(it) }
        if (before.pageId != e.pageId) notebookIdOfPage(before.pageId)?.let { touch(it) }
    }

    internal fun deleteElementRow(e: Element) {
        db.run("DELETE FROM elements WHERE id = ?", e.id)
        record(RowChange(RowChange.Table.ELEMENTS, e.id, e.json, null))
        notebookIdOfPage(e.pageId)?.let { touch(it) }
    }

    /**
     * Whether applying `changes` (undo/redo) would leave a notebook they touch without live pages (LibretaCore
     * `leavesANotebookWithoutPages`). Simulated on the page ids, before anything is written.
     */
    internal fun leavesANotebookWithoutPages(changes: List<RowChange>): Boolean {
        val live = HashMap<String, HashSet<String>>()
        fun load(notebookId: String?) {
            if (notebookId == null || live.containsKey(notebookId)) return
            live[notebookId] = db.query("SELECT id FROM pages WHERE notebook_id = ? AND deleted_at IS NULL", notebookId)
                .mapNotNull { it.string("id") }.toHashSet()
        }
        for (c in changes) {
            if (c.table != RowChange.Table.PAGES) continue
            load(c.before?.get("notebookId")?.stringValue)
            load(c.after?.get("notebookId")?.stringValue)
            load(notebookIdOfPage(c.id))
            for (set in live.values) set.remove(c.id)
            val after = c.after
            val nb = after?.get("notebookId")?.stringValue
            if (after != null && nb != null && (after["deletedAt"]?.isNull ?: true)) live.getValue(nb).add(c.id)
        }
        return live.values.any { it.isEmpty() }
    }

    /**
     * Whether applying `changes` (an undo's inverse or a redo) would give a row a sort key another row of the same
     * notebook (live pages) or page (elements) holds by then; such an undo or redo is a conflict. Port of the Swift
     * core's `reusesATakenKey` (review round 5).
     */
    internal fun reusesATakenKey(changes: List<RowChange>): Boolean {
        val final = LinkedHashMap<Pair<RowChange.Table, String>, JsonValue?>()
        for (c in changes) final[c.table to c.id] = c.after
        val touchedPages = changes.filter { it.table == RowChange.Table.PAGES }.map { it.id }.toHashSet()
        val touchedElements = changes.filter { it.table == RowChange.Table.ELEMENTS }.map { it.id }.toHashSet()
        val claimed = HashSet<String>()
        for ((key, image) in final) {
            if (image == null) continue
            when (key.first) {
                RowChange.Table.PAGES -> {
                    if (!(image["deletedAt"]?.isNull ?: true)) continue
                    val nb = image["notebookId"]?.stringValue ?: continue
                    val sortKey = image["sortKey"]?.stringValue ?: continue
                    if (!claimed.add("p:$nb:$sortKey")) return true
                    val holders = db.query(
                        "SELECT id FROM pages WHERE notebook_id = ? AND sort_key = ? AND deleted_at IS NULL", nb, sortKey,
                    ).mapNotNull { it.string("id") }
                    if (holders.any { it !in touchedPages }) return true
                }
                RowChange.Table.ELEMENTS -> {
                    val page = image["pageId"]?.stringValue ?: continue
                    val zKey = image["zKey"]?.stringValue ?: continue
                    if (!claimed.add("e:$page:$zKey")) return true
                    val holders = db.query("SELECT id FROM elements WHERE page_id = ? AND z_key = ?", page, zKey)
                        .mapNotNull { it.string("id") }
                    if (holders.any { it !in touchedElements }) return true
                }
            }
        }
        return false
    }

    /** Applies recorded changes (undo/redo): rows are set to `after`. */
    internal fun apply(changes: List<RowChange>) {
        for (c in changes) {
            when (c.table) {
                RowChange.Table.PAGES -> {
                    val current = page(c.id)
                    if (c.after != null) {
                        val p = Page.fromJson(c.after)
                        if (notebook(p.notebookId) == null) {
                            throw LibretaException(LibretaErrorCode.CONFLICT, "La libreta de la página ya no existe")
                        }
                        if (current != null) updatePageRow(p, current) else insertPageRow(p)
                    } else if (current != null) {
                        deletePageRow(current)
                    }
                }
                RowChange.Table.ELEMENTS -> {
                    val current = element(c.id)
                    if (c.after != null) {
                        val e = Element.fromJson(c.after)
                        if (page(e.pageId) == null) {
                            throw LibretaException(LibretaErrorCode.CONFLICT, "La página del elemento ya no existe")
                        }
                        if (current != null) updateElementRow(e, current) else insertElementRow(e)
                    } else if (current != null) {
                        deleteElementRow(current)
                    }
                }
            }
        }
    }

    internal fun notebookIdOfPage(pageId: String): String? =
        db.queryOne("SELECT notebook_id FROM pages WHERE id = ?", pageId)?.string("notebook_id")

    companion object {
        internal const val FOLDER_COLUMNS = "id, parent_id, title, sort_key, created_at, updated_at, deleted_at"
        internal const val NOTEBOOK_COLUMNS =
            "id, folder_id, title, cover_json, default_paper_json, favorite, sort_key, created_at, updated_at, opened_at, deleted_at, last_page_id"
        internal const val PAGE_COLUMNS =
            "id, notebook_id, sort_key, paper_json, background_json, bookmarked, created_at, updated_at, deleted_at"
        internal const val ELEMENT_COLUMNS =
            "id, page_id, kind, z_key, data_json, stroke_blob, min_x, min_y, max_x, max_y, created_at, updated_at"
        internal const val ASSET_COLUMNS = "id, mime, byte_size, width, height, page_count, created_at"

        const val TRASH_RETENTION_DAYS = 30L
        const val OPERATION_RETENTION_DAYS = 30L
    }
}

internal inline fun <T> java.util.concurrent.locks.ReentrantLock.withLockCompat(body: () -> T): T {
    lock()
    try {
        return body()
    } finally {
        unlock()
    }
}

// MARK: - Row decoding

internal fun folderOf(row: SqlRow) = Folder(
    row.string("id") ?: "", row.string("parent_id"), row.string("title") ?: "", row.string("sort_key") ?: "a0",
    row.long("created_at") ?: 0, row.long("updated_at") ?: 0, row.long("deleted_at"),
)

internal fun notebookOf(row: SqlRow): Notebook {
    val cover = CoverSpec.fromJson(JsonValue.parse(row.string("cover_json") ?: "null"))
    val paper = PaperSpec.fromJson(JsonValue.parse(row.string("default_paper_json") ?: "null"))
    return Notebook(
        row.string("id") ?: "", row.string("folder_id"), row.string("title") ?: "", cover, paper, row.bool("favorite"),
        row.string("sort_key") ?: "a0", row.long("created_at") ?: 0, row.long("updated_at") ?: 0, row.long("opened_at"),
        row.long("deleted_at"), row.string("last_page_id"),
    )
}

internal fun pageOf(row: SqlRow): Page {
    val paper = PaperSpec.fromJson(JsonValue.parse(row.string("paper_json") ?: "null"))
    val bg = PageBackground.fromJson(row.string("background_json")?.let { JsonValue.parse(it) })
    return Page(
        row.string("id") ?: "", row.string("notebook_id") ?: "", row.string("sort_key") ?: "a0", paper, bg,
        row.bool("bookmarked"), row.long("created_at") ?: 0, row.long("updated_at") ?: 0, row.long("deleted_at"),
    )
}

internal fun elementOf(row: SqlRow): Element {
    val kind = ElementKind.of(row.string("kind") ?: "")
        ?: throw LibretaException(LibretaErrorCode.DATABASE, "Elemento con tipo desconocido")
    val content = ElementContent.of(kind, JsonValue.parse(row.string("data_json") ?: "null"), row.blob("stroke_blob"))
    val bounds = Rect.fromExtents(row.double("min_x") ?: 0.0, row.double("min_y") ?: 0.0, row.double("max_x") ?: 0.0, row.double("max_y") ?: 0.0)
    return Element(
        row.string("id") ?: "", row.string("page_id") ?: "", row.string("z_key") ?: "a0", content, bounds,
        row.long("created_at") ?: 0, row.long("updated_at") ?: 0,
    )
}

internal fun assetOf(row: SqlRow) = Asset(
    row.string("id") ?: "", row.string("mime") ?: "application/octet-stream", row.long("byte_size") ?: 0,
    row.int("width"), row.int("height"), row.int("page_count"), row.long("created_at") ?: 0,
)

internal fun ioError(message: String, e: IOException? = null) = LibretaException(LibretaErrorCode.IO, message, cause = e)
