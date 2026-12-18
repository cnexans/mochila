package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.Board
import dev.lienzo.core.ItemKind
import dev.lienzo.core.NewItem
import dev.lienzo.core.addItem
import dev.lienzo.core.createBoard
import dev.lienzo.core.moveBoard
import dev.lienzo.core.syncGeneration
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Twin of MovePermutationTests.swift (PRD «Board move», RFC «Lienzo moves across grants»): the parts of a board move are
 * separate revisions with `group` null (accepted exception, REVIEW.md); for all four visibility rows («Both», «Source
 * only», «Destination only» and «Neither»: the child has its own grant and moves between two hidden parents), every
 * delivery order, in one round or interrupted at every point, keeps the receiver's tree consistent and ends in the same
 * tree, with no title, ID or path of a hidden parent.
 */
class MovePermutationTest {
    private val author = WireUuid("22222222-2222-4222-8222-222222222222")

    enum class Row {
        BOTH, SOURCE_ONLY, DESTINATION_ONLY, NEITHER;

        /** Boards of A the receiver must never learn about: the hidden destination, and the source in «Neither». */
        val hidden: List<String> get() = if (this == NEITHER) listOf("P", "H") else listOf("H")
    }

    private class World(val a: Replica, val b: Replica, val ids: Map<String, WireUuid>, val parts: List<SyncExportedRevision>) : AutoCloseable {
        override fun close() { a.close(); b.close() }
    }

