package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.moveBoard
import dev.lienzo.core.ItemContent
import dev.lienzo.core.createBoard
import dev.lienzo.core.ItemPatch
import dev.lienzo.core.editItem
import dev.lienzo.core.ItemKind
import dev.lienzo.core.Json
import dev.lienzo.core.JsonValue
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.NewItem
import dev.lienzo.core.addItem
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncFixedFreeSpace
import dev.mochila.sync.SyncFrame
import dev.mochila.sync.SyncFrameKind
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncMessageCodec
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncPlanDirection
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncReceiptOutcome
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.SyncTransport
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import dev.mochila.sync.net.SyncFileKeyStorage
import dev.mochila.sync.net.SyncKeyStorageIdentityProvider
import dev.mochila.sync.net.SyncTlsConnector
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import java.io.BufferedReader
import java.io.File
import java.nio.file.Files
import java.util.concurrent.TimeUnit

/**
 * M20 vertical slice between the Swift CLI and the Kotlin engine over TLS 1.3 on 127.0.0.1 (make sync-interop): real
 * keys, pins, selection approval, transfer, apply and revoke, in both directions. The Swift side is `lienzo sync
 * identity|trust|propose|serve|connect|revoke|export-doc` on its own library (LIENZO_CLI); the Kotlin side is
 * [LienzoSyncService] with [SyncTlsConnector].
 */
class SyncInteropTest {
    private val rev = WireUuid("11111111-1111-4111-8111-111111111111")
    private val author = WireUuid("22222222-2222-4222-8222-222222222222")
    private lateinit var swiftHome: File
    private lateinit var kotlin: SyncDevice
    private lateinit var identity: SyncLocalIdentity
    private val hooks = LienzoSyncAutoHooks(approve = true)
    private var doc = WireUuid("00000000-0000-0000-0000-000000000000")
    private var child = doc
    private var swiftPin = Sha256Hex("00".repeat(32))

    @Before
    fun open() {
        assumeTrue("LIENZO_CLI not set", SyncFixtures.cli != null)
        // The Swift library holds the fixture board (column, connection, child board, ref to a hidden board, image).
        swiftHome = Files.createTempDirectory("lienzo-interop-swift-").toFile()
        LienzoStore(swiftHome).use { store ->
            store.postsNotifications = false
            val adapter = LienzoSyncAdapter(store).also { it.enable() }
            val fixture = SyncFixtures.load("board.json")
            SyncFixtures.seed(fixture, store, adapter.ids)
            val args = SyncFixtures.exportArgs(fixture)
            doc = args.doc
            child = args.visible.first { it != doc }
        }
        kotlin = SyncDevice("kotlin")
        identity = SyncKeyStorageIdentityProvider(SyncFileKeyStorage(File(kotlin.home, ".sync/identity"))).loadOrCreate("lienzo")
        swiftPin = Sha256Hex(cli("sync", "identity")["pin"]!!.stringValue!!)
        kotlin.service.trust(swiftPin, "swift", SyncPlatform.MAC)
        cli("sync", "trust", "--pin", identity.pin.value, "--name", "kotlin")
    }

    @After
    fun close() {
        if (::kotlin.isInitialized) kotlin.close()
        if (::swiftHome.isInitialized) swiftHome.deleteRecursively()
    }

    private fun cli(vararg args: String): JsonValue = Json.parse(SyncFixtures.runCli(swiftHome, *args).lines().first { it.isNotBlank() })

    private fun swiftDigest(d: WireUuid): String =
        cli("sync", "export-doc", "--doc", d.value, "--rev", rev.value, "--author", author.value, "--visible", doc.value, "--visible", child.value)["digest"]!!.stringValue!!

    private fun kotlinDigest(d: WireUuid): String =
        kotlin.service.adapter.export(d, rev, emptyList(), author, SyncVisibility(setOf(doc, child))).digest.value

