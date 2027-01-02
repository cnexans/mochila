package dev.libreta.sync

import dev.libreta.core.CanonicalJson
import dev.libreta.core.ElementContent
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaClock
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaStore
import dev.libreta.core.OperationLog
import dev.libreta.core.Rect
import dev.libreta.core.SyncDocumentKind
import dev.libreta.core.TextData
import dev.libreta.core.asset
import dev.libreta.core.assetData
import dev.libreta.core.collectGarbage
import dev.libreta.core.createFolder
import dev.libreta.core.createNotebook
import dev.libreta.core.addElement
import dev.libreta.core.deletePages
import dev.libreta.core.elements
import dev.libreta.core.moveNotebook
import dev.libreta.core.page
import dev.libreta.core.ElementKind
import dev.libreta.core.SyncStructure
import dev.libreta.core.fromSyncTypeID
import dev.libreta.core.syncTypeID
import dev.libreta.core.enableSyncTracking
import dev.libreta.core.exportNotebook
import dev.libreta.core.folder
import dev.libreta.core.notebook
import dev.libreta.core.openArchive
import dev.libreta.core.pages
import dev.libreta.core.search
import dev.libreta.core.storeAsset
import dev.libreta.core.syncApplyFolder
import dev.libreta.core.syncCleanStaging
import dev.libreta.core.syncHasAsset
import dev.libreta.core.syncPinAssets
import dev.libreta.core.syncStagingDir
import dev.libreta.core.syncUnpinAssets
import dev.libreta.core.trashFolder
import dev.libreta.core.trashNotebook
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncAssetRef
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncSqlValue
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncStaging
import dev.mochila.sync.digest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.util.UUID
import java.util.zip.CRC32

class TestStaging(val dir: File) : SyncStaging {
    val objects = HashMap<Sha256Hex, ByteArray>()

    init { dir.mkdirs() }

    override fun contains(hash: Sha256Hex) = objects.containsKey(hash)
    override fun data(hash: Sha256Hex): ByteArray = objects[hash] ?: throw LibretaException.invalid("not staged")
    override fun file(hash: Sha256Hex): File = File(dir, hash.value).also { if (!it.exists()) it.writeBytes(data(hash)) }
}

/** M12 apply on the Kotlin side; Swift twin `LibretaSyncApplyTests`. */
class LibretaSyncApplyTest {
    private lateinit var homeA: File
    private lateinit var homeB: File
    private lateinit var fx: LibretaSyncFixture
    private lateinit var source: LibretaSyncExporter
    private lateinit var target: LibretaStore
    private lateinit var applier: LibretaSyncApplier

    @Before
    fun setUp() {
        homeA = Files.createTempDirectory("libreta-sync-a").toFile()
        homeB = Files.createTempDirectory("libreta-sync-b").toFile()
        fx = LibretaSyncFixture(homeA)
        source = LibretaSyncExporter(fx.store, LibretaMemoryIdMap(), LibretaSyncIdAllocator.sequence())
        target = LibretaStore(homeB, LibretaClock.stepping(1_800_000_000_000))
        target.enableSyncTracking()
        applier = LibretaSyncApplier(LibretaSyncExporter(target, LibretaMemoryIdMap()))
    }

    @After
    fun tearDown() {
        fx.close()
        target.close()
        homeA.deleteRecursively()
        homeB.deleteRecursively()
    }

    private fun staged(r: SyncExportedRevision, skipping: Set<String> = emptySet()): SyncStagedRevision {
        val staging = TestStaging(File(target.syncStagingDir, UUID.randomUUID().toString()))
        staging.objects.putAll(r.records)
        for (a in r.manifest.records.flatMap { it.assets }) if (a.hash.value !in skipping) staging.objects[a.hash] = fx.store.assetData(a.hash.value)
        return SyncStagedRevision(r.manifest, r.digest, Sha256Hex.digest("peer".toByteArray()), staging)
    }

