package dev.lienzo.core

import java.util.Base64

enum class ExportFormat(override val raw: String) : RawEnum {
    MD("md"), JSON("json"), LIENZO("lienzo");

    companion object {
        fun from(raw: String?): ExportFormat? = entries.firstOrNull { it.raw == raw }
    }
}

/** An asset embedded in a `.lienzo` archive (`data` = base64 bytes, absent in plain JSON exports). */
data class ArchiveAsset(
    val id: String,
    val mime: String,
    val originalName: String? = null,
    val size: Int? = null,
    val width: Int? = null,
    val height: Int? = null,
    val data: String? = null,
    /** Bytes already decoded to a file by [LienzoArchiveReader] (`data` is then null); never encoded. */
    val staged: StagedAssetData? = null,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "id" to id, "mime" to mime, "originalName" to originalName, "size" to size, "width" to width, "height" to height, "data" to data,
    )

    companion object {
        fun fromJson(v: JsonValue) = ArchiveAsset(
            v.requireTypedStr("id"), v.requireTypedStr("mime"), v.typedStr("originalName"), v.strictInt("size"), v.strictInt("width"),
            v.strictInt("height"), v.typedStr("data"),
        )
    }
}

/**
 * The `.lienzo` exchange format (version 1): a board subtree with its cards, connections and assets.
 * This is the only way content moves between devices in stage 1 (export on one, import on another).
 */
data class LienzoArchive(
    val root: String,
    val boards: List<Board>,
    val items: List<Item>,
    val connections: List<Connection>,
    val assets: List<ArchiveAsset>,
    val exportedAt: Double = LienzoClock.now(),
    val format: String = "lienzo",
    val version: Int = 1,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "format" to format, "version" to version, "exportedAt" to exportedAt, "root" to root, "boards" to boards, "items" to items,
        "connections" to connections, "assets" to assets,
    )

    /** Compact (`.lienzo`) or pretty-printed (`json` export) UTF-8 JSON with sorted keys. */
    fun encoded(pretty: Boolean = false): ByteArray = Json.encode(toJson(), pretty).toByteArray(Charsets.UTF_8)

    companion object {
        /**
         * Decodes and validates an archive (format, version ≤ 1, root board present). The whole file is in memory:
         * for files from other apps or devices use [LienzoArchiveReader] / [LienzoStore.readArchive], which stream.
         */
        fun decode(data: ByteArray): LienzoArchive = build(
            try {
                Json.parse(data)
            } catch (e: LienzoException) {
                throw LienzoException.invalid("not a valid .lienzo file: ${e.message}")
            },
            assets = null,
        )

        /** Validates a parsed archive; `assets` replaces the `"assets"` field when given (read by the streaming reader). */
        internal fun build(v: JsonValue, assets: List<ArchiveAsset>?): LienzoArchive {
            val a = try {
                fun list(key: String) = v[key]?.arrayValue ?: throw LienzoException.invalid("missing \"$key\"")
                LienzoArchive(
                    root = v.requireTypedStr("root"),
                    boards = list("boards").map(Board::fromJson),
                    items = list("items").map(Item::fromJson),
                    connections = list("connections").map(Connection::fromJson),
                    assets = assets ?: list("assets").map(ArchiveAsset::fromJson),
                    exportedAt = v.requireTypedDbl("exportedAt"),
                    format = v.requireTypedStr("format"),
                    version = v.requireInt("version"),
                )
            } catch (e: LienzoException) {
                throw LienzoException.invalid("not a valid .lienzo file: ${e.message}")
            }
            if (a.format != "lienzo") throw LienzoException.invalid("unexpected format '${a.format}'")
            if (a.version > 1) throw LienzoException.invalid("unsupported .lienzo version ${a.version}")
            if (a.boards.none { it.id == a.root }) throw LienzoException.invalid("archive root board missing")
            return a
        }
    }
}

/** Result of importing a `.lienzo` archive; `idMap` maps archive ids to the new library ids. */
data class ArchiveImportResult(
    val rootBoardId: String,
    val idMap: Map<String, String>,
    val boardCount: Int,
    val itemCount: Int,
    val connectionCount: Int,
    val assetCount: Int,
    val rootCardId: String?,
    val refCardId: String?,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "rootBoardId" to rootBoardId, "idMap" to idMap, "boardCount" to boardCount, "itemCount" to itemCount,
        "connectionCount" to connectionCount, "assetCount" to assetCount, "rootCardId" to rootCardId, "refCardId" to refCardId,
    )
}

