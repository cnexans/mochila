package dev.lienzo.core

import kotlinx.coroutines.async
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** Kotlin-specific behavior of the port (the shared behavior is pinned by the conformance corpus). */
class StoreTest {
    private lateinit var home: File
    private lateinit var store: LienzoStore

    @Before
    fun open() {
        home = Files.createTempDirectory("lienzo-store-test-").toFile()
        store = LienzoStore(home)
    }

    @After
    fun close() {
        store.close()
        home.deleteRecursively()
    }

    private fun board(title: String = "Tablero"): String = store.write(Actor.USER) { it.createBoard(title) }.value.board.id

    private fun note(boardId: String, text: String, actor: String = Actor.USER): Item =
        store.write(actor) { it.addItem(boardId, NewItem.note(text)) }.value

    private inline fun expectError(code: LienzoErrorCode, body: () -> Unit): LienzoException {
        try {
            body()
        } catch (e: LienzoException) {
            assertEquals(e.message, code, e.code)
            return e
        }
        fail("expected a ${code.raw} error")
        throw AssertionError()
    }

    @Test
    fun libraryLocationHonorsLienzoHome() {
        val fallback = File("/nonexistent/default")
        assertEquals(File("/tmp/x").absoluteFile, LibraryLocation.resolve(fallback, mapOf("LIENZO_HOME" to "/tmp/x")).root)
        assertEquals(fallback, LibraryLocation.resolve(fallback, emptyMap()).root)
        assertEquals(fallback, LibraryLocation.resolve(fallback, mapOf("LIENZO_HOME" to "")).root)
        assertTrue(File(home, "lienzo.sqlite").exists())
    }

    @Test
    fun reopeningKeepsDataAndSchema() {
        val b = board("Persistente")
        val n = note(b, "hola")
        store.close()
        store = LienzoStore(home)
        assertEquals(LienzoVersion.SCHEMA, store.db.userVersion)
        assertEquals("hola", store.requireItem(n.id).content.text)
        assertEquals("Persistente", store.requireBoard(b).title)
        assertEquals("ok", store.integrityCheck())
    }

    @Test
    fun writesAreAtomic() {
        val b = board()
        val before = store.latestSeq()
        expectError(LienzoErrorCode.NOT_FOUND) {
            store.write(Actor.USER) { w ->
                w.addItem(b, NewItem.note("se deshace"))
                w.connect("nonexistent", "nonexisten")
            }
        }
        assertEquals(before, store.latestSeq())
        assertTrue(store.items(b).isEmpty())
    }

    @Test
    fun nestedWritesJoinTheOuterBatch() {
        val b = board()
        val r = store.write(Actor.USER) { w ->
            w.addItem(b, NewItem.note("uno"))
            store.write(Actor.USER) { inner -> inner.addItem(b, NewItem.note("dos")) }
            store.currentWriter
        }
        assertNotNull(r.value)
        assertEquals(2, store.changesInBatch(r.batch!!.id).size)
        assertNull(store.currentWriter)
    }

    @Test
    fun undoRestoresTheBatchOnce() {
        val b = board()
        val n = note(b, "original")
        val edit = store.write(Actor.USER) { it.editItem(n.id, ItemPatch(text = "cambiado")) }
        assertEquals("cambiado", store.requireItem(n.id).content.text)
        val report = store.write(Actor.USER) { it.undoBatch(edit.batch!!.id) }.value
        assertEquals(BatchStatus.UNDONE, report.status)
        assertTrue(report.conflicts.isEmpty())
        assertNotNull(report.undoBatchId)
        assertEquals("original", store.requireItem(n.id).content.text)
        assertEquals(BatchStatus.UNDONE, store.batch(edit.batch!!.id)!!.status)
        expectError(LienzoErrorCode.INVALID) { store.write(Actor.USER) { it.undoBatch(edit.batch!!.id) } }
    }

