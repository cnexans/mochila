@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.CanonicalJson
import dev.libreta.core.ExtractionLimits
import dev.libreta.core.IdGenerator
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaErrorCode
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.PdfFile
import dev.libreta.core.PdfImporter
import dev.libreta.core.PdfMetadata
import dev.libreta.core.PdfOutline
import dev.libreta.core.PdfPageFacts
import dev.libreta.core.PdfTextExtractor
import dev.libreta.core.Titles
import dev.libreta.core.session
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardCopyOption

// Metadata/BookMetadata.swift, Import/Importer.swift and Search/Indexer.swift of LecturasCore.

/** Metadata found for a file before it becomes a book (Swift `BookMetadata`). */
data class BookMetadata(
    val title: String = "",
    val author: String = "",
    val year: Int? = null,
    val publisher: String = "",
    val isbn: String = "",
    val language: String = "",
) {
    /** Fills what is missing from the file name (`FilenameParser`), then normalizes (title «Sin título» at least). */
    fun completed(fileName: String): BookMetadata {
        val parsed = FilenameParser.parse(fileName)
        var m = this
        if (TextKey.collapse(m.title).isEmpty()) m = m.copy(title = parsed.title)
        // A one-word all-caps title («MOVIE») loses to a file name of the form «Autor - Título» (Swift `completed`).
        else if (isWeakTitle(m.title) && parsed.author != null && parsed.title.isNotEmpty()) m = m.copy(title = parsed.title)
        if (TextKey.collapse(m.author).isEmpty() && parsed.author != null) m = m.copy(author = parsed.author)
        if (m.year == null) m = m.copy(year = parsed.year)
        return m.normalized()
    }

    fun normalized(): BookMetadata {
        val m = BookMetadata(
            MetadataRules.clean(title, MetadataRules.MAX_TITLE), MetadataRules.cleanAuthor(author), MetadataRules.year(year),
            MetadataRules.clean(publisher, MetadataRules.MAX_PUBLISHER), ISBN.forImport(isbn), MetadataRules.language(language),
        )
        return if (m.title.isEmpty()) m.copy(title = MetadataRules.UNTITLED) else m
    }

    companion object {
        /** One word of two or more letters with no lowercase letter («MOVIE», «DOC1») (Swift `isWeakTitle`). */
        fun isWeakTitle(title: String): Boolean {
            val t = TextKey.collapse(title)
            if (t.isEmpty() || t.contains(' ')) return false
            val letters = t.codePoints().toArray().filter { Character.isAlphabetic(it) }
            return letters.size >= 2 && letters.none { Character.isLowerCase(it) }
        }
    }

    val json: JsonValue
        get() = obj(
            "title" to JsonValue.Str(title), "author" to JsonValue.Str(author), "year" to jsonOptInt(year),
            "publisher" to JsonValue.Str(publisher), "isbn" to JsonValue.Str(isbn), "language" to JsonValue.Str(language),
        )
}

/** The package's metadata as a [BookMetadata] (not yet completed from the file name). */
val EpubPackage.bookMetadata: BookMetadata
    get() = BookMetadata(metadata.title, metadata.authors.joinToString(", "), metadata.year, metadata.publisher, metadata.isbn, metadata.language)

