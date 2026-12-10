package dev.libreta.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Hostile inputs that must stay bounded in time and memory (mirrors the Swift core's tests of the same names). */
class HostileInputTest {
    /** plainText runs inside write transactions for texts up to maxTextBytes: linear, and no recursion. */
    @Test
    fun markdownPlainHostileInputIsLinear() {
        val n = 40_000
        val cases = listOf(
            "nested links" to "[".repeat(n) + "x" + "](y)".repeat(n),
            "nested images" to "![".repeat(n / 2) + "x" + "](y)".repeat(n / 2),
            "unmatched [" to "[".repeat(300_000),
            "unmatched <" to "<".repeat(300_000) + "http://x",
            "unclosed $" to "$\\$".repeat(100_000),
            "unclosed $$" to "$$\\$".repeat(80_000),
            "stray placeholders" to "1".repeat(100_000),
            "many formulas" to (0 until 20_000).joinToString(" ") { "\$x_{$it}\$" },
        )
        for ((name, text) in cases) {
            val start = System.nanoTime()
            val plain = MarkdownPlain.plainText(text)
            val seconds = (System.nanoTime() - start) / 1e9
            assertFalse(name, plain.isEmpty())
            assertTrue("$name: $seconds s", seconds < 3)
        }
        val deep = MarkdownPlain.plainText("[".repeat(40) + "x" + "](y)".repeat(40))
        assertEquals("[".repeat(8) + "x" + "](y)".repeat(8), deep)
        assertEquals("a -1 b", MarkdownPlain.plainText("a -1 \$b\$"))
    }

    /** Huge custom pages with dot lattices build a bounded display list; tiles get only their part. */
    @Test
    fun paperDotsAreBounded() {
        for (t in listOf(PaperTemplate.DOTS, PaperTemplate.ISOMETRIC)) {
            val paper = PaperSpec.custom(t, PaperColor.WHITE, 14400.0, 14400.0)
            val start = System.nanoTime()
            val whole = PaperGeometry.layout(paper)
            assertTrue(whole.dots.size <= PaperGeometry.MAX_DOTS)
            assertTrue(whole.dots.size > PaperGeometry.MAX_DOTS / 2)
            val tile = PaperGeometry.layout(paper, Rect(7000.0, 7000.0, 512.0, 512.0))
            assertTrue(tile.dots.size < 2000)
            assertTrue((System.nanoTime() - start) / 1e9 < 2)
        }
    }

    /** A text box caches at most 500 distinct formulas and 8 MB of SVG (LibretaCore `test_mathRefreshIsCapped`). */
    @Test
    fun mathRefreshIsCapped() {
        val svg = javaClass.getResource("/x2.svg")!!.readText()
        val typesetter = MathTypesetter { _, _ -> error("cached entries need no engine") }
        val m = MathSvg.metrics(svg, 14.0)!!
        fun entry(i: Int, pad: Int = 0) = MathCache(
            "x_{$i}", false, if (pad > 0) svg.replace("</svg>", "<!--" + "x".repeat(pad) + "--></svg>") else svg,
            m.width, m.height, m.depth,
        )
        val markdown = (0 until 700).joinToString(" ") { "\$x_{$it}\$" }
        val many = TextData(Rect(0.0, 0.0, 10.0, 10.0), markdown, math = (0 until 700).map { entry(it) })
        val start = System.nanoTime()
        val refreshed = typesetter.refresh(many)
        assertTrue((System.nanoTime() - start) / 1e9 < 5)
        assertEquals(Limits.MAX_FORMULAS_PER_TEXT, refreshed.math.size)
        assertEquals("x_{499}", refreshed.math.last().tex)
        assertEquals(MathTypesetter.TOO_MANY_FORMULAS, MathTypesetter.formulaNotice(markdown))
        TextData.fromJson(refreshed.json)
        assertTrue(runCatching { TextData.fromJson(many.json) }.isFailure)
        val big = TextData(
            Rect(0.0, 0.0, 10.0, 10.0), (0 until 6).joinToString(" ") { "\$x_{$it}\$" },
            math = (0 until 6).map { entry(it, pad = 1_900_000) },
        )
        val capped = typesetter.refresh(big)
        assertEquals(4, capped.math.size)
        TextData.fromJson(capped.json)
        val e = runCatching { TextData.fromJson(big.json) }.exceptionOrNull()
        assertTrue(e?.message?.contains("ocupan demasiado") == true)
    }

    /** Review round 3 (LibretaCore `test_svgParsing_isLinearAndBudgeted`): unmatched close tags are O(1), over-budget SVGs are not drawn and are dropped when stored. */
    @Test
    fun svgParsingIsLinearAndBudgeted() {
        val vb = "<svg viewBox=\"0 0 10 10\">"
        val unmatched = vb + "<g>".repeat(500) + "</h>".repeat(150_000) + "<path d=\"M0 0L1 1\"/>" + "</g>".repeat(500) + "</svg>"
        var start = System.nanoTime()
        assertTrue(MathSvg.withinBudget(unmatched))
        assertEquals(1, MathSvg.parse(unmatched)?.shapes?.size)
        assertTrue((System.nanoTime() - start) / 1e9 < 3)
        start = System.nanoTime()
        assertEquals(1, MathSvg.parse(vb + "<text>" + "&".repeat(300_000) + "</text></svg>")?.shapes?.size)
        assertTrue((System.nanoTime() - start) / 1e9 < 3)
        assertEquals("a&bAB<&nope;&&#x0000000041;&#xD800;", XmlScanner.decodeEntities("a&amp;b&#x41;&#66;&lt;&nope;&&#x0000000041;&#xD800;"))
        val deep = vb + "<g>".repeat(MathSvg.MAX_DEPTH + 1) + "</svg>"
        val many = vb + "<g/>".repeat(MathSvg.MAX_ELEMENTS + 1) + "</svg>"
        val long = vb + "<path d=\"M0 0" + "L1 1".repeat(MathSvg.MAX_PATH_COMMANDS) + "\"/></svg>"
        for (svg in listOf(deep, many, long)) {
            assertFalse(MathSvg.withinBudget(svg))
            assertEquals(null, MathSvg.parse(svg))
            assertTrue(MathSvg.items(MathCache("", false, svg, 10.0, 10.0, 0.0), Point.zero, RGBAColor.black).isEmpty())
        }
        assertTrue(MathSvg.withinBudget(vb + "<g>".repeat(MathSvg.MAX_DEPTH - 1) + "</svg>"))
        assertTrue(MathSvg.withinBudget("<svg/>"))
        val ok = MathCache("x", false, "<svg viewBox=\"0 0 10 10\"><path d=\"M0 0L1 1\"/></svg>", 7.0, 10.0, 3.0)
        val text = TextData.of(Rect(0.0, 0.0, 100.0, 40.0), "\$x\$ \$y\$", math = listOf(ok, ok.copy(tex = "y", svg = deep)))
        assertEquals(listOf("x"), text.droppingOverBudgetMath().math.map { it.tex })
    }

    /** Review round 3 (LibretaCore `test_typeset_timeBudgetAndMemo`): a formula over the time limit is «Fórmula demasiado compleja», results are memoized, a refresh stops typesetting new formulas once its budget is spent. */
    @Test
    fun typesetTimeBudgetAndMemo() {
        val svg = "<svg viewBox=\"0 -750 500 1000\"><path d=\"M0 0L1 1\"/></svg>"
        var calls = 0
        val t = MathTypesetter { tex, _ ->
            calls++
            if (tex == "slow") Thread.sleep(400)
            if (tex == "bad") "{\"error\":\"Undefined control sequence\"}" else "{\"svg\":\"${svg.replace("\"", "\\\"")}\"}"
        }
        t.timeLimitMs = 200
        val e = runCatching { t.typeset("slow", false) }.exceptionOrNull() as? MathError
        assertEquals(MathTypesetter.TOO_COMPLEX, e?.message)
        runCatching { t.typeset("slow", false) }
        runCatching { t.typeset("bad", false) }
        runCatching { t.typeset("bad", false) }
        t.typeset("x", false)
        t.typeset("x", false)
        assertEquals(3, calls)
        // An engine that can stop MathJax reports the timeout itself.
        val stopping = MathTypesetter(object : MathEngine {
            override fun typeset(tex: String, display: Boolean) = error("not called")
            override fun typeset(tex: String, display: Boolean, timeoutMs: Long): String = throw MathTimeoutException()
        })
        assertEquals(MathTypesetter.TOO_COMPLEX, runCatching { stopping.typeset("y", false) }.exceptionOrNull()?.message)
        val text = TextData.of(Rect(0.0, 0.0, 100.0, 40.0), "\$x\$ \$q\$")
        assertEquals(listOf("x"), t.refresh(text, 0).math.map { it.tex })
        assertEquals(listOf("x", "q"), t.refresh(text).math.map { it.tex })
    }
}
