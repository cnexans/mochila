package dev.libreta.app

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Matrix
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.util.LruCache
import dev.libreta.core.BlendMode
import dev.libreta.core.DisplayItem
import dev.libreta.core.DisplayLayer
import dev.libreta.core.DisplayList
import dev.libreta.core.FillRule
import dev.libreta.core.GrainTexture
import dev.libreta.core.InkGeometry
import dev.libreta.core.LibretaStore
import dev.libreta.core.PathCommand
import dev.libreta.core.Rect
import dev.libreta.core.VectorPath
import dev.libreta.core.asset
import dev.libreta.core.assetFile
import java.io.File
import java.util.IdentityHashMap
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import android.graphics.BlendMode as AndroidBlendMode
import android.graphics.Paint as AndroidPaint

/** Image and PDF bytes a display list refers to (by asset id). */
interface PaintAssets {
    /** The image decoded with its longest side about `maxPixels` (never above the original); null when missing. */
    fun image(assetId: String, maxPixels: Int): Bitmap?

    /** Original size of an image asset in pixels. */
    fun imageSize(assetId: String): Pair<Int, Int>?

    /** The asset's file (PDF backgrounds). */
    fun file(assetId: String): File?
}

/** Assets of a library, decoded on demand and cached (by asset and resolution). */
class StoreAssets(private val store: LibretaStore) : PaintAssets {
    private val bitmaps = object : LruCache<String, Bitmap>(48 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
    }
    private val sizes = HashMap<String, Pair<Int, Int>?>()

    override fun imageSize(assetId: String): Pair<Int, Int>? = synchronized(sizes) {
        sizes.getOrPut(assetId) {
            store.asset(assetId)?.let { a -> if (a.width != null && a.height != null) a.width!! to a.height!! else null }
        }
    }

    override fun file(assetId: String): File? = store.assetFile(assetId).takeIf { it.isFile }

    override fun image(assetId: String, maxPixels: Int): Bitmap? {
        val (w, h) = imageSize(assetId) ?: return null
        var sample = 1
        while (max(w, h) / (sample * 2) >= maxPixels && sample < 64) sample *= 2
        val key = "$assetId@$sample"
        bitmaps.get(key)?.let { return it }
        val f = file(assetId) ?: return null
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        val bitmap = runCatching { BitmapFactory.decodeFile(f.path, opts) }.getOrNull() ?: return null
        bitmaps.put(key, bitmap)
        return bitmap
    }
}

/** How a display list is drawn: device pixels per page point (resolution of grain, images, PDF pages) and where. */
class PaintContext(
    val assets: PaintAssets?,
    val pixelsPerPoint: Float,
    /** PDF export: PDF backgrounds as a 300-dpi raster (the Android PDF canvas cannot host PdfRenderer output). */
    val pdfRaster: Boolean = false,
    val paths: PathCache? = null,
) {
    companion object {
        val vector = PaintContext(null, 2f)
    }
}

/** Android paths built once per core path (display lists of a page are kept while the page does not change). */
class PathCache {
    private class Built(val path: Path, val bounds: RectF)

    private val map = IdentityHashMap<VectorPath, Built>()

    private fun built(p: VectorPath): Built = synchronized(map) { map[p] } ?: run {
        val path = DisplayListPainter.path(p)
        val bounds = RectF().also { path.computeBounds(it, true) }
        synchronized(map) { map.getOrPut(p) { Built(path, bounds) } }
    }

    fun get(p: VectorPath): Path = built(p).path

    /** The path's control-point bounds in page points (culling against a tile's clip). */
    fun bounds(p: VectorPath): RectF = built(p).bounds

    /** Keeps only the paths of `live` (by identity): paths of erased or changed strokes are let go. */
    fun retain(live: Set<VectorPath>) = synchronized(map) { map.keys.retainAll { it in live } }

    val size: Int get() = synchronized(map) { map.size }
}

/**
 * Draws the core's display lists on an Android `Canvas` (docs/CORE_API.md "Render"): the four layers in order —
 * paper, background (PDF page / image), highlighter (multiplied onto what is below), content — with the canvas in page
 * points. The same code draws pages on screen (tiles), thumbnails, covers and PDF/PNG exports.
 */
object DisplayListPainter {
    fun draw(canvas: Canvas, list: DisplayList, ctx: PaintContext, fillBackground: Boolean = true) {
        if (fillBackground) {
            val p = AndroidPaint()
            p.color = list.background.argb
            canvas.drawRect(0f, 0f, list.size.width.toFloat(), list.size.height.toFloat(), p)
        }
        for (layer in DisplayLayer.values()) {
            val items = list.layers[layer] ?: continue
            if (items.isEmpty()) continue
            if (layer == DisplayLayer.HIGHLIGHTER) {
                // The layer is composited with its items' blend: multiply, but normal on dark paper without a
                // background (`PageRenderer.highlighterBlend`, review round 3), where multiply hides the highlight.
                canvas.saveLayer(null, layerPaint(highlighterLayerBlend(items)))
                drawItems(canvas, items, ctx.assets, ctx)
                canvas.restore()
            } else {
                drawItems(canvas, items, ctx.assets, ctx)
            }
        }
    }

