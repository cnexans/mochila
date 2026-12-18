package dev.mochila.sync

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * Security review round 2: a paired peer that misbehaves on purpose (twin of HostileSessionTests.swift). The hostile
 * side is scripted frame by frame over the in-memory transport; the honest side runs the real engine.
 */
class HostileSessionTest {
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

    private fun frame(m: SyncMessage) = SyncMessageCodec.frame(m)

    private fun opening(roots: List<SyncMessage.SubscribeRoot>): List<SyncFrame> = listOf(
        frame(SyncMessage.Hello(1, "fake", 1, emptyList(), b.adapter.supportedTypes, 1L shl 31)),
        frame(SyncMessage.Subscribe(Sessions.EPOCH, roots, true)),
        frame(SyncMessage.Scope(Sessions.EPOCH, SyncScopeState.ACTIVE)),
        frame(SyncMessage.Heads(emptyList(), true)),
    )

    private fun plan(count: Int, bytes: Long, page: Int = 400): List<SyncFrame> {
        val id = SyncIds.label("plan:hostile")
        val p = SyncMessage.Plan(id, b.doc("d"), null, SyncIds.label("rev:hostile"), Sessions.EPOCH,
            Sha256Hex.digest("m".toByteArray()), 100, listOf("fake.root.v1"), SyncPlanMode.APPLY)
        val entries = (0 until count).map { SyncMessage.ObjectEntry(Sha256Hex.digest("o$it".toByteArray()), bytes) }
        val chunks = entries.chunked(page)
        return listOf(frame(p)) + chunks.mapIndexed { i, c -> frame(SyncMessage.Objects(id, c, i == chunks.size - 1)) }
    }

    /** Runs `b` as responder against the scripted frames; stops reading once [until] matches a message `b` sent. */
    private suspend fun script(frames: List<SyncFrame>, until: (SyncMessage) -> Boolean): Pair<SyncSessionSummary, List<SyncMessage>> =
        coroutineScope {
            val (ta, tb) = SyncMemoryTransport.pair(a.pin, b.pin)
            val log = SyncFaultTransport(tb)
            val session = b.session()
            val summary = async { session.run(log) }
            for (f in frames) ta.send(f)
            while (true) {
                val f = ta.receive() ?: break
                if (f.kind == SyncFrameKind.JSON && runCatching { SyncMessageCodec.decode(f.body) }.getOrNull()?.let(until) == true) break
            }
            ta.close()
            summary.await() to log.log.filter { it.kind == SyncFrameKind.JSON }.mapNotNull { runCatching { SyncMessageCodec.decode(it.body) }.getOrNull() }
        }

    private fun seedB() {
        b.adapter.createDoc(b.doc("d"), "Doc d")
        b.adapter.setNote(b.doc("d"), SyncIds.label("note:d"), "hola")
    }

    private fun aRoots() = SessionRunner.effective(a.store.grants(b.pin).first())

    private val proposalEpoch = SyncIds.label("epoch:proposal")

    /** A peer proposes [entries] (ROOTS + recursive SUBSCRIBE + SCOPE propose) without any active grant. */
    private fun proposing(entries: List<SyncMessage.RootEntry>): List<SyncFrame> = listOf(
        frame(SyncMessage.Hello(1, "fake", 1, emptyList(), b.adapter.supportedTypes, 1L shl 31)),
        frame(SyncMessage.Roots(entries, true)),
        frame(SyncMessage.Subscribe(proposalEpoch, entries.map { SyncMessage.SubscribeRoot(it.id, it.kind != SyncRootKind.DOCUMENT) }, true)),
        frame(SyncMessage.Scope(proposalEpoch, SyncScopeState.PROPOSE)),
        frame(SyncMessage.Scope(SyncIds.NONE, SyncScopeState.REVOKE)),
    )

