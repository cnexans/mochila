package dev.libreta.app

import dev.libreta.core.HandwritingLayout
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.JsonValue
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperGeometry
import dev.libreta.core.PaperLineRole
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import dev.libreta.core.Point
import dev.libreta.core.Rect
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * «Escritura a texto» geometry as the Android app uses it: since review round 2 the app calls the core's
 * `dev.libreta.core.HandwritingLayout` (pinned by conformance/handwriting/) instead of its own copy. These are the
 * app-level expectations of App/LibretaTests/HandwritingTests.swift over the same Hershey fixtures, so both
 * platforms keep grouping lines and placing the converted text alike.
 */
class HandwritingLayoutTest {
    data class Phrase(val text: String, val xHeight: Double, val baseline: Double, val left: Double, val strokes: List<List<StrokePoint>>)

    companion object {
        /** The shared fixture file (conformance/handwriting/files/hershey.json), read in place. */
        fun phrases(): List<Phrase> {
            var dir: File? = File(System.getProperty("user.dir")).absoluteFile
            while (dir != null && !File(dir, "conformance/handwriting/files/hershey.json").isFile) dir = dir.parentFile
            val file = File(dir!!, "conformance/handwriting/files/hershey.json")
            val json = JsonValue.parse(file.readBytes())
            return json["phrases"]!!.arrayValue!!.map { p ->
                Phrase(
                    p["text"]!!.stringValue!!, p["xHeight"]!!.doubleValue!!, p["baseline"]!!.doubleValue!!, p["left"]!!.doubleValue!!,
                    p["strokes"]!!.arrayValue!!.map { s ->
                        s["points"]!!.arrayValue!!.map { v ->
                            val a = v.arrayValue!!.map { it.doubleValue!! }
                            StrokePoint(a[0], a[1], a[2], a[3], a[4], a[5])
                        }
                    },
                )
            }
        }

        private var next = 0

        fun element(points: List<StrokePoint>, tool: InkTool = InkTool.BALLPOINT): Element {
            val b = HandwritingLayout.pointBounds(points)
            return Element(
                "s${next++}", "p", "a", ElementContent.Stroke(StrokeStyle.of(tool, "#1C1C1EFF", 1.4), StrokeBlob.encode(points)),
                b.outsetBy(0.7), 0, 0,
            )
        }

        fun write(phrase: Phrase, dy: Double = 0.0) = phrase.strokes.map { pts -> element(pts.map { it.copy(y = it.y + dy) }) }
    }

    @Test
    fun groupingFindsLinesAndWordsInReadingOrder() {
        val phrases = phrases()
        // «ecuación…» first in time but lower on the page.
        val els = write(phrases[1], dy = 60.0) + write(phrases[0])
        val lines = HandwritingLayout.lines(els)
        assertEquals(2, lines.size)
        assertTrue("top to bottom", lines[0].baseline < lines[1].baseline)
        assertEquals("hola · mundo", 2, lines[0].words.size)
        assertEquals("ecuación · de · segundo · grado", 4, lines[1].words.size)
        assertEquals(phrases[0].baseline, lines[0].baseline, 1.5)
        assertEquals(phrases[0].xHeight, lines[0].xHeight, 1.5)
        assertEquals(phrases[1].baseline + 60, lines[1].baseline, 1.5)
        // Every phrase alone: one line, its words, placement at its left edge with the size from its x-height.
        val words = mapOf("hola mundo" to 2, "ecuación de segundo grado" to 4)
        val paper = PaperSpec.standard(PaperTemplate.BLANK, PaperColor.WHITE, PaperSize.A4)
        for (p in phrases) {
            val l = HandwritingLayout.lines(write(p))
            assertEquals(p.text, 1, l.size)
            words[p.text]?.let { assertEquals(p.text, it, l[0].words.size) }
            val place = HandwritingLayout.placement(l, paper)!!
            assertEquals(p.left, place.x, 3.0)
            assertEquals(HandwritingLayout.fontSize(p.xHeight), place.size, 0.0)
        }
        // Highlighter ink is not handwriting.
        assertTrue(HandwritingLayout.lines(listOf(element(phrases[0].strokes[0], InkTool.HIGHLIGHTER))).isEmpty())
    }

    @Test
    fun ruledPaperSnapsTheBaselineToARule() {
        val paper = PaperSpec.standard(PaperTemplate.RULED_MEDIUM, PaperColor.WHITE, PaperSize.A4)
        val rules = PaperGeometry.layout(paper).lines.filter { it.role == PaperLineRole.RULE }.map { it.from.y }
        val near = rules[5] + 3
        assertEquals(rules[5], HandwritingLayout.snappedBaseline(near, paper), 1e-9)
        assertEquals("between two rules: the closer", rules[5], HandwritingLayout.snappedBaseline(rules[5] - 9, paper), 1e-9)
        assertEquals("above the ruled area: unchanged", 10.0, HandwritingLayout.snappedBaseline(10.0, paper), 1e-9)
        assertEquals(near, HandwritingLayout.snappedBaseline(near, PaperSpec.standard(PaperTemplate.BLANK, PaperColor.WHITE, PaperSize.A4)), 1e-9)
    }

