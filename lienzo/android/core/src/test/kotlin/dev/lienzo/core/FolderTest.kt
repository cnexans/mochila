package dev.lienzo.core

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

/**
 * Folders (schema v4): organization-only containers of boards and folders, and moving boards between the root,
 * folders and boards (docs/SPEC.md «Folders»). Twin of FolderTests.swift.
 */
class FolderTest {
    private lateinit var home: File
    private lateinit var store: LienzoStore
    private val user = Actor.USER
    private val agent = "agent:test"

    @Before
    fun open() {
        home = Files.createTempDirectory("lienzo-folders-").toFile()
        store = LienzoStore(home)
        store.postsNotifications = false
    }

    @After
    fun close() {
        store.close()
        home.deleteRecursively()
    }

    private fun makeFolder(title: String, parent: String? = null, actor: String = user): Folder =
        store.write(actor) { it.createFolder(title, parent) }.value

    private fun makeBoard(title: String, parent: String? = null) = store.write(user) { it.createBoard(title, parent) }.value.board
    private fun boardIn(title: String, folder: String) = store.write(user) { it.createBoard(title, folderId = folder) }.value.board
    private fun note(boardId: String, text: String) = store.write(user) { it.addItem(boardId, NewItem.note(text)) }.value
    private fun move(board: String, destination: BoardDestination, actor: String = user): Board =
        store.write(actor) { it.moveBoard(board, destination) }.value
    private fun boardCards(boardId: String) = store.items(boardId).count { it.kind == ItemKind.BOARD }

    private inline fun expectError(code: LienzoErrorCode, body: () -> Unit) {
        try {
            body()
            fail("expected ${code.raw}")
        } catch (e: LienzoException) {
            assertEquals(e.toString(), code, e.code)
        }
    }

    @Test
    fun aVersion3LibraryMigratesKeepingItsBoards() {
        val board = makeBoard("Antes")
        store.close()
        LienzoStore(home).use { old ->
            for (sql in listOf("DROP TABLE folders", "DROP INDEX boards_folder", "ALTER TABLE boards DROP COLUMN folder_id", "PRAGMA user_version = 3")) {
                old.db.exec(sql)
            }
            assertEquals(3, old.db.scalarInt("PRAGMA user_version"))
        }
        store = LienzoStore(home)
        store.postsNotifications = false
        assertEquals(4, store.db.scalarInt("PRAGMA user_version"))
        assertEquals("Antes", store.board(board.id)?.title)
        assertNull(store.board(board.id)?.folderId)
        val f = makeFolder("Nueva")
        assertEquals(f.id, move(board.id, BoardDestination.InFolder(f.id)).folderId)
        assertEquals("ok", store.integrityCheck())
    }

    @Test
    fun createRenameAndListFoldersInTreeOrder() {
        val research = makeFolder("Investigación")
        val papers = makeFolder("Papers", research.id)
        makeFolder("Archivo")
        val b = store.write(user) { it.createBoard("Lecturas", folderId = papers.id) }.value
        assertNull("a board in a folder has no board card", b.card)
        assertEquals(papers.id, b.board.folderId)
        store.write(user) { it.renameFolder(papers.id, "Artículos") }
        val list = store.folderList()
        assertEquals(listOf("/Archivo", "/Investigación", "/Investigación/Artículos"), list.map { it.path })
        assertEquals(listOf(0, 0, 1), list.map { it.depth })
        assertEquals(1, list.first { it.folder.id == research.id }.folderCount)
        assertEquals(1, list.first { it.folder.id == papers.id }.boardCount)
        assertEquals(listOf(b.board.id), store.boardsInFolder(papers.id).map { it.id })
        assertEquals(emptyList<String>(), store.boardsInFolder(null).map { it.id })
        // Folders are not part of board paths.
        assertEquals("/Lecturas", store.path(b.board.id))
        expectError(LienzoErrorCode.INVALID) { makeFolder("a/b") }
        expectError(LienzoErrorCode.INVALID) { makeFolder("  ") }
        expectError(LienzoErrorCode.NOT_FOUND) { makeFolder("x", "nope222222") }
    }

