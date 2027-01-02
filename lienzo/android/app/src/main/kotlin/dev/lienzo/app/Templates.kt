package dev.lienzo.app

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.lienzo.core.BoardListEntry
import dev.lienzo.core.ElementLook
import dev.lienzo.core.ItemKind
import dev.lienzo.core.TemplateLanguage
import dev.lienzo.core.TemplatePreset
import dev.lienzo.core.TemplatePreview
import dev.lienzo.core.Templates
import java.util.Locale
import kotlin.math.max
import kotlin.math.min

/** What the template gallery shows (docs/SPEC.md «Templates»); apart from the sheet so plain tests cover it. */
object TemplateGallery {
    /** The «Sugeridas» pseudo-category, first in the list. */
    const val FEATURED = "featured"

    data class Category(val id: String, val title: String, val count: Int)

    /** «Sugeridas» and the categories of the bank, with how many templates each has. Titles in Spanish, like the app. */
    val categories: List<Category>
        get() = listOf(Category(FEATURED, "Sugeridas", Templates.featured.size)) +
            Templates.categories.map { Category(it.id, it.title.es, Templates.inCategory(it.id).size) }

    /** A search wins over the category. */
    fun found(query: String, category: String): List<TemplatePreset> = when {
        query.isNotBlank() -> Templates.search(query)
        category == FEATURED -> Templates.featured
        else -> Templates.inCategory(category)
    }

    /** Language of the words of a template until the person chooses: English only on an English device. */
    fun defaultLanguage(locale: Locale = Locale.getDefault()): TemplateLanguage =
        if (locale.language == "en") TemplateLanguage.EN else TemplateLanguage.ES

    /** `title`, or `title 2`, `title 3`… when a top-level board already has it. */
    fun uniqueTitle(title: String, boards: List<BoardListEntry>): String {
        val taken = boards.filter { it.board.parentId == null }.mapTo(HashSet()) { it.board.title.lowercase() }
        if (title.lowercase() !in taken) return title
        var n = 2
        while ("$title $n".lowercase() in taken) n++
        return "$title $n"
    }

    fun heading(query: String, category: String, count: Int): String = when {
        query.isNotBlank() -> if (count == 1) "1 resultado" else "$count resultados"
        else -> categories.firstOrNull { it.id == category }?.title ?: ""
    }
}

private val previews = HashMap<String, TemplatePreview>()
private fun previewOf(id: String): TemplatePreview = synchronized(previews) { previews.getOrPut(id) { Templates.preview(id) } }

/** A small picture of a template: its cards as plain shapes, in their colors. */
@Composable
fun TemplatePicture(id: String, modifier: Modifier = Modifier) {
    val preview = remember(id) { previewOf(id) }
    val colors = LocalLienzoColors.current
    val ink = MaterialTheme.colorScheme.onSurface
    val ground = MaterialTheme.colorScheme.surfaceContainerHighest
    Canvas(modifier.clip(RoundedCornerShape(8.dp)).background(ground)) {
        val pad = 6.dp.toPx()
        val room = Size(max(1f, size.width - pad * 2), max(1f, size.height - pad * 2))
        // The template keeps its proportions, centred in the box.
        val aspect = preview.aspect.toFloat().coerceIn(0.4f, 4f)
        val w = min(room.width, room.height * aspect)
        val h = w / aspect
        val origin = Offset((size.width - w) / 2, (size.height - h) / 2)
        for (s in preview.shapes) {
            val at = Offset(origin.x + (s.x * w).toFloat(), origin.y + (s.y * h).toFloat())
            val box = Size(max(1.5f, (s.w * w).toFloat()), max(1.5f, (s.h * h).toFloat()))
            val look = ElementLook.from(s.look)
            val round = when {
                look == ElementLook.PILL || look == ElementLook.ELLIPSE -> box.height / 2
                s.kind == ItemKind.COLUMN -> 3.dp.toPx()
                else -> 1.5.dp.toPx()
            }
            val corner = CornerRadius(round, round)
            when {
                s.kind == ItemKind.COLUMN -> drawRoundRect(colors.column, at, box, corner)
                look == ElementLook.TEXT -> drawRoundRect(ink.copy(alpha = 0.35f), at, box, corner)
                look == ElementLook.STICKY -> drawRoundRect(colors.sticky(s.color), at, box, corner)
                else -> {
                    val fill = if (s.kind == ItemKind.BOARD) colors.selection.copy(alpha = 0.18f) else if (s.color != null) colors.sticky(s.color) else colors.card
                    drawRoundRect(fill, at, box, corner)
                    drawRoundRect(ink.copy(alpha = 0.28f), at, box, corner, style = Stroke(0.8.dp.toPx()))
                }
            }
        }
    }
}

