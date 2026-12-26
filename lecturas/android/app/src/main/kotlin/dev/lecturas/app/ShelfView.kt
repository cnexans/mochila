package dev.lecturas.app

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.absoluteOffset
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.lecturas.core.Book
import dev.lecturas.core.ShelfLayout
import kotlin.math.floor

/** The colors of the bookcase. The wood stays dark in both themes, like the mockups. */
private object Wood {
    val back = Color(0xFF33241B)
    val frame = Color(0xFF4B3426)
    val board = Color(0xFF5B4031)
    val boardEdge = Color(0xFF7A5A45)
    val label = Color(0xFFF3E7D3)
}

/** Free space above the tallest book of a row. */
private val Headroom = 15.dp
private val BoardHeight = 28.dp

/**
 * «Estante» (docs/SPEC.md «Library UI» Estante; mockup EstanteAndroid): the library as a bookcase under the chips.
 * The core decides where every book goes ([Shelf.rows]); this draws the wood, the generated spines, the piles and the
 * face-out covers at those positions. A tap opens the book's card ([ShelfCardSheet]); a long press, its ficha.
 */
@Composable
internal fun ShelfView(
    state: LibraryState, header: @Composable () -> Unit, empty: @Composable () -> Unit, onCard: (Book) -> Unit, onFicha: (Book) -> Unit,
) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val compact = maxWidth < 600.dp
        val margin = if (compact) 10.dp else 20.dp
        val frame = if (compact) 6.dp else 8.dp
        val rowWidth = floor((maxWidth - margin * 2 - frame * 2).value.toDouble()).coerceAtLeast(0.0)
        val metrics = ShelfLayout.Metrics.forWidth(rowWidth)
        val rows = remember(state.books, state.continueReading, state.categories, rowWidth) {
            Shelf.rows(Shelf.sections(state.books, state.continueReading, state.categories), rowWidth)
        }
        LazyColumn(Modifier.fillMaxSize().testTag("shelf"), contentPadding = PaddingValues(bottom = 96.dp)) {
            item { header() }
            if (rows.isEmpty()) {
                item { empty() }
            } else {
                item { Case(rowWidth.dp, frame, Modifier.padding(top = 6.dp).clip(RoundedCornerShape(topStart = 10.dp, topEnd = 10.dp))) { Box(Modifier.height(frame)) } }
                items(rows, key = { it.id }) { row ->
                    Case(rowWidth.dp, frame) { ShelfRow(row, metrics, rowWidth.dp, onCard, onFicha) }
                }
                item { Case(rowWidth.dp, frame, Modifier.clip(RoundedCornerShape(bottomStart = 10.dp, bottomEnd = 10.dp))) { Box(Modifier.height(frame)) } }
            }
        }
    }
}

/** A slice of the bookcase: the wooden frame at both sides of `content`, centred in the window. */
@Composable
private fun Case(width: Dp, frame: Dp, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
        Box(modifier.background(Wood.frame).padding(horizontal = frame).width(width)) { content() }
    }
}

@Composable
private fun ShelfRow(row: Shelf.Row, metrics: ShelfLayout.Metrics, width: Dp, onCard: (Book) -> Unit, onFicha: (Book) -> Unit) {
    val height = metrics.rowHeight.dp + Headroom
    Column {
        Box(Modifier.width(width).height(height).background(Wood.back)) {
            // The shadow of the board above.
            Box(Modifier.fillMaxWidth().height(18.dp).background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.5f), Color.Transparent))))
            for (e in row.entries) {
                ShelfBook(
                    e, row.featured, onCard, onFicha,
                    Modifier.absoluteOffset(e.item.x.dp, height - (e.item.y + e.item.height).dp).size(e.item.width.dp, e.item.height.dp),
                )
            }
        }
        Box(Modifier.width(width).height(BoardHeight).background(Wood.board), contentAlignment = Alignment.CenterStart) {
            Box(Modifier.align(Alignment.TopCenter).fillMaxWidth().height(1.dp).background(Wood.boardEdge))
            row.label?.let {
                Text(
                    it, color = Wood.label, fontFamily = Fonts.InterSemiBold, fontSize = fixed(11f), letterSpacing = fixed(1f), maxLines = 1,
                    overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(horizontal = metrics.padding.dp).semantics { heading() },
                )
            }
        }
    }
}

