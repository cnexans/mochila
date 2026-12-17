package dev.lienzo.sync

import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

/** Twin of ForwardTests.swift: forwarding a board whose child has not arrived keeps the link. */
class ForwardTest {
    private val rev = WireUuid("11111111-1111-4111-8111-111111111111")
    private val author = WireUuid("22222222-2222-4222-8222-222222222222")

    @Test
    fun forwardingKeepsTargetsThatHaveNotArrived() = Replica().use { a ->
        Replica().use { b ->
            val fixture = SyncFixtures.load("board.json")
            SyncFixtures.seed(fixture, a.store, a.adapter.ids)
            val args = SyncFixtures.exportArgs(fixture)
            val visible = args.visible.toSet()
            val original = a.adapter.export(args.doc, rev, emptyList(), author, SyncVisibility(visible))
            b.apply(original, a.adapter)
            val forwarded = b.export(args.doc, rev, author, visible)
            assertEquals(SyncFixtures.summary(original), SyncFixtures.summary(forwarded))
            assertEquals(original.digest, forwarded.digest)
            assertNotEquals(original.digest, b.export(args.doc, rev, author, setOf(args.doc)).digest)
        }
    }
}
