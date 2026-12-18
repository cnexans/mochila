package dev.mochila.sync

import dev.mochila.sync.SyncSqlValue.Blob as B
import dev.mochila.sync.SyncSqlValue.Integer as I
import dev.mochila.sync.SyncSqlValue.Null as N
import dev.mochila.sync.SyncSqlValue.Text as T

/**
 * A small app adapter (app "fake") for engine tests, transcripts and the interop peers. Swift twin: `SyncFakeAdapter`,
 * which documents the model; both export byte-identical manifests.
 */
class SyncFakeAdapter(val sql: SyncSql, val library: WireUuid, override var supportedTypes: List<String> = ALL_TYPES) : SyncAdapter {
    companion object {
        val ALL_TYPES = listOf("fake.image.v1", "fake.note.v1", "fake.root.v1")

        fun payload(vararg members: Pair<String, SyncJson>): ByteArray = CanonicalJson.encode(SyncJson.Obj(members.toList()))
    }

    override val app = "fake"
    override var adapterVersion = 1L

    /** Throws from inside [apply], as a crash before commit would. */
    var failApply = false

    /** Tests: write the whole revision, then decline with this outcome instead of APPLIED (the engine must roll back). */
    var declineAfterWriting: SyncApplyOutcome? = null

    /** Tests: other documents a deletion of the key also affects (a container's subtree). */
    var deleteAffects: Map<WireUuid, List<WireUuid>> = emptyMap()

    /** Tests: leave deleted documents out of [documents], as an adapter that lists only live documents does. */
    var hideDeleted = false

    /** Tests: applying the key also changes these documents as a side effect (Swift twin documents it). */
    var applyTouches: Map<WireUuid, List<WireUuid>> = emptyMap()

    init {
        sql.execute("CREATE TABLE IF NOT EXISTS fake_docs (doc TEXT PRIMARY KEY, library TEXT NOT NULL, title TEXT NOT NULL, deleted INTEGER NOT NULL, dirty INTEGER NOT NULL, exported INTEGER NOT NULL)")
        sql.execute("CREATE TABLE IF NOT EXISTS fake_records (doc TEXT NOT NULL, id TEXT NOT NULL, type TEXT NOT NULL, hash TEXT NOT NULL, payload BLOB NOT NULL, asset TEXT, PRIMARY KEY (doc, id))")
        sql.execute("CREATE TABLE IF NOT EXISTS fake_assets (hash TEXT PRIMARY KEY, bytes BLOB NOT NULL)")
        sql.execute("CREATE TABLE IF NOT EXISTS fake_meta (k TEXT PRIMARY KEY, v INTEGER NOT NULL)")
        sql.execute("CREATE TABLE IF NOT EXISTS fake_applied (doc TEXT NOT NULL, rev TEXT NOT NULL, n INTEGER NOT NULL, PRIMARY KEY (doc, rev))")
        sql.execute("INSERT OR IGNORE INTO fake_meta (k, v) VALUES ('generation', 0)")
    }

    private fun t(u: WireUuid) = T(u.value)

    private fun bump(): Long {
        sql.execute("UPDATE fake_meta SET v = v + 1 WHERE k = 'generation'")
        return generation()
    }

    private fun touch(doc: WireUuid) {
        val g = bump()
        sql.execute("UPDATE fake_docs SET dirty = ? WHERE doc = ?", listOf(I(g), t(doc)))
    }

    private fun putRecord(doc: WireUuid, id: WireUuid, type: String, payload: ByteArray, asset: Sha256Hex?) {
        sql.execute(
            "INSERT OR REPLACE INTO fake_records (doc, id, type, hash, payload, asset) VALUES (?, ?, ?, ?, ?, ?)",
            listOf(t(doc), t(id), T(type), T(Sha256Hex.digest(payload).value), B(payload), asset?.let { T(it.value) } ?: N),
        )
    }

    fun createDoc(doc: WireUuid, title: String) = sql.transaction {
        sql.execute("INSERT INTO fake_docs (doc, library, title, deleted, dirty, exported) VALUES (?, ?, ?, 0, 0, 0)", listOf(t(doc), t(library), T(title)))
        putRecord(doc, doc, "fake.root.v1",
            payload("id" to SyncJson.Str(doc.value), "library" to SyncJson.Str(library.value), "title" to SyncJson.Str(title)), null)
        touch(doc)
    }