/** XMP packet fields used by import (Swift `XMPMetadata`). */
data class XmpMetadata(
    val title: String? = null,
    val creators: List<String> = emptyList(),
    val publisher: String? = null,
    val language: String? = null,
    val year: Int? = null,
    val isbn: String? = null,
) {
    companion object {
        private const val RDF = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
        private const val DC = "http://purl.org/dc/elements/1.1/"
        private val PRISM = listOf(
            "http://prismstandard.org/namespaces/basic/2.0/", "http://prismstandard.org/namespaces/basic/3.0/",
            "http://prismstandard.org/namespaces/basic/2.1/", "http://prismstandard.org/namespaces/basic/1.2/",
        )

        /** Parses an XMP packet; null when it does not parse. */
        fun parse(data: ByteArray): XmpMetadata? {
            val root = runCatching { XmlReader.parse(data, "XMP") }.getOrNull() ?: return null
            val descriptions = (listOf(root) + root.descendants()).filter { it.localName == "Description" && it.namespace == RDF }
            fun items(e: XmlElement): List<String> {
                val container = e.elements.firstOrNull { it.localName in setOf("Alt", "Seq", "Bag") && it.namespace == RDF }
                if (container != null) {
                    val lis = container.elements("li", RDF)
                    val ordered = if (container.localName == "Alt") {
                        lis.filter { it.attribute("lang", XmlReader.XML_NAMESPACE) == "x-default" } + lis
                    } else {
                        lis
                    }
                    return ordered.map { TextKey.collapse(it.textContent) }.filter { it.isNotEmpty() }
                }
                val t = TextKey.collapse(e.textContent)
                return if (t.isEmpty()) emptyList() else listOf(t)
            }
            fun first(local: String, namespaces: List<String>): List<String> {
                for (d in descriptions) {
                    val a = d.attributes.firstOrNull { it.localName == local && (it.namespace ?: "") in namespaces }
                    if (a != null) {
                        val t = TextKey.collapse(a.value)
                        if (t.isNotEmpty()) return listOf(t)
                    }
                    for (e in d.elements) {
                        if (e.localName != local || (e.namespace ?: "") !in namespaces) continue
                        val v = items(e)
                        if (v.isNotEmpty()) return v
                    }
                }
                return emptyList()
            }
            var year: Int? = null
            for ((local, ns) in listOf("date" to listOf(DC), "publicationDate" to PRISM, "coverDate" to PRISM)) {
                val y = first(local, ns).firstNotNullOfOrNull { MetadataRules.yearIn(it) }
                if (y != null) { year = y; break }
            }
            var isbn: String? = null
            first("isbn", PRISM).firstOrNull()?.let { i -> if (ISBN.forImport(i).isNotEmpty()) isbn = ISBN.forImport(i) }
            if (isbn == null) {
                for (v in first("identifier", listOf(DC))) {
                    val lower = v.lowercase(java.util.Locale.ROOT)
                    var c = v
                    if (lower.startsWith("urn:isbn:")) c = v.drop(9)
                    else if (lower.startsWith("isbn:")) c = v.drop(5)
                    else if (!lower.contains("isbn")) continue
                    if (lower.startsWith("isbn") && !lower.startsWith("isbn:")) c = dropUntilNumber(v)
                    val n = ISBN.forImport(c)
                    if (n.isNotEmpty()) { isbn = n; break }
                }
            }
            return XmpMetadata(
                first("title", listOf(DC)).firstOrNull(), first("creator", listOf(DC)), first("publisher", listOf(DC)).firstOrNull(),
                first("language", listOf(DC)).firstOrNull(), year, isbn,
            )
        }

        /** `v.drop(while: { !$0.isNumber })` (Swift `Character.isNumber`: numeric types). */
        private fun dropUntilNumber(v: String): String {
            var k = 0
            while (k < v.length) {
                val cp = v.codePointAt(k)
                if (Character.getNumericValue(cp) != -1 && Character.getType(cp) in setOf(
                        Character.DECIMAL_DIGIT_NUMBER.toInt(), Character.LETTER_NUMBER.toInt(), Character.OTHER_NUMBER.toInt(),
                    )
                ) break
                k += Character.charCount(cp)
            }
            return v.substring(k)
        }
    }
}

/** Embedded metadata of a PDF (Swift `PDFBookMetadata`). */
object PdfBookMetadata {
    /** Info + XMP (XMP wins when usable) + the ISBN of pages 1–6 when none was declared. */
    fun read(file: PdfFile, text: (Int) -> String): BookMetadata {
        val info = PdfMetadata.read(file)
        val xmp = info.xmp?.let { XmpMetadata.parse(it) }
        val infoTitle = PdfImporter.usableTitle(info.title)
        val title = xmp?.title?.let { PdfImporter.usableTitle(it) } ?: infoTitle ?: ""
        val author = author(info.author, info.creator, xmp?.creators ?: emptyList())
        val publisher = xmp?.publisher ?: info.publisher ?: ""
        val language = xmp?.language?.let { MetadataRules.language(it) }?.takeIf { it.isNotEmpty() } ?: info.language ?: ""
        var isbn = xmp?.isbn ?: ISBN.forImport(info.isbn ?: "")
        if (isbn.isEmpty()) {
            for (i in 0 until minOf(6, file.pageCount)) {
                val found = ISBN.find(text(i))
                if (found != null) { isbn = found; break }
            }
        }
        return BookMetadata(title, author, xmp?.year, publisher, isbn, language)
    }

    /** The PDF's author (Swift `PDFBookMetadata.author`, «Junk XMP authors»; `metadata.pdfAuthor`). */
    fun author(info: String?, creator: String?, xmp: List<String>): String {
        val names = xmp.flatMap(AuthorList::pdfNames).filter { !AuthorList.isJunk(it, creator) }
        val infoAuthor = info?.let(AuthorList::pdfNames)?.filterNot { AuthorList.isJunk(it, creator) }
            ?.joinToString("; ")?.takeIf { it.isNotEmpty() }
        if (names.isNotEmpty()) {
            if (infoAuthor != null && names.size == 1 && AuthorList.words(names[0]).size == 1 && AuthorList.words(infoAuthor).size >= 2) return infoAuthor
            return names.joinToString(", ")
        }
        return infoAuthor ?: ""
    }
}

