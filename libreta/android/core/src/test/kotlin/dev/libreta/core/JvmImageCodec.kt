package dev.libreta.core

import java.awt.RenderingHints
import java.awt.image.BufferedImage
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import javax.imageio.IIOImage
import javax.imageio.ImageIO
import javax.imageio.ImageWriteParam
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * [ImageCodec] for JVM tests, over `javax.imageio` (PNG, JPEG, GIF, BMP, TIFF, WebP when a plugin is present). The
 * app installs its own codec over `BitmapFactory`; both follow the rules of [ImageCodec.reencode].
 */
object JvmImageCodec : ImageCodec {
    fun install() {
        ImageCodecs.codec = this
    }

    override fun inspect(data: ByteArray): ImageInfo? {
        val img = decode(data) ?: return null
        return ImageInfo(img.width, img.height, 1, img.colorModel.hasAlpha())
    }

    override fun reencode(data: ByteArray, sourceMime: String, maxSide: Int): EncodedImage {
        val info = ImageHeaders.read(data)
        var img = decode(data) ?: throw LibretaException.invalid("No se puede decodificar la imagen")
        img = oriented(img, info?.orientation ?: 1)
        val longest = max(img.width, img.height)
        if (longest > maxSide) {
            val s = maxSide.toDouble() / longest
            val w = max(1, (img.width * s).roundToInt())
            val h = max(1, (img.height * s).roundToInt())
            val scaled = BufferedImage(w, h, if (img.colorModel.hasAlpha()) BufferedImage.TYPE_INT_ARGB else BufferedImage.TYPE_INT_RGB)
            val g = scaled.createGraphics()
            g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BICUBIC)
            g.drawImage(img, 0, 0, w, h, null)
            g.dispose()
            img = scaled
        }
        val png = sourceMime == "image/png" ||
            sourceMime !in setOf("image/jpeg", "image/heic", "image/heif", "image/avif") && img.colorModel.hasAlpha()
        val out = ByteArrayOutputStream()
        if (png) {
            ImageIO.write(img, "png", out)
            return EncodedImage(out.toByteArray(), "image/png", img.width, img.height)
        }
        val rgb = if (img.type == BufferedImage.TYPE_INT_RGB) img else BufferedImage(img.width, img.height, BufferedImage.TYPE_INT_RGB).also {
            val g = it.createGraphics()
            g.color = java.awt.Color.WHITE
            g.fillRect(0, 0, img.width, img.height)
            g.drawImage(img, 0, 0, null)
            g.dispose()
        }
        val writer = ImageIO.getImageWritersByFormatName("jpeg").next()
        val param = writer.defaultWriteParam.apply {
            compressionMode = ImageWriteParam.MODE_EXPLICIT
            compressionQuality = ImageImport.JPEG_QUALITY.toFloat()
        }
        ImageIO.createImageOutputStream(out).use { stream ->
            writer.output = stream
            writer.write(null, IIOImage(rgb, null, null), param)
        }
        writer.dispose()
        return EncodedImage(out.toByteArray(), "image/jpeg", rgb.width, rgb.height)
    }

    private fun decode(data: ByteArray): BufferedImage? = try {
        ImageIO.read(ByteArrayInputStream(data))
    } catch (e: Exception) {
        null
    }

    /** EXIF orientation 1…8 applied (pixel by pixel: exact, no resampling). */
    private fun oriented(img: BufferedImage, orientation: Int): BufferedImage {
        if (orientation !in 2..8) return img
        val w = img.width
        val h = img.height
        val swap = orientation in 5..8
        val out = BufferedImage(
            if (swap) h else w, if (swap) w else h,
            if (img.colorModel.hasAlpha()) BufferedImage.TYPE_INT_ARGB else BufferedImage.TYPE_INT_RGB,
        )
        for (y in 0 until h) {
            for (x in 0 until w) {
                val (dx, dy) = when (orientation) {
                    2 -> (w - 1 - x) to y
                    3 -> (w - 1 - x) to (h - 1 - y)
                    4 -> x to (h - 1 - y)
                    5 -> y to x
                    6 -> (h - 1 - y) to x
                    7 -> (h - 1 - y) to (w - 1 - x)
                    else -> y to (w - 1 - x)
                }
                out.setRGB(dx, dy, img.getRGB(x, y))
            }
        }
        return out
    }
}
