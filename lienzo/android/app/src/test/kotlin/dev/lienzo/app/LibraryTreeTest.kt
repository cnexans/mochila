package dev.lienzo.app

import dev.lienzo.core.Board
import dev.lienzo.core.BoardListEntry
import dev.lienzo.core.Folder
import dev.lienzo.core.FolderListEntry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The board tree with folders and the «Mover a…» picker (docs/SPEC.md «Folders», «Apps»). */
class LibraryTreeTest {
    // Library:
    //   /Investigación (folder)
    //       /Investigación/Papers (folder)
    //           Lecturas (board) ─ Capítulo (sub-board)
    //       Ideas (board, in Investigación)
    //   Archivo (folder, empty)
    //   Principal (board at the root) ─ Hijo (sub-board)
    private val inv = Folder(id = "fold222inv", title = "Investigación")
    private val papers = Folder(id = "fold222pap", title = "Papers", parentId = inv.id)
    private val arch = Folder(id = "fold222arc", title = "Archivo")
    private val folders = listOf(
        FolderListEntry(arch, "/Archivo", 0, 0, 0),
        FolderListEntry(inv, "/Investigación", 0, 1, 1),
        FolderListEntry(papers, "/Investigación/Papers", 1, 0, 1),
    )
    private val ideas = Board(id = "board2idea", title = "Ideas", folderId = inv.id)
    private val lecturas = Board(id = "board2lect", title = "Lecturas", folderId = papers.id)
    private val capitulo = Board(id = "board2capi", title = "Capítulo", parentId = lecturas.id)
    private val principal = Board(id = "board2prin", title = "Principal")
    private val hijo = Board(id = "board2hijo", title = "Hijo", parentId = principal.id)

    // boardList order: roots by title, each followed by its sub-boards.
    private val boards = listOf(
        BoardListEntry(ideas, "/Ideas", 0, 2, 0),
        BoardListEntry(lecturas, "/Lecturas", 0, 5, 1),
        BoardListEntry(capitulo, "/Lecturas/Capítulo", 1, 3, 0),
        BoardListEntry(principal, "/Principal", 0, 1, 1),
        BoardListEntry(hijo, "/Principal/Hijo", 1, 0, 0),
    )

    private val rows = LibraryTree.rows(boards, folders)

    private fun describe(rows: List<TreeRow>) = rows.map { "  ".repeat(it.depth) + it.title }

    @Test
    fun foldersComeFirstInEveryContainerThenBoardsWithTheirSubBoards() {
        assertEquals(
            listOf(
                "Archivo",
                "Investigación",
                "  Papers",
                "    Lecturas",
                "      Capítulo",
                "  Ideas",
                "Principal",
                "  Hijo",
            ),
            describe(rows),
        )
        assertTrue(rows[1] is TreeRow.FolderRow && rows[1].hasChildren)
        assertTrue("an empty folder has no disclosure", !rows[0].hasChildren)
    }

    @Test
    fun aBoardInAMissingFolderIsAtTheRoot() {
        val lost = Board(id = "board2lost", title = "Perdido", folderId = "gone222222")
        val r = LibraryTree.rows(boards + BoardListEntry(lost, "/Perdido", 0, 0, 0), folders)
        assertEquals(0, r.first { it.id == lost.id }.depth)
        assertEquals(lost.id, r.last().id)
    }

    @Test
    fun collapsingAFolderHidesWhatIsInsideIt() {
        val visible = LibraryTree.visible(rows, setOf(TreeRow.folderKey(inv.id)))
        assertEquals(listOf("Archivo", "Investigación", "Principal", "  Hijo"), describe(visible))
        // A board id never collapses a folder that happens to be keyed alike.
        assertEquals(describe(rows), describe(LibraryTree.visible(rows, setOf(inv.id))))
    }

    @Test
    fun filteringMatchesFoldersAndBoardsByTitleOrPath() {
        assertEquals(listOf("Investigación", "Papers"), LibraryTree.filter(rows, "investig").map { it.title })
        assertEquals(listOf("Capítulo"), LibraryTree.filter(rows, "capít").map { it.title })
    }

    @Test
    fun movingABoardDisablesItselfAndItsSubBoards() {
        val d = LibraryTree.destinations(rows, MoveSubject.Board(lecturas.id, lecturas.title))
        val enabled = d.associate { (it.id ?: "root") to it.enabled }
        assertEquals("Biblioteca (raíz)", d.first().title)
        assertEquals(true, enabled["root"])
        assertEquals(false, enabled[lecturas.id])
        assertEquals(false, enabled[capitulo.id])
        assertEquals(true, enabled[papers.id])
        assertEquals(true, enabled[arch.id])
        assertEquals(true, enabled[principal.id])
        assertEquals(true, enabled[hijo.id])
        // Indented as the tree, under the root.
        assertEquals(listOf(0, 1, 1, 2, 3, 4, 2, 1, 2), d.map { it.depth })
    }

    @Test
    fun movingAFolderDisablesItselfTheFoldersInsideAndEveryBoard() {
        val d = LibraryTree.destinations(rows, MoveSubject.Folder(inv.id, inv.title))
        val enabled = d.associate { (it.id ?: "root") to it.enabled }
        assertEquals(true, enabled["root"])
        assertEquals(true, enabled[arch.id])
        assertEquals(false, enabled[inv.id])
        assertEquals(false, enabled[papers.id])
        for (b in boards) assertEquals(b.board.title, false, enabled[b.board.id])
        val kinds = d.groupBy { it.kind }.mapValues { it.value.size }
        assertEquals(mapOf(MoveDestination.Kind.ROOT to 1, MoveDestination.Kind.FOLDER to 3, MoveDestination.Kind.BOARD to 5), kinds)
    }

    @Test
    fun deletingAFolderCountsEverythingInsideIt() {
        assertEquals(FolderContents(folders = 2, boards = 3, cards = 10), LibraryTree.contents(rows, inv.id))
        assertEquals(FolderContents(folders = 1, boards = 0, cards = 0), LibraryTree.contents(rows, arch.id))
        assertEquals(listOf(lecturas.id, capitulo.id, ideas.id), LibraryTree.boardIds(rows, inv.id))
    }

    @Test
    fun folderDeletionConfirmationInSpanish() {
        assertEquals("Se eliminarán 2 carpetas, 3 tableros y 12 tarjetas", Formatting.folderDeletion(FolderContents(2, 3, 12)))
        assertEquals("Se eliminará 1 carpeta", Formatting.folderDeletion(FolderContents(1, 0, 0)))
        assertEquals("Se eliminarán 1 carpeta y 1 tablero", Formatting.folderDeletion(FolderContents(1, 1, 0)))
        assertEquals("Se eliminarán 1 carpeta, 2 tableros y 1 tarjeta", Formatting.folderDeletion(FolderContents(1, 2, 1)))
    }
}
