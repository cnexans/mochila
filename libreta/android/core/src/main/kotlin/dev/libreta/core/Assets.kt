package dev.libreta.core

import dev.libreta.core.LibretaStore.Companion.ASSET_COLUMNS
import java.io.File
import java.io.IOException
import java.security.MessageDigest

/** Image size and EXIF orientation as read from the file header. */
data class ImageInfo(val width: Int, val height: Int, val orientation: Int = 1, val hasAlpha: Boolean? = null) {
    /** Size with the orientation applied (5…8 swap the sides). */
    val orientedWidth get() = if (orientation in 5..8) height else width
    val orientedHeight get() = if (orientation in 5..8) width else height
}

/** A re-encoded image (orientation applied, longest side bounded). */
class EncodedImage(val bytes: ByteArray, val mime: String, val width: Int, val height: Int)

/**
 * Pixel work the pure-Kotlin core cannot do on its own (decoding and encoding pixels). The app installs one backed by
 * `BitmapFactory`/`Bitmap.compress`; JVM tests install one backed by `javax.imageio`. Headers (sizes, orientation)
 * are read by the core itself, identically everywhere.
 */
interface ImageCodec {
    /** Size/orientation of formats the header reader does not parse (HEIC, AVIF…); null when not decodable. */
    fun inspect(data: ByteArray): ImageInfo?

    /**
     * Decodes, applies the orientation, scales so the longest side ≤ `maxSide`, and encodes: PNG for PNG sources,
     * JPEG 0.9 for JPEG/HEIC/HEIF/AVIF, otherwise PNG when it has alpha and JPEG 0.9 when not.
     */
    fun reencode(data: ByteArray, sourceMime: String, maxSide: Int): EncodedImage
}

object ImageCodecs {
    @Volatile
    var codec: ImageCodec? = null
}

/** Image import rules (docs/SPEC.md "Images"). */
object ImageImport {
    const val MAX_INPUT_BYTES = 50 * 1024 * 1024
    const val MAX_INPUT_PIXELS = 100_000_000L
    const val MAX_SIDE = 4096
    const val JPEG_QUALITY = 0.9
    val acceptedMimes = setOf(
        "image/png", "image/jpeg", "image/gif", "image/webp", "image/heic", "image/heif", "image/avif", "image/tiff", "image/bmp",
    )
}

/** Content sniffing and inspection of asset bytes (LibretaCore `AssetInspector`). */
object AssetInspector {
    fun mimeType(data: ByteArray): String {
        val b = data.copyOf(minOf(16, data.size))
        fun starts(sig: ByteArray, offset: Int = 0): Boolean {
            if (b.size < offset + sig.size) return false
            for (i in sig.indices) if (b[offset + i] != sig[i]) return false
            return true
        }
        fun bytes(vararg v: Int) = ByteArray(v.size) { v[it].toByte() }
        fun ascii(s: String) = s.toByteArray(Charsets.US_ASCII)
        if (starts(bytes(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A))) return "image/png"
        if (starts(bytes(0xFF, 0xD8, 0xFF))) return "image/jpeg"
        if (starts(ascii("GIF87a")) || starts(ascii("GIF89a"))) return "image/gif"
        if (starts(ascii("RIFF")) && starts(ascii("WEBP"), 8)) return "image/webp"
        if (starts(ascii("ftyp"), 4)) {
            val brand = if (b.size >= 12) String(b, 8, 4, Charsets.US_ASCII) else ""
            if (brand in setOf("heic", "heix", "hevc", "hevx", "heim", "heis")) return "image/heic"
            if (brand in setOf("mif1", "msf1")) return "image/heif"
            if (brand == "avif" || brand == "avis") return "image/avif"
        }
        if (starts(bytes(0x49, 0x49, 0x2A, 0x00)) || starts(bytes(0x4D, 0x4D, 0x00, 0x2A))) return "image/tiff"
        if (starts(bytes(0x42, 0x4D))) return "image/bmp"
        if (starts(ascii("%PDF-"))) return "application/pdf"
        return "application/octet-stream"
    }

