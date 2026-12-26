package dev.lecturas.core.conformance

import dev.lecturas.core.AuthorList
import dev.lecturas.core.BookMetadata
import dev.lecturas.core.CoverClusters
import dev.lecturas.core.CoverLayout
import dev.lecturas.core.CoverPalette
import dev.lecturas.core.CoverRules
import dev.lecturas.core.FileNaming
import dev.lecturas.core.FilenameParser
import dev.lecturas.core.FocusTint
import dev.lecturas.core.Format
import dev.lecturas.core.ISBN
import dev.lecturas.core.LengthBucket
import dev.lecturas.core.Locator
import dev.lecturas.core.MetadataRules
import dev.lecturas.core.SearchQueryBuilder
import dev.lecturas.core.ShelfLayout
import dev.lecturas.core.SpanishHyphenation
import dev.lecturas.core.TagRules
import dev.lecturas.core.TextKey
import dev.lecturas.core.jsonOptInt
import dev.lecturas.core.jsonOptString
import dev.lecturas.core.obj
import dev.libreta.core.CanonicalJson
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import java.io.File

/**
 * The Kotlin runner of Lecturas' shared conformance corpus (`conformance/`, see conformance/README.md): the same
 * fixtures, the same functions and the same recorded outputs as the Swift runner
 * (Tests/LecturasCoreTests/Conformance/ConformanceTests.swift). Outputs are recorded by the Swift runner only; this one
 * never writes them.
 */
object LecturasConformance {
    /** `conformance/` at the repository root: the `lecturas.conformance.dir` system property, else found upwards. */
    val root: File by lazy {
        System.getProperty("lecturas.conformance.dir")?.let { File(it) }?.takeIf { it.isDirectory }
            ?: generateSequence(File("").absoluteFile) { it.parentFile }
                .map { File(it, "conformance") }
                .firstOrNull { File(it, "schema.json").isFile }
            ?: error("conformance/ not found: set -Dlecturas.conformance.dir")
    }

    /** `{"error": "<code>"}`, as the Swift runner's `err`. */
    fun err(e: Throwable): JsonValue =
        obj("error" to JsonValue.Str((e as? LibretaException)?.code?.raw ?: "unknown"))

    private fun JsonValue.field(k: String): JsonValue? = objectValue?.get(k)

