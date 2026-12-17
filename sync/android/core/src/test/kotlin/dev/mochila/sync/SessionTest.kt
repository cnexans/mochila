package dev.mochila.sync

import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/** The session engine over the in-memory transport with the fake adapter (twin of SessionTests.swift). */
class SessionTest {
    private lateinit var root: File
    private lateinit var a: TestPeer
    private lateinit var b: TestPeer

    companion object {
        val BIG = ByteArray(600_000) { (it * 31 + 7).toByte() }
    }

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

    private fun seed(p: TestPeer, label: String, note: String = "hola", image: ByteArray? = null) {
        val d = p.doc(label)
        p.adapter.createDoc(d, "Doc $label")
        p.adapter.setNote(d, SyncIds.label("note:$label"), note)
        if (image != null) p.adapter.addImage(d, SyncIds.label("image:$label"), image)
    }

    private fun assertConverged(x: TestPeer, y: TestPeer) {
        for (d in (x.adapter.allDocs() + y.adapter.allDocs()).toSet()) {
            assertEquals("doc $d", x.adapter.snapshot(d), y.adapter.snapshot(d))
            assertEquals(x.store.heads(d).map { it.rev }, y.store.heads(d).map { it.rev })
        }
    }

    private fun Sessions.Result.has(predicate: (SyncMessage) -> Boolean) = all.any(predicate)

