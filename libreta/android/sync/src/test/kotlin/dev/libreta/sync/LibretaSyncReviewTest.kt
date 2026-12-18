package dev.libreta.sync

import dev.libreta.core.moveNotebook
import dev.libreta.core.LibretaStore
import dev.libreta.core.Notebook
import dev.libreta.core.PageBackground
import dev.libreta.core.addPage
import dev.libreta.core.assetData
import dev.libreta.core.createFolder
import dev.libreta.core.createNotebook
import dev.libreta.core.elements
import dev.libreta.core.enableSyncTracking
import dev.libreta.core.folder
import dev.libreta.core.notebook
import dev.libreta.core.pages
import dev.libreta.core.syncLiveDocuments
import dev.libreta.core.syncStagingDir
import dev.libreta.core.trashFolder
import dev.libreta.core.trashNotebook
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncAdapter
import dev.mochila.sync.SyncApplyCost
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncChangeFeed
import dev.mochila.sync.SyncDerivedId
import dev.mochila.sync.SyncDuplicates
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncPlanMode
import dev.mochila.sync.SyncReceiptOutcome
import dev.mochila.sync.SyncReconcileAction
import dev.mochila.sync.SyncReconciler
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncReviewLedger
import dev.mochila.sync.SyncReviewPreview
import dev.mochila.sync.SyncReviewReason
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncRevisionGraph
import dev.mochila.sync.SyncRevisionRecord
import dev.mochila.sync.SyncRevisionRef
import dev.mochila.sync.SyncRoot
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncStoredRevision
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.UUID

/** The SyncAdapter surface the ledgers need, delegating to LibretaSync (twin of LibretaReviewAdapter). */
class LibretaReviewAdapter(store: LibretaStore, ids: LibretaSyncIdMap) : SyncAdapter {
    val exporter = LibretaSyncExporter(store, ids)
    val applier = LibretaSyncApplier(exporter)
    val reviews = LibretaSyncReviews(applier)

    override val app = "libreta"
    override val adapterVersion = 1L
    override val supportedTypes = emptyList<String>()
    override fun roots(): List<SyncRoot> = exporter.roots()
    override fun documents(roots: List<SyncMessage.SubscribeRoot>) = exporter.documents(roots)
    override fun title(doc: WireUuid): String? = null
    override fun generation() = 0L
    override fun changes(since: Long): SyncChangeFeed = exporter.changes(since)
    override fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility) =
        exporter.export(doc, rev, parents, author, null)
    override fun readObject(hash: Sha256Hex, offset: Long, length: Int) = exporter.store.assetData(hash.value)
    override fun holds(hash: Sha256Hex) = false
    override fun estimateApply(manifest: SyncManifest) = SyncApplyCost(0, 0, 0)
    override fun validate(revision: SyncStagedRevision) = applier.validate(revision)
    override fun apply(revision: SyncStagedRevision, expectedHead: WireUuid?) = applier.apply(revision)
    override fun storeReviewInput(revision: SyncStagedRevision, review: SyncReviewRecord) = reviews.storeInput(revision, review)
    override fun reviewPreview(review: SyncReviewRecord): SyncReviewPreview = reviews.preview(review)
    override fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?) = reviews.resolve(review, choice, fork)
    override fun restore(doc: WireUuid) = reviews.restore(doc)
    override fun purge(doc: WireUuid) = reviews.purge(doc)
    override fun relink(doc: WireUuid, remote: WireUuid) = reviews.relink(doc, remote)
}

class LibretaReviewDevice(val name: String, val home: File, given: LibretaStore? = null) {
    val store = (given ?: LibretaStore(home)).also { it.enableSyncTracking() }
    val sync = SqlSyncStore(LibretaSyncSql(store)).also { it.enable() }
    val adapter = LibretaReviewAdapter(store, SyncStoreIdMap(sync)).also { it.reviews.enable() }
    val pin get() = Sha256Hex.digest("pin:$name".toByteArray())
    val ledger get() = SyncReviewLedger(sync, adapter)
    val all = SyncVisibility(emptySet())

    fun restart(): LibretaReviewDevice {
        store.close()
        return LibretaReviewDevice(name, home)
    }

