package dev.libreta.app

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.media.ExifInterface
import dev.libreta.core.EncodedImage
import dev.libreta.core.ImageCodec
import dev.libreta.core.ImageInfo
import dev.libreta.core.ImageImport
import dev.libreta.core.LibretaErrorCode
import dev.libreta.core.LibretaException
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * The core's [ImageCodec] over the platform decoders (docs/ANDROID_NOTES.md "Platform seams"): `ImageDecoder`
 * applies the EXIF orientation and decodes HEIC/AVIF/WebP/GIF/BMP; `Bitmap.compress` writes PNG (alpha kept) or
 * JPEG 0.9. The core decides when to re-encode (PNG/JPEG within the limits keep their bytes).
 */
object AndroidImageCodec : ImageCodec {
    override fun inspect(data: ByteArray): ImageInfo? {
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, opts)
        var w = opts.outWidth
        var h = opts.outHeight
        if (w <= 0 || h <= 0) {
            // Formats BitmapFactory cannot size (some AVIF): ask ImageDecoder for the header only.
            val size = runCatching {
                var s: android.util.Size? = null
                ImageDecoder.decodeDrawable(ImageDecoder.createSource(ByteBuffer.wrap(data))) { d, info, _ ->
                    s = info.size
                    d.setTargetSize(1, 1)
                }
                s
            }.getOrNull() ?: return null
            w = size.width
            h = size.height
        }
        val orientation = runCatching {
            ExifInterface(ByteArrayInputStream(data)).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1)
        }.getOrDefault(1).takeIf { it in 1..8 } ?: 1
        return ImageInfo(w, h, orientation, null)
    }

    override fun reencode(data: ByteArray, sourceMime: String, maxSide: Int): EncodedImage {
        val bitmap = try {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(data))) { d, info, _ ->
                d.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val longest = max(info.size.width, info.size.height)
                if (info.size.width.toLong() * info.size.height > ImageImport.MAX_INPUT_PIXELS) {
                    throw LibretaException(LibretaErrorCode.INVALID, "La imagen es demasiado grande", null)
                }
                if (longest > maxSide) {
                    val k = maxSide.toDouble() / longest
                    d.setTargetSize(
                        max(1, (info.size.width * k).roundToInt()),
                        max(1, (info.size.height * k).roundToInt()),
                    )
                }
            }
        } catch (e: LibretaException) {
            throw e
        } catch (e: Exception) {
            throw LibretaException(LibretaErrorCode.INVALID, "El archivo no es una imagen compatible", null)
        }
        try {
            val png = when (sourceMime) {
                "image/png" -> true
                "image/jpeg", "image/heic", "image/heif", "image/avif" -> false
                else -> bitmap.hasAlpha()
            }
            val out = ByteArrayOutputStream()
            bitmap.compress(if (png) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG, if (png) 100 else 90, out)
            return EncodedImage(out.toByteArray(), if (png) "image/png" else "image/jpeg", bitmap.width, bitmap.height)
        } finally {
            bitmap.recycle()
        }
    }
}
