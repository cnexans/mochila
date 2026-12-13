@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.LibretaInternalApi
import java.io.File

// Covers/CoverPipeline.swift and Library/Library+Covers.swift of LecturasCore. The platform work (drawing a PDF page,
// decoding and encoding images) is behind `PageRasterizer` / `ImageDecoder` (D7): Android implements them with
// `PdfRenderer` / `BitmapFactory`, the JVM tests with `FakeImages`.

/** Rules of the import cover step (docs/SPEC.md «Import pipeline» step 5; `pure/cover.json`). */
object CoverRules {
    const val MAX_LETTERS = 400
    const val MIN_COVERAGE = 0.5
    /** Cover images stored at most this tall (px), JPEG quality 0.85. */
    const val MAX_PIXELS = 1200
    const val JPEG_QUALITY = 0.85
    /** Image inputs: ≤ 50 MB and ≤ 100 Mpx (docs/SPEC.md «Security»). */
    const val MAX_IMAGE_BYTES = 50_000_000
    const val MAX_IMAGE_PIXELS = 100_000_000

    /** A full-page image (a scanned cover with OCR noise) allows this many letters. */
    const val MAX_LETTERS_FULL_PAGE = 1200
    const val FULL_PAGE_COVERAGE = 0.95
    /** Share of non-white pixels of page 1 drawn small that makes it a cover (vector art, coloured backgrounds). */
    const val MIN_INK = 0.4
    /** Height (px) of the small drawing whose ink is measured. */
    const val INK_PROBE_PIXELS = 64

    /** Page 1 looks like a cover (Swift `looksLikeCover`): few letters and a large image or mostly ink; or a full-page image. */
    fun looksLikeCover(letters: Int, largestImageCoverage: Double, ink: Double = 0.0): Boolean {
        if (letters <= MAX_LETTERS && (largestImageCoverage >= MIN_COVERAGE || ink >= MIN_INK)) return true
        return letters <= MAX_LETTERS_FULL_PAGE && largestImageCoverage >= FULL_PAGE_COVERAGE
    }

    /** Whether measuring page 1's ink could change the answer. */
    fun needsInk(letters: Int, largestImageCoverage: Double): Boolean =
        letters <= MAX_LETTERS && !looksLikeCover(letters, largestImageCoverage)
}

/** Draws a PDF page as a cover JPEG (D7; Android: `PdfRenderer`). */
fun interface PageRasterizer {
    /** Page `pageIndex` (0-based) drawn on white, `heightPx` tall, as JPEG bytes (quality 0.85); null when it cannot be drawn. */
    fun render(file: File, pageIndex: Int, heightPx: Int): ByteArray?

    /**
     * Share (0…1, rounded to 0.0001) of pixels of page `pageIndex` drawn on white at 48 × 64 that are not near-white
     * (any channel below 232) — Swift `CoverRules.inkCoverage`; null when not measured (then 0 is used).
     */
    fun inkCoverage(file: File, pageIndex: Int): Double? = null
}

/** Decodes cover images (D7; Android: `BitmapFactory`), bounded. */
interface ImageDecoder {
    /**
     * The cover JPEG of an image file's bytes (JPEG, PNG, GIF or WebP; ≤ 50 MB, ≤ 100 Mpx), at most `maxPixels` tall;
     * `invalid` when it is not such an image.
     */
    fun coverJpeg(data: ByteArray, maxPixels: Int): ByteArray

    /** Mean color of a JPEG over a 16 × 24 downsample, «#RRGGBB». */
    fun meanColor(jpeg: ByteArray): String
}

/**
 * The deterministic stand-in of the JVM tests (D7): every page draws as the same 8 × 12 gray image, whose mean color
 * is `#808080`; images are recognized by their signature only. Conformance never compares image bytes.
 */