    fun doc(notebook: String) = adapter.exporter.logical(dev.libreta.core.SyncDocumentKind.NOTEBOOK, notebook)

    fun commit(doc: WireUuid): SyncExportedRevision {
        val parents = sync.heads(doc).map { it.rev }
        return adapter.export(doc, WireUuid.random(), parents, sync.installation(), all).also { record(it) }
    }

    fun record(r: SyncExportedRevision) {
        val m = r.manifest
        sync.transaction {
            sync.saveManifest(r.manifestBytes, r.digest)
            sync.saveRevision(SyncStoredRevision(m.doc, m.rev, m.parents, r.digest, m.kind, m.author))
            sync.setHead(m.doc, m.rev)
        }
    }

    fun staged(r: SyncExportedRevision, source: LibretaReviewDevice): SyncStagedRevision {
        val staging = TestStaging(File(store.syncStagingDir, UUID.randomUUID().toString()))
        staging.objects[r.digest] = r.manifestBytes
        staging.objects.putAll(r.records)
        for (a in r.manifest.records.flatMap { it.assets }) staging.objects[a.hash] = source.store.assetData(a.hash.value)
        return SyncStagedRevision(r.manifest, r.digest, source.pin, staging)
    }

    fun receive(r: SyncExportedRevision, source: LibretaReviewDevice) {
        val s = staged(r, source)
        sync.transaction {
            assertEquals(SyncApplyOutcome.APPLIED, adapter.apply(s, null))
            record(r)
        }
    }

    fun storeReview(r: SyncExportedRevision, source: LibretaReviewDevice) = run {
        val doc = r.manifest.doc
        ledger.open(doc, sync.heads(doc).first().rev, r.manifest.rev, source.pin)
        val plan = SyncMessage.Plan(
            SyncDerivedId.uuid("plan:${r.manifest.rev}"), doc, null, r.manifest.rev, SyncDerivedId.uuid("epoch:1"), r.digest,
            r.manifestBytes.size.toLong(), r.manifest.requiredTypes, SyncPlanMode.REVIEW,
        )
        ledger.storeRemoteInput(plan, staged(r, source))
    }

    fun notebook(doc: WireUuid): Notebook? {
        val (kind, local) = adapter.exporter.native(doc) ?: return null
        return if (kind == dev.libreta.core.SyncDocumentKind.NOTEBOOK) store.notebook(local) else null
    }

    fun pageCount(doc: WireUuid): Int = notebook(doc)?.takeIf { it.deletedAt == null }?.let { store.pages(it.id).size } ?: -1

    fun pins(): Set<String> = LibretaSyncSql(store).query("SELECT asset_id FROM libreta_sync_pins", emptyList())
        .map { (it.values[0] as dev.mochila.sync.SyncSqlValue.Text).value }.toSet()
}

/** Twin of LibretaSyncReviewTests.swift. */
class LibretaSyncReviewTest {
    private val homes = mutableListOf<File>()
    private val devices = mutableListOf<LibretaReviewDevice>()

    @After
    fun tearDown() {
        devices.forEach { runCatching { it.store.close() } }
        homes.forEach { it.deleteRecursively() }
    }

    private fun home(name: String) = Files.createTempDirectory("libreta-review-$name-").toFile().also { homes += it }
    private fun device(name: String, home: File = home(name), store: LibretaStore? = null) = LibretaReviewDevice(name, home, store).also { devices += it }

    private data class Conflict(val a: LibretaReviewDevice, val b: LibretaReviewDevice, val doc: WireUuid, val ra: SyncExportedRevision, val rb: SyncExportedRevision)

    private fun conflict(): Conflict {
        val homeA = home("a")
        val fx = LibretaSyncFixture(homeA)
        val a = device("a", homeA, fx.store)
        val b = device("b")
        val nb = fx.ref("nb")
        val doc = a.doc(nb)
        b.receive(a.commit(doc), a)
        a.store.addPage(nb)
        val bLocal = b.notebook(doc)!!.id
        b.store.addPage(bLocal)
        b.store.addPage(bLocal)
        val ra = a.commit(doc)
        val rb = b.commit(doc)
        assertEquals(SyncReceiptOutcome.Stored, a.storeReview(rb, b).outcome)
        assertEquals(ra.manifest.rev, a.sync.heads(doc).first().rev)
        return Conflict(a, b, doc, ra, rb)
    }