// MARK: - Export

/** Archive of a board (and its descendants with `withChildren`); outside board/ref cards keep their target's title. */
fun LienzoStore.exportArchive(boardId: String, withChildren: Boolean = false, includeAssetData: Boolean = true): LienzoArchive = read {
    val root = requireBoard(boardId)
    val boardIds = arrayListOf(root.id)
    if (withChildren) boardIds += descendantIds(root.id)
    val included = boardIds.toSet()
    val boards = ArrayList<Board>()
    val items = ArrayList<Item>()
    val connections = ArrayList<Connection>()
    for (id in boardIds) {
        val b = board(id) ?: continue
        // Folders are local organization: archives never carry them.
        boards.add(if (b.id == root.id) b.copy(parentId = null, folderId = null) else b.copy(folderId = null))
        for (i in items(id)) {
            val t = i.content.linkedBoardId
            if ((i.kind == ItemKind.BOARD || i.kind == ItemKind.REF) && t != null && t !in included) {
                items.add(i.copy(content = i.content.copy(title = targetTitle(t, i.content.linkedItemId))))
            } else items.add(i)
        }
        connections += connections(id)
    }
    val assets = ArrayList<ArchiveAsset>()
    val seen = HashSet<String>()
    // Image cards' pictures, then link/video preview images and site icons, in card order.
    val ids = items.flatMap { i ->
        when (i.kind) {
            ItemKind.IMAGE -> listOfNotNull(i.content.assetId)
            ItemKind.LINK, ItemKind.VIDEO -> listOfNotNull(i.content.imageAssetId, i.content.iconAssetId)
            else -> emptyList()
        }
    }
    for (aid in ids) {
        if (aid in seen) continue
        val a = asset(aid) ?: continue
        seen.add(aid)
        val data = if (includeAssetData) runCatching { Base64.getEncoder().encodeToString(assetData(aid)) }.getOrNull() else null
        assets.add(ArchiveAsset(a.id, a.mime, a.originalName, a.size, a.width, a.height, data))
    }
    LienzoArchive(root.id, boards, items, connections, assets)
}

/** Exports as Markdown outline, pretty JSON (no asset bytes) or `.lienzo`. */
fun LienzoStore.export(boardId: String, format: ExportFormat, withChildren: Boolean = false): ByteArray = when (format) {
    ExportFormat.MD -> renderMarkdown(boardId, if (withChildren) Int.MAX_VALUE else 0).toByteArray(Charsets.UTF_8)
    ExportFormat.JSON -> exportArchive(boardId, withChildren, includeAssetData = false).encoded(pretty = true)
    ExportFormat.LIENZO -> exportArchive(boardId, withChildren, includeAssetData = true).encoded()
}

// MARK: - Markdown outline

/** Markdown outline of a board (and linked sub-boards down to `depth`; `Int.MAX_VALUE` = all). */
fun LienzoStore.renderMarkdown(boardId: String, depth: Int = 0, wikiIssues: Boolean = false): String = read {
    val out = StringBuilder()
    renderBoard(boardId, depth, 1, wikiIssues, out, HashSet())
    out.toString()
}

fun wikiIssueLine(issue: WikiLinkIssue): String = when (issue.problem) {
    WikiLinkProblem.UNRESOLVED -> "⚠ wiki link ${issue.text} unresolved"
    WikiLinkProblem.AMBIGUOUS -> {
        val options = (issue.candidates ?: emptyList()).map { c ->
            (if (c.entity == "board") (c.path ?: c.title) else "${c.path ?: ""}#${c.title}") + " `${c.id}`"
        }
        "⚠ wiki link ${issue.text} ambiguous: " + options.joinToString(", ")
    }
}

