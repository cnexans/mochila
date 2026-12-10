package dev.libreta.app

import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.util.LruCache
import dev.libreta.core.CoverRenderer
import dev.libreta.core.CoverSpec
import dev.libreta.core.DisplayItem
import dev.libreta.core.DisplayLayer
import dev.libreta.core.DisplayList
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkOutline
import dev.libreta.core.LibretaStore
import dev.libreta.core.Page
import dev.libreta.core.PageRenderer
import dev.libreta.core.PaperGeometry
import dev.libreta.core.PaperSpec
import dev.libreta.core.RenderOptions
import dev.libreta.core.Size
import dev.libreta.core.elements
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.withContext
import java.util.concurrent.Executors
import java.util.concurrent.PriorityBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * The ink of one page, shared by its successive [PageScene]s (review round 5: a 2000-stroke page ran out of memory
 * when a few strokes were written, because every new scene outlined the whole page again in its own display list and
 * path cache while tile jobs of older scenes kept theirs alive). Outlines are kept per element id and reused while the
 * element's content is unchanged, so a new version only outlines the strokes that are new or changed; the Android
 * paths built from them ([paths]) are reused the same way (the display items keep the outline's `VectorPath`
 * objects). One display list of the page is built at a time ([displayList] holds the page's lock), and a build for a
 * version that is no longer the newest stops early; what it outlined stays for the next one.
 */
class PageInk(val pageId: String) {
    private class Entry(val content: ElementContent, val outline: InkOutline?)

    private val outlines = HashMap<String, Entry>()
    private val lock = Any()
    val paths = PathCache()
    private var paperSpec: PaperSpec? = null
    private var paperItems: List<DisplayItem> = emptyList()

    /** Thrown inside a build whose version is no longer the newest (caught by [RenderService]). */
    class Superseded : RuntimeException("superseded") {
        override fun fillInStackTrace(): Throwable = this
    }

    /** How many strokes have been outlined (tests: an added stroke outlines only itself). */
    @Volatile var outlinesBuilt = 0L
        private set

    /** The paper layer of the page (cheap: drawn at once, before the ink is ready). */
    fun paper(page: Page): List<DisplayItem> = synchronized(this) {
        if (paperSpec != page.paper) {
            paperSpec = page.paper
            paperItems = PaperGeometry.items(page.paper)
        }
        paperItems
    }

    /** The outline of a stroke element, reused while its content is the same (null for text, images, bad blobs). */
    fun outline(e: Element): InkOutline? {
        synchronized(outlines) {
            outlines[e.id]?.let { if (it.content === e.content || it.content == e.content) return it.outline }
        }
        val o = runCatching { InkGeometry.outline(e) }.getOrNull()
        synchronized(outlines) {
            outlines[e.id] = Entry(e.content, o)
            outlinesBuilt++
        }
        return o
    }

    /**
     * Outlines the strokes not cached yet on several cores at once when there are many (a cold open of a heavy page);
     * the build that follows finds them all cached. Stops at once when `cancelled` says so.
     */
    private fun prefetch(elements: List<Element>, cancelled: () -> Boolean) {
        val missing = synchronized(outlines) {
            elements.filter { e -> e.content is ElementContent.Stroke && outlines[e.id]?.let { it.content === e.content || it.content == e.content } != true }
        }
        if (missing.size < PARALLEL_MIN || WORKERS < 2) return
        val chunk = (missing.size + WORKERS * 4 - 1) / (WORKERS * 4)
        val futures = missing.chunked(chunk).map { part ->
            outliners.submit {
                for (e in part) {
                    if (cancelled()) throw Superseded()
                    outline(e)
                }
            }
        }
        try {
            for (f in futures) f.get()
        } catch (e: java.util.concurrent.ExecutionException) {
            futures.forEach { it.cancel(false) }
            throw (e.cause as? Superseded) ?: (e.cause as? Error) ?: e.cause ?: e
        }
    }

    companion object {
        private const val PARALLEL_MIN = 64
        private val WORKERS = (Runtime.getRuntime().availableProcessors() - 1).coerceIn(1, 4)
        private val outliners = Executors.newFixedThreadPool(WORKERS) { r ->
            Thread(r, "libreta-outline").apply { isDaemon = true; priority = Thread.NORM_PRIORITY - 1 }
        }
    }

    /** Whether every stroke of `elements` already has its outline (a display list of them is quick to build). */
    fun ready(elements: List<Element>): Boolean = synchronized(outlines) {
        elements.all { e -> e.content !is ElementContent.Stroke || outlines[e.id]?.let { it.content === e.content || it.content == e.content } == true }
    }

    /**
     * The page's display list without `excluded`, outlining only what is not cached. `cancelled` is asked before each
     * outline: true stops the build ([Superseded]). Outlines and paths of elements no longer on the page are dropped.
     */
    fun displayList(page: Page, elements: List<Element>, excluded: Set<String>, cancelled: () -> Boolean = { false }): DisplayList =
        synchronized(lock) {
            prefetch(elements.filter { it.id !in excluded }, cancelled)
            val list = PageRenderer.displayList(page, elements, RenderOptions(includePaper = false, excludedElementIds = excluded)) { e ->
                if (cancelled()) throw Superseded()
                outline(e)
            }
            val ids = elements.mapTo(HashSet()) { it.id }
            val keep = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<dev.libreta.core.VectorPath, Boolean>())
            synchronized(outlines) {
                outlines.keys.retainAll(ids)
                for (entry in outlines.values) entry.outline?.paths?.let { keep.addAll(it) }
            }
            val paper = paper(page)
            for (item in paper) when (item) {
                is DisplayItem.Fill -> keep += item.path
                is DisplayItem.Stroke -> keep += item.path
                else -> {}
            }
            paths.retain(keep)
            val layers = LinkedHashMap<DisplayLayer, List<DisplayItem>>()
            layers[DisplayLayer.PAPER] = paper
            layers.putAll(list.layers)
            DisplayList(list.size, list.background, layers)
        }
}

