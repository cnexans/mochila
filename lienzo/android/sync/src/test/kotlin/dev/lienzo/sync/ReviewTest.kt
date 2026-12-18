package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.ItemContent
import dev.lienzo.core.ItemKind
import dev.lienzo.core.Json
import dev.lienzo.core.JsonValue
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.NewItem
import dev.lienzo.core.addItem
import dev.lienzo.core.connect
import dev.lienzo.core.createBoard
import dev.lienzo.core.deleteBoard
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncDerivedId
import dev.mochila.sync.SyncDuplicates
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncPlanMode
import dev.mochila.sync.SyncProtocolId
import dev.mochila.sync.SyncReceiptOutcome
import dev.mochila.sync.SyncReconcileAction
import dev.mochila.sync.SyncReconciler
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncReviewLedger
import dev.mochila.sync.SyncReviewReason
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncRevisionGraph
import dev.mochila.sync.SyncRevisionRecord
import dev.mochila.sync.SyncRevisionRef
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncStoredRevision
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.Base64

/** One device: a library, its adapter and the engine store on the same connection (twin of ReviewDevice). */
class ReviewDevice(val name: String, val home: File = Files.createTempDirectory("lienzo-review-$name-").toFile()) : AutoCloseable {
    val store = LienzoStore(home).also { it.postsNotifications = false }
    val adapter = LienzoSyncAdapter(store).also { it.enable() }
    val sync = SqlSyncStore(LienzoSyncSql(store)).also { it.enable() }
    val pin get() = Sha256Hex.digest("pin:$name".toByteArray(Charsets.UTF_8))
    val ledger get() = SyncReviewLedger(sync, adapter)
    val everything get() = SyncVisibility(adapter.roots().map { it.id }.toSet())

    /** A process restart over the same files. */
    fun restart(): ReviewDevice {
        store.close()
        return ReviewDevice(name, home)
    }

    fun commit(doc: WireUuid): SyncExportedRevision {
        val parents = sync.heads(doc).map { it.rev }
        return adapter.export(doc, WireUuid.random(), parents, sync.installation(), everything).also { record(it) }
    }

    fun record(r: SyncExportedRevision) {
        val m = r.manifest
        sync.transaction {
            sync.saveManifest(r.manifestBytes, r.digest)
            sync.saveRevision(SyncStoredRevision(m.doc, m.rev, m.parents, r.digest, m.kind, m.author))
            sync.setHead(m.doc, m.rev)
        }
    }

    fun staged(manifestBytes: ByteArray, payloads: Collection<ByteArray>, peer: Sha256Hex): SyncStagedRevision {
        val staging = LienzoMemoryStaging(File(home, ".staging/${java.util.UUID.randomUUID()}"))
        staging.add(manifestBytes)
        for (d in payloads) staging.add(d)
        return SyncStagedRevision(SyncManifestCodec.decode(manifestBytes, SyncProtocolId(1, "lienzo", 1)), Sha256Hex.digest(manifestBytes), peer, staging)
    }

    fun staged(r: SyncExportedRevision, source: ReviewDevice): SyncStagedRevision =
        staged(r.manifestBytes, r.records.values + r.manifest.records.flatMap { it.assets }.map { source.adapter.readObject(it.hash, 0, it.bytes.toInt()) }, source.pin)

    fun receive(r: SyncExportedRevision, source: ReviewDevice) {
        val s = staged(r, source)
        sync.transaction {
            adapter.apply(s, null)
            record(r)
        }
    }

    fun storeReview(staged: SyncStagedRevision) = run {
        val m = staged.manifest
        val local = sync.heads(m.doc).first()
        ledger.open(m.doc, local.rev, m.rev, staged.peer)
        val plan = SyncMessage.Plan(
            SyncDerivedId.uuid("plan:${m.rev}"), m.doc, null, m.rev, SyncDerivedId.uuid("epoch:1"), staged.digest,
            staged.staging.data(staged.digest).size.toLong(), m.requiredTypes, SyncPlanMode.REVIEW,
        )
        ledger.storeRemoteInput(plan, staged)
    }

    fun board(doc: WireUuid) = adapter.ids.local(LienzoSyncIds.Kind.BOARD, doc)?.let { store.board(it) }
    fun texts(doc: WireUuid): Set<String> =
        board(doc)?.let { b -> store.items(b.id).mapNotNull { it.content.text ?: it.content.title }.toSet() } ?: emptySet()