    /**
     * How the highlighter layer goes onto the page: the blend the core gave its fills (`PageRenderer.highlighterBlend`:
     * normal on «Negra» and other dark paper without a background, multiply elsewhere). Multiply when any fill asks for it.
     */
    fun highlighterLayerBlend(items: List<DisplayItem>): BlendMode {
        var any = false
        fun visit(list: List<DisplayItem>): Boolean {
            for (item in list) when (item) {
                is DisplayItem.Fill -> { any = true; if (item.paint.blend == BlendMode.MULTIPLY) return true }
                is DisplayItem.Clipped -> if (visit(item.items)) return true
                else -> {}
            }
            return false
        }
        return if (visit(items) || !any) BlendMode.MULTIPLY else BlendMode.NORMAL
    }

    /** A `saveLayer` paint compositing with [blend]. */
    fun layerPaint(blend: BlendMode): AndroidPaint =
        AndroidPaint().apply { if (blend == BlendMode.MULTIPLY) blendMode = AndroidBlendMode.MULTIPLY }

    fun drawItems(canvas: Canvas, items: List<DisplayItem>, assets: PaintAssets?, ctx: PaintContext) {
        for (item in items) drawItem(canvas, item, assets ?: ctx.assets, ctx)
    }

    fun drawItem(canvas: Canvas, item: DisplayItem, assets: PaintAssets?, ctx: PaintContext) {
        when (item) {
            is DisplayItem.Fill -> {
                // Fills outside the clip (a tile shows a small part of the page) cost nothing: no path, no grain.
                if (rejected(canvas, item.path, 0f, ctx)) return
                val path = ctx.paths?.get(item.path) ?: path(item.path)
                val paint = AndroidPaint(AndroidPaint.ANTI_ALIAS_FLAG)
                val c = item.paint.color
                val alpha = (c.a * item.paint.opacity).roundToInt().coerceIn(0, 255)
                paint.color = (alpha shl 24) or (c.r shl 16) or (c.g shl 8) or c.b
                item.paint.grain?.let { g ->
                    item.path.controlBounds?.let { b -> grainShader(g, b, ctx.pixelsPerPoint, path, item.path.commands.size)?.let { paint.shader = it } }
                }
                if (item.paint.blend == BlendMode.MULTIPLY) paint.blendMode = AndroidBlendMode.MULTIPLY
                canvas.drawPath(path, paint)
            }
            is DisplayItem.Stroke -> {
                if (rejected(canvas, item.path, item.style.width.toFloat(), ctx)) return
                val path = ctx.paths?.get(item.path) ?: path(item.path)
                val paint = AndroidPaint(AndroidPaint.ANTI_ALIAS_FLAG)
                paint.style = AndroidPaint.Style.STROKE
                paint.strokeWidth = item.style.width.toFloat()
                paint.color = item.style.color.argb
                if (item.style.dash.size >= 2) paint.pathEffect = DashPathEffect(item.style.dash.map { it.toFloat() }.toFloatArray(), 0f)
                canvas.drawPath(path, paint)
            }
            is DisplayItem.PdfPage -> drawPdfPage(canvas, item, assets, ctx)
            is DisplayItem.Image -> drawImage(canvas, item, assets, ctx)
            is DisplayItem.Text -> TextBoxPainter.draw(canvas, item.item.data)
            is DisplayItem.Label -> TextBoxPainter.drawLabel(canvas, item.text, item.frame, item.size, item.color, item.weight)
            is DisplayItem.Clipped -> {
                canvas.save()
                canvas.clipPath(ctx.paths?.get(item.path) ?: path(item.path))
                drawItems(canvas, item.items, assets, ctx)
                canvas.restore()
            }
        }
    }

    private val cull = ThreadLocal.withInitial { RectF() }

    /** Whether a path (grown by `outset` points) lies entirely outside the canvas's clip. */
    private fun rejected(canvas: Canvas, p: VectorPath, outset: Float, ctx: PaintContext): Boolean {
        val r = cull.get()!!
        val cached = ctx.paths?.bounds(p)
        if (cached != null) r.set(cached) else {
            val b = p.controlBounds ?: return false
            r.set(b.x.toFloat(), b.y.toFloat(), (b.x + b.w).toFloat(), (b.y + b.h).toFloat())
        }
        if (outset > 0f) r.inset(-outset, -outset)
        // An empty rectangle (a dot, a straight hairline) is grown by a hair so quickReject sees its area.
        if (r.width() <= 0f || r.height() <= 0f) r.inset(-0.5f, -0.5f)
        return canvas.quickReject(r)
    }

