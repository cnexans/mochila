package dev.lienzo.core

import java.util.regex.Pattern

enum class MarkdownImportMode(override val raw: String) : RawEnum {
    /** Headings and bullets become connected notes laid out as a tree. */
    MINDMAP("mindmap"),

    /** Each section (heading + body, or paragraph before the first heading) becomes a note in a grid. */
    NOTES("notes");

    companion object {
        fun from(raw: String?): MarkdownImportMode? = entries.firstOrNull { it.raw == raw }
    }
}

/** A heading or bullet of a Markdown outline, with the non-structural lines under it. */
data class OutlineNode(val text: String, val body: List<String>, val isHeading: Boolean, val children: MutableList<OutlineNode>) {
    val noteText: String get() = if (body.isEmpty()) text else text + "\n\n" + body.joinToString("\n")
}

data class MarkdownImportResult(val boardId: String, val createdBoard: Boolean, val itemIds: List<String>, val connectionIds: List<String>) :
    JsonEncodable {
    override fun toJson() = jsonObject("boardId" to boardId, "createdBoard" to createdBoard, "itemIds" to itemIds, "connectionIds" to connectionIds)
}

/** Markdown structure for imports (port of `MarkdownOutline`). */
object MarkdownOutline {
    private val headingRe = Pattern.compile("^#{1,6}\\s+", UNICODE_REGEX)
    private val closingHashes = Pattern.compile("\\s+#+$", UNICODE_REGEX)
    private val bulletRe = Pattern.compile("^([ \\t]*)(?:[-*+]|\\d+[.)])\\s+(.*)$", UNICODE_REGEX)

    /** Text of the first `# ` heading (markers stripped). */
    fun title(markdown: String): String? {
        for (line in markdown.splitLines(omittingEmpty = true)) {
            val t = line.trimSwiftWhitespace()
            if (t.startsWith("# ")) return MarkdownText.strip(t.substring(2))
        }
        return null
    }

    private class Flat(val text: String, val level: Int, val isHeading: Boolean, val body: MutableList<String> = ArrayList())

    /** Forest of headings and bullets (bullets nest under the current heading by indentation). */
    fun parse(markdown: String): List<OutlineNode> {
        val flat = ArrayList<Flat>()
        var inFence = false
        var headingLevel = 0
        val preamble = ArrayList<String>()
        fun attach(line: String) {
            if (flat.isEmpty()) preamble.add(line) else flat.last().body.add(line)
        }
        for (line in markdown.splitLines(omittingEmpty = false)) {
            val trimmed = line.trimSwiftWhitespace()
            if (trimmed.startsWith("```") || trimmed.startsWith("~~~")) {
                inFence = !inFence
                attach(line)
                continue
            }
            if (inFence) { attach(line); continue }
            if (trimmed.isEmpty()) continue
            val hm = headingRe.matcher(trimmed)
            if (hm.find()) {
                val level = trimmed.substring(0, hm.end()).count { it == '#' }
                val text = closingHashes.matcher(trimmed.substring(hm.end()).trimSwiftWhitespace()).replaceAll("")
                headingLevel = level
                flat.add(Flat(text, level, true))
                continue
            }
            val bm = bulletRe.matcher(line)
            if (bm.find()) {
                val indent = bm.group(1).fold(0) { acc, c -> acc + if (c == '\t') 4 else 1 }
                var text = bm.group(2).trimSwiftWhitespace()
                if (text.startsWith("[ ] ") || text.startsWith("[x] ") || text.startsWith("[X] ")) text = "- $text"
                flat.add(Flat(text, 6 + headingLevel + 1 + indent / 2, false))
                continue
            }
            attach(trimmed)
        }
        if (preamble.isNotEmpty()) {
            // Text before the first heading/bullet is its own root and never takes children.
            flat.add(0, Flat(preamble.joinToString("\n"), Int.MAX_VALUE, false))
        }
        // Build the forest with a level stack.
        val roots = ArrayList<OutlineNode>()
        val stack = ArrayList<Pair<Int, OutlineNode>>()
        for (f in flat) {
            while (stack.isNotEmpty() && stack.last().first >= f.level) stack.removeAt(stack.size - 1)
            val node = OutlineNode(f.text, f.body.toList(), f.isHeading, ArrayList())
            if (stack.isEmpty()) roots.add(node) else stack.last().second.children.add(node)
            stack.add(Pair(f.level, node))
        }
        return roots
    }