    private fun image(s: LibretaStore = target): List<String> = listOf("folders", "notebooks", "pages", "elements", "assets").flatMap { t ->
        s.db.query("SELECT * FROM $t ORDER BY rowid").map { r ->
            t + ":" + r.columns.entries.sortedBy { it.value }.joinToString(",") { (k, i) ->
                when (val v = r.values[i]) {
                    is dev.libreta.core.SqlValue.BlobV -> "$k=" + v.v.contentHashCode()
                    else -> "$k=$v"
                }
            }
        }
    }

    private fun nbRevision(): SyncExportedRevision {
        val exported = fx.exportAll(source)
        for ((label, r) in exported) if (label != "nb") applier.apply(staged(r))
        return exported.first { it.first == "nb" }.second
    }

    private fun mutate(r: SyncExportedRevision, type: String, change: (MutableMap<String, JsonValue>) -> Unit): SyncExportedRevision {
        val records = HashMap(r.records)
        val list = r.manifest.records.toMutableList()
        val idx = list.indexOfFirst { it.type == type }
        val o = LinkedHashMap(JsonValue.parse(records.getValue(list[idx].hash)).objectValue!!)
        change(o)
        val payload = CanonicalJson.bytes(JsonValue.Obj(o))
        val h = Sha256Hex.digest(payload)
        records[h] = payload
        list[idx] = list[idx].copy(hash = h, bytes = payload.size.toLong())
        val m = r.manifest.copy(records = list)
        return SyncExportedRevision(m, SyncManifestCodec.encode(m), records)
    }

    private fun assertRejected(r: SyncExportedRevision, skipping: Set<String> = emptySet()) {
        val before = image()
        try {
            val s = staged(r, skipping)
            applier.validate(s)
            applier.apply(s)
            fail("expected rejection")
        } catch (_: SyncAdapterException) {
        }
        assertEquals("no partial write", before, image())
    }

    @Test
    fun applyReproducesTheSourceExactly() {
        val exported = fx.exportAll(source)
        for ((_, r) in exported) {
            val s = staged(r)
            applier.validate(s)
            assertEquals(SyncApplyOutcome.APPLIED, applier.apply(s))
        }
        val back = LibretaSyncExporter(target, applier.exporter.ids)
        for ((label, r) in exported) {
            val again = back.export(r.manifest.doc, LibretaSyncFixture.rev(label), emptyList(), LibretaSyncFixture.AUTHOR, null)
            assertEquals(label, r.digest, again.digest)
        }
        assertEquals("ok", target.integrityCheck())
        assertEquals(emptyList<String>(), target.foreignKeyCheck())
        assertTrue(target.search("Teorema").isNotEmpty())
        val before = image()
        for ((_, r) in exported) applier.apply(staged(r))
        assertEquals(before, image())
    }

    @Test
    fun remotePageRemovalTrashesAndDeleteTrashes() {
        val nb = nbRevision()
        applier.apply(staged(nb))
        val local = applier.exporter.native(nb.manifest.doc)!!.second
        assertEquals(3, target.pages(local).size)
        fx.store.deletePages(listOf(fx.store.pages(fx.ref("nb"))[1].id))
        applier.apply(staged(source.export(nb.manifest.doc, LibretaSyncFixture.rev("nb2"), listOf(nb.manifest.rev), LibretaSyncFixture.AUTHOR, null)))
        assertEquals(2, target.pages(local).size)
        assertEquals(3, target.pages(local, includeDeleted = true).size)
        fx.store.trashNotebook(fx.ref("nb"))
        val del = source.export(nb.manifest.doc, LibretaSyncFixture.rev("del"), listOf(nb.manifest.rev), LibretaSyncFixture.AUTHOR, null)
        assertEquals(SyncHeadKind.DELETE, del.manifest.kind)
        applier.apply(staged(del))
        assertNotNull(target.notebook(local)?.deletedAt)
    }

