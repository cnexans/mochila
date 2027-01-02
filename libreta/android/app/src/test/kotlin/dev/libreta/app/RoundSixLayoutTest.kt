package dev.libreta.app

import dev.libreta.core.PaperColor
import dev.libreta.core.PaperGeometry
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import dev.libreta.core.SearchHit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Review round 6 (JVM): text on ruled lines, search rows from `text` + `matches`, TeX error messages upright. */
class RoundSixLayoutTest {
    private fun paper(t: PaperTemplate) = PaperSpec.standard(t, PaperColor.ORGANIC, PaperSize.A4)
    private val mm = PaperGeometry.POINTS_PER_MILLIMETER

    /** Finding «Text boxes on ruled paper do not snap their baselines to the ruled lines». */
    @Test
    fun newTextBoxesSitOnTheRuleOfTheLineTapped() {
        val medium = paper(PaperTemplate.RULED_MEDIUM)
        val rules = RuledText.rules(medium)
        assertEquals(25 * mm, rules.first(), 1e-9)
        assertEquals(7.1 * mm, rules[1] - rules[0], 1e-9)
        val offset = 13.0
        // A tap anywhere in a line's band (from the rule above, exclusive, down to its rule) writes on that rule.
        for (y in listOf(rules[3] - 7.1 * mm + 0.01, rules[3] - 10, rules[3] - 0.5, rules[3])) {
            assertEquals("tap at $y", rules[3], RuledText.lineRule(medium, y)!!, 1e-9)
            assertEquals(rules[3] - offset, RuledText.newBoxTop(medium, y, offset, 24.0), 1e-9)
        }
        // Just under a rule is the next line.
        assertEquals(rules[4], RuledText.lineRule(medium, rules[3] + 0.5)!!, 1e-9)
        // The first line's band starts one spacing above it; the header above that and the bottom margin stay free.
        assertEquals(rules[0], RuledText.lineRule(medium, rules[0] - 7.0 * mm)!!, 1e-9)
        assertNull(RuledText.lineRule(medium, rules[0] - 7.2 * mm))
        assertNull(RuledText.lineRule(medium, rules.last() + 1))
        assertEquals(30.0, RuledText.newBoxTop(medium, 40.0, offset, 24.0), 1e-9)
        // Every ruled template, never the others (the box starts 10 pt above the point, as before).
        for (t in listOf(PaperTemplate.RULED_NARROW, PaperTemplate.RULED_WIDE, PaperTemplate.COLUMNS_2, PaperTemplate.COLUMNS_3, PaperTemplate.LEGAL_PAD)) {
            val p = paper(t)
            val r = RuledText.rules(p)
            assertEquals(PaperGeometry.ruleSpacing(t)!! * mm, r[1] - r[0], 1e-9)
            assertEquals(r[5] - offset, RuledText.newBoxTop(p, r[5] - 3, offset, 24.0), 1e-9)
        }
        for (t in PaperTemplate.values().filter { PaperGeometry.ruleSpacing(it) == null }) {
            val p = paper(t)
            assertTrue(RuledText.rules(p).isEmpty())
            assertEquals(t.raw, 290.0, RuledText.newBoxTop(p, 300.0, offset, 24.0), 1e-9)
        }
        // «Ajustar a los renglones» off: as on other papers.
        assertEquals(rules[3] - 13.0, RuledText.newBoxTop(medium, rules[3] - 3, offset, 24.0, snap = false), 1e-9)
        // Kept on the page.
        assertEquals(medium.height - 24, RuledText.newBoxTop(paper(PaperTemplate.BLANK), medium.height + 50, offset, 24.0), 1e-9)
    }

    @Test
    fun restyledBoxesKeepTheirBaselineOnTheRule() {
        val medium = paper(PaperTemplate.RULED_MEDIUM)
        val rule = RuledText.rules(medium)[6]
        // On the rule: a larger size moves the top up by the growth of the first-baseline offset.
        assertEquals(rule - 26.0, RuledText.restyledTop(medium, rule - 13.0, 13.0, 26.0), 1e-9)
        assertEquals(rule - 26.0, RuledText.restyledTop(medium, rule - 13.0 + 0.4, 13.0, 26.0) , 0.41)
        // Off the rules (or on paper without them) the top stays.
        assertEquals(rule - 20.0, RuledText.restyledTop(medium, rule - 20.0, 13.0, 26.0), 1e-9)
        assertEquals(100.0, RuledText.restyledTop(paper(PaperTemplate.GRID_5), 100.0, 13.0, 26.0), 1e-9)
        assertTrue(RuledText.onRule(medium, rule + 0.5))
        assertFalse(RuledText.onRule(medium, rule + 0.6))
    }

    /** Leftover of round 5: Android's search rows read `text` + `matches` (UTF-16), never the « » snippet. */
    @Test
    fun searchRowsHighlightTheMatchedRanges() {
        assertEquals(listOf("😀 " to false, "año" to true, " nuevo" to false), SearchHighlight.runs("😀 año nuevo", listOf(3..5)))
        // The user's own guillemets are text, not markers.
        val text = "Dijo «hola» al mundo"
        assertEquals(listOf("Dijo «" to false, "hola" to true, "» al " to false, "mundo" to true), SearchHighlight.runs(text, listOf(15..19, 6..9)))
        // Out of bounds, empty, overlapping or splitting a surrogate pair: skipped, the text still whole.
        val bad = SearchHighlight.runs("😀 año", listOf(1..1, 4..3, 3..5, 4..4, 5..98))
        assertEquals("😀 año", bad.joinToString("") { it.first })
        assertEquals(listOf("año"), bad.filter { it.second }.map { it.first })
        assertEquals(listOf("abc" to false), SearchHighlight.runs("abc", emptyList()))
        assertTrue(SearchHighlight.runs("", emptyList()).isEmpty())
        // What TalkBack reads: where, then the hit's text.
        val hit = SearchHit(SearchHit.Kind.TEXT, "n", "Física", "p", 3, "e", "la «ley» de Ohm", listOf(5..7))
        assertEquals("Resultado en «Física», página 3: la «ley» de Ohm", searchResultDescription(hit))
        assertEquals("Resultado en «Física»", searchResultDescription(SearchHit(SearchHit.Kind.NOTEBOOK, "n", "Física", null, null, null, "Física", listOf(0..5))))
    }

    /** Leftover of round 5: the TeX error's message is upright, the TeX it quotes in monospace (the Apple drawers' runs). */
    @Test
    fun texErrorMessagesQuoteTexInMonospace() {
        assertEquals(
            listOf(" (Undefined control sequence " to false, "\\foo" to true, ")" to false),
            TextBoxPainter.errorMessageRuns(" (Undefined control sequence \\foo)"),
        )
        assertEquals(
            listOf("Missing " to false, "\\{" to true, " and " to false, "\\frac" to true, "2" to false),
            TextBoxPainter.errorMessageRuns("Missing \\{ and \\frac2"),
        )
        assertEquals(listOf("end " to false, "\\" to true), TextBoxPainter.errorMessageRuns("end \\"))
        assertEquals(listOf("sin TeX" to false), TextBoxPainter.errorMessageRuns("sin TeX"))
    }
}
