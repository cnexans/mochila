package dev.lecturas.core

import dev.lecturas.core.conformance.LecturasConformance
import dev.libreta.core.CanonicalJson
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaErrorCode
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/**
 * The library scenarios of `conformance/scenarios/` (one JSON file per topic), recorded from Swift (`LibraryScenarioTests`): the same
 * steps on a fresh Kotlin library give the same normalized outputs (ids → `@idN` in order of first appearance, times
 * → `@t`, paths → file names, image-cover colours → `@color`).
 */
class LibraryScenarioTest {
    private val names = listOf("import", "naming", "tags", "categories", "filters", "search", "indexing", "cli_refs")

    @Test
    fun scenarios() {
        for (name in names) run(name)
    }

    private fun run(name: String) {
        val file = File(LecturasConformance.root, "scenarios/$name.json")
        val steps = JsonValue.parse(file.readText()).objectValue?.get("steps")?.arrayValue ?: error("$name: sin steps")
        TempLibrary().use { t ->
            val ids = HashMap<String, String>()
            for ((i, step) in steps.withIndex()) {
                val action = step.objectValue?.get("do") ?: continue
                val got = normalize(perform(t.library, action), ids)
                assertEquals("scenarios/$name.json paso $i ${CanonicalJson.string(action)}",
                    step.objectValue?.get("out")?.let(CanonicalJson::string), CanonicalJson.string(got))
            }
        }
    }

    private fun normalize(v: JsonValue, ids: HashMap<String, String>): JsonValue = when (v) {
        is JsonValue.Obj -> {
            val imageCover = v.fields["cover"]?.objectValue?.get("mode")?.stringValue == "book"
            val out = LinkedHashMap<String, JsonValue>()
            for (k in v.fields.keys.sorted()) {
                val value = v.fields.getValue(k)
                out[k] = when {
                    (k.endsWith("At") || k == "at") && value is JsonValue.Num -> JsonValue.Str("@t")
                    k == "path" && value is JsonValue.Str -> JsonValue.Str(java.text.Normalizer.normalize(File(value.value).name, java.text.Normalizer.Form.NFC))
                    imageCover && k == "coverColor" -> JsonValue.Str("@color")
                    else -> normalize(value, ids)
                }
            }
            JsonValue.Obj(out)
        }
        is JsonValue.Arr -> JsonValue.Arr(v.items.map { normalize(it, ids) })
        is JsonValue.Str -> {
            val s = v.value
            if (s.length == 16 && s.all { it in 'a'..'z' || it in '0'..'9' }) JsonValue.Str(ids.getOrPut(s) { "@id${ids.size + 1}" }) else v
        }
        else -> v
    }