    /** [mimeType] of a file's first bytes. */
    fun mimeType(file: File): String = runCatching {
        java.io.FileInputStream(file).use { input ->
            val b = ByteArray(16)
            var n = 0
            while (n < b.size) {
                val r = input.read(b, n, b.size - n)
                if (r < 0) break
                n += r
            }
            mimeType(b.copyOf(n))
        }
    }.getOrDefault("application/octet-stream")

    fun sha256(data: ByteArray): String {
        val d = MessageDigest.getInstance("SHA-256").digest(data)
        val sb = StringBuilder(64)
        for (x in d) sb.append("%02x".format(x.toInt() and 0xFF))
        return sb.toString()
    }

    /**
     * SHA-256 of a file read in 1 MiB chunks, never whole (received sync assets may be larger than the heap). Throws
     * `io` when the file cannot be read.
     */
    fun sha256(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        try {
            java.io.FileInputStream(file).use { input ->
                val buffer = ByteArray(1 shl 20)
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    md.update(buffer, 0, n)
                }
            }
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede leer ${file.name}: ${e.message}")
        }
        val sb = StringBuilder(64)
        for (x in md.digest()) sb.append("%02x".format(x.toInt() and 0xFF))
        return sb.toString()
    }

    /** Header info: the core's own reader, then the installed codec. */
    fun imageInfo(data: ByteArray): ImageInfo? =
        ImageHeaders.read(data) ?: runCatching { ImageCodecs.codec?.inspect(data) }.getOrNull()

    /** Pixel size with the EXIF orientation applied; null when not decodable. */
    fun imageSize(data: ByteArray): Pair<Int, Int>? {
        val i = imageInfo(data) ?: return null
        if (i.width <= 0 || i.height <= 0) return null
        return i.orientedWidth to i.orientedHeight
    }

    /** Page count of a PDF (null when it cannot be opened or needs a password). */
    fun pdfPageCount(data: ByteArray): Int? = runCatching { PdfImporter.open(data).pageCount }.getOrNull()

    /**
     * [pdfPageCount] of a file parsed in place ([PdfSource.file]), never read whole. Only exceptions mean «cannot be
     * opened»; an `OutOfMemoryError` propagates.
     */
    fun pdfPageCount(file: File): Int? = try {
        PdfImporter.open(file, PdfLimits.LIBRETA).use { it.pageCount }
    } catch (_: Exception) {
        null
    }
}

/**
 * Heap headroom for work that needs a whole file in memory (PDF parsing): Android heaps are small (often 256 MB
 * without `largeHeap`), so such files are refused with a Spanish error instead of running out of memory.
 */
object MemoryBudget {
    /** Largest file loaded whole into the heap: a third of the maximum heap. */
    val maxInMemoryBytes: Long get() = Runtime.getRuntime().maxMemory() / 3

    fun fits(bytes: Long): Boolean = bytes <= maxInMemoryBytes

    fun tooLarge(what: String): Nothing =
        invalid("$what es demasiado grande para la memoria de este dispositivo", hint = "Abrilo en Libreta para Mac o iPad")

    /** Runs `body` on the whole file, refusing files that do not fit (and turning an OutOfMemoryError into `invalid`). */
    fun <T> loadWhole(file: File, what: String, body: (ByteArray) -> T): T {
        if (!fits(file.length())) tooLarge(what)
        return guard(what) {
            val bytes = try {
                file.readBytes()
            } catch (e: IOException) {
                throw LibretaException(LibretaErrorCode.IO, "No se puede leer ${file.name}: ${e.message}")
            }
            body(bytes)
        }
    }

    fun <T> guard(what: String, body: () -> T): T = try {
        body()
    } catch (e: OutOfMemoryError) {
        tooLarge(what)
    }
}

// MARK: - Store

fun LibretaStore.asset(id: String): Asset? = db.queryOne("SELECT $ASSET_COLUMNS FROM assets WHERE id = ?", id)?.let(::assetOf)

fun LibretaStore.requireAsset(id: String): Asset = asset(id) ?: throw LibretaException.notFound("el recurso", id)

fun LibretaStore.assetFile(id: String): File = location.assetFile(id)

fun LibretaStore.assetData(id: String): ByteArray = try {
    assetFile(id).readBytes()
} catch (e: IOException) {
    throw LibretaException(LibretaErrorCode.IO, "No se puede leer el recurso ${id.take(12)}: ${e.message}")
}

