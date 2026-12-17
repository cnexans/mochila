package dev.mochila.sync

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ClosedSendChannelException
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/** A connected pair whose send suspends once [buffer] frames wait unread (a full socket buffer). */
class BoundedPipe private constructor(override val role: SyncRole, override val peerPin: Sha256Hex, buffer: Int) : SyncTransport {
    private val inbox = Channel<SyncFrame>(buffer)
    private lateinit var other: BoundedPipe

    override suspend fun send(frame: SyncFrame) {
        try {
            other.inbox.send(frame)
        } catch (_: ClosedSendChannelException) {
            throw SyncTransportException.Closed()
        }
    }

    override suspend fun receive(): SyncFrame? = inbox.receiveCatching().getOrNull()

    override fun close() {
        inbox.close()
        other.inbox.close()
    }

    companion object {
        fun pair(initiatorPin: Sha256Hex, responderPin: Sha256Hex, buffer: Int): Pair<BoundedPipe, BoundedPipe> {
            val a = BoundedPipe(SyncRole.INITIATOR, responderPin, buffer)
            val b = BoundedPipe(SyncRole.RESPONDER, initiatorPin, buffer)
            a.other = b
            b.other = a
            return a to b
        }
    }
}

/** Swift twin: `OutboxTests`. */
class OutboxTest {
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

    private fun fill(p: TestPeer, docs: Int, notes: Int) = p.sql.transaction {
        for (d in 0 until docs) {
            val doc = p.doc("${p.name}$d")
            p.adapter.createDoc(doc, "d$d")
            for (n in 0 until notes) p.adapter.setNote(doc, SyncIds.label("note:${p.name}:$d:$n"), "t$n")
        }
    }

    /**
     * Both sides send more PLAN and OBJECTS pages than the read-ahead plus the transport buffer hold. Before the outbox
     * both engines blocked in send and the round never ended (no timeout covered a blocked write).
     */
    @Test
    fun bothSidesWithLongPlanListsStillConverge() = runBlocking(Dispatchers.Default) {
        Sessions.grantAll(a, b)
        fill(a, 4, 600)
        fill(b, 4, 600)
        val (ta, tb) = BoundedPipe.pair(a.pin, b.pin, 2)
        val sa = a.session()
        val sb = b.session()
        withTimeout(120_000) {
            val ra = async { sa.run(ta) }
            val rb = async { sb.run(tb) }
            assertEquals(SyncSessionSummary.End.Done, ra.await().end)
            assertEquals(SyncSessionSummary.End.Done, rb.await().end)
        }
        for (d in 0 until 4) {
            assertEquals(a.store.heads(a.doc("a$d")).first().rev, b.store.heads(a.doc("a$d")).first().rev)
            assertEquals(b.store.heads(b.doc("b$d")).first().rev, a.store.heads(b.doc("b$d")).first().rev)
        }
    }

    /** A write the peer never takes ends the wait at the idle timeout instead of hanging; posting never blocks. */
    @Test
    fun aStalledWriteTimesOutAndPostingNeverBlocks() = runBlocking(Dispatchers.Default) {
        val (ta, _) = BoundedPipe.pair(a.pin, b.pin, 1)
        val clock = SyncManualClock()
        val outbox = SyncOutbox(ta, this)
        val frame = SyncFrame(SyncFrameKind.BINARY, ByteArray(16))
        repeat(100) { outbox.post(frame) }
        val done = kotlinx.coroutines.CompletableDeferred<Unit>()
        outbox.post(frame, done)
        val waiting = async { runCatching { outbox.await(done, clock, 120_000) }.exceptionOrNull() }
        while (clock.sleeperCount == 0) kotlinx.coroutines.delay(5)
        clock.advance(120_000)
        assertTrue(withTimeout(10_000) { waiting.await() } is SyncTransportException.TimedOut)
        outbox.close(clock, 1, flush = false)
        ta.close()
    }
}
