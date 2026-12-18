package dev.libreta.sync

import dev.libreta.core.CanonicalJson
import dev.libreta.core.ElementKind
import dev.libreta.core.JsonValue
import dev.libreta.core.SyncDocumentKind
import dev.libreta.core.SyncStructure
import dev.libreta.core.allFolders
import dev.libreta.core.asset
import dev.libreta.core.assetData
import dev.libreta.core.createNotebook
import dev.libreta.core.elements
import dev.libreta.core.enableSyncTracking
import dev.libreta.core.fromSyncTypeID
import dev.libreta.core.notebook
import dev.libreta.core.pages
import dev.libreta.core.syncNotebookBytes
import dev.libreta.core.syncLiveDocuments
import dev.libreta.core.trashNotebook
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncProtocolId
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.digest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.Base64

/** M11 export on the Kotlin side; Swift twin `LibretaSyncExportTests`. */
class LibretaSyncExportTest {
    private lateinit var home: File
    private lateinit var fx: LibretaSyncFixture

    @Before
    fun setUp() {
        home = Files.createTempDirectory("libreta-sync-export").toFile()
        fx = LibretaSyncFixture(home)
    }

    @After
    fun tearDown() {
        fx.close()
        home.deleteRecursively()
    }

    private fun exporter() = LibretaSyncExporter(fx.store, LibretaMemoryIdMap(), LibretaSyncIdAllocator.sequence())

    /** Swift twin `testNotebookSizeMatchesTheDecodedSumWithoutDecodingStrokes` (review fix 3). */
    @Test
    fun notebookSizeMatchesTheDecodedSumWithoutDecodingStrokes() {
        val s = fx.store
        val notebooks = s.syncLiveDocuments().second
        fun decoded(id: String): Long {
            val rows = s.db.queryOne(
                """
                SELECT IFNULL(SUM(length(e.data_json) + IFNULL(length(e.stroke_blob), 0)), 0) AS n
                FROM elements e JOIN pages p ON p.id = e.page_id WHERE p.notebook_id = ? AND p.deleted_at IS NULL
                """.trimIndent(),
                id,
            )?.long("n") ?: 0L
            val assets = sortedSetOf<String>()
            s.notebook(id)?.cover?.imageAssetId?.let { assets.add(it) }
            for (p in s.pages(id)) {
                p.background.assetId?.let { assets.add(it) }
                for (e in s.elements(p.id)) e.content.assetId?.let { assets.add(it) }
            }
            return rows + assets.sumOf { s.asset(it)?.byteSize ?: 0L }
        }
        assertFalse(notebooks.isEmpty())
        for (n in notebooks) assertEquals(n.title, decoded(n.id), s.syncNotebookBytes(n.id))
        assertTrue("the fixture's PDF and image count", notebooks.any { s.syncNotebookBytes(it.id) > 1000 })
        val before = notebooks.map { s.syncNotebookBytes(it.id) }
        // Same length, no longer decodable: the size must not depend on decoding stroke rows.
        s.db.run("UPDATE elements SET data_json = '!' || substr(data_json, 2) WHERE kind = 'stroke'")
        assertEquals(before, notebooks.map { s.syncNotebookBytes(it.id) })
    }

    @Test
    fun fixtureExportMatchesSharedExpectation() {
        val exported = fx.exportAll(exporter())
        val expected = JsonValue.parse(File(fx.root, "sync/library.expected.json").readBytes())
        assertEquals(CanonicalJson.string(expected), CanonicalJson.string(LibretaSyncFixture.summary(exported)))
        for ((_, r) in exported) {
            assertEquals(r.manifest, SyncManifestCodec.decode(r.manifestBytes, SyncProtocolId(app = "libreta")))
            for (d in r.manifest.records) {
                assertEquals(d.hash, Sha256Hex.digest(r.records.getValue(d.hash)))
                assertTrue(SyncStructure.fromSyncTypeID(d.type) != null || ElementKind.fromSyncTypeID(d.type) != null)
            }
        }
    }

    @Test
    fun exportIsStableAndCarriesNoNativeState() {
        val ex = exporter()
        val first = fx.exportAll(ex)
        val second = fx.exportAll(ex)
        assertEquals(first.map { it.second.digest }, second.map { it.second.digest })
        val natives = ArrayList<String>()
        fx.store.allFolders().forEach { natives += it.id }
        for (n in fx.store.syncLiveDocuments().second) {
            natives += n.id
            for (p in fx.store.pages(n.id, includeDeleted = true)) {
                natives += p.id
                natives += fx.store.elements(p.id).map { it.id }
            }
        }
        for ((_, r) in first) {
            for (b in listOf(r.manifestBytes) + r.records.values) {
                val s = String(b, Charsets.UTF_8)
                for (id in natives) assertFalse("native id leaked", s.contains(id))
                for (key in listOf("openedAt", "lastPageId", "deletedAt", "favorite", home.path)) assertFalse("$key leaked", s.contains(key))
            }
        }
        val nbLocal = fx.ref("nb")
        val nb = first.first { it.first == "nb" }.second
        val strokes = fx.store.pages(nbLocal).flatMap { fx.store.elements(it.id) }
            .mapNotNull { e -> e.content.strokeBlob?.let { Base64.getEncoder().encodeToString(it) } }
        val exportedStrokes = nb.records.values.mapNotNull { JsonValue.parse(it)["stroke"]?.stringValue }
        assertEquals(strokes.toSet(), exportedStrokes.toSet())
        assertEquals(4, strokes.size)
        assertEquals(setOf(fx.ref("pdf"), fx.ref("img")), nb.manifest.records.flatMap { it.assets }.map { it.hash.value }.toSet())
        for (a in nb.manifest.records.flatMap { it.assets }) assertEquals(a.hash, Sha256Hex.digest(fx.store.assetData(a.hash.value)))
    }