    private fun perform(library: Library, action: JsonValue): JsonValue {
        fun f(k: String) = action.objectValue?.get(k)
        fun strings(k: String) = f(k)?.arrayValue?.mapNotNull { it.stringValue } ?: emptyList()
        fun bookId(title: String): String {
            val deleted = library.pendingDeletions().mapNotNull { library.book(it) }
            return (library.books() + deleted).firstOrNull { it.title == title }?.id
                ?: throw LibretaException(LibretaErrorCode.NOT_FOUND, "No hay ningún libro «$title»")
        }
        fun filter() = BookFilter(
            categoryIds = strings("categories").map { library.requireCategory(it).id }.toSet(),
            lengths = strings("lengths").mapNotNull { r -> LengthBucket.entries.firstOrNull { it.raw == r } }.toSet(),
            tags = strings("tags"),
        )
        fun booksJson(books: List<Book>) = obj("books" to JsonValue.Arr(books.map { it.json }))
        fun tagsJson() = JsonValue.Arr(library.tags().map { it.json })
        fun categoriesJson() = JsonValue.Arr(library.categories().map { it.json })
        return try {
            when (val op = f("op")?.stringValue ?: "") {
                "import" -> {
                    val category = f("category")?.stringValue?.let { library.requireCategory(it).id }
                    val options = ImportOptions(categoryId = category, tags = strings("tags"), minimumFreeBytes = 0)
                    val paths = strings("files").map { File(LecturasConformance.root, it) }
                    obj("results" to JsonValue.Arr(Importer.run(library, paths, options).map { it.json }))
                }
                "index" -> {
                    val done = Indexer(library, "scenario").runAll()
                    obj("indexed" to num(done.size), "books" to JsonValue.Arr(library.books(sort = BookSort.TITULO).map { it.json }))
                }
                "list" -> {
                    val sort = f("sort")?.stringValue?.let { BookSort.of(it) ?: throw LibretaException(LibretaErrorCode.INVALID, "orden") } ?: BookSort.DEFAULT
                    booksJson(library.books(filter(), sort, f("reverse")?.boolValue ?: false, f("limit")?.intValue))
                }
                "search" -> {
                    val book = f("book")?.stringValue?.let(::bookId)
                    Search.run(library, f("q")?.stringValue ?: "", filter(), book).json
                }
                "facets" -> {
                    val c = library.facetCounts(filter())
                    val names = library.categories().associate { it.category.id to it.category.name }
                    obj(
                        "categories" to JsonValue.Arr(c.categories.map { (names[it.key] ?: it.key) to it.value }.sortedBy { it.first }
                            .map { obj("name" to JsonValue.Str(it.first), "books" to num(it.second)) }),
                        "lengths" to JsonValue.Obj(c.lengths.entries.associate { it.key.raw to num(it.value) }),
                        "tags" to JsonValue.Obj(c.tags.mapValues { num(it.value) }),
                    )
                }
                "edit" -> {
                    var year: YearChange? = f("year")?.intValue?.let { YearChange(it) }
                    if (f("clearYear")?.boolValue == true) year = YearChange(null)
                    val e = BookEdit(
                        title = f("title")?.stringValue, author = f("author")?.stringValue, year = year,
                        publisher = f("publisher")?.stringValue, isbn = f("isbn")?.stringValue, language = f("language")?.stringValue,
                        category = f("category")?.stringValue, addTags = strings("addTags"), removeTags = strings("removeTags"),
                    )
                    val r = library.edit(bookId(f("book")?.stringValue ?: ""), e)
                    obj("book" to r.book.json, "renamedFrom" to (r.renamedFrom?.let { JsonValue.Str(it) } ?: JsonValue.Null),
                        "warnings" to JsonValue.Arr(r.warnings.map { JsonValue.Str(it) }))
                }
                "apply" -> booksJson(library.apply(strings("books").map(::bookId), f("category")?.stringValue, strings("addTags"), strings("removeTags")))
                "delete" -> { library.markDeleted(strings("books").map(::bookId)); obj("pending" to num(library.pendingDeletions().size)) }
                "restore" -> { library.restore(strings("books").map(::bookId)); obj("pending" to num(library.pendingDeletions().size)) }
                "purge" -> { library.purgeDeleted(); obj("books" to num(library.bookCount())) }
                "ref" -> {
                    var q = f("q")?.stringValue ?: ""
                    f("idOf")?.stringValue?.let { title ->
                        val id = bookId(title)
                        q = f("prefix")?.intValue?.let { id.take(it) } ?: id
                    }
                    try {
                        val b = BookRef.resolve(library, q)
                        obj("book" to obj("id" to JsonValue.Str(b.id), "title" to JsonValue.Str(b.title)))
                    } catch (e: LibretaException) {
                        val message = if (f("idOf") == null) e.message else e.message.replace("«$q»", "«@ref»")
                        obj("error" to JsonValue.Str(e.code.raw), "message" to JsonValue.Str(message))
                    }
                }
                "tags" -> obj("tags" to tagsJson())
                "tag.create" -> { library.createTag(f("name")?.stringValue ?: ""); obj("tags" to tagsJson()) }
                "tag.rename" -> {
                    library.renameTag(f("from")?.stringValue ?: "", f("to")?.stringValue ?: "", f("merge")?.boolValue ?: false)
                    obj("tags" to tagsJson())
                }
                "tag.delete" -> { val d = library.deleteTag(f("name")?.stringValue ?: ""); obj("deleted" to d.json, "tags" to tagsJson()) }
                "tag.deleteUnused" -> { val n = library.deleteUnusedTags(); obj("deleted" to num(n), "tags" to tagsJson()) }
                "categories" -> obj("categories" to categoriesJson())
                "category.create" -> { library.createCategory(f("name")?.stringValue ?: ""); obj("categories" to categoriesJson()) }
                "category.rename" -> { library.renameCategory(f("from")?.stringValue ?: "", f("to")?.stringValue ?: ""); obj("categories" to categoriesJson()) }
                "category.delete" -> { val d = library.deleteCategory(f("name")?.stringValue ?: ""); obj("moved" to num(d.second), "categories" to categoriesJson()) }
                else -> obj("error" to JsonValue.Str("unknown op $op"))
            }
        } catch (e: LibretaException) {
            LecturasConformance.err(e)
        }
    }
}
