package dev.libreta.app

import dev.libreta.core.HandwritingLayout
import android.graphics.PointF
import android.net.TrafficStats
import android.os.Process
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.JsonValue
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.TextMode
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * «Escritura a texto» on Android (docs/SPEC.md, CA7): the mode, the consent dialog, the lasso «Convertir a texto»,
 * and ML Kit reading the Hershey fixtures of the shared corpus (conformance/handwriting/files/hershey.json) (the model is downloaded once after «Descargar»: the
 * allowed network exception for tests; skipped when the emulator has no network).
 */
@RunWith(AndroidJUnit4::class)
class HandwritingTest : EditorTestBase() {
    data class Phrase(val text: String, val xHeight: Double, val baseline: Double, val left: Double, val strokes: List<List<StrokePoint>>)

    private fun phrases(): List<Phrase> {
        val bytes = InstrumentationRegistry.getInstrumentation().context.assets.open("handwriting/files/hershey.json").use { it.readBytes() }
        return JsonValue.parse(bytes)["phrases"]!!.arrayValue!!.map { p ->
            Phrase(
                p["text"]!!.stringValue!!, p["xHeight"]!!.doubleValue!!, p["baseline"]!!.doubleValue!!, p["left"]!!.doubleValue!!,
                p["strokes"]!!.arrayValue!!.map { s ->
                    s["points"]!!.arrayValue!!.map { v -> v.arrayValue!!.map { it.doubleValue!! }.let { a -> StrokePoint(a[0], a[1], a[2], a[3], a[4], a[5]) } }
                },
            )
        }
    }

    @After
    fun noFake() {
        HandwritingModel.override = null
        HandwritingModel.pretendOffline = false
        if (HandwritingModel.state.value == HandwritingModel.State.OFFLINE) ui { HandwritingModel.cancel() }
        HandwritingModel.pretendMissing = false
    }

    /** Writes a phrase with the pen (real input), stroke by stroke. */
    private fun writeWithPen(page: String, phrase: Phrase) {
        val v = view()!!
        for (s in phrase.strokes) {
            val samples = ArrayList<Stylus.Sample>()
            ui {
                val loc = IntArray(2)
                v.getLocationOnScreen(loc)
                for (p in s) {
                    val q = v.pageToScreen(page, p.x, p.y)
                    samples += Stylus.Sample(PointF(q.x + loc[0], q.y + loc[1]), (p.pressure ?: 0.5).toFloat())
                }
            }
            Stylus.stroke(samples, stepMs = 2)
        }
    }

    private fun texts(page: String) = elements(page).mapNotNull { (it.content as? ElementContent.Text)?.data }

    @Test
    fun modeReplacesInkWithTextOnItsBaseline() {
        val v = openEditor()
        val page = pageIds[0]
        val phrase = phrases()[0]
        var asked = 0
        HandwritingModel.override = { asked++; "hola mundo" }
        ui { Tools.select(EditorTool.HANDWRITING) }
        compose.waitForIdle()
        assertTrue("no consent dialog with a recognizer", compose.onAllNodes(hasTestTag("handwriting.download")).fetchSemanticsNodes().isEmpty())
        ui { v.handwriting.delayMs = 2500 }
        writeWithPen(page, phrase)
        val data = try {
            eventually(timeoutMs = 20_000, what = "the ink replaced by text") { texts(page).singleOrNull()?.takeIf { elements(page).size == 1 } }
        } catch (e: AssertionError) {
            throw AssertionError("asked=$asked elements=${elements(page).map { it.kind }} texts=${texts(page).map { it.markdown }} pending=${v.handwriting.hasPending}", e)
        }
        assertEquals(1, asked)
        assertEquals("hola mundo", data.markdown)
        assertEquals("shows as written", TextMode.PLAIN, data.mode)
        assertEquals(HandwritingLayout.fontSize(phrase.xHeight), data.size, 0.0)
        assertEquals("starts where the writing starts", phrase.left, data.frame.x, 3.0)
        var baseline = 0.0
        ui { baseline = data.frame.y + TextBoxPainter.firstBaselineOffset(data) }
        assertEquals("on the handwriting's baseline", phrase.baseline, baseline, 2.0)
        // One undo step brings the ink back.
        ui { model.undo() }
        eventually(what = "ink back") { elements(page).takeIf { it.size == phrase.strokes.size && it.all { e -> e.content is ElementContent.Stroke } } }
    }

