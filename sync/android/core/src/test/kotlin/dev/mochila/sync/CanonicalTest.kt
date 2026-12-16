package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class CanonicalTest {
    private fun section(name: String) = Corpus.json("canonical/vectors.json")[name]!!.items!!

    /** Every vector canonicalizes to the exact expected bytes and SHA-256, is a fixed point and is recognized. */
    @Test
    fun vectorsGiveExactBytesAndDigest() {
        val vectors = section("vectors")
        assertTrue(vectors.isNotEmpty())
        for (vector in vectors) {
            val name = vector["name"]!!.str!!
            val input = vector["input"]!!.str!!.toByteArray(Charsets.UTF_8)
            val expected = vector["canonical"]!!.str!!.toByteArray(Charsets.UTF_8)
            val canonical = CanonicalJson.canonicalize(input)
            assertEquals(name, hexString(expected), hexString(canonical))
            assertEquals(name, vector["sha256"]!!.str, Sha256Hex.digest(canonical).value)
            assertEquals(name, vector["sha256"]!!.str, Sha256Hex.digest(expected).value)
            assertEquals(name, hexString(canonical), hexString(CanonicalJson.canonicalize(canonical)))
            assertTrue(name, CanonicalJson.isCanonical(expected))
            assertEquals(name, input.contentEquals(expected), CanonicalJson.isCanonical(input))
        }
    }

    @Test
    fun inputsWithoutCanonicalFormAreRejected() {
        for (vector in section("rejected")) {
            val name = vector["name"]!!.str!!
            val input = vector["input"]!!.str!!.toByteArray(Charsets.UTF_8)
            try {
                CanonicalJson.canonicalize(input)
                fail("$name: accepted")
            } catch (e: StrictJsonException) {
                assertEquals(name, vector["code"]!!.str, e.code.id)
            }
            assertFalse(name, CanonicalJson.isCanonical(input))
        }
    }

    @Test
    fun nonCanonicalSpellingsAreRecognized() {
        for (vector in section("notCanonical")) {
            val name = vector["name"]!!.str!!
            val input = vector["input"]!!.str!!.toByteArray(Charsets.UTF_8)
            CanonicalJson.canonicalize(input)
            assertFalse(name, CanonicalJson.isCanonical(input))
        }
    }

    /** Built values with identical keys have no canonical form; NFC and NFD spellings are different keys. */
    @Test
    fun duplicateKeysAndSurrogatesInBuiltValues() {
        val dup = SyncJson.Obj(listOf("k" to SyncJson.Integer(1), "a" to SyncJson.Null, "k" to SyncJson.Integer(2)))
        try {
            CanonicalJson.encode(SyncJson.Arr(listOf(dup)))
            fail("duplicate accepted")
        } catch (e: CanonicalJsonException) {
            assertEquals(CanonicalJsonException.Code.DUPLICATE_KEY, e.code)
            assertEquals("$[0][2]", e.path)
        }
        val both = SyncJson.Obj(listOf("\u00e9" to SyncJson.Integer(1), "e\u0301" to SyncJson.Integer(2)))
        assertEquals(
            hexString("{\"e\u0301\":2,\"\u00e9\":1}".toByteArray(Charsets.UTF_8)),
            hexString(CanonicalJson.encode(both)),
        )
        for (value in listOf(SyncJson.Str("a\ud800"), SyncJson.Obj(listOf("\udc00" to SyncJson.Null)))) {
            try {
                CanonicalJson.encode(value)
                fail("lone surrogate accepted")
            } catch (e: CanonicalJsonException) {
                assertEquals(CanonicalJsonException.Code.UNPAIRED_SURROGATE, e.code)
            }
        }
    }

    @Test
    fun digestOfKnownBytes() {
        assertEquals("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", Sha256Hex.digest(ByteArray(0)).value)
        assertEquals(
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            Sha256Hex.digest("abc".toByteArray(Charsets.US_ASCII)).value,
        )
    }
}
