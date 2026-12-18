package dev.libreta.sync

import dev.libreta.core.JsonValue
import org.junit.Assert.assertNull
import dev.mochila.sync.SyncMessageCodec
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncFrameKind
import dev.mochila.sync.SyncFrame
import dev.mochila.sync.SyncTransport
import dev.libreta.core.allFolders
import dev.libreta.core.moveNotebook
import dev.libreta.core.createFolder
import dev.libreta.core.Notebook
import dev.libreta.core.createNotebook
import dev.libreta.core.notebook
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncPairingDelegate
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingPayload
import dev.mochila.sync.SyncPairingUri
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncReceiptOutcome
import dev.mochila.sync.SyncSasCode
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.net.SyncCertificate
import dev.mochila.sync.net.SyncPairingSession
import dev.mochila.sync.net.SyncPairingWindow
import dev.mochila.sync.net.SyncTlsConnector
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.TimeUnit

/**
 * Swift CLI ↔ Kotlin JVM over 127.0.0.1 TLS 1.3 (RFC delivery step 2): the Swift side is `libreta sync …` (system
 * property libreta.cli, from LIBRETA_CLI), the Kotlin side is [LibretaSyncService] with the JSSE transport and pairing
 * of dev.mochila:sync-net. Both QR pairing directions and both TLS roles run. Skipped without the CLI.
 */
class SyncInteropTest {
    private val cli: File? = System.getProperty("libreta.cli")?.let(::File)?.takeIf { it.canExecute() }
    private val root: File = Files.createTempDirectory("libreta-sync-interop").toFile()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val open = ArrayList<AutoCloseable>()

    @After fun tearDown() {
        scope.cancel()
        open.reversed().forEach { runCatching { it.close() } }
        root.deleteRecursively()
    }

    private fun requireCli() = assumeTrue("set LIBRETA_CLI to run the Swift ↔ Kotlin sync interop", cli != null)

    // MARK: Swift side

    /** A long-running CLI command whose stdout is collected as it arrives. */
    inner class Background(args: List<String>) : AutoCloseable {
        val process: Process = ProcessBuilder(listOf(cli!!.path) + args).redirectError(ProcessBuilder.Redirect.DISCARD).start()
        private val lines = java.util.concurrent.CopyOnWriteArrayList<String>()
        private val reader = Thread { process.inputStream.bufferedReader().forEachLine { lines += it } }.also { it.isDaemon = true; it.start() }

        init { open += this }

        val output: String get() = lines.joinToString("\n")

        fun value(key: String, timeoutMillis: Long = 30_000): String {
            val deadline = System.currentTimeMillis() + timeoutMillis
            while (System.currentTimeMillis() < deadline) {
                values(output)[key]?.let { return it }
                if (!process.isAlive && !reader.isAlive) break
                Thread.sleep(50)
            }
            throw AssertionError("no $key= from libreta: $output")
        }

        fun exit(): Int {
            assertTrue("libreta timed out: $output", process.waitFor(120, TimeUnit.SECONDS))
            reader.join(5_000)
            return process.exitValue()
        }

        override fun close() { if (process.isAlive) process.destroyForcibly() }
    }

    private fun values(text: String): Map<String, String> {
        val out = HashMap<String, String>()
        for (line in text.lines()) for (part in line.split(" ")) {
            val eq = part.indexOf('=')
            if (eq > 0) out[part.substring(0, eq)] = part.substring(eq + 1)
        }
        return out
    }

    private fun run(vararg args: String, status: Int = 0): Map<String, String> {
        val b = Background(args.toList())
        val code = b.exit()
        assertEquals("libreta ${args.joinToString(" ")}: ${b.output}", status, code)
        return values(b.output)
    }

    private fun runText(vararg args: String): String {
        val b = Background(args.toList())
        assertEquals(0, b.exit())
        return b.output
    }