    @Test
    fun deletedDocumentsExportDelete() {
        val ex = exporter()
        val loose = fx.ref("loose")
        val doc = ex.logical(SyncDocumentKind.NOTEBOOK, loose)
        fx.store.trashNotebook(loose)
        val r = ex.export(doc, LibretaSyncFixture.rev("x"), listOf(LibretaSyncFixture.rev("loose")), LibretaSyncFixture.AUTHOR, null)
        assertEquals(SyncHeadKind.DELETE, r.manifest.kind)
        assertEquals(listOf(doc), r.manifest.affected)
        assertNull(r.manifest.root)
        assertEquals(r.manifest, SyncManifestCodec.decode(r.manifestBytes, null))
    }

    @Test
    fun visibilityRedactsOutOfScopeFolders() {
        val ex = exporter()
        val nb = ex.logical(SyncDocumentKind.NOTEBOOK, fx.ref("nb"))
        val r = ex.export(nb, LibretaSyncFixture.rev("nb"), emptyList(), LibretaSyncFixture.AUTHOR, SyncVisibility(setOf(nb)))
        val root = JsonValue.parse(r.records.getValue(r.manifest.records.first { it.id == nb }.hash))
        assertTrue(root["folderId"]?.isNull == true)
    }

    @Test
    fun folderExpansionCoversNewDescendantsAndChangeFeed() {
        val ex = exporter()
        val fac = ex.logical(SyncDocumentKind.FOLDER, fx.ref("fac"))
        val before = ex.documents(listOf(SyncMessage.SubscribeRoot(fac, true)))
        assertEquals(4, before.size)
        assertEquals(listOf(fac), ex.documents(listOf(SyncMessage.SubscribeRoot(fac, false))))
        fx.store.enableSyncTracking()
        val g = ex.changes(0).generation
        val n = fx.store.createNotebook(title = "Nueva", folderId = fx.ref("empty"))
        val newDoc = ex.logical(SyncDocumentKind.NOTEBOOK, n.id)
        assertEquals(before.toSet() + newDoc, ex.documents(listOf(SyncMessage.SubscribeRoot(fac, true))).toSet())
        assertEquals(listOf(newDoc), ex.changes(g).documents)
        val library = ex.roots()[0]
        assertEquals(SyncRootKind.LIBRARY, library.kind)
        assertEquals(6, ex.documents(listOf(SyncMessage.SubscribeRoot(library.id, true))).size)
        assertNotNull(library)
    }

    /**
     * Fix round 3: a round and «Qué sincronizar» both met a new folder; the one whose insert lost failed with
     * MAPPING_CONFLICT («Editar» opened nothing). The loser now takes the winner's mapping.
     */
    @Test
    fun logicalTakesAConcurrentMapping() {
        val inner = LibretaMemoryIdMap()
        val loose = fx.ref("loose")
        val winner = LibretaSyncIdAllocator.derived("winner")
        var race = true
        val racing = object : LibretaSyncIdMap {
            override fun logicalId(kind: String, local: String) = inner.logicalId(kind, local)
            override fun localId(kind: String, logical: dev.mochila.sync.WireUuid) = inner.localId(kind, logical)
            override fun map(kind: String, local: String, logical: dev.mochila.sync.WireUuid) {
                if (race) {
                    race = false
                    inner.map(LibretaSyncKind.NOTEBOOK, loose, winner)
                }
                val existing = inner.logicalId(kind, local)
                if (existing != null && existing != logical) {
                    throw dev.mochila.sync.SyncStoreException(dev.mochila.sync.SyncStoreException.Code.MAPPING_CONFLICT, "mochila_sync_mappings")
                }
                inner.map(kind, local, logical)
            }
        }
        val exporter = LibretaSyncExporter(fx.store, racing, LibretaSyncIdAllocator.sequence())
        assertEquals(winner, exporter.logical(SyncDocumentKind.NOTEBOOK, loose))
        assertEquals(winner, exporter.logical(SyncDocumentKind.NOTEBOOK, loose))
    }
}