    @Test
    fun agentsRespectBoardPermissions() {
        val b = board("Protegido")
        store.write(Actor.USER) { it.setPermission(b, BoardPermission.READONLY) }
        expectError(LienzoErrorCode.READONLY) { note(b, "no", actor = "agent:test") }
        note(b, "el usuario sí puede")

        store.write(Actor.USER) { it.setPermission(b, BoardPermission.CONFIRM) }
        val pending = store.write("agent:test") { it.addItem(b, NewItem.note("propuesta")) }
        assertEquals(BatchStatus.PENDING, pending.batch!!.status)
        expectError(LienzoErrorCode.READONLY) { store.write("agent:test") { it.acceptBatch(pending.batch!!.id) } }
        store.write(Actor.USER) { it.acceptBatch(pending.batch!!.id) }
        assertEquals(BatchStatus.APPLIED, store.batch(pending.batch!!.id)!!.status)
        assertEquals(2, store.items(b).size)
    }

    @Test
    fun changeCursorDrainsInOrderAndFiltersByBoard() {
        val a = board("A")
        val b = board("B")
        val cursor = ChangeCursor(store)
        val all = ChangeCursor(store, boardId = null, pageSize = 2)
        val onlyA = ChangeCursor(store, boardId = a)
        note(a, "1")
        note(b, "2")
        note(a, "3")
        val drained = cursor.drain()
        assertEquals(3, drained.size)
        assertEquals(drained.map { it.seq }.sorted(), drained.map { it.seq })
        assertEquals(3, all.drain().size) // paged
        assertEquals(listOf("1", "3"), onlyA.drain().map { it.after?.get("content")?.get("text")?.stringValue })
        assertTrue(cursor.drain().isEmpty())
    }

    @Test
    fun changeFlowEmitsInProcessWrites() = runBlocking {
        val b = board()
        val since = store.latestSeq()
        // Polling is effectively off (1 min): new pages come from the in-process ChangeNotifier signal.
        val received = async {
            val got = ArrayList<Change>()
            withTimeout(10_000) {
                store.changeFlow(since = since, boardId = b, pollIntervalMs = 60_000).first { page ->
                    got += page.filter { it.entity == EntityType.ITEM }
                    got.size >= 2
                }
            }
            got
        }
        repeat(20) { yield() }
        Thread.sleep(200)
        note(b, "primera")
        note(board("Otro"), "ignorada")
        note(b, "segunda")
        val items = received.await()
        assertEquals(listOf("primera", "segunda"), items.map { it.after?.get("content")?.get("text")?.stringValue })
        assertTrue(items.all { b in it.affectedBoardIds })
    }

    @Test
    fun changeFlowPollsWritesFromAnotherConnection() = runBlocking {
        val b = board()
        val since = store.latestSeq()
        LienzoStore(home).use { other ->
            other.postsNotifications = false
            other.write(Actor.USER) { it.addItem(b, NewItem.note("desde otro proceso")) }
        }
        val page = withTimeout(10_000) { store.changeFlow(since = since, pollIntervalMs = 50).first() }
        assertEquals("desde otro proceso", page.single().after?.get("content")?.get("text")?.stringValue)
    }

    @Test
    fun assetsAreDedupedBySha256() {
        val bytes = File(ConformanceTest.root, "assets/pixel.png").readBytes()
        val a1 = store.importAsset(bytes, "pixel.png")
        val a2 = store.importAsset(bytes, "otro.png")
        assertEquals(a1.id, a2.id)
        assertEquals(AssetInspector.sha256(bytes), a1.id)
        assertEquals("image/png", a1.mime)
        assertTrue(store.assetFile(a1.id).exists())
        assertEquals(1, store.assets().size)
    }

    @Test
    fun noNetworkDisablesMetadataFetch() = runBlocking {
        // The test task sets LIENZO_NO_NETWORK=1: fetching must return nothing without touching the network.
        assertEquals("1", System.getenv("LIENZO_NO_NETWORK"))
        assertNull(LinkMetadataFetcher().fetch("https://example.com"))
        assertFalse(System.getenv("LIENZO_HOME").isNullOrEmpty())
    }
}