    /** Swift serves one session; Kotlin connects. Returns Kotlin's summary and the Swift CLI's session line. */
    private fun kotlinConnects(vararg extra: String): Pair<SyncSessionSummary, JsonValue> = kotlinConnects(null, *extra)

    /**
     * As above; [interruptAfterCommits] cuts the TLS connection right after Kotlin sent that many COMMITTED receipts (a
     * dropped connection mid-session; the Swift serve process then ends its session). The Swift line is then not read.
     */
    private fun kotlinConnects(interruptAfterCommits: Int?, vararg extra: String): Pair<SyncSessionSummary, JsonValue> =
        kotlinConnectsThrough(interruptAfterCommits?.let { n -> { tls: SyncTransport -> CuttingTransport(tls, n) } }, *extra)

    /** As above through [wrap], a proxy that drops the connection (the Swift line is then not read). */
    private fun kotlinConnectsThrough(wrap: ((SyncTransport) -> SyncTransport)?, vararg extra: String): Pair<SyncSessionSummary, JsonValue> {
        val p = ProcessBuilder(listOf(SyncFixtures.cli!!, "--home", swiftHome.path, "sync", "serve", "--count", "1") + extra)
            .apply { environment()["LIENZO_NO_NETWORK"] = "1"; environment()["LIENZO_NO_OPEN"] = "1" }
            .redirectError(ProcessBuilder.Redirect.DISCARD)
            .start()
        try {
            val lines: BufferedReader = p.inputStream.bufferedReader()
            val port = Json.parse(lines.readLine())["port"]!!.doubleValue!!.toInt()
            hooks.reset()
            val summary = runBlocking {
                withTimeout(60_000) {
                    val tls = SyncTlsConnector(identity).connect(SyncEndpoint("127.0.0.1", port), swiftPin)
                    val transport = wrap?.invoke(tls) ?: tls
                    try {
                        kotlin.service.session(identity.pin, hooks, SyncFixedFreeSpace(1L shl 40)).run(transport)
                    } finally {
                        transport.close()
                    }
                }
            }
            if (wrap != null) {
                assertTrue(p.waitFor(30, TimeUnit.SECONDS))
                return summary to JsonValue.Null
            }
            val line = Json.parse(lines.readLine())
            assertTrue(p.waitFor(30, TimeUnit.SECONDS))
            return summary to line
        } finally {
            p.destroyForcibly()
        }
    }

    /** Kotlin listens for one session; the Swift CLI connects. Returns Kotlin's summary and the CLI's line. */
    private fun swiftConnects(): Pair<SyncSessionSummary, JsonValue> = runBlocking {
        hooks.reset()
        val connector = SyncTlsConnector(identity, "127.0.0.1")
        val done = CompletableDeferred<SyncSessionSummary>()
        val scope = CoroutineScope(Dispatchers.IO)
        val port = connector.listen(0, { pin: Sha256Hex -> kotlin.service.engine.peer(pin) != null }) { transport: SyncTransport ->
            scope.launch {
                try {
                    done.complete(kotlin.service.session(identity.pin, hooks, SyncFixedFreeSpace(1L shl 40)).run(transport))
                } finally {
                    transport.close()
                }
            }
        }
        try {
            val out = ProcessBuilder(SyncFixtures.cli!!, "--home", swiftHome.path, "sync", "connect", "--endpoint", "127.0.0.1:$port", "--pin", identity.pin.value)
                .apply { environment()["LIENZO_NO_NETWORK"] = "1"; environment()["LIENZO_NO_OPEN"] = "1" }
                .redirectError(ProcessBuilder.Redirect.DISCARD)
                .start()
            val line = Json.parse(out.inputStream.bufferedReader().readLine())
            out.waitFor(30, TimeUnit.SECONDS)
            withTimeout(60_000) { done.await() } to line
        } finally {
            connector.stopListening()
        }
    }

    private fun swiftBoards(): List<JsonValue> = (Json.parse(SyncFixtures.runCli(swiftHome, "boards")) as JsonValue.Arr).items

