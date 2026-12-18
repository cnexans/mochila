package dev.mochila.sync

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/** Engine regressions from review round 3 (twin of SessionFixRound3Tests.swift). */
class SessionFixRound3Test {
    private lateinit var root: File
    private lateinit var a: TestPeer
    private lateinit var b: TestPeer

    @Before
    fun setUp() {
        root = Sessions.tempRoot()
        a = TestPeer("a", root)
        b = TestPeer("b", root)
    }

    @After
    fun tearDown() {
        root.deleteRecursively()
    }

    @Test
    fun narrowingToADocumentThePeerNeverHeldIsAdoptedOnBothSides() = runBlocking {
        Sessions.grantAll(a, b)
        a.adapter.createDoc(a.doc("a1"), "A1")
        Sessions.run(a, b)
        val x = b.doc("x")
        b.adapter.createDoc(x, "X")
        val narrowed = listOf(SyncMessage.SubscribeRoot(x, false))
        assertTrue(SyncScopeCoverage.narrows(narrowed, emptyList(), b.activeGrant(a)!!, b.adapter))
        val bx = SyncIds.label("epoch:bx")
        b.store.saveGrant(SyncGrant(a.pin, bx, narrowed, emptyList(), SyncGrantState.ACTIVE, 1))
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(bx, a.activeGrant(b)?.epoch)
        assertEquals(bx, b.activeGrant(a)?.epoch)
        val r2 = Sessions.run(b, a)
        assertEquals(SyncSessionSummary.End.Done, r2.a.end)
        assertNotNull("the narrowed-to document now syncs", a.adapter.snapshot(x))
    }

    @Test
    fun aNarrowingJudgedDifferentlyRevokesOnBothSidesInTheSameRound() = runBlocking {
        Sessions.grantAll(a, b)
        val x = b.doc("x")
        b.adapter.createDoc(x, "X")
        Sessions.run(a, b)
        assertNotNull(a.adapter.snapshot(x))
        a.adapter.hideDeleted = true
        a.adapter.deleteDoc(x)
        b.store.saveGrant(SyncGrant(a.pin, SyncIds.label("epoch:bx"), listOf(SyncMessage.SubscribeRoot(x, false)), emptyList(),
            SyncGrantState.ACTIVE, 1))
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertNull(a.activeGrant(b))
        assertNull(b.activeGrant(a))
    }
}
