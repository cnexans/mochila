package dev.lienzo.app

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Matrix
import android.graphics.drawable.BitmapDrawable
import coil.ImageLoader
import coil.ImageLoaderFactory
import coil.decode.DecodeResult
import coil.decode.Decoder
import coil.decode.ImageSource
import coil.decode.SvgDecoder
import coil.fetch.SourceResult
import coil.request.Options
import coil.size.Dimension
import coil.size.Size
import kotlinx.coroutines.runInterruptible
import okio.BufferedSource
import okio.ByteString.Companion.toByteString
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.channels.FileChannel

/**
 * The app's process. Its only job is Coil's image loader: the cores accept TIFF and SVG as images (the Mac stores
 * pasted TIFF and `.svg` files as they are), which Android's decoders cannot read, so image cards add a TIFF
 * decoder ([TiffImageDecoder]) and an SVG one ([SvgImageDecoderFactory]) to the platform's.
 */
class LienzoApplication : Application(), ImageLoaderFactory {
    override fun onCreate() {
        super.onCreate()
        // Sync between the user's devices: builds the controller and its lifecycle hooks for every entry point (the
        // share sheet included); nothing runs until consent.
        dev.lienzo.app.sync.SyncServices.start(this)
    }

    override fun newImageLoader(): ImageLoader = ImageDecoders.imageLoader(this)
}

object ImageDecoders {
    fun imageLoader(app: Application): ImageLoader = ImageLoader.Builder(app)
        .components {
            add(TiffImageDecoder.Factory())
            add(SvgImageDecoderFactory())
        }
        .build()

    /**
     * Whether the first bytes are an SVG document, by the cores' rule (`AssetInspector.mimeType`: the text has
     * `<svg`), made a little more lenient: a byte order mark or whitespace may come first, `<svg` may come after a
     * long prolog (the first 4 KB are searched), and invalid UTF-8 does not hide it. Binary formats never start
     * with `<`.
     */
    fun isSvg(head: ByteArray): Boolean {
        val text = String(head, Charsets.UTF_8).removePrefix("﻿").trimStart()
        return text.startsWith("<") && text.contains("<svg")
    }

    const val SVG_SNIFF_BYTES = 4096L
}

/** SVG image cards (AndroidSVG through coil-svg), recognized by content: asset files have no extension or MIME type. */
class SvgImageDecoderFactory : Decoder.Factory {
    override fun create(result: SourceResult, options: Options, imageLoader: ImageLoader): Decoder? {
        if (result.mimeType != "image/svg+xml" && !ImageDecoders.isSvg(head(result.source.source(), ImageDecoders.SVG_SNIFF_BYTES))) return null
        return SvgDecoder(result.source, options)
    }

    private fun head(source: BufferedSource, max: Long): ByteArray {
        val peek = source.peek()
        peek.request(max)
        return peek.buffer.let { it.readByteArray(minOf(it.size, max)) }
    }
}

/**
 * TIFF image cards ([Tiff]): the file is memory-mapped (asset files) rather than read onto the heap, and big
 * images are subsampled to the size Coil asks for, like BitmapFactory's `inSampleSize`.
 */
class TiffImageDecoder(private val source: ImageSource, private val options: Options) : Decoder {
    override suspend fun decode(): DecodeResult = runInterruptible {
        val data = buffer()
        val (w, h, orientation) = Tiff.size(data)
        val swapped = orientation in 5..8
        val (targetW, targetH) = target(options.size)
        val sample = Tiff.sampleFor(w, h, if (swapped) targetH else targetW, if (swapped) targetW else targetH)
        val raster = Tiff.decode(data, sample)
        val bitmap = Bitmap.createBitmap(raster.width, raster.height, Bitmap.Config.ARGB_8888)
        bitmap.setPixels(raster.pixels, 0, raster.width, 0, 0, raster.width, raster.height)
        DecodeResult(BitmapDrawable(options.context.resources, oriented(bitmap, raster.orientation)), isSampled = sample > 1)
    }

    private fun buffer(): ByteBuffer {
        val file = source.fileOrNull()?.toFile()
        if (file != null) {
            RandomAccessFile(file, "r").use { f -> return f.channel.map(FileChannel.MapMode.READ_ONLY, 0, f.length()) }
        }
        return ByteBuffer.wrap(source.source().readByteArray())
    }

    private fun target(size: Size): Pair<Int, Int> {
        fun px(d: Dimension) = (d as? Dimension.Pixels)?.px ?: 0
        return px(size.width) to px(size.height)
    }

    /** Applies the TIFF Orientation tag (EXIF numbering), as the cores do for the card's size. */
    private fun oriented(bitmap: Bitmap, orientation: Int): Bitmap {
        if (orientation == 1) return bitmap
        val m = Matrix()
        when (orientation) {
            2 -> m.setScale(-1f, 1f)
            3 -> m.setRotate(180f)
            4 -> m.setScale(1f, -1f)
            5 -> { m.setRotate(90f); m.postScale(-1f, 1f) }
            6 -> m.setRotate(90f)
            7 -> { m.setRotate(-90f); m.postScale(-1f, 1f) }
            8 -> m.setRotate(-90f)
        }
        val out = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, m, true)
        if (out !== bitmap) bitmap.recycle()
        return out
    }

    class Factory : Decoder.Factory {
        override fun create(result: SourceResult, options: Options, imageLoader: ImageLoader): Decoder? {
            val source = result.source.source()
            if (!source.rangeEquals(0, LITTLE) && !source.rangeEquals(0, BIG)) return null
            return TiffImageDecoder(result.source, options)
        }

        private companion object {
            val LITTLE = byteArrayOf(0x49, 0x49, 0x2A, 0x00).toByteString()
            val BIG = byteArrayOf(0x4D, 0x4D, 0x00, 0x2A).toByteString()
        }
    }
}
