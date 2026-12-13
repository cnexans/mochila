package dev.lecturas.app

import dev.lecturas.core.bookmarks
import dev.lecturas.core.stickyNotes
import dev.lecturas.core.highlights
import dev.lecturas.core.sheets
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.lecturas.core.Book
import dev.lecturas.core.BookFormat
import dev.lecturas.core.Format
import dev.lecturas.core.Locator
import dev.lecturas.core.ReaderFormat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.time.ZoneId
import kotlin.math.roundToInt

/** Spanish labels about a book (docs/SPEC.md «Library UI», Focus chips and buttons). */
object BookText {
    /** Every printed page label is a plain number (or there are none): «Ir a la página» can offer the number keyboard. */
    fun labelsAreNumbers(labels: dev.libreta.core.JsonValue?): Boolean =
        dev.lecturas.core.PageLabels.ranges(labels).all { it.style == dev.libreta.core.PdfPageLabelRange.Style.DECIMAL && it.prefix.isEmpty() }

    /** The scrubber's first-page label: «p. 1» / «p. iii» for page numbers, the label alone for words («Cover»). */
    fun scrubberStart(label: String): String =
        if (label.isEmpty()) "p. 1" else if (label.all { it.isDigit() } || label.lowercase().all { it in "ivxlcdm" }) "p. $label" else label

    fun pages(b: Book): String = if (b.format == BookFormat.EPUB) {
        val ch = b.chapterCount ?: 0
        if (ch > 0) "$ch cap. · ≈ ${Format.number(b.pageCount)} p." else "≈ ${Format.number(b.pageCount)} p."
    } else "${Format.number(b.pageCount)} p."

    fun pagesAndLength(b: Book): String = "${pages(b)} · ${b.length.label}"

    fun authorYear(b: Book): String = listOfNotNull(b.author.ifBlank { null }, b.year?.toString()).joinToString(" · ")

    fun readState(b: Book): String {
        // A book opened without a saved position yet reads «Leído 0 %», as «Seguir leyendo» shows it (never «Sin abrir»).
        val p = b.progress ?: return if (b.openedAt != null) "Leído 0 %" else "Sin abrir"
        if (p.finished) return "Terminado"
        return "Leído ${(p.fraction * 100).roundToInt()} %"
    }

    /** «Seguir en p. 132» / «Seguir en el cap. 7» / «Leer». */
    fun readButton(b: Book): String {
        val p = b.progress ?: return "Leer"
        if (p.finished) return "Leer"
        return when (val l = p.locator) {
            is Locator.Pdf -> if (l.page <= 1) "Leer" else "Seguir en ${ReaderFormat.pageLabel(l.page, b.pageLabels)}"
            // «Seguir en el cap. 7» only for a numbered chapter (as on Mac and iPad); a section title is never glued
            // after «el» («Seguir en el what’s Changed…», review round 2).
            is Locator.Epub -> p.chapter?.let { c -> ReaderFormat.chapterLabel(c).second.takeIf { it.startsWith("Cap. ") }?.let { "Seguir en el c" + it.drop(1) } }
                ?: if (l.spine == 0 && p.fraction <= 0.0) "Leer" else "Seguir leyendo"
        }
    }

    /** «p. 132 de 412 · hace 2 h» / «Cap. 7 · 41 % · el lunes». */
    fun continueLine(b: Book, now: Long = System.currentTimeMillis()): String {
        val p = b.progress
        val whenText = b.openedAt?.let { Format.relativeTime(now, it, ZoneId.systemDefault()) } ?: ""
        val where = when (val l = p?.locator) {
            is Locator.Pdf -> "${ReaderFormat.pageLabel(l.page, b.pageLabels)} de ${Format.number(b.pageCount)}"
            is Locator.Epub -> ReaderFormat.epubPosition(p.chapter?.let { ReaderFormat.chapterLabel(it).second }, p.fraction)
            null -> if (b.format == BookFormat.EPUB) "0 %" else "${ReaderFormat.pageLabel(1, b.pageLabels)} de ${Format.number(b.pageCount)}"
        }
        return listOf(where, whenText).filter { it.isNotEmpty() }.joinToString(" · ")
    }

    /** «864 páginas · Índice: 18 capítulos · Texto: listo» (or «Sin texto (escaneado)», «sin índice», «indexando… 41 %»). */
    fun facts(b: Book): String {
        val size = if (b.format == BookFormat.EPUB) pages(b) else "${Format.number(b.pageCount)} ${if (b.pageCount == 1) "página" else "páginas"}"
        val toc = if (b.tocCount > 0) "Índice: ${Format.number(b.tocCount)} ${if (b.tocCount == 1) "entrada" else "entradas"}" else "sin índice"
        val text = when (b.textState) {
            dev.lecturas.core.TextState.DONE -> "Texto: listo"
            dev.lecturas.core.TextState.NONE -> if (b.format == BookFormat.EPUB) "Sin texto" else "Sin texto (escaneado)"
            dev.lecturas.core.TextState.FAILED -> "Texto: falló" + (b.textError?.let { " ($it)" } ?: "")
            else -> "Texto: indexando… ${if (b.pageCount > 0) (b.textUnitsDone * 100 / b.pageCount).coerceIn(0, 99) else 0} %"
        }
        return listOf(size, toc, text).joinToString(" · ")
    }