    @Test
    fun folderChangesAreRecordedWithoutABoard() {
        val f = makeFolder("Carpeta")
        val change = store.changes(0).last()
        assertEquals(EntityType.FOLDER, change.entity)
        assertEquals(f.id, change.entityId)
        assertNull(change.boardId)
        assertEquals(ChangeOp.CREATE, change.op)
    }

    @Test
    fun resolveFolderByPathIdPrefixAndTitle() {
        val a = makeFolder("Investigación")
        val b = makeFolder("Papers", a.id)
        makeFolder("Papers")
        assertEquals(b.id, store.resolveFolder("/investigación/papers").id)
        assertEquals(b.id, store.resolveFolder(b.id).id)
        assertEquals(b.id, store.resolveFolder(b.id.take(6)).id)
        assertEquals(a.id, store.resolveFolder("Investigación").id)
        expectError(LienzoErrorCode.AMBIGUOUS) { store.resolveFolder("Papers") }
        expectError(LienzoErrorCode.NOT_FOUND) { store.resolveFolder("/Nada") }
        expectError(LienzoErrorCode.INVALID) { store.resolveFolder("/") }
        assertNull(store.resolveFolderParent("/"))
    }

    @Test
    fun movingAFolderIntoItselfOrADescendantIsACycle() {
        val a = makeFolder("A")
        val b = makeFolder("B", a.id)
        val c = makeFolder("C", b.id)
        expectError(LienzoErrorCode.CYCLE) { store.write(user) { it.moveFolder(a.id, a.id) } }
        expectError(LienzoErrorCode.CYCLE) { store.write(user) { it.moveFolder(a.id, c.id) } }
        store.write(user) { it.moveFolder(c.id, null) }
        assertNull(store.folder(c.id)?.parentId)
        store.write(user) { it.moveFolder(a.id, c.id) }
        assertEquals("/C/A/B", store.folderPath(b.id))
    }

    @Test
    fun movingABoardBetweenTheRootAFolderAndABoard() {
        val folder = makeFolder("Proyectos")
        val parent = makeBoard("Padre")
        val board = makeBoard("Hijo", parent.id)
        assertEquals(1, boardCards(parent.id))

        // Board → folder: becomes top-level, its board card leaves the parent.
        val inFolder = move(board.id, BoardDestination.InFolder(folder.id))
        assertNull(inFolder.parentId)
        assertEquals(folder.id, inFolder.folderId)
        assertEquals(0, boardCards(parent.id))
        assertEquals("/Hijo", store.path(board.id))

        // Folder → board: the folder is cleared and a board card appears on the new parent.
        val inBoard = move(board.id, BoardDestination.InBoard(parent.id))
        assertEquals(parent.id, inBoard.parentId)
        assertNull(inBoard.folderId)
        assertEquals(1, boardCards(parent.id))

        // Board → folder → root.
        move(board.id, BoardDestination.InFolder(folder.id))
        val atRoot = move(board.id, BoardDestination.Root)
        assertNull(atRoot.parentId)
        assertNull(atRoot.folderId)

        // A board cannot go into itself or a descendant; a folder target never makes a cycle.
        val grandchild = makeBoard("Nieto", board.id)
        expectError(LienzoErrorCode.CYCLE) { move(board.id, BoardDestination.InBoard(grandchild.id)) }
        expectError(LienzoErrorCode.NOT_FOUND) { move(board.id, BoardDestination.InFolder("nope222222")) }
        assertEquals("ok", store.integrityCheck())
    }

    @Test
    fun theBoardCardAMoveRemovesIsNotInTheTrash() {
        val folder = makeFolder("F")
        val parent = makeBoard("Padre")
        val board = makeBoard("Hijo", parent.id)
        move(board.id, BoardDestination.InFolder(folder.id))
        assertEquals(emptyList<TrashEntry>(), store.trashList())
        move(board.id, BoardDestination.InBoard(parent.id))
        move(board.id, BoardDestination.Root)
        assertEquals(emptyList<TrashEntry>(), store.trashList())
        // Deleting the board itself still trashes it with its card, as one entry.
        move(board.id, BoardDestination.InBoard(parent.id))
        store.write(user) { it.deleteBoard(board.id) }
        assertEquals(listOf(TrashEntry.Entity.BOARD), store.trashList().map { it.entity })
    }