/**
 * Stores bytes as an asset (deduplicated by sha256): the file is written durably first (temporary file, fsync,
 * rename, directory sync), then the row.
 */
fun LibretaStore.storeAsset(data: ByteArray, mime: String, width: Int? = null, height: Int? = null, pageCount: Int? = null): Asset {
    if (data.isEmpty()) invalid("El archivo está vacío")
    val id = AssetInspector.sha256(data)
    val file = assetFile(id)
    if (!file.isFile || file.length() != data.size.toLong()) {
        try {
            file.parentFile.mkdirs()
            val tmp = File(file.parentFile, ".${file.name}.${IdGenerator.make()}.tmp")
            java.io.FileOutputStream(tmp).use { out ->
                out.write(data)
                out.fd.sync()
            }
            durablyMove(tmp, file)
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede guardar el recurso: ${e.message}")
        }
    }
    return insertAssetRow(id, mime, data.size.toLong(), width, height, pageCount)
}

/**
 * Stores a file whose sha256 the caller already checked (`id`) by moving it into place (it must be on the library's
 * volume, e.g. under [LibraryLocation.tempDir]). Same durability as [storeAsset].
 */
internal fun LibretaStore.storeAsset(source: File, id: String, mime: String, width: Int?, height: Int?, pageCount: Int?): Asset {
    val size = source.length()
    if (size <= 0) invalid("El archivo está vacío")
    val file = assetFile(id)
    if (!file.isFile || file.length() != size) {
        try {
            file.parentFile.mkdirs()
            java.io.RandomAccessFile(source, "rw").use { it.fd.sync() }
            durablyMove(source, file)
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede guardar el recurso: ${e.message}")
        }
    }
    return insertAssetRow(id, mime, size, width, height, pageCount)
}

/** Renames a synced file into place and syncs its directory (best effort: not every platform can open one). */
private fun durablyMove(source: File, target: File) {
    if (!source.renameTo(target)) {
        source.delete()
        throw IOException("rename failed")
    }
    runCatching {
        java.nio.channels.FileChannel.open(target.parentFile.toPath(), java.nio.file.StandardOpenOption.READ).use { it.force(true) }
    }
}

private fun LibretaStore.insertAssetRow(id: String, mime: String, size: Long, width: Int?, height: Int?, pageCount: Int?): Asset {
    return write {
        asset(id) ?: run {
            val a = Asset(id, mime, size, width, height, pageCount, now())
            db.run(
                "INSERT INTO assets ($ASSET_COLUMNS) VALUES (?, ?, ?, ?, ?, ?, ?)",
                a.id, a.mime, a.byteSize, a.width, a.height, a.pageCount, a.createdAt,
            )
            a
        }
    }
}

/** Imports an image (docs/SPEC.md "Images"; LibretaCore `importImage`). */
fun LibretaStore.importImage(data: ByteArray): Asset {
    if (data.size > ImageImport.MAX_INPUT_BYTES) invalid("La imagen supera el máximo de 50 MB")
    val mime = AssetInspector.mimeType(data)
    val info = if (mime in ImageImport.acceptedMimes) AssetInspector.imageInfo(data) else null
    if (info == null || info.width <= 0 || info.height <= 0) {
        invalid("El archivo no es una imagen compatible", hint = "Formatos: PNG, JPEG, HEIC, GIF, WebP, TIFF, BMP")
    }
    val w = info.orientedWidth
    val h = info.orientedHeight
    if (w.toLong() * h.toLong() > ImageImport.MAX_INPUT_PIXELS) {
        invalid("La imagen es demasiado grande (${w}×$h píxeles, máximo 100 megapíxeles)")
    }
    val longest = maxOf(w, h)
    if ((mime == "image/png" || mime == "image/jpeg") && longest <= ImageImport.MAX_SIDE && info.orientation == 1) {
        return storeAsset(data, mime, w, h)
    }
    val codec = ImageCodecs.codec ?: invalid("No se puede decodificar la imagen")
    val out = try {
        codec.reencode(data, mime, minOf(longest, ImageImport.MAX_SIDE))
    } catch (e: LibretaException) {
        throw e
    } catch (e: Exception) {
        invalid("No se puede decodificar la imagen")
    }
    return storeAsset(out.bytes, out.mime, out.width, out.height)
}