private fun LienzoStore.cardLine(i: Item, conns: List<Connection>, titles: Map<String, String>, wikiIssues: Boolean): List<String> {
    val fallback = displayTitle(i)
    val title = titles[i.id] ?: fallback
    var head = "- [${i.kind.raw}] **$title** `${i.id}`"
    i.color?.let { head += " (${it.raw})" }
    val lines = ArrayList<String>()
    when (i.kind) {
        ItemKind.NOTE -> {
            lines.add(head)
            val body = (i.content.text ?: "").splitLines(omittingEmpty = false)
            val firstContent = body.indexOfFirst { MarkdownText.strip(it).isNotEmpty() }
            val rest = if (firstContent < 0) emptyList() else body.drop(firstContent + 1)
            for (l in rest) {
                if (l.trimSwiftWhitespace().isEmpty() && rest.size == 1) continue
                // Blank lines keep the paragraph break as a bare quote marker (no trailing space).
                lines.add(if (l.trimSwiftWhitespace().isEmpty()) "  >" else "  > $l")
            }
            if (wikiIssues) for (issue in wikiLinkIssues(i)) lines.add("  " + wikiIssueLine(issue))
        }
        ItemKind.LINK -> {
            head += " — ${i.content.url ?: ""}"
            lines.add(head)
            i.content.summary?.let { lines.add("  > " + MarkdownText.snippet(it, 200)) }
        }
        ItemKind.VIDEO -> lines.add(head + " — ▶ ${i.content.url ?: ""}")
        ItemKind.IMAGE -> {
            var extra = ""
            i.content.assetId?.let { asset(it) }?.let { a -> extra = " — image ${a.width ?: 0}×${a.height ?: 0} ${a.mime}" }
            lines.add(head + extra)
        }
        ItemKind.BOARD -> {
            val t = i.content.linkedBoardId
            lines.add(if (t != null) head + " — ▸ sub-board · ${itemCount(t)} cards · ${path(t)}" else head)
        }
        ItemKind.REF -> {
            val t = i.content.linkedBoardId
            if (t != null) {
                var target = path(t)
                i.content.linkedItemId?.let { target += "#$it" }
                if (refTargetDeleted(i)) target += " (deleted)"
                lines.add("$head — ↗ $target")
            } else lines.add(head)
        }
        ItemKind.COLUMN -> lines.add(head)
    }
    for (c in conns.filter { it.fromId == i.id }) {
        val label = c.label?.let { " \"$it\"" } ?: ""
        lines.add("  → ${titles[c.toId] ?: c.toId} `${c.toId}`$label")
    }
    return lines
}

private fun LienzoStore.renderBoard(boardId: String, depth: Int, level: Int, wikiIssues: Boolean, out: StringBuilder, visited: MutableSet<String>) {
    if (!visited.add(boardId)) return
    val snap = snapshot(boardId)
    val h = "#".repeat(minOf(level, 6))
    out.append("$h ${snap.board.title}\n\n")
    out.append("`${snap.board.id}` · ${snap.path} · permission: ${snap.board.permission.raw} · ${snap.items.size} cards · ${snap.connections.size} connections\n\n")
    val titles = HashMap<String, String>()
    for (i in snap.items) titles[i.id] = displayTitle(i)
    val byId = snap.items.associateBy { it.id }
    val top = snap.items.filter { it.parentItemId == null || byId[it.parentItemId] == null }
    val columns = top.filter { it.kind == ItemKind.COLUMN }.sortedWith(compareBy<Item> { it.x }.thenBy { it.y })
    val free = top.filter { it.kind != ItemKind.COLUMN }.sortedWith(compareBy<Item> { it.y }.thenBy { it.x })
    val sub = "#".repeat(minOf(level + 1, 6))
    for (col in columns) {
        var head = "$sub Column: ${titles[col.id] ?: ""} `${col.id}`"
        col.color?.let { head += " (${it.raw})" }
        out.append(head).append("\n\n")
        val kids = snap.items.filter { it.parentItemId == col.id }.sortedBy { it.sortIndex }
        if (kids.isEmpty()) out.append("_(empty)_\n")
        for (k in kids) out.append(cardLine(k, snap.connections, titles, wikiIssues).joinToString("\n")).append("\n")
        out.append("\n")
    }
    if (free.isNotEmpty()) {
        if (columns.isNotEmpty()) out.append("$sub Cards\n\n")
        for (i in free) out.append(cardLine(i, snap.connections, titles, wikiIssues).joinToString("\n")).append("\n")
        out.append("\n")
    }
    if (snap.items.isEmpty()) out.append("_(empty board)_\n\n")
    if (snap.connections.isNotEmpty()) {
        out.append("$sub Connections\n\n")
        for (c in snap.connections) {
            val label = c.label?.let { " — \"$it\"" } ?: ""
            out.append("- ${titles[c.fromId] ?: c.fromId} `${c.fromId}` → ${titles[c.toId] ?: c.toId} `${c.toId}`$label `${c.id}`\n")
        }
        out.append("\n")
    }
    if (depth <= 0) return
    val linked = ArrayList<String>()
    for (i in free + columns) {
        if (i.kind != ItemKind.BOARD && i.kind != ItemKind.REF) continue
        val t = i.content.linkedBoardId ?: continue
        if (t !in linked && t !in visited && board(t) != null) linked.add(t)
    }
    for (t in linked) renderBoard(t, if (depth == Int.MAX_VALUE) depth else depth - 1, level + 1, wikiIssues, out, visited)
}

