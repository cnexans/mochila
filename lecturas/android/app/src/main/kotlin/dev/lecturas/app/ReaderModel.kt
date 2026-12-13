package dev.lecturas.app

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.lecturas.core.AnnotationColor
import dev.lecturas.core.AnnotationOperation
import dev.lecturas.core.AnnotationSession
import dev.lecturas.core.Annotations
import dev.lecturas.core.Book
import dev.lecturas.core.BookOutline
import dev.lecturas.core.Bookmark
import dev.lecturas.core.EpubBook
import dev.lecturas.core.Highlight
import dev.lecturas.core.HighlightAnchor
import dev.lecturas.core.InBookHit
import dev.lecturas.core.InBookSearch
import dev.lecturas.core.Library
import dev.lecturas.core.Locator
import dev.lecturas.core.MarkerStroke
import dev.lecturas.core.OutlineEntry
import dev.lecturas.core.PdfBook
import dev.lecturas.core.PositionedText
import dev.lecturas.core.ReaderFormat
import dev.lecturas.core.StickyNote
import dev.lecturas.core.bookmarks
import dev.lecturas.core.highlights
import dev.lecturas.core.markOpened
import dev.lecturas.core.markerStrokes
import dev.lecturas.core.requireBook
import dev.lecturas.core.setFinished
import dev.lecturas.core.setProgress
import dev.lecturas.core.GoToPage
import dev.lecturas.core.ReaderLink
import dev.lecturas.core.stickyNotes
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkOutline
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicBoolean

/** The four reader tools (docs/SPEC.md «Tools»). */
enum class ReaderTool(val label: String, val hint: String) {
    MANO("Mano", "Mano: el lápiz pasa páginas y abre notas, nunca raya"),
    RESALTAR("Resaltar texto", "Arrastrá el lápiz sobre el texto para resaltarlo"),
    MARCADOR("Marcador libre", "Trazos translúcidos; el botón del S Pen borra"),
    NOTA("Nota adhesiva", "Tocá con el lápiz donde quieras dejar una nota"),
}

/** A marker stroke ready to draw: its page and outline (built once). */
class MarkerShape(val stroke: MarkerStroke, val page: Int, val outline: InkOutline)