fun LibretaStore.importImage(file: File): Asset {
    if (file.length() > ImageImport.MAX_INPUT_BYTES) invalid("La imagen supera el máximo de 50 MB")
    val data = try {
        file.readBytes()
    } catch (e: IOException) {
        throw LibretaException(LibretaErrorCode.IO, "No se puede leer ${file.name}: ${e.message}")
    }
    return importImage(data)
}

internal fun LibretaStore.referencedAssetIds(): Set<String> {
    val ids = HashSet<String>()
    for (r in db.query("SELECT data_json FROM elements WHERE kind = 'image'")) {
        r.string("data_json")?.let { s -> runCatching { JsonValue.parse(s)["assetId"]?.stringValue }.getOrNull()?.let(ids::add) }
    }
    for (r in db.query("SELECT background_json FROM pages WHERE background_json IS NOT NULL")) {
        r.string("background_json")?.let { s -> runCatching { JsonValue.parse(s)["assetId"]?.stringValue }.getOrNull()?.let(ids::add) }
    }
    for (r in db.query("SELECT cover_json FROM notebooks")) {
        r.string("cover_json")?.let { s -> runCatching { JsonValue.parse(s)["imageAssetId"]?.stringValue }.getOrNull()?.let(ids::add) }
    }
    // Personal-device sync: staged transfers, review inputs and retained deletion payloads (nothing when off).
    ids.addAll(syncPinnedAssetIds())
    return ids
}

/** Deletes unreferenced assets and orphan files older than a day. Returns the number of asset rows deleted. */
fun LibretaStore.collectGarbage(): Int {
    val deleted = ArrayList<String>()
    write {
        val referenced = referencedAssetIds()
        for (r in db.query("SELECT id FROM assets")) {
            val id = r.string("id") ?: continue
            if (referenced.contains(id)) continue
            if (db.scalarInt("SELECT COUNT(*) FROM operations WHERE instr(changes_json, ?) > 0", id) > 0) continue
            db.run("DELETE FROM assets WHERE id = ?", id)
            deleted.add(id)
        }
    }
    for (id in deleted) assetFile(id).delete()
    val known = db.query("SELECT id FROM assets").mapNotNull { it.string("id") }.toSet()
    val dayAgo = System.currentTimeMillis() - 86_400_000L
    location.assetsDir.listFiles()?.forEach { dir ->
        dir.listFiles()?.forEach { f ->
            if (!known.contains(f.name) && f.lastModified() < dayAgo) f.delete()
        }
    }
    // Scratch directories of imports interrupted by a crash.
    location.tempDir.listFiles()?.forEach { f -> if (f.lastModified() < dayAgo) f.deleteRecursively() }
    return deleted.size
}

/**
 * Image headers read without decoding pixels: PNG, JPEG (with EXIF orientation), GIF, BMP, WebP and TIFF. Other
 * formats go to the installed [ImageCodec].
 */
object ImageHeaders {
    fun read(d: ByteArray): ImageInfo? = runCatching {
        when (AssetInspector.mimeType(d)) {
            "image/png" -> png(d)
            "image/jpeg" -> jpeg(d)
            "image/gif" -> if (d.size >= 10) ImageInfo(le16(d, 6), le16(d, 8)) else null
            "image/bmp" -> if (d.size >= 26) ImageInfo(le32(d, 18), Math.abs(le32(d, 22))) else null
            "image/webp" -> webp(d)
            "image/tiff" -> tiff(d, 0)
            else -> null
        }
    }.getOrNull()

    private fun u8(d: ByteArray, i: Int) = d[i].toInt() and 0xFF
    private fun be16(d: ByteArray, i: Int) = (u8(d, i) shl 8) or u8(d, i + 1)
    private fun le16(d: ByteArray, i: Int) = u8(d, i) or (u8(d, i + 1) shl 8)
    private fun be32(d: ByteArray, i: Int) = (be16(d, i) shl 16) or be16(d, i + 2)
    private fun le32(d: ByteArray, i: Int) = le16(d, i) or (le16(d, i + 2) shl 16)