    inner class SwiftLib(name: String) {
        val home = File(root, name).path
        val pin: Sha256Hex = Sha256Hex.parse(run("sync", "enable", "--home", home).getValue("pin"))!!

        fun notebooks(title: String): List<String> =
            JsonValue.parse(runText("list", "--json", "--home", home))["notebooks"]?.arrayValue.orEmpty()
                .filter { it["title"]?.stringValue == title }.mapNotNull { it["id"]?.stringValue }

        fun elements(id: String): Int =
            JsonValue.parse(runText("show", id, "--page", "1", "--json", "--home", home))["elements"]?.arrayValue?.size ?: -1

        fun stroke(id: String, x: Int = 10) = run("new", "stroke", id, "--points", "$x,10;${x + 40},50;${x + 80},20", "--home", home)

        fun text(id: String, markdown: String) = run("new", "text", id, markdown, "--home", home)

        fun newNotebook(title: String): String = notebooks(title).let { before ->
            run("new", "notebook", title, "--home", home)
            notebooks(title).single { it !in before }
        }

        private fun listed(key: String): List<JsonValue> =
            JsonValue.parse(runText("list", "--json", "--home", home))[key]?.arrayValue.orEmpty()

        /** The folder id of the live notebook [id] (null at the library root). */
        fun folderOf(id: String): String? = listed("notebooks").single { it["id"]?.stringValue == id }["folderId"]?.stringValue

        fun folders(): List<JsonValue> = listed("folders")

        fun folderId(title: String): String = folders().single { it["title"]?.stringValue == title }["id"]!!.stringValue!!

        fun newFolder(title: String): String {
            run("new", "folder", title, "--home", home)
            return folderId(title)
        }

        fun newNotebook(title: String, folder: String): String = notebooks(title).let { before ->
            run("new", "notebook", title, "--folder", folder, "--home", home)
            notebooks(title).single { it !in before }
        }

        fun grantState(peer: Sha256Hex): String? =
            JsonValue.parse(runText("sync", "status", "--json", "--home", home))["peers"]?.arrayValue.orEmpty()
                .firstOrNull { it["pin"]?.stringValue == peer.value }?.get("grants")?.arrayValue?.lastOrNull()?.get("state")?.stringValue
    }

    // MARK: Kotlin side

    inner class KotlinLib(name: String) {
        val identity: SyncLocalIdentity = SyncCertificate.selfSigned(SyncCertificate.generate())
        val lib = SyncLibrary(name, root, identity.pin).also { open += it }
        val service get() = lib.service
        val pin get() = identity.pin
    }

    private object Approve : SyncPairingDelegate {
        override suspend fun confirm(code: SyncSasCode, peerName: String) = true
        override suspend fun approve(peerName: String, platform: SyncPlatform) = true
    }

    /** Swift shows the QR (`sync pair --show-qr`), Kotlin scans it. */
    private fun kotlinScans(k: KotlinLib, s: SwiftLib) = runBlocking {
        val show = Background(listOf("sync", "pair", "--show-qr", "--home", s.home, "--timeout", "60"))
        val payload = SyncPairingUri.decode(show.value("uri"), "libreta")
        val t = SyncTlsConnector(k.identity).connect(payload.endpoint, payload.pin)
        val peer = SyncPairingSession("libreta", k.service.installation())
            .pair(t, SyncPairingMethod.ScannedQr(payload), k.identity, "kotlin-jvm", SyncPlatform.ANDROID, Approve)
        t.close()
        k.service.trust(peer)
        assertEquals(s.pin, peer.pin)
        assertEquals(0, show.exit())
        assertEquals(k.pin.value, values(show.output)["paired"])
    }

    /** Kotlin shows the QR (a pairing window on its listener), Swift scans it (`sync pair --qr`). */
    private fun swiftScans(k: KotlinLib, s: SwiftLib) = runBlocking {
        val window = SyncPairingWindow("libreta", allowsCode = false)
        val connector = SyncTlsConnector(k.identity, "127.0.0.1")
        val paired = CompletableDeferred<Unit>()
        val port = connector.listen(0, { SyncPairingWindow.admits(it, { p -> k.service.engine.peer(p) != null }, window) }) { t ->
            scope.launch {
                runCatching {
                    val peer = SyncPairingSession("libreta", k.service.installation(), window)
                        .pair(t, SyncPairingMethod.ShowQr, k.identity, "kotlin-jvm", SyncPlatform.ANDROID, Approve)
                    t.close()
                    k.service.trust(peer)
                }.onSuccess { paired.complete(Unit) }.onFailure { paired.completeExceptionally(it) }
            }
        }
        val uri = SyncPairingUri.encode(
            SyncPairingPayload(app = "libreta", endpoint = SyncEndpoint("127.0.0.1", port), pin = k.pin, challenge = window.challenge,
                expiresMillis = window.expiresMillis),
        )
        assertEquals(k.pin.value, run("sync", "pair", "--qr", uri, "--home", s.home)["paired"])
        withTimeout(30_000) { paired.await() }
        connector.stopListening()
        assertTrue(k.service.engine.peer(s.pin) != null)
    }

