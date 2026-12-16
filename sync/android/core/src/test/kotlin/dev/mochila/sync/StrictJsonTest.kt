package dev.mochila.sync

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class StrictJsonTest {
    /** conformance/json/strict.json: every case parses or fails with the listed code; valid ones re-encode exactly. */
    @Test
    fun sharedCorpus() {
        val cases = Corpus.json("json/strict.json")["cases"]!!.items!!
        assertTrue(cases.size > 40)
        for (item in cases) {
            val name = item["name"]!!.str!!
            val input = item["text"]?.str?.toByteArray(Charsets.UTF_8) ?: hexBytes(item["hex"]!!.str!!)
            val expected = item["error"]?.str
            if (expected != null) {
                try {
                    StrictJson.parse(input)
                    fail("$name: accepted")
                } catch (e: StrictJsonException) {
                    assertEquals(name, expected, e.code.id)
                }
            } else {
                val encoded = item["encoded"]!!.str!!.toByteArray(Charsets.UTF_8)
                val value = StrictJson.parse(input)
                assertArrayEquals(name, encoded, SyncJsonWriter.encode(value))
                assertEquals(name, value, StrictJson.parse(encoded))
            }
        }
    }

    @Test
    fun valuesAndOrder() {
        val value = StrictJson.parse("""{"z":"\u00e9","a":[1,-2,null,true]}""".toByteArray())
        assertEquals(
            SyncJson.Obj(
                listOf(
                    "z" to SyncJson.Str("é"),
                    "a" to SyncJson.Arr(listOf(SyncJson.Integer(1), SyncJson.Integer(-2), SyncJson.Null, SyncJson.Bool(true))),
                ),
            ),
            value,
        )
    }

    @Test
    fun errorOffsets() {
        val dup = runCatching { StrictJson.parse("""{"a":1,"a":2}""".toByteArray()) }.exceptionOrNull() as StrictJsonException
        assertEquals(StrictJsonException.Code.DUPLICATE_KEY, dup.code)
        assertEquals(7, dup.offset)
        val utf8 = runCatching { StrictJson.parse(byteArrayOf(0x22, 0x61, 0xFF.toByte(), 0x22)) }.exceptionOrNull()
            as StrictJsonException
        assertEquals(StrictJsonException.Code.INVALID_UTF8, utf8.code)
        assertEquals(2, utf8.offset)
    }

    @Test
    fun writerRefusesLoneSurrogate() {
        assertTrue(runCatching { SyncJsonWriter.encode(SyncJson.Str("a\uD800")) }.isFailure)
    }
}
