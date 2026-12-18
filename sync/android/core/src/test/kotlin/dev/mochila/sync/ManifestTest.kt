package dev.mochila.sync

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class ManifestTest {
    private val expected = Corpus.json("manifests/expected.json")
    private val valid = expected["valid"]!!.members!!
    private val invalid = expected["invalid"]!!.members!!

    private fun files(dir: String) = Corpus.root.resolve(dir).list()!!.filter { it.endsWith(".json") }.toSet()

    @Test
    fun expectationsCoverEveryFixture() {
        assertEquals(files("manifests/valid"), valid.map { it.first }.toSet())
        assertEquals(files("manifests/invalid"), invalid.map { it.first }.toSet())
    }

    /**
     * Valid manifests decode for their app, recompute requiredTypes, digest to the expected SHA-256 and re-encode to
     * the identical canonical bytes.
     */
    @Test
    fun validManifestsRoundTripByteForByte() {
        for ((name, spec) in valid) {
            val body = Corpus.bytes("manifests/valid/$name")
            val manifest = try {
                SyncManifestCodec.decode(body, SyncProtocolId(app = spec["app"]!!.str!!))
            } catch (e: SyncManifestException) {
                fail("$name: $e")
                continue
            }
            assertEquals(name, spec["requiredTypes"]!!.items!!.map { it.str!! }, manifest.requiredTypes)
            assertEquals(name, spec["sha256"]!!.str, Sha256Hex.digest(body).value)
            assertEquals(name, spec["bytes"]!!.long, body.size.toLong())
            assertArrayEquals(name, body, SyncManifestCodec.encode(manifest))
            assertTrue(name, CanonicalJson.isCanonical(body))
        }
    }

    @Test
    fun invalidManifestsAreRejectedWithCodeAndPath() {
        for ((name, spec) in invalid) {
            val body = Corpus.bytes("manifests/invalid/$name")
            try {
                SyncManifestCodec.decode(body, SyncProtocolId(app = spec["app"]!!.str!!))
                fail("$name: accepted")
            } catch (e: SyncManifestException) {
                assertEquals("$name: $e", spec["code"]!!.str, e.code.id)
                assertEquals("$name: $e", spec["path"]!!.str, e.path)
                assertFalse(name, Regex("[^A-Za-z_.\\[\\]0-9]").containsMatchIn(e.path))
            }
        }
    }

    /** The encoder refuses what the decoder rejects, so no invalid manifest is ever digested or sent. */
    @Test
    fun encoderRefusesInvalidManifests() {
        val body = Corpus.bytes("manifests/valid/libreta-delete.json")
        val manifest = SyncManifestCodec.decode(body, null)
        try {
            SyncManifestCodec.encode(manifest.copy(root = manifest.doc))
            fail("root accepted")
        } catch (e: SyncManifestException) {
            assertEquals(SyncManifestException.Code.INVALID_VALUE, e.code)
            assertEquals("manifest.root", e.path)
        }
        try {
            SyncManifestCodec.encode(manifest.copy(affected = manifest.affected.reversed()))
            fail("unsorted accepted")
        } catch (e: SyncManifestException) {
            assertEquals(SyncManifestException.Code.UNSORTED, e.code)
        }
    }

    @Test
    fun protocolComparisonIsOptional() {
        val body = Corpus.bytes("manifests/invalid/app-other-than-session.json")
        assertEquals("lienzo", SyncManifestCodec.decode(body, null).app)
        SyncManifestCodec.decode(body, SyncProtocolId(app = "lienzo"))
    }

    @Test
    fun mimeRule() {
        for (good in listOf("application/pdf", "image/png", "image/svg+xml", "application/vnd.ms-excel", "x/0")) {
            assertTrue(good, SyncWire.isMime(good))
        }
        val bad = listOf(
            "", "application", "application/", "/pdf", "Application/pdf", "application/pdf; charset=x", "a/b/c",
            "application/.pdf", "image/pñg", "a".repeat(64) + "/" + "b".repeat(63),
        )
        for (s in bad) assertFalse(s, SyncWire.isMime(s))
    }
}