/** Options of an import batch (Swift `ImportOptions`). */
typealias ScanReader = (File, Int) -> String

internal fun scanText(native: String, file: File, index: Int, read: ScanReader?): String {
    if (read == null || native.asSequence().filter { it.isLetter() }.take(20).count() >= 20) return native
    return read(file, index).takeIf { it.length > native.length } ?: native
}

data class ImportOptions(
    val categoryId: String? = null,
    val tags: List<String> = emptyList(),
    val perFileSeconds: Double = 120.0,
    val minimumFreeBytes: Long = 1L shl 30,
    val rasterizer: PageRasterizer = FakeImages,
    val decoder: ImageDecoder = FakeImages,
    val scanReader: ScanReader? = null,
    val organizeOffline: Boolean = false,
)

enum class ImportStatus(val raw: String) { LOADING("loading"), ADDED("added"), SKIPPED("skipped"), REJECTED("rejected"), FAILED("failed"), CANCELLED("cancelled") }

/** The outcome (or current state) of one file (Swift `ImportResult`). */
data class ImportResult(
    val path: String,
    val status: ImportStatus,
    val book: Book? = null,
    val error: LibretaException? = null,
    val duplicateId: String? = null,
    val duplicateTitle: String? = null,
) {
    val label: String
        get() {
            fun reason(e: LibretaException?): String {
                val m = e?.message
                if (m.isNullOrEmpty()) return "error desconocido"
                val firstLen = Character.charCount(m.codePointAt(0))
                if (m.length > firstLen && Character.isUpperCase(m.codePointAt(firstLen))) return m
                return m.substring(0, firstLen).lowercase(java.util.Locale.ROOT) + m.substring(firstLen)
            }
            return when (status) {
                ImportStatus.LOADING -> "Cargando…"
                ImportStatus.ADDED -> when {
                    book?.textState != TextState.NONE -> "Cargado"
                    book.format == BookFormat.EPUB -> "Cargado · sin texto"
                    else -> "Cargado · sin texto (escaneado)"
                }
                ImportStatus.SKIPPED -> "Omitido · ya está: ${duplicateTitle ?: ""}"
                ImportStatus.REJECTED -> "Rechazado · ${reason(error)}"
                ImportStatus.FAILED -> "Falló · ${reason(error)}"
                ImportStatus.CANCELLED -> "Cancelado"
            }
        }

    val json: JsonValue
        get() {
            val o = linkedMapOf<String, JsonValue>("path" to JsonValue.Str(path), "status" to JsonValue.Str(status.raw), "label" to JsonValue.Str(label))
            book?.let { o["book"] = it.json }
            duplicateId?.let { o["duplicateOf"] = obj("id" to JsonValue.Str(it), "title" to JsonValue.Str(duplicateTitle ?: "")) }
            error?.let { e ->
                val err = linkedMapOf<String, JsonValue>("code" to JsonValue.Str(e.code.raw), "message" to JsonValue.Str(e.message))
                e.hint?.let { err["hint"] = JsonValue.Str(it) }
                o["error"] = JsonValue.Obj(err)
            }
            return JsonValue.Obj(o)
        }
}

/** «n archivos · c cargados · o omitidos · f fallaron». */
class ImportSummary(results: List<ImportResult>) {
    val files = results.size
    val added = results.count { it.status == ImportStatus.ADDED }
    val skipped = results.count { it.status == ImportStatus.SKIPPED }
    val rejected = results.count { it.status == ImportStatus.REJECTED }
    val failed = results.count { it.status == ImportStatus.FAILED }
    val cancelled = results.count { it.status == ImportStatus.CANCELLED }
    val header: String get() = Format.batchHeader(files, added, skipped, failed, rejected)
}

/** The import pipeline (Swift `Importer`, docs/SPEC.md «Import pipeline»). */
object Importer {
    val PDF_LIMITS = PdfBook.PDF_LIMITS
    const val MAX_EPUB_BYTES: Long = 1L shl 30
    private val extensions = setOf("pdf", "epub")
    const val NOT_PDF_OR_EPUB = "No es PDF ni EPUB"
    const val DAMAGED_EPUB = "El EPUB está dañado"
    const val PASSWORD_MESSAGE = "PDF protegido con contraseña"
    /** A file that starts with `%PDF-` whose structure cannot be read (Implementation decisions «Damaged PDFs»). */
    const val DAMAGED_PDF = "El PDF está dañado"
    const val DAMAGED_PDF_HINT = "Volvé a descargarlo, o guardalo de nuevo como PDF desde el programa que lo creó"
    private val rejectionMessages = setOf(NOT_PDF_OR_EPUB, EpubPackage.DRM, PASSWORD_MESSAGE)
    private fun timeoutError() = Errors.ioError("El archivo tardó demasiado")

