package dev.lienzo.core

import org.apache.pdfbox.Loader
import org.apache.pdfbox.rendering.ImageType
import org.apache.pdfbox.rendering.PDFRenderer
import java.awt.Color
import java.awt.RenderingHints
import java.awt.geom.AffineTransform
import java.awt.image.BufferedImage
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import javax.imageio.IIOImage
import javax.imageio.ImageIO
import javax.imageio.ImageWriteParam

/**
 * [PreviewImagingBackend] for JVM tests: ImageIO decodes and encodes (JPEG, PNG, GIF, BMP), Java2D scales, PDFBox
 * rasterizes PDF pages. Android uses `AndroidPreviewImaging` (BitmapFactory, PdfRenderer) instead. Bytes differ from
 * the Swift core's (CoreGraphics), which is why the corpus pins re-encoded images by mime type and pixel size only.
 */
class JvmPreviewImaging : PreviewImagingBackend {
    companion object {
        /** Installs this backend unless the platform already has one (Android). */
        fun installIfNeeded() {
            if (PreviewImaging.backend == null) PreviewImaging.backend = JvmPreviewImaging()
        }
    }

    override fun downscale(data: ByteArray, orientation: Int, width: Int, height: Int): EncodedImage? {
        val source = runCatching { ImageIO.read(ByteArrayInputStream(data)) }.getOrNull() ?: return null
        val alpha = source.colorModel.hasAlpha()
        val upright = oriented(source, orientation, alpha)
        val scaled = scale(upright, width, height, alpha)
        return if (alpha) EncodedImage(png(scaled), "image/png") else EncodedImage(jpeg(scaled), "image/jpeg")
    }

    override fun renderPdfFirstPage(data: ByteArray, width: Int, height: Int): ByteArray? = runCatching {
        Loader.loadPDF(data).use { doc ->
            if (doc.numberOfPages < 1) return null
            val page = doc.getPage(0)
            val crop = page.cropBox
            val rotation = ((page.rotation % 360) + 360) % 360
            val sideways = rotation == 90 || rotation == 270
            val pw = if (sideways) crop.height else crop.width
            val ph = if (sideways) crop.width else crop.height
            // Rendered at the scale of the longest side (white background), then fitted to the exact size.
            val scale = maxOf(width / pw, height / ph)
            val page1 = PDFRenderer(doc).renderImage(0, scale, ImageType.RGB)
            jpeg(if (page1.width == width && page1.height == height) page1 else draw(page1, width, height, alpha = false))
        }
    }.getOrNull()

    private fun canvas(w: Int, h: Int, alpha: Boolean) =
        BufferedImage(w, h, if (alpha) BufferedImage.TYPE_INT_ARGB else BufferedImage.TYPE_INT_RGB)

    /** EXIF orientation applied. */
    private fun oriented(src: BufferedImage, orientation: Int, alpha: Boolean): BufferedImage {
        if (orientation !in 2..8) return src
        val w = src.width.toDouble()
        val h = src.height.toDouble()
        val t = AffineTransform()
        when (orientation) {
            2 -> { t.translate(w, 0.0); t.scale(-1.0, 1.0) }
            3 -> { t.translate(w, h); t.rotate(Math.PI) }
            4 -> { t.translate(0.0, h); t.scale(1.0, -1.0) }
            5 -> { t.rotate(Math.PI / 2); t.scale(1.0, -1.0) }
            6 -> { t.translate(h, 0.0); t.rotate(Math.PI / 2) }
            7 -> { t.translate(h, w); t.rotate(-Math.PI / 2); t.scale(1.0, -1.0) }
            8 -> { t.translate(0.0, w); t.rotate(-Math.PI / 2) }
        }
        val sideways = orientation in 5..8
        val out = canvas(if (sideways) src.height else src.width, if (sideways) src.width else src.height, alpha)
        val g = out.createGraphics()
        try {
            g.drawImage(src, t, null)
        } finally {
            g.dispose()
        }
        return out
    }

    /** High-quality downscale: halving steps, then one bicubic step to the exact size. */
    private fun scale(src: BufferedImage, width: Int, height: Int, alpha: Boolean): BufferedImage {
        var current = src
        var w = src.width
        var h = src.height
        while (w / 2 >= width && h / 2 >= height) {
            w /= 2; h /= 2
            current = draw(current, w, h, alpha)
        }
        return draw(current, width, height, alpha)
    }

    private fun draw(src: BufferedImage, w: Int, h: Int, alpha: Boolean): BufferedImage {
        val out = canvas(w, h, alpha)
        val g = out.createGraphics()
        try {
            if (!alpha) { g.color = Color.WHITE; g.fillRect(0, 0, w, h) }
            g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BICUBIC)
            g.setRenderingHint(RenderingHints.KEY_RENDERING, RenderingHints.VALUE_RENDER_QUALITY)
            g.drawImage(src, 0, 0, w, h, null)
        } finally {
            g.dispose()
        }
        return out
    }

    private fun jpeg(image: BufferedImage): ByteArray {
        val writer = ImageIO.getImageWritersByFormatName("jpeg").next()
        val out = ByteArrayOutputStream()
        ImageIO.createImageOutputStream(out).use { stream ->
            writer.output = stream
            val param = writer.defaultWriteParam.apply {
                compressionMode = ImageWriteParam.MODE_EXPLICIT
                compressionQuality = PreviewImaging.JPEG_QUALITY.toFloat()
            }
            writer.write(null, IIOImage(image, null, null), param)
            writer.dispose()
        }
        return out.toByteArray()
    }

    private fun png(image: BufferedImage): ByteArray = ByteArrayOutputStream().also { ImageIO.write(image, "png", it) }.toByteArray()
}