    @Test
    fun firstSyncTransfersBothWaysAndARepeatMovesNoPayload() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1", image = BIG)
        seed(b, "b1")
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(listOf(SyncReceiptOutcome.Committed), r.a.sent.values.toList())
        assertEquals(listOf(SyncReceiptOutcome.Committed), r.a.received.values.toList())
        assertTrue(r.b.bytesIn > 600_000)
        assertConverged(a, b)
        val head = a.store.heads(a.doc("a1")).first().rev
        assertEquals(head, a.store.acknowledgedHead(b.pin, a.doc("a1")))
        val again = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, again.a.end)
        assertEquals(listOf(0L, 0L, 0L, 0L), listOf(again.a.bytesIn, again.a.bytesOut, again.b.bytesIn, again.b.bytesOut))
        assertFalse(again.has { it is SyncMessage.Plan })
        assertEquals(1, b.adapter.applyCount(a.doc("a1"), head))
    }

    @Test
    fun wrongAppOrAdapterIsIncompatibleBeforeAnyMetadata() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        for (change in listOf<(TestPeer) -> Unit>({ it.app = "otra" }, { it.adapterVersion = 2 })) {
            change(b)
            val r = Sessions.run(a, b)
            assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.INCOMPATIBLE), r.a.end)
            assertEquals(emptyList<SyncMessage>(), r.all.filter { it.isMetadata })
            assertTrue(SyncMessage.ErrorReport(SyncErrorCode.INCOMPATIBLE, null) in r.aMessages)
            b.app = "fake"
            b.adapterVersion = 1
        }
    }

    @Test
    fun anUnpairedPeerGetsUnauthorizedBeforeAnyMetadata() = runBlocking {
        a.trust(b)
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.UNAUTHORIZED), r.b.end)
        assertEquals(emptyList<SyncMessage>(), r.bMessages.filter { it.isMetadata })
    }

    private fun propose(p: TestPeer, q: TestPeer, epoch: String, roots: List<WireUuid>) {
        val prior = p.activeGrant(q)
        p.store.saveGrant(SyncGrant(q.pin, SyncIds.label(epoch), roots.map { SyncMessage.SubscribeRoot(it, it == p.library) },
            prior?.incoming ?: emptyList(), SyncGrantState.PROPOSED, System.currentTimeMillis()))
    }

    @Test
    fun aProposalActivatesOnlyAfterBothApprovals() = runBlocking {
        a.trust(b)
        b.trust(a)
        seed(a, "a1")
        propose(a, b, "epoch:p", listOf(a.library))
        b.hooks.approve = false
        val declined = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, declined.a.end)
        assertEquals(listOf(SyncIds.label("epoch:p")), b.hooks.proposals.map { it.epoch })
        assertEquals(listOf("Biblioteca"), b.hooks.proposals.first().incoming.map { it.title })
        assertNull(a.activeGrant(b))
        assertNull(b.activeGrant(a))
        assertFalse(declined.has { it is SyncMessage.Heads })
        assertNull(b.adapter.snapshot(a.doc("a1")))

        propose(a, b, "epoch:q", listOf(a.library))
        b.hooks.approve = true
        val dropped = Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(closeBeforeSend = 6))
        assertNotEquals(SyncSessionSummary.End.Done, dropped.a.end)
        assertNull(a.activeGrant(b))
        assertNull(b.activeGrant(a))
        val approvals = b.hooks.proposals.size
        val done = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, done.a.end)
        assertEquals("an approval already given is not asked again", approvals, b.hooks.proposals.size)
        assertEquals(SyncIds.label("epoch:q"), a.activeGrant(b)?.epoch)
        assertEquals(SyncIds.label("epoch:q"), b.activeGrant(a)?.epoch)
        assertConverged(a, b)
        assertNotNull(b.adapter.snapshot(a.doc("a1")))
    }

    @Test
    fun revokeOrNarrowingTakesEffectWithoutThePeerAndStopsInventory() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        seed(a, "a2")
        Sessions.run(a, b)
        assertConverged(a, b)
        val narrowed = SyncIds.label("epoch:narrow")
        a.store.saveGrant(SyncGrant(b.pin, narrowed, listOf(SyncMessage.SubscribeRoot(a.doc("a1"), false)), emptyList(), SyncGrantState.ACTIVE, 1))
        a.adapter.setNote(a.doc("a2"), SyncIds.label("note:a2"), "privado")
        val mismatch = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, mismatch.a.end)
        assertFalse("an epoch mismatch suspends inventory", mismatch.has { it is SyncMessage.Heads })
        assertEquals(narrowed, b.activeGrant(a)?.epoch)
        assertEquals(listOf(a.doc("a1")), b.activeGrant(a)?.let { SessionRunner.effective(it).map { r -> r.id } })
        val next = Sessions.run(a, b)
        val heads = next.all.filterIsInstance<SyncMessage.Heads>().flatMap { h -> h.entries.map { it.doc } }
        assertEquals(setOf(a.doc("a1")), heads.toSet())
        assertNotEquals(a.adapter.snapshot(a.doc("a2")), b.adapter.snapshot(a.doc("a2")))
        b.store.saveGrant(b.activeGrant(a)!!.copy(state = SyncGrantState.REVOKED))
        val revoked = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, revoked.a.end)
        assertNull(a.activeGrant(b))
        assertFalse(revoked.has { it is SyncMessage.Heads })
        assertFalse(Sessions.run(a, b).has { it is SyncMessage.Heads })
    }

    @Test
    fun concurrentProposalsAreSerializedByTheLowerPin() = runBlocking {
        a.trust(b)
        b.trust(a)
        propose(a, b, "epoch:a", listOf(a.library))
        propose(b, a, "epoch:b", listOf(b.library))
        val (low, high) = if (a.pin < b.pin) a to b else b to a
        assertEquals(SyncSessionSummary.End.Done, Sessions.run(a, b).a.end)
        assertEquals(1, high.hooks.proposals.size)
        assertEquals(0, low.hooks.proposals.size)
        assertEquals(SyncIds.label(if (low === a) "epoch:a" else "epoch:b"), low.activeGrant(high)?.epoch)
        assertEquals(1, high.store.grants(low.pin).count { it.state == SyncGrantState.PROPOSED })
        Sessions.run(a, b)
        assertEquals(1, low.hooks.proposals.size)
        assertEquals(a.activeGrant(b)?.epoch, b.activeGrant(a)?.epoch)
        assertEquals(setOf(a.library, b.library), a.activeGrant(b)?.let { SessionRunner.effective(it).map { r -> r.id }.toSet() })
    }

    @Test
    fun aCancelledProposalKeepsThePriorGrant() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        propose(a, b, "epoch:wider", listOf(a.library, a.doc("a1")))
        b.hooks.approve = false
        assertEquals(SyncSessionSummary.End.Done, Sessions.run(a, b).a.end)
        assertEquals(Sessions.EPOCH, a.activeGrant(b)?.epoch)
        assertEquals(Sessions.EPOCH, b.activeGrant(a)?.epoch)
        assertConverged(a, b)
    }

    @Test
    fun aPartialRootsPageIsNeverActivated() = runBlocking {
        a.trust(b)
        b.trust(a)
        val (ta, tb) = SyncMemoryTransport.pair(a.pin, b.pin)
        val session = b.session()
        val run = async { session.run(tb) }
        ta.send(SyncMessageCodec.frame(SyncMessage.Hello(1, "fake", 1, emptyList(), SyncFakeAdapter.ALL_TYPES, 1000)))
        ta.send(SyncMessageCodec.frame(SyncMessage.Roots(listOf(SyncMessage.RootEntry(a.library, SyncRootKind.LIBRARY, "x")), false)))
        ta.close()
        assertTrue(run.await().end is SyncSessionSummary.End.Transport)
        assertEquals(0, b.hooks.proposals.size)
        assertEquals(emptyList<SyncGrant>(), b.store.grants(a.pin))
    }

    @Test
    fun idleSessionsExpireAfter120Seconds() = runBlocking {
        a.trust(b)
        val clock = SyncManualClock()
        val (ta, tb) = SyncMemoryTransport.pair(b.pin, a.pin)
        val session = a.session(clock)
        val run = async { session.run(tb) }
        ta.receive()
        while (clock.sleeperCount == 0) yield()
        clock.advance(119_000)
        delay(20)
        assertEquals("still waiting", 1, clock.sleeperCount)
        clock.advance(1_000)
        assertEquals(SyncSessionSummary.End.TimedOut, run.await().end)
    }

    // Transfer, apply and recovery

    @Test
    fun anInterruptedSessionRetriesWithoutDuplicateCommitsOrLostAcks() = runBlocking {
        var k = 0
        var cuts = 0
        while (true) {
            val base = Sessions.tempRoot()
            try {
                val x = TestPeer("a", base)
                val y = TestPeer("b", base)
                Sessions.grantAll(x, y)
                seed(x, "a1", image = BIG)
                seed(y, "b1")
                val side = k % 2 == 0
                val faults = SyncFaultTransport.Faults(closeBeforeSend = k / 2)
                val none = SyncFaultTransport.Faults()
                val cut = Sessions.run(x, y, if (side) faults else none, if (side) none else faults)
                if (cut.a.end == SyncSessionSummary.End.Done && cut.b.end == SyncSessionSummary.End.Done) {
                    if (!side) break
                    k += 1
                    continue
                }
                cuts += 1
                val retry = Sessions.run(x, y)
                assertEquals("cut $k", SyncSessionSummary.End.Done, retry.a.end)
                assertEquals("cut $k", SyncSessionSummary.End.Done, retry.b.end)
                assertConverged(x, y)
                for ((p, q, d) in listOf(Triple(x, y, x.doc("a1")), Triple(y, x, y.doc("b1")))) {
                    val head = p.store.heads(d).first().rev
                    assertEquals("cut $k", 1, q.adapter.applyCount(d, head))
                    assertEquals("cut $k", head, p.store.acknowledgedHead(q.pin, d))
                }
                k += 1
            } finally {
                base.deleteRecursively()
            }
        }
        assertTrue(cuts > 20)
    }

    @Test
    fun aCrashAfterCommitBeforeCommittedReplaysTheReceipt() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        val lost = Sessions.run(a, b, faultsB = SyncFaultTransport.Faults(closeBeforeType = SyncMessageType.COMMITTED))
        assertNotEquals(SyncSessionSummary.End.Done, lost.a.end)
        val d = a.doc("a1")
        val head = a.store.heads(d).first().rev
        assertEquals(1, b.adapter.applyCount(d, head))
        assertNull(a.store.acknowledgedHead(b.pin, d))
        val plan = SyncIds.plan(a.store.installation(), d, null, head, SyncPlanMode.APPLY)
        assertEquals(SyncReceiptOutcome.Committed, b.store.receipt(plan)?.outcome)
        assertEquals(SyncSessionSummary.End.Done, Sessions.run(a, b).a.end)
        assertEquals(1, b.adapter.applyCount(d, head))
        assertEquals(head, a.store.acknowledgedHead(b.pin, d))
    }

    @Test
    fun replayingACommittedPlanReturnsTheStoredReceipt() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        val d = a.doc("a1")
        Sessions.run(a, b, faultsB = SyncFaultTransport.Faults(closeBeforeType = SyncMessageType.COMMITTED))
        val hide: (SyncMessage) -> SyncMessage = { m -> if (m is SyncMessage.Heads) SyncMessage.Heads(m.entries.filter { it.doc != d }, m.last) else m }
        val retry = Sessions.run(a, b, faultsB = SyncFaultTransport.Faults(rewrite = hide))
        assertEquals(SyncSessionSummary.End.Done, retry.a.end)
        assertEquals(listOf(SyncReceiptOutcome.Committed), retry.a.sent.values.toList())
        assertEquals("not reapplied", 1, b.adapter.applyCount(d, a.store.heads(d).first().rev))
    }

    @Test
    fun aCrashBeforeCommitLeavesNothingAndTheRetryApplies() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        seed(a, "a2")
        b.adapter.failApply = true
        val crashed = Sessions.run(a, b)
        // An adapter failure inside the apply transaction rejects that plan only and the round goes on.
        assertEquals(SyncSessionSummary.End.Done, crashed.b.end)
        assertEquals(List(2) { SyncReceiptOutcome.Rejected(SyncErrorCode.INVALID_OBJECT) }, crashed.a.sent.values.toList())
        assertNull(b.adapter.snapshot(a.doc("a1")))
        assertEquals(emptyList<SyncStoredRevision>(), b.store.heads(a.doc("a1")))
        b.adapter.failApply = false
        assertEquals(SyncSessionSummary.End.Done, Sessions.run(a, b).b.end)
        assertConverged(a, b)
        assertEquals(2, b.adapter.totalApplies())
    }

    /** F-033: an adapter that writes and then declines publishes nothing; the engine rolls back and answers STALE_BASE. */
    @Test
    fun anAdapterThatWritesAndThenDeclinesPublishesNothing() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        for (outcome in listOf(SyncApplyOutcome.STALE_BASE, SyncApplyOutcome.DEFERRED)) {
            b.adapter.declineAfterWriting = outcome
            val r = Sessions.run(a, b)
            assertEquals(SyncSessionSummary.End.Done, r.b.end)
            assertEquals("$outcome", listOf(SyncReceiptOutcome.Rejected(SyncErrorCode.STALE_BASE)), r.a.sent.values.toList())
            assertNull("$outcome", b.adapter.snapshot(a.doc("a1")))
            assertEquals(emptyList<SyncStoredRevision>(), b.store.heads(a.doc("a1")))
            assertEquals(0, b.adapter.totalApplies())
        }
        b.adapter.declineAfterWriting = null
        assertEquals(SyncSessionSummary.End.Done, Sessions.run(a, b).b.end)
        assertConverged(a, b)
        assertEquals(1, b.adapter.totalApplies())
    }

    @Test
    fun wantingAnUnauthorizedHashGetsUnauthorizedAndClose() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        val stranger = Sha256Hex.digest("secret".toByteArray())
        val r = Sessions.run(a, b, faultsB = SyncFaultTransport.Faults(rewrite = { m -> if (m is SyncMessage.Want) SyncMessage.Want(stranger, m.offset) else m }))
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.UNAUTHORIZED), r.a.end)
        assertTrue(SyncMessage.ErrorReport(SyncErrorCode.UNAUTHORIZED, null) in r.aMessages)
        assertNull(b.adapter.snapshot(a.doc("a1")))
    }

    @Test
    fun aRevokeMidDataCancelsAndCommitsNothing() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1", image = BIG)
        b.hooks.onEvent = { e ->
            if (e is SyncSessionEvent.Transferred) {
                b.store.grants(a.pin).firstOrNull { it.state == SyncGrantState.ACTIVE }?.let { b.store.saveGrant(it.copy(state = SyncGrantState.REVOKED)) }
            }
        }
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Cancelled, r.b.end)
        assertEquals(SyncSessionSummary.End.Cancelled, r.a.end)
        assertTrue(r.bMessages.any { it is SyncMessage.Cancel })
        assertNull(b.adapter.snapshot(a.doc("a1")))
        assertNull("the revoke reached the peer", a.activeGrant(b))
    }

    // Scope at commit (security review round 1)

    /** H7: a peer whose epoch claims a wider scope pushes a new document outside the approved roots; nothing is written. */
    @Test
    fun aNewDocumentOutsideTheApprovedRootsIsNeverWritten() = runBlocking {
        a.trust(b)
        b.trust(a)
        seed(a, "shared")
        seed(a, "private")
        a.store.saveGrant(SyncGrant(b.pin, Sessions.EPOCH, listOf(SyncMessage.SubscribeRoot(a.library, true)), emptyList(), SyncGrantState.ACTIVE, 0))
        b.store.saveGrant(SyncGrant(a.pin, Sessions.EPOCH, emptyList(), listOf(SyncMessage.SubscribeRoot(a.doc("shared"), false)), SyncGrantState.ACTIVE, 0))
        // Since the engine fix round (WIRE «Session engine» 8) the PLAN check refuses it first and closes the session.
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.UNAUTHORIZED), r.b.end)
        assertNull(b.adapter.snapshot(a.doc("private")))
        assertEquals(emptyList<SyncStoredRevision>(), b.store.heads(a.doc("private")))
        assertTrue("at most the approved document commits", b.adapter.totalApplies() <= 1)
    }

    @Test
    fun aNewDocumentUnderAGrantedRecursiveRootCommits() = runBlocking {
        a.trust(b)
        b.trust(a)
        seed(a, "inside")
        val lib = listOf(SyncMessage.SubscribeRoot(a.library, true))
        a.store.saveGrant(SyncGrant(b.pin, Sessions.EPOCH, lib, emptyList(), SyncGrantState.ACTIVE, 0))
        b.store.saveGrant(SyncGrant(a.pin, Sessions.EPOCH, emptyList(), lib, SyncGrantState.ACTIVE, 0))
        val r = Sessions.run(a, b)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Committed), r.a.sent.values.toList())
        assertNotNull(b.adapter.snapshot(a.doc("inside")))
    }

    // Limits (security review round 1)

    /** H3: a DATA header announcing more than the planned `size - offset` is refused before anything is staged. */
    @Test
    fun aDataHeaderLongerThanThePlannedSizeIsRefusedBeforeStaging() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1", image = BIG)
        val r = Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(rewrite = { m ->
            if (m is SyncMessage.DataHeader) SyncMessage.DataHeader(m.hash, m.offset, m.length + 1_000_000) else m
        }))
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), r.b.end)
        assertEquals(0L, b.stagedBytes())
        assertNull(b.adapter.snapshot(a.doc("a1")))
    }

    @Test
    fun aDataHeaderShorterThanThePlannedSizeIsRefused() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        val r = Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(rewrite = { m ->
            if (m is SyncMessage.DataHeader && m.length > 0) SyncMessage.DataHeader(m.hash, m.offset, m.length - 1) else m
        }))
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), r.b.end)
        assertNull(b.adapter.snapshot(a.doc("a1")))
    }

    @Test
    fun aManifestOverTheManifestCapIsRejectedWithoutFetching() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        b.maxManifestBytes = 64
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Rejected(SyncErrorCode.INVALID_OBJECT)), r.a.sent.values.toList())
        assertEquals(0L, r.b.bytesIn)
        assertNull(b.adapter.snapshot(a.doc("a1")))
    }

    @Test
    fun stagedObjectsAreHashedStreamingAndHugeOnesAreNeverReadWhole() {
        val staging = SyncFileStaging(root.resolve("huge"))
        val bytes = ByteArray(3_000_000) { (it * 13).toByte() }
        val hash = Sha256Hex.digest(bytes)
        staging.open(hash, 0).use { it.write(bytes) }
        assertEquals(hash, staging.digest(hash))
        staging.markVerified(hash)
        assertEquals(bytes.size, staging.data(hash).size)
        java.io.RandomAccessFile(staging.fileOf(hash), "rw").use { it.setLength(SyncFileStaging.MAX_IN_MEMORY + 1) }
        val e = runCatching { staging.data(hash) }.exceptionOrNull()
        assertTrue("an adapter error, never an OutOfMemoryError: $e", e is SyncAdapterException)
    }

    @Test
    fun aCorruptedByteIsInvalidAndKeepsThePriorHead() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        Sessions.run(a, b)
        val d = a.doc("a1")
        val prior = b.store.heads(d).first().rev
        a.adapter.setNote(d, SyncIds.label("note:a1"), "cambiado")
        val r = Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(corruptBinary = 0))
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(listOf(SyncReceiptOutcome.Rejected(SyncErrorCode.INVALID_OBJECT)), r.a.sent.values.toList())
        assertEquals(prior, b.store.heads(d).firstOrNull()?.rev)
        assertEquals(listOf(SyncReceiptOutcome.Committed), Sessions.run(a, b).a.sent.values.toList())
        assertConverged(a, b)
    }

    private class Cut {
        var full = false
        fun check(f: SyncFrame): Boolean {
            if (f.kind != SyncFrameKind.BINARY) return false
            if (full) return true
            full = f.bodySize == SyncFrameLimits.MAX_BINARY_BODY
            return false
        }
    }

    @Test
    fun resumeUsesTheVerifiedPrefixAndAWrongPrefixRestartsFromZero() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1", image = BIG)
        val cut = Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(closeWhen = Cut()::check))
        assertNotEquals(SyncSessionSummary.End.Done, cut.a.end)
        assertEquals(listOf(262_144L), b.store.pendingTransfers(a.pin).filter { it.received < it.bytes }.map { it.received })
        val resumed = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, resumed.b.end)
        assertTrue(resumed.bMessages.any { it is SyncMessage.Want && it.offset == 262_144L })
        assertTrue(resumed.b.bytesIn < 600_000)
        assertConverged(a, b)
        assertEquals(emptyList<SyncPendingTransfer>(), b.store.pendingTransfers(a.pin))

        a.adapter.setNote(a.doc("a1"), SyncIds.label("note:a1"), "otra vez")
        a.adapter.addImage(a.doc("a1"), SyncIds.label("image:2"), BIG.reversedArray())
        Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(closeWhen = Cut()::check))
        val t = b.store.pendingTransfers(a.pin).first { it.received < it.bytes && it.received > 0 }
        val file = b.staging.resolve(a.pin.value.take(16)).resolve(SqlSyncStore.stagedName(t.hash))
        val bytes = file.readBytes()
        bytes[10] = (bytes[10].toInt() xor 0xFF).toByte()
        file.writeBytes(bytes)
        val restarted = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, restarted.b.end)
        val offsets = restarted.bMessages.filterIsInstance<SyncMessage.Want>().filter { it.hash == t.hash }.map { it.offset }
        assertEquals("the damaged prefix restarts from 0", listOf(t.received, 0L), offsets)
        assertConverged(a, b)
    }

    @Test
    fun aMixedDocumentWithOneUnsupportedRecordWaitsForTheUpgrade() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "plain")
        seed(a, "mixed", image = byteArrayOf(1, 2, 3))
        b.adapter.supportedTypes = listOf("fake.note.v1", "fake.root.v1")
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(setOf(SyncReceiptOutcome.Committed, SyncReceiptOutcome.Rejected(SyncErrorCode.UNSUPPORTED_TYPE)), r.a.sent.values.toSet())
        assertNull(b.adapter.snapshot(a.doc("mixed")))
        assertNull(a.store.acknowledgedHead(b.pin, a.doc("mixed")))
        assertNotNull(b.adapter.snapshot(a.doc("plain")))
        b.adapter.supportedTypes = SyncFakeAdapter.ALL_TYPES
        assertEquals(listOf(SyncReceiptOutcome.Committed), Sessions.run(a, b).a.sent.values.toList())
        assertConverged(a, b)
    }

    @Test
    fun divergentEditsOpenAReadyReviewOnBothSidesAndKeepBothHeads() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        Sessions.run(a, b)
        val d = a.doc("a1")
        a.adapter.setNote(d, SyncIds.label("note:a1"), "desde A")
        b.adapter.setNote(d, SyncIds.label("note:a1"), "desde B")
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(listOf(SyncReceiptOutcome.Stored), r.a.sent.values.toList())
        assertEquals(listOf(SyncReceiptOutcome.Stored), r.a.received.values.toList())
        assertTrue(r.has { it is SyncMessage.Plan && it.mode == SyncPlanMode.REVIEW })
        assertNotEquals(a.store.heads(d).first().rev, b.store.heads(d).first().rev)
        assertTrue(b.adapter.snapshot(d)!!.last().contains("desde B"))
        for ((x, y) in listOf(a to b, b to a)) {
            val reviews = SyncReviewLedger(x.store, x.adapter).pending()
            assertEquals(listOf(SyncReviewRecord.State.READY), reviews.map { it.state })
            assertEquals(y.store.heads(d).first().rev, reviews.first().remoteHead)
        }
        assertTrue(a.hooks.events.any { it is SyncSessionEvent.ReviewOpened && it.doc == d })
        val again = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, again.a.end)
        assertEquals("a replayed review moves nothing", listOf(0L, 0L), listOf(again.a.bytesIn, again.b.bytesIn))
        assertEquals(listOf(SyncReceiptOutcome.Stored), again.a.sent.values.toList())
    }

    @Test
    fun threeDevicesConvergeWithoutEchoes() = runBlocking {
        val c = TestPeer("c", root)
        Sessions.grantAll(a, b, SyncIds.label("epoch:ab"), listOf(c.library))
        Sessions.grantAll(b, c, SyncIds.label("epoch:bc"), listOf(a.library))
        Sessions.grantAll(c, a, SyncIds.label("epoch:ca"), listOf(b.library))
        seed(a, "a1")
        Sessions.run(a, b)
        Sessions.run(b, c)
        val last = Sessions.run(c, a)
        assertEquals(SyncSessionSummary.End.Done, last.a.end)
        assertEquals(listOf(0L, 0L), listOf(last.a.bytesIn, last.a.bytesOut))
        assertTrue(last.a.sent.isEmpty() && last.a.received.isEmpty())
        val d = a.doc("a1")
        assertEquals(1, listOf(a, b, c).map { it.store.heads(d).firstOrNull()?.rev }.toSet().size)
        c.adapter.setNote(d, SyncIds.label("note:a1"), "desde C")
        Sessions.run(c, a)
        Sessions.run(a, b)
        val again = Sessions.run(b, c)
        assertTrue(again.a.sent.isEmpty() && again.a.received.isEmpty())
        assertEquals(1, listOf(a, b, c).map { it.store.heads(d).firstOrNull()?.rev }.toSet().size)
        assertConverged(a, c)
    }

    @Test
    fun multiHopThroughARelayWithPartialHistoryConverges() = runBlocking {
        val c = TestPeer("c", root)
        val d = TestPeer("d", root)
        Sessions.grantAll(a, b, SyncIds.label("epoch:ab"), listOf(c.library, d.library))
        Sessions.grantAll(b, c, SyncIds.label("epoch:bc"), listOf(a.library, d.library))
        Sessions.grantAll(c, a, SyncIds.label("epoch:ca"), listOf(b.library, d.library))
        Sessions.grantAll(a, d, SyncIds.label("epoch:ad"), listOf(b.library, c.library))
        val doc = a.doc("x")
        a.adapter.createDoc(doc, "X")
        a.adapter.setNote(doc, SyncIds.label("n"), "1")
        Sessions.run(a, b)
        a.adapter.setNote(doc, SyncIds.label("n"), "2")
        Sessions.run(a, d)
        a.adapter.setNote(doc, SyncIds.label("n"), "3")
        val ac = Sessions.run(a, c)
        assertEquals(SyncSessionSummary.End.Done, ac.b.end)
        assertEquals("the new document arrives with its ancestry", 3, c.store.ancestry(doc, c.store.heads(doc).first().rev, 10).size)
        val bc = Sessions.run(b, c)
        assertEquals(SyncSessionSummary.End.Done, bc.a.end)
        assertEquals(SyncSessionSummary.End.Done, bc.b.end)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Committed), bc.a.received.values.toList())
        assertEquals(b.store.heads(doc).firstOrNull()?.rev, c.store.heads(doc).firstOrNull()?.rev)
        assertConverged(b, c)
    }

    /** F-034: the ancestry walk of documents this device does not hold is bounded per round; the documents still arrive. */
    @Test
    fun theAncestryWalkOfNewDocumentsIsBoundedPerRound() = runBlocking {
        val c = TestPeer("c", root)
        Sessions.grantAll(a, b, SyncIds.label("epoch:ab"), listOf(c.library))
        Sessions.grantAll(a, c, SyncIds.label("epoch:ac"), listOf(b.library))
        val docs = (0 until 5).map { a.doc("x$it") }
        docs.forEachIndexed { i, d -> a.adapter.createDoc(d, "X$i") }
        for (text in listOf("1", "2", "3")) {
            for (d in docs) a.adapter.setNote(d, SyncIds.label("n"), text)
            Sessions.run(a, c)
        }
        b.historyBudget = 2
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals("the walk stops at the per-round bound", 2 * SessionRunner.NEW_ANCESTRY_FACTOR,
            r.bMessages.count { it is SyncMessage.WantHistory })
        for (d in docs) assertEquals(a.store.heads(d).first().rev, b.store.heads(d).first().rev)
    }

    /** F-032: a review-mode plan keeps the remote ancestry it fetched with WANT_HISTORY (relay duty). */
    @Test
    fun aReviewKeepsTheRemoteAncestryItFetched() = runBlocking {
        val c = TestPeer("c", root)
        Sessions.grantAll(a, b, SyncIds.label("epoch:ab"), listOf(c.library))
        Sessions.grantAll(a, c, SyncIds.label("epoch:ac"), listOf(b.library))
        val doc = a.doc("x")
        a.adapter.createDoc(doc, "X")
        a.adapter.setNote(doc, SyncIds.label("n"), "1")
        Sessions.run(a, b)
        a.adapter.setNote(doc, SyncIds.label("n"), "2")
        Sessions.run(a, c)
        a.adapter.setNote(doc, SyncIds.label("n"), "3")
        Sessions.run(a, c)
        b.adapter.setNote(doc, SyncIds.label("n"), "b")
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(listOf(SyncReceiptOutcome.Stored), r.a.sent.values.toList())
        val remote = a.store.heads(doc).first().rev
        assertEquals("the stored remote revision keeps its fetched ancestry", 3, b.store.ancestry(doc, remote, 10).size)
    }

    @Test
    fun anAncestorTheRelayDoesNotHoldIsAnUnknownBaseNotAProtocolError() = runBlocking {
        val c = TestPeer("c", root)
        Sessions.grantAll(a, b, SyncIds.label("epoch:ab"), listOf(c.library))
        Sessions.grantAll(b, c, SyncIds.label("epoch:bc"), listOf(a.library))
        Sessions.grantAll(c, a, SyncIds.label("epoch:ca"), listOf(b.library))
        val doc = a.doc("x")
        a.adapter.createDoc(doc, "X")
        a.adapter.setNote(doc, SyncIds.label("n"), "1")
        Sessions.run(a, b)
        a.adapter.setNote(doc, SyncIds.label("n"), "2")
        Sessions.run(a, c)
        a.adapter.setNote(doc, SyncIds.label("n"), "3")
        Sessions.run(a, c)
        val head = c.store.heads(doc).first()
        c.sql.execute("DELETE FROM mochila_sync_revisions WHERE doc = ? AND rev <> ?",
            listOf(SyncSqlValue.Text(doc.value), SyncSqlValue.Text(head.rev.value)))
        seed(c, "other")
        val bc = Sessions.run(b, c)
        assertEquals(SyncSessionSummary.End.Done, bc.a.end)
        assertEquals(SyncSessionSummary.End.Done, bc.b.end)
        assertTrue(bc.bMessages.any { it is SyncMessage.ErrorReport && it.code == SyncErrorCode.INVALID_OBJECT && it.id != null })
        assertNotNull("an independent document still syncs", b.adapter.snapshot(c.doc("other")))
        assertTrue("the unverifiable base is reviewed, not applied", SyncReceiptOutcome.Stored in bc.a.received.values)
    }

    @Test
    fun concurrentRoundsWithTwoPeersCaptureOneRevisionPerEdit() = runBlocking {
        val c = TestPeer("c", root)
        Sessions.grantAll(a, b, SyncIds.label("epoch:ab"), listOf(c.library))
        Sessions.grantAll(a, c, SyncIds.label("epoch:ac"), listOf(b.library))
        val d = a.doc("x")
        a.adapter.createDoc(d, "X")
        for (i in 0 until 10) {
            a.adapter.setNote(d, SyncIds.label("n"), "v$i")
            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) {
                val r1 = async { Sessions.run(a, b) }
                val r2 = async { Sessions.run(a, c) }
                r1.await()
                r2.await()
            }
            val ha = a.store.heads(d).firstOrNull()?.rev
            assertEquals("edit $i", ha, b.store.heads(d).firstOrNull()?.rev)
            assertEquals("edit $i", ha, c.store.heads(d).firstOrNull()?.rev)
        }
        val revs = a.sql.query("SELECT COUNT(*) AS n FROM mochila_sync_revisions WHERE doc = ?", listOf(SyncSqlValue.Text(d.value)))
            .first().long("n")
        assertEquals(10L, revs)
    }

    @Test
    fun anAdapterFailureRejectsOnlyThatPlan() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        seed(a, "a2")
        var once = false
        b.hooks.onEvent = { e ->
            if (e is SyncSessionEvent.Transferred && !once) { once = true; b.adapter.failApply = true }
            if (e is SyncSessionEvent.Outcome) b.adapter.failApply = false
        }
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(1, r.a.sent.values.count { it == SyncReceiptOutcome.Committed })
        assertEquals(1, r.a.sent.values.count { it == SyncReceiptOutcome.Rejected(SyncErrorCode.INVALID_OBJECT) })
    }

    @Test
    fun aPeerCannotPushANewDocumentOutsideTheReceiversGrant() = runBlocking {
        a.trust(b)
        b.trust(a)
        val x = a.doc("x")
        val y = a.doc("y")
        seed(a, "x")
        seed(a, "y", note = "privado")
        val e = SyncIds.label("epoch:x")
        a.store.saveGrant(SyncGrant(b.pin, e, listOf(SyncMessage.SubscribeRoot(x, false), SyncMessage.SubscribeRoot(y, false)), emptyList(),
            SyncGrantState.ACTIVE, 0))
        b.store.saveGrant(SyncGrant(a.pin, e, emptyList(), listOf(SyncMessage.SubscribeRoot(x, false)), SyncGrantState.ACTIVE, 0))
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.UNAUTHORIZED), r.b.end)
        assertNull(b.adapter.snapshot(y))
        assertTrue(b.store.heads(y).isEmpty())
    }

    @Test
    fun aPlanForARevisionOtherThanTheAdvertisedHeadIsRejected() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        Sessions.run(a, b)
        a.adapter.setNote(a.doc("a1"), SyncIds.label("note:a1"), "nuevo")
        val prior = b.store.heads(a.doc("a1")).firstOrNull()?.rev
        val other = Sha256Hex.digest("otro".toByteArray())
        val r = Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(rewrite = { m ->
            if (m is SyncMessage.Heads) SyncMessage.Heads(m.entries.map { it.copy(digest = other) }, m.last) else m
        }))
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Rejected(SyncErrorCode.INVALID_OBJECT)), r.a.sent.values.toList())
        assertEquals(prior, b.store.heads(a.doc("a1")).firstOrNull()?.rev)
    }

    @Test
    fun anEditCommittedDuringTheTransferBecomesALocalRevisionAndThePlanIsStale() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        Sessions.run(a, b)
        val d = a.doc("a1")
        val base = b.store.heads(d).first().rev
        a.adapter.setNote(d, SyncIds.label("note:a1"), "desde A")
        var once = false
        b.hooks.onEvent = { e ->
            if (e is SyncSessionEvent.Transferred && !once) {
                once = true
                b.adapter.setNote(d, SyncIds.label("note:b"), "trazo nuevo")
            }
        }
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Rejected(SyncErrorCode.STALE_BASE)), r.a.sent.values.toList())
        val head = b.store.heads(d).first()
        assertNotEquals("the local edit is a revision now", base, head.rev)
        assertEquals(listOf(base), head.parents)
        assertTrue(b.adapter.snapshot(d)!!.any { it.contains("trazo nuevo") })
        b.hooks.onEvent = null
        val next = Sessions.run(a, b)
        assertEquals("divergence goes to review", listOf(SyncReceiptOutcome.Stored), next.a.sent.values.toList())
    }

    @Test
    fun aDataLengthBeyondTheObjectIsAProtocolError() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        val r = Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(rewrite = { m ->
            if (m is SyncMessage.DataHeader) m.copy(length = m.length + 1_000_000) else m
        }))
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), r.b.end)
        assertNull(b.adapter.snapshot(a.doc("a1")))
    }

    @Test
    fun aConflictThatDoesNotNameThePlannedHeadIsAProtocolError() = runBlocking {
        // A deletion held for concurrent work below it is answered with CONFLICT.
        Sessions.grantAll(a, b)
        seed(a, "a1")
        seed(a, "child")
        Sessions.run(a, b)
        a.adapter.deleteAffects = mapOf(a.doc("a1") to listOf(a.doc("child")))
        a.adapter.deleteDoc(a.doc("a1"))
        b.adapter.setNote(a.doc("child"), SyncIds.label("note:child"), "desde B")
        val r = Sessions.run(a, b, faultsB = SyncFaultTransport.Faults(rewrite = { m ->
            if (m is SyncMessage.Conflict) m.copy(heads = listOf(SyncIds.label("x"), SyncIds.label("y"))) else m
        }))
        assertEquals(SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), r.a.end)
    }

    @Test
    fun objectsAboveThePeersMaxBytesAreNotOffered() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "small")
        seed(a, "big", image = BIG)
        b.maxObjectBytes = 100_000
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(1, r.aMessages.count { it is SyncMessage.Plan })
        assertEquals(1, r.a.sent.values.count { it == SyncReceiptOutcome.Rejected(SyncErrorCode.INVALID_OBJECT) })
        assertNotNull(b.adapter.snapshot(a.doc("small")))
        assertTrue(r.b.bytesIn < 100_000)
    }

    @Test
    fun pendingRowsOfASupersededPlanAreDroppedAfterTheNextRound() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1", image = BIG)
        Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(closeWhen = Cut()::check))
        val stale = b.store.pendingTransfers(a.pin).filter { it.received < it.bytes }
        assertFalse("no partial object", stale.isEmpty())
        val dir = b.staging.resolve(a.pin.value.take(16))
        assertTrue(dir.resolve(SqlSyncStore.stagedName(stale[0].hash)).exists())
        a.adapter.addImage(a.doc("a1"), SyncIds.label("image:a1"), BIG.reversedArray())
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertTrue(b.store.pendingTransfers(a.pin).isEmpty())
        assertTrue(dir.listFiles()!!.none { it.name.endsWith(".part") })
    }

    @Test
    fun aSenderRevokeMidObjectStopsTheStreamAndTheReceiverRevokes() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1", image = BIG)
        var full = 0
        val r = Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(closeWhen = { f ->
            if (f.kind == SyncFrameKind.BINARY && f.bodySize == SyncFrameLimits.MAX_BINARY_BODY) {
                full++
                if (full == 1) a.store.grants(b.pin).firstOrNull { it.state == SyncGrantState.ACTIVE }?.let {
                    a.store.saveGrant(it.copy(state = SyncGrantState.REVOKED))
                }
            }
            false
        }))
        assertEquals(SyncSessionSummary.End.Cancelled, r.a.end)
        assertEquals(SyncSessionSummary.End.Cancelled, r.b.end)
        assertEquals("the rest of the object is not streamed", 1,
            r.aSent.count { it.kind == SyncFrameKind.BINARY && it.bodySize == SyncFrameLimits.MAX_BINARY_BODY })
        val tail = r.aMessages.takeLast(2)
        assertEquals(SyncMessage.Scope(Sessions.EPOCH, SyncScopeState.REVOKE), tail.first())
        assertTrue("CANCEL follows SCOPE(revoke): $tail", tail.last() is SyncMessage.Cancel)
        assertNull("the receiver revoked too", b.activeGrant(a))
        assertNull(b.adapter.snapshot(a.doc("a1")))
    }

    /** F-031: a revoke the sender sees at a WANT, before any DATA, still sends SCOPE(revoke) then CANCEL. */
    @Test
    fun aSenderRevokeSeenAtAWantSendsScopeRevokeThenCancel() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        var done = false
        val r = Sessions.run(a, b, faultsB = SyncFaultTransport.Faults(closeWhen = { f ->
            if (!done && f.kind == SyncFrameKind.JSON && runCatching { SyncMessageCodec.decode(f.body) }.getOrNull() is SyncMessage.Want) {
                a.store.grants(b.pin).firstOrNull { it.state == SyncGrantState.ACTIVE }?.let {
                    done = true
                    a.store.saveGrant(it.copy(state = SyncGrantState.REVOKED))
                }
            }
            false
        }))
        assertEquals(SyncSessionSummary.End.Cancelled, r.a.end)
        assertEquals(SyncSessionSummary.End.Cancelled, r.b.end)
        assertTrue("no DATA after the revoke", r.aMessages.none { it is SyncMessage.DataHeader })
        val tail = r.aMessages.takeLast(2)
        assertEquals(SyncMessage.Scope(Sessions.EPOCH, SyncScopeState.REVOKE), tail.first())
        assertTrue("CANCEL follows SCOPE(revoke): $tail", tail.last() is SyncMessage.Cancel)
        assertNull("the receiver revoked too", b.activeGrant(a))
        assertNull(b.adapter.snapshot(a.doc("a1")))
    }

    @Test
    fun aReceivedDeletionRecordsATrashMarkerByTheReceiversClockDespiteSkew() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        val clockA = SyncManualClock(1_800_000_000_000 + 9 * 86_400_000L)
        val clockB = SyncManualClock(1_800_000_000_000)
        Sessions.run(a, b, clockA = clockA, clockB = clockB)
        a.adapter.deleteDoc(a.doc("a1"))
        val r = Sessions.run(a, b, clockA = clockA, clockB = clockB)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Committed), r.a.sent.values.toList())
        val ledger = SyncTrashLedger(b.store, b.adapter, clockB::nowMillis)
        val marker = ledger.marker(a.doc("a1"))!!
        assertEquals(clockB.nowMillis(), marker.receivedAtMillis)
        assertEquals(30L, SyncTrashLedger.daysLeft(marker, clockB.nowMillis()))
        assertEquals(SyncMarkerState.RESTORABLE, ledger.markerState(a.doc("a1")))
        assertEquals(a.store.heads(a.doc("a1")).map { it.rev }, b.store.heads(a.doc("a1")).map { it.rev })
        Sessions.run(a, b, clockA = clockA, clockB = clockB)
        assertEquals(marker.receivedAtMillis, ledger.marker(a.doc("a1"))?.receivedAtMillis)
    }

    // Transition table

    private fun samples(e: WireUuid, h: Sha256Hex): Map<SyncMessageType, SyncMessage> = mapOf(
        SyncMessageType.HELLO to SyncMessage.Hello(1, "fake", 1, emptyList(), emptyList(), 1),
        SyncMessageType.ROOTS to SyncMessage.Roots(emptyList(), true),
        SyncMessageType.SUBSCRIBE to SyncMessage.Subscribe(e, emptyList(), true),
        SyncMessageType.SCOPE to SyncMessage.Scope(e, SyncScopeState.APPROVE),
        SyncMessageType.HEADS to SyncMessage.Heads(emptyList(), true),
        SyncMessageType.HISTORY to SyncMessage.History(e, e, emptyList(), h),
        SyncMessageType.WANT_HISTORY to SyncMessage.WantHistory(e, e),
        SyncMessageType.PLAN to SyncMessage.Plan(e, e, null, e, e, h, 1, emptyList(), SyncPlanMode.APPLY),
        SyncMessageType.OBJECTS to SyncMessage.Objects(e, emptyList(), true),
        SyncMessageType.PLANNED to SyncMessage.Planned(e),
        SyncMessageType.CAPACITY to SyncMessage.Capacity(e, 0, 0, 0, true),
        SyncMessageType.WANT to SyncMessage.Want(h, 0),
        SyncMessageType.DATA to SyncMessage.DataHeader(h, 0, 0),
        SyncMessageType.END to SyncMessage.End(h),
        SyncMessageType.COMMITTED to SyncMessage.Committed(e, e, e, h),
        SyncMessageType.CONFLICT to SyncMessage.Conflict(e, listOf(e, SyncIds.label("other"))),
        SyncMessageType.WANT_BRANCH to SyncMessage.WantBranch(e, e),
        SyncMessageType.STORED to SyncMessage.Stored(e, e, e, h),
        SyncMessageType.ERROR to SyncMessage.ErrorReport(SyncErrorCode.PROTOCOL, null),
        SyncMessageType.CANCEL to SyncMessage.Cancel(e),
        SyncMessageType.DONE to SyncMessage.Done(e),
    )

    private suspend fun prepared(base: File): Pair<TestPeer, TestPeer> {
        val x = TestPeer("a", base)
        val y = TestPeer("b", base)
        Sessions.grantAll(x, y)
        seed(x, "a1", image = BIG)
        seed(y, "b1")
        Sessions.run(x, y)
        x.adapter.setNote(x.doc("a1"), SyncIds.label("note:a1"), "otra")
        y.adapter.setNote(y.doc("b1"), SyncIds.label("note:b1"), "otra")
        x.store.saveGrant(SyncGrant(y.pin, SyncIds.label("epoch:2"), listOf(SyncMessage.SubscribeRoot(x.library, true)),
            listOf(SyncMessage.SubscribeRoot(y.library, true)), SyncGrantState.PROPOSED, 0))
        return x to y
    }

    @Test
    fun everyIllegalMessageInEveryStateIsAProtocolErrorAndCloses() = runBlocking {
        val base = Sessions.tempRoot()
        try {
            val (x, y) = prepared(base)
            val recorded = Sessions.run(x, y)
            assertEquals(SyncSessionSummary.End.Done, recorded.a.end)
            val first = HashMap<SyncSessionState, Int>()
            recorded.aSession.trace.forEachIndexed { i, s -> first.putIfAbsent(s, i) }
            assertEquals("every state is reached", SyncSessionState.entries.toSet(), first.keys)
            val samples = samples(SyncIds.label("x"), Sha256Hex.digest(ByteArray(0)))
            var checked = 0
            for (state in SyncSessionState.entries) {
                val k = first[state]!!
                val injections = SyncMessageType.entries.filter { it !in state.accepted }.map { SyncMessageCodec.frame(samples[it]!!) } +
                    SyncFrame(SyncFrameKind.BINARY, byteArrayOf(0))
                for (frame in injections) {
                    val run = Sessions.tempRoot()
                    try {
                        val (p, q) = prepared(run)
                        val (tp, tq) = SyncMemoryTransport.pair(p.pin, q.pin)
                        val log = SyncFaultTransport(tp)
                        val session = p.session()
                        val summary = async { session.run(log) }
                        for (f in recorded.bSent.take(k)) tq.send(f)
                        tq.send(frame)
                        assertEquals("$state ${frame.kind}", SyncSessionSummary.End.Error(SyncErrorCode.PROTOCOL), summary.await().end)
                        assertEquals("$state", k + 1, session.trace.size)
                        assertEquals("$state", SyncMessage.ErrorReport(SyncErrorCode.PROTOCOL, null),
                            log.log.last().let { SyncMessageCodec.decode(it.body) })
                        checked += 1
                    } finally {
                        run.deleteRecursively()
                    }
                }
            }
            assertTrue(checked > 150)
        } finally {
            base.deleteRecursively()
        }
    }
}
