package dev.lecturas.app

import dev.lecturas.core.AuthorList
import dev.lecturas.core.Book
import dev.lecturas.core.CategoryCount
import dev.lecturas.core.Format
import dev.lecturas.core.ShelfLayout

/**
 * «Estante» (docs/SPEC.md «Library UI» Estante): what stands on each shelf. The core places the books
 * ([ShelfLayout.rows]); this decides the sections and pairs every placed item with its book.
 */
object Shelf {
    /** One section of the shelf: «Leyendo», or a document type. */
    data class Section(val id: String, val title: String, val books: List<Book>, val featured: Boolean)

    /** One book on a row, with where the core placed it. */
    data class Entry(val item: ShelfLayout.Item, val book: Book)

    /** One row of the shelf and the board under it. `label` is set on a section's first row («LIBROS · 26»). */
    data class Row(val id: String, val label: String?, val featured: Boolean, val entries: List<Entry>)

    /**
     * «Leyendo» (the «Seguir leyendo» books that pass the filters), then one section per document type in the order
     * of the chips, each without the books already in «Leyendo» and in the order of [books] (the current sort).
     */
    fun sections(books: List<Book>, continueReading: List<Book>, categories: List<CategoryCount>): List<Section> {
        val visible = books.map { it.id }.toSet()
        val reading = continueReading.filter { it.id in visible }
        val placed = reading.map { it.id }.toMutableSet()
        val out = ArrayList<Section>()
        if (reading.isNotEmpty()) out.add(Section("leyendo", "Leyendo", reading, featured = true))
        for (type in documentTypes(categories)) {
            val list = books.filter { it.category.typeId == type.category.id && it.id !in placed }
            if (list.isEmpty()) continue
            placed.addAll(list.map { it.id })
            out.add(Section(type.category.id, type.category.name, list, featured = false))
        }
        // A category outside every type still gets a shelf.
        val rest = books.filter { it.id !in placed }
        if (rest.isNotEmpty()) out.add(Section("otros", "Otros", rest, featured = false))
        return out
    }

    /** The sections arranged for a bookcase whose rows are `width` dp wide. */
    fun rows(sections: List<Section>, width: Double): List<Row> {
        val metrics = ShelfLayout.Metrics.forWidth(width)
        val out = ArrayList<Row>()
        for (s in sections) {
            val byId = s.books.associateBy { it.id }
            val laid = ShelfLayout.rows(s.books.map { ShelfLayout.Book(it.id, it.title, it.pageCount, it.coverColor) }, width, metrics, s.featured)
            laid.forEachIndexed { i, row ->
                out.add(Row(
                    "${s.id}.$i", if (i == 0) "${s.title.uppercase()} · ${Format.number(s.books.size)}" else null, s.featured,
                    row.items.mapNotNull { item -> byId[item.bookId]?.let { Entry(item, it) } },
                ))
            }
        }
        return out
    }

    /** The first author's surname, for the foot of a spine. */
    fun surname(author: String): String =
        (AuthorList.split(author).firstOrNull() ?: author).split(' ').lastOrNull { it.isNotEmpty() } ?: ""

    /** The card's line under the progress bar: «p. 132 de 412 · hace 2 h», or the length of a book never opened. */
    fun progressLine(b: Book, now: Long = System.currentTimeMillis()): String =
        if (b.progress == null && b.openedAt == null) BookText.facts(b).substringBefore(" · ") else BookText.continueLine(b, now)
}