    override fun close() {
        store.close()
        home.deleteRecursively()
    }
}

/** Twin of ReviewTests.swift, plus the Swift CLI interop across restarts (lienzo.cli). */
class ReviewTest {
    private val devices = mutableListOf<ReviewDevice>()

    @After
    fun tearDown() {
        devices.forEach { runCatching { it.close() } }
    }

    private fun device(name: String) = ReviewDevice(name).also { devices += it }

    /** «Plan» under «Proyectos»: a column with two cards, a loose card and two connections. Returns the board ID. */
    private fun seedPlan(d: ReviewDevice): String {
        var planId = ""
        d.store.write(Actor.USER) { w ->
            val parent = w.createBoard("Proyectos")
            planId = w.createBoard("Plan", parent.board.id).board.id
            val column = w.addItem(planId, NewItem.column("Hacer"))
            val one = w.addItem(planId, NewItem(ItemKind.NOTE, ItemContent(text = "uno"), columnId = column.id))
            w.addItem(planId, NewItem(ItemKind.NOTE, ItemContent(text = "dos"), columnId = column.id))
            val loose = w.addItem(planId, NewItem.note("suelta"))
            w.connect(one.id, loose.id)
            w.connect(column.id, loose.id)
        }
        return planId
    }

    private data class Conflict(val a: ReviewDevice, val b: ReviewDevice, val doc: WireUuid, val ra: SyncExportedRevision, val rb: SyncExportedRevision)

