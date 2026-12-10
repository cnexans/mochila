package dev.libreta.core

import dev.libreta.core.conformance.Conformance
import dev.libreta.core.conformance.HandwritingConformance
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** Mirror of LibretaCore `HandwritingTests`: «Escritura a texto» on the Hershey fixtures (exact outputs: conformance). */
class HandwritingTest {
    private lateinit var home: File
    private lateinit var store: LibretaStore

    @Before
    fun setUp() {
        home = Files.createTempDirectory("libreta-handwriting-test").toFile()
        store = LibretaStore(home)
    }

    @After
    fun tearDown() {
        store.close()
        home.deleteRecursively()
    }

    private val phrases get() = HandwritingConformance.phrases(Conformance.root)

    private var next = 0

    private fun element(pts: List<StrokePoint>): Element {
        val content = ElementContent.stroke(StrokeStyle.of(InkTool.BALLPOINT, "#1C1C1EFF", 1.4), pts)
        return Element("s%03d".format(++next), "p", "a0", content, content.bounds(), 0, 0)
    }

    @Test
    fun inputOrderNeverChangesTheLines() {
        for (p in phrases) {
            val els = p.map(::element)
            val lines = HandwritingLayout.lines(els)
            assertEquals(1, lines.size)
            assertEquals(lines, HandwritingLayout.lines(els.reversed()))
        }
    }

    @Test
    fun metricsStayBoundedOnHugeInk() {
        val pts = (0 until 2000).map { StrokePoint(if (it % 2 == 0) 0.0 else 900_000.0, it * 450.0) }
        val start = System.nanoTime()
        val (baseline, xHeight) = HandwritingLayout.metrics(pts)
        assertTrue(baseline.isFinite() && xHeight >= 1)
        assertTrue((System.nanoTime() - start) / 1e9 < 5)
    }

    @Test
    fun replaceInkIsOneUndoStepAndKeepsTheZOrder() {
        val nb = store.createNotebook("Escritura", paper = PaperSpec.standard(PaperTemplate.RULED_MEDIUM, PaperColor.BLACK, PaperSize.A4))
        val page = store.pages(nb.id).first()
        val log = OperationLog(store, nb.id, "t")
        val below = log.addElements(listOf(ElementContent.Text(TextData.of(Rect(0.0, 0.0, 50.0, 20.0), "abajo"))), page.id)
        val ink = log.addElements(phrases[0].map { ElementContent.stroke(StrokeStyle.of(InkTool.BALLPOINT, "#F5F5F5FF", 1.4), it) }, page.id)
        val above = log.addElements(listOf(ElementContent.Text(TextData.of(Rect(0.0, 30.0, 50.0, 20.0), "arriba"))), page.id)
        val before = store.elements(page.id)

        val inkBounds = ink.drop(1).fold(ink[0].bounds) { acc, e -> acc.union(e.bounds) }
        val place = HandwritingLayout.placement(HandwritingLayout.lines(ink), page.paper, inkBounds)
        var data = HandwritingLayout.convertedText("hola mundo", place, page.paper)
        assertEquals("black paper: white text", "#F5F5F5FF", data.color)
        data = data.copy(frame = HandwritingLayout.textFrame(place, inkBounds, page.paper, 80.0, place.size * 0.9, keepInk = false))
        val text = log.replaceInkWithText(ink.map { it.id }, data, page.id)
        val after = store.elements(page.id)
        assertEquals("the text takes the ink's place", listOf(below[0].id, text.id, above[0].id), after.map { it.id })

        log.undo()
        assertEquals("one undo restores the ink exactly", before, store.elements(page.id))
        log.redo()
        assertEquals(after.map { it.id }, store.elements(page.id).map { it.id })
    }
}