    /** The files of a batch (see the Swift doc): folders walked recursively for `.pdf`/`.epub`, sorted by relative path. */
    fun collect(paths: List<File>): List<File> {
        val out = ArrayList<File>()
        for (p in paths) {
            if (!p.exists() || !p.isDirectory) { out.add(p); continue }
            val found = ArrayList<Pair<String, File>>()
            val stack = ArrayList<Pair<File, String>>()
            stack.add(p to "")
            while (stack.isNotEmpty()) {
                val (dir, rel) = stack.removeAt(stack.size - 1)
                val items = dir.listFiles() ?: continue
                for (item in items) {
                    val name = item.name
                    if (name.startsWith(".")) continue
                    val r = if (rel.isEmpty()) name else "$rel/$name"
                    val path = item.toPath()
                    if (Files.isSymbolicLink(path)) {
                        if (Files.isDirectory(path)) continue
                    } else if (Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) {
                        stack.add(item to r)
                        continue
                    }
                    if (Paths.pathExtension(name).lowercase(java.util.Locale.ROOT) in extensions) found.add(r to item)
                }
            }
            found.sortWith { a, b -> a.first.compareTo(b.first) }
            out.addAll(found.map { it.second })
        }
        return out
    }

    /** Imports a batch; `progress(index, result)` when a file starts and ends. */
    fun run(
        library: Library, paths: List<File>, options: ImportOptions = ImportOptions(),
        progress: (Int, ImportResult) -> Unit = { _, _ -> }, isCancelled: () -> Boolean = { false },
    ): List<ImportResult> {
        val files = collect(paths)
        val results = ArrayList<ImportResult>()
        val batchHashes = HashMap<String, Pair<String, String>>()
        for ((i, f) in files.withIndex()) {
            if (isCancelled()) {
                val r = ImportResult(f.path, ImportStatus.CANCELLED)
                results.add(r); progress(i, r); continue
            }
            progress(i, ImportResult(f.path, ImportStatus.LOADING))
            val r = try {
                importFile(library, f, options, batchHashes, isCancelled)
            } catch (e: LibretaException) {
                if (e.isCancellation) ImportResult(f.path, ImportStatus.CANCELLED)
                else ImportResult(f.path, if (e.message in rejectionMessages) ImportStatus.REJECTED else ImportStatus.FAILED, error = e)
            } catch (e: Exception) {
                ImportResult(f.path, ImportStatus.FAILED, error = Errors.ioError(SystemErrorText.spanish(e)))
            }
            results.add(r)
            progress(i, r)
        }
        return results
    }

    internal enum class Kind { PDF, EPUB }

    internal class Prepared(
        val format: BookFormat,
        var metadata: BookMetadata,
        val pageCount: Int,
        val chapterCount: Int?,
        val tocCount: Int,
        val pageLabels: JsonValue?,
        val cover: ByteArray?,
        val coverSource: BookCover.Source?,
        val sample: String = "",
    )

    internal fun detect(file: File): Kind {
        if (!file.exists()) throw Errors.notFound("No existe «${file.name}»")
        if (file.isDirectory || !file.canRead()) throw Errors.ioError("No se puede leer «${file.name}»")
        val head = try {
            file.inputStream().use { input ->
                val buf = ByteArray(1024)
                var n = 0
                while (n < buf.size) {
                    val r = input.read(buf, n, buf.size - n)
                    if (r < 0) break
                    n += r
                }
                buf.copyOf(n)
            }
        } catch (e: java.io.IOException) {
            throw Errors.ioError("No se puede leer «${file.name}»: ${SystemErrorText.spanish(e)}")
        }
        val pdf = "%PDF-".toByteArray()
        for (k in 0..head.size - pdf.size) {
            if ((pdf.indices).all { head[k + it] == pdf[it] }) return Kind.PDF
        }
        if (head.size >= 2 && head[0] == 0x50.toByte() && head[1] == 0x4B.toByte()) return Kind.EPUB
        throw Errors.invalid(NOT_PDF_OR_EPUB)
    }