    /** «6 hojas · 12 resaltados · 3 notas adhesivas · 4 marcadores» (docs/SPEC.md «Ficha»; background thread). */
    fun annotationCounts(lib: dev.lecturas.core.Library, bookId: String): String {
        fun n(k: Int, one: String, many: String) = "${Format.number(k)} ${if (k == 1) one else many}"
        return listOf(
            n(lib.sheets(bookId).size, "hoja", "hojas"),
            n(lib.highlights(bookId).size, "resaltado", "resaltados"),
            n(lib.stickyNotes(bookId).size, "nota adhesiva", "notas adhesivas"),
            n(lib.bookmarks(bookId).size, "marcador", "marcadores"),
        ).joinToString(" · ")
    }

    fun accessibility(b: Book): String =
        listOfNotNull(b.title, b.author.ifBlank { null }?.let { "de $it" }, b.category.typeLabel, pages(b), readState(b).lowercase())
            .joinToString(", ")
}

/** A cover bitmap loaded off the main thread (cached by [CoverBitmaps]). */
@Composable
fun CoverImage(book: Book, width: Dp, modifier: Modifier = Modifier, describe: Boolean = true) {
    val context = LocalContext.current
    val px = with(LocalDensity.current) { width.roundToPx() }
    val bmp by produceState<ImageBitmap?>(CoverBitmaps.cached(book, px)?.asImageBitmap(), book.id, book.updatedAt, book.cover, px) {
        value = withContext(Dispatchers.IO) {
            runCatching { CoverBitmaps.cover(LecturasApp.library(context), book, px).asImageBitmap() }.getOrNull()
        }
    }
    val m = if (describe) modifier.semantics { contentDescription = book.title } else modifier
    val b = bmp
    if (b != null) {
        Image(b, null, m, contentScale = ContentScale.FillBounds)
    } else {
        Box(m.background(hexColor(book.coverColor), RoundedCornerShape(topStart = 2.dp, bottomStart = 2.dp, topEnd = 5.dp, bottomEnd = 5.dp)))
    }
}

/** A filter chip with the mockup's look (accent soft + accent border when selected). */
@Composable
fun LChip(text: String, selected: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier, description: String? = null) {
    val p = LocalPalette.current
    Surface(
        onClick = onClick,
        modifier = modifier.heightIn(min = 36.dp).semantics {
            this.selected = selected
            role = Role.Checkbox
            description?.let { contentDescription = it }
        },
        shape = RoundedCornerShape(10.dp),
        color = if (selected) p.accentSoft else p.bar,
        border = BorderStroke(1.dp, if (selected) p.accent else p.border),
    ) {
        Box(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), contentAlignment = Alignment.Center) {
            Text(text, fontSize = 13.sp, fontFamily = Fonts.InterMedium, color = if (selected) p.accentText else p.text, maxLines = 1)
        }
    }
}

/** A small rounded tag on the tinted Focus background. */
@Composable
fun GlassTag(text: String) {
    Box(Modifier.background(Color.White.copy(alpha = 0.16f), RoundedCornerShape(12.dp)).padding(horizontal = 10.dp, vertical = 3.dp)) {
        Text(text, color = Color.White, fontSize = 12.sp, fontFamily = Fonts.Inter, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
fun SectionCaption(text: String, modifier: Modifier = Modifier) {
    Text(text.uppercase(), modifier, style = Type.caption, color = LocalPalette.current.secondary, fontWeight = FontWeight.SemiBold)
}

fun Modifier.outlined(color: Color, radius: Dp) = this.border(1.dp, color, RoundedCornerShape(radius))

@Composable
fun RowScopeSpacer() = Row {}

fun Modifier.clickableNoRipple(onClick: () -> Unit) = this.clickable(
    interactionSource = androidx.compose.foundation.interaction.MutableInteractionSource(), indication = null, onClick = onClick,
)

internal val dev.lecturas.core.Category.typeName: String
    get() = when (builtin) {
        "guias-teoricas", "guias-practicas", "apuntes", "ejercicios" -> "Guías"
        "novelas", "libros-de-texto" -> "Libros"
        else -> name
    }

internal val dev.lecturas.core.Category.typeLabel: String
    get() = when (typeName) {
        "Guías" -> "Guía"
        "Libros" -> "Libro"
        else -> singularName
    }

internal val dev.lecturas.core.Category.typeId: String
    get() = when (builtin) {
        "guias-teoricas", "apuntes", "ejercicios" -> dev.lecturas.core.Category.builtins.first { it.slug == "guias-practicas" }.id
        "novelas", "libros-de-texto" -> dev.lecturas.core.Category.defaultId
        else -> id
    }

internal fun documentTypes(rows: List<dev.lecturas.core.CategoryCount>) =
    rows.filter { it.category.id == it.category.typeId }.map { row ->
        row.copy(category = row.category.copy(name = row.category.typeName),
            books = rows.filter { it.category.typeId == row.category.id }.sumOf { it.books })
    }