    /** Sections: each heading with its body; before the first heading, paragraphs split on blank lines. */
    fun sections(markdown: String): List<String> {
        val result = ArrayList<String>()
        val current = ArrayList<String>()
        var inFence = false
        var sawHeading = false
        fun flush() {
            val text = current.joinToString("\n").trimSwiftWhitespaceAndNewlines()
            if (text.isNotEmpty()) result.add(text)
            current.clear()
        }
        for (line in markdown.splitLines(omittingEmpty = false)) {
            val t = line.trimSwiftWhitespace()
            if (t.startsWith("```") || t.startsWith("~~~")) inFence = !inFence
            if (!inFence && headingRe.matcher(t).find()) {
                flush(); sawHeading = true
            } else if (!inFence && !sawHeading && t.isEmpty()) {
                flush(); continue
            }
            current.add(line)
        }
        flush()
        return result
    }
}

/** Imports Markdown as notes into `boardId`, or into a new board (titled from the first heading) under `parentId`. */
fun Writer.importMarkdown(markdown: String, boardId: String?, title: String? = null, parentId: String? = null, mode: MarkdownImportMode): MarkdownImportResult {
    val target: String
    var created = false
    if (boardId != null) {
        target = store.requireBoard(boardId).id
    } else {
        val t = sanitizeBoardTitle(title ?: MarkdownOutline.title(markdown) ?: "Importado")
        target = createBoard(t, parentId).board.id
        created = true
    }
    val existing = Geometry.frames(store.items(target)).values.toList()
    val box = Rect.boundingBox(existing)
    val ox = box?.x ?: 0.0
    val oy = box?.let { it.maxY + 80 } ?: 0.0
    val itemIds = ArrayList<String>()
    val connectionIds = ArrayList<String>()
    // Lay out first (sizes are estimated from the text) so every card is created in place.
    data class Pending(val text: String, val color: ItemColor?, val parent: Int?)
    val pending = ArrayList<Pending>()
    when (mode) {
        MarkdownImportMode.NOTES -> MarkdownOutline.sections(markdown).mapTo(pending) { Pending(it, null, null) }
        MarkdownImportMode.MINDMAP -> {
            fun walk(node: OutlineNode, parent: Int?, depth: Int) {
                pending.add(Pending(node.noteText, if (depth == 0 && node.isHeading) ItemColor.YELLOW else null, parent))
                val me = pending.size - 1
                for (child in node.children) walk(child, me, depth + 1)
            }
            for (root in MarkdownOutline.parse(markdown)) walk(root, null, 0)
        }
    }
    if (pending.isEmpty()) throw LienzoException.invalid("nothing to import")
    val nodes = pending.mapIndexed { idx, p ->
        val probe = Item(boardId = target, kind = ItemKind.NOTE, content = ItemContent(text = p.text))
        LayoutEngine.Node(idx.toString(), probe.w, probe.estimatedHeight)
    }
    val edges = pending.mapIndexedNotNull { idx, p -> p.parent?.let { Pair(it.toString(), idx.toString()) } }
    val positions = if (mode == MarkdownImportMode.MINDMAP) LayoutEngine.tree(nodes, edges) else LayoutEngine.grid(nodes)
    val createdIds = ArrayList<String>()
    pending.forEachIndexed { idx, p ->
        val pos = positions[idx.toString()] ?: Point(0.0, 0.0)
        val it = addItem(target, NewItem(ItemKind.NOTE, ItemContent(text = p.text), p.color, placement = Placement.At(swiftRound(ox + pos.x), swiftRound(oy + pos.y))))
        createdIds.add(it.id)
        itemIds.add(it.id)
        p.parent?.let { parent -> connectionIds.add(connect(createdIds[parent], it.id).id) }
    }
    return MarkdownImportResult(target, created, itemIds, connectionIds)
}