    data class Session(val kotlin: SyncSessionSummary, val swift: Map<String, String>)

    /** Swift listens (`sync serve`), Kotlin initiates. */
    private fun kotlinConnects(k: KotlinLib, s: SwiftLib, vararg extra: String): Session = kotlinConnects(k, s, null, *extra)

    /** As above; [cutAfterCommits] drops the TLS connection once Kotlin received that many COMMITTED receipts. */
    private fun kotlinConnects(k: KotlinLib, s: SwiftLib, cutAfterCommits: Int?, vararg extra: String): Session =
        kotlinConnectsThrough(k, s, { tls -> cutAfterCommits?.let { CutAfterReceipts(tls, it) } ?: tls }, *extra)

    /** Swift listens, Kotlin initiates through [wrap] (a proxy that drops the connection). */
    private fun kotlinConnectsThrough(k: KotlinLib, s: SwiftLib, wrap: (SyncTransport) -> SyncTransport, vararg extra: String): Session = runBlocking {
        val serve = Background(listOf("sync", "serve", "--home", s.home, "--timeout", "60") + extra)
        val ep = serve.value("endpoint")
        val tls = SyncTlsConnector(k.identity).connect(SyncEndpoint("127.0.0.1", ep.substringAfterLast(':').toInt()), s.pin)
        val t = wrap(tls)
        val summary = k.service.round(t, k.pin)
        serve.exit()
        Session(summary, values(serve.output))
    }

    /** Kotlin listens, Swift initiates (`sync connect`). */
    private fun swiftConnects(k: KotlinLib, s: SwiftLib): Session = runBlocking {
        val connector = SyncTlsConnector(k.identity, "127.0.0.1")
        val done = CompletableDeferred<SyncSessionSummary>()
        val port = connector.listen(0, { k.service.engine.peer(it) != null }) { t ->
            scope.launch { done.complete(k.service.round(t, k.pin)) }
        }
        val b = Background(listOf("sync", "connect", "--home", s.home, "--endpoint", "127.0.0.1:$port", "--peer", k.pin.value))
        b.exit()
        val summary = withTimeout(60_000) { done.await() }
        connector.stopListening()
        Session(summary, values(b.output))
    }

    /** Swift ↔ Swift (`sync serve` + `sync connect`), for the multi-hop ring. */
    private fun swiftToSwift(a: SwiftLib, b: SwiftLib): Map<String, String> {
        val serve = Background(listOf("sync", "serve", "--home", b.home, "--timeout", "60"))
        val ep = serve.value("endpoint")
        val r = run("sync", "connect", "--home", a.home, "--endpoint", ep, "--peer", b.pin.value)
        assertEquals(0, serve.exit())
        return r
    }

    private fun Session.bytes() = kotlin.bytesIn + kotlin.bytesOut

    /** Drops the connection right after the peer's [limit]-th COMMITTED receipt arrives (a mid-session network loss). */
    private class CutAfterReceipts(private val inner: SyncTransport, private val limit: Int) : SyncTransport by inner {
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

    /** Drops the connection right after Kotlin sent its [limit]-th COMMITTED receipt (Kotlin receives, Swift sends). */
    private class CutAfterSentReceipts(private val inner: SyncTransport, private val limit: Int) : SyncTransport by inner {
        private var commits = 0

        override suspend fun send(frame: SyncFrame) {
            inner.send(frame)
            if (frame.kind == SyncFrameKind.JSON && runCatching { SyncMessageCodec.decode(frame.body) }.getOrNull() is SyncMessage.Committed &&
                ++commits >= limit
            ) {
                inner.close()
            }
        }
    }

