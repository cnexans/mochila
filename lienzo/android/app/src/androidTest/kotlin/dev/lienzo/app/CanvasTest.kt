package dev.lienzo.app

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performMouseInput
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pinch
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.swipe
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.lifecycle.Lifecycle
import dev.lienzo.core.Board
import dev.lienzo.core.delete
import dev.lienzo.core.addItem
import dev.lienzo.core.NewItem
import dev.lienzo.core.ElementPreset
import dev.lienzo.core.Actor
import dev.lienzo.core.Geometry
import dev.lienzo.core.MoveTarget
import dev.lienzo.core.ItemColor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.Placement
import dev.lienzo.core.addColumn
import dev.lienzo.core.addLink
import dev.lienzo.core.addNote
import dev.lienzo.core.addRef
import dev.lienzo.core.batches
import dev.lienzo.core.changesInBatch
import dev.lienzo.core.connect
import dev.lienzo.core.createBoard
import dev.lienzo.core.moveItems
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * CA15 on the emulator: canvas operations with touch, S Pen (stylus `MotionEvent`s injected through the
 * system, see [Stylus]) and mouse hover on a seeded board, checked against the library through a second
 * connection.
 */
@RunWith(AndroidJUnit4::class)
class CanvasTest {
    private lateinit var board: Board
    private lateinit var roadmap: Board
    private lateinit var a: String
    private lateinit var b: String
    private lateinit var tasks: String
    private lateinit var column: String
    private lateinit var d: String
    private lateinit var milestone: String
    private lateinit var ref: String
    private lateinit var link: String

    @get:Rule(order = 0)
    val lib = TestLibrary { w ->
        board = w.createBoard("Pruebas").board
        a = w.addNote(board.id, "Nota A", placement = Placement.At(0.0, 0.0)).id
        b = w.addNote(board.id, "Nota B", placement = Placement.At(320.0, 0.0)).id
        tasks = w.addNote(board.id, "Tareas\n- [ ] uno\n- [x] dos", placement = Placement.At(0.0, 160.0)).id
        column = w.addColumn(board.id, "Columna", placement = Placement.At(320.0, 200.0)).id
        d = w.addNote(board.id, "Nota D", placement = Placement.At(640.0, 0.0)).id
        roadmap = w.createBoard("Roadmap", board.id, Placement.At(640.0, 200.0)).board
        milestone = w.addNote(roadmap.id, "Hito 1", placement = Placement.At(0.0, 0.0)).id
        ref = w.addRef(board.id, roadmap.id, milestone, placement = Placement.At(0.0, 380.0)).id
        link = w.addLink(board.id, "https://example.com/doc", "Documento", placement = Placement.At(640.0, 420.0)).id
    }

    @get:Rule(order = 1)
    val compose = createAndroidComposeRule<MainActivity>()

    private fun card(id: String) = compose.onNodeWithTag("card.$id")