    /** The pure functions of the `pure/` and `covers/` fixtures (the Swift runner's `eval`). */
    fun eval(fn: String, v: JsonValue): JsonValue {
        fun s() = v.stringValue ?: ""
        fun f(k: String) = v.field(k)
        return try {
            when (fn) {
                "textkey.lower" -> JsonValue.Str(TextKey.lower(s()))
                "textkey.coverTitleKey" -> JsonValue.Str(TextKey.coverTitleKey(s()))
                "textkey.fileNameKey" -> JsonValue.Str(TextKey.fileNameKey(s()))
                "tag.clean" -> JsonValue.Str(TagRules.sanitize(s()))
                "tag.key" -> JsonValue.Str(TagRules.key(s()))
                "author.split" -> JsonValue.Arr(AuthorList.split(s()).map { JsonValue.Str(it) })
                "author.isJunk" -> JsonValue.Bool(AuthorList.isJunk(f("author")?.stringValue ?: "", f("creator")?.stringValue))
                "filename.parse" -> {
                    val r = FilenameParser.parse(s())
                    obj("title" to JsonValue.Str(r.title), "author" to jsonOptString(r.author), "year" to jsonOptInt(r.year))
                }
                "filename.build" -> JsonValue.Str(
                    FileNaming.name(f("author")?.stringValue ?: "", f("title")?.stringValue ?: "", f("year")?.intValue, f("ext")?.stringValue ?: ""),
                )
                "isbn.normalize" -> jsonOptString(ISBN.normalize(s()))
                "isbn.valid" -> JsonValue.Bool(ISBN.isValid(s()))
                "isbn.twins" -> JsonValue.Arr(ISBN.twins(s()).map { JsonValue.Str(it) })
                "isbn.find" -> jsonOptString(ISBN.find(s()))
                "isbn.forEdit" -> {
                    val r = ISBN.forEdit(s())
                    obj("isbn" to JsonValue.Str(r.isbn), "warning" to jsonOptString(r.warning))
                }
                "metadata.language" -> JsonValue.Str(MetadataRules.language(s()))
                "metadata.yearIn" -> jsonOptInt(MetadataRules.yearIn(s()))
                "length.bucket" -> JsonValue.Str(LengthBucket.of(v.intValue ?: 0).raw)
                "cover.colorIndex" -> JsonValue.Num(CoverPalette.automaticIndex(s()).toDouble())
                "cover.looksLikeCover" -> JsonValue.Bool(
                    CoverRules.looksLikeCover(f("letters")?.intValue ?: 0, f("coverage")?.doubleValue ?: 0.0, f("ink")?.doubleValue ?: 0.0),
                )
                "metadata.completed" -> BookMetadata(
                    title = f("title")?.stringValue ?: "", author = f("author")?.stringValue ?: "", year = f("year")?.intValue,
                ).completed(f("fileName")?.stringValue ?: "").json
                "tint.background" -> JsonValue.Str(FocusTint.background(s()))
                "format.number" -> JsonValue.Str(Format.number(v.intValue ?: 0))
                "format.batchHeader" -> JsonValue.Str(
                    Format.batchHeader(
                        f("files")?.intValue ?: 0, f("added")?.intValue ?: 0, f("skipped")?.intValue ?: 0, f("failed")?.intValue ?: 0,
                        f("rejected")?.intValue ?: 0,
                    ),
                )
                "search.ftsQuery" -> {
                    val parsed = SearchQueryBuilder.parse(s())
                    val terms = parsed.terms
                    val quoted = SearchQueryBuilder.quoted(parsed)
                    obj(
                        "terms" to JsonValue.Arr(terms.map { JsonValue.Str(it) }),
                        "all" to jsonOptString(quoted ?: SearchQueryBuilder.allTerms(terms)),
                        "phrase" to jsonOptString(if (quoted == null) SearchQueryBuilder.phrase(terms) else null),
                        "text" to JsonValue.Bool(SearchQueryBuilder.searchesText(parsed)),
                    )
                }
                "metadata.pdfAuthor" -> JsonValue.Str(
                    dev.lecturas.core.PdfBookMetadata.author(
                        f("info")?.stringValue, f("creator")?.stringValue,
                        (f("xmp") as? JsonValue.Arr)?.items?.mapNotNull { it.stringValue } ?: emptyList(),
                    ),
                )
                "metadata.authorClean" -> JsonValue.Str(MetadataRules.cleanAuthor(s()))
                "epub.authorNames" -> JsonValue.Arr(dev.lecturas.core.EpubAuthors.names(s()).map { JsonValue.Str(it) })
                "locator.parse" -> Locator.fromJson(v).json
                "cover.hyphenation" -> {
                    val clusters = CoverClusters.split(v.stringValue ?: "")
                    val breaks = SpanishHyphenation.breaks(clusters)
                    var last = 0
                    JsonValue.Str((breaks + clusters.size).joinToString("-") { b: Int -> clusters.subList(last, b).joinToString("").also { last = b } })
                }
                "cover.layout" -> {
                    val variant = CoverLayout.Variant.of(f("variant")?.stringValue ?: "full") ?: CoverLayout.Variant.FULL
                    CoverLayout.make(
                        f("title")?.stringValue ?: "", f("author")?.stringValue ?: "", f("showAuthor")?.boolValue ?: true,
                        f("color")?.stringValue, variant,
                    ).json
                }
                "shelf.spine" -> ShelfLayout.spine(
                    f("title")?.stringValue ?: "", f("pages")?.intValue ?: 0, f("color")?.stringValue ?: "",
                    f("scale")?.doubleValue ?: 1.0,
                ).json
                "shelf.rows" -> {
                    val books = ((f("books") as? JsonValue.Arr)?.items ?: emptyList()).mapIndexed { i, b ->
                        ShelfLayout.Book(
                            b.field("id")?.stringValue ?: "b$i", b.field("title")?.stringValue ?: "", b.field("pages")?.intValue ?: 0,
                            b.field("color")?.stringValue ?: "",
                        )
                    }
                    val width = f("width")?.doubleValue ?: 0.0
                    val metrics = when (f("metrics")?.stringValue) {
                        "compact" -> ShelfLayout.Metrics.COMPACT
                        "regular" -> ShelfLayout.Metrics.REGULAR
                        else -> ShelfLayout.Metrics.forWidth(width)
                    }
                    JsonValue.Arr(ShelfLayout.rows(books, width, metrics, f("featured")?.boolValue ?: false).map { it.json })
                }
                else -> obj("error" to JsonValue.Str("unknown function $fn"))
            }
        } catch (e: LibretaException) {
            err(e)
        }
    }