/**
 * One open book (docs/SPEC.md «Reader»): position, tool, annotations of the book and the reader-session undo stack.
 * Database work runs on one background thread ([io]); the screen observes the snapshot properties.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ReaderModel(val context: Context, val bookId: String, start: Locator?) {
    val lib: Library = LecturasApp.library(context)
    private val prefs = LecturasApp.prefs(context)
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    val io = Dispatchers.IO.limitedParallelism(1)

    var book by mutableStateOf(lib.requireBook(bookId))
        private set
    val isPdf: Boolean get() = book.isPdf

    // MARK: Position

    /** PDF: current page (1-based). */
    var page by mutableIntStateOf(1)
        private set
    /** EPUB: current locator (set by the web view). */
    var epubLocator by mutableStateOf<Locator.Epub?>(null)
    /** A jump the views must perform (page or EPUB locator), consumed by them. */
    var jump by mutableStateOf<Locator?>(null)

    var continuous by mutableStateOf(prefs.getBoolean("continuous", false))
        private set
    var chrome by mutableStateOf(true)
    /** D24 «Página oscura» (PDF, dark mode): from Ajustes, changed from «Más opciones» too. */
    var darkPages by mutableStateOf(ReadingSettings.darkPages)
        private set

    fun changeDarkPages(v: Boolean) {
        darkPages = v
        ReadingSettings.darkPages = v
    }
    /** The notes calco is over the page: continuous scroll is suspended (D35) and the pen writes on the sheet. */
    var calcoShown by mutableStateOf(false)

    /** «‹ Volver a p. 132» (D21): where the reader was before the last non-sequential jump. */
    var backTarget by mutableStateOf<Locator?>(null)
        private set
    private var turnsSinceJump = 0
    private var jumpedAt = 0L
    /** After a jump, progress waits for a sequential turn or 30 s there (D21). */
    private var savePending = false
    private var epubJumping = false
    private var finishJob: Job? = null

    // MARK: Tools

    /** Every opening starts in Mano (D19); the last other tool is what the S Pen button switches to. */
    var tool by mutableStateOf(ReaderTool.MANO)
        private set
    var previousTool: ReaderTool = ReaderTool.entries.getOrNull(prefs.getInt("lastTool", ReaderTool.RESALTAR.ordinal))
        ?.takeIf { it != ReaderTool.MANO } ?: ReaderTool.RESALTAR
        private set
    var color by mutableStateOf(AnnotationColor.of(prefs.getString("color", "") ?: "") ?: AnnotationColor.YELLOW)
        private set
    var stickyColor by mutableStateOf(AnnotationColor.of(prefs.getString("stickyColor", "") ?: "") ?: AnnotationColor.YELLOW)
        private set
    var markerWidth by mutableStateOf(prefs.getFloat("markerWidth", 18f).toDouble())
        private set
    var eraser by mutableStateOf(false)

    // MARK: Annotations

    var version by mutableIntStateOf(0)
        private set
    var highlights by mutableStateOf<List<Highlight>>(emptyList())
        private set
    var markers by mutableStateOf<List<MarkerShape>>(emptyList())
        private set
    var stickies by mutableStateOf<List<StickyNote>>(emptyList())
        private set
    var bookmarks by mutableStateOf<List<Bookmark>>(emptyList())
        private set
    var outline by mutableStateOf<List<OutlineEntry>>(emptyList())
        private set
    var openSticky by mutableStateOf<String?>(null)
    var openHighlight by mutableStateOf<String?>(null)
    var message by mutableStateOf<String?>(null)
    var undoBanner by mutableStateOf<String?>(null)
    private val session = AnnotationSession(lib, bookId)
    var canUndo by mutableStateOf(false)
        private set
    var canRedo by mutableStateOf(false)
        private set

    // MARK: Hooks of the page views

    /** A page turn from outside the page view (the calco's finger swipe, D35): EPUB pages turn in the web view. */
    var epubTurn: ((Int) -> Unit)? = null

    fun turnPage(dir: Int) {
        if (isPdf) goTo(page + dir) else epubTurn?.invoke(dir)
    }

    /**
     * The calco and the PDF page move together (D35, D36): the page view publishes where the shown page is (view
     * pixels, the same box as the calco) and takes the fingers the calco receives (turn, pinch, pan); the calco
     * redraws when the page moves.
     */
    var pageViewRect: (() -> android.graphics.RectF?)? = null
    var calcoFinger: ((android.view.MotionEvent) -> Unit)? = null
    var onPageMoved: (() -> Unit)? = null

    /** The chrome's «Copiar enlace» card for an external link. */
    var onExternalLink: (String) -> Unit = {}
    /** Set by the EPUB view: the screen page as shown (web content and overlay), `width × height` points. */
    var captureEpubPage: (suspend () -> Triple<android.graphics.Bitmap, Float, Float>?)? = null

    /** «Enviar página actual» on an EPUB: the screen page at 2× with the reference band (D41), as an `image` scope. */
    suspend fun epubPageImage(): dev.lecturas.core.LibretaPackages.Scope.Image? {
        val (shot, w, h) = captureEpubPage?.invoke() ?: return null
        val label = chapterTitle?.let { ReaderFormat.chapterLabel(it).first } ?: ""
        val ref = dev.lecturas.core.LibretaPackage.referenceText(book.title, label)
        val c = withContext(Dispatchers.Default) { runCatching { PageBand.compose(shot, w, h, ref) }.getOrNull() }
        shot.recycle()
        return c?.let { dev.lecturas.core.LibretaPackages.Scope.Image(it.png, it.width, it.height) }
    }

    // MARK: Search in the book

    var searchQuery by mutableStateOf("")
    var hits by mutableStateOf<List<InBookHit>>(emptyList())
        private set
    var hitIndex by mutableIntStateOf(-1)
    var searching by mutableStateOf<String?>(null)
        private set
    /** Why the last in-book search failed (shown instead of «No aparece en este libro»). */
    var searchError by mutableStateOf<String?>(null)
        private set
    /** Bumped when hit geometry (computed per page, lazily) arrives. */
    var hitGeometry by mutableIntStateOf(0)
        private set
    private var searchJob: Job? = null

    // MARK: Text

    /**
     * The one open copy of the PDF (LibretaCore's Kotlin reader holds the whole file in memory until A9): the page text,
     * links and the in-book search all use it, and [close] lets it go.
     */
    @Volatile
    private var pdfBook: PdfBook? = null
    /** Why the PDF's text could not be opened («El PDF es demasiado grande para este dispositivo»…), once. */
    var textError by mutableStateOf<String?>(null)
        private set
    @Volatile
    var closed = false
        private set
    var epub: EpubBook? = null
        private set
    /** Page sizes in points from the core (displayed space), once the PDF is open; null until then or without text. */
    @Volatile
    var pageSizes: List<Pair<Float, Float>>? = null
        private set
    var sizesVersion by mutableIntStateOf(0)
        private set
    private val linkCache = HashMap<Int, List<ReaderLink>>()

    /** Tests: the open PDF, to check that closing the reader lets it go (one copy of a large file at a time). */
    internal val openPdfForTests: PdfBook? get() = pdfBook

    companion object {
        /** Tests: the reader model opened last. */
        @Volatile
        internal var lastForTests: java.lang.ref.WeakReference<ReaderModel>? = null
    }

    private var progressJob: Job? = null
    private val progressDirty = AtomicBoolean(false)

    init {
        lastForTests = java.lang.ref.WeakReference(this)
        when (start) {
            is Locator.Pdf -> page = start.page.coerceIn(1, book.pageCount.coerceAtLeast(1))
            is Locator.Epub -> jump = start
            null -> when (val l = book.progress?.locator) {
                is Locator.Pdf -> page = l.page.coerceIn(1, book.pageCount.coerceAtLeast(1))
                is Locator.Epub -> jump = l
                null -> {}
            }
        }
        if (start is Locator.Epub || (start == null && book.progress?.locator is Locator.Epub)) epubLocator = jump as? Locator.Epub
        if (jump is Locator.Epub) epubJumping = true
        scope.launch(io) {
            runCatching { lib.markOpened(bookId) }
            if (book.isPdf) {
                val r = runCatching { PdfBook.open(lib, bookId) }
                r.exceptionOrNull()?.let { e ->
                    val m = if (e is OutOfMemoryError) PdfBook.TOO_BIG_FOR_DEVICE else LibraryModel.asLibreta(e).message
                    withContext(Dispatchers.Main) {
                        textError = m
                        message = "$m: se puede leer, pero sin buscar ni resaltar texto"
                    }
                }
                val pb = r.getOrNull()
                if (closed) { runCatching { pb?.close() }; return@launch }
                pdfBook = pb
                // Closed meanwhile (on the main thread): let it go here, nothing else will.
                if (closed) { pdfBook = null; runCatching { pb?.close() }; return@launch }
                pb?.let { b -> pageSizes = runCatching { (1..b.pageCount).map { b.pageSize(it).let { s -> s.first.toFloat() to s.second.toFloat() } } }.getOrNull() }
                val o = runCatching { pb?.outline() }.getOrNull() ?: emptyList()
                withContext(Dispatchers.Main) { outline = o; sizesVersion++ }
            } else {
                epub = runCatching { EpubBook.open(lib, bookId) }.getOrNull()
                val o = runCatching { epub?.outline()?.ifEmpty { epub?.spineSections() } }.getOrNull() ?: emptyList()
                withContext(Dispatchers.Main) { outline = o }
            }
        }
        reload()
        // Opened at a place of its own (a search hit, a reference): a jump from the stored position (D21) — saved after a
        // sequential turn or 30 s there, with «Volver» to where the book was.
        if (start != null && start != book.progress?.locator) {
            val origin = book.progress?.locator
            if (origin != null && (origin !is Locator.Pdf || start !is Locator.Pdf || origin.page != start.page)) markJump(origin)
            // No stored position to go back to: reading there is the position (as on Mac).
            else scheduleProgress()
        }
    }

    /**
     * Ends the session: saves the position, stops the work and lets the open book go (its bytes too: nothing may keep
     * a 300 MB PDF alive once the reader is gone, or the next open runs out of memory).
     */
    fun close() {
        if (closed) return
        flushProgress()
        closed = true
        searchJob?.cancel()
        finishJob?.cancel()
        scope.cancel()
        val pb = pdfBook
        val eb = epub
        pdfBook = null
        epub = null
        pageSizes = null
        linkCache.clear()
        hits = emptyList()
        runCatching { pb?.close() }
        runCatching { eb?.close() }
    }

    // MARK: Loading

    fun reload() {
        scope.launch {
            val r = withContext(io) {
                runCatching {
                    val hl = lib.highlights(bookId)
                    val mk = lib.markerStrokes(bookId).mapNotNull { m ->
                        val pg = m.anchor.objectValue?.get("page")?.intValue ?: return@mapNotNull null
                        val style = runCatching { StrokeStyle.fromJson(m.style) }.getOrNull() ?: return@mapNotNull null
                        val pts = runCatching { StrokeBlob.decode(m.stroke).points }.getOrNull() ?: return@mapNotNull null
                        MarkerShape(m, pg, InkGeometry.outline(pts, style, 0))
                    }
                    Triple(hl, mk, Pair(lib.stickyNotes(bookId), lib.bookmarks(bookId)))
                }.getOrNull()
            } ?: return@launch
            highlights = r.first
            markers = r.second
            stickies = r.third.first
            bookmarks = r.third.second
            canUndo = session.canUndo
            canRedo = session.canRedo
            book = withContext(io) { runCatching { lib.requireBook(bookId) }.getOrNull() } ?: book
            version++
        }
    }

    /**
     * The positioned text of a PDF page (cached in the core's PdfBook; background thread). Null while the book is still
     * opening or when it could not be opened ([textError]); never opens a second copy.
     */
    suspend fun positioned(page: Int): PositionedText? = withContext(io) {
        val b = pdfBook ?: return@withContext null
        try {
            b.positionedText(page)
        } catch (e: OutOfMemoryError) {
            withContext(Dispatchers.Main) { if (textError == null) { textError = PdfBook.TOO_BIG_FOR_DEVICE; message = PdfBook.TOO_BIG_FOR_DEVICE } }
            null
        } catch (e: Exception) {
            null
        }
    }

    /** The links of a PDF page (A5), cached; empty while the book opens. Main thread callers use [linksNow]. */
    fun linksNow(page: Int): List<ReaderLink> {
        synchronized(linkCache) { linkCache[page]?.let { return it } }
        val b = pdfBook ?: return emptyList()
        scope.launch(io) {
            val l = runCatching { b.links(page) }.getOrDefault(emptyList())
            synchronized(linkCache) { linkCache[page] = l }
        }
        return emptyList()
    }

    // MARK: Navigation

    /** A sequential page change (a turn, continuous scrolling, a scrubber move of ≤ 2 pages). */
    fun goTo(p: Int) {
        val n = p.coerceIn(1, book.pageCount.coerceAtLeast(1))
        if (n == page) return
        page = n
        sequentialMove()
        scheduleProgress()
        if (isPdf && n >= book.pageCount) checkFinished()
    }

    /** From the views: the page now shown (continuous scroll). */
    fun shown(p: Int) = goTo(p)

    fun next() = goTo(page + 1)
    fun previous() = goTo(page - 1)

    private fun sequentialMove() {
        if (backTarget != null) {
            turnsSinceJump++
            if (turnsSinceJump >= 5) backTarget = null
        }
        savePending = false
    }

    private fun markJump(origin: Locator) {
        backTarget = origin
        turnsSinceJump = 0
        jumpedAt = System.currentTimeMillis()
        savePending = true
        progressJob?.cancel()
        // 30 s there count as reading there (D21).
        progressJob = scope.launch {
            delay(30_000)
            if (savePending) { savePending = false; progressDirty.set(true); flushProgressAsync() }
        }
    }

    /**
     * A non-sequential jump (TOC, bookmarks, hits, links, a sheet's «ir», «Ir a la página», a scrubber jump of more
     * than 2 pages): the «Volver» pill remembers where the reader was (D21).
     */
    fun jumpTo(l: Locator) {
        when (l) {
            is Locator.Pdf -> {
                val target = l.page.coerceIn(1, book.pageCount.coerceAtLeast(1))
                val origin = page
                // Any jump counts (D21); only the scrubber's short moves (≤ 2 pages, [scrubTo]) are not jumps.
                if (target != origin) markJump(Locator.Pdf(origin, null))
                if (target != page) {
                    page = target
                    if (!savePending) scheduleProgress()
                }
                jump = Locator.Pdf(target, l.y)
            }
            is Locator.Epub -> {
                epubLocator?.let { markJump(it) }
                epubJumping = true
                jump = l
            }
        }
    }

    /** The scrubber's release: ≤ 2 pages is a turn, more is a jump. */
    fun scrubTo(p: Int) {
        if (kotlin.math.abs(p - page) <= 2) { goTo(p); jump = Locator.Pdf(page, null) } else jumpTo(Locator.Pdf(p, null))
    }

    /** «‹ Volver a p. 132»: back to the origin of the last jump, without saving the destination. */
    fun goBack() {
        val t = backTarget ?: return
        backTarget = null
        savePending = false
        progressJob?.cancel()
        progressDirty.set(false)
        when (t) {
            is Locator.Pdf -> { page = t.page.coerceIn(1, book.pageCount.coerceAtLeast(1)); jump = t }
            is Locator.Epub -> { epubJumping = true; jump = t }
        }
    }

    /** «Ir a la página…»: a label («xii», «47»), «#59», or a number (PDF); a percentage (EPUB). False when nothing matches. */
    fun goToInput(input: String): Boolean {
        if (isPdf) {
            val p = GoToPage.resolve(input, book.pageLabels, book.pageCount.coerceAtLeast(1)) ?: return false
            jumpTo(Locator.Pdf(p, null))
        } else {
            val f = GoToPage.percent(input) ?: return false
            seekEpub(f)
        }
        return true
    }

    val backLabel: String?
        get() = when (val t = backTarget) {
            is Locator.Pdf -> "Volver a " + ReaderFormat.pageLabel(t.page, book.pageLabels)
            is Locator.Epub -> "Volver a " + (BookOutline.chapter(outline, t)?.let { ReaderFormat.chapterLabel(it.title).second } ?: "${(t.progression * 100).toInt()} %")
            null -> null
        }

    /** The last page reached by a sequential turn and still shown after 3 s → finished (D21). */
    private fun checkFinished() {
        finishJob?.cancel()
        if (book.progress?.finished == true) return
        val at = currentLocator
        finishJob = scope.launch {
            delay(3_000)
            if (currentLocator == at) setFinished(true)
        }
    }

    /** «Marcar como terminado» / «Marcar como no terminado». */
    fun setFinished(v: Boolean) {
        scope.launch {
            withContext(io) {
                runCatching {
                    progressDirty.set(true)
                    saveProgress(force = true)
                    lib.setFinished(bookId, v)
                }.onFailure { withContext(Dispatchers.Main) { message = LibraryModel.asLibreta(it).message } }
            }
            book = withContext(io) { runCatching { lib.requireBook(bookId) }.getOrNull() } ?: book
            LecturasApp.changed()
        }
    }

    val finished: Boolean get() = book.progress?.finished == true

    /** EPUB scrubber: the spine item holding fraction `f` of the book's letters, at the matching place in it. */
    fun seekEpub(f: Double) {
        scope.launch {
            val target = withContext(io) {
                runCatching {
                    val e = epub ?: return@runCatching null
                    val counts = e.letterCounts()
                    val total = counts.sum().coerceAtLeast(1)
                    val want = (f.coerceIn(0.0, 1.0) * total).toInt()
                    var acc = 0
                    var idx = counts.size - 1
                    for ((i, c) in counts.withIndex()) { if (acc + c > want) { idx = i; break }; acc += c }
                    val doc = e.document(idx)
                    val within = if (counts[idx] > 0) (want - acc).toDouble() / counts[idx] else 0.0
                    Locator.Epub(idx, emptyList(), (within * doc.textMap.length).toInt(), f)
                }.getOrNull()
            }
            target?.let { jumpTo(it) }
        }
    }

    /**
     * The scrubber's target at book fraction `f` (EPUB): the chapter there (when the letter counts are known; never
     * computed here) and «Cap. 7 · 41 %».
     */
    fun epubScrubLabel(f: Double): Pair<String?, String> {
        val e = epub
        val counts = e?.letterCountsIfReady
        var title: String? = null
        if (counts != null && counts.isNotEmpty()) {
            val total = counts.sum().coerceAtLeast(1)
            val want = (f.coerceIn(0.0, 1.0) * total).toInt()
            var acc = 0
            var idx = counts.size - 1
            for ((i, c) in counts.withIndex()) { if (acc + c > want) { idx = i; break }; acc += c }
            title = BookOutline.chapter(outline, Locator.Epub(idx, emptyList(), 0, f))?.title
        }
        return title to ReaderFormat.epubPosition(title?.let { ReaderFormat.chapterLabel(it).second }, f)
    }

    /**
     * From the EPUB view: the screen page now shown; `atEnd` = the last screen page of the last spine item. `relayout` =
     * the same place laid out again (chrome, rotation, «Aa», a late image): not a turn, a jump is still pending.
     */
    fun epubMoved(l: Locator.Epub, atEnd: Boolean = false, relayout: Boolean = false) {
        if (relayout) {
            if (l == epubLocator) return
            epubLocator = l
            if (!savePending) scheduleProgress()
            return
        }
        val wasJump = epubJumping
        epubJumping = false
        epubLocator = l
        if (!wasJump) {
            sequentialMove()
            if (atEnd) checkFinished()
        }
        if (!savePending) scheduleProgress()
    }

    val currentLocator: Locator get() = if (isPdf) Locator.Pdf(page, null) else epubLocator ?: Locator.Epub(0, emptyList(), 0, 0.0)

    private fun scheduleProgress() {
        progressDirty.set(true)
        progressJob?.cancel()
        progressJob = scope.launch {
            delay(500)
            flushProgressAsync()
        }
    }

    private suspend fun flushProgressAsync() = withContext(io) { saveProgress() }

    /** Saves the position now (backgrounding, closing); a jump not yet confirmed (D21) is not saved. */
    fun flushProgress() {
        if (!progressDirty.get() || closed) return
        if (savePending && System.currentTimeMillis() - jumpedAt < 30_000) return
        runBlocking(io) { saveProgress() }
    }

    private fun saveProgress(force: Boolean = false) {
        if (!force && savePending) return
        if (!progressDirty.getAndSet(false)) return
        runCatching {
            val l = currentLocator
            if (l is Locator.Pdf) lib.setProgress(bookId, l, page.toDouble() / book.pageCount.coerceAtLeast(1))
            else lib.setProgress(bookId, l, (l as Locator.Epub).progression, chapter = chapterTitle)
        }
        LecturasApp.changed()
    }

    val chapterTitle: String?
        get() = BookOutline.chapter(outline, currentLocator)?.title

    /** «4.3 Integrales de contorno · p. 132 de 412» / «Cap. 7 · 41 %». */
    val positionLabel: String
        get() {
            val l = currentLocator
            return if (l is Locator.Pdf) {
                val sec = BookOutline.current(outline, l)?.let { BookOutline.entry(outline, it)?.title }
                listOfNotNull(sec?.let { ReaderFormat.ellipsize(it, 48) }, ReaderFormat.pageOf(page, book.pageCount, book.pageLabels)).joinToString(" · ")
            } else {
                ReaderFormat.epubPosition(chapterTitle?.let { ReaderFormat.chapterLabel(it).second }, (l as Locator.Epub).progression)
            }
        }

    // MARK: Tools

    fun selectTool(t: ReaderTool) {
        if (t == tool) return
        previousTool = tool
        tool = t
        eraser = false
        if (t != ReaderTool.MANO) prefs.edit().putInt("lastTool", t.ordinal).apply()
    }

    /** S Pen side button click / Pencil double tap: the previous tool. */
    fun switchToPrevious() = selectTool(previousTool)

    fun selectColor(c: AnnotationColor) {
        if (tool == ReaderTool.NOTA) {
            stickyColor = c
            prefs.edit().putString("stickyColor", c.raw).apply()
        } else {
            color = c
            prefs.edit().putString("color", c.raw).apply()
        }
        eraser = false
    }

    fun selectWidth(w: Double) {
        markerWidth = w
        eraser = false
        prefs.edit().putFloat("markerWidth", w.toFloat()).apply()
    }

    fun changeContinuous(v: Boolean) {
        continuous = v
        prefs.edit().putBoolean("continuous", v).apply()
    }

    // MARK: Writing (one transaction, one undo step per gesture)

    private fun <T> act(op: AnnotationOperation, after: (T) -> Unit = {}, body: () -> T) {
        scope.launch {
            val r = withContext(io) { runCatching { session.perform(op) { body() } } }
            r.onSuccess { after(it) }.onFailure { message = LibraryModel.asLibreta(it).message }
            LecturasApp.changed()
            reload()
        }
    }

    fun highlightRange(page: Int, range: IntRange, positioned: PositionedText?) =
        act(AnnotationOperation.HIGHLIGHT) { Annotations.addHighlight(lib, bookId, page, range, color, "", positioned) }

    fun highlightRect(page: Int, rect: List<Double>) =
        act(AnnotationOperation.HIGHLIGHT) { Annotations.addHighlight(lib, bookId, HighlightAnchor.PdfRect(page, rect), "", color) }

    fun highlightEpub(anchor: HighlightAnchor.Epub, progression: Double) = act(AnnotationOperation.HIGHLIGHT) {
        Annotations.addHighlight(lib, bookId, anchor, anchor.exact, color, "", progression, epub?.document(anchor.spine)?.textMap)
    }

    fun recolor(id: String, c: AnnotationColor) = act(AnnotationOperation.HIGHLIGHT_COLOR) { Annotations.updateHighlight(lib, id, c, null) }
    fun setHighlightNote(id: String, note: String) = act(AnnotationOperation.HIGHLIGHT_NOTE) { Annotations.updateHighlight(lib, id, null, note) }
    fun deleteHighlight(id: String) = act(AnnotationOperation.HIGHLIGHT_DELETE, { undoBanner = "Resaltado borrado" }) { Annotations.deleteHighlight(lib, id) }

    fun addMarker(page: Int, points: List<StrokePoint>) =
        act(AnnotationOperation.MARKER) { Annotations.addMarkerStroke(lib, bookId, page, points, color, markerWidth) }

    fun eraseMarkers(page: Int, path: List<Pair<Double, Double>>) {
        val near = markers.any { it.page == page }
        if (!near) return
        act(AnnotationOperation.MARKER_ERASE) { Annotations.eraseMarkerStrokes(lib, bookId, page, path) }
    }

    fun addSticky(page: Int, x: Double, y: Double) =
        act(AnnotationOperation.STICKY, { n: StickyNote -> openSticky = n.id }) { Annotations.addStickyNote(lib, bookId, page, x, y, "", stickyColor) }

    fun addStickyAt(locator: Locator) =
        act(AnnotationOperation.STICKY, { n: StickyNote -> openSticky = n.id }) { Annotations.addStickyNote(lib, bookId, locator, "", stickyColor) }

    fun setStickyText(id: String, text: String) = act(AnnotationOperation.STICKY_TEXT) { Annotations.updateStickyNote(lib, id, text, null) }
    fun setStickyColor(id: String, c: AnnotationColor) = act(AnnotationOperation.STICKY_COLOR) { Annotations.updateStickyNote(lib, id, null, c) }
    fun moveSticky(id: String, x: Double, y: Double) = act(AnnotationOperation.STICKY_MOVE) { Annotations.moveStickyNote(lib, id, x, y) }
    fun eraseStickyInk(id: String, path: List<StrokePoint>) = act(AnnotationOperation.STICKY_INK) {
        val elements = Annotations.requireStickyNote(lib, id).strokes.map { m ->
            val content = dev.libreta.core.ElementContent.of(dev.libreta.core.ElementKind.STROKE, m.style, m.stroke)
            dev.libreta.core.Element(m.id, id, "a0", content, content.bounds(), 0, 0)
        }
        val ids = dev.libreta.core.Eraser.erase(path.map { dev.libreta.core.Point(it.x, it.y) },
            8.0, dev.libreta.core.EraserMode.STROKE, elements).removedIds
        if (ids.isNotEmpty()) Annotations.removeStickyInk(lib, id, ids)
    }

    fun addStickyInk(id: String, strokes: List<List<StrokePoint>>) = act(AnnotationOperation.STICKY_INK) { Annotations.addStickyInk(lib, id, strokes) }
    fun deleteSticky(id: String) = act(AnnotationOperation.STICKY_DELETE, { undoBanner = "Nota borrada" }) { Annotations.deleteStickyNote(lib, id) }

    /** «Cerrar nota»: an empty note is deleted (not an undo step of its own). */
    fun closeSticky(id: String) {
        openSticky = null
        scope.launch {
            withContext(io) { runCatching { Annotations.closeStickyNote(lib, id) } }
            reload()
        }
    }

    fun toggleBookmark() {
        if (isPdf) {
            act(AnnotationOperation.BOOKMARK) { Annotations.toggleBookmark(lib, bookId, page) }
        } else {
            val l = currentLocator
            val existing = bookmarks.firstOrNull { (it.locator as? Locator.Epub)?.spine == (l as Locator.Epub).spine && kotlin.math.abs(it.locator.position - l.position) < 3000 }
            if (existing != null) act(AnnotationOperation.BOOKMARK_DELETE) { Annotations.deleteBookmark(lib, existing.id) }
            else act(AnnotationOperation.BOOKMARK) { Annotations.addBookmark(lib, bookId, l) }
        }
    }

    fun renameBookmark(id: String, name: String) = act(AnnotationOperation.BOOKMARK_RENAME) { Annotations.renameBookmark(lib, id, name) }
    fun deleteBookmark(id: String) = act(AnnotationOperation.BOOKMARK_DELETE) { Annotations.deleteBookmark(lib, id) }

    val bookmarked: Boolean
        get() = if (isPdf) bookmarks.any { it.locator.pdfPage == page } else {
            val l = epubLocator
            l != null && bookmarks.any { (it.locator as? Locator.Epub)?.spine == l.spine && kotlin.math.abs(it.locator.position - l.position) < 3000 }
        }

    fun undo() = history { session.undo() }
    fun redo() = history { session.redo() }

    private fun history(body: () -> AnnotationOperation) {
        scope.launch {
            withContext(io) { runCatching { body() } }.onFailure { message = LibraryModel.asLibreta(it).message }
            LecturasApp.changed()
            reload()
        }
    }

    // MARK: Search in the book

    fun search(q: String) {
        searchQuery = q
        searchJob?.cancel()
        if (q.isBlank()) {
            hits = emptyList(); hitIndex = -1; searching = null
            return
        }
        searchJob = scope.launch {
            delay(200)
            searching = "Buscando…"
            searchError = null
            val job = this.coroutineContext[Job]
            val pdf = pdfBook
            if (isPdf && pdf == null && textError == null) {
                // Still opening: wait for it rather than open a second copy.
                while (pdfBook == null && textError == null && !closed) delay(100)
            }
            val r = withContext(Dispatchers.IO) {
                runCatching {
                    // PDF: the reader's own open book; geometry per page when a page is shown ([ensureHitGeometry]).
                    InBookSearch.run(
                        // A PDF this device cannot open (R15) is searched in its indexed text, never opened again.
                        lib, bookId, q, geometry = !isPdf, openPdf = pdfBook, indexedOnly = isPdf && pdfBook == null,
                        progress = { k, n ->
                            val shown = (k + 1).coerceAtMost(n)
                            searching = "Buscando… ${if (isPdf) "p. ${dev.lecturas.core.Format.number(shown)}" else "sección $shown"} de ${dev.lecturas.core.Format.number(n)}"
                        },
                        isCancelled = { job?.isActive == false || closed },
                    )
                }
            }
            searching = null
            r.onFailure { e ->
                if (e is kotlinx.coroutines.CancellationException) return@launch
                hits = emptyList(); hitIndex = -1
                searchError = if (e is OutOfMemoryError) PdfBook.TOO_BIG_FOR_DEVICE else LibraryModel.asLibreta(e).message
                return@launch
            }
            val found = r.getOrDefault(emptyList())
            hits = found
            hitIndex = found.indexOfFirst { if (isPdf) it.unit >= page else true }.let { if (it < 0) 0 else it }.takeIf { found.isNotEmpty() } ?: -1
            if (!searchQuiet) showHit() else ensureHitGeometry(page)
            searchQuiet = false
        }
    }

    /** Opened from a library hit: the reader shows the hit's page; the first result is selected without moving. */
    var searchQuiet = false

    /** PDF hits carry their quads once their page has been shown (positioned text per hit page only). */
    fun ensureHitGeometry(p: Int) {
        if (!isPdf) return
        val todo = hits.filter { it.unit == p && it.quads.isEmpty() && it.range != null }
        if (todo.isEmpty()) return
        scope.launch {
            val pt = positioned(p) ?: return@launch
            for (h in todo) {
                val r = h.range ?: continue
                if (r.first < 0 || r.last + 1 > pt.text.length) continue
                h.quads = dev.lecturas.core.TextSelection.lineQuads(pt, r.first, r.last + 1)
            }
            hitGeometry++
        }
    }

    fun nextHit(step: Int) {
        if (hits.isEmpty()) return
        hitIndex = ((hitIndex + step) % hits.size + hits.size) % hits.size
        showHit()
    }

    private fun showHit() {
        val h = hits.getOrNull(hitIndex) ?: return
        if (isPdf) { jumpTo(Locator.Pdf(h.unit, null)); ensureHitGeometry(h.unit) }
        else epub?.let { e -> runCatching { e.locator(h.unit, h.range?.first ?: 0) }.getOrNull() }?.let { jumpTo(it) }
    }

    fun clearSearch() {
        searchJob?.cancel()
        searchQuery = ""
        hits = emptyList()
        hitIndex = -1
        searching = null
        searchError = null
    }
}