object FakeImages : PageRasterizer, ImageDecoder {
    /** The bytes every fake cover has (a JPEG signature, not a decodable image). */
    val jpeg: ByteArray = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xDB.toByte()) +
        "lecturas fake 8x12 #808080".toByteArray() + byteArrayOf(0xFF.toByte(), 0xD9.toByte())

    override fun render(file: File, pageIndex: Int, heightPx: Int): ByteArray? = if (pageIndex >= 0) jpeg else null

    override fun coverJpeg(data: ByteArray, maxPixels: Int): ByteArray {
        if (data.size > CoverRules.MAX_IMAGE_BYTES) throw Errors.invalid("La imagen supera 50 MB")
        if (imageType(data) == null) throw Errors.invalid("La imagen no se puede leer (JPEG, PNG, GIF o WebP)")
        return jpeg
    }

    override fun meanColor(jpeg: ByteArray): String = "#808080"

    /** «jpeg», «png», «gif», «webp» by signature, else null. */
    fun imageType(d: ByteArray): String? {
        fun at(i: Int) = if (i < d.size) d[i].toInt() and 0xFF else -1
        return when {
            at(0) == 0xFF && at(1) == 0xD8 && at(2) == 0xFF -> "jpeg"
            at(0) == 0x89 && at(1) == 0x50 && at(2) == 0x4E && at(3) == 0x47 -> "png"
            at(0) == 0x47 && at(1) == 0x49 && at(2) == 0x46 && at(3) == 0x38 -> "gif"
            d.size >= 12 && String(d, 0, 4, Charsets.ISO_8859_1) == "RIFF" && String(d, 8, 4, Charsets.ISO_8859_1) == "WEBP" -> "webp"
            else -> null
        }
    }
}

/** Cover overrides (docs/SPEC.md «Generated covers» Overrides; `lecturas cover`). */
data class CoverChange(
    /** true → «Generada», false → «Del libro» (needs a cover image). */
    val generated: Boolean? = null,
    /** Palette id; «auto» or «» → automatic from the title. */
    val color: String? = null,
    val showAuthor: Boolean? = null,
)

/** The generated cover layout of a book (its current title, author, color and «Mostrar autor»). */
fun Library.coverLayout(bookId: String, variant: CoverLayout.Variant = CoverLayout.Variant.FULL): CoverLayout {
    val b = requireBook(bookId)
    return CoverLayout.make(b.title, b.author, b.cover.showAuthor, b.cover.color, variant)
}

/** Mode, color and «Mostrar autor». «Del libro» without a cover image: `invalid` «El PDF/EPUB no trae portada». */
fun Library.setCover(bookId: String, change: CoverChange, decoder: ImageDecoder = FakeImages): Book {
    val book = requireBook(bookId)
    var cover = book.cover
    change.color?.let { c ->
        val id = c.lowercase(java.util.Locale.ROOT)
        cover = if (id.isEmpty() || id == "auto") cover.copy(color = null) else {
            if (CoverPalette.entry(id) == null) {
                throw Errors.invalid(
                    "«$c» no es un color de la paleta",
                    hint = "Colores: " + CoverPalette.entries.joinToString(", ") { it.id } + ", auto",
                )
            }
            cover.copy(color = id)
        }
    }
    change.showAuthor?.let { cover = cover.copy(showAuthor = it) }
    change.generated?.let { g ->
        cover = if (g) cover.copy(mode = BookCover.Mode.GENERATED) else {
            if (cover.source == null) throw Errors.invalid(if (book.format == BookFormat.PDF) "El PDF no trae portada" else "El EPUB no trae portada")
            cover.copy(mode = BookCover.Mode.BOOK)
        }
    }
    var color = CoverPalette.color(book.title, cover.color).background
    if (cover.mode == BookCover.Mode.BOOK) {
        if (book.cover.mode == BookCover.Mode.BOOK) color = book.coverColor
        else runCatching { decoder.meanColor(location.coverFile(bookId).readBytes()) }.getOrNull()?.let { color = it }
    }
    write {
        db.run("UPDATE books SET cover_json = ?, cover_color = ?, updated_at = ? WHERE id = ?", cover.json.canonical, color, now(), bookId)
    }
    return requireBook(bookId)
}

/** «Usar la página…»: page `page` (1-based) of a PDF book becomes its cover. */
fun Library.setCoverFromPage(bookId: String, page: Int, rasterizer: PageRasterizer = FakeImages, decoder: ImageDecoder = FakeImages): Book {
    val book = requireBook(bookId)
    if (book.format != BookFormat.PDF) throw Errors.invalid("Solo los PDF pueden usar una página como portada")
    if (page !in 1..book.pageCount) throw Errors.invalid("La página tiene que estar entre 1 y ${book.pageCount}")
    val jpeg = rasterizer.render(location.bookFile(book.fileName), page - 1, CoverRules.MAX_PIXELS)
        ?: throw Errors.invalid("No se puede dibujar la página $page")
    return storeCover(book, jpeg, BookCover.Source.PDF_PAGE, page, decoder)
}