    /**
     * Runs a `{"groups": [{"fn", "cases": [{"in", "out"}]}]}` file with `evaluate` and returns one line per case whose
     * output differs from the recorded `out` (canonical JSON compared). Groups whose function `evaluate` does not know
     * (null) are added to `pending` as «file fn» and not run.
     */
    fun runGroups(
        rel: String,
        pending: MutableSet<String> = HashSet(),
        evaluate: (String, JsonValue) -> JsonValue? = ::eval,
    ): List<String> {
        val file = File(root, rel)
        val doc = JsonValue.parse(file.readBytes())
        val groups = doc.field("groups")?.arrayValue ?: return listOf("$rel: sin groups")
        val failures = ArrayList<String>()
        for (g in groups) {
            val fn = g.field("fn")?.stringValue ?: continue
            for (c in g.field("cases")?.arrayValue ?: emptyList()) {
                val input = c.field("in") ?: continue
                val got = evaluate(fn, input)
                if (got == null) { pending += "$rel $fn"; break }
                val want = c.field("out")
                if (want == null || CanonicalJson.string(want) != CanonicalJson.string(got)) {
                    failures += "$rel $fn ${CanonicalJson.string(input)}: esperado ${want?.let(CanonicalJson::string) ?: "—"}, " +
                        "obtenido ${CanonicalJson.string(got)}"
                }
            }
        }
        return failures
    }
}

/** The ported part of the `reader/` fixtures (the Swift runner's `ReaderConformanceTests.eval`); null for a function not ported yet. */
object ReaderConformance {
    private fun JsonValue.field(k: String): JsonValue? = objectValue?.get(k)

    val files: File get() = File(LecturasConformance.root, "reader/files")
    private val epubs = HashMap<String, dev.lecturas.core.EpubBook>()

    fun epub(name: String): dev.lecturas.core.EpubBook = epubs.getOrPut(name) { dev.lecturas.core.EpubBook(File(files, name)) }

    private val pdfs = HashMap<String, dev.lecturas.core.PdfBook>()

    fun pdf(name: String): dev.lecturas.core.PdfBook = pdfs.getOrPut(name) { dev.lecturas.core.PdfBook(File(files, name)) }

    private fun point(v: JsonValue?): Pair<Double, Double> {
        val a = v?.arrayValue?.mapNotNull { it.doubleValue } ?: listOf(0.0, 0.0)
        return (a.firstOrNull() ?: 0.0) to (if (a.size > 1) a[1] else 0.0)
    }

    /** `[a, b]` → `[a, max(a, b))` as a pair of bounds. */
    private fun range(v: JsonValue?): Pair<Int, Int> {
        val a = ints(v)
        val lo = a.firstOrNull() ?: 0
        return lo to maxOf(lo, if (a.size > 1) a[1] else 0)
    }

    private fun rangeJson(r: IntRange?): JsonValue =
        r?.let { JsonValue.Arr(listOf(JsonValue.Num(it.first.toDouble()), JsonValue.Num((it.last + 1).toDouble()))) } ?: JsonValue.Null

    private fun quadsJson(q: List<List<Double>>): JsonValue = JsonValue.Arr(q.map { JsonValue.Arr(it.map { d -> JsonValue.Num(d) }) })

    private fun positioned(v: JsonValue?): dev.lecturas.core.PositionedText {
        val o = v?.objectValue ?: emptyMap()
        val quads = o["quads"]?.arrayValue?.map { q -> q.arrayValue?.mapNotNull { it.doubleValue } } ?: emptyList()
        return dev.lecturas.core.PositionedText(o["text"]?.stringValue ?: "", quads)
    }

    /** Optional library hook for `search.inBook` (set by the test once the import pipeline is available). */
    var library: ((String, Boolean) -> Pair<dev.lecturas.core.Library, String>?)? = null