    private fun waitFor(tag: String, timeout: Long = 10_000) =
        compose.waitUntil(timeout) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isNotEmpty() }

    private fun waitGone(tag: String, timeout: Long = 10_000) =
        compose.waitUntil(timeout) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isEmpty() }

    private fun title(): String = compose.onNodeWithTag("topbar.title").fetchSemanticsNode().config
        .getOrElse(androidx.compose.ui.semantics.SemanticsProperties.Text) { emptyList() }.joinToString { it.text }

    private fun waitForTitle(prefix: String) = compose.waitUntil(10_000) {
        runCatching { compose.onAllNodes(hasTestTag("topbar.title")).fetchSemanticsNodes().isNotEmpty() && title().startsWith(prefix) }.getOrDefault(false)
    }

    private fun item(id: String) = lib.store.item(id)

    /**
     * Waits for the library to reach a state, through compose's clock: gesture timeouts (double-tap
     * detection) and recompositions only advance while the test syncs with compose.
     */
    private fun <T : Any> eventually(timeoutMs: Long = 15_000, what: String, check: (dev.lienzo.core.LienzoStore) -> T?): T {
        var result: T? = null
        try {
            compose.waitUntil(timeoutMs) { result = runCatching { check(lib.store) }.getOrNull(); result != null }
        } catch (e: androidx.compose.ui.test.ComposeTimeoutException) {
            throw AssertionError("timed out waiting for $what", e)
        }
        return result!!
    }

    private fun editorText(): String? = runCatching {
        val config = compose.onNodeWithTag("note.editor").fetchSemanticsNode().config
        val key = androidx.compose.ui.semantics.SemanticsProperties.EditableText
        if (key in config) config[key].text else null
    }.getOrNull()

    /** Types once the editor has focus (input sent before that is lost) and waits until the field shows it. */
    private fun typeInEditor(text: String, expect: String) {
        compose.waitUntil(10_000) {
            runCatching { compose.onNodeWithTag("note.editor").assertIsFocused() }.isSuccess
        }
        compose.onNodeWithTag("note.editor").performTextInput(text)
        compose.waitUntil(10_000) { editorText() == expect }
    }

    private fun longPressMenu(id: String, entry: String) {
        card(id).performTouchInput { longClick() }
        waitFor("cardMenu")
        compose.onNodeWithTag(entry).performClick()
    }

    @Before
    fun waitForBoard() {
        waitFor("card.$a")
    }

    @Test
    fun doubleTapOnEmptySpaceCreatesANoteInEditMode() {
        compose.onNodeWithTag("canvas.background").performTouchInput { doubleClick(Offset(width * 0.5f, height * 0.85f)) }
        waitFor("note.editor")
        compose.onNodeWithTag("note.editor").performTextInput("Idea nueva")
        compose.onNodeWithTag("note.done").performClick()
        val note = eventually(what = "new note") { s -> s.items(board.id).firstOrNull { it.content.text == "Idea nueva" } }
        assertEquals(ItemKind.NOTE, note.kind)
        waitGone("note.editor")
        card(note.id).assertIsDisplayed()
    }

    @Test
    fun emptyNoteIsDiscarded() {
        val before = lib.items(board.id).size
        compose.onNodeWithTag("canvas.background").performTouchInput { doubleClick(Offset(width * 0.3f, height * 0.85f)) }
        waitFor("note.editor")
        eventually(what = "blank note") { s -> s.items(board.id).takeIf { it.size == before + 1 } }
        compose.onNodeWithTag("note.done").performClick()
        eventually(what = "blank note removed") { s -> s.items(board.id).takeIf { it.size == before } }
    }

    @Test
    fun dragMovesACard() {
        val start = item(b)!!
        card(b).performTouchInput { swipe(center, center + Offset(160f, 220f), 600) }
        val moved = eventually(what = "moved card") { s -> s.item(b)?.takeIf { it.version > start.version } }
        assertTrue("x ${start.x} → ${moved.x}", moved.x > start.x + 20)
        assertTrue("y ${start.y} → ${moved.y}", moved.y > start.y + 20)
    }

    @Test
    fun pinchZoomsAndTwoFingersPan() {
        fun viewport() = compose.onNodeWithTag("canvas").fetchSemanticsNode().config[CanvasViewportKey]
        val s0 = viewport().scale
        compose.onNodeWithTag("canvas").performTouchInput {
            pinch(center - Offset(60f, 0f), center - Offset(260f, 0f), center + Offset(60f, 0f), center + Offset(260f, 0f), 500)
        }
        compose.waitForIdle()
        val v1 = viewport()
        assertTrue("pinch out zooms in: $s0 → ${v1.scale}", v1.scale > s0 * 1.5f)
        // Two fingers moving together pan (even when they start on a card); no card moves.
        val versions = lib.items(board.id).associate { it.id to it.version }
        compose.onNodeWithTag("canvas").performTouchInput {
            val p0 = center - Offset(40f, 0f)
            val p1 = center + Offset(40f, 0f)
            down(0, p0); down(1, p1)
            for (i in 1..10) { moveBy(0, Offset(15f, 10f)); moveBy(1, Offset(15f, 10f)) }
            up(0); up(1)
        }
        compose.waitForIdle()
        val v2 = viewport()
        assertTrue("panned: $v1 → $v2", v2.offsetX > v1.offsetX + 50 && v2.offsetY > v1.offsetY + 30)
        assertEquals(v1.scale, v2.scale, v1.scale * 0.05f)
        assertEquals(versions, lib.items(board.id).associate { it.id to it.version })
    }

    @Test
    fun longPressMenuDuplicatesColorsDeletesAndUndoes() {
        longPressMenu(b, "menu.duplicate")
        eventually(what = "duplicate") { s -> s.items(board.id).filter { it.content.text == "Nota B" }.takeIf { it.size == 2 } }

        longPressMenu(b, "menu.color.green")
        eventually(what = "green") { s -> s.item(b)?.takeIf { it.color == ItemColor.GREEN } }

        longPressMenu(b, "menu.delete")
        eventually(what = "deleted") { s -> if (s.item(b) == null) true else null }
        compose.waitUntil(10_000) { compose.onAllNodes(hasText("Deshacer")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Deshacer").performClick()
        eventually(what = "restored") { s -> s.item(b) }
    }

    @Test
    fun connectFromTheMenuThenLabelTheConnection() {
        longPressMenu(a, "menu.connect")
        waitFor("connectBanner")
        card(b).performClick()
        val c = eventually(what = "connection") { s -> s.connections(board.id).firstOrNull { it.fromId == a && it.toId == b } }
        waitGone("connectBanner")
        waitFor("connection.${c.id}")
        compose.onNodeWithTag("connection.${c.id}").performClick()
        compose.onNodeWithTag("connection.label").performTextReplacement("depende de")
        compose.onNodeWithTag("connection.save").performClick()
        eventually(what = "label") { s -> s.connection(c.id)?.takeIf { it.label == "depende de" } }
    }

    @Test
    fun bendsAConnectionWithAFormAndByHand() {
        val c = lib.store.write(dev.lienzo.core.Actor.USER, "flecha") { it.connect(a, d) }.value
        waitFor("connection.${c.id}")
        compose.onNodeWithTag("connection.${c.id}").performClick()
        compose.onNodeWithTag("connection.form.curveC").performClick()
        eventually(what = "curve") { s -> s.connection(c.id)?.takeIf { it.shape == dev.lienzo.core.ConnectionShape.CURVED && it.points == null } }
        waitFor("connection.${c.id}.vertex.0")
        compose.onNodeWithTag("connection.${c.id}.vertex.0").performTouchInput { swipe(center, center + androidx.compose.ui.geometry.Offset(0f, 200f), 400) }
        eventually(what = "dragged bend") { s -> s.connection(c.id)?.takeIf { it.points?.size == 1 } }
    }

    @Test
    fun connectModeFromTheNewCardSheet() {
        compose.onNodeWithTag("fab.newCard").performClick()
        compose.onNodeWithTag("newCard.connect").performClick()
        waitFor("connectBanner")
        card(d).performClick()
        card(a).performClick()
        eventually(what = "connection") { s -> s.connections(board.id).firstOrNull { it.fromId == d && it.toId == a } }
    }

    @Test
    fun copiesTheCardDeepLink() {
        longPressMenu(a, "menu.copyLink")
        var text: String? = null
        compose.waitUntil(5_000) {
            compose.runOnUiThread {
                val cm = compose.activity.getSystemService(ClipboardManager::class.java)
                text = cm.primaryClip?.getItemAt(0)?.text?.toString()
            }
            text != null
        }
        assertEquals("lienzo://b/${board.id}#$a", text)
    }

    private fun setClipboard(clip: ClipData) = compose.runOnUiThread {
        compose.activity.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
    }

    private fun pasteFromTheNewCardSheet() {
        compose.onNodeWithTag("fab.newCard").performClick()
        compose.onNodeWithTag("newCard.paste").performClick()
    }

    /** Text with a URL in it is a note with all of it (the Mac/iPad rule), not a link card that drops the rest. */
    @Test
    fun pastingTextWithAUrlKeepsAllOfItInOneNote() {
        val links = lib.items(board.id).count { it.kind == ItemKind.LINK }
        val text = "Notas de la reunión\n- revisar https://ejemplo.com/doc\n- llamar a Ana"
        setClipboard(ClipData.newPlainText("notas", text))
        pasteFromTheNewCardSheet()
        val note = eventually(what = "pasted note") { s -> s.items(board.id).firstOrNull { it.content.text == text } }
        assertEquals(ItemKind.NOTE, note.kind)
        assertEquals(links, lib.items(board.id).count { it.kind == ItemKind.LINK })
    }

    /** One URL or deep link per line: one card each (link, video, reference), side by side, in one batch. */
    @Test
    fun pastingOneLinkPerLineCreatesACardForEach() {
        val before = lib.items(board.id).map { it.id }.toSet()
        setClipboard(ClipData.newPlainText("enlaces", "https://ejemplo.com/a\r\nhttps://youtu.be/dQw4w9WgXcQ\n\nlienzo://b/${roadmap.id}#$milestone\n"))
        pasteFromTheNewCardSheet()
        val pasted = eventually(what = "three pasted cards") { s -> s.items(board.id).filter { it.id !in before }.takeIf { it.size == 3 } }
        val byKind = pasted.associateBy { it.kind }
        assertEquals("https://ejemplo.com/a", byKind.getValue(ItemKind.LINK).content.url)
        assertEquals("dQw4w9WgXcQ", byKind.getValue(ItemKind.VIDEO).content.videoId)
        assertEquals(roadmap.id, byKind.getValue(ItemKind.REF).content.linkedBoardId)
        assertEquals(milestone, byKind.getValue(ItemKind.REF).content.linkedItemId)
        val batch = lib.store.batches(limit = 1).first()
        assertEquals("pegar 3 tarjetas", batch.intent)
        assertTrue("all three in the paste batch", lib.store.changesInBatch(batch.id).map { it.entityId }.containsAll(pasted.map { it.id }))
        val frames = Geometry.frames(lib.items(board.id))
        for (p in pasted) for ((id, f) in frames) if (id != p.id) assertTrue("${p.id} overlaps $id", !frames.getValue(p.id).intersects(f))
    }

    /** An image copied in another app (a content URI, no text) becomes an image card. */
    @Test
    fun pastingACopiedImageCreatesAnImageCard() {
        val activity = compose.activity
        val file = java.io.File(activity.cacheDir, "exports/copiada.png").apply {
            parentFile!!.mkdirs()
            writeBytes(TestLibrary.png(90, 30))
        }
        val uri = androidx.core.content.FileProvider.getUriForFile(activity, "${activity.packageName}.files", file)
        setClipboard(ClipData.newUri(activity.contentResolver, "imagen", uri))
        pasteFromTheNewCardSheet()
        val image = eventually(what = "pasted image") { s -> s.items(board.id).firstOrNull { it.kind == ItemKind.IMAGE } }
        assertEquals("image/png", lib.store.asset(image.content.assetId!!)?.mime)
        file.delete()
    }

    @Test
    fun tappingAChecklistBoxTogglesIt() {
        compose.onNodeWithTag("card.$tasks.task.1").performClick()
        eventually(what = "toggled") { s -> s.item(tasks)?.takeIf { it.content.text == "Tareas\n- [x] uno\n- [x] dos" } }
    }

    @Test
    fun wikiAutocompleteInsertsABoardLink() {
        card(a).performTouchInput { doubleClick() }
        waitFor("note.editor")
        compose.onNodeWithTag("note.editor").performTextInput(" [[Road")
        waitFor("wikiAutocomplete")
        compose.onNodeWithTag("wiki.option.${roadmap.id}").performClick()
        compose.onNodeWithTag("note.done").performClick()
        eventually(what = "wiki link") { s -> s.item(a)?.takeIf { it.content.text == "Nota A [[Roadmap]]" } }
        // The link index now points at the board.
        eventually(what = "wiki backlink") { s -> s.incomingLinksToBoard(roadmap.id).firstOrNull { it.sourceItemId == a } }
    }

    @Test
    fun boardCardsAndRefsNavigateAndBackReturns() {
        val boardCard = lib.items(board.id).first { it.kind == ItemKind.BOARD }
        card(boardCard.id).performTouchInput { doubleClick() }
        waitForTitle("Roadmap")
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        waitForTitle("Pruebas")
        // A ref to a card opens its board centred on that card (selected + flashed).
        card(ref).performTouchInput { doubleClick() }
        waitForTitle("Roadmap")
        waitFor("card.$milestone")
        card(milestone).assertIsDisplayed()
    }

    @Test
    fun droppingACardOnAColumnPutsItInside() {
        val from = card(d).fetchSemanticsNode().boundsInRoot
        val to = card(column).fetchSemanticsNode().boundsInRoot
        val delta = to.center - from.center
        card(d).performTouchInput { swipe(center, center + delta, 800) }
        eventually(what = "in column") { s -> s.item(d)?.takeIf { it.parentItemId == column } }
        // Out again from the menu.
        waitFor("card.$d")
        longPressMenu(d, "menu.outOfColumn")
        eventually(what = "out of column") { s -> s.item(d)?.takeIf { it.parentItemId == null } }
    }

    @Test
    fun resizeHandleChangesTheWidth() {
        card(b).performClick()
        waitFor("card.$b.resizeHandle")
        val w0 = item(b)!!.w
        compose.onNodeWithTag("card.$b.resizeHandle").performTouchInput { swipe(center, center + Offset(200f, 0f), 500) }
        eventually(what = "wider") { s -> s.item(b)?.takeIf { it.w > w0 + 20 } }
    }

    /** Free text: its corner scales the letters with the width; its left-edge bar changes only the wrap width. */
    @Test
    fun freeTextScalesFromItsCornerAndRewrapsFromItsLeftEdge() {
        val text = lib.store.write(Actor.USER, "texto") { w ->
            w.addItem(board.id, NewItem.element(ElementPreset.required("text"), "Título", null, Placement.At(0.0, 160.0))).also { w.delete(listOf(tasks, ref)) }
        }.value
        waitFor("card.${text.id}")
        card(text.id).performClick()
        waitFor("card.${text.id}.resizeHandle")
        compose.onNodeWithTag("card.${text.id}.resizeHandle").performTouchInput { swipe(center, center + Offset(300f, 0f), 500) }
        val scaled = eventually(what = "scaled") { s -> s.item(text.id)?.takeIf { it.content.fontSize != null } }
        assertTrue("w ${text.w} → ${scaled.w}", scaled.w > text.w + 20)
        assertEquals(18.0 * scaled.w / text.w, scaled.content.fontSize!!, 0.6)
        waitFor("card.${text.id}.wrapHandle")
        compose.onNodeWithTag("card.${text.id}.wrapHandle").performTouchInput { swipe(center, center - Offset(200f, 0f), 500) }
        val wrapped = eventually(what = "rewrapped") { s -> s.item(text.id)?.takeIf { it.version > scaled.version } }
        assertTrue("w ${scaled.w} → ${wrapped.w}", wrapped.w > scaled.w + 20)
        assertEquals(scaled.x + scaled.w, wrapped.x + wrapped.w, 1.0)
        assertEquals(scaled.content.fontSize, wrapped.content.fontSize)
    }

    @Test
    fun thePlusOfAStickyAddsAnotherBelow() {
        val sticky = lib.store.write(Actor.USER, "sticky") { w ->
            w.addItem(board.id, NewItem.element(ElementPreset.required("sticky"), "Uno", ItemColor.BLUE, Placement.At(0.0, 160.0)).copy(w = 200.0, h = 150.0)).also { w.delete(listOf(tasks, ref)) }
        }.value
        waitFor("card.${sticky.id}")
        card(sticky.id).performClick()
        waitFor("card.${sticky.id}.addSticky")
        compose.onNodeWithTag("card.${sticky.id}.addSticky").performClick()
        typeInEditor("Dos", "Dos")
        compose.onNodeWithTag("note.done").performClick()
        val new = eventually(what = "second sticky") { s -> s.items(board.id).firstOrNull { it.content.look == "sticky" && it.content.text == "Dos" } }
        assertEquals(listOf(200.0, 150.0, sticky.x), listOf(new.w, new.h, new.x))
        assertEquals(ItemColor.BLUE, new.color)
        assertTrue(new.y > sticky.y)
    }

    @Test
    fun elementsSheetAddsAQueueThatCanBecomeASticky() {
        compose.onNodeWithTag("fab.newCard").performClick()
        compose.onNodeWithTag("newCard.elements").performClick()
        compose.onNodeWithTag("elements.query").performTextInput("cola")
        waitFor("elements.queue")
        compose.onNodeWithTag("elements.queue").performClick()
        val queue = eventually(what = "queue") { s -> s.items(board.id).firstOrNull { it.content.look == "queue" } }
        assertEquals(ItemKind.NOTE, queue.kind)
        assertEquals("Cola", queue.content.text)
        waitFor("note.done")
        compose.onNodeWithTag("note.done").performClick()
        longPressMenu(queue.id, "menu.convert")
        waitFor("elements.sticky")
        compose.onNodeWithTag("elements.sticky").performClick()
        val sticky = eventually(what = "sticky") { s -> s.item(queue.id)?.takeIf { it.content.look == "sticky" } }
        assertEquals("Cola", sticky.content.text)
    }

    @Test
    fun templatesSheetPutsATemplateBelowTheCardsOfTheBoard() {
        val before = lib.store.items(board.id)
        compose.onNodeWithTag("fab.newCard").performClick()
        compose.onNodeWithTag("newCard.templates").performClick()
        waitFor("templates")
        compose.onNodeWithTag("templates.language.en").performClick()
        compose.onNodeWithTag("templates.query").performTextInput("mapa mental")
        waitFor("template.mind-map")
        compose.onNodeWithTag("template.mind-map").performClick()
        compose.onNodeWithTag("templates.useHere").performClick()
        val idea = eventually(what = "mind map") { s -> s.items(board.id).firstOrNull { it.content.text == "Main idea" } }
        val after = lib.store.items(board.id)
        assertEquals(before.size + 13, after.size)
        assertEquals(before.map { listOf(it.id, it.x, it.y) }, after.filter { c -> before.any { it.id == c.id } }.map { listOf(it.id, it.x, it.y) })
        val bottom = Geometry.frames(before).values.maxOf { it.maxY }
        assertTrue(idea.y > bottom)
    }

    @Test
    fun newCardSheetAddsAVideoFromAYouTubeUrl() {
        compose.onNodeWithTag("fab.newCard").performClick()
        compose.onNodeWithTag("newCard.link").performClick()
        compose.onNodeWithTag("prompt.field").performTextInput("https://youtu.be/dQw4w9WgXcQ")
        compose.onNodeWithTag("prompt.confirm").performClick()
        val video = eventually(what = "video card") { s -> s.items(board.id).firstOrNull { it.kind == ItemKind.VIDEO } }
        assertEquals("dQw4w9WgXcQ", video.content.videoId)
        waitFor("card.${video.id}.play")
        compose.onNodeWithTag("card.${video.id}.play").performClick()
        waitFor("video.player")
        compose.onNodeWithTag("video.close").performClick()
        waitGone("video.player")
    }

    @Test
    fun activityUndoesABatch() {
        longPressMenu(b, "menu.duplicate")
        eventually(what = "duplicate") { s -> s.items(board.id).filter { it.content.text == "Nota B" }.takeIf { it.size == 2 } }
        val batch = lib.store.batches(limit = 1).first()
        assertEquals("duplicar", batch.intent)
        compose.onNodeWithTag("nav.activity").performClick()
        waitFor("activity.undoBatch.${batch.id}")
        compose.onNodeWithTag("activity.undoBatch.${batch.id}").performClick()
        eventually(what = "undone") { s -> s.items(board.id).filter { it.content.text == "Nota B" }.takeIf { it.size == 1 } }
    }

    @Test
    fun searchOpensTheMatchingCard() {
        compose.onNodeWithTag("topbar.search").performClick()
        compose.onNodeWithTag("search.field").performTextInput("Hito")
        waitFor("search.result.$milestone")
        compose.onNodeWithTag("search.result.$milestone").performClick()
        waitForTitle("Roadmap")
        waitFor("card.$milestone")
    }

    @Test
    fun boardInfoShowsBacklinks() {
        val boardCard = lib.items(board.id).first { it.kind == ItemKind.BOARD }
        card(boardCard.id).performTouchInput { doubleClick() }
        waitForTitle("Roadmap")
        compose.onNodeWithTag("topbar.more").performClick()
        compose.onNodeWithTag("more.info").performClick()
        waitFor("boardInfo.path")
        // The ref card on "Pruebas" points here.
        waitFor("boardInfo.backlink.$ref")
        compose.onNodeWithTag("boardInfo.backlink.$ref").performClick()
        waitForTitle("Pruebas")
    }

    @OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
    @Test
    fun hoverWithAPointerPreviewsTheLink() {
        card(link).performMouseInput { moveTo(center) }
        waitFor("card.$link.hover")
        assertNotNull(compose.onNodeWithTag("card.$link.hover").fetchSemanticsNode())
        card(link).performMouseInput { exit(Offset(-200f, -200f)) }
        waitGone("card.$link.hover")
    }

    // MARK: - S Pen (stylus pointer): the same operations as with a finger

    private val stylus by lazy { Stylus(compose) }

    @Test
    fun stylusTapSelectsACard() {
        stylus.tap(card(b))
        waitFor("card.$b.resizeHandle")
    }

    @Test
    fun stylusDragMovesACard() {
        val start = item(b)!!
        stylus.drag(card(b), Offset(160f, 220f))
        val moved = eventually(what = "moved by the pen") { s -> s.item(b)?.takeIf { it.version > start.version } }
        assertTrue("x ${start.x} → ${moved.x}", moved.x > start.x + 20)
        assertTrue("y ${start.y} → ${moved.y}", moved.y > start.y + 20)
    }

    @Test
    fun stylusDoubleTapOnEmptySpaceCreatesANote() {
        val before = lib.items(board.id).size
        stylus.doubleTap(compose.onNodeWithTag("canvas.background"), fraction = Offset(0.5f, 0.85f))
        waitFor("note.editor")
        compose.onNodeWithTag("note.editor").performTextInput("Con el lápiz")
        compose.onNodeWithTag("note.done").performClick()
        val note = eventually(what = "pen note") { s -> s.items(board.id).firstOrNull { it.content.text == "Con el lápiz" } }
        assertEquals(before + 1, lib.items(board.id).size)
        assertEquals(ItemKind.NOTE, note.kind)
    }

    @Test
    fun stylusDoubleTapOpensANoteForEditing() {
        stylus.doubleTap(card(a))
        waitFor("note.editor")
        compose.onNodeWithTag("note.editor").performTextInput(" (lápiz)")
        compose.onNodeWithTag("note.done").performClick()
        eventually(what = "edited with the pen") { s -> s.item(a)?.takeIf { it.content.text == "Nota A (lápiz)" } }
    }

    @Test
    fun stylusLongPressOpensTheCardMenu() {
        stylus.longPress(card(a))
        waitFor("cardMenu")
        compose.onNodeWithTag("menu.duplicate").performClick()
        eventually(what = "duplicate") { s -> s.items(board.id).filter { it.content.text == "Nota A" }.takeIf { it.size == 2 } }
    }

    @Test
    fun stylusHoverPreviewsTheLink() {
        stylus.hover(card(link))
        waitFor("card.$link.hover")
        stylus.hoverExit(card(link))
        waitGone("card.$link.hover")
    }

    // MARK: - Review regressions

    @Test
    fun noteBeingEditedIsSavedWhenTheAppGoesToTheBackground() {
        card(a).performTouchInput { doubleClick() }
        waitFor("note.editor")
        typeInEditor(" en segundo plano", expect = "Nota A en segundo plano")
        compose.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
        lib.eventually(what = "draft saved on stop") { s -> s.item(a)?.takeIf { it.content.text == "Nota A en segundo plano" } }
        // Back in front, the editor is still open with the text; finishing saves the rest.
        compose.activityRule.scenario.moveToState(Lifecycle.State.RESUMED)
        waitFor("note.editor")
        typeInEditor(" y de vuelta", expect = "Nota A en segundo plano y de vuelta")
        compose.onNodeWithTag("note.done").performClick()
        eventually(what = "final text") { s -> s.item(a)?.takeIf { it.content.text == "Nota A en segundo plano y de vuelta" } }
    }

    @Test
    fun changesMadeWhileInTheBackgroundShowOnReturn() {
        compose.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
        val added = lib.store.write(dev.lienzo.core.Actor.USER, "fuera") { it.addNote(board.id, "Escrita en segundo plano", placement = Placement.At(0.0, 700.0)) }.value
        // Not observing while stopped: the state is not rebuilt for it…
        Thread.sleep(1_500)
        assertTrue(compose.activity.library.state.value.board!!.items.none { it.id == added.id })
        // …but it is as soon as the app is visible again.
        compose.activityRule.scenario.moveToState(Lifecycle.State.RESUMED)
        compose.waitUntil(10_000) { compose.activity.library.state.value.board?.items?.any { it.id == added.id } == true }
    }

    @Test
    fun aCardDraggedOutOfAColumnIsDrawnAboveEverythingWhileDragging() {
        lib.store.write(dev.lienzo.core.Actor.USER, "a la columna") { it.moveItems(listOf(d), MoveTarget.IntoColumn(column, null)) }
        compose.waitUntil(10_000) { compose.activity.library.state.value.board?.itemsById?.get(d)?.parentItemId == column }
        waitFor("card.$d")
        val col = card(column).fetchSemanticsNode().boundsInRoot
        val start = card(d).fetchSemanticsNode().boundsInRoot
        // Halfway out of the column, past its right edge (where the board card "Roadmap" lies).
        val delta = Offset(col.right - start.center.x + start.width * 0.6f, 40f)
        card(d).performTouchInput {
            down(center)
            for (k in 1..10) moveBy(delta / 10f)
        }
        waitFor("card.$d.ghost")
        val ghost = compose.onNodeWithTag("card.$d.ghost").fetchSemanticsNode()
        // Not clipped by the column: the card is drawn at the pen/finger, beyond the column's edge.
        assertTrue("ghost ${ghost.boundsInRoot} right of column $col", ghost.boundsInRoot.center.x > col.right)
        assertTrue(ghost.boundsInRoot.width > start.width * 0.9f)
        compose.onNodeWithTag("card.$d.ghost").assertIsDisplayed()
        card(d).performTouchInput { up() }
        eventually(what = "out of the column") { s -> s.item(d)?.takeIf { it.parentItemId == null } }
        waitGone("card.$d.ghost")
    }

    @Test
    fun takingACardOutOfAColumnFromTheMenuPlacesItOnFreeSpace() {
        lib.store.write(dev.lienzo.core.Actor.USER, "a la columna") { it.moveItems(listOf(d), MoveTarget.IntoColumn(column, null)) }
        compose.waitUntil(10_000) { compose.activity.library.state.value.board?.itemsById?.get(d)?.parentItemId == column }
        waitFor("card.$d")
        longPressMenu(d, "menu.outOfColumn")
        val out = eventually(what = "out of column") { s -> s.item(d)?.takeIf { it.parentItemId == null } }
        val items = lib.items(board.id)
        val frames = Geometry.frames(items)
        val mine = frames.getValue(d)
        val col = frames.getValue(column)
        assertTrue("right of the column: $mine vs $col", mine.x >= col.maxX)
        for ((id, r) in frames) {
            if (id == d || items.first { it.id == id }.parentItemId != null) continue
            assertTrue("${out.id} $mine overlaps $id $r", !mine.intersects(r))
        }
    }
}
