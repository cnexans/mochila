package dev.lienzo.core

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * [PreviewImagingBackend] on Android: `BitmapFactory` decodes (every format the device reads: JPEG, PNG, GIF, WebP,
 * HEIF, AVIF, BMP, ICO), `Canvas` scales with filtering, `Bitmap.compress` encodes, and `PdfRenderer` rasterizes PDF
 * pages. Compiled against android.jar (compileOnly) and instantiated by [PreviewImaging] only on Android, so the
 * JVM build of :core never touches these classes.
 */
class AndroidPreviewImaging : PreviewImagingBackend {
    override fun downscale(data: ByteArray, orientation: Int, width: Int, height: Int): EncodedImage? {
        // Decode at the smallest power-of-two reduction that stays above the target (sharper and lighter).
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val sideways = orientation in 5..8
        val needW = if (sideways) height else width
        val needH = if (sideways) width else height
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= needW && bounds.outHeight / (sample * 2) >= needH) sample *= 2
        val source = BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }) ?: return null
        try {
            val alpha = source.hasAlpha()
            val out = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            try {
                if (!alpha) out.eraseColor(Color.WHITE)
                val canvas = Canvas(out)
                val m = Matrix()
                // Map the decoded image (sw×sh) onto the oriented target (width×height).
                val sw = source.width.toFloat()
                val sh = source.height.toFloat()
                m.postConcat(orientationMatrix(orientation, sw, sh))
                val ow = if (sideways) sh else sw
                val oh = if (sideways) sw else sh
                m.postScale(width / ow, height / oh)
                canvas.drawBitmap(source, m, Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG))
                val bytes = ByteArrayOutputStream()
                val ok = if (alpha) out.compress(Bitmap.CompressFormat.PNG, 100, bytes)
                else out.compress(Bitmap.CompressFormat.JPEG, (PreviewImaging.JPEG_QUALITY * 100).toInt(), bytes)
                if (!ok) return null
                return EncodedImage(bytes.toByteArray(), if (alpha) "image/png" else "image/jpeg")
            } finally {
                out.recycle()
            }
        } finally {
            source.recycle()
        }
    }

    /** EXIF orientation as a matrix from the stored pixels (w×h) to the upright image, anchored at the origin. */
    private fun orientationMatrix(orientation: Int, w: Float, h: Float): Matrix = Matrix().apply {
        when (orientation) {
            2 -> { postScale(-1f, 1f); postTranslate(w, 0f) }
            3 -> { postRotate(180f); postTranslate(w, h) }
            4 -> { postScale(1f, -1f); postTranslate(0f, h) }
            5 -> { postRotate(90f); postScale(-1f, 1f) } // transpose
            6 -> { postRotate(90f); postTranslate(h, 0f) }
            7 -> { postRotate(-90f); postScale(-1f, 1f); postTranslate(h, w) } // transverse
            8 -> { postRotate(-90f); postTranslate(0f, w) }
            else -> {}
        }
    }

    override fun renderPdfFirstPage(data: ByteArray, width: Int, height: Int): ByteArray? {
        // PdfRenderer reads a seekable file descriptor.
        val file = File.createTempFile("lienzo-preview", ".pdf")
        try {
            file.writeBytes(data)
            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
                PdfRenderer(fd).use { renderer ->
                    if (renderer.pageCount < 1) return null
                    renderer.openPage(0).use { page ->
                        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                        try {
                            bitmap.eraseColor(Color.WHITE)
                            // No transform: the page (crop box, rotation applied) is scaled to fill the bitmap.
                            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                            val bytes = ByteArrayOutputStream()
                            if (!bitmap.compress(Bitmap.CompressFormat.JPEG, (PreviewImaging.JPEG_QUALITY * 100).toInt(), bytes)) return null
                            return bytes.toByteArray()
                        } finally {
                            bitmap.recycle()
                        }
                    }
                }
            }
        } catch (_: Exception) {
            return null
        } finally {
            file.delete()
        }
    }
}