// MARK: - Import

internal fun clampCoordinate(v: Double): Double = if (v.isFinite()) minOf(maxOf(v, -Geometry.MAX_COORDINATE), Geometry.MAX_COORDINATE) else 0.0

/** Rewrites `lienzo://b/<board>[#<item>]` ids found in `map` (ids not in the map stay). */
fun remapDeepLinks(text: String, map: Map<String, String>): String {
    if (!text.contains("lienzo://b/")) return text
    val out = StringBuilder()
    var rest = text
    while (true) {
        val r = rest.indexOf("lienzo://b/")
        if (r < 0) break
        out.append(rest, 0, r + "lienzo://b/".length)
        rest = rest.substring(r + "lienzo://b/".length)
        val board = rest.takeWhile { it in IdGenerator.ALPHABET }
        out.append(map[board] ?: board)
        rest = rest.substring(board.length)
        if (rest.startsWith("#")) {
            val item = rest.substring(1).takeWhile { it in IdGenerator.ALPHABET }
            if (item.isNotEmpty()) {
                out.append("#").append(map[item] ?: item)
                rest = rest.substring(1 + item.length)
            }
        }
    }
    return out.append(rest).toString()
}

/**
 * Base64 accepted in `.lienzo` assets, identical on both platforms (Swift `Base64Text`): the standard alphabet,
 * a length that is a multiple of 4, and `=` padding only at the end (at most two). Foundation's
 * `Data(base64Encoded:)` alone would also take extra padding (`====`) and Java's decoder missing padding.
 */
internal object Base64Text {
    fun isAlphabet(c: Char): Boolean = c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' || c == '+' || c == '/'

    fun isCanonical(s: String): Boolean {
        if (s.length % 4 != 0) return false
        val body = s.trimEnd('=')
        return s.length - body.length <= 2 && body.all(::isAlphabet)
    }
}

/** Spacing of the creation times of imported entities, in archive order (10 µs; 100 000 entities span 1 s). */
internal const val IMPORT_TIME_STEP = 1e-5
/** Space left between what a board holds and the cards inserted below it ([importArchive] with `into`). */
const val INSERT_GAP = 80.0

/**
 * Imports an archive with fresh ids under `parentId` (null = root board), optionally adding a ref card on
 * `linkFrom`. Crafted files are tolerated: parent cycles are detached under the root, coordinates clamped,
 * cards pointing outside the archive become refs/notes, missing images become notes.
 */