    private fun swiftDigestOf(d: WireUuid, visible: Set<WireUuid>): String =
        cli("sync", "export-doc", "--doc", d.value, "--rev", rev.value, "--author", author.value,
            *visible.flatMap { listOf("--visible", it.value) }.toTypedArray())["digest"]!!.stringValue!!

    /**
     * WIRE «Byte vectors» pre-release round trip with an unsupported card type, Swift → Kotlin: the Kotlin receiver
     * models an older build without `lienzo.video.v1` (narrowed HELLO types). Proyecto (with a video card) is refused
     * with UNSUPPORTED_TYPE and nothing of it is written; Hijo commits. After the upgrade Proyecto arrives with equal
     * records. The hidden parent «Privado» never reaches Kotlin.
     */
    @Test
    fun unsupportedTypeSwiftToKotlinWaitsForTheUpgrade() {
        cli("sync", "propose", "--peer", identity.pin.value, "--doc", doc.value)
        kotlin.service.adapter.supportedTypes = LienzoSyncAdapter.SUPPORTED_TYPES - "lienzo.video.v1"
        val (old, _) = kotlinConnects()
        assertEquals(SyncSessionSummary.End.Done, old.end)
        val got = hooks.outcomes(SyncPlanDirection.INCOMING)
        assertEquals(SyncReceiptOutcome.Committed, got[child])
        assertTrue("${got[doc]}", got[doc] != SyncReceiptOutcome.Committed)
        assertTrue(hooks.planErrors.contains(dev.mochila.sync.SyncErrorCode.UNSUPPORTED_TYPE))
        assertTrue("no partial write", kotlin.local(doc)?.let { kotlin.store.board(it) } == null)

        kotlin.service.adapter.supportedTypes = LienzoSyncAdapter.SUPPORTED_TYPES
        val (upgraded, _) = kotlinConnects()
        assertEquals(SyncSessionSummary.End.Done, upgraded.end)
        assertEquals(SyncReceiptOutcome.Committed, hooks.outcomes(SyncPlanDirection.INCOMING)[doc])
        assertEquals(swiftDigest(doc), kotlinDigest(doc))
        assertEquals(kotlin.local(doc), kotlin.store.board(kotlin.local(child)!!)?.parentId)
        assertFalse("hidden parent", kotlin.store.boards().any { it.title == "Privado" || it.title == "Secreto" })
    }

