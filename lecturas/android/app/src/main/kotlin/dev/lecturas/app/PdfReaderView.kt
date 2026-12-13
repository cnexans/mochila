package dev.lecturas.app

import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BlendMode
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.util.LruCache
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.ViewConfiguration
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import dev.lecturas.core.HighlightAnchor
import dev.lecturas.core.PositionedText
import dev.lecturas.core.ReaderFormat
import dev.lecturas.core.StickyNote
import dev.lecturas.core.TextSelection
import dev.lecturas.core.highlightHex
import dev.libreta.core.InkTool
import kotlinx.coroutines.launch
import java.io.File
import java.util.concurrent.PriorityBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The PDF page area (docs/SPEC.md «Reader», «Tools»): page-by-page (one page fit; the page follows the finger and
 * settles with a velocity-seeded spring, PageTurn) or a
 * continuous vertical strip (fit width, 16 pt apart); pinch zoom 100–800 %, double tap 100 % ↔ 200 %. Pages are drawn by
 * `PdfRenderer` (a fit bitmap per page, and while zoomed a bitmap of the visible part at screen resolution). Overlays
 * come from the core's geometry: highlights and marker strokes (multiplied), search hits, sticky icons, the selection
 * preview, the bookmark ribbon.
 *
 * Input: the finger always navigates; a stylus or mouse does what the tool says, and only navigates under Mano (where a
 * pen tap opens a sticky note, a highlight's menu or a link, and never moves or creates anything). The S Pen's side
 * button clicked without touching switches to the previous tool; held while drawing in Marcador libre (or the eraser
 * end, in Marcador libre) erases marker strokes. Palms and fingers near the pen are ignored (D28). Hover shows where
 * the pen is.
 *
 * Neighbouring pages (±2) are rendered ahead at a lower priority than the visible ones, so a turn shows a ready page.
 * Everything is drawn inside the view's bounds (Compose does not clip an AndroidView).
 */
@SuppressLint("ViewConstructor")
class PdfReaderView(context: Context, private val model: ReaderModel, private val file: File) : FrameLayout(context) {
    private val density: Float get() = resources.displayMetrics.density
    private val margin = 12 * density
    private val gap = 16 * density
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()
    private val main = Handler(Looper.getMainLooper())
    /** One render thread; visible pages first (priority 0), then the neighbours (1), each in request order. */
    private val renderThread = ThreadPoolExecutor(
        1, 1, 0L, TimeUnit.MILLISECONDS, PriorityBlockingQueue(),
    ) { r -> Thread(r, "lecturas-pdf").apply { priority = Thread.NORM_PRIORITY - 1 } }
    private val renderSeq = AtomicLong()

    private inner class RenderTask(val priority: Int, val body: () -> Unit) : Runnable, Comparable<RenderTask> {
        val seq = renderSeq.incrementAndGet()
        override fun run() = body()
        override fun compareTo(other: RenderTask): Int = if (priority != other.priority) priority - other.priority else seq.compareTo(other.seq)
    }

    private fun render(priority: Int, body: () -> Unit) {
        if (renderThread.isShutdown) return
        runCatching { renderThread.execute(RenderTask(priority, body)) }
    }

    private val ink = InkCapture(this)
    private val palm = PalmPolicy(resources.displayMetrics.xdpi / 25.4f)
    private val button = PenButton { model.switchToPrevious() }

    /** Callbacks to the Compose chrome. */
    var onToggleChrome: () -> Unit = {}
    var onStickyTap: (String) -> Unit = {}
    var onHighlightTap: (String) -> Unit = {}
    /** An external link (never opened: the chrome shows it with «Copiar enlace»). */
    var onExternalLink: (String) -> Unit = {}

    private val pageCount = max(1, model.book.pageCount)
    /**
     * Page sizes measured by the renderer when the core has none (a PDF it refuses, R15): filled on a thread of their
     * own with a renderer of their own (PdfPages.measure), the current page and its neighbours first. Published to the
     * main thread in batches; the main thread never opens the PDF (review round 2: a 300 MB book froze it 0.8 s).
     */
    private var measured: Array<Pair<Float, Float>?> = arrayOfNulls(pageCount)
    private var lastKnown: Pair<Float, Float>? = null
    private var measuring = false
    private val sizeThread = java.util.concurrent.Executors.newSingleThreadExecutor { r -> Thread(r, "lecturas-pdf-sizes").apply { priority = Thread.NORM_PRIORITY - 1 } }

    /**
     * Page size in points (displayed, rotation applied): the core's sizes once the book is open, else the measured
     * ones; until a page is measured, the nearest known size (or US Letter).
     */
    fun pageSize(p: Int): Pair<Float, Float> {
        model.pageSizes?.getOrNull(p - 1)?.let { return it }
        measured.getOrNull(p - 1)?.let { return it }
        measureAll()
        return lastKnown ?: (612f to 792f)
    }

    /** The size of page `p` is the real one (not a stand-in while it is measured). */
    private fun sizeKnown(p: Int): Boolean = model.pageSizes?.getOrNull(p - 1) != null || measured.getOrNull(p - 1) != null

    private fun measureAll() {
        if (measuring || model.pageSizes != null) return
        measuring = true
        val start = (if (continuous) model.page else shownPage).coerceIn(1, pageCount) - 1
        val first = listOf(start, start + 1, start - 1, start + 2, start - 2).filter { it in 0 until pageCount }
        val order = first + (0 until pageCount).filter { it !in first }
        runCatching {
            sizeThread.execute {
                val batch = HashMap<Int, Pair<Float, Float>>()
                var done = 0
                fun publish() {
                    val b = HashMap(batch)
                    batch.clear()
                    main.post {
                        if (model.pageSizes != null || b.isEmpty()) return@post
                        relayout {
                            val next = measured.copyOf()
                            for ((i, sz) in b) next[i] = sz
                            measured = next
                            if (lastKnown == null) lastKnown = next[start] ?: b.values.first()
                        }
                        prefetchNeighbours()
                    }
                }
                PdfPages.measure(file, order, { sizeThread.isShutdown }) { i, (w, h) ->
                    batch[i] = w.toFloat() to h.toFloat()
                    done++
                    if (done == first.size || done % 64 == 0) publish()
                }
                publish()
            }
        }
    }

    /** Changes the layout (sizes, width) keeping the continuous position: the same page at the same fraction. */
    private fun relayout(change: () -> Unit) {
        if (!continuous || width == 0 || stripTops.isEmpty()) {
            change()
            stripWidth = -1
            invalidate()
            return
        }
        ensureStrip()
        val y = scrollY
        var p = 1
        for (i in 1..pageCount) if (stripTops[i - 1] <= y) p = i else break
        val top = stripTops[p - 1]
        val h = (stripTops[p] - top).coerceAtLeast(1f)
        val frac = (y - top) / h
        change()
        stripWidth = -1
        ensureStrip()
        val nt = stripTops[p - 1]
        val nh = (stripTops[p] - nt).coerceAtLeast(1f)
        scrollY = (nt + frac * nh).coerceIn(0f, max(0f, stripHeight() - height))
        invalidate()
    }

    private var seenSizes = -1

    // MARK: View state

    private var zoom = 1f
    /** Paged: pan of the zoomed page (px). Continuous: horizontal pan (px). */
    private var panX = 0f
    private var panY = 0f
    /** Continuous: scroll offset from the top of the strip (px). */
    private var scrollY = 0f
    /** Paged: horizontal slide while swiping between pages (px; positive = the page moved right, towards the previous one). */
    private var slide = 0f
    /** Paged: the finger's travel during a swipe; `slide` is this with the rubber band past the first and last pages. */
    private var rawSlide = 0f
    /** The spring settling a released swipe (or a tap / key turn); `settleDir` is where it goes (−1, 0, +1). */
    private var settle: SpringDriver? = null
    private var settleDir = 0
    private val velocity = FlingVelocity()
    private var shownPage = model.page
    private var continuous = model.continuous

    /**
     * Set at the end of construction: `invalidate()` from the superclass constructor must not reach the model. (No
     * initializer: it would run after the superclass constructor and is false until then anyway.)
     */
    private var ready: Boolean

    init {
        ready = false
        setWillNotDraw(false)
        isFocusable = true
        isFocusableInTouchMode = true
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        contentDescription = "Página"
        // In screen pixels: the calco is laid out in its own box, which need not match this view's.
        model.pageViewRect = {
            if (width == 0 || continuous) null else {
                val loc = IntArray(2).also { getLocationOnScreen(it) }
                RectF(pageRect(shownPage)).apply { offset(loc[0].toFloat(), loc[1].toFloat()) }
            }
        }
        model.calcoFinger = { e ->
            val loc = IntArray(2).also { getLocationOnScreen(it) }
            val local = MotionEvent.obtain(e).apply { offsetLocation(-loc[0].toFloat(), -loc[1].toFloat()) }
            try { fingerFromCalco(local) } finally { local.recycle() }
        }
        ready = true
    }

    /** Every redraw of the page also redraws the calco over it (it follows the page's zoom, pan and slide, D36). */
    override fun invalidate() {
        super.invalidate()
        if (ready) model.onPageMoved?.invoke()
    }

    /**
     * Fingers on the calco (D35): they turn pages, pinch-zoom and pan page and sheet together, and tap through (edge
     * zones, chrome, sticky notes) — the same navigation as on the page, after the palm rule.
     */
    private fun fingerFromCalco(e: MotionEvent) {
        if (e.actionMasked == MotionEvent.ACTION_DOWN) {
            val (t, major, canceled) = PalmPolicy.of(e, 0)
            calcoIgnored = palm.ignoreFinger(e.eventTime, t, major, canceled)
        }
        if (calcoIgnored) return
        navigate(e)
    }

    private var calcoIgnored = false

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        ink.attached()
    }

    override fun onDetachedFromWindow() {
        ink.detached()
        settle?.cancel()
        settle = null
        renderThread.shutdownNow()
        sizeThread.shutdownNow()
        main.removeCallbacksAndMessages(null)
        fitCache.evictAll()
        detail = null
        super.onDetachedFromWindow()
    }

    // MARK: Model sync (called by the Compose wrapper on recomposition)

    /** The system Back gesture stays off tool strokes starting at the screen's edge (review round 3). */
    private val edges = EdgeGuard(this)
    private var penInRange = false

    private fun guardEdges(at: Float? = null) = edges.update(model.tool != ReaderTool.MANO || penInRange, at)

    /** Tests: the band kept off the system Back gesture (view pixels), null when none. */
    internal val edgeBandForTests: Pair<Int, Int>? get() = edges.band

    fun sync() {
        guardEdges()
        if (seenSizes != model.sizesVersion) {
            seenSizes = model.sizesVersion
            if (model.pageSizes != null) relayout { }
        }
        val wantContinuous = model.continuous && !model.calcoShown
        if (continuous != wantContinuous) {
            continuous = wantContinuous
            zoom = 1f; panX = 0f; panY = 0f
            if (continuous) scrollToPage(model.page) else shownPage = model.page
        }
        model.jump?.let { j ->
            model.jump = null
            val p = j.pdfPage
            if (p != null) {
                if (continuous) scrollToPage(p) else { settle?.cancel(); settle = null; settleDir = 0; zoom = 1f; panX = 0f; panY = 0f; slide = 0f; rawSlide = 0f }
                shownPage = p
            }
        }
        if (!continuous && shownPage != model.page && settle == null) {
            shownPage = model.page
            zoom = 1f; panX = 0f; panY = 0f
        }
        if (model.version != seenVersion) {
            seenVersion = model.version
            pendingInk.clear()
            ink.cancel()
        }
        fingerAnnotates = ReadingSettings.fingerAnnotates
        val night = (resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) == android.content.res.Configuration.UI_MODE_NIGHT_YES
        val dark = night && model.darkPages
        if (dark != darkPages) {
            darkPages = dark
            bitmapPaint.colorFilter = if (dark) DARK_PAGE else null
            pagePaint.color = if (dark) 0xFF1C1C1E.toInt() else Color.WHITE
            shadowPaint.color = pagePaint.color
        }
        contentDescription = "Página, ${ReaderFormat.pageOf(model.page, pageCount, model.book.pageLabels)}"
        prefetchText(model.page)
        model.ensureHitGeometry(model.page)
        prefetchNeighbours()
        invalidate()
    }

    private var seenVersion = -1

    // MARK: Layout

    private fun fitScale(p: Int): Float = baseScale(p)

    /** 100 % (fit page; fit width in continuous mode), in pixels per point. */
    private fun baseScale(p: Int): Float {
        val (pw, ph) = pageSize(p)
        return if (continuous) (width - 2 * margin) / pw else min((width - 2 * margin) / pw, (height - 2 * margin) / ph)
    }

    /** Screen rectangle of page `p` (paged: the shown page, or a neighbour during a slide). */
    fun pageRect(p: Int): RectF {
        val (pw, ph) = pageSize(p)
        val s = fitScale(p) * zoom
        val w = pw * s
        val h = ph * s
        return if (continuous) {
            val top = stripTop(p) - scrollY
            val left = (width - w) / 2 + panX
            RectF(left, top, left + w, top + h)
        } else {
            val left = (width - w) / 2 + panX + slide + (p - shownPage) * (width.toFloat())
            val top = (height - h) / 2 + panY
            RectF(left, top, left + w, top + h)
        }
    }

    private val stripTops = ArrayList<Float>()
    private var stripWidth = -1
    private var stripZoom = -1f

    private fun ensureStrip() {
        if (stripWidth == width && stripZoom == zoom && stripTops.size == pageCount + 1) return
        stripTops.clear()
        var y = margin
        for (p in 1..pageCount) {
            stripTops += y
            val (pw, ph) = pageSize(p)
            y += ph * (width - 2 * margin) / pw * zoom + gap * zoom
        }
        stripTops += y
        stripWidth = width
        stripZoom = zoom
    }

    private fun stripTop(p: Int): Float {
        ensureStrip()
        return stripTops[(p - 1).coerceIn(0, pageCount - 1)]
    }

    private fun stripHeight(): Float {
        ensureStrip()
        return stripTops.last() + margin
    }

    private fun scrollToPage(p: Int) {
        if (width == 0) { post { scrollToPage(p) }; return }
        scrollY = (stripTop(p) - margin).coerceIn(0f, max(0f, stripHeight() - height))
        invalidate()
    }

    private fun visiblePages(): List<Int> {
        if (!continuous) {
            return if (slide == 0f) listOf(shownPage) else listOf(shownPage - 1, shownPage, shownPage + 1).filter { it in 1..pageCount }
        }
        ensureStrip()
        val out = ArrayList<Int>()
        var lo = 0
        var hi = pageCount - 1
        while (lo < hi) {
            val mid = (lo + hi + 1) / 2
            if (stripTops[mid] <= scrollY) lo = mid else hi = mid - 1
        }
        var p = lo + 1
        while (p <= pageCount && stripTops[p - 1] < scrollY + height) { out += p; p++ }
        return out
    }

    /** Continuous: the page at the viewport's top third is the current one. */
    private fun reportScrolledPage() {
        if (!continuous) return
        ensureStrip()
        val y = scrollY + height / 3f
        var p = 1
        for (i in 1..pageCount) if (stripTops[i - 1] <= y) p = i else break
        if (p != model.page) model.shown(p)
    }

    // MARK: Rendering

    /** Fit renders; sized for the visible page and its ±2 neighbours at the current width (pixels live off the Java heap). */
    private val fitCache = object : LruCache<String, Bitmap>(64 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
    }

    private fun sizeCache() {
        if (width == 0 || height == 0) return
        val one = width.toLong() * height * 4
        val want = (one * 7).coerceIn(64L * 1024 * 1024, 192L * 1024 * 1024).toInt()
        if (want != fitCache.maxSize()) fitCache.resize(want)
    }

    /** The pages around the current one, rendered ahead at a low priority (stale requests are skipped). */
    private fun prefetchNeighbours() {
        if (width == 0 || height == 0) return
        val center = if (continuous) model.page else shownPage
        updateWanted(listOf(center))
        for (d in listOf(1, -1, 2, -2)) {
            val q = center + d
            if (q in 1..pageCount) requestFit(q, 1)
        }
    }

    /** The pages worth rendering now (visible ±2), read by the render thread to skip stale neighbours. */
    @Volatile private var wantLo = 1
    @Volatile private var wantHi = 1

    private fun updateWanted(pages: List<Int>) {
        val center = if (continuous) model.page else shownPage
        wantLo = minOf(pages.minOrNull() ?: center, center) - 2
        wantHi = maxOf(pages.maxOrNull() ?: center, center) + 2
    }
    private val pendingRenders = HashSet<String>()
    private var detail: Pair<String, Bitmap>? = null
    private var detailRect: RectF? = null
    private var detailPending: String? = null
    private val bitmapPaint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val pagePaint = Paint().apply { color = Color.WHITE }
    private val shadowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; setShadowLayer(8 * density, 0f, 2 * density, 0x33000000) }

    private fun fitKey(p: Int, w: Int) = "$p@$w"

    /** Asks for the fit render of page `p` (priority 0 = visible, 1 = ahead); returns it when cached. */
    private fun requestFit(p: Int, priority: Int): Bitmap? {
        // A stand-in size would cache a render of the wrong shape: wait for the real one (measured first for this page).
        if (!sizeKnown(p)) { measureAll(); return null }
        val (pw, ph) = pageSize(p)
        val w = ((pw * baseScale(p)).roundToInt()).coerceIn(16, 2400)
        val key = fitKey(p, w)
        fitCache.get(key)?.let { return it }
        if (pendingRenders.add(key)) {
            val h = (w * ph / pw).roundToInt().coerceAtLeast(1)
            render(priority) {
                // A neighbour nobody wants any more (the reader moved on) is not drawn.
                val still = priority == 0 || p in wantLo..wantHi
                val b = if (still) PdfPages.bitmap(file, p - 1, w, h) else null
                main.post {
                    pendingRenders.remove(key)
                    if (b != null) { fitCache.put(key, b); invalidate() }
                }
            }
        }
        return null
    }

    private fun fitBitmap(p: Int): Bitmap? {
        requestFit(p, 0)?.let { return it }
        // A cached render of the same page at another width while the right one is drawn.
        val prefix = "$p@"
        return fitCache.snapshot().entries.firstOrNull { it.key.startsWith(prefix) }?.value
    }

    /** Zoomed in: the visible part of the page at screen resolution, rendered once the view stops moving. */
    private val detailRunnable = Runnable { requestDetail() }

    private fun scheduleDetail() {
        main.removeCallbacks(detailRunnable)
        if (zoom > 1.05f) main.postDelayed(detailRunnable, 120) else { detail = null; detailRect = null }
    }

    private fun requestDetail() {
        val p = if (continuous) model.page else shownPage
        val r = pageRect(p)
        val vis = RectF(0f, 0f, width.toFloat(), height.toFloat())
        if (!vis.intersect(r)) return
        val key = "$p|${r.left.roundToInt()}|${r.top.roundToInt()}|${r.width().roundToInt()}|${vis.width().roundToInt()}x${vis.height().roundToInt()}"
        if (detail?.first == key || detailPending == key) return
        detailPending = key
        val (pw, ph) = pageSize(p)
        val bw = vis.width().roundToInt().coerceAtLeast(1)
        val bh = vis.height().roundToInt().coerceAtLeast(1)
        val m = Matrix().apply {
            setScale(r.width() / pw, r.height() / ph)
            postTranslate(r.left - vis.left, r.top - vis.top)
        }
        val target = RectF(vis)
        render(0) {
            val b = Bitmap.createBitmap(bw, bh, Bitmap.Config.ARGB_8888)
            b.eraseColor(Color.WHITE)
            val ok = PdfPages.render(file, p - 1, b, m)
            main.post {
                if (detailPending == key) detailPending = null
                if (ok) { detail = key to b; detailRect = target; detailPage = p; invalidate() }
            }
        }
    }

    private var detailPage = 0

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        // Keep the place inside the page (the chrome toggling changes the height): same page, same fraction.
        if (continuous && oldw > 0 && stripTops.isNotEmpty()) {
            val keepY = scrollY
            val oldTops = ArrayList(stripTops)
            var p = 1
            for (i in 1..pageCount) if (oldTops[i - 1] <= keepY) p = i else break
            val frac = (keepY - oldTops[p - 1]) / (oldTops[p] - oldTops[p - 1]).coerceAtLeast(1f)
            super.onSizeChanged(w, h, oldw, oldh)
            stripWidth = -1
            ensureStrip()
            scrollY = (stripTops[p - 1] + frac * (stripTops[p] - stripTops[p - 1])).coerceIn(0f, max(0f, stripHeight() - height))
        } else {
            super.onSizeChanged(w, h, oldw, oldh)
            stripWidth = -1
            if (continuous) scrollToPage(model.page)
        }
        detail = null
        sizeCache()
        prefetchNeighbours()
        guardEdges()
    }

    override fun onDraw(canvas: Canvas) {
        if (width == 0) return
        canvas.save()
        canvas.clipRect(0, 0, width, height)
        drawContent(canvas)
        canvas.restore()
    }

    private fun drawContent(canvas: Canvas) {
        val pages = visiblePages()
        updateWanted(pages)
        for (p in pages) {
            val r = pageRect(p)
            canvas.drawRect(r, shadowPaint)
            val b = fitBitmap(p)
            if (b != null) canvas.drawBitmap(b, null, r, bitmapPaint) else canvas.drawRect(r, pagePaint)
            val d = detail
            val dr = detailRect
            if (d != null && dr != null && detailPage == p && zoom > 1.05f && d.first.startsWith("$p|${r.left.roundToInt()}|${r.top.roundToInt()}|")) {
                canvas.drawBitmap(d.second, null, dr, bitmapPaint)
            }
            drawOverlays(canvas, p, r)
        }
        if (!continuous) drawRibbon(canvas, pageRect(shownPage))
        hover?.let { (x, y) ->
            hoverPaint.color = if (model.tool == ReaderTool.MANO) 0x66000000 else if (button.pressed && model.tool == ReaderTool.MARCADOR) 0x99B3261E.toInt() else hexArgb(model.color.highlightHex, 0xCC)
            canvas.drawCircle(x, y, 5 * density, hoverPaint)
        }
        if (!ink.frontBuffered) (gesture as? Gesture.Marker)?.let { g ->
            canvas.save()
            canvas.concat(pageMatrix(g.page))
            WetInk.draw(canvas, g.stroke.wet.frame(null, fitScale(g.page) * zoom))
            canvas.restore()
        }
    }

    private val hoverPaint = Paint(Paint.ANTI_ALIAS_FLAG)

    /** Page points → view pixels. */
    fun pageMatrix(p: Int): Matrix {
        val r = pageRect(p)
        val (pw, _) = pageSize(p)
        val s = r.width() / pw
        return Matrix().apply { setScale(s, s); postTranslate(r.left, r.top) }
    }

    fun toPage(p: Int, x: Float, y: Float): Pair<Double, Double> {
        val r = pageRect(p)
        val (pw, _) = pageSize(p)
        val s = r.width() / pw
        return ((x - r.left) / s).toDouble() to ((y - r.top) / s).toDouble()
    }

    private fun pageAt(x: Float, y: Float): Int? = visiblePages().firstOrNull { pageRect(it).contains(x, y) }

    // MARK: Overlays

    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    private val pendingInk = ArrayList<Pair<Int, Path>>()
    private var pendingInkColor = 0

    private fun drawOverlays(canvas: Canvas, p: Int, r: RectF) {
        canvas.save()
        canvas.clipRect(r)
        canvas.concat(pageMatrix(p))
        // Highlights and marker strokes: multiplied onto the page (45 %); on dark pages normal at 35 % (D24).
        val multiply = if (darkPages) null else BlendMode.MULTIPLY
        fill.blendMode = multiply
        for (h in model.highlights) {
            val a = h.anchor
            if (a.pdfPage != p) continue
            fill.color = hexArgb(h.color.highlightHex, if (darkPages) 89 else 115)
            when (a) {
                is HighlightAnchor.PdfText -> for (q in a.quads) canvas.drawPath(Exports.quadPath(q), fill)
                is HighlightAnchor.PdfRect -> if (a.rect.size == 4) canvas.drawRect(a.rect[0].toFloat(), a.rect[1].toFloat(), (a.rect[0] + a.rect[2]).toFloat(), (a.rect[1] + a.rect[3]).toFloat(), fill)
                else -> {}
            }
            if (h.note.isNotEmpty() && a is HighlightAnchor.PdfText) a.quads.lastOrNull()?.let { q ->
                fill.blendMode = null
                fill.color = hexArgb(h.color.highlightHex)
                canvas.drawCircle(max(q[2], q[4]).toFloat() + 3f, min(q[5], q[7]).toFloat(), 2.5f, fill)
                fill.blendMode = multiply
            }
        }
        for (m in model.markers) {
            if (m.page != p) continue
            val c = m.outline.paint.color
            fill.color = ((c.a * m.outline.paint.opacity).roundToInt().coerceIn(0, 255) shl 24) or (c.r shl 16) or (c.g shl 8) or c.b
            for (path in m.outline.paths) canvas.drawPath(markerPath(path), fill)
        }
        fill.color = pendingInkColor
        for ((pp, path) in pendingInk) if (pp == p) canvas.drawPath(path, fill)
        fill.blendMode = null
        // Search hits: yellow-orange outline + 25 % fill; the current one stronger.
        model.hits.forEachIndexed { i, h ->
            if (h.unit != p) return@forEachIndexed
            val current = i == model.hitIndex
            fill.color = if (current) 0x66FF9500 else 0x40FFB020
            stroke.color = 0xFFFF9500.toInt()
            stroke.strokeWidth = if (current) 2f else 1f
            for (q in h.quads) {
                val path = Exports.quadPath(q)
                canvas.drawPath(path, fill)
                canvas.drawPath(path, stroke)
            }
        }
        // Sticky icons (22 pt).
        for (s in model.stickies) {
            val o = s.anchor.objectValue ?: continue
            if (o["page"]?.intValue != p) continue
            Exports.drawStickyIcon(canvas, (o["x"]?.doubleValue ?: 0.0).toFloat(), (o["y"]?.doubleValue ?: 0.0).toFloat(), 22f, s.color)
        }
        // Selection preview.
        (gesture as? Gesture.Select)?.let { g ->
            if (g.page == p) {
                fill.blendMode = BlendMode.MULTIPLY
                fill.color = hexArgb(model.color.highlightHex, 140)
                for (q in g.quads) canvas.drawPath(Exports.quadPath(q), fill)
                g.rect?.let { canvas.drawRect(it, fill) }
                fill.blendMode = null
            }
        }
        canvas.restore()
    }

    private val markerPaths = java.util.IdentityHashMap<dev.libreta.core.VectorPath, Path>()

    private fun markerPath(p: dev.libreta.core.VectorPath): Path = markerPaths.getOrPut(p) { DisplayListPainter.path(p) }

    private val ribbonPaint = Paint(Paint.ANTI_ALIAS_FLAG)

    private fun drawRibbon(canvas: Canvas, r: RectF) {
        val on = model.bookmarked
        val w = 18 * density
        val h = 26 * density
        val x = r.right - 22 * density - w / 2
        val y = max(r.top, 0f)
        val path = Path().apply { moveTo(x, y); lineTo(x + w, y); lineTo(x + w, y + h); lineTo(x + w / 2, y + h - 7 * density); lineTo(x, y + h); close() }
        if (on) {
            ribbonPaint.style = Paint.Style.FILL
            ribbonPaint.color = 0xFF2B59C3.toInt()
            canvas.drawPath(path, ribbonPaint)
        } else if (model.tool != ReaderTool.MANO || hover != null) {
            ribbonPaint.style = Paint.Style.STROKE
            ribbonPaint.strokeWidth = 1.5f * density
            ribbonPaint.color = 0x55000000
            canvas.drawPath(path, ribbonPaint)
        }
    }

    // MARK: Text of pages (selection)

    private val texts = HashMap<Int, PositionedText>()

    private fun prefetchText(p: Int) {
        for (q in listOf(p, p + 1, p - 1)) {
            if (q !in 1..pageCount || texts.containsKey(q)) continue
            model.scope.launch {
                model.positioned(q)?.let { texts[q] = it }
                // The page's links too, so the first tap on one follows it.
                model.linksNow(q)
            }
        }
    }

    // MARK: Input

    private sealed class Gesture {
        class Select(val page: Int, val text: PositionedText?, val from: Pair<Double, Double>) : Gesture() {
            var range: IntRange? = null
            var quads: List<List<Double>> = emptyList()
            var rect: RectF? = null
        }
        class Marker(val page: Int, val stroke: InkCapture.Stroke) : Gesture()
        class Erase(val page: Int, val path: ArrayList<Pair<Double, Double>>) : Gesture()
        class Sticky(val page: Int, val x: Float, val y: Float) : Gesture()
        /** Moving a sticky icon with the pen (any tool but Mano). */
        class MoveSticky(val note: StickyNote, val page: Int) : Gesture() { var to: Pair<Double, Double>? = null }
        /** Navigation by every pointer (fingers; the pen under Mano). */
        object Navigate : Gesture()
        /** Navigation by the pen alone while a palm or finger also rests on the page. */
        object PenNavigate : Gesture()
        /** A palm, or a finger near the pen: nothing happens until it lifts (D28). */
        object Ignore : Gesture()
    }

    private var gesture: Gesture? = null
    /** The pointer id of the pen doing a tool gesture (or navigating alone). */
    private var penId = -1
    private var hover: Pair<Float, Float>? = null

    private fun isPen(e: MotionEvent, i: Int = 0): Boolean = PalmPolicy.isPen(e.getToolType(i))

    private fun penIndex(e: MotionEvent): Int = (0 until e.pointerCount).firstOrNull { isPen(e, it) } ?: -1

    /** The eraser end, the side button or «Borrador» erase marker strokes — in Marcador libre only. */
    private fun erasing(e: MotionEvent, i: Int): Boolean = model.tool == ReaderTool.MARCADOR &&
        (e.getToolType(i) == MotionEvent.TOOL_TYPE_ERASER || model.eraser || (e.buttonState and PenButton.STYLUS_BUTTONS) != 0)

    override fun onGenericMotionEvent(e: MotionEvent): Boolean {
        val pen = isPen(e)
        if (pen) button.generic(e.actionMasked, e.actionButton, e.buttonState)
        when (e.actionMasked) {
            MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE -> if (PalmPolicy.hoverIsPen(e.getToolType(0))) {
                hover = e.x to e.y
                palm.penHovering = true
                penInRange = true
                guardEdges(e.y)
                invalidate()
            }
            MotionEvent.ACTION_HOVER_EXIT -> { hover = null; palm.penHovering = false; penInRange = false; guardEdges(); invalidate() }
            MotionEvent.ACTION_SCROLL -> {
                val v = e.getAxisValue(MotionEvent.AXIS_VSCROLL)
                if (continuous) scrollBy(-v * 64 * density) else if (v < 0) turn(1) else if (v > 0) turn(-1)
                return true
            }
        }
        return super.onGenericMotionEvent(e)
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        val action = e.actionMasked
        val idx = e.actionIndex
        for (k in 0 until e.pointerCount) lastToolTypes[e.getPointerId(k)] = e.getToolType(k)
        if (action == MotionEvent.ACTION_DOWN) {
            hover = null
            parent?.requestDisallowInterceptTouchEvent(true)
            penId = -1
            gesture = startGesture(e, 0)
        } else if (action == MotionEvent.ACTION_POINTER_DOWN && !isPen(e, idx) && fingerTool()) {
            // D29: a second finger turns a one-finger tool gesture into two-finger navigation (pan, pinch, swipe).
            cancelTool()
            val d = MotionEvent.obtain(e.downTime, e.eventTime, MotionEvent.ACTION_DOWN, e.getX(0), e.getY(0), e.metaState)
            navigate(d)
            d.recycle()
            gesture = Gesture.Navigate
        } else if (action == MotionEvent.ACTION_POINTER_DOWN && isPen(e, idx) && penId < 0) {
            // The pen lands while a finger or palm already rests: the finger's navigation stops, the pen takes over.
            when (gesture) {
                null, Gesture.Navigate, Gesture.Ignore -> {
                    if (gesture == Gesture.Navigate) cancelNavigation(e)
                    gesture = startGesture(e, idx)
                }
                else -> {}
            }
        }
        // A tool gesture by the pen gets every sample as it arrives, not batched to the next frame (as Libreta).
        if ((action == MotionEvent.ACTION_DOWN || action == MotionEvent.ACTION_POINTER_DOWN) && penId >= 0 && isToolGesture(gesture)) {
            requestUnbufferedDispatch(e)
        }
        // The pen's button and lift (palm grace period).
        val pi = if (penId >= 0) e.findPointerIndex(penId) else penIndex(e)
        if (pi >= 0) {
            val penAction = when {
                action == MotionEvent.ACTION_POINTER_UP && idx == pi -> MotionEvent.ACTION_UP
                action == MotionEvent.ACTION_POINTER_DOWN && idx == pi -> MotionEvent.ACTION_DOWN
                action == MotionEvent.ACTION_POINTER_UP || action == MotionEvent.ACTION_POINTER_DOWN -> MotionEvent.ACTION_MOVE
                else -> action
            }
            button.touch(penAction, e.buttonState)
            if (penAction == MotionEvent.ACTION_DOWN || penAction == MotionEvent.ACTION_MOVE) guardEdges(e.getY(pi))
            if (penAction == MotionEvent.ACTION_DOWN) palm.penDown()
            if (penAction == MotionEvent.ACTION_UP || penAction == MotionEvent.ACTION_CANCEL) palm.penUp(e.eventTime)
        }
        when (val g = gesture) {
            null, Gesture.Navigate -> {
                if (e.pointerCount > 1 && g == null) gesture = Gesture.Navigate
                navigate(e)
                if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) gesture = null
            }
            Gesture.Ignore -> if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) gesture = null
            Gesture.PenNavigate -> {
                val k = e.findPointerIndex(penId)
                val ended = action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL ||
                    (action == MotionEvent.ACTION_POINTER_UP && idx == k)
                if (k >= 0) {
                    val a = if (ended) (if (action == MotionEvent.ACTION_CANCEL) MotionEvent.ACTION_CANCEL else MotionEvent.ACTION_UP) else if (penStarted) MotionEvent.ACTION_MOVE else MotionEvent.ACTION_DOWN
                    penStarted = true
                    val one = PalmPolicy.single(e, k, a)
                    navigate(one)
                    one.recycle()
                }
                if (ended) { gesture = if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) null else Gesture.Ignore; penId = -1; penStarted = false }
            }
            else -> {
                // A tool gesture follows the pen pointer only: a resting palm or finger never cancels it (D28).
                val k = e.findPointerIndex(penId)
                if (action == MotionEvent.ACTION_CANCEL || k < 0) { cancelTool(); return true }
                when {
                    action == MotionEvent.ACTION_MOVE -> moveTool(g, e, k)
                    action == MotionEvent.ACTION_UP || (action == MotionEvent.ACTION_POINTER_UP && idx == k) -> {
                        endTool(g, e, k)
                        gesture = if (action == MotionEvent.ACTION_UP) null else Gesture.Ignore
                        penId = -1
                    }
                }
                // Front-buffered marker ink draws itself; the page is redrawn only when the stroke ends.
                if (!(g is Gesture.Marker && ink.frontBuffered && action == MotionEvent.ACTION_MOVE)) invalidate()
            }
        }
        return true
    }

    private var penStarted = false

    private fun isToolGesture(g: Gesture?): Boolean = g is Gesture.Marker || g is Gesture.Erase || g is Gesture.Select || g is Gesture.Sticky || g is Gesture.MoveSticky

    /** The current tool gesture is done by a finger («Anotar con el dedo», D29). */
    private fun fingerTool(): Boolean {
        val g = gesture ?: return false
        if (g == Gesture.Navigate || g == Gesture.Ignore || g == Gesture.PenNavigate || penId < 0) return false
        return !PalmPolicy.isPen(toolTypeOf(penId))
    }

    private var lastToolTypes = HashMap<Int, Int>()

    private fun toolTypeOf(id: Int): Int = lastToolTypes[id] ?: MotionEvent.TOOL_TYPE_UNKNOWN

    /** Device settings read at each sync (Ajustes → Lectura). */
    private var fingerAnnotates = ReadingSettings.fingerAnnotates
    private var darkPages = false

    /** Stops a finger navigation that a landing pen interrupts (the slide settles back). */
    private fun cancelNavigation(e: MotionEvent) {
        val c = MotionEvent.obtain(e).apply { action = MotionEvent.ACTION_CANCEL }
        scaleDetector.onTouchEvent(c)
        gestureDetector.onTouchEvent(c)
        c.recycle()
        if (swiping) { settleSlide(0, 0f); swiping = false }
    }

    /** What a press of pointer `i` starts: a tool gesture (pen or mouse with a tool other than Mano), else navigation. */
    private fun startGesture(e: MotionEvent, i: Int): Gesture? {
        val x = e.getX(i)
        val y = e.getY(i)
        if (!isPen(e, i)) {
            val (t, major, canceled) = PalmPolicy.of(e, i)
            if (palm.ignoreFinger(e.eventTime, t, major, canceled)) return Gesture.Ignore
            // D29 «Anotar con el dedo»: one finger uses the tool (Mano still navigates); a second finger navigates.
            if (!(i == 0 && fingerAnnotates && model.tool != ReaderTool.MANO && settle == null && pageAt(x, y) != null)) {
                return if (i > 0) Gesture.Ignore else null
            }
        }
        penId = e.getPointerId(i)
        if (settle != null) return if (i > 0) Gesture.PenNavigate.also { penStarted = false } else null
        val page = pageAt(x, y)
        // Under Mano the pen navigates and taps open what they touch; it never creates or moves anything.
        if (page == null || model.tool == ReaderTool.MANO) {
            return if (i > 0) Gesture.PenNavigate.also { penStarted = false } else null
        }
        val (px, py) = toPage(page, x, y)
        // A pen press on a sticky icon with a tool: a tap opens it, a drag moves it.
        stickyAt(page, px, py)?.let { return Gesture.MoveSticky(it, page) }
        if (erasing(e, i)) return Gesture.Erase(page, arrayListOf(px to py))
        return when (model.tool) {
            ReaderTool.MANO -> null
            ReaderTool.RESALTAR -> {
                prefetchText(page)
                // On a highlight: a tap opens its menu (through navigation's tap).
                if (highlightAt(page, px, py) != null) (if (i > 0) Gesture.PenNavigate.also { penStarted = false } else null)
                else Gesture.Select(page, texts[page], px to py)
            }
            ReaderTool.MARCADOR -> {
                ink.record(e)
                val m = pageMatrix(page)
                val s = ink.Stroke(
                    InkTool.HIGHLIGHTER, model.color.highlightHex, model.markerWidth, e.getPointerId(i), e.downTime,
                    e.getToolType(i) == MotionEvent.TOOL_TYPE_STYLUS, { vx, vy -> toPage(page, vx, vy) }, m, fitScale(page) * zoom,
                )
                val g = Gesture.Marker(page, s)
                s.add(e)
                g
            }
            ReaderTool.NOTA -> Gesture.Sticky(page, x, y)
        }
    }

    private fun moveTool(g: Gesture, e: MotionEvent, k: Int) {
        val ex = e.getX(k)
        val ey = e.getY(k)
        when (g) {
            is Gesture.Select -> {
                val (x, y) = toPage(g.page, ex, ey)
                val t = g.text ?: texts[g.page]
                if (t != null && !t.isEmpty) {
                    val r = TextSelection.range(t, g.from.first, g.from.second, x, y)
                    g.range = r
                    g.quads = if (r != null) TextSelection.lineQuads(t, r.first, r.last + 1) else emptyList()
                } else if (t != null || model.textError != null) {
                    // A page without text (scanned), or a book whose text cannot be read here: a rectangle.
                    g.rect = RectF(min(g.from.first, x).toFloat(), min(g.from.second, y).toFloat(), max(g.from.first, x).toFloat(), max(g.from.second, y).toFloat())
                }
            }
            is Gesture.Marker -> { ink.record(e); g.stroke.add(e) }
            is Gesture.Erase -> {
                for (h in 0 until e.historySize) g.path += toPage(g.page, e.getHistoricalX(k, h), e.getHistoricalY(k, h))
                g.path += toPage(g.page, ex, ey)
            }
            is Gesture.MoveSticky -> g.to = toPage(g.page, ex, ey)
            else -> {}
        }
    }

    private fun endTool(g: Gesture, e: MotionEvent, k: Int) {
        val ex = e.getX(k)
        val ey = e.getY(k)
        when (g) {
            is Gesture.Select -> {
                moveTool(g, e, k)
                val t = g.text ?: texts[g.page]
                val r = g.range
                val rect = g.rect
                if (t != null && !t.isEmpty && r != null) model.highlightRange(g.page, r, t)
                else if (t == null && model.textError == null) {
                    // The page's text is not there yet: say so instead of storing a rectangle over text.
                    model.message = "El texto de la página todavía se está leyendo; probá de nuevo en un momento"
                } else if (rect != null && rect.width() > 4 && rect.height() > 4) {
                    model.highlightRect(g.page, listOf(rect.left.toDouble(), rect.top.toDouble(), rect.width().toDouble(), rect.height().toDouble()))
                } else tapAt(ex, ey)
            }
            is Gesture.Marker -> {
                val pts = g.stroke.finish(e)
                if (g.stroke.travel < touchSlop / 2 && pts.size < 3) {
                    ink.cancel()
                    tapAt(ex, ey)
                    return
                }
                val o = dev.libreta.core.InkGeometry.outline(pts, dev.lecturas.core.Annotations.markerStyle(model.color, model.markerWidth), 0)
                val c = o.paint.color
                pendingInkColor = ((c.a * o.paint.opacity).roundToInt().coerceIn(0, 255) shl 24) or (c.r shl 16) or (c.g shl 8) or c.b
                val path = Path()
                for (vp in o.paths) path.addPath(DisplayListPainter.path(vp))
                pendingInk += g.page to path
                invalidate()
                ink.cancelAfterCommit()
                model.addMarker(g.page, pts)
            }
            is Gesture.Erase -> model.eraseMarkers(g.page, g.path)
            is Gesture.Sticky -> {
                if (hypot(ex - g.x, ey - g.y) > touchSlop) return
                val (x, y) = toPage(g.page, ex, ey)
                model.addSticky(g.page, x, y)
            }
            is Gesture.MoveSticky -> {
                val to = g.to
                val o = g.note.anchor.objectValue
                val ox = o?.get("x")?.doubleValue ?: 0.0
                val oy = o?.get("y")?.doubleValue ?: 0.0
                if (to == null || hypot(to.first - ox, to.second - oy) * fitScale(g.page) * zoom < touchSlop) onStickyTap(g.note.id)
                else model.moveSticky(g.note.id, to.first, to.second)
            }
            else -> {}
        }
    }

    private fun cancelTool() {
        if (gesture is Gesture.Marker) ink.cancel()
        gesture = null
        penId = -1
        invalidate()
    }

    private fun stickyAt(page: Int, x: Double, y: Double): StickyNote? = model.stickies.lastOrNull { s ->
        val o = s.anchor.objectValue ?: return@lastOrNull false
        o["page"]?.intValue == page && abs((o["x"]?.doubleValue ?: -99.0) - x) <= 14 && abs((o["y"]?.doubleValue ?: -99.0) - y) <= 14
    }

    private fun highlightAt(page: Int, x: Double, y: Double): String? = model.highlights.lastOrNull { h ->
        when (val a = h.anchor) {
            is HighlightAnchor.PdfText -> a.page == page && a.quads.any { q ->
                val xs = listOf(q[0], q[2], q[4], q[6]); val ys = listOf(q[1], q[3], q[5], q[7])
                x >= xs.min() - 2 && x <= xs.max() + 2 && y >= ys.min() - 2 && y <= ys.max() + 2
            }
            is HighlightAnchor.PdfRect -> a.page == page && a.rect.size == 4 && x >= a.rect[0] && x <= a.rect[0] + a.rect[2] && y >= a.rect[1] && y <= a.rect[1] + a.rect[3]
            else -> false
        }
    }?.id

    /** The book's own link under a point (A5 rects: displayed page space, top-left origin), with 4 pt of slack. */
    private fun linkAt(page: Int, x: Double, y: Double): dev.lecturas.core.ReaderLink? = model.linksNow(page).lastOrNull { l ->
        val r = l.rect
        r.size == 4 && x >= r[0] - 4 && x <= r[0] + r[2] + 4 && y >= r[1] - 4 && y <= r[1] + r[3] + 4
    }

    /**
     * A tap (finger, or pen under Mano): sticky → open; highlight → menu; the book's links (internal GoTo jumps; an
     * external URL is shown, never opened); the bookmark ribbon; side zones turn; centre toggles chrome.
     */
    private fun tapAt(x: Float, y: Float) {
        val page = pageAt(x, y)
        if (page != null) {
            val (px, py) = toPage(page, x, y)
            stickyAt(page, px, py)?.let { onStickyTap(it.id); return }
            highlightAt(page, px, py)?.let { onHighlightTap(it); return }
            val rr = pageRect(page)
            if (x > rr.right - 44 * density && y < rr.top + 44 * density && !continuous) { model.toggleBookmark(); return }
            linkAt(page, px, py)?.let { l ->
                when (val t = l.target) {
                    is dev.lecturas.core.ReaderLink.Target.Page -> model.jumpTo(dev.lecturas.core.Locator.Pdf(t.page, t.y))
                    is dev.lecturas.core.ReaderLink.Target.Uri -> onExternalLink(t.uri)
                    dev.lecturas.core.ReaderLink.Target.Unsupported -> model.message = "Este enlace no se puede seguir"
                }
                return
            }
        }
        if (!continuous && zoom <= 1.01f) {
            if (x < width * 0.18f) { turn(-1); return }
            if (x > width * 0.82f) { turn(1); return }
        }
        onToggleChrome()
    }

    // MARK: Navigation gestures

    private val scaleDetector = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(d: ScaleGestureDetector): Boolean {
            zoomBy(d.scaleFactor, d.focusX, d.focusY)
            return true
        }
    })

    private var dragging = false
    private var swiping = false

    private val gestureDetector = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(e: MotionEvent): Boolean {
            dragging = false
            swiping = false
            // A finger landing on a settling page catches it where it is (a quick series of swipes never drops one).
            catchSettle()
            return true
        }

        override fun onSingleTapConfirmed(e: MotionEvent): Boolean {
            tapAt(e.x, e.y)
            return true
        }

        override fun onDoubleTap(e: MotionEvent): Boolean {
            if (zoom > 1.05f) animateZoom(1f, e.x, e.y) else animateZoom(2f, e.x, e.y)
            return true
        }

        override fun onScroll(e1: MotionEvent?, e2: MotionEvent, dx: Float, dy: Float): Boolean {
            if (scaleDetector.isInProgress) return true
            dragging = true
            if (continuous) {
                scrollBy(dy)
                panBy(-dx, 0f)
            } else {
                val r = pageRect(shownPage)
                val canPanX = r.width() > width + 1
                val atEdge = (dx < 0 && r.left >= -1f) || (dx > 0 && r.right <= width + 1f)
                if (!swiping && (!canPanX || atEdge) && abs(dx) > abs(dy)) { swiping = true; rawSlide = slide }
                if (swiping) {
                    // The page follows the finger; past the first or last page it rubber-bands.
                    rawSlide -= dx
                    slide = when {
                        shownPage <= 1 && rawSlide > 0 -> PageTurn.rubber(rawSlide, width.toFloat())
                        shownPage >= pageCount && rawSlide < 0 -> PageTurn.rubber(rawSlide, width.toFloat())
                        else -> rawSlide.coerceIn(-width.toFloat(), width.toFloat())
                    }
                } else panBy(-dx, -dy)
            }
            invalidate()
            return true
        }

        override fun onFling(e1: MotionEvent?, e2: MotionEvent, vx: Float, vy: Float): Boolean {
            // Paged swipes settle in navigate() with the release velocity (PageTurn).
            if (continuous) fling(vy)
            return false
        }
    })

    private fun navigate(e: MotionEvent) {
        if (e.actionMasked == MotionEvent.ACTION_DOWN) velocity.reset()
        if (e.actionMasked != MotionEvent.ACTION_UP) velocity.add(e)
        scaleDetector.onTouchEvent(e)
        gestureDetector.onTouchEvent(e)
        if (e.actionMasked == MotionEvent.ACTION_UP || e.actionMasked == MotionEvent.ACTION_CANCEL) {
            if (!continuous && swiping) {
                // ≥ 40 dp, or a flick > 300 dp/s in the drag's direction, turns; the spring starts at the finger's speed.
                val vx = if (e.actionMasked == MotionEvent.ACTION_UP) velocity.velocity(e.eventTime).coerceIn(-12_000 * density, 12_000 * density) else 0f
                val dir = PageTurn.direction(slide, vx, density, shownPage > 1, shownPage < pageCount)
                settleSlide(dir, vx)
                swiping = false
            } else if (!continuous && slide != 0f && settle == null) {
                // A caught page that was not dragged on goes back into place.
                settleSlide(0, 0f)
            }
            scheduleDetail()
        }
    }

    /** Stops a settling page where it is; a turn that was under way counts as done (its page becomes the shown one). */
    private fun catchSettle() {
        val s = settle ?: return
        s.cancel()
        settle = null
        val d = settleDir
        if (d != 0) {
            val keep = slide + d * width.toFloat()
            finishTurn(d)
            slide = keep
        }
        rawSlide = slide
    }

    /** Turns `dir` pages with the 200 ms slide (paged) or scrolls a page (continuous). */
    fun turn(dir: Int) {
        if (continuous) {
            val p = (model.page + dir).coerceIn(1, pageCount)
            scrollToPage(p)
            model.shown(p)
            return
        }
        // A turn while the last one settles chains from where the page is (key repeat, quick taps).
        catchSettle()
        if ((dir > 0 && shownPage >= pageCount) || (dir < 0 && shownPage <= 1)) { if (slide != 0f) settleSlide(0, 0f); return }
        settleSlide(dir, 0f)
    }

    /** Settles the slide to page `dir0` (−1, 0, +1) with a spring that starts at `v` px/s (the finger's release speed). */
    private fun settleSlide(dir0: Int, v: Float) {
        val dir = if ((dir0 > 0 && shownPage >= pageCount) || (dir0 < 0 && shownPage <= 1)) 0 else dir0
        val target = -dir * width.toFloat()
        settle?.cancel()
        settleDir = dir
        if (slide == target && dir == 0) { settle = null; invalidate(); return }
        val d = SpringDriver(slide, v, target, if (dir == 0) PageTurn.BACK else PageTurn.TURN, { slide = it; invalidate() }) {
            settle = null
            finishTurn(dir)
            invalidate()
        }
        settle = d
        d.start()
    }

    /** The slide has reached page `dir` (−1, 0, +1): it becomes the shown page. */
    private fun finishTurn(dir: Int) {
        slide = 0f
        rawSlide = 0f
        settleDir = 0
        if (dir == 0) return
        shownPage += dir
        zoom = 1f; panX = 0f; panY = 0f; detail = null
        model.goTo(shownPage)
        prefetchText(shownPage)
        prefetchNeighbours()
        announceForAccessibility(ReaderFormat.pageOf(shownPage, pageCount, model.book.pageLabels))
    }

    /** Tests: the paged slide now (px) and whether a settle spring runs. */
    internal val slideForTests: Float get() = slide
    internal val settlingForTests: Boolean get() = settle != null

    private fun scrollBy(dy: Float) {
        scrollY = (scrollY + dy).coerceIn(0f, max(0f, stripHeight() - height))
        reportScrolledPage()
        invalidate()
    }

    private var flingAnim: ValueAnimator? = null

    private fun fling(vy: Float) {
        flingAnim?.cancel()
        val distance = -vy * 0.35f
        val start = scrollY
        flingAnim = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 600
            interpolator = android.view.animation.DecelerateInterpolator(2f)
            addUpdateListener {
                scrollY = (start + distance * (it.animatedValue as Float)).coerceIn(0f, max(0f, stripHeight() - height))
                reportScrolledPage()
                invalidate()
            }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(a: android.animation.Animator) = scheduleDetail()
            })
            start()
        }
    }

    private fun panBy(dx: Float, dy: Float) {
        panX += dx
        panY += dy
        clampPan()
    }

    private fun clampPan() {
        val p = if (continuous) model.page else shownPage
        val (pw, ph) = pageSize(p)
        val s = fitScale(p) * zoom
        val w = pw * s
        val h = ph * s
        val maxX = max(0f, (w - width) / 2 + margin)
        panX = panX.coerceIn(-maxX, maxX)
        if (!continuous) {
            val maxY = max(0f, (h - height) / 2 + margin)
            panY = panY.coerceIn(-maxY, maxY)
        } else panY = 0f
    }

    private fun zoomBy(f: Float, fx: Float, fy: Float) {
        val nz = (zoom * f).coerceIn(1f, 8f)
        val k = nz / zoom
        if (k == 1f) return
        if (continuous) {
            // Keep the strip point under the focus in place.
            val contentY = scrollY + fy
            panX = (panX - (fx - width / 2f)) * k + (fx - width / 2f)
            zoom = nz
            scrollY = (contentY * k - fy).coerceIn(0f, max(0f, stripHeight() - height))
        } else {
            val cx = width / 2f + panX
            val cy = height / 2f + panY
            panX = fx + (cx - fx) * k - width / 2f
            panY = fy + (cy - fy) * k - height / 2f
            zoom = nz
        }
        clampPan()
        detail = null
        invalidate()
    }

    private fun animateZoom(to: Float, fx: Float, fy: Float) {
        val from = zoom
        ValueAnimator.ofFloat(from, to).apply {
            duration = 200
            addUpdateListener { zoomBy((it.animatedValue as Float) / zoom, fx, fy) }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(a: android.animation.Animator) {
                    if (to == 1f) { panX = 0f; panY = 0f }
                    scheduleDetail()
                }
            })
            start()
        }
    }

    // MARK: Keyboard and accessibility

    override fun onKeyDown(keyCode: Int, event: android.view.KeyEvent): Boolean {
        when (keyCode) {
            android.view.KeyEvent.KEYCODE_DPAD_RIGHT, android.view.KeyEvent.KEYCODE_PAGE_DOWN -> { turn(1); return true }
            android.view.KeyEvent.KEYCODE_DPAD_LEFT, android.view.KeyEvent.KEYCODE_PAGE_UP -> { turn(-1); return true }
            android.view.KeyEvent.KEYCODE_SPACE -> { turn(if (event.isShiftPressed) -1 else 1); return true }
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.addAction(AccessibilityNodeInfo.AccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, "Página siguiente"))
        info.addAction(AccessibilityNodeInfo.AccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD, "Página anterior"))
        info.isScrollable = true
    }

    override fun performAccessibilityAction(action: Int, arguments: android.os.Bundle?): Boolean {
        when (action) {
            AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> { turn(1); return true }
            AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> { turn(-1); return true }
        }
        return super.performAccessibilityAction(action, arguments)
    }

    companion object {
        /**
         * D24 «Página oscura»: invert, then rotate the hue 180° (luminance-preserving), so text is light on dark and
         * colours keep their hue.
         */
        val DARK_PAGE: android.graphics.ColorMatrixColorFilter = run {
            val invert = android.graphics.ColorMatrix(floatArrayOf(-1f, 0f, 0f, 0f, 255f, 0f, -1f, 0f, 0f, 255f, 0f, 0f, -1f, 0f, 255f, 0f, 0f, 0f, 1f, 0f))
            val hue = android.graphics.ColorMatrix(floatArrayOf(
                -0.574f, 1.430f, 0.144f, 0f, 0f,
                0.426f, 0.430f, 0.144f, 0f, 0f,
                0.426f, 1.430f, -0.856f, 0f, 0f,
                0f, 0f, 0f, 1f, 0f,
            ))
            hue.preConcat(invert)
            android.graphics.ColorMatrixColorFilter(hue)
        }
    }
}
