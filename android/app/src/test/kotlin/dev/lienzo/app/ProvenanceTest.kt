package dev.lienzo.app

import dev.lienzo.core.Board
import dev.lienzo.core.Connection
import dev.lienzo.core.EntityType
import dev.lienzo.core.Item
import dev.lienzo.core.ItemKind
import dev.lienzo.core.LienzoArchive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * Agent authorship of imported boards, cards and connections survives restarts, ends when the entity is edited,
 * and travels back on export.
 */
class ProvenanceTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private fun item(id: String, by: String, version: Int = 1) = Item(id = id, boardId = "b", kind = ItemKind.NOTE, updatedBy = by, version = version)
    private fun conn(id: String, by: String, version: Int = 1) = Connection(id = id, boardId = "b", fromId = "x", toId = "y", updatedBy = by, version = version)
    private fun board(id: String, by: String, version: Int = 1) = Board(id = id, title = "T$id", updatedBy = by, version = version)

    /** Library state after the import: every entity at version 1 (the core stamps the importing user). */
    private fun versions(vararg live: Pair<EntityType, String>): (EntityType, String) -> Int? = { e, id -> if ((e to id) in live) 1 else null }

    @Test
    fun recordsAgentCardsAndRestoresThemOnExport() {
        val file = File(tmp.root, "lib/${Provenance.FILE_NAME}")
        val archive = LienzoArchive("b0", listOf(Board(id = "b0", title = "T")), listOf(item("a1", "agent:claude-code"), item("u1", "user")), emptyList(), emptyList())
        val imported = listOf(item("A1", "user"), item("U1", "user"))
        val p = Provenance(file)
        assertEquals(1, p.recordImport(archive, mapOf("a1" to "A1", "u1" to "U1", "b0" to "B0"), "batch1", 10.0, version = versions(EntityType.ITEM to "A1", EntityType.ITEM to "U1", EntityType.BOARD to "B0")))

        val reloaded = Provenance(file)
        assertEquals(setOf("A1"), reloaded.active(imported).keys)
        assertEquals("agent:claude-code", reloaded.active(imported).getValue("A1").actor)
        assertEquals(setOf("A1"), reloaded.forBatch("batch1").keys)

        val exported = reloaded.restoreAuthorship(LienzoArchive("b", emptyList(), imported, emptyList(), emptyList()))
        assertEquals(listOf("agent:claude-code", "user"), exported.items.map { it.updatedBy })

        // Edited by the user: no longer Claude's card.
        val edited = listOf(item("A1", "user", version = 2))
        assertTrue(reloaded.active(edited).isEmpty())
        assertEquals("user", reloaded.restoreAuthorship(LienzoArchive("b", emptyList(), edited, emptyList(), emptyList())).items[0].updatedBy)
        reloaded.prune { e, id -> if (e == EntityType.ITEM) edited.firstOrNull { it.id == id }?.version else null }
        assertTrue(Provenance(file).forBatch("batch1").isEmpty())
    }

    /** Mac → Android → Mac: a connection and a board written by an agent keep their author on export. */
    @Test
    fun connectionsAndBoardsKeepAgentAuthorship() {
        val file = File(tmp.root, "lib/${Provenance.FILE_NAME}")
        val archive = LienzoArchive(
            "b0",
            listOf(board("b0", "user"), board("b1", "agent:claude-code")),
            listOf(item("i1", "user")),
            listOf(conn("c1", "agent:claude-code"), conn("c2", "user")),
            emptyList(),
        )
        val idMap = mapOf("b0" to "B0", "b1" to "B1", "i1" to "I1", "c1" to "C1", "c2" to "C2")
        val live = versions(EntityType.BOARD to "B0", EntityType.BOARD to "B1", EntityType.ITEM to "I1", EntityType.CONNECTION to "C1", EntityType.CONNECTION to "C2")
        // Only cards count as "Claude's cards" (badge, Activity).
        assertEquals(0, Provenance(file).recordImport(archive, idMap, "batch1", 10.0, version = live))

        val reloaded = Provenance(file)
        val local = LienzoArchive(
            "B0", listOf(board("B0", "user"), board("B1", "user")), listOf(item("I1", "user")),
            listOf(conn("C1", "user"), conn("C2", "user")), emptyList(),
        )
        val exported = reloaded.restoreAuthorship(local)
        assertEquals(listOf("user", "agent:claude-code"), exported.boards.map { it.updatedBy })
        assertEquals(listOf("agent:claude-code", "user"), exported.connections.map { it.updatedBy })
        assertEquals(listOf("user"), exported.items.map { it.updatedBy })

        // Renamed board / relabelled connection (version 2): the user's now.
        val edited = local.copy(boards = listOf(board("B0", "user"), board("B1", "user", 2)), connections = listOf(conn("C1", "user", 2), conn("C2", "user")))
        val after = reloaded.restoreAuthorship(edited)
        assertTrue(after.boards.all { it.updatedBy == "user" })
        assertTrue(after.connections.all { it.updatedBy == "user" })

        // Pruning drops edited or deleted entities; untouched ones survive a reload.
        reloaded.prune { e, id -> if (e == EntityType.CONNECTION && id == "C1") 2 else 1 }
        val again = Provenance(file).restoreAuthorship(local)
        assertEquals(listOf("user", "agent:claude-code"), again.boards.map { it.updatedBy })
        assertEquals(listOf("user", "user"), again.connections.map { it.updatedBy })
    }

    /**
     * The view model reads marks inside store reads, and `version` reads the store: recording and pruning must not
     * hold the provenance lock while calling it (they used to deadlock an import with a refresh).
     */
    @Test
    fun versionLookupsRunWithoutTheProvenanceLock() {
        val p = Provenance(File(tmp.root, Provenance.FILE_NAME))
        val archive = LienzoArchive("b0", listOf(board("b0", "user")), listOf(item("a1", "agent:claude-code")), emptyList(), emptyList())
        fun otherThreadCanReadMarks(): Boolean {
            val t = Thread { p.active(listOf(item("A1", "user"))) }
            t.start()
            t.join(5_000)
            return !t.isAlive
        }
        var free = true
        p.recordImport(archive, mapOf("a1" to "A1", "b0" to "B0"), "batch1", 1.0) { _, _ -> free = free && otherThreadCanReadMarks(); 1 }
        assertTrue(free)
        p.prune { _, _ -> free = free && otherThreadCanReadMarks(); 1 }
        assertTrue(free)
    }

    /**
     * Two MainActivity instances (a `.lienzo` opened from another app's task) used to have one Provenance each: an
     * import in the second was invisible to the first, and the first's next save erased it from the file.
     */
    @Test
    fun twoInstancesOnTheSameLibraryKeepEachOthersMarks() {
        val file = File(tmp.root, "lib/${Provenance.FILE_NAME}")
        val a = Provenance(file)
        val b = Provenance(file)
        fun archive(prefix: String, n: Int) = LienzoArchive(
            "${prefix}b", listOf(board("${prefix}b", "user")), (1..n).map { item("$prefix$it", "agent:claude-code") }, emptyList(), emptyList(),
        )
        fun idMap(prefix: String, n: Int) = (1..n).associate { "$prefix$it" to "L$prefix$it" } + ("${prefix}b" to "L${prefix}b")
        val all: (EntityType, String) -> Int? = { _, _ -> 1 }

        assertEquals(5, b.recordImport(archive("y", 5), idMap("y", 5), "batchB", 1.0, version = all))
        val fromB = (1..5).map { item("Ly$it", "user") }
        assertEquals(5, a.active(fromB).size)
        assertEquals(5, a.forBatch("batchB").size)

        assertEquals(7, a.recordImport(archive("x", 7), idMap("x", 7), "batchA", 2.0, version = all))
        val reloaded = Provenance(file)
        assertEquals(5, reloaded.forBatch("batchB").size)
        assertEquals(7, reloaded.forBatch("batchA").size)
        assertEquals(7, b.forBatch("batchA").size)
        // Export from either window restores both imports' authorship.
        val local = LienzoArchive("Lyb", emptyList(), fromB + (1..7).map { item("Lx$it", "user") }, emptyList(), emptyList())
        assertTrue(b.restoreAuthorship(local).items.all { it.updatedBy == "agent:claude-code" })

        // Pruning in one instance does not resurrect or drop the other's marks.
        a.prune { _, id -> if (id == "Ly1") null else 1 }
        assertEquals(4, b.forBatch("batchB").size)
        assertEquals(7, Provenance(file).forBatch("batchA").size)
    }

    /**
     * The app records an import's marks inside its write transaction, before the rows are visible to other
     * connections: a prune running meanwhile (another view model opening the library) sees no such entities and
     * must not drop the marks. A rolled-back import drops its own marks.
     */
    @Test
    fun marksOfAnImportNotYetCommittedSurvivePruning() {
        val file = File(tmp.root, "lib/${Provenance.FILE_NAME}")
        val p = Provenance(file)
        val archive = LienzoArchive("b0", listOf(board("b0", "agent:claude-code")), listOf(item("a1", "agent:claude-code")), emptyList(), emptyList())
        val idMap = mapOf("a1" to "A1", "b0" to "B0")
        val local = LienzoArchive("B0", listOf(board("B0", "user")), listOf(item("A1", "user")), emptyList(), emptyList())

        assertEquals(1, p.recordImport(archive, idMap, "batch1", 1.0, version = { _, _ -> 1 }, uncommitted = true))
        // Already on disk (a process killed after the commit keeps them), already restored by an export.
        assertEquals(setOf("A1"), Provenance(file).forBatch("batch1").keys)
        assertTrue(p.restoreAuthorship(local).items.all { it.updatedBy == "agent:claude-code" })
        p.prune { _, _ -> null }
        assertEquals(setOf("A1"), p.forBatch("batch1").keys)

        // Committed: the marks are judged like any other from now on.
        p.importCommitted("batch1")
        p.prune { _, _ -> 1 }
        assertEquals(setOf("A1"), p.forBatch("batch1").keys)
        p.prune { _, _ -> null }
        assertTrue(p.forBatch("batch1").isEmpty())

        // Rolled back: its marks go away at once, on disk too; other imports' marks stay.
        p.recordImport(archive, mapOf("a1" to "X1", "b0" to "XB"), "keep", 2.0, version = { _, _ -> 1 })
        p.recordImport(archive, mapOf("a1" to "Y1", "b0" to "YB"), "failed", 3.0, version = { _, _ -> 1 }, uncommitted = true)
        p.importFailed("failed")
        val reloaded = Provenance(file)
        assertTrue(reloaded.forBatch("failed").isEmpty())
        assertEquals(setOf("X1"), reloaded.forBatch("keep").keys)
        assertEquals("user", reloaded.restoreAuthorship(local.copy(boards = listOf(board("YB", "user")))).boards.single().updatedBy)
    }

    /** The app's view models share one instance per library file. */
    @Test
    fun sharedInstancePerLibrary() {
        val dir = File(tmp.root, "lib").apply { mkdirs() }
        val p = Provenance.shared(File(dir, Provenance.FILE_NAME))
        assertTrue(p === Provenance.shared(File(File(dir, "../lib"), Provenance.FILE_NAME)))
        assertTrue(p !== Provenance.shared(File(tmp.root, "other/${Provenance.FILE_NAME}")))
    }

    /** Files written before boards and connections were tracked (version 1: items only) still load. */
    @Test
    fun readsTheItemsOnlyFormat() {
        val file = File(tmp.root, Provenance.FILE_NAME)
        file.writeText("""{"items":{"A1":{"actor":"agent:claude-code","batchId":"b","importedAt":1,"version":3}},"version":1}""")
        val p = Provenance(file)
        assertEquals("agent:claude-code", p.active(listOf(item("A1", "user", 3))).getValue("A1").actor)
    }
}