    /**
     * The same Kotlin → Swift: the Swift receiver lacks `lienzo.video.v1` (`lienzo sync serve --without-type`, a
     * test-environment substitute). Both Kotlin boards sit under a parent that is not shared (hidden parent): Swift
     * receives them at its root, without the parent's title or ID.
     */
    @Test
    fun unsupportedTypeKotlinToSwiftWaitsForTheUpgrade() {
        val (simple, mixed, hidden) = kotlin.store.write(Actor.USER) { w ->
            val h = w.createBoard("Privado K").board
            val s = w.createBoard("Simple", h.id).board
            w.addItem(s.id, NewItem.note("solo texto"))
            val m = w.createBoard("Mixto", h.id).board
            w.addItem(m.id, NewItem.note("con video"))
            w.addItem(m.id, NewItem(ItemKind.VIDEO, ItemContent(url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ", videoId = "dQw4w9WgXcQ", title = "Video")))
            Triple(s.id, m.id, h.id)
        }.value
        val ids = kotlin.service.adapter.ids
        val simpleDoc = ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, simple)
        val mixedDoc = ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, mixed)
        val hiddenDoc = ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, hidden)
        kotlin.service.propose(swiftPin, listOf(SyncMessage.SubscribeRoot(simpleDoc, false), SyncMessage.SubscribeRoot(mixedDoc, false)))
        val (old, line) = kotlinConnects("--without-type", "lienzo.video.v1")
        assertEquals(SyncSessionSummary.End.Done, old.end)
        val sent = hooks.outcomes(SyncPlanDirection.OUTGOING)
        assertEquals(SyncReceiptOutcome.Committed, sent[simpleDoc])
        assertEquals(SyncReceiptOutcome.Rejected(dev.mochila.sync.SyncErrorCode.UNSUPPORTED_TYPE), sent[mixedDoc])
        val titles = swiftBoards().map { it["title"]?.stringValue }
        assertTrue("$titles", "Simple" in titles)
        assertFalse("no partial write $titles", "Mixto" in titles)
        assertFalse("hidden parent", "Privado K" in titles || line.toString().contains("Privado K"))

        val (upgraded, _) = kotlinConnects()
        assertEquals(SyncSessionSummary.End.Done, upgraded.end)
        assertEquals(SyncReceiptOutcome.Committed, hooks.outcomes(SyncPlanDirection.OUTGOING)[mixedDoc])
        val after = swiftBoards()
        assertTrue(after.any { it["title"]?.stringValue == "Mixto" })
        assertFalse("hidden parent", after.any { it["title"]?.stringValue == "Privado K" })
        val visible = setOf(simpleDoc, mixedDoc)
        assertEquals(kotlin.service.adapter.export(mixedDoc, rev, emptyList(), author, SyncVisibility(visible)).digest.value,
            swiftDigestOf(mixedDoc, visible))
        // The hidden parent's ID never travels: the Swift export names no parent.
        val swiftExport = SyncFixtures.runCli(swiftHome, "sync", "export-doc", "--doc", mixedDoc.value, "--rev", rev.value, "--author", author.value)
        assertFalse(swiftExport.contains(hiddenDoc.value))
    }

    /**
     * Cross-language scope exit (RFC «Lienzo moves across grants», row «Source only»): the Swift side moves the shared
     * child Hijo under a board outside the selection (Secreto). Kotlin keeps Hijo detached at its root, its head is the
     * received `exit`, and nothing of Secreto arrives.
     */
    @Test
    fun moveOutOfTheSelectionSwiftToKotlinSendsAScopeExit() {
        cli("sync", "propose", "--peer", identity.pin.value, "--doc", doc.value)
        kotlinConnects()
        assertEquals(kotlin.local(doc), kotlin.store.board(kotlin.local(child)!!)?.parentId)
        val boards = swiftBoards()
        fun idOf(title: String) = boards.first { it["title"]?.stringValue == title }["id"]!!.stringValue!!
        SyncFixtures.runCli(swiftHome, "mv", idOf("Hijo"), "--parent", idOf("Secreto"))
        val (k, _) = kotlinConnects()
        assertEquals(SyncSessionSummary.End.Done, k.end)
        assertTrue(hooks.planErrors.isEmpty())
        assertEquals(SyncHeadKind.EXIT, kotlin.service.engine.heads(child).first().kind)
        assertEquals(null, kotlin.store.board(kotlin.local(child)!!)?.parentId)
        assertEquals(0, kotlin.store.items(kotlin.local(doc)!!).count { it.kind == ItemKind.BOARD })
        assertFalse(kotlin.store.boards().any { it.title == "Secreto" })
        val (repeat, _) = kotlinConnects()
        assertEquals(listOf(0L, 0L), listOf(repeat.bytesIn, repeat.bytesOut))
    }

    /** Closes the connection right after the [limit]-th COMMITTED receipt this side sends. */
    private class CuttingTransport(private val inner: SyncTransport, private val limit: Int) : SyncTransport by inner {
        private var commits = 0

        override suspend fun send(frame: SyncFrame) {
            inner.send(frame)
            if (frame.kind == SyncFrameKind.JSON && SyncMessageCodec.decode(frame.body) is SyncMessage.Committed && ++commits >= limit) {
                inner.close()
            }
        }
    }

    /** Closes the connection right after the [limit]-th COMMITTED receipt this side receives (Kotlin sends). */
    private class CuttingOnReceiptTransport(private val inner: SyncTransport, private val limit: Int) : SyncTransport by inner {
        private var commits = 0

