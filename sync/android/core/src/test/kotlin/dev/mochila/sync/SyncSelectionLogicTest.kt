package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Twin of SyncUITests.testFolderCoversItsSubtreeAndNarrowingAChildUnchecksTheFolder (Apple SyncSelectionLogic). */
class SyncSelectionLogicTest {
    private fun id(n: Int) = WireUuid.parse("00000000-0000-4000-8000-%012d".format(n))!!

    private fun item(n: Int, title: String, parent: Int?, kind: SyncRootKind = SyncRootKind.DOCUMENT, selected: Boolean = false) =
        SyncSelectionItem(id(n), kind, title, parent?.let(::id), 1_000, selected)

    /** The adapter's alphabetical order, as the Lienzo android-android run offered it. */
    private val offered = listOf(
        item(1, "E2E Archivo", null),
        item(3, "E2E Capítulo", 2),
        item(2, "E2E Tesis", null),
    )

    @Test
    fun childFollowsItsParentNotTheAdapterOrder() {
        val ordered = SyncSelectionLogic.ordered(offered)
        assertEquals(listOf("E2E Archivo", "E2E Tesis", "E2E Capítulo"), ordered.map { it.item.title })
        assertEquals(listOf(0, 0, 1), ordered.map { it.depth })
    }

    @Test
    fun tickingAParentTicksItsSubtreeAndUntickingAChildClearsTheParent() {
        assertEquals(listOf(id(2), id(3)), SyncSelectionLogic.toggles(id(2), offered))
        val ticked = offered.map { if (it.id in setOf(id(2), id(3))) it.copy(selected = true) else it }
        assertEquals(listOf(id(3), id(2)), SyncSelectionLogic.toggles(id(3), ticked))
        assertEquals(listOf(id(2)), SyncSelectionLogic.roots(ticked).map { it.id })
        // The unrelated root is untouched either way.
        assertFalse(id(1) in SyncSelectionLogic.toggles(id(2), ticked))
    }

    @Test
    fun matchesTheAppleFixture() {
        // FakeSyncService.items(app: "libreta"): folder 10 with documents 11 and 12, top-level document 13.
        val items = listOf(
            item(10, "Primer cuatrimestre", null, SyncRootKind.FOLDER),
            item(11, "Álgebra", 10),
            item(12, "Análisis", 10),
            item(13, "Diario", null),
        )
        assertEquals(listOf(0, 1, 1, 0), SyncSelectionLogic.ordered(items).map { it.depth })
        assertEquals(listOf(id(10), id(11), id(12)), SyncSelectionLogic.toggles(id(10), items))
        val all = items.map { it.copy(selected = true) }
        assertEquals(listOf(id(12), id(10)), SyncSelectionLogic.toggles(id(12), all))
        assertEquals(listOf(id(10), id(11), id(12), id(13)), SyncSelectionLogic.togglesForAll(items))
        assertEquals(listOf(id(10), id(11), id(12), id(13)), SyncSelectionLogic.togglesForAll(all))
        assertEquals(listOf(id(10), id(13)), SyncSelectionLogic.roots(all).map { it.id })
        assertTrue(SyncSelectionLogic.allSelected(all))
    }

    @Test
    fun aParentCycleDoesNotLoop() {
        val cyclic = listOf(item(1, "A", 2), item(2, "B", 1))
        assertEquals(listOf("A" to 0, "B" to 1), SyncSelectionLogic.ordered(cyclic).map { it.item.title to it.depth })
        assertEquals(listOf(id(2)), SyncSelectionLogic.descendants(id(1), cyclic).map { it.id })
    }
}