    // MARK: Scenarios

    /** PRD «Different libraries», owner on the Swift side: Kotlin scans the QR and revokes. */
    @Test fun differentLibrariesSwiftOwner() {
        requireCli()
        val s = SwiftLib("swift")
        val k = KotlinLib("kotlin")
        kotlinScans(k, s)
        val x = s.newNotebook("Apuntes")
        s.stroke(x)
        s.newNotebook("Privada")
        val sameTitle = k.lib.store.createNotebook(title = "Apuntes")
        k.lib.addStroke(sameTitle, x = 200.0)

        run("sync", "grant", "--home", s.home, "--peer", k.pin.value, "--notebook", x)
        k.service.approve(s.pin)
        val first = kotlinConnects(k, s)
        assertEquals(SyncSessionSummary.End.Done, first.kotlin.end)
        assertEquals("done", first.swift["end"])
        val copies = k.lib.notebooks("Apuntes")
        assertEquals(2, copies.size)
        val copy = copies.first { it.id != sameTitle.id }
        assertEquals(1, k.lib.elementCount(copy))
        assertTrue(k.lib.notebooks("Privada").isEmpty())

        k.lib.addStroke(copy, x = 60.0)
        assertEquals("done", swiftConnects(k, s).swift["end"])
        assertEquals(2, s.elements(x))
        assertEquals(1, s.notebooks("Apuntes").size)

        assertEquals(0L, kotlinConnects(k, s).bytes())

        k.service.revoke(s.pin)
        assertEquals(0L, swiftConnects(k, s).bytes())
        assertEquals("revoked", s.grantState(k.pin))
        assertEquals(SyncGrantState.REVOKED, k.lib.grantState(SyncLibraryRef(s.pin)))
        s.stroke(x, 120)
        k.lib.addStroke(copy, x = 160.0)
        assertEquals(0L, kotlinConnects(k, s).bytes())
        assertEquals(3, s.elements(x))
        assertEquals(3, k.lib.elementCount(copy))
    }

    /** PRD «Different libraries», owner on the Kotlin side: Swift scans the QR, approves and revokes. */
    @Test fun differentLibrariesKotlinOwner() {
        requireCli()
        val s = SwiftLib("swift")
        val k = KotlinLib("kotlin")
        swiftScans(k, s)
        val x = k.lib.store.createNotebook(title = "Apuntes")
        k.lib.addStroke(x)
        val sameTitle = s.newNotebook("Apuntes")
        s.stroke(sameTitle, 200)

        k.service.propose(s.pin, listOf(k.service.rootOfNotebook(x.id)))
        run("sync", "approve", "--home", s.home, "--peer", k.pin.value)
        assertEquals("done", swiftConnects(k, s).swift["end"])
        val copy = s.notebooks("Apuntes").single { it != sameTitle }
        assertEquals(1, s.elements(copy))
        assertEquals(1, s.elements(sameTitle))

        s.stroke(copy, 60)
        assertEquals(SyncSessionSummary.End.Done, kotlinConnects(k, s).kotlin.end)
        assertEquals(2, k.lib.elementCount(x))
        assertEquals(1, k.lib.notebooks("Apuntes").size)
        assertEquals(0L, swiftConnects(k, s).bytes())

        run("sync", "revoke", "--home", s.home, "--peer", k.pin.value)
        assertEquals(0L, kotlinConnects(k, s).bytes())
        assertEquals(SyncGrantState.REVOKED, k.service.engine.grants(s.pin).last().state)
        s.stroke(copy, 120)
        k.lib.addStroke(x, x = 160.0)
        assertEquals(0L, swiftConnects(k, s).bytes())
        assertEquals(3, k.lib.elementCount(x))
        assertEquals(3, s.elements(copy))
    }