        override suspend fun receive(): SyncFrame? {
            val frame = inner.receive() ?: return null
            if (frame.kind == SyncFrameKind.JSON && runCatching { SyncMessageCodec.decode(frame.body) }.getOrNull() is SyncMessage.Committed &&
                ++commits >= limit
            ) {
                inner.close()
            }
            return frame
        }
    }

    /** Live ownership cards on Kotlin as (owner board, target board). */
    private fun kotlinCards() = kotlin.store.boards().flatMap { b ->
        kotlin.store.items(b.id).filter { it.kind == ItemKind.BOARD }.mapNotNull { i -> i.content.linkedBoardId?.let { b.id to it } }
    }

    /**
     * WIRE «Byte vectors» pre-release round trip with an interrupted move, Swift → Kotlin: Swift moves Hijo from
     * Proyecto to Destino (both shared); the session drops after Kotlin committed the first part. The tree on Kotlin
     * never has a board with two ownership cards; the reconnection brings the rest, and Kotlin ends with Hijo under
     * Destino, one card for it, no orphan card, and digests equal to the sender's.
     */
    @Test
    fun interruptedMoveSwiftToKotlinConvergesOnReconnect() {
        val boards0 = swiftBoards()
        fun idOf(bs: List<JsonValue>, title: String) = bs.first { it["title"]?.stringValue == title }["id"]!!.stringValue!!
        SyncFixtures.runCli(swiftHome, "board", "new", "Destino", "--parent", idOf(boards0, "Proyecto"))
        cli("sync", "propose", "--peer", identity.pin.value, "--doc", doc.value)
        val (first, _) = kotlinConnects()
        assertEquals(SyncSessionSummary.End.Done, first.end)
        val destino = kotlin.store.boards().first { it.title == "Destino" }.id
        val destinoDoc = kotlin.service.adapter.ids.logical(LienzoSyncIds.Kind.BOARD, destino)!!
        assertEquals(kotlin.local(doc), kotlin.store.board(destino)?.parentId)

        val boards = swiftBoards()
        SyncFixtures.runCli(swiftHome, "mv", idOf(boards, "Hijo"), "--parent", idOf(boards, "Destino"))
        val (cut, _) = kotlinConnects(interruptAfterCommits = 1)
        assertTrue("${cut.end}", cut.end != SyncSessionSummary.End.Done)
        val parts = setOf(doc, child, destinoDoc)
        val committed = hooks.outcomes(SyncPlanDirection.INCOMING).filter { it.key in parts && it.value == SyncReceiptOutcome.Committed }
        assertEquals("one part before the cut: $committed", 1, committed.size)
        assertEquals("ok", kotlin.store.integrityCheck())
        assertTrue("single ownership while interrupted", kotlinCards().groupingBy { it.second }.eachCount().values.all { it <= 1 })

        val (resumed, _) = kotlinConnects()
        assertEquals(SyncSessionSummary.End.Done, resumed.end)
        val hijo = kotlin.local(child)!!
        assertEquals(destino, kotlin.store.board(hijo)?.parentId)
        val cards = kotlinCards()
        assertEquals(listOf(destino), cards.filter { it.second == hijo }.map { it.first })
        for ((owner, target) in cards) {
            if (target != LienzoSyncCodec.UNAVAILABLE.value) assertEquals("no orphan card", owner, kotlin.store.board(target)?.parentId)
        }
        assertTrue("no review", kotlin.service.engine.reviews().none { it.state != dev.mochila.sync.SyncReviewRecord.State.RESOLVED })
        assertEquals("no exit from Kotlin", listOf(SyncHeadKind.UPDATE), kotlin.service.engine.heads(child).map { it.kind })
        fun label(d: WireUuid) = if (d == doc) "Proyecto" else if (d == child) "Hijo" else "Destino"
        for (d in parts) {
            assertEquals("digest of ${label(d)}", swiftDigestOf(d, parts), kotlin.service.adapter.export(d, rev, emptyList(), author, SyncVisibility(parts)).digest.value)
        }
        // Hijo's own revision is taken once it is back in Kotlin's scope (Destino's card adopted it), possibly one
        // round later; its content already matches. Then rounds are clean, and Swift's deep link to Hijo survives.
        kotlinConnects()
        val (repeat, _) = kotlinConnects()
        assertEquals(listOf(0L, 0L), listOf(repeat.bytesIn, repeat.bytesOut))
        val swiftProyecto = Json.parse(SyncFixtures.runCli(swiftHome, "sync", "export-doc", "--doc", doc.value, "--rev", rev.value, "--author", author.value,
            *parts.flatMap { listOf("--visible", it.value) }.toTypedArray()))
        val texts = (swiftProyecto["records"] as JsonValue.Arr).items.map { String(java.util.Base64.getDecoder().decode(it["data"]!!.stringValue!!)) }
        assertTrue("Swift keeps its deep link to Hijo: $texts", texts.any { it.contains("lienzo://b/${child.value}") })
    }