    private fun ints(v: JsonValue?): List<Int> = v?.arrayValue?.mapNotNull { it.intValue } ?: emptyList()
    private fun intsJson(l: List<Int>): JsonValue = JsonValue.Arr(l.map { JsonValue.Num(it.toDouble()) })

    fun documentJson(d: dev.lecturas.core.SanitizedDocument): JsonValue = obj(
        "xhtml" to JsonValue.Str(String(d.xhtml, Charsets.UTF_8)),
        "blocks" to JsonValue.Arr(d.blocks.map { JsonValue.Str(it) }),
        "placeholder" to JsonValue.Bool(d.placeholder),
        "letters" to JsonValue.Num(dev.lecturas.core.EpubText.letters(d.textMap.text).toDouble()),
        "text" to JsonValue.Str(d.textMap.text),
        "map" to JsonValue.Arr(d.textMap.entries.map { JsonValue.Arr(listOf(intsJson(it.path), JsonValue.Num(it.start.toDouble()), JsonValue.Num(it.length.toDouble()))) }),
        "ids" to JsonValue.Obj(d.ids.mapValues { intsJson(it.value) }),
        "heading" to JsonValue.Str(d.firstHeading),
    )

    fun eval(fn: String, v: JsonValue): JsonValue? {
        fun s(k: String) = v.field(k)?.stringValue ?: ""
        fun i(k: String) = v.field(k)?.intValue ?: 0
        return try {
            when (fn) {
                "pageLabels.label" -> JsonValue.Str(dev.lecturas.core.PageLabels.label(v.field("ranges"), i("page")))
                "goto.page" -> dev.lecturas.core.GoToPage.resolve(s("input"), v.field("ranges"), i("pageCount"))
                    ?.let { JsonValue.Num(it.toDouble()) } ?: JsonValue.Null
                "goto.percent" -> dev.lecturas.core.GoToPage.percent(v.stringValue ?: "")?.let { JsonValue.Num(it) } ?: JsonValue.Null
                "format.pageOf" -> JsonValue.Str(dev.lecturas.core.ReaderFormat.pageOf(i("page"), i("pageCount"), v.field("ranges")))
                "format.pageOfDetailed" -> JsonValue.Str(dev.lecturas.core.ReaderFormat.pageOfDetailed(i("page"), i("pageCount"), v.field("ranges")))
                "format.spreadOf" -> JsonValue.Str(dev.lecturas.core.ReaderFormat.spreadOf(i("left"), i("right"), i("pageCount"), v.field("ranges")))
                "format.chapterLabel" -> {
                    val (full, short) = dev.lecturas.core.ReaderFormat.chapterLabel(v.stringValue ?: "")
                    obj("full" to JsonValue.Str(full), "short" to JsonValue.Str(short))
                }
                "format.epubPosition" -> JsonValue.Str(
                    dev.lecturas.core.ReaderFormat.epubPosition(v.field("chapter")?.stringValue, v.field("progression")?.doubleValue ?: 0.0),
                )
                "format.ellipsize" -> JsonValue.Str(dev.lecturas.core.ReaderFormat.ellipsize(s("text"), i("max")))
                "epub.spine" -> {
                    val b = epub(s("file"))
                    obj(
                        "spine" to JsonValue.Arr(b.spine.map { JsonValue.Str(it.path) }), "letters" to intsJson(b.letterCounts()),
                        "obfuscated" to JsonValue.Arr(b.obfuscated.sorted().map { JsonValue.Str(it) }),
                    )
                }
                "epub.outline" -> JsonValue.Arr(epub(s("file")).outline().map { it.json })
                "epub.sections" -> JsonValue.Arr(epub(s("file")).spineSections().map { it.json })
                "epub.document" -> documentJson(epub(s("file")).document(i("spine")))
                "epub.locator" -> epub(s("file")).locator(i("spine"), i("offset")).json
                "epub.resolve" -> epub(s("file")).resolve(s("href"), s("base"))?.json ?: JsonValue.Null
                "epub.serve" -> {
                    val (data, type) = epub(s("file")).serve(s("path")) ?: return JsonValue.Null
                    val textual = type.startsWith("text/") || type.endsWith("xml")
                    obj(
                        "mediaType" to JsonValue.Str(type),
                        (if (textual) "text" else "bytes") to
                            (if (textual) JsonValue.Str(dev.lecturas.core.Utf8.decode(data, 0, data.size)) else JsonValue.Num(data.size.toDouble())),
                    )
                }
                "epub.sanitize" -> {
                    val manifest = v.field("manifest")?.arrayValue?.mapNotNull { it.stringValue }?.toSet()
                    val d = dev.lecturas.core.EpubSanitizer.sanitize(s("xhtml").toByteArray(Charsets.UTF_8), s("href"), manifest)
                    obj(
                        "xhtml" to JsonValue.Str(String(d.xhtml, Charsets.UTF_8)), "blocks" to JsonValue.Arr(d.blocks.map { JsonValue.Str(it) }),
                        "placeholder" to JsonValue.Bool(d.placeholder),
                    )
                }
                "epub.css" -> {
                    val manifest = v.field("manifest")?.arrayValue?.mapNotNull { it.stringValue }?.toSet()
                    dev.lecturas.core.EpubSanitizer.sanitizeCSS(s("css"), s("baseDir"), manifest, v.field("dropOnForeignImport")?.boolValue ?: false)
                        ?.let { JsonValue.Str(it) } ?: JsonValue.Null
                }
                "pdf.positioned" -> pdf(s("file")).positionedText(i("page")).json
                "pdf.size" -> {
                    val (w, h) = pdf(s("file")).pageSize(i("page"))
                    JsonValue.Arr(listOf(JsonValue.Num(dev.lecturas.core.round2(w)), JsonValue.Num(dev.lecturas.core.round2(h))))
                }
                "pdf.outline" -> JsonValue.Arr(pdf(s("file")).outline().map { it.json })
                "pdf.links" -> JsonValue.Arr(pdf(s("file")).links(i("page")).map { it.json })
                "pdf.pageLabels" -> {
                    val b = pdf(s("file"))
                    val ranges = dev.lecturas.core.PageLabels.read(b.file)
                    obj(
                        "ranges" to (ranges ?: JsonValue.Null),
                        "labels" to JsonValue.Arr((1..b.pageCount).map { JsonValue.Str(dev.lecturas.core.PageLabels.label(ranges, it)) }),
                    )
                }
                "selection.index" -> {
                    val t = v.field("positioned")?.let { positioned(it) } ?: pdf(s("file")).positionedText(i("page"))
                    val (x, y) = point(v.field("at"))
                    dev.lecturas.core.TextSelection.index(t, x, y, v.field("nearest")?.boolValue ?: true)?.let { JsonValue.Num(it.toDouble()) } ?: JsonValue.Null
                }
                "selection.range" -> {
                    val t = v.field("positioned")?.let { positioned(it) } ?: pdf(s("file")).positionedText(i("page"))
                    val (fx, fy) = point(v.field("from"))
                    val (tx, ty) = point(v.field("to"))
                    val r = dev.lecturas.core.TextSelection.range(t, fx, fy, tx, ty) ?: return JsonValue.Null
                    obj(
                        "range" to rangeJson(r), "text" to JsonValue.Str(dev.lecturas.core.TextSelection.substring(t.text, r.first, r.last + 1)),
                        "quads" to quadsJson(dev.lecturas.core.TextSelection.lineQuads(t, r.first, r.last + 1)),
                    )
                }
                "selection.word" -> {
                    val t = pdf(s("file")).positionedText(i("page"))
                    val (x, y) = point(v.field("at"))
                    val r = dev.lecturas.core.TextSelection.word(t, x, y) ?: return JsonValue.Null
                    obj("range" to rangeJson(r), "text" to JsonValue.Str(dev.lecturas.core.TextSelection.substring(t.text, r.first, r.last + 1)))
                }
                "selection.text" -> rangeJson(dev.lecturas.core.TextSelection.range(s("text"), i("from"), i("to")))
                "selection.lineQuads" -> {
                    val (a, b) = range(v.field("range"))
                    quadsJson(dev.lecturas.core.TextSelection.lineQuads(positioned(v.field("positioned")), a, b))
                }
                "anchor.pdf" -> {
                    val t = pdf(s("file")).positionedText(i("page"))
                    val (a, b) = range(v.field("range"))
                    dev.lecturas.core.HighlightAnchors.pdf(i("page"), t, a, b)?.json ?: JsonValue.Null
                }
                "anchor.reanchor" -> {
                    val a = dev.lecturas.core.HighlightAnchor.fromJson(v.field("anchor") ?: JsonValue.Null)
                    val (b, changed) = a.reanchored(s("text"))
                    obj("anchor" to b.json, "changed" to JsonValue.Bool(changed))
                }
                "anchor.epub" -> {
                    val d = epub(s("file")).document(i("spine"))
                    val (a, b) = range(v.field("range"))
                    dev.lecturas.core.HighlightAnchors.epub(i("spine"), d, a, b)?.json ?: JsonValue.Null
                }
                "anchor.epubReanchor" -> {
                    val a = dev.lecturas.core.HighlightAnchor.fromJson(v.field("anchor") ?: JsonValue.Null)
                    val d = epub(s("file")).document(i("spine"))
                    val (b, changed) = dev.lecturas.core.HighlightAnchors.reanchored(a, d)
                    obj(
                        "anchor" to b.json, "changed" to JsonValue.Bool(changed),
                        "range" to rangeJson(dev.lecturas.core.HighlightAnchors.bodyRange(b, d)),
                    )
                }
                "outline.current" -> {
                    val entries = if (s("file").endsWith(".pdf")) pdf(s("file")).outline() else epub(s("file")).outline()
                    val loc = dev.lecturas.core.Locator.fromJson(v.field("locator") ?: JsonValue.Null)
                    val path = dev.lecturas.core.BookOutline.current(entries, loc)
                    obj(
                        "path" to (path?.let { intsJson(it) } ?: JsonValue.Null),
                        "title" to (path?.let { dev.lecturas.core.BookOutline.entry(entries, it) }?.let { JsonValue.Str(it.title) } ?: JsonValue.Null),
                        "chapter" to (dev.lecturas.core.BookOutline.chapter(entries, loc)?.let { JsonValue.Str(it.title) } ?: JsonValue.Null),
                    )
                }
                "epub.selection" -> {
                    val d = epub(s("file")).document(i("spine"))
                    val from = dev.lecturas.core.EpubPoint.fromJson(v.field("from") ?: JsonValue.Null, "from")
                    val to = dev.lecturas.core.EpubPoint.fromJson(v.field("to") ?: JsonValue.Null, "to")
                    val r = dev.lecturas.core.TextSelection.epubRange(d, from, to) ?: return JsonValue.Null
                    obj(
                        "start" to r.start.json, "end" to r.end.json, "range" to rangeJson(r.range),
                        "text" to JsonValue.Str(dev.lecturas.core.TextSelection.substring(d.textMap.text, r.range.first, r.range.last + 1)),
                    )
                }
                "search.phrase" -> JsonValue.Arr(
                    dev.lecturas.core.TermMatcher.phraseRanges(s("text"), dev.lecturas.core.SearchQueryBuilder.terms(s("query"))).map(::rangeJson),
                )
                "search.terms" -> JsonValue.Arr(
                    dev.lecturas.core.TermMatcher.allTermRanges(s("text"), dev.lecturas.core.SearchQueryBuilder.terms(s("query"))).map(::rangeJson),
                )
                "search.snippet" -> {
                    val (a, b) = range(v.field("range"))
                    val (t, m) = dev.lecturas.core.TermMatcher.snippet(s("text"), a, b)
                    obj("text" to JsonValue.Str(t), "match" to rangeJson(m))
                }
                "search.place" -> {
                    val (a, b) = range(v.field("range"))
                    rangeJson(dev.lecturas.core.InBookSearch.place(s("exact"), a, b, s("text")))
                }
                "search.inBook" -> {
                    val hook = library ?: return null
                    val (lib, id) = hook(s("file"), v.field("indexed")?.boolValue ?: true) ?: return null
                    JsonValue.Arr(dev.lecturas.core.InBookSearch.run(lib, id, s("query"), v.field("limit")?.intValue ?: 50).map { it.json })
                }
                "epub.progression" -> JsonValue.Num(dev.lecturas.core.EpubText.progression(ints(v.field("letters")), i("spine"), i("before")))
                else -> null
            }
        } catch (e: LibretaException) {
            LecturasConformance.err(e)
        }
    }
}