    private fun png(d: ByteArray): ImageInfo? {
        if (d.size < 26 || String(d, 12, 4, Charsets.US_ASCII) != "IHDR") return null
        val colorType = u8(d, 25)
        var alpha = colorType == 4 || colorType == 6
        // tRNS also means alpha; eXIf may carry an orientation.
        var orientation = 1
        var i = 8
        while (i + 8 <= d.size) {
            val len = be32(d, i)
            if (len < 0 || i + 12 + len > d.size) break
            val type = String(d, i + 4, 4, Charsets.US_ASCII)
            if (type == "tRNS") alpha = true
            if (type == "eXIf") orientation = exifOrientation(d.copyOfRange(i + 8, i + 8 + len), 0) ?: 1
            if (type == "IDAT" || type == "IEND") break
            i += 12 + len
        }
        return ImageInfo(be32(d, 16), be32(d, 20), orientation, alpha)
    }

    private fun jpeg(d: ByteArray): ImageInfo? {
        var i = 2
        var orientation = 1
        while (i + 4 <= d.size) {
            if (u8(d, i) != 0xFF) { i++; continue }
            val marker = u8(d, i + 1)
            if (marker == 0xFF) { i++; continue }
            if (marker == 0xD8 || marker in 0xD0..0xD7 || marker == 0x01) { i += 2; continue }
            if (marker == 0xD9 || marker == 0xDA) break
            val len = be16(d, i + 2)
            if (len < 2 || i + 2 + len > d.size) return null
            if (marker == 0xE1 && len >= 8 && String(d, i + 4, 4, Charsets.US_ASCII) == "Exif") {
                exifOrientation(d.copyOfRange(i + 10, i + 2 + len), 0)?.let { orientation = it }
            }
            if (marker in 0xC0..0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
                if (len < 7) return null
                val h = be16(d, i + 5)
                val w = be16(d, i + 7)
                return ImageInfo(w, h, orientation, false)
            }
            i += 2 + len
        }
        return null
    }

    private fun webp(d: ByteArray): ImageInfo? {
        if (d.size < 30) return null
        return when (String(d, 12, 4, Charsets.US_ASCII)) {
            "VP8 " -> ImageInfo(le16(d, 26) and 0x3FFF, le16(d, 28) and 0x3FFF, 1, false)
            "VP8L" -> {
                val b0 = u8(d, 21); val b1 = u8(d, 22); val b2 = u8(d, 23); val b3 = u8(d, 24)
                val w = 1 + (((b1 and 0x3F) shl 8) or b0)
                val h = 1 + (((b3 and 0xF) shl 10) or (b2 shl 2) or ((b1 and 0xC0) shr 6))
                ImageInfo(w, h, 1, true)
            }
            "VP8X" -> {
                val w = 1 + (u8(d, 24) or (u8(d, 25) shl 8) or (u8(d, 26) shl 16))
                val h = 1 + (u8(d, 27) or (u8(d, 28) shl 8) or (u8(d, 29) shl 16))
                ImageInfo(w, h, 1, (u8(d, 20) and 0x10) != 0)
            }
            else -> null
        }
    }

    /** TIFF (also the EXIF payload): width, height, orientation from IFD0. */
    private fun tiff(d: ByteArray, base: Int): ImageInfo? {
        val tags = ifd0(d, base) ?: return null
        val w = tags[256] ?: return null
        val h = tags[257] ?: return null
        return ImageInfo(w, h, tags[274] ?: 1, null)
    }

    private fun exifOrientation(d: ByteArray, base: Int): Int? = ifd0(d, base)?.get(274)?.takeIf { it in 1..8 }

    private fun ifd0(d: ByteArray, base: Int): Map<Int, Int>? {
        if (base + 8 > d.size) return null
        val little = u8(d, base) == 0x49
        fun r16(i: Int) = if (little) le16(d, i) else be16(d, i)
        fun r32(i: Int) = if (little) le32(d, i) else be32(d, i)
        val off = r32(base + 4)
        if (off < 0 || base + off + 2 > d.size) return null
        val n = r16(base + off)
        val out = HashMap<Int, Int>()
        for (k in 0 until n) {
            val e = base + off + 2 + k * 12
            if (e + 12 > d.size) break
            val tag = r16(e)
            val type = r16(e + 2)
            val value = when (type) {
                3 -> r16(e + 8)
                4 -> r32(e + 8)
                else -> continue
            }
            out[tag] = value
        }
        return out
    }
}