    /**
     * Review round 4: «Descargar» without internet says so at once (no endless spinner), with «Reintentar» and
     * «Cancelar»; nothing reaches the network; the pen still writes ink; «Cancelar» goes back to «Descargar modelo».
     */
    @Test
    fun offlineDownloadSaysSoAndCanBeCancelled() {
        HandwritingModel.override = null
        ui { HandwritingModel.pretendMissing = true }
        HandwritingModel.pretendOffline = true
        openEditor()
        val uid = Process.myUid()
        val before = TrafficStats.getUidTxBytes(uid) + TrafficStats.getUidRxBytes(uid)
        ui { Tools.select(EditorTool.HANDWRITING) }
        eventually(what = "consent dialog") { compose.onAllNodes(hasTestTag("handwriting.download")).fetchSemanticsNodes().takeIf { it.isNotEmpty() } }
        compose.onNodeWithTag("handwriting.download").performClick()
        eventually(what = "offline message") { compose.onAllNodes(hasText(HandwritingModel.OFFLINE_MESSAGE)).fetchSemanticsNodes().takeIf { it.isNotEmpty() } }
        assertEquals(HandwritingModel.State.OFFLINE, HandwritingModel.state.value)
        assertTrue("no spinner", compose.onAllNodes(hasTestTag("handwriting.downloading")).fetchSemanticsNodes().isEmpty())
        // «Reintentar» while still offline: the same message, still nothing requested.
        compose.onNodeWithTag("handwriting.retry").performClick()
        compose.waitForIdle()
        assertEquals(HandwritingModel.State.OFFLINE, HandwritingModel.state.value)
        // The pen keeps writing ink.
        val page = pageIds[0]
        penLine(page, 100.0, 300.0, 200.0, 300.0)
        waitElements(page, 1)
        Thread.sleep(1200)
        settle()
        assertTrue(elements(page).single().content is ElementContent.Stroke)
        compose.onNodeWithTag("handwriting.cancel").performClick()
        eventually(what = "back to «Descargar modelo»") { compose.onAllNodes(hasTestTag("handwriting.getModel")).fetchSemanticsNodes().takeIf { it.isNotEmpty() } }
        assertEquals(HandwritingModel.State.MISSING, HandwritingModel.state.value)
        val after = TrafficStats.getUidTxBytes(uid) + TrafficStats.getUidRxBytes(uid)
        if (before >= 0 && after >= 0) assertEquals("no network while offline", before, after)
    }

    @Test
    fun withoutTheModelTheToolAsksForConsentOnce() {
        HandwritingModel.override = null
        // Whether or not an earlier run downloaded the model.
        ui { HandwritingModel.pretendMissing = true }
        openEditor()
        assertTrue(!HandwritingModel.ready)
        ui { Tools.select(EditorTool.HANDWRITING) }
        eventually(what = "consent dialog") { compose.onAllNodes(hasText(HandwritingModel.CONSENT)).fetchSemanticsNodes().takeIf { it.isNotEmpty() } }
        compose.onNodeWithTag("handwriting.notNow").performClick()
        compose.waitForIdle()
        assertTrue(compose.onAllNodes(hasTestTag("handwriting.download")).fetchSemanticsNodes().isEmpty())
        // The tool explains how to get the model; writing stays ink.
        assertTrue(compose.onAllNodes(hasTestTag("handwriting.getModel")).fetchSemanticsNodes().isNotEmpty())
        val page = pageIds[0]
        penLine(page, 100.0, 300.0, 200.0, 300.0)
        waitElements(page, 1)
        Thread.sleep(1200)
        settle()
        assertEquals(1, elements(page).size)
        assertTrue(elements(page).single().content is ElementContent.Stroke)
        // Not asked again while the tool stays chosen.
        assertTrue(compose.onAllNodes(hasTestTag("handwriting.download")).fetchSemanticsNodes().isEmpty())
    }