    @Test
    fun offlineReviewAcrossRestartAndKeepBoth() {
        val c = conflict()
        val localPages = c.a.pageCount(c.doc)
        val remotePages = c.b.pageCount(c.doc)
        assertEquals(localPages + 1, remotePages)
        devices.remove(c.a)
        val a = c.a.restart().also { devices += it }

        val review = a.ledger.pending().single()
        assertEquals(SyncReviewRecord.State.READY, review.state)
        val preview = a.adapter.reviewPreview(review)
        assertEquals("Apuntes", preview.title)
        // Review fix 3: counts plus an excerpt of the latest edited text, so equal page counts can be told apart.
        assertEquals("$localPages páginas, 6 elementos · «Teorema 1: ida y vuelta»", preview.localSummary)
        assertEquals("$remotePages páginas, 6 elementos · «Teorema 1: ida y vuelta»", preview.remoteSummary)
        assertEquals("Título negrita y código", LibretaSyncReviews.excerpt("# Título\n\n**negrita**   y `código`"))
        assertEquals("á".repeat(39) + "…", LibretaSyncReviews.excerpt("á".repeat(41)))
        assertEquals(null, LibretaSyncReviews.excerpt(" ** \n "))
        // Fix round 2: each card shows when its version was edited (the latest notebook or page updatedAt).
        fun edited(d: LibretaReviewDevice): Long {
            val n = d.notebook(c.doc)!!
            return (listOf(n.updatedAt) + d.store.pages(n.id).map { it.updatedAt }).max()
        }
        assertEquals(edited(a), preview.localEditedAtMillis)
        assertEquals(edited(c.b), preview.remoteEditedAtMillis)
        assertFalse(a.pins().isEmpty())

        val resolution = a.ledger.resolve(review.id, SyncReviewChoice.KEEP_BOTH, a.all)
        assertEquals(listOf(c.ra.manifest.rev, c.rb.manifest.rev).sorted(), resolution.revision.parents)
        val fork = resolution.fork!!
        assertTrue(a.pins().isEmpty())
        assertEquals(localPages, a.pageCount(c.doc))
        assertEquals(remotePages, a.pageCount(fork.doc))
        val original = a.notebook(c.doc)!!
        val forked = a.notebook(fork.doc)!!
        assertNotEquals(original.id, forked.id)
        assertEquals(original.title, forked.title)
        assertEquals(original.folderId, forked.folderId)
        val fPages = a.store.pages(forked.id)
        assertTrue(a.store.pages(original.id).map { it.id }.intersect(fPages.map { it.id }.toSet()).isEmpty())
        assertTrue(fPages.any { it.background is PageBackground.Pdf })
        assertTrue(fPages.flatMap { a.store.elements(it.id) }.isNotEmpty())

        val third = device("c")
        val forkExport = a.adapter.export(fork.doc, fork.rev, emptyList(), a.sync.installation(), a.all)
        assertEquals(fork.digest, forkExport.digest)
        third.receive(forkExport, a)
        assertEquals(remotePages, third.pageCount(fork.doc))

        val notebooks = a.store.syncLiveDocuments().second.size
        assertEquals(resolution, a.ledger.resolve(review.id, SyncReviewChoice.KEEP_BOTH, a.all))
        assertEquals(notebooks, a.store.syncLiveDocuments().second.size)
    }

    /** Swift twin `testKeepBothPlacesTheCopyBesideTheOriginal`: «Conservar ambas» goes in the original's folder here. */
    @Test
    fun keepBothPlacesTheCopyBesideTheOriginal() {
        val c = conflict()
        val original = c.a.notebook(c.doc)!!
        val other = c.a.store.createFolder("Otra")
        c.a.store.moveNotebook(original.id, other.id)
        val review = c.a.ledger.pending().single()
        val fork = c.a.ledger.resolve(review.id, SyncReviewChoice.KEEP_BOTH, c.a.all).fork!!
        assertEquals(other.id, c.a.notebook(fork.doc)?.folderId)
        c.a.store.moveNotebook(original.id, null)
        assertEquals(LibretaSyncExporter.LIBRARY_ID, c.a.adapter.reviews.originalParent(c.doc))
    }