    private fun importFile(
        library: Library, file: File, options: ImportOptions, batchHashes: HashMap<String, Pair<String, String>>, isCancelled: () -> Boolean,
    ): ImportResult {
        val deadline = System.nanoTime() + (options.perFileSeconds * 1e9).toLong()
        val stop: () -> Boolean = { isCancelled() || System.nanoTime() > deadline }
        fun check() {
            if (isCancelled()) throw Errors.cancelled
            if (System.nanoTime() > deadline) throw timeoutError()
        }
        val kind = detect(file)
        val sha = try {
            Hashing.sha256(file, stop)
        } catch (e: LibretaException) {
            if (e.isCancellation) check()
            throw e
        }
        library.bookBySha256(sha)?.let { return ImportResult(file.path, ImportStatus.SKIPPED, duplicateId = it.id, duplicateTitle = it.title) }
        batchHashes[sha]?.let { (id, title) -> return ImportResult(file.path, ImportStatus.SKIPPED, duplicateId = id, duplicateTitle = title) }
        check()
        val size = file.length()
        val prepared = when (kind) {
            Kind.PDF -> preparePdf(file, options, stop)
            Kind.EPUB -> {
                if (size > MAX_EPUB_BYTES) throw Errors.invalid("El EPUB supera el máximo de 1 GB")
                prepareEpub(file, options)
            }
        }
        check()
        val enriched = if (options.organizeOffline) {
            val m = prepared.metadata
            val guess = OfflineOrganization.predict(prepared.sample, m, prepared.pageCount)
            prepared.metadata = m.copy(title = m.title.ifEmpty { guess.title.orEmpty() },
                author = m.author.ifEmpty { guess.author.orEmpty() }, language = m.language.ifEmpty { guess.language.orEmpty() })
            val vocabulary = offlineSeeds.map { it.first }.filterNot { it.startsWith("@") }.toSet()
            val samples = library.loadBooks("b.deleted_at IS NULL ORDER BY b.added_at DESC, b.file_sha256 LIMIT 256")
            val neighbors = samples.map { it.title to it.tags.filter(vocabulary::contains) }
            val related = TopicClusters.infer(prepared.metadata.title, neighbors)
            options.copy(categoryId = options.categoryId ?: Category.builtins.firstOrNull { it.slug == guess.category }?.id,
                tags = options.tags + (guess.tags + related).distinct().take(3))
        } else options
        prepared.metadata = prepared.metadata.completed(file.name)
        val book = commit(library, file, sha, size, prepared, enriched, isCancelled)
        batchHashes[sha] = book.id to book.title
        return ImportResult(file.path, ImportStatus.ADDED, book)
    }

    internal fun preparePdf(file: File, options: ImportOptions, stop: () -> Boolean): Prepared {
        val pdf = try {
            PdfBook.openFile(file)
        } catch (e: LibretaException) {
            if (e.message == PdfImporter.ENCRYPTED) throw Errors.invalid(PASSWORD_MESSAGE)
            // Detection already saw `%PDF-`: a file that still cannot be opened is a damaged PDF (round 3).
            if (e.message == PdfImporter.NOT_A_PDF) throw Errors.invalid(DAMAGED_PDF, DAMAGED_PDF_HINT)
            throw e
        }
        pdf.use { return preparePdf(file, pdf, options, stop) }
    }

    private fun preparePdf(file: File, pdf: PdfFile, options: ImportOptions, stop: () -> Boolean): Prepared {
        val count = pdf.pageCount
        if (count <= 0) throw Errors.invalid("El PDF no tiene páginas")
        if (count > PDF_LIMITS.maxPages) throw Errors.invalid("demasiadas páginas ($count)")
        val limits = ExtractionLimits.LECTURAS.copy(perDocumentMillis = 60_000)
        val session = PdfTextExtractor.session(pdf, limits)
        val texts = HashMap<Int, String>()
        fun text(i: Int): String {
            if (stop()) session.cancel()
            texts[i]?.let { return it }
            val t = scanText(session.text(i), file, i, if (i < 3 && !stop()) options.scanReader else null)
            texts[i] = t
            return t
        }
        val metadata = PdfBookMetadata.read(pdf, ::text)
        var cover: ByteArray? = null
        if (!stop()) {
            val facts = PdfPageFacts.facts(pdf, 0, text(0), limits)
            var ink = 0.0
            if (CoverRules.needsInk(facts.letters, facts.largestImageCoverage) && !stop()) {
                ink = options.rasterizer.inkCoverage(file, 0) ?: 0.0
            }
            if (CoverRules.looksLikeCover(facts.letters, facts.largestImageCoverage, ink)) {
                cover = options.rasterizer.render(file, 0, CoverRules.MAX_PIXELS)
            }
        }
        return Prepared(
            BookFormat.PDF, metadata, count, null, PdfOutline.topLevelCount(pdf), PageLabels.read(pdf), cover,
            if (cover == null) null else BookCover.Source.PDF_PAGE,
            if (options.organizeOffline) (0 until minOf(3, count)).joinToString("\n") { text(it).take(8000) } else "",
        )
    }