    @Test
    fun moveBoardToParentNullKeepsTheFolderOfATopLevelBoard() {
        val folder = makeFolder("F")
        val board = boardIn("B", folder.id)
        val before = store.latestSeq()
        val same = store.write(user) { it.moveBoard(board.id, null) }.value
        assertEquals(folder.id, same.folderId)
        assertEquals("no change recorded", before, store.latestSeq())
        expectError(LienzoErrorCode.INVALID) {
            store.write(user) { it.createBoard("X", board.id, folderId = folder.id) }
        }
    }

    @Test
    fun movingABoardIntoAFolderKeepsWikiLinksResolving() {
        val folder = makeFolder("F")
        val parent = makeBoard("Padre")
        val child = makeBoard("Hijo", parent.id)
        val other = makeBoard("Otro")
        val n = note(other.id, "ver [[/Padre/Hijo]]")
        move(child.id, BoardDestination.InFolder(folder.id))
        val text = store.item(n.id)?.content?.text ?: ""
        assertFalse("the path link was rewritten: $text", text.contains("/Padre/Hijo"))
        val resolved = store.outgoingLinksFromItem(n.id).filter { it.kind == LinkKind.WIKI }.map { it.targetBoardId }
        assertEquals(listOf(child.id), resolved)
    }

    @Test
    fun deleteFolderDeletesEverythingInsideAndUndoBringsItBack() {
        val top = makeFolder("Top")
        val sub = makeFolder("Sub", top.id)
        val a = boardIn("A", top.id)
        val b = boardIn("B", sub.id)
        val child = makeBoard("Hijo", b.id)
        note(child.id, "nota")
        val outside = makeBoard("Fuera")
        val result = store.write(user) { it.deleteFolder(top.id) }
        assertEquals(setOf(top.id, sub.id), result.value.folders.toSet())
        assertEquals(setOf(a.id, b.id, child.id), result.value.boards.toSet())
        assertEquals("the note and the board card of Hijo", 2, result.value.items.size)
        assertNull(store.folder(top.id))
        assertNull(store.board(child.id))
        assertNotNull(store.board(outside.id))

        val report = store.write(user) { it.undoBatch(result.batch!!.id) }.value
        assertEquals(emptyList<UndoConflict>(), report.conflicts)
        assertEquals(top.id, store.folder(sub.id)?.parentId)
        assertEquals(sub.id, store.board(b.id)?.folderId)
        assertEquals(b.id, store.board(child.id)?.parentId)
        assertEquals(1, store.items(child.id).size)
        assertEquals("ok", store.integrityCheck())
    }

    @Test
    fun deletedFolderIsOneTrashEntryAndRestoreReturnsItsContents() {
        val parent = makeFolder("Padre")
        val folder = makeFolder("Carpeta", parent.id)
        val board = boardIn("Tablero", folder.id)
        val child = makeBoard("Hijo", board.id)
        store.write(user) { it.deleteFolder(folder.id) }
        val entries = store.trashList()
        assertEquals(1, entries.size)
        val entry = entries[0]
        assertEquals(TrashEntry.Entity.FOLDER, entry.entity)
        assertEquals(folder.id, entry.entityId)
        assertEquals(parent.id, entry.parentId)
        assertEquals("Carpeta", entry.title)

        store.write(user) { it.restoreTrash(entry.id) }
        assertEquals(parent.id, store.folder(folder.id)?.parentId)
        assertEquals(folder.id, store.board(board.id)?.folderId)
        assertEquals(board.id, store.board(child.id)?.parentId)
        assertEquals("the board card of Hijo is back", 1, boardCards(board.id))
        assertEquals(emptyList<TrashEntry>(), store.trashList())
    }

    @Test
    fun restoringAFolderWhoseParentIsGoneGoesToTheRoot() {
        val parent = makeFolder("Padre")
        val folder = makeFolder("Carpeta", parent.id)
        store.write(user) { it.deleteFolder(folder.id) }
        store.write(user) { it.deleteFolder(parent.id) }
        val entry = store.trashEntryForEntity(folder.id)!!
        store.write(user) { it.restoreTrash(entry.id) }
        assertNotNull(store.folder(folder.id))
        assertNull(store.folder(folder.id)?.parentId)
    }

