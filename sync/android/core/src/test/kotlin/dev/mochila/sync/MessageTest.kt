package dev.mochila.sync

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class MessageTest {
    private val expected = Corpus.json("messages/expected.json")
    private val valid = expected["valid"]!!.members!!
    private val invalid = expected["invalid"]!!.members!!

    private fun files(dir: String) = Corpus.root.resolve(dir).list()!!.filter { it.endsWith(".json") }.toSet()

    /** expected.json lists every fixture file and nothing else. */
    @Test
    fun expectationsCoverEveryFixture() {
        assertEquals(files("messages/valid"), valid.map { it.first }.toSet())
        assertEquals(files("messages/invalid"), invalid.map { it.first }.toSet())
    }

    /** Every valid fixture decodes to its type and survives encode → decode; `exact` ones re-encode byte for byte. */
    @Test
    fun validFixturesRoundTrip() {
        val seen = HashSet<SyncMessageType>()
        for ((name, spec) in valid) {
            val body = Corpus.bytes("messages/valid/$name")
            val message = try {
                SyncMessageCodec.decode(body)
            } catch (e: SyncMessageException) {
                fail("$name: $e")
                continue
            }
            assertEquals(name, spec["type"]!!.str, message.type.wire)
            seen += message.type
            val encoded = SyncMessageCodec.encode(message)
            assertEquals(name, message, SyncMessageCodec.decode(encoded))
            assertArrayEquals(name, encoded, SyncMessageCodec.encode(SyncMessageCodec.decode(encoded)))
            if (spec["exact"]!!.bool == true) {
                assertEquals(name, String(body, Charsets.UTF_8), String(encoded, Charsets.UTF_8))
                assertArrayEquals(name, body, encoded)
            }
            val frame = SyncMessageCodec.frame(message)
            assertEquals(name, listOf(frame), SyncFrameDecoder.decodeAll(frame.encoded()))
        }
        assertEquals("every message type has a valid fixture", SyncMessageType.entries.toSet(), seen)
    }

    /** Every invalid fixture is rejected with its code, and the error path never echoes a value. */
    @Test
    fun invalidFixturesAreRejected() {
        for ((name, code) in invalid) {
            val body = Corpus.bytes("messages/invalid/$name")
            try {
                SyncMessageCodec.decode(body)
                fail("$name: accepted")
            } catch (e: SyncMessageException) {
                assertEquals("$name: $e", code.str, e.code.id)
                assertFalse(name, Regex("[^A-Za-z_.\\[\\]0-9]").containsMatchIn(e.path))
                assertFalse(name, e.path.contains("52adee8b"))
            }
        }
    }

    /** The minimal HELLO of WIRE «Byte vectors» parses to the documented values and re-encodes to the same frame. */
    @Test
    fun minimalHelloVector() {
        val hex = "00000070017b2274797065223a2248454c4c4f222c2276223a312c22617070223a226c696272657461222c226164617074" +
            "6572223a312c226665617475726573223a5b5d2c227479706573223a5b226c6962726574612e706167652e7631225d2c226d6178" +
            "4279746573223a313034383537367d"
        val frames = SyncFrameDecoder.decodeAll(hexBytes(hex))
        assertEquals(1, frames.size)
        val message = SyncMessageCodec.decode(frames[0].body)
        assertEquals(SyncMessage.Hello(1, "libreta", 1, emptyList(), listOf("libreta.page.v1"), 1_048_576), message)
        assertEquals(hex, hexString(SyncMessageCodec.frame(message).encoded()))
    }

    companion object {
        private val A = WireUuid("52adee8b-36dc-42f3-8b26-7602921dc9a4")
        private val B = WireUuid("25acdc99-4d91-425c-bf9b-417336160b21")
        private val H = Sha256Hex("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

        /**
         * Compile-time exhaustiveness: both `when` expressions below have no `else`, so a new message type or class
         * fails to build until it has a sample here (and therefore an encoder and decoder round trip).
         */
        fun sample(type: SyncMessageType): SyncMessage = when (type) {
            SyncMessageType.HELLO -> SyncMessage.Hello(1, "lienzo", 1, emptyList(), emptyList(), 1)
            SyncMessageType.ROOTS -> SyncMessage.Roots(listOf(SyncMessage.RootEntry(A, SyncRootKind.DOCUMENT, "t")), true)
            SyncMessageType.SUBSCRIBE -> SyncMessage.Subscribe(A, listOf(SyncMessage.SubscribeRoot(B, true)), false)
            SyncMessageType.SCOPE -> SyncMessage.Scope(A, SyncScopeState.REVOKE)
            SyncMessageType.HEADS -> SyncMessage.Heads(listOf(SyncMessage.HeadEntry(A, B, SyncHeadKind.EXIT, H)), true)
            SyncMessageType.HISTORY -> SyncMessage.History(A, B, listOf(A), H)
            SyncMessageType.WANT_HISTORY -> SyncMessage.WantHistory(A, B)
            SyncMessageType.PLAN -> SyncMessage.Plan(
                A, B, null, A, B, H, 3, listOf("lienzo.connection.v1", "lienzo.root.v1"), SyncPlanMode.APPLY,
            )
            SyncMessageType.OBJECTS -> SyncMessage.Objects(A, listOf(SyncMessage.ObjectEntry(H, 3)), true)
            SyncMessageType.PLANNED -> SyncMessage.Planned(A)
            SyncMessageType.CAPACITY -> SyncMessage.Capacity(A, 1, 2, 3, true)
            SyncMessageType.WANT -> SyncMessage.Want(H, 0)
            SyncMessageType.DATA -> SyncMessage.DataHeader(H, 0, 3)
            SyncMessageType.END -> SyncMessage.End(H)
            SyncMessageType.COMMITTED -> SyncMessage.Committed(A, B, A, H)
            SyncMessageType.CONFLICT -> SyncMessage.Conflict(A, listOf(A, B))
            SyncMessageType.WANT_BRANCH -> SyncMessage.WantBranch(A, B)
            SyncMessageType.STORED -> SyncMessage.Stored(A, B, A, H)
            SyncMessageType.ERROR -> SyncMessage.ErrorReport(SyncErrorCode.STALE_BASE, A)
            SyncMessageType.CANCEL -> SyncMessage.Cancel(A)
            SyncMessageType.DONE -> SyncMessage.Done(B)
        }

        fun label(message: SyncMessage): String = when (message) {
            is SyncMessage.Hello -> "HELLO v${message.v}"
            is SyncMessage.Roots -> "ROOTS ${message.entries.size}"
            is SyncMessage.Subscribe -> "SUBSCRIBE ${message.roots.size}"
            is SyncMessage.Scope -> "SCOPE ${message.state.wire}"
            is SyncMessage.Heads -> "HEADS ${message.entries.size}"
            is SyncMessage.History -> "HISTORY ${message.parents.size}"
            is SyncMessage.WantHistory -> "WANT_HISTORY"
            is SyncMessage.Plan -> "PLAN ${message.mode.wire}"
            is SyncMessage.Objects -> "OBJECTS ${message.entries.size}"
            is SyncMessage.Planned -> "PLANNED"
            is SyncMessage.Capacity -> "CAPACITY ${message.ready}"
            is SyncMessage.Want -> "WANT ${message.offset}"
            is SyncMessage.DataHeader -> "DATA ${message.length}"
            is SyncMessage.End -> "END"
            is SyncMessage.Committed -> "COMMITTED"
            is SyncMessage.Conflict -> "CONFLICT"
            is SyncMessage.WantBranch -> "WANT_BRANCH"
            is SyncMessage.Stored -> "STORED"
            is SyncMessage.ErrorReport -> "ERROR ${message.code.wire}"
            is SyncMessage.Cancel -> "CANCEL"
            is SyncMessage.Done -> "DONE"
        }
    }

    @Test
    fun everyTypeRoundTrips() {
        assertEquals(21, SyncMessageType.entries.size)
        for (type in SyncMessageType.entries) {
            val message = sample(type)
            assertEquals(type, message.type)
            assertTrue(label(message).startsWith(type.wire))
            assertEquals(type.wire, message, SyncMessageCodec.decode(SyncMessageCodec.encode(message)))
        }
        assertEquals(
            listOf(SyncMessageType.ROOTS, SyncMessageType.SUBSCRIBE, SyncMessageType.HEADS, SyncMessageType.OBJECTS),
            SyncMessageType.entries.filter { it.isPaginated },
        )
        for (type in SyncMessageType.entries.filter { it.isPaginated }) assertEquals(type.wire, "last", type.fields.last())
    }

    /** The encoder refuses what the decoder would reject, and messages that do not fit one JSON frame. */
    @Test
    fun encoderRefusesInvalidMessages() {
        val a = WireUuid.random()
        val h = Sha256Hex("0".repeat(64))
        fun code(message: SyncMessage): String? = try {
            SyncMessageCodec.encode(message)
            null
        } catch (e: SyncMessageException) {
            e.code.id
        }
        assertEquals("invalid_value", code(SyncMessage.Conflict(a, listOf(a))))
        assertEquals("duplicate_id", code(SyncMessage.Conflict(a, listOf(a, a))))
        assertEquals("invalid_value", code(SyncMessage.Want(h, SyncWire.MAX_COUNT + 1)))
        assertEquals(
            "unsorted",
            code(SyncMessage.Plan(a, a, null, a, a, h, 0, listOf("libreta.page.v1", "libreta.folder.v1"), SyncPlanMode.APPLY)),
        )
        assertEquals("invalid_value", code(SyncMessage.Hello(1, "Libreta", 1, emptyList(), emptyList(), 1)))
        val big = List(1200) { SyncMessage.RootEntry(WireUuid.random(), SyncRootKind.DOCUMENT, "cuaderno") }
        assertEquals("too_large", code(SyncMessage.Roots(big, true)))
        assertNull(code(SyncMessage.Roots(big.take(400), false)))
        // A lone surrogate cannot be encoded as UTF-8.
        assertTrue(runCatching { SyncMessageCodec.encode(SyncMessage.Roots(listOf(SyncMessage.RootEntry(a, SyncRootKind.FOLDER, "\uD800")), true)) }.isFailure)
    }

    @Test
    fun wireValues() {
        assertTrue(SyncWire.isUuid("00000000-0000-0000-0000-000000000000"))
        assertNull(WireUuid.parse("52ADEE8B-36dc-42f3-8b26-7602921dc9a4"))
        assertNull(WireUuid.parse("52adee8b-36dc-42f3-8b26-7602921dc9a"))
        assertNull(WireUuid.parse("52adee8b-36dc-42f3-8b26_7602921dc9a4"))
        assertEquals(
            "52adee8b-36dc-42f3-8b26-7602921dc9a4",
            WireUuid.of(java.util.UUID.fromString("52ADEE8B-36DC-42F3-8B26-7602921DC9A4")).value,
        )
        assertTrue(SyncWire.isUuid(WireUuid.random().value))
        assertTrue(SyncWire.isCount(0))
        assertTrue(SyncWire.isCount(9_007_199_254_740_991))
        assertFalse(SyncWire.isCount(9_007_199_254_740_992))
        assertFalse(SyncWire.isCount(-1))
        for (id in listOf("libreta.page.v1", "lienzo.connection.v1", "lienzo.root.v12", "a.b_c.v9")) {
            assertTrue(id, SyncWire.isTypeId(id))
        }
        for (id in listOf(
            "libreta.page", "libreta.page.v0", "libreta.page.v01", "Libreta.page.v1", "libreta..v1",
            "libreta.page.v1.x", "libreta.1page.v1", "lib_reta.page.v1", "",
        )) {
            assertFalse(id, SyncWire.isTypeId(id))
        }
        assertTrue(SyncWire.isFeature("review.v1"))
        assertFalse(SyncWire.isFeature("Review"))
        assertTrue(SyncErrorCode.INCOMPATIBLE.closesSession)
        assertTrue(SyncErrorCode.UNAUTHORIZED.closesSession)
        assertTrue(SyncErrorCode.PROTOCOL.closesSession)
        assertFalse(SyncErrorCode.NO_SPACE.closesSession)
    }
}
