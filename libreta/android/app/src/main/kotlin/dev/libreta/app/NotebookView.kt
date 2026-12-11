package dev.libreta.app

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.PointF
import android.graphics.PorterDuff
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.InputDevice
import android.view.MotionEvent
import android.view.SurfaceView
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.OverScroller
import androidx.graphics.lowlatency.CanvasFrontBufferedRenderer
import androidx.input.motionprediction.MotionEventPredictor
import dev.libreta.core.AffineTransform
import dev.libreta.core.DisplayItem
import dev.libreta.core.DisplayListTransform
import dev.libreta.core.ElementContent
import dev.libreta.core.EraserMode
import dev.libreta.core.FittedShape
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkOutline
import dev.libreta.core.InkSmoothing
import dev.libreta.core.InkStabilizer
import dev.libreta.core.InkTool
import dev.libreta.core.Lasso
import dev.libreta.core.LassoFilter
import dev.libreta.core.Page
import dev.libreta.core.PageRenderer
import dev.libreta.core.PaperColor
import dev.libreta.core.Point
import dev.libreta.core.RGBAColor
import dev.libreta.core.Rect
import dev.libreta.core.ShapeFitter
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.TextData
import dev.libreta.core.TextFont
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * The notebook canvas (docs/SPEC.md "Editor", "Input"): pages stacked vertically (16 pt apart), zoom 25–800 % of
 * the fit-width scale, tiles rendered off the main thread, and all pen / finger input.
 *
 * Input: `TOOL_TYPE_STYLUS` draws with the current tool (pressure, tilt, orientation, historical points); the stylus
 * with its primary button held and `TOOL_TYPE_ERASER` erase; fingers pan and zoom (palm rejection) — or draw, while
 * no stylus has been seen and «Dibujar con el dedo» is automatic or on. Wet ink goes to a front-buffered layer
 * ([CanvasFrontBufferedRenderer]) with [MotionEventPredictor] predictions; committed strokes are drawn by this view
 * until the page tiles include them.
 */
@SuppressLint("ViewConstructor")
class NotebookView(context: Context, val model: EditorModel) : FrameLayout(context) {
    interface Listener {
        fun onViewportChanged(zoom: Double) {}
        /** Selection box on screen (view pixels), or null. Also called while it is dragged. */
        fun onSelectionFrame(frame: RectF?, dragging: Boolean) {}
        fun onLongPress(pageId: String, point: Point, screen: PointF) {}
        fun onTextEditing(active: Boolean) {}
        /** Any touch on the canvas begins (the long-press menu is non-modal: it closes and the touch still counts). */
        fun onTouchStart() {}
    }

    var listener: Listener? = null
    private val density = resources.displayMetrics.density
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()
    private val main = Handler(Looper.getMainLooper())

    // MARK: Layout (content coordinates in points: pages stacked and centered on the widest page)

    var zoom = 1.0
        private set
    private var offX = 0.0
    private var offY = 0.0
    private var pageTops = DoubleArray(0)
    private var contentW = 1.0
    private var contentH = 1.0
    private val gap = 16.0
    private val sidePad get() = 12 * density

    /** Device pixels per point. */
    val scale: Double get() = baseScale * zoom
    private val baseScale: Double get() = max(0.05, (width - 2 * sidePad) / contentW)

    private var pagesKey: List<Any> = emptyList()

    fun relayout() {
        val pages = model.state.value.pages
        val key = pages.map { "${it.id}:${it.paper.width}x${it.paper.height}" }
        if (key == pagesKey) return
        pagesKey = key
        contentW = max(1.0, pages.maxOfOrNull { it.paper.width } ?: 595.0)
        pageTops = DoubleArray(pages.size)
        var y = gap
        for ((i, p) in pages.withIndex()) {
            pageTops[i] = y
            y += p.paper.height + gap
        }
        contentH = y
        clampOffsets()
        invalidate()
    }

    private fun pageOrigin(i: Int): Point {
        val p = model.state.value.pages[i]
        return Point((contentW - p.paper.width) / 2, pageTops[i])
    }

    /** Screen rect (view pixels) of page `i`. */
    fun pageScreenRect(i: Int): RectF {
        val p = model.state.value.pages[i]
        val o = pageOrigin(i)
        val s = scale
        val l = (o.x * s - offX).toFloat()
        val t = (o.y * s - offY).toFloat()
        return RectF(l, t, l + (p.paper.width * s).toFloat(), t + (p.paper.height * s).toFloat())
    }

    /** View pixel of a point on a page (tests inject stylus events there). */
    fun pageToScreen(pageId: String, x: Double, y: Double): PointF {
        val i = model.pageIndex(pageId)
        val o = pageOrigin(i)
        return PointF(((o.x + x) * scale - offX).toFloat(), ((o.y + y) * scale - offY).toFloat())
    }

    private data class PageHit(val index: Int, val pageId: String, val point: Point)

    /** The page under a view point (the nearest one in the gaps) and the point in its coordinates. */
    private fun pageAt(sx: Float, sy: Float): PageHit? {
        val pages = model.state.value.pages
        if (pages.isEmpty() || pageTops.size != pages.size) return null
        val cx = (sx + offX) / scale
        val cy = (sy + offY) / scale
        var best = 0
        for (i in pages.indices) {
            if (cy >= pageTops[i] - gap / 2) best = i
        }
        val o = pageOrigin(best)
        return PageHit(best, pages[best].id, Point(cx - o.x, cy - o.y))
    }

    /** Whether a hit lies on its page's paper, or within [PAPER_MARGIN_DP] of it (on screen). */
    private fun onPaper(hit: PageHit): Boolean {
        val page = model.state.value.pages.getOrNull(hit.index) ?: return false
        val m = PAPER_MARGIN_DP * density / scale
        return hit.point.x >= -m && hit.point.y >= -m && hit.point.x <= page.paper.width + m && hit.point.y <= page.paper.height + m
    }

    private fun offPaper(e: MotionEvent, k: Int = 0): Boolean = pageAt(e.getX(k), e.getY(k))?.let { !onPaper(it) } ?: true

    private fun pointOn(pageIndex: Int, sx: Float, sy: Float): Point {
        val o = pageOrigin(pageIndex)
        return Point((sx + offX) / scale - o.x, (sy + offY) / scale - o.y)
    }

    private fun clampOffsets() {
        if (width == 0) return
        val s = scale
        val cw = contentW * s
        offX = if (cw <= width) -(width - cw) / 2 else offX.coerceIn(0.0, cw - width)
        // While a text box is edited the canvas may scroll past the last page (by [editorOverscroll]), so the box and
        // its TeX note can rise above the keyboard's text bar.
        val ch = contentH * s + editorOverscroll
        offY = if (ch <= height) 0.0 else offY.coerceIn(0.0, ch - height)
    }

    fun setZoom(newZoom: Double, focusX: Float = width / 2f, focusY: Float = height / 2f) {
        val z = newZoom.coerceIn(MIN_ZOOM, MAX_ZOOM)
        val s0 = scale
        val cx = (focusX + offX) / s0
        val cy = (focusY + offY) / s0
        zoom = z
        val s1 = scale
        offX = cx * s1 - focusX
        offY = cy * s1 - focusY
        viewportChanged()
    }

    /** «Ajustar a la página»: the current page fits the view. */
    fun fitPage() {
        val page = model.state.value.currentPage ?: return
        val k = min((width - 2 * sidePad) / page.paper.width, (height - 2 * sidePad) / page.paper.height)
        zoom = (k / baseScale).coerceIn(MIN_ZOOM, MAX_ZOOM)
        scrollToPage(model.state.value.currentIndex)
    }

    fun fitWidth() {
        zoom = 1.0
        scrollToPage(model.state.value.currentIndex)
    }

    fun scrollToPage(i: Int) {
        if (i !in pageTops.indices) return
        offY = (pageTops[i] - gap / 2) * scale
        viewportChanged()
    }

    private fun viewportChanged() {
        clampOffsets()
        updateCurrentPage()
        positionEditor()
        listener?.onViewportChanged(zoom)
        reportSelection()
        invalidate()
    }

    private fun updateCurrentPage() {
        val hit = pageAt(width / 2f, height / 3f) ?: return
        model.setCurrentPage(hit.index)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (oldw == 0) {
            relayout()
            clampOffsets()
            scrollToPage(model.state.value.currentIndex)
        } else if (w != oldw) {
            // Rotation, split screen, unfolding: the scale follows the width, so keep the content point under the
            // current-page anchor (center, upper third) where it was — the reading position and the current page stay.
            val oldScale = max(0.05, (oldw - 2 * sidePad) / contentW) * zoom
            val cx = (oldw / 2.0 + offX) / oldScale
            val cy = (oldh / 3.0 + offY) / oldScale
            val s1 = scale
            offX = cx * s1 - w / 2.0
            offY = cy * s1 - h / 3.0
            viewportChanged()
            ensureEditorVisible()
        } else {
            // Height only (keyboard shown or hidden): the top-left content point stays in place.
            clampOffsets()
            ensureEditorVisible()
        }
        updateGestureExclusion(null)
        invalidate()
    }

    // MARK: Children: front-buffered ink surface and the text editor

    private val inkSurface = SurfaceView(context).apply {
        setZOrderOnTop(true)
        holder.setFormat(PixelFormat.TRANSLUCENT)
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private var frontRenderer: CanvasFrontBufferedRenderer<WetFrame>? = null
    private var predictor: MotionEventPredictor? = null

    /** A wet-ink frame and the page → screen matrix it is drawn with. */
    private class WetFrame(val frame: WetInk.Frame, val matrix: Matrix)

    private val frontCallback = object : CanvasFrontBufferedRenderer.Callback<WetFrame> {
        override fun onDrawFrontBufferedLayer(canvas: Canvas, bufferWidth: Int, bufferHeight: Int, param: WetFrame) {
            // Only what changed is cleared and drawn again (the front buffer keeps the rest).
            val clip = param.frame.clip
            if (clip == null) canvas.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR)
            canvas.save()
            canvas.concat(param.matrix)
            if (clip != null) {
                canvas.clipRect(clip)
                canvas.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR)
            }
            WetInk.draw(canvas, param.frame)
            canvas.restore()
        }