/** One page as drawn: its display list (from the core, through the page's shared [PageInk]) and the Android paths. */
class PageScene(
    val page: Page, val elements: List<Element>, val excluded: Set<String>, val version: Int,
    val ink: PageInk = PageInk(page.id), private val superseded: () -> Boolean = { false },
) {
    val list: DisplayList by lazy { ink.displayList(page, elements, excluded, superseded) }
    val paths: PathCache get() = ink.paths
    /** The paper alone (drawn while the ink is not ready). */
    val paper: List<DisplayItem> get() = ink.paper(page)
}

/**
 * A rendered square of a page at one zoom bucket (docs/SPEC.md "Rendering": tile + cache rasterized pages). `version`
 * comes from [RenderService.nextVersion], unique in the process: the caches outlive an editor, so a page reopened
 * later never matches a tile drawn for older content.
 */
data class TileKey(val pageId: String, val version: Int, val bucket: Int, val tx: Int, val ty: Int)

/**
 * Off-main-thread rasterization of pages (tiles at zoom buckets, whole-page previews, thumbnails) and covers, with
 * memory-bounded caches. Results are delivered on the main thread.
 */
class RenderService(val store: LibretaStore) {
    val assets = StoreAssets(store)
    private val main = Handler(Looper.getMainLooper())
    private val sequence = AtomicLong()

    /** A queued rendering; page jobs carry their page and drawing version (dropped once a newer version is asked for). */
    private class Job(
        val priority: Int, val seq: Long, val key: Any, val pageId: String?, val version: Int, val run: () -> Unit,
    ) : Runnable, Comparable<Job> {
        override fun run() = run.invoke()
        override fun compareTo(other: Job) = if (priority != other.priority) priority - other.priority else seq.compareTo(other.seq)
    }