    private fun conflict(): Conflict {
        val a = device("a")
        val b = device("b")
        val doc = a.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, seedPlan(a))
        b.receive(a.commit(doc), a)
        val aBoard = a.board(doc)!!.id
        val bBoard = b.board(doc)!!.id
        a.store.write(Actor.USER) { it.addItem(aBoard, NewItem.note("solo A")) }
        b.store.write(Actor.USER) { it.addItem(bBoard, NewItem.note("solo B")) }
        val ra = a.commit(doc)
        val rb = b.commit(doc)
        assertEquals(SyncReceiptOutcome.Stored, a.storeReview(a.staged(rb, b)).outcome)
        assertEquals(ra.manifest.rev, a.sync.heads(doc).first().rev)
        assertTrue("solo B" !in a.texts(doc))
        return Conflict(a, b, doc, ra, rb)
    }

    @Test
    fun offlineReviewSurvivesRestartAndKeepBothGivesValidSeparateBoards() {
        val c = conflict()
        devices.remove(c.a)
        val a = c.a.restart().also { devices += it }
        val review = a.ledger.pending().single()
        assertEquals(SyncReviewRecord.State.READY, review.state)
        val preview = a.adapter.reviewPreview(review)
        assertEquals("Plan", preview.title)
        // Fix round 2: same counts, so each card names a text only its version has, and the local one its edit time.
        assertEquals("5 tarjetas, 2 conexiones · «solo A»", preview.localSummary)
        assertEquals("5 tarjetas, 2 conexiones · «solo B»", preview.remoteSummary)
        assertNotNull(preview.localEditedAtMillis)
        assertNull(preview.remoteEditedAtMillis)

        val before = a.store.boards().size
        val resolution = a.ledger.resolve(review.id, SyncReviewChoice.KEEP_BOTH, a.everything)
        assertEquals(listOf(c.ra.manifest.rev, c.rb.manifest.rev).sorted(), resolution.revision.parents)
        val fork = resolution.fork!!
        assertTrue(a.adapter.reviews.pinnedHashes().isEmpty())
        assertEquals(setOf("Hacer", "uno", "dos", "suelta", "solo A"), a.texts(c.doc))
        assertEquals(setOf("Hacer", "uno", "dos", "suelta", "solo B"), a.texts(fork.doc))
        val original = a.board(c.doc)!!
        val forked = a.board(fork.doc)!!
        assertNotEquals(original.id, forked.id)
        assertEquals(original.parentId, forked.parentId)
        val cards = a.store.items(original.parentId!!).filter { it.kind == ItemKind.BOARD }.mapNotNull { it.content.linkedBoardId }.toSet()
        assertEquals(setOf(original.id, forked.id), cards)
        val oItems = a.store.items(original.id)
        val fItems = a.store.items(forked.id)
        assertTrue(oItems.map { it.id }.intersect(fItems.map { it.id }.toSet()).isEmpty())
        val column = fItems.single { it.kind == ItemKind.COLUMN }
        assertEquals(2, fItems.count { it.parentItemId == column.id })
        val fConnections = a.store.connections(forked.id)
        assertEquals(2, fConnections.size)
        assertTrue(fConnections.all { c2 -> fItems.any { it.id == c2.fromId } && fItems.any { it.id == c2.toId } })

        val third = device("c")
        val forkExport = a.adapter.export(fork.doc, fork.rev, emptyList(), a.sync.installation(), a.everything)
        assertEquals(fork.digest, forkExport.digest)
        third.receive(forkExport, a)
        assertEquals(a.texts(fork.doc), third.texts(fork.doc))

        assertEquals(resolution, a.ledger.resolve(review.id, SyncReviewChoice.KEEP_BOTH, a.everything))
        assertEquals(before + 1, a.store.boards().size)
    }

    @Test
    fun keepRemoteAndKeepLocal() {
        val c = conflict()
        val review = c.a.ledger.pending().single()
        assertNull(c.a.ledger.resolve(review.id, SyncReviewChoice.KEEP_REMOTE, c.a.everything).fork)
        assertEquals(c.b.texts(c.doc), c.a.texts(c.doc))

        val c2 = conflict()
        val before = c2.a.texts(c2.doc)
        c2.a.ledger.resolve(c2.a.ledger.pending().single().id, SyncReviewChoice.KEEP_LOCAL, c2.a.everything)
        assertEquals(before, c2.a.texts(c2.doc))
    }

    @Test
    fun keepBothRefusedForARemoteDeletion() {
        val a = device("a")
        val b = device("b")
        var id = ""
        a.store.write(Actor.USER) { w -> id = w.createBoard("Solo").board.id; w.addItem(id, NewItem.note("x")) }
        val doc = a.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, id)
        b.receive(a.commit(doc), a)
        a.store.write(Actor.USER) { it.addItem(id, NewItem.note("y")) }
        a.commit(doc)
        val bLocal = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, doc)!!
        b.store.write(Actor.USER) { it.deleteBoard(bLocal) }
        val rb = b.commit(doc)
        assertEquals(SyncHeadKind.DELETE, rb.manifest.kind)
        a.storeReview(a.staged(rb, b))
        val review = a.ledger.pending().single()
        assertEquals("Eliminado en el otro dispositivo", a.adapter.reviewPreview(review).remoteSummary)
        try {
            a.ledger.resolve(review.id, SyncReviewChoice.KEEP_BOTH, a.everything)
            fail("keep both of a deletion")
        } catch (_: Exception) {
        }
        assertEquals(SyncReviewRecord.State.READY, a.ledger.pending().single().state)
        a.ledger.resolve(review.id, SyncReviewChoice.KEEP_REMOTE, a.everything)
        assertNull(a.board(doc))
    }

    @Test
    fun existingLibrariesPreviewDuplicatesAndNeverMergeSilently() {
        val a = device("a")
        val b = device("b")
        var aIdeas = ""
        var bIdeas = ""
        a.store.write(Actor.USER) { w -> aIdeas = w.createBoard("Ideas").board.id; w.addItem(aIdeas, NewItem.note("idea A")); w.createBoard("Compras") }
        b.store.write(Actor.USER) { w -> bIdeas = w.createBoard(" ideas ").board.id; w.addItem(bIdeas, NewItem.note("idea B")); w.createBoard("Viajes") }
        val remoteRoots = b.adapter.roots().map { SyncMessage.RootEntry(it.id, it.kind, it.title) }
        val aDoc = a.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, aIdeas)
        val bDoc = b.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, bIdeas)
        assertEquals(listOf(listOf(aDoc, bDoc)), SyncDuplicates.suspected(a.adapter.roots(), remoteRoots).map { listOf(it.local, it.remote) })

        for (root in b.adapter.roots()) if (root.kind != dev.mochila.sync.SyncRootKind.LIBRARY) a.receive(b.commit(root.id), b)
        assertEquals(setOf("Ideas", "Compras", "ideas", "Viajes"), a.store.boards().map { it.title }.toSet())
        assertEquals(setOf("idea A"), a.texts(aDoc))
        assertEquals(setOf("idea B"), a.texts(bDoc))

        val c = device("c")
        val d = device("d")
        var cIdeas = ""
        var dIdeas = ""
        c.store.write(Actor.USER) { w -> cIdeas = w.createBoard("Ideas").board.id; w.addItem(cIdeas, NewItem.note("idea C")) }
        d.store.write(Actor.USER) { w -> dIdeas = w.createBoard("Ideas").board.id; w.addItem(dIdeas, NewItem.note("idea D")) }
        val cDoc = c.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, cIdeas)
        val dDoc = d.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, dIdeas)
        c.commit(cDoc)
        val rd = d.commit(dDoc)
        val candidate = SyncDuplicates.suspected(c.adapter.roots(), d.adapter.roots().map { SyncMessage.RootEntry(it.id, it.kind, it.title) }).first()
        val linked = SyncDuplicates.link(candidate, c.sync, c.adapter)
        assertEquals(cIdeas, c.adapter.ids.local(LienzoSyncIds.Kind.BOARD, dDoc))
        assertNull(c.adapter.ids.local(LienzoSyncIds.Kind.BOARD, cDoc))
        val relation = SyncRevisionGraph.classify(
            SyncRevisionRef(linked.rev, linked.digest), SyncRevisionRef(rd.manifest.rev, rd.digest),
            listOf(linked.record, SyncRevisionRecord(rd.manifest.rev, emptyList(), rd.digest)),
        )
        assertEquals(
            SyncReconcileAction.Review(SyncReviewReason.UNKNOWN_BASE),
            SyncReconciler.decide(relation, SyncHeadKind.UPDATE, SyncHeadKind.UPDATE, null),
        )
        c.storeReview(c.staged(rd, d))
        assertEquals(setOf("idea C"), c.texts(dDoc))
        assertEquals(listOf(dDoc), c.ledger.pending().map { it.doc })
    }

    // MARK: Swift CLI interop (make sync-interop): offline conflict across restarts, both directions.

    private fun docJson(r: SyncExportedRevision, source: ReviewDevice): ByteArray {
        val b64 = Base64.getEncoder()
        fun entry(hash: String, data: ByteArray) = JsonValue.Obj(mapOf("hash" to JsonValue.Str(hash), "data" to JsonValue.Str(b64.encodeToString(data))))
        val assets = r.manifest.records.flatMap { it.assets }.distinctBy { it.hash }
            .map { entry(it.hash.value, source.adapter.readObject(it.hash, 0, it.bytes.toInt())) }
        return Json.encode(
            JsonValue.Obj(
                mapOf(
                    "digest" to JsonValue.Str(r.digest.value),
                    "manifest" to JsonValue.Str(b64.encodeToString(r.manifestBytes)),
                    "records" to JsonValue.Arr(r.records.map { (h, d) -> entry(h.value, d) }),
                    "assets" to JsonValue.Arr(assets),
                ),
            ),
        ).toByteArray(Charsets.UTF_8)
    }

    private fun stagedFromCli(json: JsonValue, into: ReviewDevice, peer: Sha256Hex): SyncStagedRevision {
        val d = Base64.getDecoder()
        val payloads = ((json["records"] as JsonValue.Arr).items + (json["assets"] as JsonValue.Arr).items).map { d.decode(it["data"]!!.stringValue) }
        return into.staged(d.decode(json["manifest"]!!.stringValue), payloads, peer)
    }

    private fun cli(home: File, vararg args: String, stdin: ByteArray? = null) = SyncFixtures.runCli(home, *args, stdin = stdin)

    @Test
    fun offlineConflictAcrossRestartWithSwiftCli() {
        assumeTrue("LIENZO_CLI not set", SyncFixtures.cli != null)
        val swift = Files.createTempDirectory("lienzo-review-swift-").toFile()
        try {
            var k = device("k")
            val doc = k.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, seedPlan(k))
            val r0 = k.commit(doc)
            val swiftPin = Sha256Hex("5".repeat(64))
            cli(swift, "sync", "receive", "--peer", k.pin.value, stdin = docJson(r0, k))

            // Both edit offline.
            val kBoard = k.board(doc)!!.id
            k.store.write(Actor.USER) { it.addItem(kBoard, NewItem.note("solo Kotlin")) }
            val rk = k.commit(doc)
            cli(swift, "add", "note", "Plan", "solo Swift")
            val rs = Json.parse(cli(swift, "sync", "commit", "--doc", doc.value))

            // Kotlin stores Swift's version, restarts and keeps both.
            assertEquals(SyncReceiptOutcome.Stored, k.storeReview(stagedFromCli(rs, k, swiftPin)).outcome)
            devices.remove(k)
            k = k.restart().also { devices += it }
            val review = k.ledger.pending().single()
            assertEquals(SyncReviewRecord.State.READY, review.state)
            val resolution = k.ledger.resolve(review.id, SyncReviewChoice.KEEP_BOTH, k.everything)
            val fork = resolution.fork!!
            assertTrue("solo Kotlin" in k.texts(doc) && "solo Swift" !in k.texts(doc))
            assertTrue("solo Swift" in k.texts(fork.doc) && "solo Kotlin" !in k.texts(fork.doc))

            // Swift stores Kotlin's version; every command is a fresh process (restart), then it keeps both too.
            val stored = Json.parse(cli(swift, "sync", "store-review", "--peer", k.pin.value, stdin = docJson(rk, k)))
            assertEquals("stored", stored["outcome"]!!.stringValue)
            val listed = Json.parse(cli(swift, "sync", "reviews").trim())
            assertEquals("ready", listed["state"]!!.stringValue)
            assertEquals("Plan", listed["title"]!!.stringValue)
            val reviewId = listed["review"]!!.stringValue!!
            val resolved = Json.parse(cli(swift, "sync", "resolve", "--review", reviewId, "--choice", "keep-both"))
            val again = Json.parse(cli(swift, "sync", "resolve", "--review", reviewId, "--choice", "keep-both"))
            assertEquals(resolved, again)
            val swiftFork = WireUuid.parse(resolved["fork"]!!.stringValue!!)!!
            assertEquals(2, (resolved["parents"] as JsonValue.Arr).items.size)

            // Swift's fork arrives in Kotlin as its own board holding Kotlin's edit; nothing merged.
            val forkJson = Json.parse(cli(swift, "sync", "export-doc", "--doc", swiftFork.value, "--rev", resolved["forkRev"]!!.stringValue!!))
            val third = device("third")
            third.sync.transaction { third.adapter.apply(stagedFromCli(forkJson, third, swiftPin), null) }
            assertTrue("solo Kotlin" in third.texts(swiftFork) && "solo Swift" !in third.texts(swiftFork))
            val boards = Json.parse(cli(swift, "boards", "--format", "json")) as JsonValue.Arr
            assertEquals(2, boards.items.count { it["title"]!!.stringValue == "Plan" })
        } finally {
            swift.deleteRecursively()
        }
    }

    @Test
    fun duplicatePreviewWithSwiftCli() {
        assumeTrue("LIENZO_CLI not set", SyncFixtures.cli != null)
        val swift = Files.createTempDirectory("lienzo-dup-swift-").toFile()
        try {
            val k = device("k")
            k.store.write(Actor.USER) { w -> w.createBoard("Ideas"); w.createBoard("Compras") }
            cli(swift, "board", "new", "ideas")
            cli(swift, "board", "new", "Viajes")
            val roots = JsonValue.Arr(k.adapter.roots().map {
                JsonValue.Obj(mapOf("id" to JsonValue.Str(it.id.value), "kind" to JsonValue.Str(it.kind.wire), "title" to JsonValue.Str(it.title)))
            })
            val found = Json.parse(cli(swift, "sync", "duplicates", stdin = Json.encode(roots).toByteArray())) as JsonValue.Arr
            assertEquals(1, found.items.size)
            assertEquals("ideas", found.items[0]["localTitle"]!!.stringValue)
            assertEquals("Ideas", found.items[0]["remoteTitle"]!!.stringValue)
            // Preview only: the Swift library still has its own two boards.
            val boards = Json.parse(cli(swift, "boards", "--format", "json")) as JsonValue.Arr
            assertEquals(setOf("ideas", "Viajes"), boards.items.map { it["title"]!!.stringValue }.toSet())
        } finally {
            swift.deleteRecursively()
        }
    }
}