    /**
     * WIRE «Swift ↔ Kotlin round trips … with an unsupported type»: Swift sends, the Kotlin receiver's build lacks the text
     * element type. Only the notebook with a text box is refused (no partial write, no COMMITTED); after the upgrade it
     * arrives (fix round 2).
     */
    @Test fun unsupportedTypeSwiftToKotlinWaitsForTheUpgrade() {
        requireCli()
        val s = SwiftLib("swift")
        val k = KotlinLib("kotlin")
        kotlinScans(k, s)
        val plain = s.newNotebook("Simple")
        s.stroke(plain)
        val mixed = s.newNotebook("Mixta")
        s.stroke(mixed)
        s.text(mixed, "nuevo")
        run("sync", "grant", "--home", s.home, "--peer", k.pin.value, "--notebook", plain, "--notebook", mixed)
        k.service.approve(s.pin)
        k.service.adapter.supportedTypes = LibretaSyncAdapter.SUPPORTED_TYPES - "libreta.text.v1"
        val old = kotlinConnects(k, s)
        assertEquals(SyncSessionSummary.End.Done, old.kotlin.end)
        assertEquals("1/2", old.swift["sent"])
        assertEquals(1, k.lib.notebooks("Simple").size)
        assertTrue("no partial write", k.lib.notebooks("Mixta").isEmpty())

        k.service.adapter.supportedTypes = LibretaSyncAdapter.SUPPORTED_TYPES
        val upgraded = kotlinConnects(k, s)
        assertEquals("1/1", upgraded.swift["sent"])
        assertEquals(2, k.lib.elementCount(k.lib.notebooks("Mixta").single()))
    }