/** `notes/pure.json` (the Swift runner's `NotesConformanceTests.eval`). */
object NotesConformance {
    private fun JsonValue.field(k: String): JsonValue? = objectValue?.get(k)
    private fun pt(p: dev.lecturas.core.PagePoint?): JsonValue =
        p?.let { JsonValue.Arr(listOf(JsonValue.Num(it.x), JsonValue.Num(it.y))) } ?: JsonValue.Null

    fun eval(fn: String, v: JsonValue): JsonValue? {
        fun f(k: String) = v.field(k)
        fun d(k: String) = f(k)?.doubleValue ?: 0.0
        return when (fn) {
            "sticky.iconCenter" -> pt(dev.lecturas.core.StickyLayout.iconCenter(f("anchor") ?: JsonValue.Null, d("width"), d("height")))
            "sticky.iconCenters" -> {
                val notes = (f("notes")?.arrayValue ?: emptyList()).mapIndexed { i, a ->
                    dev.lecturas.core.StickyNote(
                        a.field("id")?.stringValue ?: "n$i", "b", a, 1.0, dev.lecturas.core.AnnotationColor.YELLOW, "", emptyList(),
                        a.field("createdAt")?.longValue ?: 0, 0,
                    )
                }
                val c = dev.lecturas.core.StickyLayout.iconCenters(notes, d("width"), d("height"))
                JsonValue.Obj(LinkedHashMap(c.mapValues { pt(it.value) }))
            }
            "sticky.canvasHeight" -> JsonValue.Num(dev.lecturas.core.StickyLayout.canvasHeight(v.doubleValue))
            "notes.sheetSize" -> {
                val (size, scale) = dev.lecturas.core.NotesNotebook.sheetSize(d("width"), d("height"))
                obj("width" to JsonValue.Num(size.width), "height" to JsonValue.Num(size.height), "scale" to JsonValue.Num(scale))
            }
            "notes.referenceOrigin" -> {
                val rects = (f("elements")?.arrayValue ?: emptyList()).mapNotNull { e -> e.arrayValue?.mapNotNull { it.doubleValue } }
                    .filter { it.size == 4 }.map { dev.lecturas.core.LibretaPackage.Rect(it[0], it[1], it[2], it[3]) }
                pt(dev.lecturas.core.LibretaPackage.referenceOrigin(d("width"), d("height"), rects))
            }
            "notes.notebookId" -> JsonValue.Str(dev.lecturas.core.NotesNotebook.notebookId(v.stringValue ?: ""))
            "notes.referenceText" -> JsonValue.Str(
                dev.lecturas.core.LibretaPackage.referenceText(f("title")?.stringValue ?: "", f("label")?.stringValue ?: ""),
            )
            "notes.notebook" -> {
                val title = f("title")?.stringValue ?: ""
                obj(
                    "title" to JsonValue.Str(dev.lecturas.core.NotesNotebook.title(title)),
                    "cover" to dev.lecturas.core.NotesNotebook.cover(title, f("color")?.stringValue).json,
                )
            }
            "notes.sheetReference" -> {
                val r = if (f("page") != null) dev.lecturas.core.SheetReference.pdf(f("page")?.intValue ?: 1, f("pageLabels"))
                else dev.lecturas.core.SheetReference.epub(f("spine")?.intValue ?: 0, f("chapter")?.stringValue ?: "", d("progression"))
                obj("json" to r.json, "label" to JsonValue.Str(r.label), "position" to JsonValue.Num(r.position))
            }
            "pdf.userPoint" -> {
                val s = dev.lecturas.core.AnnotatedPdf.PageSpace(
                    f("cropBox")?.arrayValue?.mapNotNull { it.doubleValue } ?: emptyList(), f("rotate")?.intValue ?: 0,
                )
                val p = f("point")?.arrayValue?.mapNotNull { it.doubleValue } ?: listOf(0.0, 0.0)
                val u = s.user(p[0], p[1])
                JsonValue.Arr(listOf(JsonValue.Num(u.first), JsonValue.Num(u.second)))
            }
            "pdf.date" -> JsonValue.Str(dev.lecturas.core.AnnotatedPdf.date(v.longValue ?: 0))
            else -> null
        }
    }
}