        override fun onDrawMultiBufferedLayer(canvas: Canvas, bufferWidth: Int, bufferHeight: Int, params: Collection<WetFrame>) {
            canvas.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR)
        }
    }

    private var editor: EditText? = null
    private val multiplyPaint = DisplayListPainter.layerPaint(dev.libreta.core.BlendMode.MULTIPLY)
    private val normalLayerPaint = DisplayListPainter.layerPaint(dev.libreta.core.BlendMode.NORMAL)

    /** The wet highlighter's layer paint on [page]: the committed highlighter layer's blend (internal: tests). */
    internal fun highlighterPaint(page: Page?): Paint =
        if (page != null && PageRenderer.highlighterBlend(page) == dev.libreta.core.BlendMode.NORMAL) normalLayerPaint else multiplyPaint

    init {
        setWillNotDraw(false)
        isFocusable = true
        isFocusableInTouchMode = true
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        if (LibraryConfig.frontBufferedInk) addView(inkSurface, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        model.onInvalidate = { relayout(); reportSelection(); syncEditor(); invalidate() }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (LibraryConfig.frontBufferedInk) {
            frontRenderer = runCatching { CanvasFrontBufferedRenderer(inkSurface, frontCallback) }.getOrNull()
        }
        predictor = runCatching { MotionEventPredictor.newInstance(this) }.getOrNull()
    }

    /** «Escritura a texto» of this canvas (pending ink, recognition, gestures over typed text). */
    val handwriting = HandwritingSession(model, kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Main)).also { h ->
        h.onRecognizing = { pageId, rect ->
            if (rect == null) recognizingInk.remove(pageId) else recognizingInk[pageId] = rect
            invalidate()
        }
    }
    /** Ink being recognized per page (drawn with a shimmer). */
    private val recognizingInk = HashMap<String, Rect>()
    private val shimmerPaint = Paint(Paint.ANTI_ALIAS_FLAG)

    /** Pages with ink being recognized right now (tests). */
    val recognizingPages: Set<String> get() = recognizingInk.keys

    override fun onDetachedFromWindow() {
        handwriting.flush()
        frontRenderer?.release(true)
        frontRenderer = null
        super.onDetachedFromWindow()
    }

    /** Whether wet ink goes through the front-buffered layer (else this view draws it). */
    val lowLatency: Boolean get() = frontRenderer != null

    // MARK: Drawing

    private val paperShadow = Paint().apply { color = 0x22000000 }
    private val placeholder = Paint()
    private val bitmapPaint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val selectionPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        color = 0xFF2B59C3.toInt()
        strokeWidth = 1.5f * density
        pathEffect = DashPathEffect(floatArrayOf(6 * density, 4 * density), 0f)
    }
    private val handlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
    private val handleStroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        color = 0xFF2B59C3.toInt()
        strokeWidth = 1.5f * density
    }
    private val lassoPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        color = 0xFF2B59C3.toInt()
        strokeWidth = 1.5f * density
        pathEffect = DashPathEffect(floatArrayOf(5 * density, 4 * density), 0f)
    }
    private val cursorPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 1.2f * density }
    /** The area around the pages; follows the theme (a change redraws, e.g. when the night mode switches). */
    var canvasColor: Int = 0xFFE9E6EE.toInt()
        set(value) {
            if (field != value) {
                field = value
                invalidate()
            }
        }

    /** Strokes committed but maybe not in the tiles yet: drawn until every visible tile of their page is current. */
    private class PendingInk(val pageId: String, val outline: InkOutline, var version: Int = Int.MAX_VALUE)
    private val pending = ArrayList<PendingInk>()

    /** Pieces of strokes cut by the eraser gesture so far (precise mode preview). */
    private var erasePieces: List<Pair<String, InkOutline>> = emptyList()

    private val canvasFill = Paint()
    private val tileDraws = ArrayList<Pair<android.graphics.Bitmap, RectF>>()

    /** How many times this view has drawn (tests: a front-buffered pen stroke must not redraw the pages per sample). */
    var drawCount = 0L
        private set

    override fun onDraw(canvas: Canvas) {
        drawCount++
        // Only this view's bounds: `drawColor` fills the whole clip, which Compose does not limit to the view, and
        // would paint over the side rail drawn next to it.
        canvasFill.color = canvasColor
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), canvasFill)
        val state = model.state.value
        if (pageTops.size != state.pages.size) relayout()
        val s = scale
        val bucket = RenderService.bucket(s)
        val bs = RenderService.bucketScale(bucket)
        val f = (s / bs).toFloat()
        val tilesMissing = HashMap<String, Boolean>()
        loadingHint = false
        val near = HashSet<String>()
        for (i in state.pages.indices) {
            val r = pageScreenRect(i)
            if (r.bottom < 0 || r.top > height) continue
            val page = state.pages[i]
            for (k in max(0, i - 1)..min(state.pages.size - 1, i + 1)) near += state.pages[k].id
            canvas.drawRect(r.left + 2 * density, r.top + 3 * density, r.right + 2 * density, r.bottom + 3 * density, paperShadow)
            val scene = model.scene(page.id)
            val version = model.version(page.id)
            // Tiles of the visible part at the current zoom bucket (current ones, else the last of this bucket).
            val visL = max(0f, -r.left) / f
            val visT = max(0f, -r.top) / f
            val visR = (min(width.toFloat(), r.right) - r.left) / f
            val visB = (min(height.toFloat(), r.bottom) - r.top) / f
            val visible = visR > visL && visB > visT
            var missing = false
            var uncovered = !visible
            tileDraws.clear()
            if (visible) {
                for (ty in RenderService.tileRange(visT.toDouble(), visB.toDouble())) {
                    for (tx in RenderService.tileRange(visL.toDouble(), visR.toDouble())) {
                        val key = TileKey(page.id, version, bucket, tx, ty)
                        val tile = model.render.tile(key)
                        val drawn = tile ?: model.render.staleTile(page.id, bucket, tx, ty, version)
                        if (tile == null) {
                            missing = true
                            if (scene != null) model.render.requestTile(key, scene, 1) { invalidate() }
                        }
                        if (drawn != null) {
                            val x = r.left + tx * RenderService.TILE * f
                            val y = r.top + ty * RenderService.TILE * f
                            tileDraws += drawn to RectF(x, y, x + drawn.width * f, y + drawn.height * f)
                        } else {
                            uncovered = true
                        }
                    }
                }
            }
            // Placeholder under missing tiles: the page preview (or its paper color). When the tiles cover the visible
            // page it is not drawn at all (no full-screen overdraw on every frame of a pan or zoom).
            val previewWidth = previewWidth(page.paper.width)
            if (uncovered) {
                val preview = model.render.preview(page.id, version, previewWidth) ?: model.render.stalePreview(page.id, version, previewWidth)
                if (preview != null) canvas.drawBitmap(preview, null, r, bitmapPaint)
                else {
                    // Nothing of this page rendered yet (a cold open of a heavy page): its paper — color, rules, grid —
                    // is drawn at once from the core's geometry, and a thin bar says the ink is on its way (review
                    // round 5: the page stayed blank paper for seconds until every stroke was outlined).
                    placeholder.color = dev.libreta.core.PaperPalette.colors(page.paper.color).paper.argb
                    canvas.drawRect(r, placeholder)
                    drawPaper(canvas, i, page)
                    if (scene == null || scene.elements.isNotEmpty()) {
                        loadingHint = true
                        drawLoadingHint(canvas, r)
                    }
                }
            }
            if (scene != null && model.render.preview(page.id, version, previewWidth) == null) {
                model.render.requestPreview(scene, previewWidth, 5) { invalidate() }
            }
            for ((bmp, dst) in tileDraws) canvas.drawBitmap(bmp, null, dst, bitmapPaint)
            if (!visible) continue
            tilesMissing[page.id] = missing
        }
        // Scenes (and the outlines they share) of pages far from the visible ones are let go; the selection's page
        // keeps its own.
        state.selection?.let { near += it.pageId }
        model.retainScenes(near)
        // Committed strokes the tiles do not show yet.
        pending.removeAll { p -> p.version != Int.MAX_VALUE && tilesMissing[p.pageId] == false && model.version(p.pageId) >= p.version }
        drawComplete = tilesMissing.values.none { it } && pending.isEmpty()
        for ((pageId, group) in pending.groupBy { it.pageId }) {
            val i = model.pageIndex(pageId)
            if (i < 0) continue
            withPage(canvas, i) { drawOutlinesOnPage(it, state.pages[i], group.map { p -> p.outline }) }
        }
        drawOverlays(canvas, state)
        if (loadingHint) postInvalidateOnAnimation()
    }

    /** A page's paper drawn from the core's geometry (placeholder while nothing of the page is rendered). */
    private fun drawPaper(canvas: Canvas, i: Int, page: Page) {
        val ink = model.ink(page.id)
        val r = pageScreenRect(i)
        canvas.save()
        canvas.clipRect(max(0f, r.left), max(0f, r.top), min(width.toFloat(), r.right), min(height.toFloat(), r.bottom))
        withPage(canvas, i) { c ->
            DisplayListPainter.drawItems(c, ink.paper(page), null, PaintContext(null, scale.toFloat(), paths = ink.paths))
        }
        canvas.restore()
    }

    private val loadingPaint = Paint(Paint.ANTI_ALIAS_FLAG)

    /** A thin indeterminate bar along the top of the visible part of a page whose ink is still being rendered. */
    private fun drawLoadingHint(canvas: Canvas, r: RectF) {
        val top = max(0f, r.top)
        val left = max(0f, r.left)
        val right = min(width.toFloat(), r.right)
        val w = right - left
        if (w <= 0) return
        val h = 3 * density
        loadingPaint.color = 0x332B59C3
        canvas.drawRect(left, top, right, top + h, loadingPaint)
        val phase = (SystemClock.uptimeMillis() % 1400L) / 1400f
        val seg = w * 0.3f
        val x = left - seg + (w + seg) * phase
        loadingPaint.color = 0xCC2B59C3.toInt()
        canvas.drawRect(max(left, x), top, min(right, x + seg), top + h, loadingPaint)
    }

    /** Whether the last frame showed the «ink still rendering» bar over a page (tests). */
    var loadingHint = false
        private set

    /** The last frame showed current tiles only (no stale tile, placeholder or pending overlay; tests). */
    var drawComplete = false
        private set

    /** What this view draws (pages, overlays; not the front-buffered wet ink), as a bitmap (tests). Main thread. */
    fun capture(): android.graphics.Bitmap =
        android.graphics.Bitmap.createBitmap(max(1, width), max(1, height), android.graphics.Bitmap.Config.ARGB_8888).also { draw(Canvas(it)) }

    private fun previewWidth(pageWidth: Double): Int {
        val w = pageWidth * baseScale * 0.5
        return (max(128.0, min(1024.0, w)) / 64).roundToInt() * 64
    }

    private inline fun withPage(canvas: Canvas, i: Int, body: (Canvas) -> Unit) {
        val r = pageScreenRect(i)
        canvas.save()
        canvas.translate(r.left, r.top)
        canvas.scale(scale.toFloat(), scale.toFloat())
        body(canvas)
        canvas.restore()
    }

    /**
     * Display items of a page drawn as its tiles draw them (review round 5): «automatic» ink and text resolved for the
     * page's paper (`PageRenderer.onPage`), highlighter fills composited in a layer with the page's blend (normal on
     * dark paper without a background, multiply elsewhere). The selection, the eraser preview and pending strokes go
     * through here; drawn as stored, a highlight vanished on «Negra» while selected and default ink moved between day
     * and night paper was invisible while dragged.
     */
    private fun drawOnPage(c: Canvas, page: Page, highlighter: List<DisplayItem>, content: List<DisplayItem>) {
        val ctx = PaintContext(model.render.assets, scale.toFloat())
        if (highlighter.isNotEmpty()) {
            val blend = PageRenderer.highlighterBlend(page)
            c.saveLayer(null, highlighterPaint(page))
            DisplayListPainter.drawItems(c, highlighter.map { PageRenderer.onPage(it, page.paper.color, blend) }, model.render.assets, ctx)
            c.restore()
        }
        if (content.isNotEmpty()) {
            DisplayListPainter.drawItems(c, content.map { PageRenderer.onPage(it, page.paper.color) }, model.render.assets, ctx)
        }
    }

    private fun drawOutlinesOnPage(c: Canvas, page: Page, outlines: List<InkOutline>) {
        val hl = ArrayList<DisplayItem>()
        val content = ArrayList<DisplayItem>()
        for (o in outlines) {
            val items = o.paths.map { DisplayItem.Fill(it, o.paint) }
            if (o.layer == dev.libreta.core.InkLayer.HIGHLIGHTER) hl += items else content += items
        }
        drawOnPage(c, page, hl, content)
    }

    private fun drawOverlays(canvas: Canvas, state: EditorModel.State) {
        // Eraser preview: the pieces that would remain of cut strokes.
        for ((pageId, pieces) in erasePieces.groupBy({ it.first }, { it.second })) {
            val i = model.pageIndex(pageId)
            if (i >= 0) withPage(canvas, i) { drawOutlinesOnPage(it, state.pages[i], pieces) }
        }
        // Selection: its elements (drawn here, not in the tiles) with the live transform, then the box and handles.
        state.selection?.let { sel ->
            val i = model.pageIndex(sel.pageId)
            if (i >= 0) {
                val t = (gesture as? Gesture.SelectionDrag)?.transform ?: AffineTransform.identity
                val els = model.selectedElements()
                val ink = model.ink(sel.pageId)
                withPage(canvas, i) { c ->
                    val hl = ArrayList<DisplayItem>()
                    val content = ArrayList<DisplayItem>()
                    for (e in els) {
                        // Outlines come from the page's shared ink (not outlined again on every frame of a drag).
                        val (items, isHl) = PageRenderer.items(e) { ink.outline(it) }
                        (if (isHl) hl else content) += if (t == AffineTransform.identity) items else items.map { DisplayListTransform.apply(t, it) }
                    }
                    drawOnPage(c, state.pages[i], hl, content)
                }
                drawSelectionBox(canvas, i, sel.bounds, t)
            }
        }
        // «Escritura a texto»: a soft highlight sweeps over the ink being recognized.
        if (recognizingInk.isNotEmpty()) {
            val phase = (SystemClock.uptimeMillis() % 1200L) / 1200f
            for ((pageId, r) in recognizingInk) {
                val i = model.pageIndex(pageId)
                if (i < 0) continue
                withPage(canvas, i) { c ->
                    val pad = 4f
                    val x0 = r.minX.toFloat() - pad
                    val w = r.w.toFloat() + 2 * pad
                    val cx = x0 + w * phase
                    shimmerPaint.shader = android.graphics.LinearGradient(
                        cx - w * 0.25f, 0f, cx + w * 0.25f, 0f,
                        intArrayOf(0x00FFFFFF, 0x553D7BFD, 0x00FFFFFF), null, android.graphics.Shader.TileMode.CLAMP,
                    )
                    c.drawRoundRect(x0, r.minY.toFloat() - pad, x0 + w, r.maxY.toFloat() + pad, 4f, 4f, shimmerPaint)
                }
            }
            postInvalidateOnAnimation()
        }
        // Wet ink without the front-buffered layer; lasso path; cursors.
        when (val g = gesture) {
            is Gesture.Ink -> if (!g.frontBuffered) {
                val i = model.pageIndex(g.pageId)
                if (i >= 0) withPage(canvas, i) { c ->
                    // A highlighter is composited as when committed (the front buffer cannot): multiplied onto the
                    // page, but normal on dark paper without a background (`PageRenderer.highlighterBlend`).
                    if (g.tool == InkTool.HIGHLIGHTER) c.saveLayer(null, highlighterPaint(model.state.value.pages.getOrNull(i)))
                    WetInk.draw(c, g.wet.frame(null, scale.toFloat()))
                    if (g.tool == InkTool.HIGHLIGHTER) c.restore()
                }
            }
            is Gesture.LassoDraw -> {
                val i = model.pageIndex(g.pageId)
                if (i >= 0 && g.points.size > 1) {
                    val poly = g.polygon()
                    val path = Path()
                    poly.forEachIndexed { k, p ->
                        val sp = pageToScreen(g.pageId, p.x, p.y)
                        if (k == 0) path.moveTo(sp.x, sp.y) else path.lineTo(sp.x, sp.y)
                    }
                    if (g.rect) path.close()
                    canvas.drawPath(path, lassoPaint)
                }
            }
            is Gesture.Erase -> g.last?.let { drawCursor(canvas, it.x, it.y, g.radius * scale, Color.GRAY) }
            else -> {}
        }
        hover?.let { h -> drawCursor(canvas, h.x, h.y, h.radius, h.color) }
    }

    private fun drawCursor(canvas: Canvas, x: Float, y: Float, radius: Double, color: Int) {
        cursorPaint.color = color
        cursorPaint.style = Paint.Style.STROKE
        canvas.drawCircle(x, y, max(2.0, radius).toFloat(), cursorPaint)
        cursorPaint.color = (color and 0x00FFFFFF) or 0x30000000
        cursorPaint.style = Paint.Style.FILL
        canvas.drawCircle(x, y, max(2.0, radius).toFloat(), cursorPaint)
    }

    private fun selectionCorners(i: Int, b: Rect, t: AffineTransform): List<PointF> {
        val pageId = model.state.value.pages[i].id
        return listOf(Point(b.minX, b.minY), Point(b.maxX, b.minY), Point(b.maxX, b.maxY), Point(b.minX, b.maxY))
            .map { t.apply(it) }.map { pageToScreen(pageId, it.x, it.y) }
    }

    private fun drawSelectionBox(canvas: Canvas, i: Int, b: Rect, t: AffineTransform) {
        val c = selectionCorners(i, b, t)
        val path = Path().apply { moveTo(c[0].x, c[0].y); for (k in 1..3) lineTo(c[k].x, c[k].y); close() }
        canvas.drawPath(path, selectionPaint)
        if (gesture is Gesture.SelectionDrag) return
        for (h in handles(i, b)) {
            canvas.drawCircle(h.second.x, h.second.y, 6 * density, handlePaint)
            canvas.drawCircle(h.second.x, h.second.y, 6 * density, handleStroke)
        }
    }

    /** Handles: 0–3 corners (uniform scale), 4–7 edges (one axis), 8 rotate (above the top edge). */
    private fun handles(i: Int, b: Rect): List<Pair<Int, PointF>> {
        val pageId = model.state.value.pages[i].id
        val pts = listOf(
            Point(b.minX, b.minY), Point(b.maxX, b.minY), Point(b.maxX, b.maxY), Point(b.minX, b.maxY),
            Point(b.center.x, b.minY), Point(b.maxX, b.center.y), Point(b.center.x, b.maxY), Point(b.minX, b.center.y),
        ).map { pageToScreen(pageId, it.x, it.y) }
        val top = pts[4]
        return pts.mapIndexed { k, p -> k to p } + (8 to PointF(top.x, top.y - 28 * density))
    }

    private fun reportSelection() {
        val sel = model.state.value.selection
        val i = sel?.let { model.pageIndex(it.pageId) } ?: -1
        if (sel == null || i < 0) {
            listener?.onSelectionFrame(null, false)
            return
        }
        val t = (gesture as? Gesture.SelectionDrag)?.transform ?: AffineTransform.identity
        val c = selectionCorners(i, sel.bounds, t)
        listener?.onSelectionFrame(
            RectF(c.minOf { it.x }, c.minOf { it.y }, c.maxOf { it.x }, c.maxOf { it.y }), gesture is Gesture.SelectionDrag,
        )
    }

    // MARK: Gestures

    private sealed class Gesture {
        class Ink(
            val pageId: String, val pageIndex: Int, val tool: InkTool, val color: String, val width: Double,
            val stabilizer: InkStabilizer, val pointerId: Int, val downTime: Long, val hasPressure: Boolean,
            val frontBuffered: Boolean, val shapesTool: Boolean, val straight: Boolean, val handwriting: Boolean = false,
        ) : Gesture() {
            val raw = ArrayList<StrokePoint>()
            val wet = WetInk(tool, color, width)
            /** «Formas» with a chosen shape: drawn from the first sample to the current one. */
            var shapeKind: dev.libreta.core.ShapeKind? = null
            var snapped: FittedShape? = null
            var predicted: StrokePoint? = null
            val downScreen = PointF()
            var maxTravel = 0f
        }

        class Erase(val pageId: String, val pageIndex: Int, val radius: Double, val mode: EraserMode, val pointerId: Int) : Gesture() {
            val path = ArrayList<Point>()
            var last: PointF? = null
            var lastPreview = 0L
        }

        class LassoDraw(val pageId: String, val pageIndex: Int, val rect: Boolean, val pointerId: Int, val downTime: Long) : Gesture() {
            val points = ArrayList<Point>()
            fun polygon(): List<Point> = if (rect && points.size >= 2) Lasso.rectangle(points.first(), points.last()) else points
        }

        class SelectionDrag(val pageIndex: Int, val handle: Int, val start: Point, val pointerId: Int) : Gesture() {
            var transform: AffineTransform = AffineTransform.identity
            var targetIndex: Int = pageIndex
        }

        /** Text tool / tap on content: decided at the end (tap). */
        class Tap(val pageId: String, val point: Point, val screen: PointF, val downTime: Long, val pointerId: Int, val stylus: Boolean) : Gesture()

        /** Pan / zoom. `hand`: started by «Mano» (any pointer; taps and long presses do nothing). */
        class Navigate(val hand: Boolean = false) : Gesture() {
            val start = HashMap<Int, PointF>()
            var lastFocus: PointF? = null
            var lastSpan = 0f
            var maxPointers = 0
            var moved = false
            /** A palm took part (large contact, `TOOL_TYPE_PALM`, `FLAG_CANCELED`): no tap actions (undo / redo), no fling. */
            var palm = false
            /** Pointers seen as palms: they never pan or zoom (their positions are left out of focus and span). */
            val palmPointers = HashSet<Int>()
            /** The pointers the last focus was measured with (when they change, the focus starts again: no jump). */
            var focusPointers: Set<Int> = emptySet()
            val downTime = SystemClock.uptimeMillis()
            /** The viewport when the gesture began (restored when the system cancels it as a palm). */
            var startOffX = 0.0
            var startOffY = 0.0
            var startZoom = 1.0
        }
    }

    private var gesture: Gesture? = null
    private val scroller = OverScroller(context)
    private var velocity: VelocityTracker? = null
    private var longPress: Runnable? = null
    private var lastTap: Pair<Long, PointF>? = null
    private val holdTicker = object : Runnable {
        override fun run() {
            val g = gesture as? Gesture.Ink ?: return
            checkHold(g, SystemClock.uptimeMillis())
            if (gesture === g && g.snapped == null) main.postDelayed(this, 50)
        }
    }

    private class Hover(val x: Float, val y: Float, val radius: Double, val color: Int)
    private var hover: Hover? = null

    // Palm rejection bookkeeping (CA4): when the pen was last seen (touching or hovering), and whether the current
    // gesture began with the pen.
    private var lastPenAt = 0L
    private var penHovering = false
    private var gestureByPen = false
    private var penCancelledAt = 0L

    /**
     * How long after the pen was last seen a finger may open the long-press menu (a resting palm or pinky between
     * words must not). Tests shorten it.
     */
    var penQuietMs = 2000L

    /** A contact larger than 20 mm is a palm (fingertips are 7–12 mm), like one Android tags `TOOL_TYPE_PALM`. */
    private val palmMajorPx = resources.displayMetrics.xdpi / 25.4f * 20f

    private fun isPalm(e: MotionEvent, k: Int): Boolean =
        e.getToolType(k) == TOOL_TYPE_PALM || e.getTouchMajor(k) > palmMajorPx

    private fun isCanceled(e: MotionEvent): Boolean = (e.flags and MotionEvent.FLAG_CANCELED) != 0

    private fun penRecentlyActive(now: Long, window: Long): Boolean = penHovering || now - lastPenAt < window

    /** Whether a finger touching now may open the long-press menu: no palm, and the pen is away. */
    private fun fingerMayLongPress(e: MotionEvent): Boolean {
        if (!Tools.state.value.stylusSeen) return true
        if (isPalm(e, 0) || isCanceled(e)) return false
        return !penRecentlyActive(e.eventTime, penQuietMs)
    }

    /**
     * Back right after the system took a pen stroke for its edge gesture (gesture navigation): the stroke was cancelled
     * and the notebook stays open. Also while the pen is down.
     */
    fun shouldIgnoreBack(): Boolean {
        val now = SystemClock.uptimeMillis()
        return (gestureByPen && gesture != null) || now - penCancelledAt < 1500
    }

    // System gestures (gesture navigation): the screen edges near the pen are excluded, so a stroke starting at the
    // page's left margin draws instead of going back. Android honors at most 200 dp per edge.
    private var exclusionY = Float.NaN

    private fun updateGestureExclusion(y: Float?) {
        if (width == 0 || height == 0) return
        val cy = y ?: exclusionY.takeIf { !it.isNaN() } ?: (height / 2f)
        if (y != null && !exclusionY.isNaN() && abs(y - exclusionY) < 24 * density) return
        exclusionY = cy
        val band = min(height.toFloat(), 200 * density)
        val top = (cy - band / 2).coerceIn(0f, max(0f, height - band)).roundToInt()
        val bottom = (top + band).roundToInt()
        val edge = (48 * density).roundToInt()
        systemGestureExclusionRects = listOf(
            android.graphics.Rect(0, top, edge, bottom),
            android.graphics.Rect(width - edge, top, width, bottom),
        )
    }

    /** The excluded band (view pixels; tests). */
    val gestureExclusionBand: Pair<Int, Int>? get() = systemGestureExclusionRects.firstOrNull()?.let { it.top to it.bottom }

    private fun isStylus(e: MotionEvent, i: Int = 0): Boolean {
        val t = e.getToolType(i)
        return t == MotionEvent.TOOL_TYPE_STYLUS || t == MotionEvent.TOOL_TYPE_ERASER
    }

    private fun isEraserInput(e: MotionEvent, i: Int = 0): Boolean =
        e.getToolType(i) == MotionEvent.TOOL_TYPE_ERASER ||
            (e.getToolType(i) == MotionEvent.TOOL_TYPE_STYLUS && (e.buttonState and MotionEvent.BUTTON_STYLUS_PRIMARY) != 0)

    private var editorTouch = false

    override fun dispatchTouchEvent(e: MotionEvent): Boolean {
        val ed = editor
        if (e.actionMasked == MotionEvent.ACTION_DOWN) {
            editorTouch = ed != null && e.x >= ed.left && e.x <= ed.right && e.y >= ed.top && e.y <= ed.bottom
        }
        if (editorTouch && ed != null) {
            val copy = MotionEvent.obtain(e)
            copy.offsetLocation(-ed.left.toFloat(), -ed.top.toFloat())
            val handled = ed.dispatchTouchEvent(copy)
            copy.recycle()
            return handled
        }
        return onTouchEvent(e)
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        val settings = Tools.state.value
        for (k in 0 until e.pointerCount) if (isStylus(e, k)) { lastPenAt = e.eventTime; break }
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                scroller.forceFinished(true)
                hover = null
                listener?.onTouchStart()
                gestureByPen = isStylus(e)
                if (isStylus(e)) {
                    Tools.stylusSeen()
                    requestUnbufferedDispatch(e)
                    updateGestureExclusion(e.y)
                }
                if (model.state.value.text != null) {
                    // A touch outside the box ends the editing (keeps the text).
                    finishEditing()
                }
                predictor?.record(e)
                val finger = !isStylus(e) && e.getToolType(0) != MotionEvent.TOOL_TYPE_MOUSE
                gesture = when {
                    // «Mano»: pen, finger and mouse only navigate (the S Pen's side button / eraser end still erase,
                    // as with every tool: a deliberate temporary switch to the eraser).
                    settings.tool == EditorTool.HAND && !isEraserInput(e) -> startNavigate(e, hand = true)
                    // Texto: a finger tap writes too (keyboard first); a drag still navigates.
                    finger && !settings.fingerDraws && settings.tool == EditorTool.TEXT && !isPalm(e, 0) -> startFingerTap(e)
                    finger && !settings.fingerDraws -> startNavigate(e)
                    // A palm never draws, even when fingers do (it never navigates either).
                    finger && (isPalm(e, 0) || isCanceled(e)) -> null
                    // A drawing finger outside the paper pans instead (a pen there does nothing: no off-page ink).
                    finger && settings.tool.inkTool != null && !isEraserInput(e) && offPaper(e) -> startNavigate(e)
                    else -> startTool(e, settings, isEraserInput(e))
                }
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                val g = gesture
                val k = e.actionIndex
                val fingerGesture = g != null && g !is Gesture.Navigate && !isStylus(e, 0)
                if (settings.tool == EditorTool.HAND && !isEraserInput(e, k) && (g == null || g is Gesture.Navigate)) {
                    // «Mano»: whatever lands joins the pan / pinch (a pen and a finger pinch too).
                    if (g is Gesture.Navigate) addNavigatePointers(g, e) else gesture = startNavigate(e, hand = true)
                } else if (isStylus(e, k) && (g == null || g is Gesture.Navigate || fingerGesture)) {
                    // The pen lands while fingers (a resting palm) touch: the pen wins, the fingers are ignored.
                    Tools.stylusSeen()
                    gestureByPen = true
                    lastPenAt = e.eventTime
                    listener?.onTouchStart()
                    cancelPendingLongPress()
                    if (g != null && g !is Gesture.Navigate) cancelToolGesture()
                    requestUnbufferedDispatch(e)
                    gesture = startTool(e, settings, isEraserInput(e, k), k)
                } else if (g != null && g !is Gesture.Navigate && !fingerGesture) {
                    // A palm next to the pen: ignored.
                } else if (fingerGesture) {
                    // A second finger: what looked like finger ink becomes pan / zoom.
                    cancelToolGesture()
                    gesture = startNavigate(e)
                } else if (g is Gesture.Navigate) {
                    addNavigatePointers(g, e)
                }
            }
            MotionEvent.ACTION_MOVE -> {
                predictor?.record(e)
                when (val g = gesture) {
                    is Gesture.Navigate -> navigate(g, e)
                    is Gesture.Ink -> moveInk(g, e)
                    is Gesture.Erase -> moveErase(g, e)
                    is Gesture.LassoDraw -> moveLasso(g, e)
                    is Gesture.SelectionDrag -> moveSelection(g, e)
                    is Gesture.Tap -> {
                        val k = e.findPointerIndex(g.pointerId)
                        if (k >= 0 && hypot(e.getX(k) - g.screen.x, e.getY(k) - g.screen.y) > touchSlop) {
                            cancelPendingLongPress()
                            if (!isStylus(e, k)) {
                                gesture = startNavigate(e)
                            }
                        }
                    }
                    null -> {}
                }
            }
            MotionEvent.ACTION_POINTER_UP -> {
                val lifted = e.getPointerId(e.actionIndex)
                when (val g = gesture) {
                    is Gesture.Navigate -> {
                        g.lastFocus = null
                        g.lastSpan = 0f
                        // Android 13+ marks a contact it rejected as a palm with FLAG_CANCELED on its way up.
                        if (isCanceled(e) || isPalm(e, e.actionIndex)) g.palm = true
                    }
                    // The pen lifts while a palm still touches: the stroke (or erase, lasso, drag) ends now.
                    is Gesture.Ink -> if (g.pointerId == lifted) { endInk(g, e); gesture = null }
                    is Gesture.Erase -> if (g.pointerId == lifted) { endErase(g); gesture = null }
                    is Gesture.LassoDraw -> if (g.pointerId == lifted) { endLasso(g); gesture = null }
                    is Gesture.SelectionDrag -> if (g.pointerId == lifted) { endSelection(g); gesture = null }
                    is Gesture.Tap -> if (g.pointerId == lifted) { endTap(g, e); gesture = null }
                    null -> {}
                }
            }
            MotionEvent.ACTION_UP -> {
                predictor?.record(e)
                when (val g = gesture) {
                    is Gesture.Navigate -> {
                        if (isCanceled(e) || isPalm(e, 0)) g.palm = true
                        endNavigate(g, e)
                    }
                    is Gesture.Ink -> endInk(g, e)
                    is Gesture.Erase -> endErase(g)
                    is Gesture.LassoDraw -> endLasso(g)
                    is Gesture.SelectionDrag -> endSelection(g)
                    is Gesture.Tap -> endTap(g, e)
                    null -> {}
                }
                gesture = null
                cancelPendingLongPress()
            }
            MotionEvent.ACTION_CANCEL -> {
                // The system took the touch (an edge gesture, a palm): a pen stroke is dropped, and a back gesture that
                // follows is ignored (shouldIgnoreBack).
                if (gestureByPen && gesture != null) penCancelledAt = SystemClock.uptimeMillis()
                // A contact the system rejected as a palm after it moved: the page goes back to where it was.
                (gesture as? Gesture.Navigate)?.let { g -> if (isCanceled(e)) restoreViewport(g) }
                cancelToolGesture()
                gesture = null
                cancelPendingLongPress()
            }
        }
        if (e.actionMasked == MotionEvent.ACTION_UP || e.actionMasked == MotionEvent.ACTION_CANCEL) gestureByPen = false
        // While the pen writes through the front buffer this view has nothing new to draw: redrawing the pages on every
        // sample would compete with input on the main thread (the wet ink is not drawn here). Everything else redraws.
        val frontBufferedInk = e.actionMasked == MotionEvent.ACTION_MOVE && (gesture as? Gesture.Ink)?.frontBuffered == true
        if (!frontBufferedInk) invalidate()
        return true
    }

    override fun onHoverEvent(e: MotionEvent): Boolean {
        if (!isStylus(e)) return super.onHoverEvent(e)
        lastPenAt = e.eventTime
        penHovering = e.actionMasked != MotionEvent.ACTION_HOVER_EXIT
        if (penHovering) updateGestureExclusion(e.y)
        when (e.actionMasked) {
            MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE -> {
                val s = Tools.state.value
                val page = pageAt(e.x, e.y)
                val paper = page?.let { model.state.value.pages[it.index].paper.color } ?: PaperColor.WHITE
                val eraser = isEraserInput(e) || s.tool == EditorTool.ERASER
                val ink = s.tool.inkTool
                hover = when {
                    eraser -> Hover(e.x, e.y, s.eraserSize.radius * scale, Color.GRAY)
                    // «Mano» shows no nib.
                    s.tool == EditorTool.HAND -> null
                    ink != null -> Hover(e.x, e.y, s.width(ink) * scale / 2, RGBAColor.parse(s.color(ink, paper))?.argb ?: Color.BLACK)
                    else -> Hover(e.x, e.y, 3.0 * density, 0xFF2B59C3.toInt())
                }
            }
            MotionEvent.ACTION_HOVER_EXIT -> hover = null
        }
        invalidate()
        return true
    }

    override fun onGenericMotionEvent(e: MotionEvent): Boolean {
        if (e.isFromSource(InputDevice.SOURCE_CLASS_POINTER) && e.actionMasked == MotionEvent.ACTION_SCROLL) {
            val v = e.getAxisValue(MotionEvent.AXIS_VSCROLL)
            val h = e.getAxisValue(MotionEvent.AXIS_HSCROLL)
            if ((e.metaState and android.view.KeyEvent.META_CTRL_ON) != 0) {
                setZoom(zoom * (if (v > 0) 1.1 else 1 / 1.1), e.x, e.y)
            } else {
                offY -= v * 64 * density
                offX -= h * 64 * density
                viewportChanged()
            }
            return true
        }
        return super.onGenericMotionEvent(e)
    }

    // Navigation (pan / zoom / fling; finger taps)

    private fun startNavigate(e: MotionEvent, hand: Boolean = false): Gesture.Navigate {
        val g = Gesture.Navigate(hand)
        scroller.forceFinished(true)
        g.startOffX = offX
        g.startOffY = offY
        g.startZoom = zoom
        addNavigatePointers(g, e)
        velocity?.recycle()
        velocity = VelocityTracker.obtain().apply { addMovement(e) }
        if (!hand && e.pointerCount == 1 && e.actionMasked == MotionEvent.ACTION_DOWN && fingerMayLongPress(e)) scheduleLongPress(e.x, e.y)
        return g
    }

    /** Texto with a finger once a pen was seen: a tap that does not move writes (or edits) a box; a drag navigates. */
    private fun startFingerTap(e: MotionEvent): Gesture {
        // Off the paper (the gray around and below the pages) a finger pans: a box there could not be seen or kept.
        val hit = pageAt(e.x, e.y)?.takeIf { onPaper(it) } ?: return startNavigate(e)
        if (e.pointerCount == 1 && fingerMayLongPress(e)) scheduleLongPress(e.x, e.y)
        return Gesture.Tap(hit.pageId, hit.point, PointF(e.x, e.y), e.downTime, e.getPointerId(0), stylus = false)
    }

    private fun addNavigatePointers(g: Gesture.Navigate, e: MotionEvent) {
        for (k in 0 until e.pointerCount) {
            g.start.putIfAbsent(e.getPointerId(k), PointF(e.getX(k), e.getY(k)))
            if (isPalm(e, k)) { g.palm = true; g.palmPointers += e.getPointerId(k) }
        }
        if (isCanceled(e)) g.palm = true
        g.maxPointers = max(g.maxPointers, e.pointerCount)
        g.lastFocus = null
        if (e.pointerCount > 1) cancelPendingLongPress()
    }

    /** Focus and span of the pointers at `indices` (pointer indices of `e`). */
    private fun focusAndSpan(e: MotionEvent, indices: List<Int>): Pair<PointF, Float> {
        var sx = 0f
        var sy = 0f
        for (k in indices) { sx += e.getX(k); sy += e.getY(k) }
        val count = max(1, indices.size)
        val fx = sx / count
        val fy = sy / count
        var span = 0f
        for (k in indices) span += hypot(e.getX(k) - fx, e.getY(k) - fy)
        return PointF(fx, fy) to span / count
    }

    private fun restoreViewport(g: Gesture.Navigate) {
        scroller.forceFinished(true)
        zoom = g.startZoom
        offX = g.startOffX
        offY = g.startOffY
        clampOffsets()
        viewportChanged()
    }

    private fun navigate(g: Gesture.Navigate, e: MotionEvent) {
        velocity?.addMovement(e)
        for (k in 0 until e.pointerCount) if (isPalm(e, k)) { g.palm = true; g.palmPointers += e.getPointerId(k) }
        // Palms never pan or zoom (GoodNotes ignores them): only the other pointers count; with none, nothing moves.
        val hands = (0 until e.pointerCount).filter { e.getPointerId(it) !in g.palmPointers }
        val ids = hands.map { e.getPointerId(it) }.toSet()
        if (ids != g.focusPointers) {
            g.focusPointers = ids
            g.lastFocus = null
        }
        if (hands.isEmpty()) return
        val (focus, span) = focusAndSpan(e, hands)
        for (k in 0 until e.pointerCount) {
            val st = g.start[e.getPointerId(k)] ?: continue
            if (hypot(e.getX(k) - st.x, e.getY(k) - st.y) > touchSlop) {
                g.moved = true
                cancelPendingLongPress()
            }
        }
        val last = g.lastFocus
        if (last != null) {
            if (hands.size > 1 && g.lastSpan > 0 && span > 0) {
                setZoom(zoom * span / g.lastSpan, focus.x, focus.y)
            }
            offX -= (focus.x - last.x)
            offY -= (focus.y - last.y)
            viewportChanged()
        }
        g.lastFocus = focus
        g.lastSpan = span
    }

    private fun endNavigate(g: Gesture.Navigate, e: MotionEvent) {
        velocity?.addMovement(e)
        val dt = SystemClock.uptimeMillis() - g.downTime
        if (g.hand && !g.moved) {
            // «Mano» never selects, edits, undoes or redoes: a tap does nothing.
        } else if (!g.moved && dt < 300) {
            // Two- and three-finger taps undo / redo, unless a palm took part or the pen was just writing (a palm
            // touching down and lifting between strokes must not remove the last stroke).
            val handTap = !g.palm && !penRecentlyActive(g.downTime, 500)
            when (g.maxPointers) {
                1 -> if (!g.palm) fingerTap(e.x, e.y)
                2 -> if (handTap) model.undo()
                3 -> if (handTap) model.redo()
            }
        } else if (g.maxPointers == 1 && !g.palm) {
            velocity?.computeCurrentVelocity(1000)
            val vx = velocity?.xVelocity ?: 0f
            val vy = velocity?.yVelocity ?: 0f
            if (hypot(vx, vy) > ViewConfiguration.get(context).scaledMinimumFlingVelocity) {
                scroller.fling(offX.roundToInt(), offY.roundToInt(), -vx.roundToInt(), -vy.roundToInt(),
                    Int.MIN_VALUE, Int.MAX_VALUE, 0, Int.MAX_VALUE)
                postInvalidateOnAnimation()
            }
        }
        velocity?.recycle()
        velocity = null
    }

    override fun computeScroll() {
        if (scroller.computeScrollOffset()) {
            offX = scroller.currX.toDouble()
            offY = scroller.currY.toDouble()
            viewportChanged()
            postInvalidateOnAnimation()
        }
    }

    private fun scheduleLongPress(x: Float, y: Float) {
        cancelPendingLongPress()
        val r = Runnable {
            val hit = pageAt(x, y) ?: return@Runnable
            val g = gesture
            if (Tools.state.value.stylusSeen && penRecentlyActive(SystemClock.uptimeMillis(), penQuietMs)) return@Runnable
            if (g is Gesture.Navigate && !g.moved && !g.palm || g is Gesture.Tap) {
                gesture = null
                listener?.onLongPress(hit.pageId, hit.point, PointF(x, y))
            }
        }
        longPress = r
        main.postDelayed(r, ViewConfiguration.getLongPressTimeout().toLong())
    }

    private fun cancelPendingLongPress() {
        longPress?.let { main.removeCallbacks(it) }
        longPress = null
    }

    /** A finger tap: selects a text box / image (double tap on a text box edits it), else clears the selection. */
    private fun fingerTap(x: Float, y: Float) {
        val hit = pageAt(x, y) ?: return
        val now = SystemClock.uptimeMillis()
        val last = lastTap
        lastTap = now to PointF(x, y)
        val target = model.tapTarget(hit.pageId, hit.point, 6 / scale * density, strokes = false)
        if (target != null) {
            val double = last != null && now - last.first < 350 && hypot(last.second.x - x, last.second.y - y) < 40 * density
            if (double && target.content is ElementContent.Text) editText(hit.pageId, target.id)
            else model.select(hit.pageId, listOf(target.id))
        } else {
            model.clearSelection()
        }
    }

    // Tools

    private fun startTool(e: MotionEvent, s: ToolSettings, eraserInput: Boolean, k: Int = 0): Gesture? {
        val ex = e.getX(k)
        val ey = e.getY(k)
        // A pointer joining a gesture (pen after a resting palm) starts now; the first one at the stream's down time.
        val downAt = if (k == 0 && e.actionMasked == MotionEvent.ACTION_DOWN) e.downTime else e.eventTime
        val hit = pageAt(ex, ey) ?: return null
        val pointer = e.getPointerId(k)
        // A selection is manipulated with any tool (handles, or a drag inside its box).
        model.state.value.selection?.let { sel ->
            if (!eraserInput && sel.pageId == hit.pageId) {
                val i = hit.index
                val h = handles(i, sel.bounds).firstOrNull { hypot(it.second.x - ex, it.second.y - ey) < 22 * density }
                val inside = sel.bounds.outsetBy(4 / scale * density).contains(hit.point)
                if (h != null || inside) {
                    return Gesture.SelectionDrag(i, h?.first ?: -1, hit.point, pointer).also { reportSelection() }
                }
            }
            model.clearSelection()
        }
        if (eraserInput || s.tool == EditorTool.ERASER) {
            return Gesture.Erase(hit.pageId, hit.index, s.eraserSize.radius, s.eraserMode, pointer).also {
                it.path += hit.point
                it.last = PointF(ex, ey)
            }
        }
        if (s.tool == EditorTool.LASSO) {
            return Gesture.LassoDraw(hit.pageId, hit.index, s.lassoMode == LassoMode.RECTANGLE, pointer, downAt).also { it.points += hit.point }
        }
        if (s.tool == EditorTool.TEXT) {
            // Text starts on the paper only, like ink (review round 5: a tap under the last page opened the keyboard
            // for a box beyond the page's bottom that was never shown, and what was typed was lost).
            if (!onPaper(hit)) return null
            return Gesture.Tap(hit.pageId, hit.point, PointF(ex, ey), downAt, pointer, isStylus(e, k))
        }
        val ink = s.tool.inkTool ?: return null
        // Ink starts only on the paper (a small margin around it allowed): a stroke started in the gray around the pages
        // used to be stored on the nearest page, off its paper (invisible, yet hit by the lasso and «Seleccionar todo»).
        if (!onPaper(hit)) return null
        val page = model.state.value.pages[hit.index]
        val color = InkGeometry.storedColor(RGBAColor.parse(s.color(ink, page.paper.color)) ?: RGBAColor.black, ink)
        val stylus = isStylus(e, k)
        val g = Gesture.Ink(
            hit.pageId, hit.index, ink, color, s.width(ink), InkStabilizer(ink, 0.5), pointer, downAt,
            hasPressure = stylus, frontBuffered = frontRenderer != null && ink != InkTool.HIGHLIGHTER, shapesTool = s.tool == EditorTool.SHAPES,
            straight = ink == InkTool.HIGHLIGHTER && s.highlighterStraight, handwriting = s.tool == EditorTool.HANDWRITING,
        )
        if (g.handwriting) handwriting.penDown(hit.pageId, hit.point)
        g.downScreen.set(ex, ey)
        if (g.shapesTool) g.shapeKind = s.shapeKind
        addInkSample(g, e, k, -1)
        if (g.shapeKind == null && !g.handwriting) main.postDelayed(holdTicker, 50)
        renderWet(g)
        if (!stylus && e.getToolType(k) == MotionEvent.TOOL_TYPE_FINGER) scheduleLongPress(ex, ey)
        return g
    }

    private fun cancelToolGesture() {
        when (val g = gesture) {
            is Gesture.Ink -> { frontRenderer?.cancel(); if (g.handwriting) handwriting.penUp() }
            is Gesture.Erase -> { model.setErasePreview(null, emptySet()); erasePieces = emptyList() }
            is Gesture.SelectionDrag -> { g.transform = AffineTransform.identity; reportSelection() }
            else -> {}
        }
        main.removeCallbacks(holdTicker)
    }

    /** One sample (historical index `h`, or the current one with h = -1) of pointer index `k`. */
    private fun sample(g: Gesture.Ink, e: MotionEvent, k: Int, h: Int): StrokePoint {
        val x = if (h < 0) e.getX(k) else e.getHistoricalX(k, h)
        val y = if (h < 0) e.getY(k) else e.getHistoricalY(k, h)
        val t = (if (h < 0) e.eventTime else e.getHistoricalEventTime(h)) - g.downTime
        val p = pointOn(g.pageIndex, x, y)
        if (!g.hasPressure) return StrokePoint(p.x, p.y, null, 0.0, 0.0, t.toDouble())
        val pressure = (if (h < 0) e.getPressure(k) else e.getHistoricalPressure(k, h)).toDouble().coerceIn(0.0, 1.0)
        val tilt = Math.toDegrees((if (h < 0) e.getAxisValue(MotionEvent.AXIS_TILT, k) else e.getHistoricalAxisValue(MotionEvent.AXIS_TILT, k, h)).toDouble())
        val orientation = Math.toDegrees(
            (PenOrientation.value(e, k, h) ?: if (h < 0) e.getAxisValue(MotionEvent.AXIS_ORIENTATION, k) else e.getHistoricalAxisValue(MotionEvent.AXIS_ORIENTATION, k, h)).toDouble(),
        )
        // Android: orientation 0 = the pen points up, clockwise positive. Core: azimuth 0 = +x, clockwise (y down).
        // Highlighters store the barrel roll there instead (the S Pen has none: 0).
        val azimuth = if (g.tool == InkTool.HIGHLIGHTER) 0.0 else ((270 + orientation) % 360 + 360) % 360
        return StrokePoint(p.x, p.y, pressure, tilt.coerceIn(0.0, 90.0), azimuth, t.toDouble())
    }

    private fun addInkSample(g: Gesture.Ink, e: MotionEvent, k: Int, h: Int) {
        val p = sample(g, e, k, h)
        g.raw += p
        g.stabilizer.add(p)
    }

    private fun moveInk(g: Gesture.Ink, e: MotionEvent) {
        if (g.snapped != null) return
        val k = e.findPointerIndex(g.pointerId)
        if (k < 0) return
        for (h in 0 until e.historySize) addInkSample(g, e, k, h)
        addInkSample(g, e, k, -1)
        g.maxTravel = max(g.maxTravel, hypot(e.getX(k) - g.downScreen.x, e.getY(k) - g.downScreen.y))
        if (g.maxTravel > touchSlop) cancelPendingLongPress()
        g.predicted = predictor?.predict()?.let { pe ->
            val idx = pe.findPointerIndex(g.pointerId).takeIf { it >= 0 } ?: 0
            val p = pointOn(g.pageIndex, pe.getX(idx), pe.getY(idx))
            val last = g.stabilizer.points.lastOrNull()
            pe.recycle()
            last?.copy(x = p.x, y = p.y)
        }
        checkHold(g, e.eventTime)
        renderWet(g)
    }

    /** Draw-and-hold (0.5 s still after some ink) snaps the stroke to a fitted shape. */
    private fun checkHold(g: Gesture.Ink, now: Long) {
        if (g.snapped != null || g.straight || g.shapeKind != null || g.handwriting || g.raw.size < 3) return
        if (!ShapeFitter.holdDetected(g.raw, (now - g.downTime).toDouble())) return
        val fit = ShapeFitter.fit(g.stabilizer.points) ?: ShapeFitter.fit(g.raw) ?: return
        g.snapped = fit
        main.removeCallbacks(holdTicker)
        renderWet(g)
        invalidate()
    }

    private fun wetPoints(g: Gesture.Ink, includePrediction: Boolean): List<StrokePoint> {
        g.snapped?.let { return it.points }
        val pts = g.stabilizer.points
        g.shapeKind?.let { kind ->
            val a = g.raw.first()
            val b = (if (includePrediction) g.predicted else null) ?: pts.lastOrNull() ?: a
            return ExplicitShapes.make(kind, a.point, b.point)?.points ?: pts
        }
        if (g.straight) return InkSmoothing.straightLine(pts)
        val pr = g.predicted
        return if (includePrediction && pr != null) pts + pr else pts
    }

    private fun renderWet(g: Gesture.Ink) {
        val front = frontRenderer?.takeIf { g.frontBuffered }
        val whole = g.snapped != null || g.shapeKind != null || g.straight
        if (whole) g.wet.reset()
        val pts = wetPoints(g, includePrediction = front != null)
        // The stabilizer may still move its last few samples; the prediction is never settled.
        val stable = if (whole) 0 else g.stabilizer.points.size - InkSmoothing.passes(g.tool) - 2
        val dirty = g.wet.update(pts, stable)
        if (front == null) {
            invalidate()
            return
        }
        val rect = pageScreenRect(g.pageIndex)
        val m = Matrix().apply {
            setScale(scale.toFloat(), scale.toFloat())
            postTranslate(rect.left, rect.top)
        }
        front.renderFrontBufferedLayer(WetFrame(g.wet.frame(dirty, scale.toFloat()), m))
    }

    private fun endInk(g: Gesture.Ink, e: MotionEvent) {
        main.removeCallbacks(holdTicker)
        if (g.handwriting) handwriting.penUp()
        val k = e.findPointerIndex(g.pointerId)
        if (g.snapped == null && k >= 0) {
            for (h in 0 until e.historySize) addInkSample(g, e, k, h)
            addInkSample(g, e, k, -1)
        }
        g.predicted = null
        // A short tap on a text box or image selects it instead of leaving a dot.
        val duration = e.eventTime - g.downTime
        // In «Escritura a texto» a tap is the dot of an i: it stays ink.
        if (g.maxTravel <= touchSlop && duration < 300 && !g.handwriting) {
            val target = model.tapTarget(g.pageId, g.raw.first().point, 4 / scale * density, strokes = false)
            if (target != null) {
                frontRenderer?.cancel()
                if (target.content is ElementContent.Text && isDoubleTap(e)) editText(g.pageId, target.id)
                else model.select(g.pageId, listOf(target.id))
                return
            }
            lastTap = e.eventTime to PointF(e.x, e.y)
        }
        var points = g.snapped?.points ?: g.stabilizer.finish()
        var shape = g.snapped?.shape
        if (g.straight) points = InkSmoothing.straightLine(points)
        if (g.shapesTool && g.snapped == null) {
            val kind = g.shapeKind
            val last = points.lastOrNull()
            val explicit = if (kind != null && last != null) ExplicitShapes.make(kind, g.raw.first().point, last.point) else null
            (explicit ?: ShapeFitter.fit(points))?.let { points = it.points; shape = it.shape }
        }
        if (points.isEmpty()) {
            frontRenderer?.cancel()
            return
        }
        // «Escritura a texto»: a scratch-out or a vertical bar over typed text edits it instead of leaving ink.
        if (g.handwriting && handwriting.gesture(g.pageId, points)) {
            frontRenderer?.cancel()
            invalidate()
            return
        }
        val quantized = StrokeBlob.quantized(points)
        val style = StrokeStyle.of(g.tool, g.color, g.width, shape)
        val content = runCatching { ElementContent.stroke(style, quantized) }.getOrNull() ?: run { frontRenderer?.cancel(); return }
        val p = PendingInk(g.pageId, InkGeometry.outline(quantized, style, 0))
        pending += p
        invalidate()
        // The view shows the stroke from the next frame on: then the front buffer can go.
        postOnAnimation { postOnAnimation { if (gesture !is Gesture.Ink) frontRenderer?.cancel() } }
        model.addStroke(g.pageId, content) { id ->
            if (id == null) pending.remove(p) else p.version = model.version(g.pageId)
            if (id != null && g.handwriting) handwriting.strokeAdded(id, g.pageId)
            invalidate()
        }
    }

    private fun isDoubleTap(e: MotionEvent): Boolean {
        val last = lastTap ?: return false
        return e.eventTime - last.first < 400 && hypot(last.second.x - e.x, last.second.y - e.y) < 40 * density
    }

    private fun moveErase(g: Gesture.Erase, e: MotionEvent) {
        val k = e.findPointerIndex(g.pointerId).takeIf { it >= 0 } ?: return
        for (h in 0 until e.historySize) g.path += pointOn(g.pageIndex, e.getHistoricalX(k, h), e.getHistoricalY(k, h))
        g.path += pointOn(g.pageIndex, e.getX(k), e.getY(k))
        g.last = PointF(e.getX(k), e.getY(k))
        val now = SystemClock.uptimeMillis()
        if (now - g.lastPreview > 90) {
            g.lastPreview = now
            val r = model.eraseResult(g.pageId, g.path, g.radius, g.mode)
            model.setErasePreview(g.pageId, r.removedIds.toSet() + r.splits.map { it.id })
            erasePieces = r.splits.flatMap { split ->
                split.pieces.mapNotNull { c ->
                    val st = (c as? ElementContent.Stroke) ?: return@mapNotNull null
                    g.pageId to InkGeometry.outline(StrokeBlob.decode(st.blob).points, st.style, InkGeometry.seed(split.id))
                }
            }
        }
    }

    private fun endErase(g: Gesture.Erase) {
        val path = ArrayList(g.path)
        model.erase(g.pageId, path, g.radius, g.mode) {
            erasePieces = emptyList()
            invalidate()
        }
    }

    private fun moveLasso(g: Gesture.LassoDraw, e: MotionEvent) {
        val k = e.findPointerIndex(g.pointerId).takeIf { it >= 0 } ?: return
        if (g.rect) {
            val p = pointOn(g.pageIndex, e.getX(k), e.getY(k))
            if (g.points.size > 1) g.points[g.points.size - 1] = p else g.points += p
            return
        }
        for (h in 0 until e.historySize) g.points += pointOn(g.pageIndex, e.getHistoricalX(k, h), e.getHistoricalY(k, h))
        g.points += pointOn(g.pageIndex, e.getX(k), e.getY(k))
    }

    private fun endLasso(g: Gesture.LassoDraw) {
        val poly = g.polygon()
        val extent = Rect.bounding(poly)
        if (extent == null || max(extent.w, extent.h) * scale < touchSlop) {
            // A tap with the lasso: the topmost element there.
            val target = model.tapTarget(g.pageId, g.points.first(), 6 / scale * density, strokes = true)
            if (target != null) model.select(g.pageId, listOf(target.id)) else model.clearSelection()
            return
        }
        model.selectLasso(g.pageId, poly, Tools.state.value.lassoFilter)
    }

    private fun moveSelection(g: Gesture.SelectionDrag, e: MotionEvent) {
        val sel = model.state.value.selection ?: return
        val k = e.findPointerIndex(g.pointerId).takeIf { it >= 0 } ?: return
        val p = pointOn(g.pageIndex, e.getX(k), e.getY(k))
        val b = sel.bounds
        g.transform = when (g.handle) {
            -1 -> {
                g.targetIndex = pageAt(e.getX(k), e.getY(k))?.index ?: g.pageIndex
                AffineTransform.translation(p.x - g.start.x, p.y - g.start.y)
            }
            in 0..3 -> {
                val corners = listOf(Point(b.minX, b.minY), Point(b.maxX, b.minY), Point(b.maxX, b.maxY), Point(b.minX, b.maxY))
                val pivot = corners[(g.handle + 2) % 4]
                val d0 = hypot(g.start.x - pivot.x, g.start.y - pivot.y)
                val d1 = hypot(p.x - pivot.x, p.y - pivot.y)
                val k2 = if (d0 > 0.01) max(0.05, d1 / d0) else 1.0
                Lasso.gestureTransform(pivot, k2, k2)
            }
            in 4..7 -> {
                val horizontal = g.handle == 5 || g.handle == 7
                val pivot = when (g.handle) {
                    4 -> Point(b.center.x, b.maxY)
                    5 -> Point(b.minX, b.center.y)
                    6 -> Point(b.center.x, b.minY)
                    else -> Point(b.maxX, b.center.y)
                }
                if (horizontal) {
                    val d0 = g.start.x - pivot.x
                    Lasso.gestureTransform(pivot, if (abs(d0) > 0.01) max(0.05, (p.x - pivot.x) / d0) else 1.0, 1.0)
                } else {
                    val d0 = g.start.y - pivot.y
                    Lasso.gestureTransform(pivot, 1.0, if (abs(d0) > 0.01) max(0.05, (p.y - pivot.y) / d0) else 1.0)
                }
            }
            else -> {
                val c = b.center
                val a0 = atan2(g.start.y - c.y, g.start.x - c.x)
                val a1 = atan2(p.y - c.y, p.x - c.x)
                Lasso.gestureTransform(c, 1.0, 1.0, Math.toDegrees(a1 - a0))
            }
        }
        reportSelection()
    }

    private fun endSelection(g: Gesture.SelectionDrag) {
        val t = g.transform
        val moved = abs(t.a - 1) > 1e-6 || abs(t.b) > 1e-6 || abs(t.c) > 1e-6 || abs(t.d - 1) > 1e-6 || abs(t.tx) > 0.05 || abs(t.ty) > 0.05
        gesture = null
        if (!moved) {
            reportSelection()
            return
        }
        if (g.targetIndex != g.pageIndex) {
            val from = pageOrigin(g.pageIndex)
            val to = pageOrigin(g.targetIndex)
            model.transformSelection(t, model.state.value.pages[g.targetIndex].id, Point(to.x - from.x, to.y - from.y))
        } else {
            model.transformSelection(t)
        }
        reportSelection()
    }

    private fun endTap(g: Gesture.Tap, e: MotionEvent) {
        if (Tools.state.value.tool != EditorTool.TEXT) return
        val page = model.page(g.pageId) ?: return
        val m = PAPER_MARGIN_DP * density / scale
        if (g.point.x < -m || g.point.y < -m || g.point.x > page.paper.width + m || g.point.y > page.paper.height + m) return
        val target = model.tapTarget(g.pageId, g.point, 6 / scale * density, strokes = false)
        if (target?.content is ElementContent.Text) {
            editText(g.pageId, target.id)
            return
        }
        if (target != null) {
            model.select(g.pageId, listOf(target.id))
            return
        }
        newTextBox(g.pageId, g.point, "")
    }

    // MARK: Text editing in place

    /** Starts a new text box at a page point (Texto tool, «Fórmula»). */
    fun newTextBox(pageId: String, at: Point, markdown: String, caret: Int? = null) {
        val page = model.page(pageId) ?: return
        val ink = dev.libreta.core.PaperPalette.colors(page.paper.color).defaultInk.hexRGB + "FF"
        val w = min(280.0, page.paper.width - at.x - 12).coerceAtLeast(80.0)
        val x = at.x.coerceIn(0.0, max(0.0, page.paper.width - w))
        // The box starts on the page, as x already did: y within 0 … height − the box's height. On ruled paper its
        // first baseline goes on the rule of the line tapped (review round 6, `RuledText`; «Ajustar a los renglones»).
        val h = 24.0
        val probe = TextData.of(Rect(x, 0.0, w, h), "x", color = ink)
        val y = RuledText.newBoxTop(page.paper, at.y, TextBoxPainter.firstBaselineOffset(probe), h, Tools.state.value.snapTextToRules)
        val data = TextData.of(Rect(x, y, w, h), markdown, color = ink)
        model.beginText(TextSession(null, pageId, data, caret))
    }

    fun editText(pageId: String, elementId: String) {
        val e = model.loadedElements(pageId).firstOrNull { it.id == elementId } ?: return
        val data = (e.content as? ElementContent.Text)?.data ?: return
        model.beginText(TextSession(elementId, pageId, data))
    }

    /** Creates / removes the EditText that follows the model's text session. */
    private fun syncEditor() {
        val session = model.state.value.text
        if (session == null) {
            if (editorOverscroll != 0.0) {
                editorOverscroll = 0.0
                clampOffsets()
                invalidate()
            }
            editor?.let { ed ->
                hideKeyboard(ed)
                removeView(ed)
                editor = null
                mathCheck?.let { main.removeCallbacks(it) }
                mathNotice = null
                showMathError(null)
                listener?.onTextEditing(false)
            }
            return
        }
        if (editor == null) {
            val ed = EditText(context).apply {
                tag = session
                setBackgroundResource(0)
                setPadding(0, 0, 0, 0)
                // Lines where the painter puts them (StaticLayout without font padding or fallback line spacing), so
                // the text does not move when the editing ends — on ruled paper it sits on the rule while typing.
                includeFontPadding = false
                isFallbackLineSpacing = false
                gravity = Gravity.TOP or Gravity.START
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
                imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI
                isSingleLine = false
                // Android 14+: write in the box with the stylus (S Pen handwriting).
                setAutoHandwritingEnabled(true)
                contentDescription = "Texto del cuadro"
                setText(session.data.markdown)
                setSelection((session.caret ?: session.data.markdown.length).coerceIn(0, session.data.markdown.length))
                background = android.graphics.drawable.GradientDrawable().apply {
                    setStroke((1.5f * density).roundToInt(), 0xFF2B59C3.toInt())
                    cornerRadius = 4 * density
                    setColor(Color.TRANSPARENT)
                }
            }
            editor = ed
            addView(ed, 0, LayoutParams(10, 10))
            ed.addTextChangedListener(object : android.text.TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(s: android.text.Editable?) = scheduleMathCheck(s?.toString() ?: "")
            })
            ed.addOnLayoutChangeListener { v, _, _, _, _, _, _, _, _ -> placeMathError(v) }
            // The keyboard resizes the window and the canvas scrolls the box into view; Compose may then hand focus to
            // the first focusable of the window (the back button) and what is typed would go nowhere. While the box is
            // being edited it keeps the focus (dialogs and menus are other windows and are not affected).
            ed.setOnFocusChangeListener { v, has ->
                if (!has) v.post {
                    if (editor === v && model.state.value.text != null && v.isAttachedToWindow && !v.hasFocus()) {
                        v.requestFocus()
                        showKeyboard(v)
                    }
                }
            }
            scheduleMathCheck(session.data.markdown)
            positionEditor()
            ed.requestFocus()
            ed.post { showKeyboard(ed) }
            listener?.onTextEditing(true)
        }
    }

    private fun positionEditor() {
        val ed = editor ?: return
        val session = model.state.value.text ?: return
        val i = model.pageIndex(session.pageId).takeIf { it >= 0 } ?: return
        val r = pageScreenRect(i)
        val s = scale
        val d = session.data
        val lp = (ed.layoutParams as LayoutParams)
        val pad = (4 * density).roundToInt()
        lp.width = (d.frame.w * s).roundToInt() + 2 * pad
        lp.height = LayoutParams.WRAP_CONTENT
        lp.leftMargin = (r.left + d.frame.x * s).roundToInt() - pad
        lp.topMargin = (r.top + d.frame.y * s).roundToInt() - pad
        ed.setPadding(pad, pad, pad, pad)
        ed.minHeight = (max(d.frame.h, d.size * 1.6) * s).roundToInt() + 2 * pad
        ed.setTextSize(TypedValue.COMPLEX_UNIT_PX, (d.size * s).toFloat())
        ed.typeface = Fonts.typeface(if (d.mode == dev.libreta.core.TextMode.MARKDOWN && d.font == TextFont.SYSTEM) TextFont.SYSTEM else d.font)
        ed.setTextColor(TextBoxPainter.argb(d.color))
        ed.layoutParams = lp
        if (!ed.hasFocus() && ed.isAttachedToWindow) ed.requestFocus()
    }

    // TeX errors while typing: MathJax's message under the box (CA7), checked 400 ms after the last keystroke. Under
    // it, the core's notice for a box with more distinct formulas than it caches (`MathTypesetter.formulaNotice`).

    private val mathError = android.widget.TextView(context).apply {
        setTextColor(0xFFD0312D.toInt())
        textSize = 13f
        visibility = View.GONE
        tag = "text.mathError"
        setBackgroundColor(0xF2FFFFFF.toInt())
        setPadding((4 * density).roundToInt(), (2 * density).roundToInt(), (4 * density).roundToInt(), (2 * density).roundToInt())
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private var mathCheck: Runnable? = null
    private var mathErrorMessage: String? = null
    private var mathNotice: String? = null

    /** What is shown under the box being edited: the TeX error and/or the formula-limit notice (null when none). */
    val mathErrorText: String? get() = mathError.takeIf { it.visibility == View.VISIBLE }?.text?.toString()

    private fun scheduleMathCheck(text: String) {
        mathCheck?.let { main.removeCallbacks(it) }
        // Needs no engine and is linear in the text: shown right away.
        mathNotice = dev.libreta.core.MathTypesetter.formulaNotice(text)
        showMathError(mathErrorMessage)
        val r = Runnable {
            // Only the formulas the box caches are typeset (the rest stay TeX, as the notice says).
            val spans = dev.libreta.core.MathTypesetter.spans(text).distinctBy { (if (it.display) "D" else "I") + it.tex }
                .take(dev.libreta.core.Limits.MAX_FORMULAS_PER_TEXT)
            if (spans.isEmpty()) { showMathError(null); return@Runnable }
            mathExecutor.execute {
                val typesetter = dev.libreta.core.MathTypesetter.shared
                val message = if (typesetter == null) null else spans.firstNotNullOfOrNull { span ->
                    val failure = runCatching { typesetter.typeset(span.tex, span.display) }.exceptionOrNull()
                    val error = failure as? dev.libreta.core.MathError
                    if (failure == null || error != null) MathErrors.remember(span.tex, span.display, error?.message)
                    error?.let { "\$${span.tex}\$: ${it.message}" }
                }
                main.post { if (editor?.text?.toString() == text) showMathError(message) }
            }
        }
        mathCheck = r
        main.postDelayed(r, 400)
    }

    private fun showMathError(message: String?) {
        mathErrorMessage = message
        val notice = mathNotice.takeIf { editor != null }
        if (message == null && notice == null) {
            mathError.visibility = View.GONE
            if (mathError.parent != null) removeView(mathError)
            return
        }
        // The notice first, then the TeX error (as on Mac and iPad).
        mathError.text = listOfNotNull(notice, message).joinToString("\n")
        mathError.setTextColor(if (message != null) 0xFFD0312D.toInt() else 0xFF55555A.toInt())
        mathError.contentDescription = listOfNotNull(notice, message?.let { "Error en la fórmula: $it" }).joinToString(". ")
        if (mathError.parent == null) addView(mathError, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        mathError.visibility = View.VISIBLE
        editor?.let(::placeMathError)
        // The note must not hide under the keyboard's text bar either.
        mathError.post { ensureEditorVisible() }
    }

    private fun placeMathError(ed: View) {
        if (mathError.parent == null) return
        val lp = mathError.layoutParams as LayoutParams
        lp.leftMargin = ed.left
        lp.topMargin = ed.bottom + (2 * density).roundToInt()
        mathError.maxWidth = max(ed.width, (200 * density).roundToInt())
        mathError.layoutParams = lp
    }

    /** Room below the last page while a text box is edited (px; 0 otherwise). */
    private var editorOverscroll = 0.0

    /** Height of the note under the box being edited (TeX error, formula limit), measured; null when none. */
    private fun noteHeight(ed: View): Int? {
        if (mathError.parent == null || mathError.visibility != View.VISIBLE) return null
        if (mathError.height > 0 && !mathError.isLayoutRequested) return mathError.height
        val maxW = max(ed.width, (200 * density).roundToInt())
        mathError.measure(View.MeasureSpec.makeMeasureSpec(maxW, View.MeasureSpec.AT_MOST), View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
        return mathError.measuredHeight
    }

    /**
     * Keeps the box being edited, with the note under it, 16 dp above the canvas's bottom edge (the keyboard's text
     * bar), as the iPad does (review round 5: near the bottom of the last page the note was cut by the bar, since the
     * canvas could not scroll past the page). Past the last page the canvas gets the room it needs while editing.
     */
    private fun ensureEditorVisible() {
        val ed = editor ?: return
        positionEditor()
        ed.post {
            if (editor !== ed) return@post
            val margin = 16 * density
            var bottom = (ed.top + max(ed.height, (40 * density).roundToInt())).toFloat()
            noteHeight(ed)?.let { note -> bottom = max(bottom, ed.top + ed.height + 2 * density + note) }
            if (bottom + margin > height) {
                val target = offY + (bottom + margin - height)
                val maxOff = max(0.0, contentH * scale - height)
                if (target > maxOff + editorOverscroll) editorOverscroll = target - maxOff
                offY = target
                viewportChanged()
            } else if (ed.top < 0) {
                offY += ed.top - margin
                viewportChanged()
            }
        }
    }

    /** Where the box being edited and its note end, in view pixels (tests). */
    val editorBottomWithNote: Int?
        get() {
            val ed = editor ?: return null
            val note = mathError.takeIf { it.parent != null && it.visibility == View.VISIBLE }
            return max(ed.bottom, note?.bottom ?: 0)
        }

    /** Saves the text being edited («Listo», a touch outside, back). */
    fun finishEditing() {
        val ed = editor ?: run { model.endText(model.state.value.text?.data?.markdown ?: return); return }
        model.endText(ed.text.toString())
    }

    /** The EditText of the text box being edited (null when none). */
    val textEditor: EditText? get() = editor

    /** Inserts text at the editor's caret (Fórmula while editing). */
    fun insertInEditor(text: String, caretOffset: Int) {
        val ed = editor ?: return
        val start = ed.selectionStart.coerceAtLeast(0)
        ed.text.insert(start, text)
        ed.setSelection((start + caretOffset).coerceIn(0, ed.text.length))
    }

    private fun showKeyboard(v: View) {
        context.getSystemService(InputMethodManager::class.java)?.showSoftInput(v, InputMethodManager.SHOW_IMPLICIT)
    }

    private fun hideKeyboard(v: View) {
        context.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(v.windowToken, 0)
    }

    /** Center of the visible part of the current page (where pasted / inserted things go). */
    fun visibleCenter(): Pair<String, Point>? {
        val hit = pageAt(width / 2f, height / 2f) ?: return null
        val page = model.state.value.pages[hit.index]
        return hit.pageId to Point(hit.point.x.coerceIn(0.0, page.paper.width), hit.point.y.coerceIn(0.0, page.paper.height))
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
    }

    companion object {
        const val MIN_ZOOM = 0.25

        /** `MotionEvent.TOOL_TYPE_PALM` (5): reported by some touch controllers for palms (hidden in the SDK). */
        private const val TOOL_TYPE_PALM = 5

        /** TeX checks while typing (one thread for the process: MathJax calls are serialized anyway). */
        private val mathExecutor = java.util.concurrent.Executors.newSingleThreadExecutor { r -> Thread(r, "libreta-tex-check").apply { isDaemon = true } }
        const val MAX_ZOOM = 8.0

        /** How far outside the paper (screen dp) a stroke may still start (review round 4). */
        const val PAPER_MARGIN_DP = 12f

        @Suppress("unused")
        private fun dist(a: PointF, b: PointF) = sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y))
    }
}