    /** The same with Kotlin sending and the Swift receiver lacking the text type (`sync serve --without-type`). */
    @Test fun unsupportedTypeKotlinToSwiftWaitsForTheUpgrade() {
        requireCli()
        val s = SwiftLib("swift")
        val k = KotlinLib("kotlin")
        swiftScans(k, s)
        val plain = k.lib.store.createNotebook(title = "Simple")
        k.lib.addStroke(plain)
        val mixed = k.lib.store.createNotebook(title = "Mixta")
        k.lib.addStroke(mixed)
        k.lib.addText(mixed, "nuevo")
        k.service.propose(s.pin, listOf(k.service.rootOfNotebook(plain.id), k.service.rootOfNotebook(mixed.id)))
        run("sync", "approve", "--home", s.home, "--peer", k.pin.value)
        val old = kotlinConnects(k, s, "--without-type", "libreta.text.v1")
        assertEquals(SyncSessionSummary.End.Done, old.kotlin.end)
        assertEquals("1/2", old.swift["received"])
        assertEquals(1, old.kotlin.sent.values.count { it == SyncReceiptOutcome.Committed })
        assertTrue(SyncReceiptOutcome.Rejected(SyncErrorCode.UNSUPPORTED_TYPE) in old.kotlin.sent.values)
        assertEquals(1, s.notebooks("Simple").size)
        assertTrue("no partial write", s.notebooks("Mixta").isEmpty())

        val upgraded = kotlinConnects(k, s)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Committed), upgraded.kotlin.sent.values.toList())
        assertEquals(2, s.elements(s.notebooks("Mixta").single()))
    }

    /**
     * WIRE «Byte vectors» pre-release round trip with a hidden parent, Swift → Kotlin: a notebook shared alone from an
     * unshared folder arrives with `folderId` redacted (null), at Kotlin's root without a placeholder folder; an edit on
     * Kotlin comes back and Swift keeps its placement.
     */
    @Test fun hiddenParentSwiftToKotlin() {
        requireCli()
        val s = SwiftLib("swift")
        val k = KotlinLib("kotlin")
        kotlinScans(k, s)
        val privado = s.newFolder("Privado")
        val x = s.newNotebook("Oculta", privado)
        s.stroke(x)
        run("sync", "grant", "--home", s.home, "--peer", k.pin.value, "--notebook", x)
        k.service.approve(s.pin)
        assertEquals(SyncSessionSummary.End.Done, kotlinConnects(k, s).kotlin.end)
        val copy = k.lib.notebooks("Oculta").single()
        assertNull("the hidden parent is redacted: root", copy.folderId)
        assertTrue("no placeholder folder", k.lib.store.allFolders().isEmpty())

        k.lib.addStroke(copy, x = 60.0)
        assertEquals("done", swiftConnects(k, s).swift["end"])
        assertEquals(2, s.elements(x))
        assertEquals("Swift keeps its placement", privado, s.folderOf(x))
        assertEquals(0L, kotlinConnects(k, s).bytes())
    }

    /** The hidden-parent round trip, Kotlin → Swift. */
    @Test fun hiddenParentKotlinToSwift() {
        requireCli()
        val s = SwiftLib("swift")
        val k = KotlinLib("kotlin")
        swiftScans(k, s)
        val privado = k.lib.store.createFolder("Privado")
        val x = k.lib.store.createNotebook(title = "Oculta", folderId = privado.id)
        k.lib.addStroke(x)
        k.service.propose(s.pin, listOf(k.service.rootOfNotebook(x.id)))
        run("sync", "approve", "--home", s.home, "--peer", k.pin.value)
        assertEquals("done", swiftConnects(k, s).swift["end"])
        val copy = s.notebooks("Oculta").single()
        assertNull("the hidden parent is redacted: root", s.folderOf(copy))
        assertTrue("no placeholder folder", s.folders().isEmpty())

        s.stroke(copy, 60)
        assertEquals(SyncSessionSummary.End.Done, kotlinConnects(k, s).kotlin.end)
        assertEquals(2, k.lib.elementCount(x))
        assertEquals("Kotlin keeps its placement", privado.id, k.lib.store.notebook(x.id)?.folderId)
        assertEquals(0L, swiftConnects(k, s).bytes())
    }

    /**
     * WIRE «Byte vectors» pre-release round trip with an interrupted move, Kotlin → Swift: Kotlin moves a notebook
     * between two shared folders and edits another one; the connection drops after Swift committed the first of the two.
     * The reconnection brings the rest: Swift ends with one copy of the moved notebook, in the destination folder, both
     * edits, no review, and a clean round after it.
     */
    @Test fun interruptedMoveKotlinToSwiftConvergesOnReconnect() {
        requireCli()
        val s = SwiftLib("swift")
        val k = KotlinLib("kotlin")
        swiftScans(k, s)
        val origen = k.lib.store.createFolder("Origen")
        val destino = k.lib.store.createFolder("Destino")
        val moved = k.lib.store.createNotebook(title = "Movida", folderId = origen.id)
        val other = k.lib.store.createNotebook(title = "Otra", folderId = origen.id)
        k.lib.addStroke(moved)
        k.lib.addStroke(other)
        k.service.propose(s.pin, listOf(k.service.rootOfFolder(origen.id), k.service.rootOfFolder(destino.id)))
        run("sync", "approve", "--home", s.home, "--peer", k.pin.value)
        assertEquals("done", swiftConnects(k, s).swift["end"])
        val movedS = s.notebooks("Movida").single()
        val otherS = s.notebooks("Otra").single()
        assertEquals(s.folderId("Origen"), s.folderOf(movedS))

        k.lib.store.moveNotebook(moved.id, destino.id)
        k.lib.addStroke(moved, x = 60.0)
        k.lib.addStroke(other, x = 60.0)
        val cut = kotlinConnects(k, s, 1)
        assertNotEquals(SyncSessionSummary.End.Done, cut.kotlin.end)
        assertEquals("one part before the cut", 1, cut.kotlin.sent.values.count { it == SyncReceiptOutcome.Committed })
        assertEquals(1, s.notebooks("Movida").size)

        assertEquals(SyncSessionSummary.End.Done, kotlinConnects(k, s).kotlin.end)
        assertEquals(listOf(movedS), s.notebooks("Movida"))
        assertEquals("single placement, in the destination", s.folderId("Destino"), s.folderOf(movedS))
        assertEquals(s.folderId("Origen"), s.folderOf(otherS))
        assertEquals(2, s.elements(movedS))
        assertEquals(2, s.elements(otherS))
        assertTrue(k.service.engine.reviews().isEmpty())
        assertEquals(0L, kotlinConnects(k, s).bytes())
        assertEquals(0L, swiftConnects(k, s).bytes())
    }

    /**
     * The interrupted move, Swift → Kotlin (WIRE «Byte vectors» asks for both directions): Swift moves a notebook between
     * two shared folders and edits another one; the connection drops right after Kotlin committed the first of the two.
     * The reconnection brings the rest: Kotlin ends with one copy of the moved notebook, in the destination folder, both
     * edits, no review, and a clean round after it.
     */
    @Test fun interruptedMoveSwiftToKotlinConvergesOnReconnect() {
        requireCli()
        val s = SwiftLib("swift")
        val k = KotlinLib("kotlin")
        kotlinScans(k, s)
        val origen = s.newFolder("Origen")
        val destino = s.newFolder("Destino")
        val moved = s.newNotebook("Movida", origen)
        val other = s.newNotebook("Otra", origen)
        s.stroke(moved)
        s.stroke(other)
        run("sync", "grant", "--home", s.home, "--peer", k.pin.value, "--folder", origen, "--folder", destino)
        k.service.approve(s.pin)
        assertEquals(SyncSessionSummary.End.Done, kotlinConnects(k, s).kotlin.end)
        fun folderK(title: String) = k.lib.store.allFolders().single { it.title == title }.id
        val movedK = k.lib.notebooks("Movida").single()
        val otherK = k.lib.notebooks("Otra").single()
        assertEquals(folderK("Origen"), movedK.folderId)

        run("mv", moved, "--folder", destino, "--home", s.home)
        s.stroke(moved, 60)
        s.stroke(other, 60)
        val cut = kotlinConnectsThrough(k, s, { CutAfterSentReceipts(it, 1) })
        assertNotEquals(SyncSessionSummary.End.Done, cut.kotlin.end)
        assertEquals("one part before the cut", 1, cut.kotlin.received.values.count { it == SyncReceiptOutcome.Committed })
        assertEquals(1, k.lib.notebooks("Movida").size)

        assertEquals(SyncSessionSummary.End.Done, kotlinConnects(k, s).kotlin.end)
        assertEquals(listOf(movedK.id), k.lib.notebooks("Movida").map { it.id })
        assertEquals("single placement, in the destination", folderK("Destino"), k.lib.store.notebook(movedK.id)?.folderId)
        assertEquals(folderK("Origen"), k.lib.store.notebook(otherK.id)?.folderId)
        assertEquals(2, k.lib.elementCount(movedK))
        assertEquals(2, k.lib.elementCount(otherK))
        assertTrue(k.service.engine.reviews().isEmpty())
        assertEquals(0L, kotlinConnects(k, s).bytes())
        assertEquals(0L, swiftConnects(k, s).bytes())
    }

    /** The Swift sender cuts the connection mid-DATA; the Kotlin receiver resumes from its verified prefix. */
    @Test fun interruptedTransferResumes() {
        requireCli()
        val s = SwiftLib("swift")
        val k = KotlinLib("kotlin")
        kotlinScans(k, s)
        val pdf = LargePdf.write(File(root, "clase.pdf"), 3_000_000)
        run("import", pdf.path, "--home", s.home)
        val x = s.notebooks("clase").single()
        run("sync", "grant", "--home", s.home, "--peer", k.pin.value, "--notebook", x)
        k.service.approve(s.pin)
        val cut = kotlinConnects(k, s, "--close-before-binary", "6")
        assertNotEquals(SyncSessionSummary.End.Done, cut.kotlin.end)
        assertTrue(k.service.engine.allPendingTransfers().sumOf { it.received } > 0)
        assertTrue(k.lib.notebooks("clase").isEmpty())
        val resumed = kotlinConnects(k, s)
        assertEquals(SyncSessionSummary.End.Done, resumed.kotlin.end)
        assertTrue("resumed from the prefix", resumed.kotlin.bytesIn < pdf.length())
        assertTrue(cut.kotlin.bytesIn + resumed.kotlin.bytesIn <= pdf.length() + 64 * 1024)
        assertEquals(1, k.lib.notebooks("clase").size)
    }

    /** One pen stroke on a large PDF (20 MB, LIBRETA_SYNC_PDF_BYTES to change) moves only records. */
    @Test fun penStrokeOnLargePdf() {
        requireCli()
        val size = System.getenv("LIBRETA_SYNC_PDF_BYTES")?.toIntOrNull() ?: 20_000_000
        val s = SwiftLib("swift")
        val k = KotlinLib("kotlin")
        kotlinScans(k, s)
        val pdf = LargePdf.write(File(root, "libro.pdf"), size)
        run("import", pdf.path, "--home", s.home)
        val x = s.notebooks("libro").single()
        run("sync", "grant", "--home", s.home, "--peer", k.pin.value, "--notebook", x)
        k.service.approve(s.pin)
        val t0 = System.nanoTime()
        val first = kotlinConnects(k, s)
        val firstMillis = (System.nanoTime() - t0) / 1_000_000
        assertTrue(first.kotlin.bytesIn >= size - 1024)
        s.stroke(x)
        val stroke = kotlinConnects(k, s)
        assertEquals(SyncSessionSummary.End.Done, stroke.kotlin.end)
        assertTrue("only records: ${stroke.kotlin.bytesIn}", stroke.kotlin.bytesIn in 1 until 64 * 1024)
        assertEquals(1, k.lib.elementCount(k.lib.notebooks("libro").single()))
        val rt = Runtime.getRuntime()
        println(
            "sync-perf pdf_bytes=$size first_wire_bytes=${first.kotlin.bytesIn} first_ms=$firstMillis " +
                "stroke_wire_bytes=${stroke.kotlin.bytesIn} jvm_used_mb=${(rt.totalMemory() - rt.freeMemory()) shr 20}",
        )
    }

    /** PRD «A → B → C» with A and C Swift CLI libraries and B Kotlin, then C → A: converges, no repeats, no loop. */
    @Test fun multiHopSwiftKotlinSwift() {
        requireCli()
        val a = SwiftLib("a")
        val b = KotlinLib("b")
        val c = SwiftLib("c")
        kotlinScans(b, a)
        swiftScans(b, c)
        val show = Background(listOf("sync", "pair", "--show-qr", "--home", a.home, "--timeout", "60"))
        run("sync", "pair", "--qr", show.value("uri"), "--home", c.home)
        assertEquals(0, show.exit())

        val x = a.newNotebook("Viaje")
        a.stroke(x)
        run("sync", "grant", "--home", a.home, "--peer", b.pin.value, "--notebook", x)
        b.service.approve(a.pin)
        assertEquals(SyncSessionSummary.End.Done, kotlinConnects(b, a).kotlin.end)
        val onB: Notebook = b.lib.notebooks("Viaje").single()

        b.service.propose(c.pin, listOf(b.service.rootOfNotebook(onB.id)))
        run("sync", "approve", "--home", c.home, "--peer", b.pin.value)
        assertEquals("done", swiftConnects(b, c).swift["end"])
        val onC = c.notebooks("Viaje").single()

        run("sync", "grant", "--home", c.home, "--peer", a.pin.value, "--notebook", onC)
        run("sync", "approve", "--home", a.home, "--peer", c.pin.value)
        val closing = swiftToSwift(c, a)
        assertEquals("done", closing["end"])
        assertEquals("0", closing["bytes_out"])
        assertEquals(1, a.notebooks("Viaje").size)

        c.stroke(onC, 80)
        assertEquals("1/1", swiftToSwift(c, a)["sent"])
        assertEquals(2, a.elements(x))
        assertEquals(SyncSessionSummary.End.Done, kotlinConnects(b, a).kotlin.end)
        assertEquals(2, b.lib.elementCount(onB))
        assertEquals(0L, swiftConnects(b, c).bytes())
        assertEquals(0L, kotlinConnects(b, a).bytes())
        assertEquals("0", swiftToSwift(a, c)["bytes_in"])
        assertEquals(1, a.notebooks("Viaje").size)
        assertEquals(1, c.notebooks("Viaje").size)
        assertEquals(2, c.elements(onC))
        assertTrue(b.lib.store.notebook(onB.id) != null)
    }
}

/** A peer reference by pin, for [SyncLibrary.grantState]. */
private class SyncLibraryRef(val pin: Sha256Hex)

private fun SyncLibrary.grantState(other: SyncLibraryRef) = service.engine.grants(other.pin).lastOrNull()?.state
