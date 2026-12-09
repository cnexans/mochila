package dev.libreta.app

import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.util.LruCache
import dev.libreta.core.CoverRenderer
import dev.libreta.core.CoverSpec
import dev.libreta.core.DisplayList
import dev.libreta.core.Element
import dev.libreta.core.LibretaStore
import dev.libreta.core.Page
import dev.libreta.core.PageRenderer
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

/** One page as drawn: its display list (from the core) and the Android paths built from it. */
class PageScene(val page: Page, val elements: List<Element>, val excluded: Set<String>, val version: Int) {
    val list: DisplayList by lazy { PageRenderer.displayList(page, elements, RenderOptions(excludedElementIds = excluded)) }
    val paths = PathCache()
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

    private class Job(val priority: Int, val seq: Long, val key: Any, val run: () -> Unit) : Runnable, Comparable<Job> {
        override fun run() = run.invoke()
        override fun compareTo(other: Job) = if (priority != other.priority) priority - other.priority else (seq - other.seq).toInt()
    }

    private val pool = ThreadPoolExecutor(
        2, 2, 30, TimeUnit.SECONDS, PriorityBlockingQueue<Runnable>(),
    ) { r -> Thread(r, "libreta-render").apply { isDaemon = true; priority = Thread.NORM_PRIORITY - 1 } }
    private val pending = HashSet<Any>()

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

    private fun submit(key: Any, priority: Int, work: () -> Unit) {
        synchronized(pending) { if (!pending.add(key)) return }
        pool.execute(Job(priority, sequence.incrementAndGet(), key) {
            try {
                work()
            } catch (_: Throwable) {
            } finally {
                synchronized(pending) { pending.remove(key) }
            }
        })
    }

    // MARK: Tiles

    fun tile(key: TileKey): Bitmap? = tiles.get(key)

    /** Any cached tile of the page at that bucket and position (an older version while the new one renders). */
    fun staleTile(pageId: String, bucket: Int, tx: Int, ty: Int, newest: Int): Bitmap? =
        newestBelow(tileVersions, "$pageId|$bucket|$tx|$ty", newest) { v -> tiles.get(TileKey(pageId, v, bucket, tx, ty)) }

    fun requestTile(key: TileKey, scene: PageScene, priority: Int, done: () -> Unit) {
        submit(key, priority) {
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
        submit(key, priority) {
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
        val bitmap = renderPage(PageRenderer.displayList(page, els), page.paper, width)
        previews.put(key, bitmap)
        return bitmap
    }

    suspend fun thumbnailAsync(page: Page, width: Int, elements: List<Element>? = null, versionKey: String = page.updatedAt.toString()): Bitmap =
        withContext(dispatcher) { thumbnail(page, width, elements, versionKey) }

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
        fun nextVersion(): Int = versions.incrementAndGet()

        /** Zoom buckets: scales 2^(b/2) pixels per point. */
        fun bucket(scale: Double): Int = (ln(max(scale, 0.01)) / ln(2.0) * 2).roundToInt().coerceIn(-12, 12)

        fun bucketScale(b: Int): Double = 2.0.pow(b / 2.0)

        fun tileRange(from: Double, to: Double): IntRange = max(0, floor(from / TILE).toInt())..max(0, floor((to - 1e-6) / TILE).toInt())
    }
}