fun Writer.importArchive(
    archive: LienzoArchive, parentId: String?, linkFrom: String? = null, placement: Placement = Placement.Auto, into: String? = null,
): ArchiveImportResult {
    if (parentId != null) {
        store.requireBoard(parentId)
        checkWritable(parentId)
    }
    if (linkFrom != null) store.requireBoard(linkFrom)
    // `into`: the cards of the archive's root land on that board, below what it holds, instead of on a new board
    // (templates); the archive's other boards become its sub-boards.
    var shiftX = 0.0
    var shiftY = 0.0
    if (into != null) {
        if (parentId != null || linkFrom != null) throw LienzoException.invalid("`into` cannot be combined with a parent or a link")
        store.requireBoard(into)
        checkWritable(into)
        val incoming = Rect.boundingBox(Geometry.frames(archive.items.filter { it.boardId == archive.root }).values.toList())
        val existing = Rect.boundingBox(Geometry.frames(store.items(into)).values.toList())
        if (incoming != null) {
            shiftX = (existing?.x ?: 0.0) - incoming.x
            shiftY = (existing?.let { it.maxY + INSERT_GAP } ?: 0.0) - incoming.y
        }
    }
    var assetCount = 0
    for (a in archive.assets) {
        val staged = a.staged
        if (staged != null) {
            store.importAsset(staged, a.originalName, a.mime)
            assetCount++
            continue
        }
        val b64 = a.data ?: continue
        val data = try {
            if (!Base64Text.isCanonical(b64)) throw IllegalArgumentException("not canonical base64")
            Base64.getDecoder().decode(b64)
        } catch (e: IllegalArgumentException) {
            throw LienzoException.invalid("asset ${a.id} has invalid base64 data")
        }
        store.importAsset(data, a.originalName, a.mime)
        assetCount++
    }
    val map = LinkedHashMap<String, String>()
    for (b in archive.boards) map[b.id] = if (into != null && b.id == archive.root) into else IdGenerator.make()
    for (i in archive.items) map[i.id] = IdGenerator.make()
    for (c in archive.connections) map[c.id] = IdGenerator.make()
    val boardIds = archive.boards.mapTo(HashSet()) { it.id }
    // Boards: parents before children.
    val ordered = ArrayList<Board>()
    val placed = HashSet<String>()
    var remaining = archive.boards.toMutableList()
    while (remaining.isNotEmpty()) {
        val before = remaining.size
        val next = ArrayList<Board>()
        for (b in remaining) {
            val p = b.parentId
            val ready = b.id == archive.root || p == null || p !in boardIds || p in placed
            if (ready) { ordered.add(b); placed.add(b.id) } else next.add(b)
        }
        remaining = next
        if (remaining.size == before) {
            // Parent cycle among non-root boards (crafted file): hang them under the imported root.
            for (b in remaining) ordered.add(b.copy(parentId = archive.root))
            break
        }
    }
    // Creation times follow the archive order (the exporter lists boards, items and connections in creation
    // order), so lists ordered by creation read like the original instead of following the random new ids.
    // Parent of every imported board, in archive ids (the root's parent is outside the archive). A parent that
    // is not a board of the archive (missing, a card id, the board itself) becomes the imported root.
    val archiveParent = HashMap<String, String>()
    for (b in ordered) {
        if (b.id == archive.root) continue
        val p = b.parentId
        archiveParent[b.id] = if (p != null && p != b.id && p in boardIds) p else archive.root
    }
    val now = LienzoClock.now()
    fun createdAt(index: Int?): Double = now + (index ?: 0) * IMPORT_TIME_STEP
    val boardIndex = HashMap<String, Int>()
    val itemIndex = HashMap<String, Int>()
    archive.boards.forEachIndexed { k, b -> boardIndex.putIfAbsent(b.id, k) }
    archive.items.forEachIndexed { k, i -> itemIndex.putIfAbsent(i.id, k) }
    for (b in ordered) {
        if (into != null && b.id == archive.root) continue
        val n = b.copy(
            id = map.getValue(b.id), title = sanitizeBoardTitle(b.title),
            parentId = if (b.id == archive.root) parentId else map[archiveParent[b.id] ?: archive.root],
            // A folder named by a crafted archive means nothing here (folders are local).
            folderId = null,
            deleted = false, createdAt = createdAt(boardIndex[b.id]), version = 0,
        )
        commit(n, null)
    }
    var itemCount = 0
    // First occurrence of every archive card id (structure checks below look cards up by their old id).
    val archiveItems = HashMap<String, Item>()
    for (i in archive.items) archiveItems.putIfAbsent(i.id, i)
    // Child boards that already got their `board` card (a board has one parent and one card in it).
    val boardsWithCard = HashSet<String>()
    fun onRoot(i: Item): Boolean = into != null && i.boardId == archive.root
    // Inserted cards stack above the cards the board already has.
    val baseZ = if (into != null) store.items(into).maxOfOrNull { it.z }?.coerceAtLeast(0) ?: 0 else 0
    val maxZ = Geometry.MAX_INTEGER_FIELD.toInt()
    // Columns first so membership targets exist.
    for (i in archive.items.sortedBy { if (it.kind == ItemKind.COLUMN) 0 else 1 }) {
        val newBoard = map[i.boardId]
        if (newBoard == null || i.boardId !in boardIds) continue
        // Column membership only into a column of the same board; columns are never nested and a card is never
        // its own column (crafted files would otherwise hide cards that are drawn nowhere).
        val column = i.parentItemId?.takeIf { it != i.id }?.let { archiveItems[it] }
        val member = i.kind != ItemKind.COLUMN && column != null && column.kind == ItemKind.COLUMN && column.boardId == i.boardId
        val n = i.copy(
            id = map.getValue(i.id), boardId = newBoard, parentItemId = if (member) map[column!!.id] else null,
            x = clampCoordinate(if (onRoot(i)) i.x + shiftX else i.x), y = clampCoordinate(if (onRoot(i)) i.y + shiftY else i.y),
            // Stacking order within the integer range of every other entry point (Swift clamps a crafted Int.max too).
            z = (if (onRoot(i)) i.z.toLong() + baseZ else i.z.toLong()).coerceIn(-maxZ.toLong(), maxZ.toLong()).toInt(),
            w = if (i.w.isFinite() && i.w > 0) minOf(i.w, Geometry.MAX_SIZE) else i.kind.defaultWidth,
            deleted = false, createdAt = createdAt(itemIndex[i.id]), version = 0,
        )
        i.h?.let { h -> n.h = if (h.isFinite() && h > 0) minOf(h, Geometry.MAX_SIZE) else null }
        val noteText = i.content.text
        if (i.kind == ItemKind.NOTE && noteText != null) n.content = n.content.copy(text = remapDeepLinks(noteText, map))
        // Only text elements have a size, kept within its range.
        n.content = n.content.copy(fontSize = if (i.kind == ItemKind.NOTE) TextScale.sanitized(i.content.fontSize, i.content.look) else null)
        val t = i.content.linkedBoardId
        if ((i.kind == ItemKind.BOARD || i.kind == ItemKind.REF) && t != null) {
            if (t in boardIds) {
                var linkedItem: String? = null
                if (i.kind == ItemKind.BOARD) {
                    // A `board` card must sit on its board's parent (one card per board); any other (a card on a
                    // descendant pointing back up, a second card) is a reference instead, so `rm --with-board`
                    // can never delete the board the card is on.
                    if (t != archive.root && archiveParent[t] == i.boardId && t !in boardsWithCard) {
                        boardsWithCard.add(t)
                    } else {
                        n.kind = ItemKind.REF
                    }
                } else {
                    // A card target must be a card of the target board.
                    val tid = i.content.linkedItemId
                    if (tid != null && archiveItems[tid]?.boardId == t) linkedItem = map[tid]
                }
                n.content = n.content.copy(linkedBoardId = map[t], linkedItemId = linkedItem, title = null)
            } else if (store.board(t) != null) {
                // A board has a single parent; point at it with a reference instead.
                if (i.kind == ItemKind.BOARD) n.kind = ItemKind.REF
                val tid = i.content.linkedItemId
                if (tid != null && store.item(tid) == null) n.content = n.content.copy(linkedItemId = null)
                n.content = n.content.copy(title = null)
            } else if (i.kind == ItemKind.REF) {
                n.kind = ItemKind.NOTE
                n.content = ItemContent(text = "↗ " + (i.content.title ?: t))
            } else {
                continue
            }
        }
        // Preview image / site icon the archive did not carry: the card keeps its URLs without them.
        if (i.kind == ItemKind.LINK || i.kind == ItemKind.VIDEO) {
            n.content.imageAssetId?.let { if (store.asset(it) == null) n.content = n.content.copy(imageAssetId = null) }
            n.content.iconAssetId?.let { if (store.asset(it) == null) n.content = n.content.copy(iconAssetId = null) }
        }
        val a = i.content.assetId
        if (i.kind == ItemKind.IMAGE && a != null && store.asset(a) == null) {
            n.kind = ItemKind.NOTE
            n.content = ItemContent(text = "🖼 " + (i.content.title ?: "imagen no disponible (${a.take(8)})"))
            n.h = null
        }
        commit(n, null)
        itemCount++
    }
    var connectionCount = 0
    for ((index, c) in archive.connections.withIndex()) {
        // Both ends must be distinct cards imported on the connection's own board.
        if (c.boardId !in boardIds) continue
        val b = map[c.boardId] ?: continue
        val f = map[c.fromId] ?: continue
        val t = map[c.toId] ?: continue
        if (f == t) continue
        if (store.item(f)?.boardId != b || store.item(t)?.boardId != b) continue
        commit(c.copy(id = map.getValue(c.id), boardId = b, fromId = f, toId = t, deleted = false, createdAt = createdAt(index), version = 0), null)
        connectionCount++
    }
    val newRoot = map.getValue(archive.root)
    val rootCard = parentId?.let { addBoardCard(newRoot, it, placement, null) }
    if (into == null) reindexChildLink(newRoot)
    val refCard = linkFrom?.let { addRef(it, newRoot) }
    return ArchiveImportResult(newRoot, map, if (into != null) ordered.size - 1 else ordered.size, itemCount, connectionCount, assetCount, rootCard?.id, refCard?.id)
}