    private val pool = ThreadPoolExecutor(
        2, 2, 30, TimeUnit.SECONDS, PriorityBlockingQueue<Runnable>(),
    ) { r -> Thread(r, "libreta-render").apply { isDaemon = true; priority = Thread.NORM_PRIORITY - 1 } }
    private val pending = HashSet<Any>()

    /** The newest drawing version asked for per page: older jobs are dropped and older builds stop. */
    private val newest = java.util.concurrent.ConcurrentHashMap<String, Int>()

    /** Whether a newer drawing of the page than `version` has been asked for. */
    fun isSuperseded(pageId: String, version: Int): Boolean = (newest[pageId] ?: Int.MIN_VALUE) > version

    private fun noteVersion(pageId: String, version: Int) {
        var raised = false
        newest.compute(pageId) { _, v -> if (v == null || version > v) { raised = true; version } else v }
        if (!raised) return
        // Jobs queued for older drawings of the page would build (and keep alive) their own display lists: dropped.
        pool.queue.removeIf { r ->
            val j = r as? Job
            (j != null && j.pageId == pageId && j.version < version).also { drop -> if (drop) synchronized(pending) { pending.remove(j!!.key) } }
        }
    }

    /** Jobs waiting to run (tests). */
    val queuedJobs: Int get() = pool.queue.size

    private val tiles = object : LruCache<TileKey, Bitmap>(72 * 1024 * 1024) {
        override fun sizeOf(key: TileKey, value: Bitmap) = value.allocationByteCount
    }
    private val previews = object : LruCache<String, Bitmap>(48 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
    }

    /** Versions cached per tile position / preview size (newest first lookups for stale placeholders). */
    private val tileVersions = HashMap<String, java.util.TreeSet<Int>>()
    private val previewVersions = HashMap<String, java.util.TreeSet<Int>>()

    private fun remember(index: HashMap<String, java.util.TreeSet<Int>>, key: String, version: Int) =
        synchronized(index) { index.getOrPut(key) { java.util.TreeSet() }.add(version) }

    /** The newest cached entry older than `newest` (versions whose bitmap was evicted are forgotten). */
    private fun <K> newestBelow(index: HashMap<String, java.util.TreeSet<Int>>, key: String, newest: Int, get: (Int) -> K?): K? {
        val candidates = synchronized(index) { index[key]?.headSet(newest, false)?.descendingSet()?.toList() } ?: return null
        for (v in candidates) {
            get(v)?.let { return it }
            synchronized(index) { index[key]?.remove(v) }
        }
        return null
    }

    /** Background work that returns a value on the main thread (thumbnails, covers in Compose). */
    val dispatcher = Executors.newFixedThreadPool(2) { r -> Thread(r, "libreta-thumbs").apply { isDaemon = true } }.asCoroutineDispatcher()

    /**
     * Runs `work` on a render thread once per `key` at a time. A job for an older drawing of its page than the newest
     * asked for is skipped. Exceptions are logged; errors (OutOfMemoryError above all) are not swallowed: they reach
     * the thread's handler as anywhere else (review round 5: catching `Throwable` hid the first OOMs).
     */
    private fun submit(key: Any, priority: Int, pageId: String? = null, version: Int = 0, work: () -> Unit) {
        if (pageId != null) {
            noteVersion(pageId, version)
            if (isSuperseded(pageId, version)) return
        }
        synchronized(pending) { if (!pending.add(key)) return }
        pool.execute(Job(priority, sequence.incrementAndGet(), key, pageId, version) {
            try {
                if (pageId == null || !isSuperseded(pageId, version)) work()
            } catch (_: PageInk.Superseded) {
            } catch (e: Exception) {
                android.util.Log.w("LibretaRender", "rendering failed", e)
            } finally {
                synchronized(pending) { pending.remove(key) }
            }
        })
    }

    // MARK: Page ink shared by scenes, thumbnails