    internal fun prepareEpub(file: File, options: ImportOptions): Prepared {
        val pkg = try {
            EpubPackage(file)
        } catch (e: LibretaException) {
            if (e.message == EpubPackage.DRM) throw e
            if (e.message.startsWith("El EPUB no es un zip") || e.message == NOT_PDF_OR_EPUB) throw Errors.invalid(NOT_PDF_OR_EPUB)
            throw e
        }
        pkg.use {
            var letters = 0
            val sample = StringBuilder()
            val spine = pkg.linearSpine
            var damaged = 0
            for (item in spine) {
                // A chapter that cannot be read (zip error) or recovered (placeholder) is damaged (Swift `prepareEPUB`).
                val data = runCatching { pkg.data(item.path) }.getOrNull()
                val doc = data?.let { d -> runCatching { EpubSanitizer.sanitize(d, "", null as Set<String>?) }.getOrNull() }
                if (doc == null || doc.placeholder) { damaged++; continue }
                if (options.organizeOffline && sample.length < 24000) {
                    sample.appendLine(doc.blocks.joinToString("\n").take(24000 - sample.length))
                }
                letters += doc.blocks.sumOf { EpubText.letters(it) }
            }
            if (spine.isNotEmpty() && damaged == spine.size) throw Errors.invalid(DAMAGED_EPUB)
            val toc = pkg.tocTopLevelCount()
            var cover: ByteArray? = null
            val path = pkg.resolvedCoverPath()
            val data = path?.let { runCatching { pkg.data(it, CoverRules.MAX_IMAGE_BYTES) }.getOrNull() }
            if (data != null) cover = runCatching { options.decoder.coverJpeg(data, CoverRules.MAX_PIXELS) }.getOrNull()
            return Prepared(
                BookFormat.EPUB, pkg.bookMetadata, EpubText.estimatedPages(letters), toc ?: spine.size, toc ?: 0, null, cover,
                if (cover == null) null else BookCover.Source.EPUB, sample.toString(),
            )
        }
    }

    /** Copies `source` to `dest`, verifies its sha256 and flushes it. */
    internal fun copyVerified(source: File, dest: File, sha: String, isCancelled: () -> Boolean) {
        dest.delete()
        try {
            Files.copy(source.toPath(), dest.toPath(), StandardCopyOption.REPLACE_EXISTING)
        } catch (e: java.io.IOException) {
            throw Errors.ioError("No se puede copiar «${source.name}»: ${SystemErrorText.spanish(e)}")
        }
        val copied = Hashing.sha256(dest, isCancelled)
        if (copied != sha) throw Errors.ioError("La copia de «${source.name}» no coincide con el original")
        fullSync(dest)
    }

    internal fun commit(
        library: Library, source: File, sha: String, size: Long, p: Prepared, options: ImportOptions, isCancelled: () -> Boolean,
    ): Book {
        val loc = library.location
        val free = loc.booksDir.usableSpace
        if (free > 0 && free - size < options.minimumFreeBytes) throw Errors.ioError("No hay espacio suficiente")
        val id = IdGenerator.make()
        val tmp = File(loc.tmpDir, "$id.part")
        try {
            copyVerified(source, tmp, sha, isCancelled)
            if (isCancelled()) throw Errors.cancelled
            var coverJson = BookCover.generated
            var coverColor = CoverPalette.color(p.metadata.title, null).background
            val coverFile = loc.coverFile(id)
            val image = p.cover
            val src = p.coverSource
            if (image != null && src != null) {
                val color = runCatching { CoverImages.store(image, coverFile, options.decoder) }.getOrNull()
                if (color != null) {
                    val generated = Category.builtins.any {
                        it.id == options.categoryId && (it.slug in Category.guideSlugs || it.slug in setOf("papers", "apuntes", "ejercicios"))
                    }
                    val mode = if (generated) BookCover.Mode.GENERATED else BookCover.Mode.BOOK
                    coverJson = BookCover(mode, src, if (src == BookCover.Source.PDF_PAGE) 1 else null)
                    if (!generated) coverColor = color
                }
            }
            val m = p.metadata
            var placed: File? = null
            try {
                library.write {
                    val name = library.freeFileName(FileNaming.name(m.author, m.title, m.year, p.format.fileExtension), null)
                    val dest = loc.bookFile(name)
                    val now = library.now()
                    library.db.run(
                        "INSERT INTO files (sha256, format, file_name, name_key, byte_size, added_at) VALUES (?, ?, ?, ?, ?, ?)",
                        sha, p.format.raw, name, TextKey.fileNameKey(name), size, now,
                    )
                    val category = options.categoryId ?: Category.defaultId
                    library.db.run(
                        """INSERT INTO books (id, file_sha256, original_name, title, author, year, publisher, isbn, language, category_id,
                               page_count, chapter_count, toc_count, page_labels_json, cover_json, cover_color, text_state, title_key,
                               author_key, added_at, updated_at)
                           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?, ?)""",
                        id, sha, TextKey.nfc(source.name), m.title, m.author, m.year, m.publisher, m.isbn, m.language, category,
                        p.pageCount, p.chapterCount, p.tocCount, p.pageLabels?.let { CanonicalJson.string(it) }, CanonicalJson.string(coverJson.json),
                        coverColor, Titles.collationKey(m.title), Titles.collationKey(m.author), now, now,
                    )
                    if (options.tags.isNotEmpty()) library.addTags(options.tags, id)
                    library.rewriteMetaIndex(id)
                    try {
                        Files.move(tmp.toPath(), dest.toPath(), StandardCopyOption.ATOMIC_MOVE)
                    } catch (e: java.io.IOException) {
                        throw Errors.ioError("No se puede guardar «$name»: ${SystemErrorText.spanish(e)}")
                    }
                    placed = dest
                    fullSync(loc.booksDir)
                }
            } catch (e: Throwable) {
                placed?.let { runCatching { Files.move(it.toPath(), tmp.toPath()) } }
                coverFile.delete()
                throw e
            }
            return library.requireBook(id)
        } finally {
            tmp.delete()
        }
    }
}

