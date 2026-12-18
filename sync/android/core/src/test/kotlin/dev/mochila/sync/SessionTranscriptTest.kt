package dev.mochila.sync

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.Base64

/**
 * The shared session transcripts (conformance/sessions/\*.json), also run by the Swift SessionTranscriptTests, which
 * document the format. Each role is played by this engine against the other role's recorded frames.
 */
class SessionTranscriptTest {
    private class RoleResult(val sent: List<SyncJson>, val end: String, val outcomes: SyncJson, val heads: SyncJson)

    private fun canonical(v: SyncJson?) = v?.let { String(CanonicalJson.encode(it)) } ?: "<missing>"

    @Test
    fun everyTranscriptPassesInBothRoles() = runBlocking {
        val files = Corpus.root.resolve("sessions").listFiles { f -> f.name.endsWith(".json") }!!.sortedBy { it.name }
        assertTrue(files.size >= 12)
        for (file in files) {
            val doc = StrictJson.parse(file.readBytes())
            val setup = doc["setup"]!!.items!!
            for ((role, other) in listOf("a" to "b", "b" to "a")) {
                val label = "${file.name} $role"
                val expected = doc[role]!!
                val peerFrames = doc[other]!!["sent"]!!.items!!.map(::frame)
                val got = replay(role, setup, peerFrames)
                assertEquals("$label end", expected["end"]?.str, got.end)
                assertEquals("$label outcomes", canonical(expected["outcomes"]), canonical(got.outcomes))
                assertEquals("$label heads", canonical(expected["heads"]), canonical(got.heads))
                val want = expected["sent"]!!.items!!
                for (i in 0 until minOf(want.size, got.sent.size)) {
                    assertEquals("$label frame $i", canonical(want[i]), canonical(got.sent[i]))
                }
                assertEquals("$label frame count", want.size, got.sent.size)
            }
        }
    }

    private fun json(f: SyncFrame): SyncJson = when (f.kind) {
        SyncFrameKind.JSON -> SyncJson.Obj(listOf("json" to StrictJson.parse(f.body)))
        SyncFrameKind.BINARY -> SyncJson.Obj(listOf("binary" to SyncJson.Str(Base64.getEncoder().encodeToString(f.body))))
    }

    private fun frame(j: SyncJson): SyncFrame {
        j["json"]?.let { return SyncFrame(SyncFrameKind.JSON, CanonicalJson.encode(it)) }
        return SyncFrame(SyncFrameKind.BINARY, Base64.getDecoder().decode(j["binary"]!!.str!!))
    }

    private suspend fun peers(setup: List<SyncJson>, root: File): Pair<TestPeer, TestPeer> {
        val a = TestPeer("a", root)
        val b = TestPeer("b", root)
        for (op in setup) {
            val name = op["op"]?.str
            val p = if (op["peer"]?.str == "b") b else a
            val q = if (p === a) b else a
            val doc = op["doc"]?.str?.let(p::doc)
            when (name) {
                "grant" -> Sessions.grantAll(a, b, SyncIds.label(op["epoch"]!!.str!!))
                "trust" -> p.trust(q)
                "propose" -> p.store.saveGrant(SyncGrant(q.pin, SyncIds.label(op["epoch"]!!.str!!),
                    listOf(SyncMessage.SubscribeRoot(p.library, true)), p.activeGrant(q)?.incoming ?: emptyList(), SyncGrantState.PROPOSED, 0))
                "narrow" -> p.store.saveGrant(SyncGrant(q.pin, SyncIds.label(op["epoch"]!!.str!!),
                    listOf(SyncMessage.SubscribeRoot(doc!!, false)), emptyList(), SyncGrantState.ACTIVE, 1000))
                "create" -> p.adapter.createDoc(doc!!, op["title"]!!.str!!)
                "note" -> p.adapter.setNote(doc!!, SyncIds.label(op["note"]!!.str!!), op["text"]!!.str!!)
                "image" -> {
                    val n = op["bytes"]!!.long!!.toInt()
                    p.adapter.addImage(doc!!, SyncIds.label(op["image"]!!.str!!), ByteArray(n) { (it * 31 + 7).toByte() })
                }
                "delete" -> p.adapter.deleteDoc(doc!!)
                "types" -> p.adapter.supportedTypes = op["types"]!!.items!!.map { it.str!! }
                "approve" -> p.hooks.approve = op["value"]!!.bool!!
                "adapter" -> p.adapterVersion = op["version"]!!.long!!
                "sync" -> {
                    val r = Sessions.run(a, b)
                    assertEquals("setup sync", SyncSessionSummary.End.Done, r.a.end)
                    assertEquals("setup sync", SyncSessionSummary.End.Done, r.b.end)
                }
                "capture" -> {
                    val (t, _) = SyncMemoryTransport.pair(p.pin, q.pin)
                    t.close()
                    p.session().run(t)
                }
                else -> error("unknown setup op $name")
            }
        }
        return a to b
    }

    private suspend fun replay(role: String, setup: List<SyncJson>, peerFrames: List<SyncFrame>): RoleResult {
        val root = Sessions.tempRoot()
        try {
            val (a, b) = peers(setup, root)
            val (ti, tr) = SyncMemoryTransport.pair(a.pin, b.pin)
            val me = if (role == "a") a else b
            val (mine, theirs) = if (role == "a") ti to tr else tr to ti
            for (f in peerFrames) theirs.send(f)
            val log = SyncFaultTransport(mine)
            val summary = me.session().run(log)
            val heads = me.store.headDocuments().sorted().map { d -> d.value to SyncJson.Str(me.store.heads(d).firstOrNull()?.rev?.value ?: "") }
            return RoleResult(log.log.map(::json), end(summary.end),
                SyncJson.Obj(listOf("received" to outcomes(summary.received), "sent" to outcomes(summary.sent))), SyncJson.Obj(heads))
        } finally {
            root.deleteRecursively()
        }
    }

    private fun end(e: SyncSessionSummary.End) = when (e) {
        SyncSessionSummary.End.Done -> "done"
        SyncSessionSummary.End.Cancelled -> "cancelled"
        SyncSessionSummary.End.TimedOut -> "timed_out"
        is SyncSessionSummary.End.Error -> "error:" + e.code.wire
        is SyncSessionSummary.End.Transport -> "transport"
    }

    private fun outcomes(map: Map<WireUuid, SyncReceiptOutcome>) = SyncJson.Arr(map.map { (id, o) ->
        id.value + " " + when (o) {
            SyncReceiptOutcome.Committed -> "committed"
            SyncReceiptOutcome.Stored -> "stored"
            is SyncReceiptOutcome.Conflict -> "conflict"
            is SyncReceiptOutcome.Rejected -> "rejected:" + o.code.wire
        }
    }.sorted().map { SyncJson.Str(it) })
}
