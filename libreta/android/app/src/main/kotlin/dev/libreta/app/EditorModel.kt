package dev.libreta.app

import android.content.Context
import android.graphics.Bitmap
import dev.libreta.core.renameNotebook
import dev.libreta.core.AffineTransform
import dev.libreta.core.EraseResult
import dev.libreta.core.Eraser
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.HandwritingLayout
import dev.libreta.core.ImageData
import dev.libreta.core.Lasso
import dev.libreta.core.LassoFilter
import dev.libreta.core.LibretaStore
import dev.libreta.core.MathTypesetter
import dev.libreta.core.Notebook
import dev.libreta.core.OperationKind
import dev.libreta.core.OperationLog
import dev.libreta.core.Page
import dev.libreta.core.PagePosition
import dev.libreta.core.PaperChange
import dev.libreta.core.PaperSpec
import dev.libreta.core.Point
import dev.libreta.core.Rect
import dev.libreta.core.SearchHit
import dev.libreta.core.SortKey
import dev.libreta.core.TextData
import dev.libreta.core.elements
import dev.libreta.core.removeElements
import dev.libreta.core.addElements
import dev.libreta.core.importImage
import dev.libreta.core.insertHandwriting
import dev.libreta.core.replaceInkWithText
import dev.libreta.core.insertPdfPages
import dev.libreta.core.markOpened
import dev.libreta.core.pages
import dev.libreta.core.rawEnum
import dev.libreta.core.requireNotebook
import dev.libreta.core.search
import dev.libreta.core.updateElements
import dev.libreta.core.utf8Compare
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.max
import kotlin.math.min

/** The lasso selection: ids on one page (z order) and their bounds. */
data class Selection(val pageId: String, val ids: List<String>, val bounds: Rect)

/** A text box being typed (a new one has no element yet). */
data class TextSession(val elementId: String?, val pageId: String, val data: TextData, val caret: Int? = null)

/** «Cambiar papel» scope. */
enum class PaperScope(val displayName: String) { PAGE("Esta página"), SELECTED("Páginas seleccionadas"), ALL("Toda la libreta") }

/** In-app pasteboard with full fidelity (docs/SPEC.md "Lasso": copy/paste across pages and notebooks). */
object ElementClipboard {
    @Volatile
    var data: ByteArray? = null
}

/**
 * One open notebook: pages, element cache, undo log, selection and every editing action. Each user gesture is one
 * operation of the core's [OperationLog] (one undo step, persisted immediately). Store work runs in order on
 * [Libraries.dispatcher]; state is published on the main thread.
 */
