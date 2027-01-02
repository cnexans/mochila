package dev.libreta.sync

import dev.libreta.core.ElementContent
import dev.libreta.core.ElementKind
import dev.libreta.core.InkTool
import dev.libreta.core.LibretaClock
import dev.libreta.core.LibretaStore
import dev.libreta.core.Notebook
import dev.libreta.core.PageBackground
import dev.libreta.core.Rect
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.SyncDocumentKind
import dev.libreta.core.TextData
import dev.libreta.core.addElement
import dev.libreta.core.addPage
import dev.libreta.core.allFolders
import dev.libreta.core.assetData
import dev.libreta.core.createFolder
import dev.libreta.core.createNotebook
import dev.libreta.core.deletePages
import dev.libreta.core.deletePagesForever
import dev.libreta.core.elements
import dev.libreta.core.importPdf
import dev.libreta.core.notebook
import dev.libreta.core.pages
import dev.libreta.core.restorePages
import dev.libreta.core.syncLiveDocuments
import dev.libreta.core.exportNotebook
import dev.libreta.core.syncTypeID
import dev.libreta.core.trash
import dev.libreta.core.trashNotebook
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncFaultTransport
import dev.mochila.sync.SyncFixedFreeSpace
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncMemoryTransport
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncReceiptOutcome
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.SyncSqlValue
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A PDF of about [bytes] bytes: one page plus an unreferenced incompressible stream (Swift `LargePDF`). */
object LargePdf {
    fun make(bytes: Int): ByteArray = ByteArrayOutputStream().also { write(it, bytes) }.toByteArray()

    /** Streams the PDF to [file] (sync-perf sizes do not fit the test heap twice). */
    fun write(file: File, bytes: Int): File = file.also { f -> f.outputStream().buffered(1 shl 20).use { write(it, bytes) } }

    private fun write(out: java.io.OutputStream, bytes: Int) {
        var size = 0
        val offsets = ArrayList<Int>()
        fun put(b: ByteArray) {
            out.write(b)
            size += b.size
        }
        fun obj(head: ByteArray, body: (() -> Unit)? = null) {
            offsets += size
            put("${offsets.size} 0 obj\n".toByteArray())
            put(head)
            body?.invoke()
            put("\nendobj\n".toByteArray())
        }
        put("%PDF-1.4\n".toByteArray())
        put(byteArrayOf('%'.code.toByte(), 0xE2.toByte(), 0xE3.toByte(), 0xCF.toByte(), 0xD3.toByte(), '\n'.code.toByte()))
        val content = "0 0 m 200 200 l S".toByteArray()
        obj("<< /Type /Catalog /Pages 2 0 R >>".toByteArray())
        obj("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".toByteArray())
        obj("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 4 0 R >>".toByteArray())
        obj("<< /Length ${content.size} >>\nstream\n".toByteArray()) { put(content); put("\nendstream".toByteArray()) }
        val padding = maxOf(0, bytes - 600)
        obj("<< /Length $padding >>\nstream\n".toByteArray()) {
            var x = -0x61c8864680b583ebL
            val chunk = ByteArray(1 shl 16)
            var left = padding
            while (left > 0) {
                val n = minOf(left, chunk.size)
                for (i in 0 until n) {
                    x = x * 6364136223846793005L + 1442695040888963407L
                    chunk[i] = (x ushr 33).toByte()
                }
                out.write(chunk, 0, n)
                size += n
                left -= n
            }
            put("\nendstream".toByteArray())
        }
        val xref = size
        val table = StringBuilder("xref\n0 ${offsets.size + 1}\n0000000000 65535 f \n")
        for (o in offsets) table.append(String.format("%010d 00000 n \n", o))
        table.append("trailer\n<< /Size ${offsets.size + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n")
        put(table.toString().toByteArray())
    }
}