    @Test
    fun aRestoredBoardReturnsToItsFolderOrToTheRootWhenTheFolderIsGone() {
        val folder = makeFolder("F")
        val board = boardIn("B", folder.id)
        store.write(user) { it.deleteBoard(board.id) }
        val entry = store.trashEntryForEntity(board.id)!!
        store.write(user) { it.restoreTrash(entry.id) }
        assertEquals(folder.id, store.board(board.id)?.folderId)

        store.write(user) { it.deleteBoard(board.id) }
        store.write(user) { it.deleteFolder(folder.id) }
        val again = store.trashEntryForEntity(board.id)!!
        store.write(user) { it.restoreTrash(again.id) }
        assertNotNull(store.board(board.id))
        assertNull(store.board(board.id)?.folderId)
    }

    @Test
    fun undoingAFolderCreationKeepsAFolderThatGotBoardsLater() {
        val created = store.write(user) { it.createFolder("F") }
        val folder = created.value
        store.write(user) { it.createBoard("B", folderId = folder.id) }
        val report = store.write(user) { it.undoBatch(created.batch!!.id) }.value
        assertEquals(listOf(folder.id), report.conflicts.map { it.entityId })
        assertNotNull(store.folder(folder.id))
    }

    @Test
    fun undoingAMoveIntoAFolderWhoseFolderIsGoneLeavesTheBoardAtTheRoot() {
        val f1 = makeFolder("Uno")
        val f2 = makeFolder("Dos")
        val board = boardIn("B", f1.id)
        val moved = store.write(user) { it.moveBoard(board.id, BoardDestination.InFolder(f2.id)) }
        // Uno goes away with nothing in it.
        store.write(user) { it.deleteFolder(f1.id) }
        store.write(user) { it.undoBatch(moved.batch!!.id) }
        assertNotNull(store.board(board.id))
        assertNull(store.board(board.id)?.folderId)
    }

    @Test
    fun agentsFollowTheBoardPermissionInsideAFolder() {
        val folder = makeFolder("F", actor = agent)
        val board = boardIn("B", folder.id)
        store.write(user) { it.setPermission(board.id, BoardPermission.READONLY) }
        expectError(LienzoErrorCode.READONLY) { store.write(agent) { it.deleteFolder(folder.id) } }
        assertNotNull("the whole delete rolled back", store.folder(folder.id))
        expectError(LienzoErrorCode.READONLY) { move(board.id, BoardDestination.Root, actor = agent) }
        store.write(agent) { it.renameFolder(folder.id, "G") }
        assertEquals("G", store.folder(folder.id)?.title)
    }

    @Test
    fun archivesNeverCarryTheFolder() {
        val folder = makeFolder("F")
        val board = boardIn("B", folder.id)
        val archive = store.exportArchive(board.id)
        assertNull(archive.boards.first().folderId)
        assertFalse(Json.encode(archive.toJson()).contains("folderId"))
        val crafted = archive.copy(boards = archive.boards.map { it.copy(folderId = folder.id) })
        val imported = store.write(user) { it.importArchive(crafted, null) }.value
        assertNull(store.board(imported.rootBoardId)?.folderId)
    }

    @Test
    fun aFolderChangeAloneMarksNoBoardDirtyForSync() {
        val folder = makeFolder("F")
        val board = makeBoard("B")
        store.db.run("UPDATE sync_tracking SET enabled = 1 WHERE id = 1")
        store.db.run("DELETE FROM sync_dirty")
        move(board.id, BoardDestination.InFolder(folder.id))
        assertEquals(0, store.db.scalarInt("SELECT COUNT(*) FROM sync_dirty"))
        store.write(user) { it.renameBoard(board.id, "C") }
        assertEquals(1, store.db.scalarInt("SELECT COUNT(*) FROM sync_dirty"))
    }

    @Test
    fun boardJsonOmitsANullFolderAndCarriesASetOne() {
        val folder = makeFolder("F")
        val root = makeBoard("Raíz")
        val inFolder = boardIn("Dentro", folder.id)
        assertFalse(Json.encode(root.toJson()).contains("folderId"))
        assertTrue(Json.encode(inFolder.toJson()).contains("\"folderId\":\"${folder.id}\""))
        assertFalse(Json.encode(folder.toJson()).contains("parentId"))
        assertEquals(inFolder, Board.fromJson(inFolder.toJson()))
        assertEquals(folder, Folder.fromJson(folder.toJson()))
    }
}
