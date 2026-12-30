package dev.lienzo.core

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** Twin of SyncCaptureTests.swift: schema v2 change capture through every write funnel. */
class SyncCaptureTest {
    private lateinit var home: File
    private lateinit var store: LienzoStore
    private val agent = "agent:test"

    @Before
    fun open() {
        home = Files.createTempDirectory("lienzo-sync-capture-").toFile()
        store = LienzoStore(home)
        store.postsNotifications = false
    }

    @After
    fun close() {
        store.close()
        home.deleteRecursively()
    }

    private fun board(title: String) = store.write(Actor.USER) { it.createBoard(title) }.value.board
    private fun note(boardId: String, text: String, actor: String = Actor.USER) = store.write(actor) { it.addItem(boardId, NewItem.note(text)) }

    /** Twin of testSyncMakesCommitsDurable: NORMAL until sync is enabled or a sync transaction runs, then FULL. */
    @Test
    fun syncMakesCommitsDurable() {
        fun level(s: LienzoStore) = s.db.queryOne("PRAGMA synchronous")?.long("synchronous")
        assertEquals(1L, level(store))
        store.setSyncTracking(true)
        assertEquals(2L, level(store))
        LienzoStore(home).use { other ->
            assertEquals(1L, level(other))
            other.syncTransaction { other.syncExecute("UPDATE sync_tracking SET enabled = enabled") }
            assertEquals(2L, level(other))
        }
    }

    @Test
    fun schemaHasCaptureAndTrashTables() {
        assertEquals(4, LienzoVersion.SCHEMA)
        for (t in listOf("sync_tracking", "sync_generation", "sync_dirty", "trash", "trash_members", "folders")) {
            assertEquals(t, 1, store.db.scalarInt("SELECT COUNT(*) FROM sqlite_master WHERE name = ?", t))
        }
    }

    @Test
    fun nothingIsRecordedWhileTrackingIsOff() {
        val b = board("A")
        note(b.id, "hola")
        assertEquals(0L, store.syncGeneration())
        assertEquals(emptyList<String>(), store.syncDirtyBoards(0))
        assertFalse(store.syncTrackingEnabled())
    }

    @Test
    fun oneGenerationPerOuterWriteAndNestedWritesJoin() {
        val b = board("A")
        val c = board("B")
        store.setSyncTracking(true)
        store.write(Actor.USER) { w ->
            w.addItem(b.id, NewItem.note("uno"))
            store.write(Actor.USER) { w2 -> w2.addItem(c.id, NewItem.note("dos")) }
        }
        assertEquals(1L, store.syncGeneration())
        assertEquals(setOf(b.id, c.id), store.syncDirtyBoards(0).toSet())
        note(b.id, "tres")
        assertEquals(2L, store.syncGeneration())
        assertEquals(listOf(b.id), store.syncDirtyBoards(1))
    }

    @Test
    fun columnChildLayoutIsNotDirtyButTheColumnIs() {
        val b = board("A")
        val col = store.write(Actor.USER) { it.addColumn(b.id, "Col") }.value
        store.write(Actor.USER) { it.addItem(b.id, NewItem(ItemKind.NOTE, ItemContent(text = "x"), columnId = col.id)) }
        val other = board("Otro")
        store.setSyncTracking(true)
        val g = store.syncGeneration()
        store.write(Actor.USER) { it.layoutColumn(col.id) }
        assertEquals(g, store.syncGeneration())
        store.write(Actor.USER) { it.editItem(col.id, ItemPatch(x = 500.0, y = 500.0)) }
        assertEquals(listOf(b.id), store.syncDirtyBoards(g))
        assertFalse(store.syncDirtyBoards(g).contains(other.id))
    }

    @Test
    fun agentPendingAcceptAndDiscardMarkTheBoard() {
        val b = board("A")
        store.write(Actor.USER) { it.setPermission(b.id, BoardPermission.CONFIRM) }
        store.setSyncTracking(true)
        val pending = note(b.id, "propuesta", agent)
        assertEquals(BatchStatus.PENDING, pending.batch?.status)
        var g = store.syncGeneration()
        store.write(Actor.USER) { it.acceptBatch(pending.batch!!.id) }
        assertEquals(g + 1, store.syncGeneration())
        assertEquals(listOf(b.id), store.syncDirtyBoards(g))
        val second = note(b.id, "otra", agent)
        g = store.syncGeneration()
        store.write(Actor.USER) { it.discardBatch(second.batch!!.id) }
        assertEquals(listOf(b.id), store.syncDirtyBoards(g))
    }

    @Test
    fun undoImportAndLinkPreviewContinuationMarkDirty() {
        val b = board("A")
        store.setSyncTracking(true)
        val added = note(b.id, "x")
        var g = store.syncGeneration()
        store.write(Actor.USER) { it.undoBatch(added.batch!!.id) }
        assertEquals(listOf(b.id), store.syncDirtyBoards(g))
        val archive = store.exportArchive(b.id)
        g = store.syncGeneration()
        val imported = store.write(Actor.USER) { it.importArchive(archive, b.id) }.value
        assertTrue(store.syncDirtyBoards(g).contains(imported.rootBoardId))
        assertTrue(store.syncDirtyBoards(g).contains(b.id))
        val link = store.write(Actor.USER) { it.addLink(b.id, "https://example.com/a") }
        g = store.syncGeneration()
        val preview = LinkPreview("https://example.com/a", source = LinkPreviewSource.HTML).apply { title = "Ejemplo" }
        val outcome = store.writeLinkPreview(link.value.id, preview, Actor.USER, continuing = link.batch?.id)
        assertEquals(1, outcome.changeCount)
        assertEquals(listOf(b.id), store.syncDirtyBoards(g))
    }

    @Test
    fun crossBoardMoveMarksBothBoards() {
        val a = board("A")
        val b = board("B")
        val n = note(a.id, "mover").value
        store.setSyncTracking(true)
        store.write(Actor.USER) { it.moveItems(listOf(n.id), MoveTarget.ToBoard(b.id, Placement.Auto)) }
        assertEquals(listOf(a.id, b.id).sorted(), store.syncDirtyBoards(0))
    }

    /** Twin of PermissionTests.testSyncAppliesAreNoAgentPresence (BatchTests.swift): a `sync:` batch is never agent presence. */
    @Test
    fun syncAppliesAreNoAgentPresence() {
        val b = board("Sync")
        note(b.id, "from the iPad", actor = "sync:0123456789ab")
        assertEquals(null, store.lastAgentBatch(60.0))
        val mine = note(b.id, "agent", actor = agent)
        note(b.id, "again", actor = "sync:0123456789ab")
        assertEquals(mine.batch?.id, store.lastAgentBatch(60.0)?.id)
    }
}
