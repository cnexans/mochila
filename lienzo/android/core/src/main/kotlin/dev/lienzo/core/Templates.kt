package dev.lienzo.core

import java.text.Normalizer
import kotlin.math.max

// The template bank (docs/SPEC.md «Templates»): ready-made boards in Spanish and English, generated from `templates/`
// by scripts/generate-templates.py. A template is a `.lienzo` archive; using one imports it, so what lands on the board
// are ordinary cards, columns, connections and sub-boards, in the caller's write (one batch, one undo).

/** Languages the bank is written in. */
enum class TemplateLanguage(override val raw: String) : RawEnum {
    ES("es"), EN("en");

    companion object {
        fun from(raw: String?): TemplateLanguage? = entries.firstOrNull { it.raw == raw }
    }
}

data class LocalizedText(val es: String, val en: String) {
    operator fun get(language: TemplateLanguage): String = if (language == TemplateLanguage.ES) es else en
}

data class TemplateCategory(val id: String, val title: LocalizedText)

data class TemplatePreset(
    val id: String,
    val category: String,
    /** Offered first, on an empty board. */
    val featured: Boolean,
    val title: LocalizedText,
    val summary: LocalizedText,
    val keywords: LocalizedText,
    /** The `.lienzo` archive (compact JSON) in each language. */
    val archive: LocalizedText,
)

/** One card of a template's picture, in the unit square of its bounding box. */
data class TemplatePreviewShape(
    val x: Double,
    val y: Double,
    val w: Double,
    val h: Double,
    val kind: ItemKind,
    val look: String?,
    val color: ItemColor?,
    /** In a column: drawn inside it. */
    val inColumn: Boolean,
)

/** `aspect`: width / height of the whole template. */
data class TemplatePreview(val aspect: Double, val shapes: List<TemplatePreviewShape>)

/** Where a template goes: onto a board that exists, or onto a new one. */
sealed interface TemplateTarget {
    data class OnBoard(val boardId: String) : TemplateTarget
    data class NewBoard(val title: String? = null, val parentId: String? = null) : TemplateTarget
}

/** `boardId`: the board that got the cards (the new one, or the target). */
data class TemplateUse(val templateId: String, val boardId: String, val createdBoard: Boolean, val result: ArchiveImportResult)

object Templates {
    private val marks = Regex("\\p{M}")
    private fun folded(s: String) = Normalizer.normalize(s, Normalizer.Form.NFD).replace(marks, "").lowercase()

    val all: List<TemplatePreset> get() = GENERATED_TEMPLATES

    /** Categories that have templates, in catalogue order. */
    val categories: List<TemplateCategory>
        get() {
            val used = GENERATED_TEMPLATES.mapTo(HashSet()) { it.category }
            return GENERATED_TEMPLATE_CATEGORIES.filter { it.id in used }
        }

    val featured: List<TemplatePreset> get() = GENERATED_TEMPLATES.filter { it.featured }

    fun inCategory(categoryId: String): List<TemplatePreset> = GENERATED_TEMPLATES.filter { it.category == categoryId }

    fun named(id: String): TemplatePreset? = GENERATED_TEMPLATES.firstOrNull { it.id == id }

    fun required(id: String): TemplatePreset = named(id) ?: throw LienzoException.notFound("template", id)

    /**
     * Templates whose title, summary, keywords, id or category contain every word of `query`, in either language (case
     * and accents ignored); an empty query gives them all.
     */
    fun search(query: String): List<TemplatePreset> {
        val words = folded(query).split(Regex("\\s+")).filter { it.isNotEmpty() }
        val categories = GENERATED_TEMPLATE_CATEGORIES.associateBy { it.id }
        return GENERATED_TEMPLATES.filter { t ->
            val c = categories[t.category]
            val text = folded(
                (listOf(t.id) + TemplateLanguage.entries.flatMap { l -> listOf(t.title[l], t.summary[l], t.keywords[l], c?.title?.get(l) ?: "") })
                    .joinToString(" "),
            )
            words.all { it in text }
        }
    }

    /** The template's archive in `language`. */
    fun archive(id: String, language: TemplateLanguage): LienzoArchive =
        LienzoArchive.decode(required(id).archive[language].toByteArray(Charsets.UTF_8))

    /** What the template's own board looks like, for a small picture of it. */
    fun preview(id: String): TemplatePreview {
        val archive = archive(id, TemplateLanguage.ES)
        val items = archive.items.filter { it.boardId == archive.root }
        val frames = Geometry.frames(items)
        val box = Rect.boundingBox(frames.values.toList())
        if (box == null || box.w <= 0 || box.h <= 0) return TemplatePreview(1.0, emptyList())
        val byId = items.associateBy { it.id }
        val shapes = ArrayList<TemplatePreviewShape>()
        fun add(id: String, r: Rect, inColumn: Boolean) {
            val i = byId.getValue(id)
            shapes.add(TemplatePreviewShape((r.x - box.x) / box.w, (r.y - box.y) / box.h, r.w / box.w, r.h / box.h, i.kind, i.content.look, i.color, inColumn))
        }
        for ((id, r) in frames) {
            add(id, r, false)
            val column = byId.getValue(id)
            if (column.kind != ItemKind.COLUMN) continue
            val children = items.filter { it.parentItemId == id }.sortedBy { it.sortIndex }
            for (p in Geometry.columnChildPositions(column, children)) {
                val child = byId.getValue(p.id)
                add(p.id, Rect(p.x, p.y, max(40.0, column.w - Geometry.COLUMN_INSET * 2), Geometry.childHeight(child, column)), true)
            }
        }
        return TemplatePreview(box.w / box.h, shapes)
    }
}

/**
 * Puts a template on a board, below what the board holds, or on a new board (titled as the template unless a title is
 * given). Everything is written in this writer's batch.
 */
fun Writer.useTemplate(id: String, language: TemplateLanguage, target: TemplateTarget): TemplateUse {
    var archive = Templates.archive(id, language)
    return when (target) {
        is TemplateTarget.OnBoard -> {
            val result = importArchive(archive, parentId = null, into = target.boardId)
            TemplateUse(id, target.boardId, false, result)
        }
        is TemplateTarget.NewBoard -> {
            if (target.title != null) {
                val title = validateBoardTitle(target.title)
                archive = archive.copy(boards = archive.boards.map { if (it.id == archive.root) it.copy(title = title) else it })
            }
            val result = importArchive(archive, target.parentId)
            TemplateUse(id, result.rootBoardId, true, result)
        }
    }
}