    /**
     * The interrupted move, Kotlin → Swift (WIRE «Byte vectors» asks for both directions): Kotlin moves Hijo from
     * Proyecto to Destino (both shared); the session drops right after Swift committed the first part. The reconnection
     * brings the rest: Swift ends with Hijo under Destino, digests equal to Kotlin's, no review on Kotlin, and clean
     * rounds after it.
     */
    @Test
    fun interruptedMoveKotlinToSwiftConvergesOnReconnect() {
        val boards0 = swiftBoards()
        fun idOf(bs: List<JsonValue>, title: String) = bs.first { it["title"]?.stringValue == title }["id"]!!.stringValue!!
        SyncFixtures.runCli(swiftHome, "board", "new", "Destino", "--parent", idOf(boards0, "Proyecto"))
        cli("sync", "propose", "--peer", identity.pin.value, "--doc", doc.value)
        val (first, _) = kotlinConnects()
        assertEquals(SyncSessionSummary.End.Done, first.end)
        val destino = kotlin.store.boards().first { it.title == "Destino" }.id
        val destinoDoc = kotlin.service.adapter.ids.logical(LienzoSyncIds.Kind.BOARD, destino)!!
        val parts = setOf(doc, child, destinoDoc)
        val hijoSwift = idOf(swiftBoards(), "Hijo")
        val destinoSwift = idOf(swiftBoards(), "Destino")

        kotlin.store.write(Actor.USER) { it.moveBoard(kotlin.local(child)!!, destino) }
        val (cut, _) = kotlinConnectsThrough({ CuttingOnReceiptTransport(it, 1) })
        assertTrue("${cut.end}", cut.end != SyncSessionSummary.End.Done)
        val committed = hooks.outcomes(SyncPlanDirection.OUTGOING).filter { it.key in parts && it.value == SyncReceiptOutcome.Committed }
        assertEquals("one part before the cut: $committed", 1, committed.size)

        val (resumed, _) = kotlinConnects()
        assertEquals(SyncSessionSummary.End.Done, resumed.end)
        assertEquals("Hijo under Destino on Swift", destinoSwift,
            swiftBoards().first { it["id"]?.stringValue == hijoSwift }["parentId"]?.stringValue)
        assertTrue("no review", kotlin.service.engine.reviews().none { it.state != dev.mochila.sync.SyncReviewRecord.State.RESOLVED })
        fun label(d: WireUuid) = if (d == doc) "Proyecto" else if (d == child) "Hijo" else "Destino"
        for (d in parts) {
            assertEquals("digest of ${label(d)}", kotlin.service.adapter.export(d, rev, emptyList(), author, SyncVisibility(parts)).digest.value, swiftDigestOf(d, parts))
        }
        kotlinConnects()
        val (repeat, _) = kotlinConnects()
        assertEquals(listOf(0L, 0L), listOf(repeat.bytesIn, repeat.bytesOut))
    }