/** A text size in dp: the spines keep their size at any font scale (the card carries the readable text). */
@Composable
private fun fixed(dp: Float): TextUnit = with(LocalDensity.current) { dp.dp.toSp() }

/** Lays the content out along the box's height and turns it a quarter clockwise: it reads from the top down. */
private fun Modifier.quarterTurn(): Modifier = layout { measurable, constraints ->
    val placeable = measurable.measure(Constraints.fixed(constraints.maxHeight, constraints.maxWidth))
    layout(constraints.maxWidth, constraints.maxHeight) {
        placeable.placeWithLayer((constraints.maxWidth - placeable.width) / 2, (constraints.maxHeight - placeable.height) / 2) { rotationZ = 90f }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ShelfBook(entry: Shelf.Entry, featured: Boolean, onCard: (Book) -> Unit, onFicha: (Book) -> Unit, modifier: Modifier) {
    val item = entry.item
    val book = entry.book
    val ink = hexColor(item.ink)
    val lean = if (item.placement == ShelfLayout.Placement.LEANING) {
        Modifier.graphicsLayer { rotationZ = ShelfLayout.LEAN_DEGREES.toFloat(); transformOrigin = TransformOrigin(0f, 1f) }
    } else Modifier
    val base = modifier.then(lean).clip(RoundedCornerShape(2.dp))
        .combinedClickable(onClickLabel = "Abrir la tarjeta", onLongClickLabel = "Ficha", onLongClick = { onFicha(book) }, onClick = { onCard(book) })
        .semantics(mergeDescendants = true) { contentDescription = BookText.accessibility(book); role = Role.Button }
        .testTag("shelf-${book.id}")
    when (item.placement) {
        ShelfLayout.Placement.FACE_OUT -> Box(base) {
            CoverImage(book, item.width.dp, Modifier.fillMaxSize(), describe = false)
            if (featured) book.progress?.let { pr ->
                LinearProgressIndicator(
                    progress = { pr.fraction.toFloat().coerceIn(0f, 1f) }, color = Color.White, trackColor = Color.Black.copy(alpha = 0.35f),
                    modifier = Modifier.align(Alignment.BottomCenter).padding(8.dp).fillMaxWidth().height(4.dp).clip(CircleShape).clearAndSetSemantics {},
                )
            }
        }
        ShelfLayout.Placement.STACKED -> Box(base.background(hexColor(item.background)), contentAlignment = Alignment.CenterStart) {
            Text(
                book.title, color = ink, fontFamily = Fonts.Stix, fontSize = fixed(11.5f), maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(horizontal = 10.dp),
            )
            Box(Modifier.align(Alignment.TopCenter).fillMaxWidth().height(2.dp).background(Color.White.copy(alpha = 0.14f)))
            Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(4.dp)
                .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.28f)))))
        }
        else -> {
            val top = if (item.band == 1) 6.dp else if (item.band == 2) 14.dp else 0.dp
            val bottom = if (item.band == 1) 6.dp else 0.dp
            val surname = if (item.showsAuthor) Shelf.surname(book.author) else ""
            Box(base.background(hexColor(item.background))) {
                if (top > 0.dp) Box(Modifier.align(Alignment.TopCenter).fillMaxWidth().height(top)
                    .background(if (item.band == 2) Color.Black.copy(alpha = 0.28f) else Color.White.copy(alpha = 0.28f)))
                if (bottom > 0.dp) Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(bottom).background(Color.White.copy(alpha = 0.28f)))
                Row(
                    Modifier.padding(top = top, bottom = bottom).fillMaxSize().quarterTurn().padding(horizontal = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        book.title, color = ink, fontFamily = Fonts.Stix, fontSize = fixed(if (item.width < 28) 11.5f else 13f), maxLines = 1,
                        softWrap = false, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
                    )
                    if (surname.isNotEmpty()) Text(
                        surname.uppercase(), color = ink, fontFamily = Fonts.InterSemiBold, fontSize = fixed(8.5f), letterSpacing = fixed(0.7f),
                        maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 6.dp).widthIn(max = 64.dp),
                    )
                }
                Box(Modifier.align(Alignment.CenterStart).width(2.dp).fillMaxHeight().background(Color.White.copy(alpha = 0.14f)))
                Box(Modifier.align(Alignment.CenterEnd).width(5.dp).fillMaxHeight()
                    .background(Brush.horizontalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.28f)))))
            }
        }
    }
}