/**
 * The full-text indexer (Swift `Indexer`; docs/SPEC.md «Import pipeline» step 7, D2, D9): books FIFO by `added_at`,
 * claimed so two processes never index the same book, written to `page_text` 25 units per transaction, resumable.
 */
class Indexer(val library: Library, val owner: String, private val scanReader: ScanReader? = null) {
    private class OwnershipLost : RuntimeException()

    /** Claims of dead owners (heartbeat older than 60 s) go back to `pending`. Returns how many. */
    fun releaseStaleClaims(): Int = library.write {
        val limit = library.now() - STALE_AFTER_MS
        val n = library.db.scalarInt(
            "SELECT COUNT(*) FROM books WHERE text_state = 'indexing' AND (text_heartbeat IS NULL OR text_heartbeat < ?)", limit,
        )
        library.db.run(
            "UPDATE books SET text_state = 'pending', text_owner = NULL, text_heartbeat = NULL\n" +
                "WHERE text_state = 'indexing' AND (text_heartbeat IS NULL OR text_heartbeat < ?)",
            limit,
        )
        n
    }

    /** Claims `bookId` (D9). False when another live owner has it or it is not pending. */
    fun claim(bookId: String): Boolean = library.write {
        val now = library.now()
        library.db.run(
            "UPDATE books SET text_state = 'indexing', text_owner = ?, text_heartbeat = ?\n" +
                "WHERE id = ? AND deleted_at IS NULL AND (text_state = 'pending' OR (text_state = 'indexing' AND text_heartbeat < ?))",
            owner, now, bookId, now - STALE_AFTER_MS,
        )
        library.db.queryOne("SELECT text_owner FROM books WHERE id = ? AND text_state = 'indexing'", bookId)?.string("text_owner") == owner
    }

    /** The next pending book (FIFO by `added_at`, then id), claimed; null when none. */
    fun claimNext(): String? {
        while (true) {
            val id = library.read {
                library.db.queryOne("SELECT id FROM books WHERE text_state = 'pending' AND deleted_at IS NULL ORDER BY added_at, id LIMIT 1")
                    ?.string("id")
            } ?: return null
            if (claim(id)) return id
        }
    }

    /** Puts a failed (or finished) book back in the queue («Reintentar»): its rows are removed. */
    fun requeue(bookId: String) {
        library.write {
            library.db.run("DELETE FROM page_text WHERE book_id = ?", bookId)
            library.db.run(
                "UPDATE books SET text_state = 'pending', text_units_done = 0, text_error = NULL, text_owner = NULL, text_heartbeat = NULL\nWHERE id = ?",
                bookId,
            )
        }
    }

    /** Indexes every pending book; `progress(bookId, done, total)` after each batch. Returns the ids indexed. */
    fun runAll(progress: (String, Int, Int) -> Unit = { _, _, _ -> }, isCancelled: () -> Boolean = { false }): List<String> {
        releaseStaleClaims()
        val done = ArrayList<String>()
        while (!isCancelled()) {
            val id = claimNext() ?: break
            index(id, { d, t -> progress(id, d, t) }, isCancelled)
            done.add(id)
        }
        return done
    }

    /** Indexes one claimed book to the end (or until cancelled: the claim is released and the book stays resumable). */
    fun index(bookId: String, progress: (Int, Int) -> Unit = { _, _ -> }, isCancelled: () -> Boolean = { false }) {
        val book = library.requireBook(bookId)
        try {
            when (book.format) {
                BookFormat.PDF -> indexPdf(book, progress, isCancelled)
                BookFormat.EPUB -> indexEpub(book, progress, isCancelled)
            }
            if (isCancelled()) { release(bookId); return }
            finish(bookId)
        } catch (e: OwnershipLost) {
            // Another owner took the book over.
        } catch (e: LibretaException) {
            if (e.isCancellation) release(bookId) else fail(bookId, e.message)
        } catch (e: Exception) {
            fail(bookId, e.message ?: e.javaClass.simpleName)
        }
    }