    /** The engine does not fetch records this device holds; the real adapter stores the review input anyway (fix round 2). */
    @Test
    fun reviewInputWithoutRecordsThisDeviceHoldsIsStoredAndResolves() {
        val homeA = home("a")
        val fx = LibretaSyncFixture(homeA)
        val a = device("a", homeA, fx.store)
        val storeB = LibretaStore(home("b"))
        val syncB = SqlSyncStore(LibretaSyncSql(storeB)).also { it.enable() }
        val b = LibretaSyncAdapter(storeB, LibretaSyncSql(storeB), SyncStoreIdMap(syncB)).also { it.enable() }
        try {
            fun record(r: SyncExportedRevision) {
                val m = r.manifest
                syncB.saveManifest(r.manifestBytes, r.digest)
                syncB.saveRevision(SyncStoredRevision(m.doc, m.rev, m.parents, r.digest, m.kind, m.author))
                syncB.setHead(m.doc, m.rev)
            }
            val nb = fx.ref("nb")
            val doc = a.doc(nb)
            val r1 = a.commit(doc)
            val full = a.staged(r1, a)
            syncB.transaction {
                assertEquals(SyncApplyOutcome.APPLIED, b.apply(full, null))
                record(r1)
            }
            a.store.addPage(nb)
            val ra = a.commit(doc)
            val bLocal = b.exporter.native(doc)!!.second
            storeB.addPage(bLocal)
            storeB.addPage(bLocal)
            val rb = b.export(doc, WireUuid.random(), listOf(r1.manifest.rev), syncB.installation(), SyncVisibility(emptySet()))
            syncB.transaction { record(rb) }

            val staged = a.staged(ra, a)
            val staging = staged.staging as TestStaging
            var skipped = 0
            for (d in ra.manifest.records) if (b.holds(d.hash)) {
                staging.objects.remove(d.hash)
                skipped += 1
            }
            assertTrue("the shared records are not fetched again", skipped > 0)
            val ledger = SyncReviewLedger(syncB, b)
            val plan = SyncMessage.Plan(
                SyncDerivedId.uuid("plan:${ra.manifest.rev}"), doc, null, ra.manifest.rev, SyncDerivedId.uuid("epoch:1"), ra.digest,
                ra.manifestBytes.size.toLong(), ra.manifest.requiredTypes, SyncPlanMode.REVIEW,
            )
            assertEquals(SyncReceiptOutcome.Stored, ledger.storeRemoteInput(plan, staged).outcome)
            assertEquals("nothing applied yet", fx.store.pages(nb).size + 1, storeB.pages(bLocal).size)
            ledger.resolve(ledger.pending().first().id, SyncReviewChoice.KEEP_REMOTE, SyncVisibility(emptySet()))
            assertEquals(fx.store.pages(nb).size, storeB.pages(bLocal).size)
            assertEquals("ok", storeB.integrityCheck())
        } finally {
            storeB.close()
        }
    }

    @Test
    fun keepRemoteAndKeepLocal() {
        val c = conflict()
        assertNull(c.a.ledger.resolve(c.a.ledger.pending().single().id, SyncReviewChoice.KEEP_REMOTE, c.a.all).fork)
        assertEquals(c.b.pageCount(c.doc), c.a.pageCount(c.doc))
        val c2 = conflict()
        val before = c2.a.pageCount(c2.doc)
        c2.a.ledger.resolve(c2.a.ledger.pending().single().id, SyncReviewChoice.KEEP_LOCAL, c2.a.all)
        assertEquals(before, c2.a.pageCount(c2.doc))
    }