    /** Which pixels of a `w`×`h` grid over `bounds` (at `res` px/pt) the path covers, dilated by 1.5 px. */
    private fun coverage(path: Path, bounds: Rect, res: Double, w: Int, h: Int): ByteArray {
        val mask = Bitmap.createBitmap(w, h, Bitmap.Config.ALPHA_8)
        val c = Canvas(mask)
        c.scale(res.toFloat(), res.toFloat())
        c.translate(-bounds.x.toFloat(), -bounds.y.toFloat())
        val paint = AndroidPaint(AndroidPaint.ANTI_ALIAS_FLAG).apply {
            style = AndroidPaint.Style.FILL_AND_STROKE
            strokeWidth = (3 / res).toFloat()
        }
        c.drawPath(path, paint)
        val bytes = ByteArray(mask.rowBytes * h)
        mask.copyPixelsToBuffer(java.nio.ByteBuffer.wrap(bytes))
        mask.recycle()
        if (mask.rowBytes == w) return bytes
        val out = ByteArray(w * h)
        for (j in 0 until h) System.arraycopy(bytes, j * mask.rowBytes, out, j * w, w)
        return out
    }

    fun path(p: VectorPath): Path {
        val out = Path()
        out.fillType = if (p.fillRule == FillRule.EVEN_ODD) Path.FillType.EVEN_ODD else Path.FillType.WINDING
        for (c in p.commands) {
            when (c) {
                is PathCommand.Move -> out.moveTo(c.p.x.toFloat(), c.p.y.toFloat())
                is PathCommand.Line -> out.lineTo(c.p.x.toFloat(), c.p.y.toFloat())
                is PathCommand.Quad -> out.quadTo(c.control.x.toFloat(), c.control.y.toFloat(), c.to.x.toFloat(), c.to.y.toFloat())
                is PathCommand.Cubic -> out.cubicTo(
                    c.control1.x.toFloat(), c.control1.y.toFloat(), c.control2.x.toFloat(), c.control2.y.toFloat(),
                    c.to.x.toFloat(), c.to.y.toFloat(),
                )
                PathCommand.Close -> out.close()
            }
        }
        return out
    }

    fun rectF(r: Rect) = RectF(r.x.toFloat(), r.y.toFloat(), (r.x + r.w).toFloat(), (r.y + r.h).toFloat())

    // MARK: Images

    private fun drawImage(canvas: Canvas, item: DisplayItem.Image, assets: PaintAssets?, ctx: PaintContext) {
        val a = assets ?: return
        val (w, h) = a.imageSize(item.assetId) ?: return
        val crop = item.crop
        val cropW = crop?.w ?: w.toDouble()
        val cropH = crop?.h ?: h.toDouble()
        if (cropW <= 0 || cropH <= 0) return
        // Resolution: the frame's size on the device, scaled up to the whole image when cropped.
        val onDevice = max(item.frame.w, item.frame.h) * ctx.pixelsPerPoint * max(w / cropW, h / cropH)
        val bitmap = a.image(item.assetId, max(64, onDevice.roundToInt())) ?: return
        val k = bitmap.width.toDouble() / w
        val src = if (crop != null) {
            android.graphics.Rect(
                floor(crop.x * k).toInt().coerceIn(0, bitmap.width), floor(crop.y * k).toInt().coerceIn(0, bitmap.height),
                ceil((crop.x + crop.w) * k).toInt().coerceIn(0, bitmap.width), ceil((crop.y + crop.h) * k).toInt().coerceIn(0, bitmap.height),
            )
        } else null
        val paint = AndroidPaint(AndroidPaint.FILTER_BITMAP_FLAG or AndroidPaint.ANTI_ALIAS_FLAG)
        canvas.save()
        if (item.rotation != 0.0) {
            canvas.rotate(item.rotation.toFloat(), (item.frame.x + item.frame.w / 2).toFloat(), (item.frame.y + item.frame.h / 2).toFloat())
        }
        canvas.drawBitmap(bitmap, src, rectF(item.frame), paint)
        canvas.restore()
    }

    // MARK: PDF pages