    private fun fail(bookId: String, message: String) {
        library.write {
            library.db.run(
                "UPDATE books SET text_state = 'failed', text_error = ?, text_owner = NULL, text_heartbeat = NULL\nWHERE id = ? AND text_owner = ?",
                message, bookId, owner,
            )
        }
    }

    private fun release(bookId: String) {
        library.write {
            library.db.run("UPDATE books SET text_state = 'pending', text_owner = NULL, text_heartbeat = NULL WHERE id = ? AND text_owner = ?", bookId, owner)
        }
    }

    private fun commit(bookId: String, units: List<Pair<Int, String>>, doneUnits: Int) {
        library.write {
            val o = library.db.queryOne("SELECT text_owner FROM books WHERE id = ? AND text_state = 'indexing'", bookId)?.string("text_owner")
            if (o != owner) throw OwnershipLost()
            for ((unit, text) in units) {
                if (text.isEmpty()) continue
                library.db.run("INSERT OR REPLACE INTO page_text (book_id, unit, text) VALUES (?, ?, ?)", bookId, unit, text)
            }
            library.db.run("UPDATE books SET text_units_done = ?, text_heartbeat = ? WHERE id = ?", doneUnits, library.now(), bookId)
        }
    }

    private fun indexPdf(book: Book, progress: (Int, Int) -> Unit, isCancelled: () -> Boolean) {
        PdfBook.openFile(library.location.bookFile(book.fileName)).use { file -> indexPdf(book, file, progress, isCancelled) }
    }

    private fun indexPdf(book: Book, file: PdfFile, progress: (Int, Int) -> Unit, isCancelled: () -> Boolean) {
        val session = PdfTextExtractor.session(file, ExtractionLimits.LECTURAS)
        val total = file.pageCount
        var unit = book.textUnitsDone
        while (unit < total) {
            if (isCancelled()) { session.cancel(); throw Errors.cancelled }
            val end = minOf(total, unit + BATCH_SIZE)
            val batch = (unit until end).map {
                if (isCancelled()) { session.cancel(); throw Errors.cancelled }
                val text = scanText(session.text(it), library.location.bookFile(book.fileName), it, scanReader)
                (it + 1) to if (scanReader == null) text else OfflineOrganization.repair(text)
            }
            if (isCancelled()) throw Errors.cancelled
            commit(book.id, batch, end)
            unit = end
            progress(unit, total)
        }
    }

    private fun indexEpub(book: Book, progress: (Int, Int) -> Unit, isCancelled: () -> Boolean) {
        EpubPackage(library.location.bookFile(book.fileName)).use { pkg ->
            val spine = pkg.linearSpine
            val total = spine.size
            var unit = book.textUnitsDone
            while (unit < total) {
                if (isCancelled()) throw Errors.cancelled
                val end = minOf(total, unit + BATCH_SIZE)
                val batch = (unit until end).map { i ->
                    val data = runCatching { pkg.data(spine[i].path) }.getOrNull()
                    i to (data?.let { EpubText.blocks(it).joinToString("\n") } ?: "")
                }
                commit(book.id, batch, end)
                unit = end
                progress(unit, total)
            }
        }
    }

    /** `done`, or `none` when ≥ 90 % of the units have fewer than 20 letters (rows kept). */
    private fun finish(bookId: String) {
        library.write {
            val units = library.db.scalarInt("SELECT text_units_done FROM books WHERE id = ?", bookId)
            var withText = 0
            for (r in library.db.query("SELECT text FROM page_text WHERE book_id = ?", bookId)) {
                if (EpubText.letters(r.string("text") ?: "") >= MIN_LETTERS) withText += 1
            }
            val state = if (units == 0 || (units - withText).toDouble() >= NO_TEXT_SHARE * units) "none" else "done"
            library.db.run(
                "UPDATE books SET text_state = ?, text_error = NULL, text_owner = NULL, text_heartbeat = NULL WHERE id = ? AND text_owner = ?",
                state, bookId, owner,
            )
        }
    }

    companion object {
        const val BATCH_SIZE = 25
        const val STALE_AFTER_MS = 60_000L
        const val HEARTBEAT_EVERY_MS = 10_000L
        const val NO_TEXT_SHARE = 0.9
        const val MIN_LETTERS = 20

        fun cliOwner(): String = "cli:${ProcessHandle.current().pid()}:${System.currentTimeMillis()}"
    }
}