    @Test
    fun remoteDeletionReviewAndTrashRestorePurge() {
        val a = device("a")
        val b = device("b")
        val nb = a.store.createNotebook(title = "Diario")
        val doc = a.doc(nb.id)
        b.receive(a.commit(doc), a)
        a.store.addPage(nb.id)
        a.commit(doc)
        b.store.trashNotebook(b.notebook(doc)!!.id)
        val rb = b.commit(doc)
        assertEquals(SyncHeadKind.DELETE, rb.manifest.kind)
        a.storeReview(rb, b)
        val review = a.ledger.pending().single()
        assertEquals("Eliminado en el otro dispositivo", a.adapter.reviewPreview(review).remoteSummary)
        try {
            a.ledger.resolve(review.id, SyncReviewChoice.KEEP_BOTH, a.all)
            fail("keep both of a deletion")
        } catch (_: Exception) {
        }
        a.ledger.resolve(review.id, SyncReviewChoice.KEEP_REMOTE, a.all)
        assertEquals(-1, a.pageCount(doc))
        assertNotNull(a.notebook(doc)?.deletedAt)

        a.adapter.restore(doc)
        assertNull(a.notebook(doc)?.deletedAt)
        a.adapter.purge(doc)
        assertNotNull(a.notebook(doc))
        a.store.trashNotebook(nb.id)
        a.adapter.purge(doc)
        assertNull(a.notebook(doc))
        try {
            a.adapter.restore(doc)
            fail("restore after purge")
        } catch (_: Exception) {
        }

        val folder = a.store.createFolder("Archivo")
        val inside = a.store.createNotebook(title = "Dentro", folderId = folder.id)
        val fdoc = a.adapter.exporter.logical(dev.libreta.core.SyncDocumentKind.FOLDER, folder.id)
        a.store.trashFolder(folder.id)
        a.adapter.restore(fdoc)
        assertNull(a.store.folder(folder.id)?.deletedAt)
        assertNull(a.store.notebook(inside.id)?.deletedAt)
    }

    @Test
    fun existingLibrariesPreviewDuplicatesAndNeverMergeSilently() {
        val a = device("a")
        val b = device("b")
        val aFolder = a.store.createFolder("Facultad")
        val aCalc = a.store.createNotebook(title = "Cálculo", folderId = aFolder.id)
        a.store.createNotebook(title = "Recetas")
        val bFolder = b.store.createFolder("facultad")
        val bCalc = b.store.createNotebook(title = "Cálculo ", folderId = bFolder.id)
        b.store.addPage(bCalc.id)
        b.store.createNotebook(title = "Viajes")
        val remote = b.adapter.roots().map { SyncMessage.RootEntry(it.id, it.kind, it.title) }
        val found = SyncDuplicates.suspected(a.adapter.roots(), remote)
        assertEquals(setOf("Facultad", "Cálculo"), found.map { it.localTitle }.toSet())
        assertEquals(2, found.size)

        for (root in b.adapter.roots()) if (root.kind != SyncRootKind.LIBRARY) a.receive(b.commit(root.id), b)
        assertEquals(listOf("Cálculo", "Cálculo", "Recetas", "Viajes"), a.store.syncLiveDocuments().second.map { it.title }.sorted())
        assertEquals(1, a.store.pages(aCalc.id).size)

        val c = device("c")
        val d = device("d")
        val cCalc = c.store.createNotebook(title = "Cálculo")
        val dCalc = d.store.createNotebook(title = "Cálculo")
        d.store.addPage(dCalc.id)
        val cDoc = c.doc(cCalc.id)
        val dDoc = d.doc(dCalc.id)
        c.commit(cDoc)
        val rd = d.commit(dDoc)
        val candidate = SyncDuplicates.suspected(c.adapter.roots(), d.adapter.roots().map { SyncMessage.RootEntry(it.id, it.kind, it.title) }).first()
        val linked = SyncDuplicates.link(candidate, c.sync, c.adapter)
        assertEquals(cCalc.id, c.notebook(dDoc)?.id)
        assertNull(c.adapter.exporter.native(cDoc))
        val relation = SyncRevisionGraph.classify(
            SyncRevisionRef(linked.rev, linked.digest), SyncRevisionRef(rd.manifest.rev, rd.digest),
            listOf(linked.record, SyncRevisionRecord(rd.manifest.rev, emptyList(), rd.digest)),
        )
        assertEquals(SyncReconcileAction.Review(SyncReviewReason.UNKNOWN_BASE), SyncReconciler.decide(relation, SyncHeadKind.UPDATE, SyncHeadKind.UPDATE, null))
        c.storeReview(rd, d)
        assertEquals(1, c.pageCount(dDoc))
        assertEquals(listOf(dDoc), c.ledger.pending().map { it.doc })
    }
}