/** One library with sync enabled and a fixed test pin (memory transport, no TLS). Swift twin `SyncLibrary`. */
class SyncLibrary(
    val name: String,
    root: File,
    val pin: Sha256Hex = Sha256Hex.digest("peer:$name".toByteArray()),
    clock: LibretaClock = LibretaClock.system,
) : AutoCloseable {
    val home = File(root, name)
    val store = LibretaStore(home, clock)
    val service = LibretaSyncService(store).also {
        it.freeSpace = SyncFixedFreeSpace(1L shl 40)
        it.enable()
    }

    val peer get() = SyncPeer(pin, service.installation(), name, SyncPlatform.ANDROID, 0)

    fun notebooks(title: String): List<Notebook> = store.syncLiveDocuments().second.filter { it.title == title }

    fun elementCount(n: Notebook) = store.pages(n.id).sumOf { store.elements(it.id).size }

    fun addStroke(n: Notebook, page: Int = 0, x: Double = 10.0) {
        val p = store.pages(n.id)[page]
        val points = (0 until 8).map { StrokePoint(x + it * 5, 20.0 + it * 3, 0.5, 10.0, 45.0, it * 8.0) }
        store.addElement(ElementContent.stroke(StrokeStyle(InkTool.BALLPOINT, "#1C1C1EFF", 1.4), points), p.id)
    }

    fun addText(n: Notebook, markdown: String, page: Int = 0) {
        store.addElement(ElementContent.Text(TextData(Rect(10.0, 80.0, 120.0, 30.0), markdown)), store.pages(n.id)[page].id)
    }

    fun grantState(other: SyncLibrary) = service.engine.grants(other.pin).lastOrNull()?.state

    override fun close() = store.close()
}

class LibretaSyncServiceTest {
    private val root: File = Files.createTempDirectory("libreta-sync-service").toFile()
    private val open = ArrayList<SyncLibrary>()

    @After fun tearDown() {
        open.forEach { it.close() }
        root.deleteRecursively()
    }

    private fun lib(name: String) = SyncLibrary(name, root).also { open += it }

    /** The service's adapter delegates trash and duplicate links to LibretaSyncReviews (integration of M26–M28). */
    @Test fun adapterDelegatesTrashToReviews() {
        val a = lib("a")
        val nb = a.store.createNotebook(title = "Papelera")
        val doc = a.service.adapter.exporter.logical(SyncDocumentKind.NOTEBOOK, nb.id)
        a.service.adapter.purge(doc)
        assertNotNull("purge of a live notebook is a no-op", a.store.notebook(nb.id))
        a.store.trashNotebook(nb.id)
        a.service.adapter.restore(doc)
        assertNull(a.store.notebook(nb.id)?.deletedAt)
        a.store.trashNotebook(nb.id)
        a.service.adapter.purge(doc)
        assertNull("purge after the retention deletes it for good", a.store.notebook(nb.id))
        assertTrue(runCatching { a.service.adapter.relink(WireUuid.random(), WireUuid.random()) }.isFailure)
    }

    private fun pair(a: SyncLibrary, b: SyncLibrary) {
        a.service.trust(b.peer)
        b.service.trust(a.peer)
    }

    data class Round(val a: SyncSessionSummary, val b: SyncSessionSummary) {
        val bytes get() = a.bytesIn + a.bytesOut
    }

    private fun run(a: SyncLibrary, b: SyncLibrary, faults: SyncFaultTransport.Faults = SyncFaultTransport.Faults()): Round = runBlocking {
        val (ta, tb) = SyncMemoryTransport.pair(a.pin, b.pin)
        coroutineScope {
            val ra = async { a.service.round(SyncFaultTransport(ta, faults), a.pin) }
            val rb = async { b.service.round(tb, b.pin) }
            Round(ra.await(), rb.await())
        }
    }

    private fun share(n: Notebook, from: SyncLibrary, to: SyncLibrary): Round {
        from.service.propose(to.pin, listOf(from.service.rootOfNotebook(n.id)))
        to.service.approve(from.pin)
        val r = run(from, to)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(SyncGrantState.ACTIVE, from.grantState(to))
        assertEquals(SyncGrantState.ACTIVE, to.grantState(from))
        return r
    }