    @Test
    fun swiftToKotlinThenKotlinToSwiftThenRevokeOverTls() {
        // Swift offers Proyecto (Hijo comes along); Kotlin approves and receives both over TLS.
        cli("sync", "propose", "--peer", identity.pin.value, "--doc", doc.value)
        val (k1, s1) = kotlinConnects()
        assertEquals(SyncSessionSummary.End.Done, k1.end)
        assertEquals("done", s1["end"]!!.stringValue)
        val got = hooks.outcomes(SyncPlanDirection.INCOMING)
        assertEquals(SyncReceiptOutcome.Committed, got[doc])
        assertEquals(SyncReceiptOutcome.Committed, got[child])
        assertEquals("committed", s1["sent"]!![doc.value]!!.stringValue)
        // Equal logical records on both sides, original asset hashes, structure and the unavailable ref.
        assertEquals(swiftDigest(doc), kotlinDigest(doc))
        assertEquals(swiftDigest(child), kotlinDigest(child))
        val main = kotlin.local(doc)!!
        assertEquals(main, kotlin.store.board(kotlin.local(child)!!)?.parentId)
        val items = kotlin.store.items(main)
        val image = items.first { it.kind == ItemKind.IMAGE }.content.assetIds.first()
        assertEquals(image, Sha256Hex.digest(kotlin.store.assetData(image)).value)
        assertEquals(LienzoSyncCodec.UNAVAILABLE.value, items.first { it.kind == ItemKind.REF }.content.linkedBoardId)
        // Link and video cards with their preview image and poster (RFC «Mandatory type allowlist»).
        for (kind in listOf(ItemKind.LINK, ItemKind.VIDEO)) {
            val asset = items.first { it.kind == kind }.content.imageAssetId!!
            assertEquals(asset, Sha256Hex.digest(kotlin.store.assetData(asset)).value)
        }
        assertFalse(kotlin.store.boards().any { it.title == "Secreto" || it.title == "Privado" })

        // Repeat: zero bytes either way.
        val (k2, _) = kotlinConnects()
        assertEquals(SyncSessionSummary.End.Done, k2.end)
        assertEquals(listOf(0L, 0L), listOf(k2.bytesIn, k2.bytesOut))

        // Kotlin edits; the Swift CLI connects to Kotlin's listener and pulls the edit.
        kotlin.store.write(Actor.USER) { w ->
            w.addItem(main, NewItem.note("desde Kotlin"))
            // Link and video cards edited on Kotlin travel back to Swift (compared by digest below).
            w.editItem(items.first { it.kind == ItemKind.LINK }.id, ItemPatch(title = "Artículo editado en Kotlin"))
            w.editItem(items.first { it.kind == ItemKind.VIDEO }.id, ItemPatch(title = "Video editado en Kotlin"))
        }
        val (k3, s3) = swiftConnects()
        assertEquals(SyncSessionSummary.End.Done, k3.end)
        assertEquals("committed", s3["received"]!![doc.value]!!.stringValue)
        assertEquals(kotlinDigest(doc), swiftDigest(doc))

        // Swift revokes: its later edits stay on the Mac.
        cli("sync", "revoke", "--peer", identity.pin.value)
        val board = Json.parse(SyncFixtures.runCli(swiftHome, "boards")).let { b -> (b as JsonValue.Arr).items.first { it["title"]?.stringValue == "Proyecto" }["id"]!!.stringValue!! }
        SyncFixtures.runCli(swiftHome, "add", "note", board, "solo en el Mac")
        val (k4, _) = kotlinConnects()
        assertTrue(hooks.outcomes(SyncPlanDirection.INCOMING).isEmpty())
        assertEquals(0L, k4.bytesIn)
        assertFalse(kotlin.store.items(main).any { it.content.text == "solo en el Mac" })
    }
}