/** «Elegir imagen…»: an image file (JPEG, PNG, GIF, WebP; ≤ 50 MB, ≤ 100 Mpx) becomes the cover. */
fun Library.setCoverFromImage(bookId: String, image: File, decoder: ImageDecoder = FakeImages): Book {
    val book = requireBook(bookId)
    if (image.length() > CoverRules.MAX_IMAGE_BYTES) throw Errors.invalid("La imagen supera 50 MB")
    val data = try { image.readBytes() } catch (e: java.io.IOException) {
        throw Errors.ioError("No se puede leer «${image.name}»: ${SystemErrorText.spanish(e)}")
    }
    return storeCover(book, decoder.coverJpeg(data, CoverRules.MAX_PIXELS), BookCover.Source.IMAGE, null, decoder)
}

internal fun Library.storeCover(book: Book, jpeg: ByteArray, source: BookCover.Source, page: Int?, decoder: ImageDecoder): Book {
    val file = location.coverFile(book.id)
    val tmp = File(location.tmpDir, "${book.id}.cover.jpg")
    try {
        val color = CoverImages.store(jpeg, tmp, decoder)
        val cover = BookCover(BookCover.Mode.BOOK, source, page, book.cover.color, book.cover.showAuthor)
        write {
            db.run("UPDATE books SET cover_json = ?, cover_color = ?, updated_at = ? WHERE id = ?", cover.json.canonical, color, now(), book.id)
            if (!tmp.renameTo(file)) throw Errors.ioError("No se puede guardar la portada")
        }
    } finally {
        tmp.delete()
    }
    return requireBook(book.id)
}

/** Writing covers and their mean color. */
object CoverImages {
    /** Writes the cover JPEG (flushed) and returns its mean color. */
    fun store(jpeg: ByteArray, file: File, decoder: ImageDecoder): String {
        try {
            java.io.FileOutputStream(file).use { it.write(jpeg); it.fd.sync() }
        } catch (e: java.io.IOException) {
            throw Errors.ioError("No se puede guardar la portada: ${SystemErrorText.spanish(e)}")
        }
        return decoder.meanColor(jpeg)
    }
}

/** `<libro>` resolution of the CLI (docs/SPEC.md «CLI»). */
object BookRef {
    fun resolve(library: Library, ref: String): Book {
        val text = TextKey.collapse(ref)
        if (text.isEmpty()) throw Errors.invalid("Falta el libro")
        library.book(text)?.let { if (it.deletedAt == null) return it }
        val books = library.books()
        val alphabet = dev.libreta.core.IdGenerator.ALPHABET
        if (text.length >= 4 && text.length < dev.libreta.core.IdGenerator.LENGTH && text.all { alphabet.contains(it) }) {
            val m = books.filter { it.id.startsWith(text) }
            if (m.size == 1) return m[0]
        }
        val key = TagRules.key(text)
        fun pick(list: List<Book>): Book? {
            if (list.size == 1) return list[0]
            if (list.size > 1) {
                val shown = list.take(5).joinToString("\n") { "${it.id} · ${it.title}" }
                throw Errors.invalid("«$text» coincide con ${list.size} libros", hint = shown)
            }
            return null
        }
        pick(books.filter { TagRules.key(it.title) == key })?.let { return it }
        pick(books.filter { TagRules.key(it.title).contains(key) })?.let { return it }
        pick(books.filter { TagRules.key(it.title + " " + it.author).contains(key) })?.let { return it }
        // Every word of the text, in any order, in «title + author» (Swift `BookRef`).
        val words = key.split(' ').filter { it.isNotEmpty() }
        if (words.size > 1) {
            pick(books.filter { b -> val hay = TagRules.key(b.title + " " + b.author); words.all { hay.contains(it) } })?.let { return it }
        }
        throw Errors.notFound("No hay ningún libro que coincida con «$text»")
    }
}
