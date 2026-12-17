package dev.lienzo.sync

import dev.lienzo.core.Actor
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
    private fun kotlinConnects(): Pair<SyncSessionSummary, JsonValue> {
        val p = ProcessBuilder(SyncFixtures.cli!!, "--home", swiftHome.path, "sync", "serve", "--count", "1")
            .apply { environment()["LIENZO_NO_NETWORK"] = "1"; environment()["LIENZO_NO_OPEN"] = "1" }
            .redirectError(ProcessBuilder.Redirect.DISCARD)
            .start()
        try {
            val lines: BufferedReader = p.inputStream.bufferedReader()
            val port = Json.parse(lines.readLine())["port"]!!.doubleValue!!.toInt()
            hooks.reset()
            val summary = runBlocking {
                withTimeout(60_000) {
                    val transport = SyncTlsConnector(identity).connect(SyncEndpoint("127.0.0.1", port), swiftPin)
                    try {
                        kotlin.service.session(identity.pin, hooks, SyncFixedFreeSpace(1L shl 40)).run(transport)
                    } finally {
                        transport.close()
                    }
                }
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