    fun setNote(doc: WireUuid, note: WireUuid, text: String) = sql.transaction {
        putRecord(doc, note, "fake.note.v1", payload("id" to SyncJson.Str(note.value), "text" to SyncJson.Str(text)), null)
        touch(doc)
    }

    fun addImage(doc: WireUuid, image: WireUuid, bytes: ByteArray) = sql.transaction {
        val hash = Sha256Hex.digest(bytes)
        sql.execute("INSERT OR IGNORE INTO fake_assets (hash, bytes) VALUES (?, ?)", listOf(T(hash.value), B(bytes)))
        putRecord(doc, image, "fake.image.v1", payload("asset" to SyncJson.Str(hash.value), "id" to SyncJson.Str(image.value)), hash)
        touch(doc)
    }

    /** A confirmed duplicate link: the document takes the remote logical ID (its root record follows). */
    override fun relink(doc: WireUuid, remote: WireUuid) = sql.transaction {
        val title = sql.query("SELECT title FROM fake_docs WHERE doc = ? AND deleted = 0", listOf(t(doc))).firstOrNull()?.text("title")
        if (title == null || sql.query("SELECT doc FROM fake_docs WHERE doc = ?", listOf(t(remote))).isNotEmpty()) {
            throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "relink")
        }
        sql.execute("UPDATE fake_docs SET doc = ? WHERE doc = ?", listOf(t(remote), t(doc)))
        sql.execute("DELETE FROM fake_records WHERE doc = ? AND id = ?", listOf(t(doc), t(doc)))
        sql.execute("UPDATE fake_records SET doc = ? WHERE doc = ?", listOf(t(remote), t(doc)))
        putRecord(remote, remote, "fake.root.v1",
            payload("id" to SyncJson.Str(remote.value), "library" to SyncJson.Str(library.value), "title" to SyncJson.Str(title)), null)
        touch(remote)
    }

    fun deleteDoc(doc: WireUuid) = sql.transaction {
        sql.execute("DELETE FROM fake_records WHERE doc = ?", listOf(t(doc)))
        sql.execute("UPDATE fake_docs SET deleted = 1 WHERE doc = ?", listOf(t(doc)))
        touch(doc)
    }

    fun snapshot(doc: WireUuid): List<String>? {
        val row = sql.query("SELECT deleted FROM fake_docs WHERE doc = ?", listOf(t(doc))).firstOrNull() ?: return null
        if (row.long("deleted") == 1L) return listOf("deleted")
        return sql.query("SELECT id, type, payload FROM fake_records WHERE doc = ? ORDER BY id", listOf(t(doc))).map {
            "${it.text("type")} ${it.text("id")} ${String(it.blob("payload") ?: ByteArray(0))}"
        }
    }

    fun allDocs(): List<WireUuid> = sql.query("SELECT doc FROM fake_docs ORDER BY doc").mapNotNull { it.text("doc")?.let(WireUuid::parse) }

    fun applyCount(doc: WireUuid, rev: WireUuid): Int =
        (sql.query("SELECT n FROM fake_applied WHERE doc = ? AND rev = ?", listOf(t(doc), t(rev))).firstOrNull()?.long("n") ?: 0).toInt()

    fun totalApplies(): Int = (sql.query("SELECT COALESCE(SUM(n), 0) AS n FROM fake_applied").firstOrNull()?.long("n") ?: 0).toInt()

    // Selection

    /** Sizes the selection reports per document (tests of the space check before approval); 0 when absent. */
    val rootBytes = HashMap<WireUuid, Long>()

    override fun roots(): List<SyncRoot> =
        listOf(SyncRoot(library, SyncRootKind.LIBRARY, "Biblioteca", null, 0)) +
            sql.query("SELECT doc, title FROM fake_docs WHERE deleted = 0 ORDER BY doc").mapNotNull { row ->
                row.text("doc")?.let(WireUuid::parse)?.let { SyncRoot(it, SyncRootKind.DOCUMENT, row.text("title") ?: "", library, rootBytes[it] ?: 0) }
            }

    override fun documents(roots: List<SyncMessage.SubscribeRoot>): List<WireUuid> {
        val ids = roots.map { it.id }.toSet()
        val recursive = roots.filter { it.recursive }.map { it.id }.toSet()
        val filter = if (hideDeleted) " WHERE deleted = 0" else ""
        return sql.query("SELECT doc, library FROM fake_docs$filter ORDER BY doc").mapNotNull { row ->
            val doc = row.text("doc")?.let(WireUuid::parse) ?: return@mapNotNull null
            val lib = row.text("library")?.let(WireUuid::parse) ?: return@mapNotNull null
            if (doc in ids || lib in recursive) doc else null
        }
    }

    override fun title(doc: WireUuid): String? = sql.query("SELECT title FROM fake_docs WHERE doc = ?", listOf(t(doc))).firstOrNull()?.text("title")

    // Change feed

    override fun generation(): Long = sql.query("SELECT v FROM fake_meta WHERE k = 'generation'").firstOrNull()?.long("v") ?: 0

    override fun changes(since: Long): SyncChangeFeed {
        val g = generation()
        val docs = sql.query("SELECT doc FROM fake_docs WHERE dirty > ? ORDER BY doc", listOf(I(since))).mapNotNull { it.text("doc")?.let(WireUuid::parse) }
        return SyncChangeFeed(g, docs)
    }

    // Export

    override fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility): SyncExportedRevision {
        val row = sql.query("SELECT deleted FROM fake_docs WHERE doc = ?", listOf(t(doc))).firstOrNull()
            ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "doc")
        sql.execute("UPDATE fake_docs SET exported = dirty WHERE doc = ?", listOf(t(doc)))
        val payloads = HashMap<Sha256Hex, ByteArray>()
        val manifest = if (row.long("deleted") == 1L) {
            SyncManifest(adapter = adapterVersion, app = app, doc = doc, rev = rev, author = author, parents = parents,
                kind = SyncHeadKind.DELETE, root = null, records = emptyList(),
                affected = (listOf(doc) + deleteAffects[doc].orEmpty()).toSet().sorted(), group = null)
        } else {
            val records = sql.query("SELECT id, type, hash, payload, asset FROM fake_records WHERE doc = ? ORDER BY id", listOf(t(doc))).mapNotNull { r ->
                val id = r.text("id")?.let(WireUuid::parse) ?: return@mapNotNull null
                val hash = r.text("hash")?.let(Sha256Hex::parse) ?: return@mapNotNull null
                val payload = r.blob("payload") ?: return@mapNotNull null
                val assets = r.text("asset")?.let(Sha256Hex::parse)?.let { a ->
                    sql.query("SELECT length(bytes) AS n FROM fake_assets WHERE hash = ?", listOf(T(a.value))).firstOrNull()?.long("n")
                        ?.let { listOf(SyncAssetRef(a, it, "image/png")) }
                } ?: emptyList()
                payloads[hash] = payload
                SyncRecordDescriptor(id, r.text("type") ?: "", hash, payload.size.toLong(), emptyList(), assets)
            }.sortedBy { it.id }
            SyncManifest(adapter = adapterVersion, app = app, doc = doc, rev = rev, author = author, parents = parents,
                kind = SyncHeadKind.UPDATE, root = doc, records = records, affected = emptyList(), group = null)
        }
        return SyncExportedRevision(manifest, SyncManifestCodec.encode(manifest), payloads)
    }

    private fun held(hash: Sha256Hex): ByteArray? =
        sql.query("SELECT payload FROM fake_records WHERE hash = ? LIMIT 1", listOf(T(hash.value))).firstOrNull()?.blob("payload")
            ?: sql.query("SELECT bytes FROM fake_assets WHERE hash = ?", listOf(T(hash.value))).firstOrNull()?.blob("bytes")

    override fun readObject(hash: Sha256Hex, offset: Long, length: Int): ByteArray {
        val data = held(hash) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "object")
        if (offset > data.size) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "object")
        return data.copyOfRange(offset.toInt(), minOf(data.size.toLong(), offset + length).toInt())
    }

    override fun holds(hash: Sha256Hex) = held(hash) != null

    // Apply

    override fun estimateApply(manifest: SyncManifest) = SyncApplyCost.ZERO

    private fun objectOf(hash: Sha256Hex, staging: SyncStaging): ByteArray =
        if (staging.contains(hash)) staging.data(hash) else held(hash) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "object")

    override fun validate(revision: SyncStagedRevision) {
        val m = revision.manifest
        if (m.kind != SyncHeadKind.UPDATE && m.kind != SyncHeadKind.DELETE) throw SyncAdapterException(SyncErrorCode.UNSUPPORTED_TYPE, "manifest.kind")
        m.records.forEachIndexed { i, record ->
            if (record.type !in supportedTypes) throw SyncAdapterException(SyncErrorCode.UNSUPPORTED_TYPE, "records[$i].type")
            val json = StrictJson.parse(objectOf(record.hash, revision.staging)) as? SyncJson.Obj
                ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "records[$i]")
            if (json.members.firstOrNull { it.first == "id" }?.second != SyncJson.Str(record.id.value)) {
                throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "records[$i]")
            }
            if (record.type == "fake.root.v1" && record.id != m.doc) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "records[$i].id")
            record.assets.forEach { objectOf(it.hash, revision.staging) }
        }
    }

    override fun apply(revision: SyncStagedRevision, expectedHead: WireUuid?): SyncApplyOutcome {
        val m = revision.manifest
        val d = t(m.doc)
        val row = sql.query("SELECT dirty, exported FROM fake_docs WHERE doc = ?", listOf(d)).firstOrNull()
        if (row != null && (row.long("dirty") ?: 0) > (row.long("exported") ?: 0)) return SyncApplyOutcome.STALE_BASE
        val payloads = m.records.map { it to objectOf(it.hash, revision.staging) }
        val assets = m.records.flatMap { r -> r.assets.map { it.hash to objectOf(it.hash, revision.staging) } }
        if (failApply) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "simulated crash")
        sql.execute("DELETE FROM fake_records WHERE doc = ?", listOf(d))
        var title = ""
        var lib = library.value
        for ((record, data) in payloads) {
            putRecord(m.doc, record.id, record.type, data, record.assets.firstOrNull()?.hash)
            if (record.type == "fake.root.v1") {
                val obj = StrictJson.parse(data) as? SyncJson.Obj
                (obj?.members?.firstOrNull { it.first == "title" }?.second as? SyncJson.Str)?.let { title = it.value }
                (obj?.members?.firstOrNull { it.first == "library" }?.second as? SyncJson.Str)?.let { lib = it.value }
            }
        }
        for ((hash, bytes) in assets) sql.execute("INSERT OR IGNORE INTO fake_assets (hash, bytes) VALUES (?, ?)", listOf(T(hash.value), B(bytes)))
        val g = bump()
        val deleted = if (m.kind == SyncHeadKind.DELETE) 1L else 0L
        when {
            sql.query("SELECT 1 AS x FROM fake_docs WHERE doc = ?", listOf(d)).isEmpty() ->
                sql.execute("INSERT INTO fake_docs (doc, library, title, deleted, dirty, exported) VALUES (?, ?, ?, ?, ?, ?)",
                    listOf(d, T(lib), T(title), I(deleted), I(g), I(g)))
            deleted == 1L -> sql.execute("UPDATE fake_docs SET deleted = 1, dirty = ?, exported = ? WHERE doc = ?", listOf(I(g), I(g), d))
            else -> sql.execute("UPDATE fake_docs SET title = ?, library = ?, deleted = 0, dirty = ?, exported = ? WHERE doc = ?",
                listOf(T(title), T(lib), I(g), I(g), d))
        }
        sql.execute("INSERT INTO fake_applied (doc, rev, n) VALUES (?, ?, 1) ON CONFLICT (doc, rev) DO UPDATE SET n = n + 1", listOf(d, t(m.rev)))
        for (other in applyTouches[m.doc].orEmpty()) {
            val o = bump()
            sql.execute("UPDATE fake_docs SET dirty = ?, exported = ? WHERE doc = ?", listOf(I(o), I(o), t(other)))
        }
        return declineAfterWriting ?: SyncApplyOutcome.APPLIED
    }

    // Review and trash (M25 and later)

    /** The fake keeps no review payloads: the ledger's manifest and revision are its whole review input. */
    override fun storeReviewInput(revision: SyncStagedRevision, review: SyncReviewRecord) {}
    override fun reviewPreview(review: SyncReviewRecord) = SyncReviewPreview(title(review.doc) ?: "", "", "")
    /** Keeps the local document as it is (the fake stores no review inputs). */
    override fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?) = Unit

    /** Brings a deleted document back with its root record (title and library stay in `fake_docs`; notes do not). */
    override fun restore(doc: WireUuid) = sql.transaction {
        val row = sql.query("SELECT title, library FROM fake_docs WHERE doc = ?", listOf(t(doc))).firstOrNull()
            ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "restore.doc")
        sql.execute("UPDATE fake_docs SET deleted = 0 WHERE doc = ?", listOf(t(doc)))
        putRecord(doc, doc, "fake.root.v1",
            payload("id" to SyncJson.Str(doc.value), "library" to SyncJson.Str(row.text("library") ?: ""), "title" to SyncJson.Str(row.text("title") ?: "")), null)
        touch(doc)
    }
    override fun purge(doc: WireUuid) {}
}