/**
 * `AXIS_ORIENTATION` of the stylus pointers of the event being dispatched, read by the activity before the view tree
 * sees it. On Android 15 the value reaches a view inside Compose's `AndroidView` as 0 (the event that arrives is the
 * same object, but its orientation no longer reads back), so every stroke stored azimuth 270° (review round 4). The
 * values are kept only while that one event is dispatched (events are recycled), and only for that event object.
 */
object PenOrientation {
    private var event: MotionEvent? = null
    private var history = 0
    private var values = FloatArray(0)

    fun record(e: MotionEvent) {
        event = null
        val n = e.pointerCount
        if ((0 until n).none { val t = e.getToolType(it); t == MotionEvent.TOOL_TYPE_STYLUS || t == MotionEvent.TOOL_TYPE_ERASER }) return
        history = e.historySize
        val size = n * (history + 1)
        if (values.size < size) values = FloatArray(size)
        for (k in 0 until n) {
            for (h in 0 until history) values[k * (history + 1) + h] = e.getHistoricalAxisValue(MotionEvent.AXIS_ORIENTATION, k, h)
            values[k * (history + 1) + history] = e.getAxisValue(MotionEvent.AXIS_ORIENTATION, k)
        }
        event = e
    }

    fun clear(e: MotionEvent) {
        if (event === e) event = null
    }

    /** The orientation (radians) of pointer index [k] at historical index [h] (-1: current), when recorded for [e]. */
    fun value(e: MotionEvent, k: Int, h: Int): Float? {
        if (event !== e || e.historySize != history || k !in 0 until e.pointerCount) return null
        val i = if (h < 0) history else h
        if (i > history) return null
        return values[k * (history + 1) + i]
    }
}