    private val inks = HashMap<String, java.lang.ref.WeakReference<PageInk>>()

    /** The page's shared ink (held by the editor's scenes; thumbnails of an open page reuse it). */
    fun pageInk(pageId: String): PageInk = synchronized(inks) {
        inks[pageId]?.get() ?: PageInk(pageId).also {
            if (inks.size > 64) inks.values.removeAll { ref -> ref.get() == null }
            inks[pageId] = java.lang.ref.WeakReference(it)
        }
    }

    private fun liveInk(pageId: String): PageInk? = synchronized(inks) { inks[pageId]?.get() }

    // MARK: Tiles

    fun tile(key: TileKey): Bitmap? = tiles.get(key)

    /** Any cached tile of the page at that bucket and position (an older version while the new one renders). */
    fun staleTile(pageId: String, bucket: Int, tx: Int, ty: Int, newest: Int): Bitmap? =
        newestBelow(tileVersions, "$pageId|$bucket|$tx|$ty", newest) { v -> tiles.get(TileKey(pageId, v, bucket, tx, ty)) }

    fun requestTile(key: TileKey, scene: PageScene, priority: Int, done: () -> Unit) {
        submit(key, priority, key.pageId, key.version) {
            val scale = bucketScale(key.bucket)
            val pw = scene.page.paper.width * scale
            val ph = scene.page.paper.height * scale
            val x0 = key.tx * TILE
            val y0 = key.ty * TILE
            val w = min(TILE, ceil(pw).toInt() - x0)
            val h = min(TILE, ceil(ph).toInt() - y0)
            if (w <= 0 || h <= 0) return@submit
            val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val canvas = DeviceCanvas(bitmap)
            canvas.translate(-x0.toFloat(), -y0.toFloat())
            canvas.scale(scale.toFloat(), scale.toFloat())
            DisplayListPainter.draw(canvas, scene.list, PaintContext(assets, scale.toFloat(), paths = scene.paths))
            tiles.put(key, bitmap)
            remember(tileVersions, "${key.pageId}|${key.bucket}|${key.tx}|${key.ty}", key.version)
            main.post(done)
        }
    }

    // MARK: Whole-page previews (placeholders while tiles render, thumbnails)

    fun preview(pageId: String, version: Int, width: Int): Bitmap? = previews.get("$pageId|$version|$width")

    fun stalePreview(pageId: String, version: Int, width: Int): Bitmap? =
        newestBelow(previewVersions, "$pageId|$width", version) { v -> previews.get("$pageId|$v|$width") }

    fun requestPreview(scene: PageScene, width: Int, priority: Int, done: () -> Unit) {
        val key = "${scene.page.id}|${scene.version}|$width"
        if (previews.get(key) != null) return
        submit(key, priority, scene.page.id, scene.version) {
            val bitmap = renderPage(scene.list, scene.page.paper, width, scene.paths)
            previews.put(key, bitmap)
            remember(previewVersions, "${scene.page.id}|$width", scene.version)
            main.post(done)
        }
    }

    fun renderPage(list: DisplayList, paper: PaperSpec, width: Int, paths: PathCache? = null): Bitmap {
        val scale = width / paper.width
        val h = max(1, (paper.height * scale).roundToInt())
        val bitmap = Bitmap.createBitmap(max(1, width), h, Bitmap.Config.ARGB_8888)
        val canvas = DeviceCanvas(bitmap)
        canvas.scale(scale.toFloat(), scale.toFloat())
        DisplayListPainter.draw(canvas, list, PaintContext(assets, scale.toFloat(), paths = paths))
        return bitmap
    }