    @Test
    fun newLineOrRegionStartsRecognition() {
        val p = phrases()[0]
        val l = HandwritingLayout.lines(write(p))[0]
        assertFalse(HandwritingLayout.startsNewRegion(l.bounds, l.baseline, l.xHeight, Point(p.left + 120, p.baseline - 3)))
        assertTrue(HandwritingLayout.startsNewRegion(l.bounds, l.baseline, l.xHeight, Point(p.left, p.baseline + 24)))
        assertTrue("far to the right", HandwritingLayout.startsNewRegion(Rect(0.0, 0.0, 100.0, 20.0), 16.0, 8.0, Point(400.0, 10.0)))
    }

    private fun zigzag(r: Rect): List<StrokePoint> {
        val pts = (0..6).map { k -> StrokePoint(if (k % 2 == 0) r.minX else r.maxX, r.minY + r.h * k / 6, 0.5, 0.0, 0.0, k * 40.0) }
        val dense = ArrayList<StrokePoint>()
        for (i in 1 until pts.size) {
            val a = pts[i - 1]
            val b = pts[i]
            for (s in 0 until 10) {
                val t = s / 10.0
                dense += StrokePoint(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, 0.5, 0.0, 0.0, a.time + (b.time - a.time) * t)
            }
        }
        return dense + pts.last()
    }

    @Test
    fun gestures() {
        for (p in phrases()) for (s in p.strokes) {
            assertFalse("a stroke of «${p.text}» taken for a scratch-out", HandwritingLayout.gesture(s) is HandwritingLayout.Gesture.ScratchOut)
        }
        assertNull("a straight line is not a gesture", HandwritingLayout.gesture((0..20).map { StrokePoint(it * 4.0, 10.0) }))
        assertTrue(HandwritingLayout.gesture(zigzag(Rect(10.0, 10.0, 40.0, 12.0))) is HandwritingLayout.Gesture.ScratchOut)
        val bar = HandwritingLayout.gesture((0..20).map { StrokePoint(50.0, 10.0 + it) })
        assertTrue(bar is HandwritingLayout.Gesture.VerticalBar)

        // «uno dos tres» laid out 6 pt per character on one line.
        val text = "uno dos tres"
        val boxes = text.indices.map { i -> HandwritingLayout.CharBox(i, i + 1, Rect(i * 6.0, 0.0, 6.0, 12.0), text[i] == ' ') }
        assertEquals("uno tres", HandwritingLayout.scratchingOut(Rect(24.0, 2.0, 18.0, 8.0), text, boxes))
        assertNull(HandwritingLayout.scratchingOut(Rect(200.0, 2.0, 18.0, 8.0), text, boxes))
        // A bar between «d» and «o» splits; over the space joins.
        assertEquals("uno d os tres", HandwritingLayout.splittingOrJoining(30.0, 0.0, 12.0, text, boxes))
        assertEquals("unodos tres", HandwritingLayout.splittingOrJoining(21.0, 0.0, 12.0, text, boxes))
    }

    @Test
    fun recognizedMarkdownCharactersAreEscaped() {
        assertEquals("\\# 1. \\*a\\* \\\$x\\\$", HandwritingLayout.escapingMarkdown("# 1. *a* \$x\$"))
        assertEquals("1\\. uno\n\\- dos", HandwritingLayout.escapingMarkdown("1. uno\n- dos"))
    }

    @Test
    fun characterAccuracyIgnoresCaseAccentsAndSpaces() {
        assertEquals(1.0, HandwritingLayout.characterAccuracy("Ecuacion  de", "ecuación de"), 1e-9)
        assertEquals(0.9, HandwritingLayout.characterAccuracy("hola mundx", "hola mundo"), 1e-9)
        assertEquals(0.0, HandwritingLayout.characterAccuracy("", "hola"), 1e-9)
    }

    /** Writing a phrase stroke by stroke never looks like a new line or region (the pending ink stays together). */
    @Test
    fun writingAPhraseStrokeByStrokeStaysOneRegion() {
        for (p in phrases()) {
            val els = write(p)
            val report = ArrayList<String>()
            for (k in 1 until els.size) {
                val pending = els.subList(0, k)
                val last = HandwritingLayout.lines(pending).maxBy { it.baseline }
                val b = pending.map { it.bounds }.reduce { a, x -> a.union(x) }
                val start = p.strokes[k].first()
                if (HandwritingLayout.startsNewRegion(b, last.baseline, last.xHeight, Point(start.x, start.y))) {
                    report += "stroke $k at (${start.x}, ${start.y}): baseline ${last.baseline} xHeight ${last.xHeight} bounds $b"
                }
            }
            assertEquals("«${p.text}»", emptyList<String>(), report)
        }
    }
}