@Composable
private fun TemplateTile(t: TemplatePreset, language: TemplateLanguage, selected: Boolean, tag: String, summary: Boolean, onClick: () -> Unit) {
    val border = if (selected) BorderStroke(2.dp, LocalLienzoColors.current.selection) else BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)
    Surface(
        shape = RoundedCornerShape(12.dp), border = border, color = MaterialTheme.colorScheme.surface,
        modifier = Modifier.padding(4.dp).clip(RoundedCornerShape(12.dp)).clickable(onClick = onClick).semantics { this.selected = selected }.testTag(tag),
    ) {
        Column(Modifier.padding(8.dp)) {
            TemplatePicture(t.id, Modifier.fillMaxWidth().height(if (summary) 76.dp else 56.dp))
            Spacer(Modifier.height(6.dp))
            Text(t.title[language], style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (summary) {
                Text(
                    t.summary[language], style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

/**
 * «Plantillas»: the bank by category with a search field, the language of its words and the two ways of using one.
 * `canUseHere`: a board is open (otherwise only «Crear un tablero nuevo»).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TemplateSheet(
    language: TemplateLanguage,
    canUseHere: Boolean,
    onLanguage: (TemplateLanguage) -> Unit,
    onDismiss: () -> Unit,
    onUse: (TemplatePreset, newBoard: Boolean) -> Unit,
) {
    var query by remember { mutableStateOf("") }
    var category by remember { mutableStateOf(TemplateGallery.FEATURED) }
    var chosen by remember { mutableStateOf<String?>(null) }
    val found = remember(query, category) { TemplateGallery.found(query, category) }
    val selected = found.firstOrNull { it.id == chosen }
    ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), modifier = Modifier.testTag("templates"),
    ) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 24.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Plantillas", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
            for ((l, name) in listOf(TemplateLanguage.ES to "Español", TemplateLanguage.EN to "English")) {
                FilterChip(
                    selected = language == l, onClick = { onLanguage(l) }, label = { Text(name) },
                    modifier = Modifier.padding(start = 8.dp).testTag("templates.language.${l.raw}"),
                )
            }
        }
        OutlinedTextField(
            query, { query = it }, singleLine = true, placeholder = { Text("Buscar: retro, kanban, mapa mental…") },
            leadingIcon = { Icon(Icons.Filled.Search, null) },
            modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp).testTag("templates.query"),
        )
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 20.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (c in TemplateGallery.categories) {
                FilterChip(
                    selected = query.isBlank() && category == c.id, onClick = { query = ""; category = c.id; chosen = null },
                    label = { Text("${c.title} ${c.count}") }, modifier = Modifier.testTag("templates.category.${c.id}"),
                )
            }
        }
        LazyVerticalGrid(GridCells.Adaptive(156.dp), contentPadding = PaddingValues(16.dp), modifier = Modifier.fillMaxWidth().weight(1f, fill = false)) {
            item(key = "heading", span = { GridItemSpan(maxLineSpan) }) {
                Text(
                    TemplateGallery.heading(query, category, found.size), style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                )
            }
            items(found, key = { it.id }) { t ->
                TemplateTile(t, language, selected?.id == t.id, "template.${t.id}", summary = true) { chosen = t.id }
            }
            if (found.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
                Text("Ninguna plantilla coincide", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(8.dp))
            }
        }
        // The two ways of using the chosen template.
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(
                selected?.let { "${it.title[language]}: ${it.summary[language]}" } ?: "Elige una plantilla",
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(
                    onClick = { selected?.let { onUse(it, false) } }, enabled = selected != null && canUseHere,
                    modifier = Modifier.weight(1f).testTag("templates.useHere"),
                ) { Text("Usar en este tablero", maxLines = 1, overflow = TextOverflow.Ellipsis) }
                OutlinedButton(
                    onClick = { selected?.let { onUse(it, true) } }, enabled = selected != null,
                    modifier = Modifier.weight(1f).testTag("templates.useNew"),
                ) { Text("Tablero nuevo", maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
        }
        Spacer(Modifier.height(16.dp))
    }
}

/** What an empty board shows: its hint and the featured templates, one tap away. */
@Composable
fun EmptyBoardTemplates(language: TemplateLanguage, onUse: (TemplatePreset) -> Unit, onAll: () -> Unit, modifier: Modifier = Modifier) {
    Column(modifier.widthIn(max = 560.dp).padding(horizontal = 20.dp).testTag("canvas.templates"), horizontalAlignment = Alignment.CenterHorizontally) {
        Text("Tablero vacío", style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(4.dp))
        Text(
            "Toca + para añadir una tarjeta, o empieza con una plantilla",
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(12.dp))
        Row(Modifier.horizontalScroll(rememberScrollState())) {
            for (t in Templates.featured) {
                Column(Modifier.width(148.dp)) { TemplateTile(t, language, false, "canvas.template.${t.id}", summary = false) { onUse(t) } }
            }
        }
        TextButton(onClick = onAll, modifier = Modifier.testTag("canvas.templates.all")) { Text("Ver las ${Templates.all.size} plantillas") }
    }
}