    private fun make(row: Row): World {
        val a = Replica()
        val b = Replica()
        var scope: Set<WireUuid> = emptySet()
        a.adapter.scope = { scope }
        // B's grant with A covers the same boards (a board move keeps its ownership card's ID across boards).
        b.adapter.pairScope = { scope }
        val boards = a.store.write(Actor.USER) { w ->
            val out = HashMap<String, String>()
            for (t in listOf("P", "Q", "H")) {
                out[t] = w.createBoard(t).board.id
                w.addItem(out[t]!!, NewItem.note("en $t"))
            }
            out["C"] = w.createBoard("C", out[if (row == Row.DESTINATION_ONLY) "H" else "P"]!!).board.id
            w.addItem(out["C"]!!, NewItem.note("en C"))
            out
        }.value
        val ids = boards.mapValues { a.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, it.value) }
        fun docs(titles: List<String>) = titles.map { ids.getValue(it) }.toSet()
        val (before, after, destination) = when (row) {
            Row.BOTH -> Triple(listOf("P", "Q", "C"), listOf("P", "Q", "C"), "Q")
            Row.SOURCE_ONLY -> Triple(listOf("P", "C"), listOf("P"), "H")
            Row.DESTINATION_ONLY -> Triple(listOf("Q"), listOf("Q", "C"), "Q")
            Row.NEITHER -> Triple(listOf("C"), listOf("C"), "H")
        }
        scope = docs(before)
        a.adapter.changes(0) // records the scope
        val heads = HashMap<WireUuid, WireUuid>()
        fun export(doc: WireUuid): SyncExportedRevision {
            val r = a.adapter.export(doc, WireUuid.random(), listOfNotNull(heads[doc]), author, SyncVisibility(setOf(doc)))
            heads[doc] = r.manifest.rev
            return r
        }
        for (t in listOf("P", "Q", "C")) if (t in before) assertEquals(SyncApplyOutcome.APPLIED, b.apply(export(ids.getValue(t)), a.adapter))
        a.store.write(Actor.USER) { it.moveBoard(boards.getValue("C"), boards.getValue(destination)) }
        scope = docs(after)
        a.adapter.changes(0)
        val changed = when (row) {
            Row.BOTH -> listOf("C", "P", "Q")
            Row.SOURCE_ONLY -> listOf("C", "P")
            Row.DESTINATION_ONLY -> listOf("C", "Q")
            Row.NEITHER -> listOf("C")
        }
        val parts = changed.map { export(ids.getValue(it)) }
        if (row == Row.SOURCE_ONLY) assertEquals(SyncHeadKind.EXIT, parts[0].manifest.kind)
        return World(a, b, ids, parts)
    }

    private fun cards(b: Replica): List<Pair<Board, String>> =
        b.store.boards().flatMap { board ->
            b.store.items(board.id).filter { it.kind == ItemKind.BOARD }.mapNotNull { i -> i.content.linkedBoardId?.let { board to it } }
        }

    private fun check(w: World, row: Row, final: Boolean, label: String) {
        val b = w.b
        assertEquals(label, "ok", b.store.integrityCheck())
        val live = b.store.boards()
        val byId = live.associateBy { it.id }
        val owned = cards(b)
        val counts = owned.groupingBy { it.second }.eachCount()
        assertTrue("$label: two cards for one board $counts", counts.values.all { it <= 1 })
        for (t in row.hidden) {
            assertFalse("$label: $t on B", live.any { it.title == t })
            val hidden = hiddenIds(w, t)
            for (board in live) {
                assertFalse("$label: $t as a parent", board.parentId in hidden)
                for (i in b.store.items(board.id)) {
                    val text = listOfNotNull(i.content.text, i.content.linkedBoardId, i.content.title).joinToString(" ")
                    for (h in hidden) assertFalse("$label: $h in ${board.title}", text.contains(h))
                }
            }
            assertNull("$label: $t was mapped on B", b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, w.ids.getValue(t)))
        }
        if (!final) return
        for ((owner, target) in owned) assertEquals("$label: card in ${owner.title} for a board placed elsewhere", owner.id, byId[target]?.parentId)
        fun local(t: String) = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, w.ids.getValue(t))
        val c = local("C")!!
        assertNotNull("$label: C is live", byId[c])
        assertTrue(label, b.store.items(c).any { it.content.text == "en C" })
        when (row) {
            Row.BOTH, Row.DESTINATION_ONLY -> {
                assertEquals("$label: C under Q", local("Q"), byId[c]?.parentId)
                assertEquals(label, listOf("Q"), owned.filter { it.second == c }.map { it.first.title })
            }
            Row.SOURCE_ONLY, Row.NEITHER -> {
                assertNull("$label: C detached to the root", byId[c]?.parentId)
                assertEquals(label, 0, owned.count { it.second == c })
            }
        }
        if (row == Row.BOTH || row == Row.SOURCE_ONLY) assertEquals("$label: P lost its card", 0, b.store.items(local("P")!!).count { it.kind == ItemKind.BOARD })
    }

    /** The logical and A-local IDs of a board of A. */
    private fun hiddenIds(w: World, title: String) =
        listOf(w.ids.getValue(title).value, w.a.adapter.ids.local(LienzoSyncIds.Kind.BOARD, w.ids.getValue(title))!!)

    private fun <T> permutations(xs: List<T>): List<List<T>> =
        if (xs.size <= 1) listOf(xs) else xs.indices.flatMap { i -> permutations(xs.filterIndexed { j, _ -> j != i }).map { listOf(xs[i]) + it } }

    @Test
    fun everyOrderAndInterruptionConverges() {
        for (row in Row.values()) {
            val n = make(row).use { it.parts.size }
            for (order in permutations((0 until n).toList())) for (split in 0 until n) make(row).use { w ->
                val label = "$row order $order split $split"
                for (part in w.parts) {
                    val blobs = listOf(part.manifestBytes) + part.records.values
                    for (t in row.hidden) {
                        val hidden = hiddenIds(w, t)
                        assertFalse(label, blobs.any { blob -> hidden.any { String(blob, Charsets.UTF_8).contains(it) } })
                    }
                }
                for ((k, i) in order.withIndex()) {
                    if (split > 0 && k == split) check(w, row, final = false, "$label interrupted")
                    assertEquals(label, SyncApplyOutcome.APPLIED, w.b.apply(w.parts[i], w.a.adapter))
                }
                check(w, row, final = true, label)
                val g = w.b.store.syncGeneration()
                for (part in w.parts) assertEquals(label, SyncApplyOutcome.APPLIED, w.b.apply(part, w.a.adapter))
                check(w, row, final = true, "$label replayed")
                assertEquals(label, g, w.b.store.syncGeneration())
            }
        }
    }
}