class EditorModel(
    private val context: Context,
    val store: LibretaStore,
    val render: RenderService,
    notebookId: String,
    sessionId: String,
    private val scope: CoroutineScope,
    initialPageId: String? = null,
) {
    data class State(
        val notebook: Notebook,
        val pages: List<Page> = emptyList(),
        val currentIndex: Int = 0,
        val canUndo: Boolean = false,
        val canRedo: Boolean = false,
        val undoLabel: String = "Deshacer",
        val redoLabel: String = "Rehacer",
        val selection: Selection? = null,
        val text: TextSession? = null,
        /**
         * Bumped whenever a page's drawing changes (content or what is hidden while editing), with a version unique in
         * the process ([RenderService.nextVersion]): the render caches are shared by every editor of the app.
         */
        val versions: Map<String, Int> = emptyMap(),
        /** Pages picked in the thumbnails (multi-select for move / delete / paper). */
        val selectedPages: Set<String> = emptySet(),
    ) {
        val currentPage: Page? get() = pages.getOrNull(currentIndex) ?: pages.firstOrNull()
        val pageLabel: String get() = "Página ${min(currentIndex + 1, max(pages.count(), 1))} de ${pages.size}"
    }

    val log = OperationLog(store, notebookId, sessionId)
    private val _state = MutableStateFlow(State(store.requireNotebook(notebookId)))
    val state: StateFlow<State> = _state
    private val _messages = MutableSharedFlow<String>(extraBufferCapacity = 8)
    val messages: SharedFlow<String> = _messages

    /** Requests for the canvas (scroll to a page, text editing focus). */
    private val _scrollRequests = MutableSharedFlow<Int>(extraBufferCapacity = 4)
    val scrollRequests: SharedFlow<Int> = _scrollRequests

    /** Main-thread caches. */
    private val elementCache = HashMap<String, List<Element>>()
    private val loading = HashSet<String>()
    private val scenes = HashMap<String, PageScene>()
    /** The ink of each page with a scene, shared by its successive scenes ([PageInk]). */
    private val inks = HashMap<String, PageInk>()
    /** Strokes hidden while the eraser gesture runs (its preview), per page. */
    private var erasePreview: Pair<String, Set<String>>? = null
    private var openedMark: Job? = null

    /** Called when the canvas must redraw (element caches or scenes changed). */
    var onInvalidate: (() -> Unit)? = null

    init {
        val pages = store.pages(notebookId)
        val notebook = _state.value.notebook
        val start = (initialPageId ?: notebook.lastPageId)?.let { id -> pages.indexOfFirst { it.id == id } }?.takeIf { it >= 0 } ?: 0
        _state.value = _state.value.copy(pages = pages, currentIndex = start)
        refreshUndo()
        runCatching { store.markOpened(notebookId, pages.getOrNull(start)?.id) }
    }

    val notebookId: String get() = _state.value.notebook.id

    // MARK: Running operations

    private fun <T> run(context: String? = null, body: () -> T, done: (T) -> Unit = {}) {
        scope.launch(Dispatchers.Main) {
            val result = withContext(Libraries.dispatcher) { runCatching(body) }
            result.onSuccess { done(it) }.onFailure { _messages.tryEmit(Formatting.error(it, context)) }
            refreshUndo()
        }
    }

    /** Waits for every queued store operation (tests). */
    suspend fun idle() {
        withContext(Libraries.dispatcher) {}
        withContext(Dispatchers.Main) {}
    }

    /** «Renombrar libreta…» (⋯ menu, as on Mac and iPad); not in the undo log (a notebook-level action). */
    fun renameNotebook(title: String, then: () -> Unit = {}) {
        scope.launch(Dispatchers.Main) {
            val result = withContext(Libraries.dispatcher) { runCatching { store.renameNotebook(notebookId, title) } }
            result.onSuccess { _state.value = _state.value.copy(notebook = it) }
                .onFailure { message(Formatting.error(it, "No se pudo renombrar")) }
            then()
        }
    }

    fun message(text: String) {
        _messages.tryEmit(text)
    }

    private fun refreshUndo() {
        scope.launch(Dispatchers.Main) {
            val (u, r) = withContext(Libraries.dispatcher) {
                runCatching { log.undoCandidate() }.getOrNull() to runCatching { log.redoCandidate() }.getOrNull()
            }
            fun label(verb: String, kind: String?) = kind?.let { verb + " " + (rawEnum<OperationKind>(it)?.displayName ?: "cambio") } ?: verb
            _state.value = _state.value.copy(
                canUndo = u != null, canRedo = r != null,
                undoLabel = label("Deshacer", u?.kind), redoLabel = label("Rehacer", r?.kind),
            )
        }
    }

    // MARK: Pages and elements

    fun page(id: String): Page? = _state.value.pages.firstOrNull { it.id == id }
    fun pageIndex(id: String): Int = _state.value.pages.indexOfFirst { it.id == id }

    /** Elements of a page bottom to top (null while loading; the canvas is told when they arrive). */
    fun elements(pageId: String): List<Element>? {
        elementCache[pageId]?.let { return it }
        if (loading.add(pageId)) {
            scope.launch(Dispatchers.Main) {
                val loaded = withContext(Libraries.dispatcher) { runCatching { store.elements(pageId) }.getOrDefault(emptyList()) }
                loading.remove(pageId)
                elementCache[pageId] = loaded
                bump(pageId)
            }
        }
        return null
    }

    fun loadedElements(pageId: String): List<Element> = elementCache[pageId] ?: emptyList()

    /** Elements of a page loaded right away (on the store thread; for actions that need them). */
    private fun elementsNow(pageId: String): List<Element> = elementCache[pageId] ?: store.elements(pageId)

    fun version(pageId: String): Int = _state.value.versions[pageId] ?: 0

    private fun bump(vararg pageIds: String) {
        val v = _state.value.versions.toMutableMap()
        for (p in pageIds) v[p] = RenderService.nextVersion()
        _state.value = _state.value.copy(versions = v)
        onInvalidate?.invoke()
    }

    /** Ids drawn by the canvas itself, not by the page tiles (selection, text being edited, eraser preview). */
    fun excluded(pageId: String): Set<String> {
        val s = _state.value
        val out = HashSet<String>()
        s.selection?.takeIf { it.pageId == pageId }?.let { out += it.ids }
        s.text?.takeIf { it.pageId == pageId }?.elementId?.let { out += it }
        erasePreview?.takeIf { it.first == pageId }?.let { out += it.second }
        return out
    }

    fun scene(pageId: String): PageScene? {
        val page = page(pageId) ?: return null
        val els = elements(pageId) ?: return null
        val v = version(pageId)
        scenes[pageId]?.let { if (it.version == v && it.page == page) return it }
        val s = PageScene(page, els, excluded(pageId), v, ink(pageId)) { render.isSuperseded(pageId, v) }
        scenes[pageId] = s
        return s
    }

    /** The page's shared ink: outlines reused by every scene, thumbnail and overlay of the page. */
    fun ink(pageId: String): PageInk = inks.getOrPut(pageId) { render.pageInk(pageId) }

    /** Lets go of the scenes (and their outlines) of pages other than `pageIds` (far from the visible ones). */
    fun retainScenes(pageIds: Set<String>) {
        if (scenes.keys.all { it in pageIds } && inks.keys.all { it in pageIds }) return
        scenes.keys.retainAll(pageIds)
        inks.keys.retainAll(pageIds)
    }

    private fun reloadElements(vararg pageIds: String, then: () -> Unit = {}) {
        scope.launch(Dispatchers.Main) {
            val loaded = withContext(Libraries.dispatcher) { pageIds.associateWith { runCatching { store.elements(it) }.getOrDefault(emptyList()) } }
            elementCache.putAll(loaded)
            fixSelection()
            bump(*pageIds)
            then()
        }
    }

    private fun reloadPages(then: () -> Unit = {}) {
        scope.launch(Dispatchers.Main) {
            val pages = withContext(Libraries.dispatcher) { runCatching { store.pages(notebookId) }.getOrNull() } ?: return@launch
            val live = pages.map { it.id }.toSet()
            elementCache.keys.retainAll(live)
            scenes.keys.retainAll(live)
            inks.keys.retainAll(live)
            val s = _state.value
            val current = s.currentPage?.id?.let { id -> pages.indexOfFirst { it.id == id } }?.takeIf { it >= 0 }
                ?: s.currentIndex.coerceAtMost(pages.size - 1).coerceAtLeast(0)
            _state.value = s.copy(pages = pages, currentIndex = current, selectedPages = s.selectedPages.intersect(live))
            // Paper changes keep ids: draw again.
            bump(*pages.map { it.id }.toTypedArray())
            then()
        }
    }

    /** Selection ids that no longer exist are dropped. */
    private fun fixSelection() {
        val sel = _state.value.selection ?: return
        val els = elementCache[sel.pageId] ?: return
        val live = els.filter { it.id in sel.ids }
        _state.value = _state.value.copy(
            selection = if (live.isEmpty()) null else Selection(sel.pageId, live.map { it.id }, Lasso.selectionBounds(live) ?: sel.bounds),
        )
    }

    fun setCurrentPage(index: Int) {
        val s = _state.value
        if (index == s.currentIndex || index !in s.pages.indices) return
        _state.value = s.copy(currentIndex = index)
        openedMark?.cancel()
        val pageId = s.pages[index].id
        openedMark = scope.launch(Dispatchers.Main) {
            delay(800)
            withContext(Libraries.dispatcher) { runCatching { store.markOpened(notebookId, pageId) } }
        }
    }

    fun goToPage(index: Int) {
        if (index !in _state.value.pages.indices) return
        setCurrentPage(index)
        _scrollRequests.tryEmit(index)
    }

    // MARK: Undo

    fun undo() = history(redo = false)
    fun redo() = history(redo = true)

    /**
     * Undo / redo one step. When another session (window, device) changed the same rows since, the core refuses
     * (`conflict`, docs/SPEC.md "Undo across sessions"): its message is shown as it is («Otro cambio impide
     * deshacer»), the op has left the stack, and the pages are read again so the canvas shows the other change.
     */
    private fun history(redo: Boolean) {
        scope.launch(Dispatchers.Main) {
            val r = withContext(Libraries.dispatcher) { runCatching { if (redo) log.redo() else log.undo() } }
            r.onSuccess { afterHistory() }.onFailure { e ->
                if (isHistoryConflict(e)) {
                    _messages.tryEmit(e.message ?: OperationLog.UNDO_CONFLICT)
                    afterHistory()
                } else {
                    _messages.tryEmit(Formatting.error(e, if (redo) "Rehacer" else "Deshacer"))
                }
            }
            refreshUndo()
        }
    }

    private fun afterHistory() {
        _state.value = _state.value.copy(selection = null)
        reloadPages {
            val loaded = elementCache.keys.toTypedArray()
            if (loaded.isNotEmpty()) reloadElements(*loaded)
        }
    }

    // MARK: Ink

    /** Adds a finished stroke (one undo step). `committed` gets the new element's id on the main thread. */
    fun addStroke(pageId: String, content: ElementContent, committed: (String?) -> Unit = {}) {
        scope.launch(Dispatchers.Main) {
            val r = withContext(Libraries.dispatcher) { runCatching { log.addElements(listOf(content), pageId) } }
            r.onSuccess { added ->
                elementCache[pageId] = (elementCache[pageId] ?: emptyList()) + added
                bump(pageId)
                committed(added.firstOrNull()?.id)
            }.onFailure {
                _messages.tryEmit(Formatting.error(it, "No se pudo guardar el trazo"))
                committed(null)
            }
            refreshUndo()
        }
    }

    /** The eraser gesture's preview: strokes it would remove or cut are hidden (null = none). */
    fun setErasePreview(pageId: String?, ids: Set<String>) {
        val old = erasePreview
        erasePreview = if (pageId == null || ids.isEmpty()) null else pageId to ids
        if (old != erasePreview) {
            old?.first?.let { bump(it) }
            if (pageId != null && pageId != old?.first) bump(pageId)
        }
    }

    fun erase(pageId: String, path: List<Point>, radius: Double, mode: dev.libreta.core.EraserMode, done: () -> Unit = {}) {
        val els = loadedElements(pageId)
        run("Goma", {
            val result = Eraser.erase(path, radius, mode, els)
            if (result.removedIds.isEmpty() && result.splits.isEmpty()) null else Eraser.apply(result, log, pageId)
        }) {
            erasePreview = null
            reloadElements(pageId) { done() }
        }
    }

    fun eraseResult(pageId: String, path: List<Point>, radius: Double, mode: dev.libreta.core.EraserMode): EraseResult =
        Eraser.erase(path, radius, mode, loadedElements(pageId))

    // MARK: Selection

    fun select(pageId: String, ids: List<String>) {
        val els = loadedElements(pageId).filter { it.id in ids }
        val old = _state.value.selection
        _state.value = _state.value.copy(
            selection = if (els.isEmpty()) null else Selection(pageId, els.map { it.id }, Lasso.selectionBounds(els)!!),
        )
        old?.pageId?.let { bump(it) }
        if (old?.pageId != pageId) bump(pageId)
    }

    fun selectLasso(pageId: String, polygon: List<Point>, filter: LassoFilter) =
        select(pageId, Lasso.select(polygon, loadedElements(pageId), filter))

    fun selectAll(pageId: String? = _state.value.currentPage?.id, filter: LassoFilter = LassoFilter.ALL) {
        val id = pageId ?: return
        val els = elements(id) ?: return
        select(id, Lasso.selectAll(els, filter))
    }

    /** Topmost text box / image under a page point (or any element when `strokes`). */
    fun tapTarget(pageId: String, point: Point, tolerance: Double, strokes: Boolean): Element? {
        val els = elementCache[pageId] ?: return null
        val id = Lasso.tapTarget(point, els, tolerance, strokes, LassoFilter.ALL) ?: return null
        return els.firstOrNull { it.id == id }
    }

    fun clearSelection() {
        val old = _state.value.selection ?: return
        _state.value = _state.value.copy(selection = null)
        bump(old.pageId)
    }

    fun selectedElements(): List<Element> {
        val s = _state.value.selection ?: return emptyList()
        val ids = s.ids.toSet()
        return loadedElements(s.pageId).filter { it.id in ids }
    }

    /**
     * Commits a move / scale / rotate of the selection (one undo step). When `targetPageId` differs, the elements
     * move to that page (`offset` = target page origin − source page origin, in points) and go on top of it.
     */
    fun transformSelection(transform: AffineTransform, targetPageId: String? = null, offset: Point = Point(0.0, 0.0)) {
        val s = _state.value.selection ?: return
        val els = selectedElements()
        if (els.isEmpty()) return
        val toPage = targetPageId ?: s.pageId
        run("Transformar", {
            var moved = Lasso.transform(els, transform)
            if (toPage != s.pageId) {
                moved = Lasso.transform(moved, AffineTransform.translation(-offset.x, -offset.y), scaleWidths = false)
                val top = store.elements(toPage).map { it.zKey }.maxWithOrNull { a, b -> utf8Compare(a, b) }
                val keys = SortKey.between(top, null, moved.size)
                moved = moved.mapIndexed { i, e -> e.copy(pageId = toPage, zKey = keys[i]) }
            }
            log.updateElements(moved, OperationKind.TRANSFORM)
        }) { updated ->
            val ids = updated.map { it.id }
            reloadElements(*setOf(s.pageId, toPage).toTypedArray()) {
                val els2 = loadedElements(toPage).filter { it.id in ids }
                _state.value = _state.value.copy(selection = if (els2.isEmpty()) null else Selection(toPage, ids, Lasso.selectionBounds(els2)!!))
                bump(toPage)
            }
        }
    }

    fun recolorSelection(hex: String) {
        val els = selectedElements()
        val c = InkPalette.normalized(hex) ?: return
        if (els.isEmpty()) return
        val page = _state.value.selection!!.pageId
        run("Color", { log.updateElements(Lasso.recolor(els, c + "FF"), OperationKind.RECOLOR) }) { reloadElements(page) }
    }

    fun rewidthSelection(width: Double) {
        val els = selectedElements()
        if (els.isEmpty()) return
        val page = _state.value.selection!!.pageId
        run("Grosor", { log.updateElements(Lasso.rewidth(els, width), OperationKind.RESTYLE) }) { reloadElements(page) }
    }

    fun deleteSelection() {
        val s = _state.value.selection ?: return
        run("Eliminar", { log.removeElements(s.ids) }) {
            _state.value = _state.value.copy(selection = null)
            reloadElements(s.pageId)
        }
    }

    fun copySelection(): Boolean {
        val els = selectedElements()
        if (els.isEmpty()) return false
        ElementClipboard.data = Lasso.pasteboardData(els)
        return true
    }

    fun cutSelection() {
        if (copySelection()) deleteSelection()
    }

    fun duplicateSelection() {
        val s = _state.value.selection ?: return
        val els = selectedElements()
        run("Duplicar", { log.addElements(Lasso.duplicate(els, 12.0, 12.0), s.pageId) }) { added ->
            reloadElements(s.pageId) { select(s.pageId, added.map { it.id }) }
        }
    }

    /** Pastes the in-app pasteboard on a page; `at` = where the pasted group's center goes (default: as copied). */
    fun paste(pageId: String? = _state.value.currentPage?.id, at: Point? = null) {
        val data = ElementClipboard.data ?: run { message("No hay nada para pegar"); return }
        val id = pageId ?: return
        run("Pegar", {
            var contents = Lasso.contentsFromPasteboard(data)
            if (at != null) {
                val bounds = Rect.bounding(contents.flatMap { listOf(Point(it.bounds().minX, it.bounds().minY), Point(it.bounds().maxX, it.bounds().maxY)) })
                if (bounds != null) {
                    val c = bounds.center
                    val tmp = contents.mapIndexed { i, ct -> Element("tmp$i", id, "a$i", ct, ct.bounds(), 0, 0) }
                    contents = Lasso.transform(tmp, AffineTransform.translation(at.x - c.x, at.y - c.y), scaleWidths = false).map { it.content }
                }
            }
            log.addElements(contents, id)
        }) { added -> reloadElements(id) { select(id, added.map { it.id }) } }
    }

    // MARK: Text

    fun beginText(session: TextSession) {
        val old = _state.value.text
        _state.value = _state.value.copy(text = session, selection = null)
        old?.pageId?.let { bump(it) }
        bump(session.pageId)
    }

    /** Ends editing: saves the text (typesetting its formulas) as one undo step; empty new boxes are dropped. */
    fun endText(markdown: String) {
        val session = _state.value.text ?: return
        _state.value = _state.value.copy(text = null)
        val existing = session.elementId?.let { id -> loadedElements(session.pageId).firstOrNull { it.id == id } }
        val unchanged = existing != null && (existing.content as? ElementContent.Text)?.data?.markdown == markdown
        if (unchanged) {
            bump(session.pageId)
            return
        }
        if (markdown.isBlank()) {
            if (existing != null) run("Texto", { log.removeElements(listOf(existing.id)) }) { reloadElements(session.pageId) }
            else bump(session.pageId)
            return
        }
        scope.launch(Dispatchers.Main) {
            if (MathTypesetter.spans(markdown).isNotEmpty()) MathSupport.awaitReady(10_000)
            run("Texto", {
                var data = MathTypesetter.refreshIfNeeded(session.data.copy(markdown = markdown))
                data = data.copy(frame = data.frame.copy(h = TextBoxPainter.contentHeight(data)))
                if (existing != null) log.updateElements(listOf(existing.copy(content = ElementContent.Text(data))), OperationKind.EDIT_TEXT)
                else log.addElements(listOf(ElementContent.Text(data)), session.pageId)
            }) { reloadElements(session.pageId) }
        }
    }

    fun cancelText() {
        val s = _state.value.text ?: return
        _state.value = _state.value.copy(text = null)
        bump(s.pageId)
    }

    /** Text style change of a selected text box (font, size, color, align, mode) — one undo step. */
    fun restyleText(id: String, pageId: String, change: (TextData) -> TextData) {
        val e = loadedElements(pageId).firstOrNull { it.id == id } ?: return
        val t = (e.content as? ElementContent.Text)?.data ?: return
        val paper = page(pageId)?.paper
        run("Texto", {
            var d = MathTypesetter.refreshIfNeeded(change(t))
            // A first baseline on a ruled line stays on it (review round 6, `RuledText`).
            if (paper != null) {
                val top = RuledText.restyledTop(paper, t.frame.y, TextBoxPainter.firstBaselineOffset(t), TextBoxPainter.firstBaselineOffset(d))
                d = d.copy(frame = d.frame.copy(y = top))
            }
            d = d.copy(frame = d.frame.copy(h = TextBoxPainter.contentHeight(d)))
            log.updateElements(listOf(e.copy(content = ElementContent.Text(d))), OperationKind.RESTYLE)
        }) { reloadElements(pageId) }
    }

    // MARK: Escritura a texto (each edit one undo step that restores the ink or the words exactly)

    /**
     * Replaces handwriting by a text box placed where it was written (the Apple apps' `replaceInkWithText`): left edge
     * of the ink, first baseline on the ink's baseline (snapped on ruled paper), size from the x-height. The text goes
     * in as «Texto simple» so `*`, `#`, `1.` or `$` show as written. `keepInk` («Mantener la tinta y añadir el texto
     * debajo»): the ink stays and the box goes under it, selected. `done` gets the new box's id.
     */
    fun replaceInkWithText(
        pageId: String, strokeIds: List<String>, text: String, keepInk: Boolean,
        knownLines: List<HandwritingLayout.Line>? = null, done: (String?) -> Unit = {},
    ) {
        val strokes = loadedElements(pageId).filter { it.id in strokeIds }
        val page = page(pageId)
        val bounds = strokes.map { it.bounds }.reduceOrNull { a, b -> a.union(b) }
        if (page == null || bounds == null || text.isEmpty()) { done(null); return }
        // The geometry is the core's (LibretaCore `HandwritingLayout`, pinned by conformance/handwriting/); only the
        // text measurements are the platform's.
        val lines = knownLines ?: HandwritingLayout.lines(strokes)
        val place = HandwritingLayout.placement(lines, page.paper, bounds)
        var data = HandwritingLayout.convertedText(text, place, page.paper)
        val frame = HandwritingLayout.textFrame(
            place, bounds, page.paper, TextBoxPainter.naturalWidth(data), TextBoxPainter.firstBaselineOffset(data), keepInk,
        )
        data = data.copy(frame = frame)
        data = data.copy(frame = frame.copy(h = TextBoxPainter.contentHeight(data)))
        val ids = strokes.map { it.id }
        run("No se pudo convertir la escritura", {
            log.replaceInkWithText(ids, data, pageId, keepInk)
        }) { added ->
            reloadElements(pageId) {
                if (keepInk) select(pageId, listOf(added.id))
                done(added.id)
            }
        }
    }

    /**
     * Writing into an existing text box: the recognized text goes in at `index` (UTF-16 offset; null = the end) with a
     * space between it and the neighbouring text; the ink is removed. Escaped in a Markdown box. One undo step.
     */
    fun insertHandwriting(pageId: String, strokeIds: List<String>, text: String, into: String, index: Int?) {
        val e = loadedElements(pageId).firstOrNull { it.id == into } ?: return
        val data = (e.content as? ElementContent.Text)?.data ?: return
        if (text.isEmpty()) return
        run("No se pudo añadir el texto", {
            var d = MathTypesetter.refreshIfNeeded(data.copy(markdown = HandwritingLayout.inserting(text, data.markdown, data.mode, index)))
            d = d.copy(frame = d.frame.copy(h = TextBoxPainter.contentHeight(d)))
            log.insertHandwriting(strokeIds, e.copy(content = ElementContent.Text(d)))
        }) { reloadElements(pageId) }
    }

    /** A text box's text after a handwriting gesture (scratch-out, split / join); a box left empty is removed. */
    fun applyTextGesture(pageId: String, textId: String, newText: String): Boolean {
        val e = loadedElements(pageId).firstOrNull { it.id == textId } ?: return false
        val data = (e.content as? ElementContent.Text)?.data ?: return false
        if (data.markdown == newText) return false
        run("No se pudo cambiar el texto", {
            if (newText.isBlank()) log.removeElements(listOf(textId))
            else {
                var d = MathTypesetter.refreshIfNeeded(data.copy(markdown = newText))
                d = d.copy(frame = d.frame.copy(h = TextBoxPainter.contentHeight(d)))
                log.updateElements(listOf(e.copy(content = ElementContent.Text(d))), OperationKind.EDIT_TEXT)
            }
        }) {
            if (_state.value.selection?.ids?.contains(textId) == true) clearSelection()
            reloadElements(pageId)
        }
        return true
    }

    /**
     * The text box (and caret position) a handwriting stroke starting at `point` writes into: the topmost box whose
     * frame (grown by 4 pt) contains the point; the position is the character boundary closest to the point.
     */
    fun handwritingTarget(pageId: String, point: Point): Pair<String, Int?>? {
        for (e in loadedElements(pageId).reversed()) {
            val data = (e.content as? ElementContent.Text)?.data ?: continue
            if (!data.frame.outsetBy(4.0).contains(point)) continue
            return e.id to TextBoxPainter.characterBoxes(data)?.let { HandwritingLayout.insertionIndex(point, it) }
        }
        return null
    }

    /** Runs a handwriting gesture over typed text. True when typed text changed (the stroke is then not kept). */
    fun applyHandwritingGesture(g: HandwritingLayout.Gesture, pageId: String): Boolean {
        for (e in loadedElements(pageId).reversed()) {
            val data = (e.content as? ElementContent.Text)?.data ?: continue
            val boxes = TextBoxPainter.characterBoxes(data) ?: continue
            val newText = when (g) {
                is HandwritingLayout.Gesture.ScratchOut -> {
                    if (!g.rect.intersects(data.frame)) continue
                    HandwritingLayout.scratchingOut(g.rect, data.markdown, boxes)
                }
                is HandwritingLayout.Gesture.VerticalBar -> {
                    if (!data.frame.outsetBy(2.0).contains(Point(g.x, (g.minY + g.maxY) / 2))) continue
                    HandwritingLayout.splittingOrJoining(g.x, g.minY, g.maxY, data.markdown, boxes)
                }
            }
            if (newText != null && applyTextGesture(pageId, e.id, newText)) return true
        }
        return false
    }

    /** Whether the selection holds handwriting (ink other than highlighter): «Convertir a texto». */
    val selectionHasHandwriting: Boolean
        get() = selectedElements().any { HandwritingLayout.inkPoints(it) != null }

    // MARK: Images

    /** Inserts image bytes centered at `center` on a page (fitted to 60 % of the page). */
    fun insertImage(pageId: String, bytes: ByteArray, center: Point? = null, done: (String?) -> Unit = {}) {
        val page = page(pageId) ?: return
        run("No se pudo insertar la imagen", {
            val asset = store.importImage(bytes)
            val w = (asset.width ?: 1).toDouble()
            val h = (asset.height ?: 1).toDouble()
            val k = min(1.0, min(page.paper.width * 0.6 / w, page.paper.height * 0.6 / h))
            val c = center ?: Point(page.paper.width / 2, page.paper.height / 2)
            val frame = Rect(c.x - w * k / 2, c.y - h * k / 2, w * k, h * k)
            log.addElements(listOf(ElementContent.Image(ImageData(frame, 0.0, null, asset.id))), pageId)
        }) { added -> reloadElements(pageId) { select(pageId, added.map { it.id }); done(added.firstOrNull()?.id) } }
    }

    /** Crops an image element (crop in image pixels; the frame keeps the image's scale). */
    fun cropImage(pageId: String, id: String, crop: Rect?) {
        val e = loadedElements(pageId).firstOrNull { it.id == id } ?: return
        val img = (e.content as? ElementContent.Image)?.data ?: return
        val size = render.assets.imageSize(img.assetId) ?: return
        val old = img.crop ?: Rect(0.0, 0.0, size.first.toDouble(), size.second.toDouble())
        val new = crop ?: Rect(0.0, 0.0, size.first.toDouble(), size.second.toDouble())
        val k = img.frame.w / old.w
        val c = img.frame.center
        // The new crop's center keeps its place on the page.
        val oldCenter = Point(old.x + old.w / 2, old.y + old.h / 2)
        val newCenter = Point(new.x + new.w / 2, new.y + new.h / 2)
        val cx = c.x + (newCenter.x - oldCenter.x) * k
        val cy = c.y + (newCenter.y - oldCenter.y) * k
        val frame = Rect(cx - new.w * k / 2, cy - new.h * k / 2, new.w * k, new.h * k)
        val fullImage = crop == null
        run("Recortar", {
            log.updateElements(listOf(e.copy(content = ElementContent.Image(img.copy(frame = frame, crop = if (fullImage) null else new)))), OperationKind.TRANSFORM)
        }) { reloadElements(pageId) { select(pageId, listOf(id)) } }
    }

    fun rotateSelection(degrees: Double) {
        val s = _state.value.selection ?: return
        transformSelection(Lasso.gestureTransform(s.bounds.center, 1.0, 1.0, degrees, 0.0, 0.0))
    }

    // MARK: Pages

    fun addPage(position: PagePosition, paper: PaperSpec? = null) {
        run("Añadir página", { log.addPage(position, paper) }) { p ->
            reloadPages { pageIndex(p.id).takeIf { it >= 0 }?.let(::goToPage) }
        }
    }

    fun duplicatePage(id: String) = run("Duplicar página", { log.duplicatePage(id) }) { p ->
        reloadPages { pageIndex(p.id).takeIf { it >= 0 }?.let(::goToPage) }
    }

    fun deletePages(ids: List<String>) = run("Eliminar página", { log.deletePages(ids) }) {
        _state.value = _state.value.copy(selectedPages = emptySet(), selection = null)
        reloadPages()
    }

    fun movePages(ids: List<String>, position: PagePosition) = run("Mover página", { log.movePages(ids, position) }) { reloadPages() }

    /** Moves one page to index `to` among the pages (drag in the thumbnails). */
    fun movePage(id: String, to: Int) {
        val pages = _state.value.pages.filter { it.id != id }
        if (pages.isEmpty()) return
        val position = if (to <= 0) PagePosition.Before(pages.first().id) else PagePosition.After(pages[min(to, pages.size) - 1].id)
        movePages(listOf(id), position)
    }

    fun setBookmarked(id: String, on: Boolean) = run("Marcador", { log.setBookmarked(id, on) }) { reloadPages() }

    fun setPaper(change: PaperChange, scope: PaperScope) {
        val s = _state.value
        val ids = when (scope) {
            PaperScope.PAGE -> listOfNotNull(s.currentPage?.id)
            PaperScope.SELECTED -> s.selectedPages.toList().ifEmpty { listOfNotNull(s.currentPage?.id) }
            PaperScope.ALL -> s.pages.map { it.id }
        }
        run("Cambiar papel", {
            if (scope == PaperScope.ALL) log.setPaperForAllPages(change) else log.setPaper(change, ids)
        }) { reloadPages() }
    }

    fun togglePageSelected(id: String) {
        val s = _state.value
        _state.value = s.copy(selectedPages = if (id in s.selectedPages) s.selectedPages - id else s.selectedPages + id)
    }

    fun clearPageSelection() {
        _state.value = _state.value.copy(selectedPages = emptySet())
    }

    /**
     * Inserts the pages of a PDF file after the current page or at the end. A PDF too large for this device's heap is
     * refused before it is read (`MemoryBudget`, the core's Spanish message). `deleteAfter`: the file is temporary.
     */
    fun insertPdf(file: java.io.File, atEnd: Boolean, deleteAfter: Boolean = false) {
        val current = _state.value.currentPage?.id
        run("No se pudo insertar el PDF", {
            try {
                if (file.length() > dev.libreta.core.PdfLimits.MAX_BYTES) throw dev.libreta.core.LibretaException.invalid(dev.libreta.core.PdfImporter.TOO_LARGE)
                dev.libreta.core.MemoryBudget.loadWhole(file, "El PDF") { bytes ->
                    store.insertPdfPages(bytes, notebookId, if (atEnd || current == null) PagePosition.End else PagePosition.After(current))
                }
            } finally {
                if (deleteAfter) file.delete()
            }
        }) { added -> reloadPages { added.firstOrNull()?.let { pageIndex(it.id) }?.takeIf { it >= 0 }?.let(::goToPage) } }
    }

    // MARK: Search and export

    suspend fun search(query: String): List<SearchHit> = withContext(Libraries.dispatcher) {
        runCatching { store.search(query, 200).filter { it.notebookId == notebookId && it.pageId != null } }.getOrDefault(emptyList())
    }

    /** A PNG of the selection (Captura), drawn at 2 px/pt on transparent. */
    suspend fun selectionImage(scale: Float = 2f): Bitmap? = withContext(render.dispatcher) {
        val els = selectedElements()
        val s = _state.value.selection ?: return@withContext null
        val page = page(s.pageId) ?: return@withContext null
        Exports.renderElements(render, page, els, s.bounds, scale)
    }
}

/** The core's refusal to undo / redo over another session's change (shown as it is, without a «Deshacer:» prefix). */
internal fun isHistoryConflict(e: Throwable): Boolean =
    e is dev.libreta.core.LibretaException && e.code == dev.libreta.core.LibretaErrorCode.CONFLICT &&
        (e.message == OperationLog.UNDO_CONFLICT || e.message == OperationLog.REDO_CONFLICT)
