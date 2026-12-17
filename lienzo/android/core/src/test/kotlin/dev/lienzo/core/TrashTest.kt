package dev.lienzo.core

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** Twin of TrashTests.swift (M28). */
class TrashTest {
    private lateinit var home: File
    private lateinit var store: LienzoStore

    @Before
    fun open() {
        home = Files.createTempDirectory("lienzo-trash-").toFile()
        store = LienzoStore(home)
        store.postsNotifications = false
    }

    @After
    fun close() {
        store.close()
        home.deleteRecursively()
    }

    private fun board(title: String, parent: String? = null) = store.write(Actor.USER) { it.createBoard(title, parent) }.value.board
    private fun note(boardId: String, text: String) = store.write(Actor.USER) { it.addItem(boardId, NewItem.note(text)) }.value

    private fun expectNotFound(body: () -> Unit) {
        try {
            body()
            fail("expected not_found")
        } catch (e: LienzoException) {
            assertEquals(LienzoErrorCode.NOT_FOUND, e.code)
        }
    }

    @Test
    fun deletingABoardTrashesItsSubtreeAsOneEntryAndRestoreReattachesIt() {
        val parent = board("Padre")
        val child = board("Hijo", parent.id)
        val grandchild = board("Nieto", child.id)
        val a = note(child.id, "uno")
        val b = note(child.id, "dos")
        store.write(Actor.USER) { w ->
            w.connect(a.id, b.id)
            val column = w.addItem(child.id, NewItem(ItemKind.COLUMN, ItemContent.column("Col")))
            w.addItem(child.id, NewItem(ItemKind.NOTE, ItemContent.note("en columna"), columnId = column.id))
        }
        val card = store.items(parent.id).first { it.kind == ItemKind.BOARD && it.content.linkedBoardId == child.id }
        store.write(Actor.USER) { it.deleteBoard(child.id) }
        val entries = store.trashList()
        assertEquals(1, entries.size)
        val entry = entries[0]
        assertEquals(TrashEntry.Entity.BOARD, entry.entity)
        assertEquals(child.id, entry.entityId)
        assertEquals(parent.id, entry.parentId)
        assertEquals(card.id, entry.cardId)
        assertEquals("Hijo", entry.title)
        assertNull(store.board(grandchild.id))

        store.write(Actor.USER) { it.restoreTrash(entry.id) }
        assertEquals(parent.id, store.board(child.id)?.parentId)
        assertEquals(child.id, store.board(grandchild.id)?.parentId)
        assertEquals(5, store.items(child.id).size)
        assertEquals(1, store.connections(child.id).size)
        assertNotNull(store.item(card.id))
        assertEquals(1, store.items(parent.id).count { it.kind == ItemKind.BOARD })
        assertTrue(store.trashList().isEmpty())
        expectNotFound { store.write(Actor.USER) { it.restoreTrash(entry.id) } }
        assertEquals("ok", store.integrityCheck())
    }

    @Test
    fun restoreGoesToTheRootWhenTheParentIsGone() {
        val parent = board("Padre")
        val child = board("Hijo", parent.id)
        store.write(Actor.USER) { it.deleteBoard(child.id) }
        store.write(Actor.USER) { it.deleteBoard(parent.id) }
        val entry = store.trashEntryForEntity(child.id)!!
        store.write(Actor.USER) { it.restoreTrash(entry.id) }
        assertNotNull(store.board(child.id))
        assertNull(store.board(child.id)?.parentId)
        assertNull(store.board(parent.id))
    }

    @Test
    fun deletingACardTrashesItWithItsConnections() {
        val b = board("A")
        val x = note(b.id, "uno")
        val y = note(b.id, "dos")
        store.write(Actor.USER) { it.connect(x.id, y.id) }
        store.write(Actor.USER) { it.delete(listOf(x.id)) }
        val entry = store.trashList().first()
        assertEquals(TrashEntry.Entity.ITEM, entry.entity)
        assertEquals("uno", entry.title)
        store.write(Actor.USER) { it.restoreTrash(entry.id) }
        assertNotNull(store.item(x.id))
        assertEquals(1, store.connections(b.id).size)
    }

    @Test
    fun undoIsNotTrashAndUndoingADeleteRetiresTheEntry() {
        val b = board("A")
        val created = store.write(Actor.USER) { it.addItem(b.id, NewItem.note("uno")) }
        store.write(Actor.USER) { it.undoBatch(created.batch!!.id) }
        assertTrue(store.trashList().isEmpty())
        val n = note(b.id, "dos")
        val deletion = store.write(Actor.USER) { it.delete(listOf(n.id)) }
        assertEquals(1, store.trashList().size)
        store.write(Actor.USER) { it.undoBatch(deletion.batch!!.id) }
        assertTrue(store.trashList().isEmpty())
    }

    @Test
    fun purgeKeepsMarkersButEndsRestore() {
        val b = board("A")
        store.write(Actor.USER) { it.deleteBoard(b.id) }
        val entry = store.trashList().first()
        store.write(Actor.USER) { it.purgeTrash(entry.id) }
        assertTrue(store.trashList().isEmpty())
        assertNotNull(store.board(b.id, includeDeleted = true))
        expectNotFound { store.write(Actor.USER) { it.restoreTrash(entry.id) } }
    }
}