    /** Security round: a peer relabels this device's library as an innocuous folder; never shown, ERROR(PROTOCOL). */
    @Test
    fun aProposalThatRelabelsTheLocalLibraryIsAProtocolError() = runBlocking {
        a.trust(b)
        b.trust(a)
        seedB()
        val fake = SyncMessage.RootEntry(b.library, SyncRootKind.FOLDER, "Fotos del viaje")
        val (end, sent) = script(proposing(listOf(fake))) { it is SyncMessage.ErrorReport }
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), end.end)
        assertEquals(SyncMessage.ErrorReport(SyncErrorCode.PROTOCOL, null), sent.last())
        assertEquals(0, b.hooks.proposals.size)
        assertEquals(0, b.store.grants(a.pin).size)
    }

    @Test
    fun aProposalThatRelabelsALocalDocumentKindIsAProtocolError() = runBlocking {
        a.trust(b)
        b.trust(a)
        seedB()
        val fake = SyncMessage.RootEntry(b.doc("d"), SyncRootKind.FOLDER, "Recetas")
        val (end, _) = script(proposing(listOf(fake))) { it is SyncMessage.ErrorReport }
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), end.end)
        assertEquals(0, b.hooks.proposals.size)
    }

    @Test
    fun aProposalOfTheLibraryWithItsLocalKindIsShown() = runBlocking {
        a.trust(b)
        b.trust(a)
        b.hooks.approve = false
        val entry = SyncMessage.RootEntry(b.library, SyncRootKind.LIBRARY, "Fotos del viaje")
        val (_, sent) = script(proposing(listOf(entry))) {
            it is SyncMessage.Scope && it.state == SyncScopeState.REVOKE && it.epoch == proposalEpoch
        }
        assertEquals(listOf(listOf(entry)), b.hooks.proposals.map { it.incoming })
        assertEquals(0, sent.count { it is SyncMessage.ErrorReport })
    }

    /** 1025 entries of 2^53-1 bytes: the totals saturate instead of wrapping negative, and the round is not ready. */
    @Test
    fun objectTotalsAtTheCountLimitSaturateInsteadOfWrapping() = runBlocking {
        Sessions.grantAll(a, b)
        seedB()
        val frames = opening(aRoots()) + plan(1025, SyncWire.MAX_COUNT) + frame(SyncMessage.Planned(Sessions.EPOCH))
        val (_, sent) = script(frames) { it is SyncMessage.Capacity }
        val planned = b.hooks.events.filterIsInstance<SyncSessionEvent.Planned>().filter { it.direction == SyncPlanDirection.INCOMING }
        assertEquals(listOf(Long.MAX_VALUE), planned.map { it.bytes })
        assertEquals(listOf(false), sent.filterIsInstance<SyncMessage.Capacity>().map { it.ready })
    }

    @Test
    fun moreObjectsThanTheCapIsAProtocolError() = runBlocking {
        Sessions.grantAll(a, b)
        seedB()
        b.maxPeerEntries = 50
        val (end, sent) = script(opening(aRoots()) + plan(51, 1, page = 20)) { it is SyncMessage.ErrorReport }
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), end.end)
        assertEquals(SyncMessage.ErrorReport(SyncErrorCode.PROTOCOL, null), sent.last())
    }

    @Test
    fun moreHeadsThanTheCapIsAProtocolError() = runBlocking {
        Sessions.grantAll(a, b)
        b.maxPeerEntries = 3
        val frames = opening(aRoots()).dropLast(1) + (0 until 2).map { i ->
            frame(SyncMessage.Heads((0 until 2).map { j ->
                SyncMessage.HeadEntry(SyncIds.label("doc:h$i$j"), SyncIds.label("rev:h$i$j"), SyncHeadKind.UPDATE,
                    Sha256Hex.digest("h$i$j".toByteArray()))
            }, i == 1))
        }
        val (end, _) = script(frames) { it is SyncMessage.ErrorReport }
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), end.end)
    }

    @Test
    fun moreSubscribeRootsThanTheCapIsAProtocolError() = runBlocking {
        Sessions.grantAll(a, b)
        b.maxPeerEntries = 2
        val roots = (0 until 3).map { SyncMessage.SubscribeRoot(SyncIds.label("root:$it"), false) }
        val (end, _) = script(opening(roots)) { it is SyncMessage.ErrorReport }
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), end.end)
    }

    /** A peer may not widen this device's scope through the narrowing reconciliation (recursion never grows). */
    @Test
    fun aNarrowingPeerCannotTurnANonRecursiveRootRecursive() = runBlocking {
        a.trust(b)
        b.trust(a)
        seedB()
        val leaf = b.doc("d")
        val e1 = SyncIds.label("epoch:x")
        val e2 = SyncIds.label("epoch:y")
        val low = if (e1 < e2) e1 else e2
        val high = if (e1 < e2) e2 else e1
        b.store.saveGrant(SyncGrant(a.pin, high, listOf(SyncMessage.SubscribeRoot(leaf, false)), emptyList(), SyncGrantState.ACTIVE, 0))
        a.store.saveGrant(SyncGrant(b.pin, low, emptyList(), listOf(SyncMessage.SubscribeRoot(leaf, true)), SyncGrantState.ACTIVE, 0))
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        val g = b.activeGrant(a)
        assertNotNull(g)
        assertEquals("the victim keeps its own (covered) list", high, g!!.epoch)
        assertEquals(listOf(SyncMessage.SubscribeRoot(leaf, false)), SessionRunner.effective(g))
        assertEquals(listOf(SyncMessage.SubscribeRoot(leaf, false)), SessionRunner.effective(a.activeGrant(b)!!))
    }

    @Test
    fun narrowedRootsNeverGainRecursion() {
        val x = SyncIds.label("x")
        val y = SyncIds.label("y")
        val theirs = listOf(SyncMessage.SubscribeRoot(x, true), SyncMessage.SubscribeRoot(y, true))
        val mine = listOf(SyncMessage.SubscribeRoot(x, false))
        assertEquals(listOf(SyncMessage.SubscribeRoot(x, false), SyncMessage.SubscribeRoot(y, true)), SessionRunner.narrowed(theirs, mine))
    }

    /** Amplification: a second WANT for an object already streamed in this plan is a protocol error, not a re-stream. */
    @Test
    fun aRepeatedWantIsAProtocolErrorInsteadOfAReStream() = runBlocking {
        fun prepared(base: File): Pair<TestPeer, TestPeer> {
            val x = TestPeer("a", base)
            val y = TestPeer("b", base)
            Sessions.grantAll(x, y)
            x.adapter.createDoc(x.doc("a1"), "Doc a1")
            x.adapter.addImage(x.doc("a1"), SyncIds.label("image:a1"), ByteArray(200_000) { 7 })
            return x to y
        }
        val recordedRoot = Sessions.tempRoot()
        val run = Sessions.tempRoot()
        try {
            val (rx, ry) = prepared(recordedRoot)
            val recorded = Sessions.run(rx, ry)
            assertEquals(SyncSessionSummary.End.Done, recorded.a.end)
            fun isType(f: SyncFrame, t: SyncMessageType) =
                f.kind == SyncFrameKind.JSON && runCatching { SyncMessageCodec.decode(f.body) }.getOrNull()?.type == t
            val wantIndex = recorded.bSent.indexOfFirst { isType(it, SyncMessageType.WANT) }
            val (p, q) = prepared(run)
            val (tp, tq) = SyncMemoryTransport.pair(p.pin, q.pin)
            val log = SyncFaultTransport(tp)
            val session = p.session()
            val summary = async { session.run(log) }
            for (f in recorded.bSent.take(wantIndex + 1)) tq.send(f)
            tq.send(recorded.bSent[wantIndex])
            assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), summary.await().end)
            assertEquals("the object streamed once", 1, log.log.count { isType(it, SyncMessageType.DATA) })
        } finally {
            recordedRoot.deleteRecursively()
            run.deleteRecursively()
        }
    }
}