    /** A page thumbnail (loads the page's elements when not given). Call off the main thread. */
    fun thumbnail(page: Page, width: Int, elements: List<Element>? = null, versionKey: String = page.updatedAt.toString()): Bitmap {
        val key = "thumb|${page.id}|$versionKey|$width|${page.paper.json}|${page.background.json}"
        previews.get(key)?.let { return it }
        val els = elements ?: runCatching { store.elements(page.id) }.getOrDefault(emptyList())
        // A page open in the editor shares its outlines (and their paths) instead of outlining the page again.
        val ink = liveInk(page.id)
        val bitmap = if (ink != null) renderPage(ink.displayList(page, els, emptySet()), page.paper, width, ink.paths)
        else renderPage(PageRenderer.displayList(page, els), page.paper, width)
        previews.put(key, bitmap)
        return bitmap
    }

    suspend fun thumbnailAsync(page: Page, width: Int, elements: List<Element>? = null, versionKey: String = page.updatedAt.toString()): Bitmap {
        thumbnailGate?.let { gate -> gate.await() }
        return withContext(dispatcher) { thumbnail(page, width, elements, versionKey) }
    }

    // MARK: Covers

    /** The cover of a notebook as a bitmap `width` px wide (page aspect). `firstPage` is drawn under a `none` cover. */
    fun cover(cover: CoverSpec, title: String, paper: PaperSpec, width: Int, firstPage: Page? = null): Bitmap {
        val key = "cover|${cover.json}|$title|${paper.width}x${paper.height}|$width|${firstPage?.id}|${firstPage?.updatedAt}"
        previews.get(key)?.let { return it }
        val size = CoverRenderer.coverSize(paper, width.toDouble())
        val imageSize = cover.imageAssetId?.let { assets.imageSize(it) }?.let { Size(it.first.toDouble(), it.second.toDouble()) }
        val list = CoverRenderer.displayList(cover, title, size, imageSize)
        val bitmap = Bitmap.createBitmap(max(1, width), max(1, size.height.roundToInt()), Bitmap.Config.ARGB_8888)
        val canvas = DeviceCanvas(bitmap)
        if (cover.design == dev.libreta.core.CoverDesign.NONE && firstPage != null) {
            val page = thumbnail(firstPage, width)
            canvas.drawBitmap(page, null, android.graphics.Rect(0, 0, bitmap.width, bitmap.height), android.graphics.Paint(android.graphics.Paint.FILTER_BITMAP_FLAG))
        }
        DisplayListPainter.draw(canvas, list, PaintContext(assets, 1f), fillBackground = cover.design != dev.libreta.core.CoverDesign.NONE)
        previews.put(key, bitmap)
        return bitmap
    }

    suspend fun coverAsync(cover: CoverSpec, title: String, paper: PaperSpec, width: Int, firstPage: Page? = null): Bitmap =
        withContext(dispatcher) { cover(cover, title, paper, width, firstPage) }

    fun clear() {
        tiles.evictAll()
        previews.evictAll()
        synchronized(tileVersions) { tileVersions.clear() }
        synchronized(previewVersions) { previewVersions.clear() }
    }

    companion object {
        const val TILE = 512

        private val versions = AtomicInteger(0)

        /**
         * A page drawing version never used before in this process (EditorModel bumps pages with it). Per-editor
         * counters starting at 0 would let a reopened notebook match tiles of an earlier visit (stale strokes).
         */
        /** Tests: while set, thumbnails wait for it (to see what holds them before they are drawn). */
        @Volatile var thumbnailGate: kotlinx.coroutines.CompletableDeferred<Unit>? = null

        fun nextVersion(): Int = versions.incrementAndGet()

        /** Zoom buckets: scales 2^(b/2) pixels per point. */
        fun bucket(scale: Double): Int = (ln(max(scale, 0.01)) / ln(2.0) * 2).roundToInt().coerceIn(-12, 12)

        fun bucketScale(b: Int): Double = 2.0.pow(b / 2.0)

        fun tileRange(from: Double, to: Double): IntRange = max(0, floor(from / TILE).toInt())..max(0, floor((to - 1e-6) / TILE).toInt())
    }
}