    /**
     * RFC «Mandatory type allowlist» with the real adapter: a receiver lacking one element type refuses only the notebook
     * with such a record (UNSUPPORTED_TYPE, no partial write, no COMMITTED); after the upgrade it arrives (fix round 2).
     */
    @Test fun unsupportedElementTypeBlocksOnlyThatNotebookUntilUpgrade() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val plain = a.store.createNotebook(title = "Simple")
        a.addStroke(plain)
        val mixed = a.store.createNotebook(title = "Mixta")
        a.addStroke(mixed)
        a.store.addElement(ElementContent.Text(TextData(Rect(10.0, 80.0, 120.0, 30.0), "nuevo")), a.store.pages(mixed.id)[0].id)
        val mixedDoc = a.service.adapter.exporter.logical(SyncDocumentKind.NOTEBOOK, mixed.id)
        b.service.adapter.supportedTypes = LibretaSyncAdapter.SUPPORTED_TYPES - ElementKind.TEXT.syncTypeID

        a.service.propose(b.pin, listOf(a.service.rootOfNotebook(plain.id), a.service.rootOfNotebook(mixed.id)))
        b.service.approve(a.pin)
        val old = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, old.a.end)
        assertEquals(2, old.a.sent.size)
        assertEquals(1, old.a.sent.values.count { it == SyncReceiptOutcome.Committed })
        assertTrue(old.a.sent.toString(), SyncReceiptOutcome.Rejected(SyncErrorCode.UNSUPPORTED_TYPE) in old.a.sent.values)
        assertEquals(1, b.notebooks("Simple").single().let(b::elementCount))
        assertTrue("no partial write", b.notebooks("Mixta").isEmpty())
        assertNull("no COMMITTED", a.service.engine.acknowledgedHead(b.pin, mixedDoc))

        b.service.adapter.supportedTypes = LibretaSyncAdapter.SUPPORTED_TYPES
        val upgraded = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, upgraded.a.end)
        assertEquals(listOf(SyncReceiptOutcome.Committed), upgraded.a.sent.values.toList())
        assertEquals(2, b.elementCount(b.notebooks("Mixta").single()))
        assertEquals(0L, run(a, b).bytes)
    }

    /** A notebook with a second-generation paper is refused by an earlier build, and arrives after the update (Swift twin). */
    @Test fun newPaperBlocksOnlyThatNotebookUntilUpgrade() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val plain = a.store.createNotebook(title = "Simple")
        val paper = dev.libreta.core.PaperSpec.standard(
            dev.libreta.core.PaperTemplate.GUITAR_TAB, dev.libreta.core.PaperColor.YELLOW, dev.libreta.core.PaperSize.LETTER,
        )
        val tab = a.store.createNotebook(title = "Guitarra", paper = paper)
        b.service.adapter.supportedTypes = LibretaSyncAdapter.SUPPORTED_TYPES.filterNot { it.endsWith(".v2") }
        a.service.propose(b.pin, listOf(a.service.rootOfNotebook(plain.id), a.service.rootOfNotebook(tab.id)))
        b.service.approve(a.pin)
        val old = run(a, b)
        assertTrue(old.a.sent.toString(), SyncReceiptOutcome.Rejected(SyncErrorCode.UNSUPPORTED_TYPE) in old.a.sent.values)
        assertEquals(1, b.notebooks("Simple").size)
        assertTrue(b.notebooks("Guitarra").isEmpty())
        b.service.adapter.supportedTypes = LibretaSyncAdapter.SUPPORTED_TYPES
        run(a, b)
        val received = b.notebooks("Guitarra").single()
        assertEquals(paper, received.defaultPaper)
        assertEquals(listOf(paper), b.store.pages(received.id).map { it.paper })
        // The file format marks it too.
        assertTrue(String(b.store.exportNotebook(received.id)).endsWith("\"version\":3}"))
        assertEquals(0L, run(a, b).bytes)
    }

    /**
     * The app's subtree-deletion warning (SyncServices.isSynced on Android) resolves a local folder through the
     * adapter's mapping: a granted folder and its notebooks map to documents in the synchronized scope, and an id never
     * captured has no wire ID (none is allocated by asking).
     */
    @Test fun grantedFolderMapsToASynchronizedDocument() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val f = a.store.createFolder("Compartida")
        val inside = a.store.createNotebook(title = "Dentro", folderId = f.id)
        val other = a.store.createFolder("Privada")
        a.service.propose(b.pin, listOf(a.service.rootOfFolder(f.id)))
        b.service.approve(a.pin)
        run(a, b)
        val scope = a.service.scopeDocuments()
        val folderId = a.service.adapter.wireId(f.id)
        assertNotNull(folderId)
        assertTrue(folderId in scope)
        assertTrue(a.service.adapter.wireId(inside.id) in scope)
        assertNotEquals("logical IDs are not the local ones", WireUuid.parse(f.id), folderId)
        assertFalse(a.service.adapter.wireId(other.id)?.let { it in scope } ?: false)
        assertNull(a.service.adapter.wireId("0000000000000000"))
        val fb = b.store.allFolders().single { it.title == "Compartida" }
        assertTrue("the receiver maps it too", b.service.adapter.wireId(fb.id) in b.service.scopeDocuments())
    }

    private fun liveKeys(lib: SyncLibrary, n: Notebook) = lib.store.pages(n.id).map { it.sortKey }

    /**
     * A page key reused after a purge on one device, while the peer still holds that page in its Papelera: restoring it
     * re-keys it after the live page that took its key, and a notebook with two live pages sharing a key (an older
     * build) is still accepted, so edits keep syncing. Twin of Swift `testRestoredPageWhoseKeyWasReusedKeepsSyncing`.
     */
    @Test fun restoredPageWhoseKeyWasReusedKeepsSyncing() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val n = a.store.createNotebook(title = "Claves")
        val p = a.store.addPage(n.id)
        share(n, a, b)
        val nb = b.notebooks("Claves").first()

        a.store.deletePages(listOf(p.id))
        run(a, b)
        val pb = b.store.trash().pages.first { it.sortKey == p.sortKey }
        a.store.deletePagesForever(listOf(p.id))
        val q = a.store.addPage(n.id)
        assertEquals("the purged page's key is reused", p.sortKey, q.sortKey)
        run(a, b)
        b.store.restorePages(listOf(pb.id))
        val keysB = liveKeys(b, nb)
        assertEquals(3, keysB.size)
        assertEquals("the restored page is re-keyed after the one that took its key", 3, keysB.toSet().size)
        val r = run(b, a)
        assertEquals(listOf(SyncReceiptOutcome.Committed), r.a.sent.values.toList() + r.b.sent.values.toList())
        assertEquals(keysB, liveKeys(a, n))

        // Two live pages with the same key (written by an older build): the revision is accepted and edits keep coming.
        val pages = b.store.pages(nb.id)
        b.store.db.run("UPDATE pages SET sort_key = ? WHERE id = ?", pages[2].sortKey, pages[1].id)
        b.addStroke(nb)
        val dup = run(b, a)
        assertEquals("B is the initiator: ${dup.a.sent}", listOf(SyncReceiptOutcome.Committed), dup.a.sent.values.toList())
        assertEquals(1, a.elementCount(n))
        b.addStroke(nb, x = 60.0)
        assertEquals(listOf(SyncReceiptOutcome.Committed), run(b, a).a.sent.values.toList())
        assertEquals(2, a.elementCount(n))
    }

    private fun headRecords(lib: SyncLibrary, doc: WireUuid): Set<Sha256Hex> {
        val rows = LibretaSyncSql(lib.store).query(
            """
            SELECT m.bytes AS bytes FROM mochila_sync_heads h JOIN mochila_sync_revisions r ON r.doc = h.doc AND r.rev = h.rev
            JOIN mochila_sync_manifests m ON m.digest = r.digest WHERE h.doc = ?
            """.trimIndent(),
            listOf(SyncSqlValue.Text(doc.value)),
        )
        return SyncManifestCodec.decode(rows.first().blob("bytes")!!, null).records.map { it.hash }.toSet()
    }

    /** Purging a trashed notebook also deletes its record payloads; live documents keep theirs (fix round 2). */
    @Test fun purgeCollectsTheDocumentsRecordPayloads() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val gone = a.store.createNotebook(title = "Se va")
        a.addStroke(gone)
        val kept = a.store.createNotebook(title = "Se queda")
        a.addStroke(kept, x = 40.0)
        a.service.propose(b.pin, listOf(a.service.rootOfNotebook(gone.id), a.service.rootOfNotebook(kept.id)))
        b.service.approve(a.pin)
        assertEquals(SyncSessionSummary.End.Done, run(a, b).b.end)
        val goneDoc = a.service.adapter.exporter.logical(SyncDocumentKind.NOTEBOOK, gone.id)
        val keptDoc = a.service.adapter.exporter.logical(SyncDocumentKind.NOTEBOOK, kept.id)
        val goneRecords = headRecords(b, goneDoc)
        val keptRecords = headRecords(b, keptDoc)
        val only = goneRecords - keptRecords
        assertTrue(only.isNotEmpty())
        for (h in goneRecords + keptRecords) assertTrue(b.service.adapter.holds(h))

        a.store.trashNotebook(gone.id)
        assertEquals(SyncSessionSummary.End.Done, run(a, b).b.end)
        val local = b.service.adapter.exporter.native(goneDoc)!!.second
        assertNotNull(b.store.notebook(local)?.deletedAt)
        b.service.adapter.purge(goneDoc)
        assertNull(b.store.notebook(local))
        for (h in only) assertFalse("purged content does not survive in libreta_sync_objects", b.service.adapter.holds(h))
        for (h in keptRecords) assertTrue("a live document keeps its payloads", b.service.adapter.holds(h))
        assertEquals(0L, run(a, b).bytes)
    }

    @Test fun differentLibrariesRevokedFromEitherEnd() {
        for (revokeOnOwner in listOf(true, false)) {
            val a = lib("a-$revokeOnOwner")
            val b = lib("b-$revokeOnOwner")
            pair(a, b)
            val folderA = a.store.createFolder("Clases")
            val x = a.store.createNotebook(title = "Apuntes", folderId = folderA.id)
            a.addStroke(x)
            val unrelated = a.store.createNotebook(title = "Privada")
            val sameTitle = b.store.createNotebook(title = "Apuntes")
            b.addStroke(sameTitle, x = 200.0)

            assertTrue(share(x, a, b).bytes > 0)
            val copies = b.notebooks("Apuntes")
            assertEquals("same-title notebooks stay independent", 2, copies.size)
            val copy = copies.first { it.id != sameTitle.id }
            assertEquals(1, b.elementCount(copy))
            assertEquals(1, b.elementCount(sameTitle))
            assertTrue(b.notebooks("Privada").isEmpty())

            b.addStroke(copy, x = 60.0)
            assertEquals(SyncSessionSummary.End.Done, run(b, a).a.end)
            assertEquals(2, a.elementCount(x))
            assertEquals(1, a.notebooks("Apuntes").size)
            assertEquals(folderA.id, a.store.notebook(x.id)?.folderId)
            assertTrue(a.store.notebook(unrelated.id) != null)

            val again = run(a, b)
            assertEquals(0L, again.bytes)
            assertTrue(again.a.sent.isEmpty() && again.a.received.isEmpty())

            (if (revokeOnOwner) a else b).service.revoke((if (revokeOnOwner) b else a).pin)
            assertEquals(0L, run(a, b).bytes)
            assertEquals(SyncGrantState.REVOKED, a.grantState(b))
            assertEquals(SyncGrantState.REVOKED, b.grantState(a))
            b.addStroke(copy, x = 120.0)
            a.addStroke(x, x = 160.0)
            assertEquals(0L, run(b, a).bytes)
            assertEquals(3, a.elementCount(x))
            assertEquals(3, b.elementCount(copy))
        }
    }

    @Test fun interruptedTransferResumesWithoutDuplicates() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val pdf = LargePdf.make(3_000_000)
        val n = a.store.importPdf(pdf, "clase.pdf").notebook
        a.service.propose(b.pin, listOf(a.service.rootOfNotebook(n.id)))
        b.service.approve(a.pin)
        val cut = run(a, b, SyncFaultTransport.Faults(closeBeforeBinary = 6))
        assertNotEquals(SyncSessionSummary.End.Done, cut.b.end)
        val pending = b.service.engine.allPendingTransfers()
        assertTrue(pending.sumOf { it.received } > 0)
        assertTrue(b.notebooks(n.title).isEmpty())

        val resumed = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, resumed.b.end)
        assertTrue("resumed from the prefix", resumed.b.bytesIn < pdf.size)
        assertTrue(cut.b.bytesIn + resumed.b.bytesIn <= pdf.size + 64 * 1024)
        assertEquals(1, b.notebooks(n.title).size)
        assertTrue(b.service.engine.allPendingTransfers().isEmpty())
        val bg = b.store.pages(b.notebooks(n.title)[0].id)[0].background as PageBackground.Pdf
        assertTrue(b.store.assetData(bg.assetId).contentEquals(pdf))
    }

    @Test fun penStrokeOnLargePdfTransfersOnlyRecords() {
        val size = System.getenv("LIBRETA_SYNC_PDF_BYTES")?.toIntOrNull() ?: 20_000_000
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val n = a.store.importPdf(LargePdf.make(size), "libro.pdf").notebook
        val first = share(n, a, b)
        assertTrue(first.b.bytesIn >= size - 1024)
        a.addStroke(n)
        val stroke = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, stroke.b.end)
        assertTrue("only records: ${stroke.b.bytesIn}", stroke.b.bytesIn in 1 until 64 * 1024)
        assertEquals(1, b.elementCount(b.notebooks(n.title)[0]))
    }

    @Test fun multiHopConvergesWithoutLoops() {
        val a = lib("a")
        val b = lib("b")
        val c = lib("c")
        pair(a, b); pair(b, c); pair(c, a)
        val x = a.store.createNotebook(title = "Viaje")
        a.addStroke(x)
        share(x, a, b)
        val onB = b.notebooks("Viaje").single()
        share(onB, b, c)
        val onC = c.notebooks("Viaje").single()
        assertEquals(0L, share(onC, c, a).bytes)
        c.addStroke(onC, x = 80.0)
        run(c, a)
        assertEquals(2, a.elementCount(x))
        run(a, b)
        assertEquals(2, b.elementCount(onB))
        assertEquals(0L, run(b, c).bytes)
        for ((p, q) in listOf(a to b, b to c, c to a, b to a)) assertEquals("${p.name}-${q.name}", 0L, run(p, q).bytes)
        for (l in listOf(a, b, c)) assertEquals(2, l.elementCount(l.notebooks("Viaje").single()))
    }

    /**
     * Security review round 2: export discloses only active scopes. A folder merely proposed to peer C stays hidden
     * from peer B; once the folder grant with C is active, its ID becomes visible to every export (accepted exception
     * in REVIEW.md: one revision serves all peers). Twin of the Swift test.
     */
    @Test fun aFolderProposedToAnotherPeerIsNotDisclosed() {
        val a = lib("a")
        val b = lib("b")
        val c = lib("c")
        pair(a, b)
        pair(a, c)
        val folder = a.store.createFolder(title = "Solo C")
        val nb = a.store.createNotebook(title = "Compartido", folderId = folder.id)
        val folderId = a.service.adapter.exporter.logical(SyncDocumentKind.FOLDER, folder.id)
        a.service.propose(c.pin, listOf(a.service.rootOfFolder(folder.id)))
        assertFalse("a proposed grant discloses nothing", folderId in a.service.scopeDocuments())
        share(nb, a, b)
        assertEquals(1, b.notebooks("Compartido").size)
        assertEquals("B never learns the folder proposed to C", 0, b.store.syncLiveDocuments().first.size)
        c.service.approve(a.pin)
        val r = run(a, c)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncGrantState.ACTIVE, a.grantState(c))
        assertTrue("pinned: an active grant's IDs are visible to all exports", folderId in a.service.scopeDocuments())
        assertEquals(listOf("Solo C"), c.store.syncLiveDocuments().first.map { it.title })
        assertEquals("the activation round re-exports under the new scope", 1, c.notebooks("Compartido").size)
    }

    @Test fun statusForgetAndPlainLibraries() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        a.service.approve(b.pin)
        assertTrue(a.service.status().peers.single().approvalPending)
        a.service.forget(b.pin)
        assertTrue(a.service.status().peers.isEmpty())
        LibretaStore(File(root, "plain")).use { plain ->
            assertTrue(!LibretaSyncService(plain).isEnabled)
            assertNull(plain.db.queryOne("SELECT name FROM sqlite_master WHERE name LIKE 'mochila_sync_%'"))
        }
    }
}