    private fun element(id: String, points: List<StrokePoint>): Element = Element(
        id, "p", "a", ElementContent.Stroke(StrokeStyle.of(InkTool.BALLPOINT, "#1C1C1EFF", 1.4), StrokeBlob.encode(points)),
        HandwritingLayout.pointBounds(points).outsetBy(0.7), 0, 0,
    )

    /** CA7: ML Kit reads every fixture phrase (≥ 90 % characters), offline once the model is here. */
    @Test
    fun mlKitReadsTheFixturePhrasesAndTheLassoConverts() {
        HandwritingModel.override = null
        openEditor()
        eventually(what = "model state") { HandwritingModel.state.value.takeIf { it != HandwritingModel.State.UNKNOWN } }
        if (!HandwritingModel.ready) {
            ui { Tools.select(EditorTool.HANDWRITING) }
            eventually(what = "consent dialog") { compose.onAllNodes(hasTestTag("handwriting.download")).fetchSemanticsNodes().takeIf { it.isNotEmpty() } }
            compose.onNodeWithTag("handwriting.download").performClick()
            runCatching {
                eventually(timeoutMs = 240_000, what = "model downloaded") {
                    HandwritingModel.state.value.takeIf {
                        it == HandwritingModel.State.READY || it == HandwritingModel.State.FAILED || it == HandwritingModel.State.OFFLINE
                    }
                }
            }
            ui { Tools.select(EditorTool.BALLPOINT) }
        }
        assumeTrue("the handwriting model could not be downloaded (no network on the emulator)", HandwritingModel.ready)

        // Recognition is on device: no traffic.
        val uid = Process.myUid()
        val before = TrafficStats.getUidTxBytes(uid) + TrafficStats.getUidRxBytes(uid)
        for ((n, p) in phrases().withIndex()) {
            val els = p.strokes.mapIndexed { i, s -> element("p$n-s$i", s) }
            val r = runBlocking { HandwritingModel.recognize(els) }
            val text = r?.text ?: ""
            val accuracy = HandwritingLayout.characterAccuracy(text, p.text)
            assertTrue("«${p.text}» read as «$text» ($accuracy)", accuracy >= 0.9)
            assertEquals("one handwritten line", 1, r!!.lines.size)
        }
        val after = TrafficStats.getUidTxBytes(uid) + TrafficStats.getUidRxBytes(uid)
        if (before >= 0 && after >= 0) assertEquals("no network while recognizing", before, after)

        // Lasso → «Convertir a texto» on stored ink (written with the ballpoint, the pen's draw-and-hold could snap a
        // stroke that the emulator delivers with a pause; the pen path is covered by the mode test).
        val page = pageIds[0]
        val phrase = phrases()[0]
        for (st in phrase.strokes) {
            ui { model.addStroke(page, ElementContent.stroke(StrokeStyle.of(InkTool.BALLPOINT, "#1C1C1EFF", 1.4), StrokeBlob.quantized(st))) }
        }
        waitElements(page, phrase.strokes.size)
        ui { model.selectAll(page) }
        eventually(what = "convert action") { compose.onAllNodes(hasTestTag("selection.convert")).fetchSemanticsNodes().takeIf { it.isNotEmpty() } }
        compose.onNodeWithTag("selection.convert").performClick()
        eventually(timeoutMs = 20_000, what = "recognized text") {
            compose.onAllNodes(hasTestTag("convert.text")).fetchSemanticsNodes().takeIf { it.isNotEmpty() }
        }
        compose.onNodeWithTag("convert.apply").performClick()
        val data = eventually(what = "converted") { texts(page).singleOrNull()?.takeIf { elements(page).size == 1 } }
        assertTrue("«${data.markdown}»", HandwritingLayout.characterAccuracy(data.markdown, phrase.text) >= 0.9)
        assertEquals(phrase.left, data.frame.x, 3.0)
    }
}