/**
 * The card of the book chosen on the shelf, a sheet along the bottom edge: the cover, title, author, «Libros · Leído
 * 32 %», the progress bar with «p. 132 de 412 · hace 2 h», and «Seguir en p. 132», «Ficha» and «⋯» (Eliminar…). Back,
 * a swipe down or a tap outside closes it.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ShelfCardSheet(book: Book, onDismiss: () -> Unit, onRead: () -> Unit, onFicha: () -> Unit, onDelete: () -> Unit) {
    val p = LocalPalette.current
    var more by remember { mutableStateOf(false) }
    ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = p.bar,
        modifier = Modifier.statusBarsPadding(),
    ) {
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 28.dp).testTag("shelf-card")) {
            Row(verticalAlignment = Alignment.Top) {
                CoverImage(book, 104.dp, Modifier.size(104.dp, 156.dp))
                Column(Modifier.padding(start = 18.dp).weight(1f)) {
                    Text(book.title, fontFamily = Fonts.StixSemiBold, fontSize = 21.sp, color = p.text, maxLines = 3, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.semantics { heading() })
                    if (book.author.isNotBlank()) Text(book.author, color = p.text, fontSize = 15.sp, fontFamily = Fonts.Inter, maxLines = 2,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 6.dp))
                    Text("${book.category.typeLabel} · ${BookText.readState(book)}", color = p.secondary, fontSize = 13.sp, fontFamily = Fonts.Inter,
                        modifier = Modifier.padding(top = 4.dp))
                }
            }
            LinearProgressIndicator(
                progress = { (book.progress?.fraction ?: 0.0).toFloat().coerceIn(0f, 1f) }, color = p.accent, trackColor = p.chip,
                modifier = Modifier.padding(top = 18.dp).fillMaxWidth().height(4.dp).clip(CircleShape).clearAndSetSemantics {},
            )
            Text(Shelf.progressLine(book), color = p.secondary, fontSize = 13.sp, fontFamily = Fonts.Inter, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 8.dp))
            Row(Modifier.padding(top = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Button(
                    onClick = onRead, colors = ButtonDefaults.buttonColors(containerColor = p.text, contentColor = p.bar),
                    modifier = Modifier.weight(1f).height(48.dp).testTag("shelf-card-read"),
                ) { Text(BookText.readButton(book), fontFamily = Fonts.InterSemiBold, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                OutlinedButton(
                    onClick = onFicha, colors = ButtonDefaults.outlinedButtonColors(contentColor = p.text),
                    modifier = Modifier.padding(start = 10.dp).height(48.dp).testTag("shelf-card-ficha"),
                ) { Text("Ficha", fontFamily = Fonts.InterSemiBold, fontSize = 15.sp) }
                Box(Modifier.padding(start = 6.dp)) {
                    IconButton(onClick = { more = true }, Modifier.border(1.dp, p.border, CircleShape).testTag("shelf-card-more")) {
                        Icon(Icons.Default.MoreHoriz, "Más acciones", tint = p.text)
                    }
                    DropdownMenu(more, { more = false }) {
                        DropdownMenuItem(text = { Text("Eliminar…") }, onClick = { more = false; onDelete() })
                    }
                }
            }
        }
    }
}