    private fun drawPdfPage(canvas: Canvas, item: DisplayItem.PdfPage, assets: PaintAssets?, ctx: PaintContext) {
        val file = assets?.file(item.assetId) ?: return
        val r = item.rect
        if (r.w <= 0 || r.h <= 0) return
        if (ctx.pdfRaster || canvas !is DeviceCanvas) {
            // 300 dpi (export) or the context's resolution: one bitmap of the page stretched to its rectangle.
            val ppp = if (ctx.pdfRaster) 300f / 72f else ctx.pixelsPerPoint
            val total = r.w * r.h * ppp * ppp
            val k = if (total > 40e6) kotlin.math.sqrt(40e6 / total) else 1.0
            val bw = max(1, (r.w * ppp * k).roundToInt())
            val bh = max(1, (r.h * ppp * k).roundToInt())
            val bitmap = PdfPages.pageBitmap(file, item.pageIndex, bw, bh) ?: return
            canvas.drawBitmap(bitmap, null, rectF(r), AndroidPaint(AndroidPaint.FILTER_BITMAP_FLAG))
            bitmap.recycle()
            return
        }
        // On screen (tiles): render exactly the visible part at device resolution.
        val m = canvas.deviceMatrix
        val dev = RectF(rectF(r))
        m.mapRect(dev)
        val clip = RectF(0f, 0f, canvas.width.toFloat(), canvas.height.toFloat())
        if (!dev.intersect(clip)) return
        val left = floor(dev.left).toInt()
        val top = floor(dev.top).toInt()
        val bw = ceil(dev.right).toInt() - left
        val bh = ceil(dev.bottom).toInt() - top
        if (bw <= 0 || bh <= 0) return
        val bitmap = Bitmap.createBitmap(bw, bh, Bitmap.Config.ARGB_8888)
        val ok = PdfPages.render(file, item.pageIndex, bitmap) { pw, ph ->
            Matrix().apply {
                setScale((r.w / pw).toFloat(), (r.h / ph).toFloat())
                postTranslate(r.x.toFloat(), r.y.toFloat())
                postConcat(m)
                postTranslate(-left.toFloat(), -top.toFloat())
            }
        }
        if (ok) {
            canvas.save()
            canvas.setMatrix(Matrix())
            canvas.drawBitmap(bitmap, left.toFloat(), top.toFloat(), null)
            canvas.restore()
        }
        bitmap.recycle()
    }

    // MARK: Pencil grain

    private val grains = object : LruCache<String, Bitmap>(16 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
    }

    /**
     * The pencil grain as an alpha mask over the stroke's bounds ([InkGeometry.grainAlpha] sampled per pixel at up to
     * 3 px/pt, at most 1.5 Mpx), used as the fill's shader: the paint color modulated by the grain.
     */
    private fun grainShader(g: GrainTexture, bounds: Rect, pixelsPerPoint: Float, path: Path? = null, commands: Int = 0): Shader? {
        if (bounds.w <= 0 || bounds.h <= 0) return null
        var res = min(3.0, max(0.5, pixelsPerPoint.toDouble()))
        val area = bounds.w * bounds.h * res * res
        if (area > 1.5e6) res *= kotlin.math.sqrt(1.5e6 / area)
        val w = max(1, ceil(bounds.w * res).toInt())
        val h = max(1, ceil(bounds.h * res).toInt())
        val key = "${g.seed}|${g.scale}|${g.strength}|${bounds.x}|${bounds.y}|$w|$h|$commands|${g.pressure?.hashCode()}"
        val bitmap = grains.get(key) ?: run {
            // Only the pixels the stroke covers (grown by 1.5 px, so filtering at its edge reads computed values) are
            // worth the noise: a scribble covers a small part of its bounds (review round 5: the grain of 800 pencil
            // strokes held the first tiles of a heavy page for seconds).
            val covered = path?.let { coverage(it, bounds, res, w, h) }
            val bytes = ByteArray(w * h)
            for (j in 0 until h) {
                val y = bounds.y + (j + 0.5) / res
                for (i in 0 until w) {
                    if (covered != null && covered[j * w + i].toInt() == 0) continue
                    val x = bounds.x + (i + 0.5) / res
                    bytes[j * w + i] = (InkGeometry.grainAlpha(x, y, g) * 255).roundToInt().coerceIn(0, 255).toByte()
                }
            }
            val b = Bitmap.createBitmap(w, h, Bitmap.Config.ALPHA_8)
            b.copyPixelsFromBuffer(java.nio.ByteBuffer.wrap(bytes))
            grains.put(key, b)
            b
        }
        val shader = BitmapShader(bitmap, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        shader.setLocalMatrix(Matrix().apply {
            setScale((bounds.w / w).toFloat(), (bounds.h / h).toFloat())
            postTranslate(bounds.x.toFloat(), bounds.y.toFloat())
        })
        return shader
    }
}

/** A canvas drawing into a bitmap whose matrix maps page points to its pixels (tiles, thumbnails, PNG export). */
class DeviceCanvas(bitmap: Bitmap) : Canvas(bitmap) {
    /** The current page → bitmap-pixel matrix. */
    val deviceMatrix: Matrix
        @Suppress("DEPRECATION") get() = Matrix().also { getMatrix(it) }
}