    /** A page names the type its paper travels with; a template this build does not know asks for an update. */
    @Test
    fun paperTemplateAndRecordTypeMustAgree() {
        val nb = nbRevision()
        for ((t, code) in listOf("legal-pad" to SyncErrorCode.INVALID_OBJECT, "papel-del-futuro" to SyncErrorCode.UNSUPPORTED_TYPE)) {
            val r = mutate(nb, "libreta.page.v1") {
                it["paper"] = JsonValue.Obj(LinkedHashMap(it["paper"]!!.objectValue!!).apply { put("template", JsonValue.Str(t)) })
            }
            assertRejected(r)
            val e = runCatching { applier.validate(staged(r)) }.exceptionOrNull() as SyncAdapterException
            assertEquals(t, code, e.code)
        }
    }

    @Test
    fun invalidContentWritesNothing() {
        val nb = nbRevision()
        assertRejected(mutate(nb, "libreta.page.v1") { it["sortKey"] = JsonValue.Str("!!") })
        assertRejected(mutate(nb, "libreta.stroke.v1") {
            val d = LinkedHashMap(it["data"]!!.objectValue!!)
            d["grain"] = JsonValue.Str("zz")
            it["data"] = JsonValue.Obj(d)
        })
        assertRejected(mutate(nb, "libreta.page.v1") { it["extra"] = JsonValue.Bool(true) })
        assertRejected(nb, setOf(fx.ref("pdf")))
        val bad = staged(nb)
        (bad.staging as TestStaging).objects[nb.manifest.records[1].hash] = "{}".toByteArray()
        val before = image()
        try {
            applier.apply(bad)
            fail("expected rejection")
        } catch (_: SyncAdapterException) {
        }
        assertEquals(before, image())
        assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(nb)))
    }

    private fun declaredPng(width: Int, height: Int): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A))
        fun chunk(type: String, body: ByteArray) {
            val t = type.toByteArray()
            out.write(java.nio.ByteBuffer.allocate(4).putInt(body.size).array())
            out.write(t)
            out.write(body)
            val crc = CRC32().apply { update(t); update(body) }
            out.write(java.nio.ByteBuffer.allocate(4).putInt(crc.value.toInt()).array())
        }
        chunk("IHDR", java.nio.ByteBuffer.allocate(13).putInt(width).putInt(height).put(byteArrayOf(8, 2, 0, 0, 0)).array())
        chunk("IEND", ByteArray(0))
        return out.toByteArray()
    }

    @Test
    fun imageOverTheSideLimitIsRejected() {
        val nb = nbRevision()
        val big = declaredPng(5000, 10)
        val hash = Sha256Hex.digest(big)
        val records = HashMap(nb.records)
        val list = nb.manifest.records.toMutableList()
        val idx = list.indexOfFirst { it.type == "libreta.image.v1" }
        val o = LinkedHashMap(JsonValue.parse(records.getValue(list[idx].hash)).objectValue!!)
        val d = LinkedHashMap(o["data"]!!.objectValue!!)
        d["assetId"] = JsonValue.Str(hash.value)
        o["data"] = JsonValue.Obj(d)
        val payload = CanonicalJson.bytes(JsonValue.Obj(o))
        records[Sha256Hex.digest(payload)] = payload
        list[idx] = list[idx].copy(hash = Sha256Hex.digest(payload), bytes = payload.size.toLong(), assets = listOf(SyncAssetRef(hash, big.size.toLong(), "image/png")))
        val m = nb.manifest.copy(records = list)
        val s = staged(SyncExportedRevision(m, SyncManifestCodec.encode(m), records), setOf(hash.value))
        (s.staging as TestStaging).objects[hash] = big
        val before = image()
        try {
            applier.apply(s)
            fail("expected rejection")
        } catch (_: SyncAdapterException) {
        }
        assertEquals(before, image())
    }

    /** Swift twin `testARootWhoseKindDiffersFromTheLocalMappingIsRejected` (review fix 3). */
    @Test
    fun aRootWhoseKindDiffersFromTheLocalMappingIsRejected() {
        val exported = fx.exportAll(source)
        val folderRev = exported.first { it.second.manifest.records.first().type == "libreta.folder.v1" }.second
        val nb = exported.first { it.first == "nb" }.second
        val ids = applier.exporter.ids
        val here = target.createFolder("Aquí es carpeta")
        ids.map(LibretaSyncKind.FOLDER, here.id, nb.manifest.doc)
        assertRejected(nb)
        assertNull(ids.localId(LibretaSyncKind.NOTEBOOK, nb.manifest.doc))
        val nbHere = target.createNotebook("Aquí es libreta")
        ids.map(LibretaSyncKind.NOTEBOOK, nbHere.id, folderRev.manifest.doc)
        assertRejected(folderRev)
        assertNull(ids.localId(LibretaSyncKind.FOLDER, folderRev.manifest.doc))
        val roots = applier.exporter.roots().map { it.id }
        assertEquals("unique ROOTS ids", roots.size, roots.toSet().size)
    }

    @Test
    fun zeroLivePagesIsRejectedWithThePriorStateIntact() {
        val nb = nbRevision()
        applier.apply(staged(nb))
        val m = nb.manifest.copy(records = nb.manifest.records.filter { it.type == "libreta.notebook.v1" })
        assertRejected(SyncExportedRevision(m, SyncManifestCodec.encode(m), nb.records))
        assertEquals(3, target.pages(applier.exporter.native(nb.manifest.doc)!!.second).size)
    }

    @Test
    fun crashBeforeCommitLeavesTheOldStateAndAfterCommitTheNew() {
        val nb = nbRevision()
        val notebooks = target.db.scalarInt("SELECT COUNT(*) FROM notebooks")
        val s = staged(nb)
        try {
            target.write {
                applier.apply(s)
                throw IllegalStateException("crash")
            }
            fail("expected crash")
        } catch (_: Exception) {
        }
        LibretaStore(homeB).use { reopened ->
            assertEquals(notebooks, reopened.db.scalarInt("SELECT COUNT(*) FROM notebooks"))
            assertEquals("no orphan asset rows", 0, reopened.db.scalarInt("SELECT COUNT(*) FROM assets"))
        }
        applier.apply(staged(nb))
        LibretaStore(homeB).use { after ->
            assertEquals(notebooks + 1, after.db.scalarInt("SELECT COUNT(*) FROM notebooks"))
            assertEquals(2, after.db.scalarInt("SELECT COUNT(*) FROM assets"))
        }
    }

    /** A rolled-back first apply takes the waiting-parents table with it; later applies still work (review fix 2). */
    @Test
    fun aRolledBackFirstApplyDoesNotBreakLaterApplies() {
        val exported = fx.exportAll(source)
        val first = exported.first { it.second.manifest.records.firstOrNull()?.type == "libreta.folder.v1" }.second
        try {
            target.write {
                applier.apply(staged(first))
                throw IllegalStateException("crash")
            }
            fail("expected crash")
        } catch (_: Exception) {
        }
        assertTrue(
            "the table rolled back with the apply",
            target.db.query("SELECT name FROM sqlite_master WHERE name = 'libreta_sync_pending_parents'").isEmpty(),
        )
        for ((label, r) in exported) assertEquals(label, SyncApplyOutcome.APPLIED, applier.apply(staged(r)))
        assertEquals("ok", target.integrityCheck())
    }

    @Test
    fun undoEntryBeforeARemoteApplyConflicts() {
        val nb = nbRevision()
        applier.apply(staged(nb))
        val local = applier.exporter.native(nb.manifest.doc)!!.second
        val page = target.pages(local)[0]
        val log = OperationLog(target, local)
        log.addElements(listOf(ElementContent.Text(TextData(Rect(1.0, 1.0, 50.0, 20.0), "local"))), page.id)
        applier.apply(staged(source.export(nb.manifest.doc, LibretaSyncFixture.rev("nb2"), listOf(nb.manifest.rev), LibretaSyncFixture.AUTHOR, null)))
        try {
            log.undo()
            fail("expected conflict")
        } catch (e: LibretaException) {
            assertEquals(OperationLog.UNDO_CONFLICT, e.message)
        }
        assertNull(log.undoCandidate())
    }

    @Test
    fun garbageCollectionKeepsPinnedAssetsAndStagingIsCleaned() {
        val png = declaredPng(4, 4)
        val pinned = target.storeAsset(png, "image/png", 4, 4)
        target.syncPinAssets(listOf(pinned.id), "review:1")
        assertEquals(0, target.collectGarbage())
        assertNotNull(target.asset(pinned.id))
        target.syncUnpinAssets("review:1")
        assertEquals(1, target.collectGarbage())
        target.syncStagingDir.deleteRecursively()
        target.syncStagingDir.mkdirs()
        File(target.syncStagingDir, "keep").writeText("x")
        File(target.syncStagingDir, "orphan").writeText("y")
        target.syncCleanStaging(setOf("keep"))
        assertEquals(listOf("keep"), target.syncStagingDir.list()!!.toList())
    }

    @Test
    fun applyDefersWhileTheEditorIsDirtyAndNotifiesAfterApply() {
        val nb = nbRevision()
        applier.apply(staged(nb))
        var dirty = true
        applier.probe = LibretaDirtyEditorProbe { dirty }
        val before = image()
        assertEquals(SyncApplyOutcome.DEFERRED, applier.apply(staged(nb)))
        assertEquals(before, image())
        dirty = false
        val seen = ArrayList<LibretaSyncChange>()
        applier.addListener { seen += it }
        assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(nb)))
        assertEquals(1, seen.size)
    }

    @Test
    fun manualOpenArchiveStaysAnUnlinkedCopyAndFolderCyclesAreRefused() {
        for ((_, r) in fx.exportAll(source)) applier.apply(staged(r))
        val nbDoc = source.logical(SyncDocumentKind.NOTEBOOK, fx.ref("nb"))
        val local = applier.exporter.native(nbDoc)!!.second
        val opened = target.openArchive(target.exportNotebook(local))
        assertNotEquals(local, opened.notebook.id)
        assertNull(applier.exporter.ids.logicalId(LibretaSyncKind.NOTEBOOK, opened.notebook.id))
        val fac = applier.exporter.native(source.logical(SyncDocumentKind.FOLDER, fx.ref("fac")))!!.second
        val alg = applier.exporter.native(source.logical(SyncDocumentKind.FOLDER, fx.ref("alg")))!!.second
        try {
            target.syncApplyFolder(fac, "Facultad", alg)
            fail("expected a cycle refusal")
        } catch (_: LibretaException) {
        }
        assertNull(target.folder(fac)?.parentId)
    }

    /** Twin of Swift `testReceivedDocumentsNeverLandInATrashedFolder`. */
    /** Swift twin `testPagesAndElementsOfAnotherNotebookAreRefused`. */
    @Test
    fun pagesAndElementsOfAnotherNotebookAreRefused() {
        val exported = fx.exportAll(source)
        for ((_, r) in exported) assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(r)))
        val nb = exported.first { it.first == "nb" }.second
        val ids = applier.exporter.ids
        val priv = target.createNotebook(title = "Privada")
        val page = target.pages(priv.id)[0]
        val text = target.addElement(ElementContent.Text(TextData(Rect(10.0, 10.0, 100.0, 20.0), "privado")), page.id)
        val pageRecord = nb.manifest.records.first { it.type == SyncStructure.PAGE.syncTypeID }
        val elementRecord = nb.manifest.records.first { ElementKind.fromSyncTypeID(it.type) != null }
        val ownPage = ids.localId(LibretaSyncKind.PAGE, pageRecord.id)!!
        val ownElement = ids.localId(LibretaSyncKind.ELEMENT, elementRecord.id)!!

        ids.map(LibretaSyncKind.PAGE, page.id, pageRecord.id)
        assertRejected(nb)
        ids.map(LibretaSyncKind.PAGE, ownPage, pageRecord.id)
        ids.map(LibretaSyncKind.ELEMENT, text.id, elementRecord.id)
        assertRejected(nb)
        ids.map(LibretaSyncKind.ELEMENT, ownElement, elementRecord.id)
        assertEquals(priv.id, target.page(page.id)?.notebookId)
        assertEquals(listOf(text.id), target.elements(page.id).map { it.id })
        assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(nb)))
    }

    /** Swift twin `testRefusedApplyLeavesStagedAssetsForARetry`. */
    @Test
    fun refusedApplyLeavesStagedAssetsForARetry() {
        val nb = nbRevision()
        val s = staged(nb)
        val staging = s.staging as TestStaging
        val incoming = nb.manifest.records.flatMap { it.assets }.map { it.hash }.toSet().filter { !target.syncHasAsset(it.value) }
        assertTrue(incoming.isNotEmpty())
        val priv = target.createNotebook(title = "Privada")
        val pageRecord = nb.manifest.records.first { it.type == SyncStructure.PAGE.syncTypeID }
        applier.exporter.ids.map(LibretaSyncKind.PAGE, target.pages(priv.id)[0].id, pageRecord.id)
        try {
            applier.apply(s)
            fail("expected rejection")
        } catch (_: SyncAdapterException) {
        }
        for (h in incoming) {
            assertTrue("still staged", File(staging.dir, h.value).isFile)
            assertFalse(target.syncHasAsset(h.value))
        }
        applier.exporter.ids.map(LibretaSyncKind.PAGE, dev.libreta.core.IdGenerator.make(), pageRecord.id)
        assertEquals("the retry finds its staged assets", SyncApplyOutcome.APPLIED, applier.apply(s))
        for (h in incoming) assertTrue(target.syncHasAsset(h.value))
        assertEquals("ok", target.integrityCheck())
    }

    /** Swift twin `testReceivedParentOutsideThePairScopeKeepsThePlacement`. */
    @Test
    fun receivedParentOutsideThePairScopeKeepsThePlacement() {
        val exported = fx.exportAll(source)
        for ((_, r) in exported) assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(r)))
        fun doc(label: String) = exported.first { it.first == label }.second.manifest.doc
        fun native(label: String) = applier.exporter.native(doc(label))!!.second
        val fac = native("fac")
        val alg = native("alg")
        val nb = native("nb")
        assertEquals(alg, target.notebook(nb)?.folderId)
        target.moveNotebook(nb, fac)
        applier.scope = { setOf(doc("fac"), doc("nb")) }
        assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(exported.first { it.first == "nb" }.second)))
        assertEquals("alg is not shared with the sender", fac, target.notebook(nb)?.folderId)
        applier.scope = { setOf(doc("fac"), doc("alg"), doc("nb")) }
        assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(exported.first { it.first == "nb" }.second)))
        assertEquals(alg, target.notebook(nb)?.folderId)
    }

    /** Swift twin `testScopeExitDetachesAndNeverTrashes`. */
    @Test
    fun scopeExitDetachesAndNeverTrashes() {
        val exported = fx.exportAll(source)
        for ((_, r) in exported) assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(r)))
        fun doc(label: String) = exported.first { it.first == label }.second.manifest.doc
        fun native(label: String) = applier.exporter.native(doc(label))!!.second
        val alg = native("alg")
        val nb = native("nb")
        fun exit(label: String): SyncStagedRevision {
            val m = SyncManifest(
                app = "libreta", doc = doc(label), rev = LibretaSyncFixture.rev("exit-$label"), author = LibretaSyncFixture.AUTHOR,
                parents = listOf(LibretaSyncFixture.rev(label)), kind = SyncHeadKind.EXIT, root = null, records = emptyList(),
                affected = listOf(doc(label)), group = null,
            )
            return staged(SyncExportedRevision(m, SyncManifestCodec.encode(m), emptyMap()))
        }
        assertEquals(SyncApplyOutcome.APPLIED, applier.apply(exit("nb")))
        assertNull("an exit is not a deletion", target.notebook(nb)?.deletedAt)
        assertNull("detached to the root", target.notebook(nb)?.folderId)
        target.moveNotebook(nb, alg)
        assertEquals(SyncApplyOutcome.APPLIED, applier.apply(exit("alg")))
        assertNull(target.folder(alg)?.deletedAt)
        assertNull(target.folder(alg)?.parentId)
        assertEquals("its contents stay in it", alg, target.notebook(nb)?.folderId)
        assertNull(target.notebook(nb)?.deletedAt)
    }

    @Test
    fun receivedDocumentsNeverLandInATrashedFolder() {
        val exported = fx.exportAll(source)
        for ((_, r) in exported) assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(r)))
        fun native(label: String) = applier.exporter.native(exported.first { it.first == label }.second.manifest.doc)!!.second
        val fac = native("fac")
        val alg = native("alg")
        val empty = native("empty")
        val nb = native("nb")
        target.trashFolder(alg)
        assertNotNull(target.notebook(nb)?.deletedAt)

        // «Usar la versión recibida» of the notebook and of the subfolder: both revive at the root, not in `alg`.
        for (label in listOf("nb", "empty")) assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(exported.first { it.first == label }.second)))
        assertNull(target.notebook(nb)?.deletedAt)
        assertNull(target.notebook(nb)?.folderId)
        assertNull(target.folder(empty)?.deletedAt)
        assertNull(target.folder(empty)?.parentId)
        try {
            target.syncApplyFolder(empty, "Vacía", alg)
            fail("expected a trashed-parent refusal")
        } catch (_: LibretaException) {
        }

        // The trashed folder's own revision revives it: the waiting children are adopted back under it.
        assertEquals(SyncApplyOutcome.APPLIED, applier.apply(staged(exported.first { it.first == "alg" }.second)))
        assertNull(target.folder(alg)?.deletedAt)
        assertEquals(fac, target.folder(alg)?.parentId)
        assertEquals(alg, target.notebook(nb)?.folderId)
        assertEquals(alg, target.folder(empty)?.parentId)
        assertEquals("ok", target.integrityCheck())
    }

    @Test
    fun engineRowsCommitAndRollBackWithLibraryRows() {
        val sql = LibretaSyncSql(target)
        sql.execute("CREATE TABLE IF NOT EXISTS mochila_sync_probe (k TEXT PRIMARY KEY, v BLOB, n INTEGER, r REAL)")
        class Boom : RuntimeException()
        try {
            target.write {
                target.createNotebook(title = "Junto")
                sql.transaction { sql.execute("INSERT INTO mochila_sync_probe VALUES ('a', x'00ff', 7, 1.5)") }
                throw Boom()
            }
        } catch (_: Exception) {
        }
        assertEquals(0L, sql.query("SELECT COUNT(*) AS c FROM mochila_sync_probe")[0].let { (it["c"] as SyncSqlValue.Integer).value })
        target.write {
            try {
                sql.transaction<Unit> {
                    sql.execute("INSERT INTO mochila_sync_probe VALUES ('b', NULL, 1, NULL)")
                    throw Boom()
                }
                fail("expected Boom")
            } catch (_: Boom) {
            }
            sql.transaction {
                sql.execute(
                    "INSERT INTO mochila_sync_probe VALUES (?, ?, ?, ?)",
                    listOf(SyncSqlValue.Text("c"), SyncSqlValue.Blob(byteArrayOf(1, 2)), SyncSqlValue.Integer(3), SyncSqlValue.Real(0.5)),
                )
            }
        }
        val rows = sql.query("SELECT k, v, n, r FROM mochila_sync_probe")
        assertEquals(listOf("c"), rows.map { it.text("k") })
        assertEquals(SyncSqlValue.Blob(byteArrayOf(1, 2)), rows[0]["v"])
        assertEquals(SyncSqlValue.Real(0.5), rows[0]["r"])
        assertFalse(rows.isEmpty())
    }
}
