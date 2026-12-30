package dev.lienzo.core

import kotlin.math.floor

/** A board created by [createBoard], with the card added to its parent (if any). */
data class BoardCreation(val board: Board, val card: Item?) : JsonEncodable {
    override fun toJson() = jsonObject("board" to board, "card" to card)
}

/** Specification of a new card. */
data class NewItem(
    val kind: ItemKind,
    val content: ItemContent,
    val color: ItemColor? = null,
    val w: Double? = null,
    val h: Double? = null,
    val placement: Placement = Placement.Auto,
    val columnId: String? = null,
    val columnIndex: Int? = null,
) {
    companion object {
        fun note(text: String, color: ItemColor? = null, placement: Placement = Placement.Auto) =
            NewItem(ItemKind.NOTE, ItemContent(text = text), color, placement = placement)

        /** A sticky note, a shape or any other entry of the catalogue. */
        fun element(preset: ElementPreset, text: String, color: ItemColor? = null, placement: Placement = Placement.Auto) =
            NewItem(ItemKind.NOTE, preset.content(text), color, w = preset.width, placement = placement)

        fun column(title: String, placement: Placement = Placement.Auto) = NewItem(ItemKind.COLUMN, ItemContent(title = title), placement = placement)

        fun link(url: String, title: String? = null, metadata: LinkMetadata? = null, placement: Placement = Placement.Auto) = NewItem(
            ItemKind.LINK,
            ItemContent(
                url = url, title = title ?: metadata?.title, summary = metadata?.summary, imageURL = metadata?.imageURL,
                siteName = metadata?.siteName, channel = metadata?.channel, contentType = metadata?.contentType,
            ),
            placement = placement,
        )

        fun image(assetId: String, title: String? = null, placement: Placement = Placement.Auto) =
            NewItem(ItemKind.IMAGE, ItemContent(title = title, assetId = assetId), placement = placement)

        fun ref(boardId: String, itemId: String? = null, placement: Placement = Placement.Auto) =
            NewItem(ItemKind.REF, ItemContent(linkedBoardId = boardId, linkedItemId = itemId), placement = placement)
    }
}

/** Changes to a card; null fields are left unchanged (`Some(null)` clears a nullable field). */
data class ItemPatch(
    val text: String? = null,
    val title: String? = null,
    val url: String? = null,
    val summary: String? = null,
    val imageURL: String? = null,
    val siteName: String? = null,
    val color: Some<ItemColor?>? = null,
    val x: Double? = null,
    val y: Double? = null,
    val w: Double? = null,
    val h: Some<Double?>? = null,
    val z: Int? = null,
    val linkedBoardId: String? = null,
    val linkedItemId: Some<String?>? = null,
    /** link/video: stored preview image asset (must exist; `""` clears). */
    val imageAssetId: String? = null,
    /** link: stored site icon asset (must exist; `""` clears). */
    val iconAssetId: String? = null,
    /** link: mime type of the page (`""` clears). */
    val contentType: String? = null,
    /** video: channel name (`""` clears). */
    val channel: String? = null,
    /**
     * note only: turns it into this element (`note` = the plain card). When the look changes, the card takes the
     * element's width and an automatic height, unless the patch sets them.
     */
    val element: ElementPreset? = null,
    /**
     * text elements only: size of the letters ([TextScale]); `Some(null)` back to the default. Unless the patch sets them,
     * the width and a stored height scale with the letters. A note that stops being a text element loses its size.
     */
    val fontSize: Some<Double?>? = null,
) {
    val isEmpty: Boolean
        get() = text == null && title == null && url == null && summary == null && imageURL == null && siteName == null &&
            imageAssetId == null && iconAssetId == null && contentType == null && channel == null &&
            color == null && x == null && y == null && w == null && h == null && z == null && linkedBoardId == null && linkedItemId == null &&
            element == null && fontSize == null
}

/** Where [Writer.moveItems] puts cards. */
sealed class MoveTarget {
    data class To(val x: Double, val y: Double) : MoveTarget()
    data class By(val dx: Double, val dy: Double) : MoveTarget()
    data class Near(val itemId: String, val direction: PlacementDirection) : MoveTarget()
    data class IntoColumn(val columnId: String, val index: Int?) : MoveTarget()
    object OutOfColumn : MoveTarget()
    data class ToBoard(val boardId: String, val placement: Placement) : MoveTarget()
}

/** Ids removed by a delete. */
data class DeleteResult(
    val items: MutableList<String> = ArrayList(),
    val connections: MutableList<String> = ArrayList(),
    val boards: MutableList<String> = ArrayList(),
) : JsonEncodable {
    internal fun merge(o: DeleteResult) {
        o.items.filter { it !in items }.let { items.addAll(it) }
        o.connections.filter { it !in connections }.let { connections.addAll(it) }
        o.boards.filter { it !in boards }.let { boards.addAll(it) }
    }

    override fun toJson() = jsonObject("items" to items, "connections" to connections, "boards" to boards)
}

/** Changes to a connection (null = unchanged; `Some(null)` clears). */
data class ConnectionPatch(
    val label: Some<String?>? = null,
    val color: Some<ItemColor?>? = null,
    val style: Some<ConnectionStyle?>? = null,
    /** Changing the shape without [points] drops the bend points of the previous shape. */
    val shape: Some<ConnectionShape?>? = null,
    val points: Some<List<ConnectionPoint>?>? = null,
)

// MARK: - Boards

internal fun validateBoardTitle(raw: String): String {
    val t = raw.trimSwiftWhitespaceAndNewlines()
    if (t.isEmpty()) throw LienzoException.invalid("board title cannot be empty")
    if (t.contains('/')) throw LienzoException.invalid("board titles cannot contain '/' (it separates path components)")
    if (containsLineBreak(t)) throw LienzoException.invalid("board titles must be a single line")
    return t
}

internal fun sanitizeBoardTitle(raw: String): String {
    val t = normalizeLineEndings(raw).replace("/", "-").replace("\n", " ").trimSwiftWhitespaceAndNewlines()
    return t.ifEmpty { "Sin título" }
}

/**
 * Creates a board (and its card on the parent board). With [folderId] (only without a parent: `invalid` otherwise) the
 * new top-level board goes in that live folder.
 */
fun Writer.createBoard(
    title: String,
    parentId: String? = null,
    placement: Placement = Placement.Auto,
    permission: BoardPermission = BoardPermission.FREE,
    cardColor: ItemColor? = null,
    folderId: String? = null,
): BoardCreation {
    val t = validateBoardTitle(title)
    if (parentId != null) {
        store.requireBoard(parentId)
        checkWritable(parentId)
    }
    if (folderId != null) {
        if (parentId != null) {
            throw LienzoException.invalid("a board inside another board cannot be in a folder", hint = "give a parent board or a folder, not both")
        }
        store.requireFolder(folderId)
    }
    val board = commit(Board(title = t, parentId = parentId, permission = permission, folderId = folderId, updatedBy = actor), null)
    val card = parentId?.let { addBoardCard(board.id, it, placement, cardColor) }
    return BoardCreation(board, card)
}

internal fun Writer.addBoardCard(boardId: String, parentId: String, placement: Placement, color: ItemColor?): Item {
    val item = Item(boardId = parentId, kind = ItemKind.BOARD, z = nextZ(parentId), color = color,
        content = ItemContent(linkedBoardId = boardId), updatedBy = actor)
    val pos = position(item.w, item.estimatedHeight, parentId, placement, emptySet())
    item.x = pos.x; item.y = pos.y
    return commit(item, null)
}

/** Renames a board; `[[wiki links]]` naming it (or a descendant by path, or its board/ref cards) are rewritten. */
fun Writer.renameBoard(id: String, title: String): Board {
    val before = store.requireBoard(id)
    val renamed = before.copy(title = validateBoardTitle(title))
    if (renamed.title == before.title) return commit(renamed, before)
    val boards = LinkedHashSet<String>().apply { add(id); addAll(store.descendantIds(id)) }
    val cards = cardsLinking(id).mapTo(LinkedHashSet()) { it.id }
    return keepingWikiLinks(boards, cards) { commit(renamed, before) }
}

/** Agents may only make a board stricter; relaxing is reserved to the user. */
fun Writer.setPermission(id: String, permission: BoardPermission): Board {
    val before = store.requireBoard(id)
    val changed = before.copy(permission = permission)
    checkPermissionChange(before, changed)
    return commit(changed, before)
}

/** Soft-deletes a board, its descendants, their cards and connections, and its card on the parent. */
fun Writer.deleteBoard(id: String): DeleteResult {
    val root = store.requireBoard(id)
    val result = DeleteResult()
    val ids = listOf(root.id) + store.descendantIds(root.id)
    // Deepest first so children are gone before their parents.
    for (boardId in ids.reversed()) {
        val board = store.board(boardId) ?: continue
        for (c in store.connections(boardId)) {
            deleteConnection(c)
            result.connections.add(c.id)
        }
        for (item in store.items(boardId)) {
            commit(item.copy(deleted = true), item)
            result.items.add(item.id)
        }
        commit(board.copy(deleted = true), board)
        result.boards.add(board.id)
    }
    root.parentId?.let { parent ->
        for (card in cardsLinking(root.id)) {
            if (card.kind == ItemKind.BOARD && card.boardId == parent) result.merge(deleteItem(card, withBoard = false))
        }
    }
    return result
}

/**
 * Reparents a board (null = root); its board card moves to the new parent. `[[wiki links]]` that stop resolving
 * to the board, a descendant (paths change) or its board card are rewritten in the same batch.
 */
fun Writer.moveBoard(id: String, parentId: String?, placement: Placement = Placement.Auto): Board {
    val held = wikiTargetsOfBoardMove(id)
    return keepingWikiLinks(held.first, held.second) { reparentBoard(id, parentId, placement = placement) }
}

/** What a move of [boardId] can break: links to the board or its descendants and to its board cards. */
internal fun Writer.wikiTargetsOfBoardMove(boardId: String): Pair<Set<String>, Set<String>> {
    if (store.board(boardId) == null) return Pair(emptySet(), emptySet())
    val boards = LinkedHashSet<String>().apply { add(boardId); addAll(store.descendantIds(boardId)) }
    val items = cardsLinking(boardId).filter { it.kind == ItemKind.BOARD }.mapTo(LinkedHashSet()) { it.id }
    return Pair(boards, items)
}

/**
 * [moveBoard] without the wiki link rewrite (the caller holds the links). Without a parent the board goes to the top
 * level: in [folderId] when given (`Some(null)` = the root, outside any folder); when omitted, a board that is already
 * top-level keeps its folder and one leaving a board goes to the root.
 */
internal fun Writer.reparentBoard(id: String, parentId: String?, folderId: Some<String?>? = null, placement: Placement = Placement.Auto): Board {
    val before = store.requireBoard(id)
    if (parentId != null) {
        store.requireBoard(parentId)
        val descendants = store.descendantIds(id)
        if (parentId == id || parentId in descendants) {
            val path = store.path(parentId)
            throw LienzoException(
                LienzoErrorCode.CYCLE, "cannot move '${before.title}' into $path: it would become its own ancestor",
                hint = "choose a parent outside the board's subtree",
            )
        }
    }
    val folder: String? = if (parentId != null) null else if (folderId != null) folderId.value else if (before.parentId == null) before.folderId else null
    if (before.parentId == parentId) {
        if (parentId != null || before.folderId == folder) return before
        return commit(before.copy(folderId = folder), before)
    }
    val moved = commit(before.copy(parentId = parentId, folderId = folder), before)
    val oldCards = cardsLinking(id).filter { it.kind == ItemKind.BOARD }
    if (parentId != null) {
        val card = oldCards.firstOrNull()
        if (card != null) {
            val n = card.copy(boardId = parentId, parentItemId = null, z = nextZ(parentId))
            for (c in store.connectionsOf(card.id)) deleteConnection(c)
            val pos = position(n.w, n.estimatedHeight, parentId, placement, setOf(card.id))
            n.x = pos.x; n.y = pos.y
            commit(n, card)
            untrashed { for (extra in oldCards.drop(1)) deleteItem(extra, withBoard = false) }
        } else {
            addBoardCard(id, parentId, placement, null)
        }
    } else {
        // The board card leaves with the move: not a deletion to restore from the trash.
        untrashed { for (card in oldCards) deleteItem(card, withBoard = false) }
    }
    reindexChildLink(id)
    return moved
}

// MARK: - Connections

/** Bend points belong to the shape they were drawn for. */
private fun Connection.changeShape(new: ConnectionShape?) {
    if (new == shape) return
    shape = new
    points = null
}

/** Connects two cards of the same board (updates the existing from→to connection if there is one). */
fun Writer.connect(
    fromId: String, toId: String, label: String? = null, color: ItemColor? = null, style: ConnectionStyle? = null, shape: ConnectionShape? = null,
): Connection {
    val from = store.requireItem(fromId)
    val to = store.requireItem(toId)
    if (from.id == to.id) throw LienzoException.invalid("cannot connect a card to itself")
    if (from.boardId != to.boardId) {
        throw LienzoException.invalid("connections must join cards of the same board", hint = "use a ref card (`lienzo link`) to point across boards")
    }
    val cleanLabel = label?.ifEmpty { null }
    store.connectionsOf(from.id).firstOrNull { it.fromId == from.id && it.toId == to.id }?.let { existing ->
        val n = existing.copy()
        if (cleanLabel != null) n.label = cleanLabel
        if (color != null) n.color = color
        if (style != null) n.style = style
        if (shape != null) n.changeShape(shape)
        return commit(n, existing)
    }
    return commit(Connection(boardId = from.boardId, fromId = from.id, toId = to.id, label = cleanLabel, color = color, style = style, shape = shape, updatedBy = actor), null)
}

fun Writer.updateConnection(id: String, patch: ConnectionPatch): Connection {
    val before = store.connection(id) ?: throw LienzoException.notFound("connection", id)
    val c = before.copy()
    patch.label?.let { c.label = it.value?.ifEmpty { null } }
    patch.color?.let { c.color = it.value }
    patch.style?.let { c.style = it.value }
    patch.shape?.let { c.changeShape(it.value) }
    patch.points?.let { c.points = it.value }
    return commit(c, before)
}

fun Writer.disconnect(id: String): Connection {
    val c = store.connection(id) ?: throw LienzoException.notFound("connection", id)
    deleteConnection(c)
    return c
}

/** Removes from→to connections (or to→from when there is none in that direction). */
fun Writer.disconnect(fromId: String, toId: String): List<Connection> {
    val all = store.connectionsOf(fromId)
    var matches = all.filter { it.fromId == fromId && it.toId == toId }
    if (matches.isEmpty()) matches = all.filter { it.fromId == toId && it.toId == fromId }
    if (matches.isEmpty()) throw LienzoException(LienzoErrorCode.NOT_FOUND, "no connection between $fromId and $toId")
    for (c in matches) deleteConnection(c)
    return matches
}

// MARK: - Items: add

/** Adds a card; normalizes content per kind and places it (free slot, near a card, at a point, or in a column). */
fun Writer.addItem(boardId: String, spec: NewItem): Item {
    val board = store.requireBoard(boardId)
    var kind = spec.kind
    var content = spec.content
    var h = spec.h
    spec.w?.let { Geometry.validateSize(it, "width") }
    h?.let { Geometry.validateSize(it, "height") }
    when (kind) {
        ItemKind.NOTE -> {
            val size = content.fontSize?.let {
                if (content.look != ElementLook.TEXT.raw) throw LienzoException.invalid("fontSize only applies to text elements", hint = "add it with element text")
                TextScale.validated(it)
            }
            content = ItemContent(text = content.text ?: "", look = content.look, icon = content.icon.takeIf { content.look != null }, fontSize = size)
        }
        ItemKind.LINK, ItemKind.VIDEO -> {
            val raw = content.url ?: (content.videoId?.let { "https://www.youtube.com/watch?v=$it" } ?: "")
            val url = URLTools.normalize(raw) ?: throw LienzoException.invalid("a ${kind.raw} needs a valid URL (got '$raw')")
            content = content.copy(url = url)
            val vid = YouTube.videoId(url)
            if (vid != null) {
                kind = ItemKind.VIDEO
                content = content.copy(
                    videoId = vid, imageURL = content.imageURL ?: YouTube.thumbnailURL(vid), summary = null, siteName = null,
                    iconAssetId = null, contentType = null,
                )
            } else if (kind == ItemKind.VIDEO) {
                throw LienzoException.invalid("not a YouTube URL: $url", hint = "add it as a link instead")
            } else {
                if (content.siteName == null) content = content.copy(siteName = ParsedUrl.parse(url)?.host)
                content = content.copy(videoId = null, channel = null)
            }
            // Preview assets must exist in this library.
            content.imageAssetId?.let { if (store.asset(it) == null) content = content.copy(imageAssetId = null) }
            content.iconAssetId?.let { if (store.asset(it) == null) content = content.copy(iconAssetId = null) }
            content = content.copy(text = null, assetId = null, linkedBoardId = null, linkedItemId = null)
        }
        ItemKind.IMAGE -> {
            val asset = content.assetId?.let { store.asset(it) }
                ?: throw LienzoException(LienzoErrorCode.NOT_FOUND, "asset not found: ${content.assetId ?: "(none)"}", hint = "import the file first")
            content = ItemContent(title = content.title, assetId = asset.id)
        }
        ItemKind.REF -> {
            val target = content.linkedBoardId?.takeIf { store.board(it) != null }
                ?: throw LienzoException(LienzoErrorCode.NOT_FOUND, "target board not found: ${content.linkedBoardId ?: "(none)"}")
            content.linkedItemId?.let { tid ->
                val t = store.item(tid)
                if (t == null || t.boardId != target) throw LienzoException(LienzoErrorCode.NOT_FOUND, "target card not found in board $target: $tid")
            }
            content = ItemContent(linkedBoardId = target, linkedItemId = content.linkedItemId)
        }
        ItemKind.COLUMN -> {
            val title = (content.title ?: "").trimSwiftWhitespaceAndNewlines()
            if (title.isEmpty()) throw LienzoException.invalid("a column needs a title")
            content = ItemContent(title = title)
        }
        ItemKind.BOARD -> throw LienzoException.invalid("board cards are created with createBoard", hint = "use `board new` / `add board`")
    }
    val w = spec.w ?: kind.defaultWidth
    if (kind == ItemKind.IMAGE && spec.h == null) {
        val asset = content.assetId?.let { store.asset(it) }
        val aw = asset?.width
        val ah = asset?.height
        if (aw != null && ah != null && aw > 0) h = swiftRound(w * ah.toDouble() / aw.toDouble())
    }
    val item = Item(boardId = board.id, kind = kind, w = w, h = h, z = nextZ(board.id), color = spec.color, content = content, updatedBy = actor)
    if (spec.columnId != null) {
        val column = requireColumn(spec.columnId, board.id)
        if (kind == ItemKind.COLUMN) throw LienzoException.invalid("columns cannot be nested")
        item.parentItemId = column.id
        item.sortIndex = sortIndexInColumn(column.id, spec.columnIndex, emptySet())
        val pos = columnSlot(column, item.sortIndex)
        item.x = pos.x; item.y = pos.y
    } else {
        val pos = position(item.w, item.estimatedHeight, board.id, spec.placement, emptySet())
        item.x = pos.x; item.y = pos.y
    }
    val committed = commit(item, null)
    // Cards added to it later in this write grow it: it is re-placed if it would overlap.
    if (committed.kind == ItemKind.COLUMN && spec.placement !is Placement.At) {
        autoPlacedColumns[committed.id] = Writer.AutoPlacedColumn(spec.placement, committed.x, committed.y)
    }
    return committed
}

fun Writer.addNote(boardId: String, text: String, color: ItemColor? = null, w: Double? = null, placement: Placement = Placement.Auto, columnId: String? = null) =
    addItem(boardId, NewItem(ItemKind.NOTE, ItemContent(text = text), color, w, placement = placement, columnId = columnId))

fun Writer.addLink(boardId: String, url: String, title: String? = null, metadata: LinkMetadata? = null, color: ItemColor? = null,
    placement: Placement = Placement.Auto, columnId: String? = null) =
    addItem(boardId, NewItem.link(url, title, metadata, placement).copy(color = color, columnId = columnId))

fun Writer.addColumn(boardId: String, title: String, color: ItemColor? = null, placement: Placement = Placement.Auto) =
    addItem(boardId, NewItem(ItemKind.COLUMN, ItemContent(title = title), color, placement = placement))

fun Writer.addImage(boardId: String, assetId: String, title: String? = null, w: Double? = null, placement: Placement = Placement.Auto, columnId: String? = null) =
    addItem(boardId, NewItem(ItemKind.IMAGE, ItemContent(title = title, assetId = assetId), w = w, placement = placement, columnId = columnId))

fun Writer.addRef(boardId: String, targetBoardId: String, targetItemId: String? = null, color: ItemColor? = null, placement: Placement = Placement.Auto) =
    addItem(boardId, NewItem.ref(targetBoardId, targetItemId, placement).copy(color = color))

// MARK: - Items: edit

/** Edits a card; a title change keeps the `[[Board#Card]]` links naming it working (board cards: [renameBoard]). */
fun Writer.editItem(id: String, patch: ItemPatch): Item {
    val current = store.requireItem(id)
    if (current.kind == ItemKind.BOARD || (patch.text == null && patch.title == null && patch.url == null)) return applyEdit(id, patch)
    return keepingWikiLinks(emptySet(), setOf(id)) { applyEdit(id, patch) }
}

private fun Writer.applyEdit(id: String, patch: ItemPatch): Item {
    val before = store.requireItem(id)
    val item = before.copy()
    patch.text?.let { text ->
        if (item.kind != ItemKind.NOTE) throw LienzoException.invalid("--text only applies to notes (card is a ${item.kind.raw})", hint = "use --title")
        item.content = item.content.copy(text = text)
    }
    patch.element?.let { element ->
        if (item.kind != ItemKind.NOTE) throw LienzoException.invalid("only notes can become an element (card is a ${item.kind.raw})")
        if (item.content.look != element.look?.raw) {
            if (patch.w == null) item.w = element.width
            if (patch.h == null) item.h = null
        }
        item.content = item.content.copy(look = element.look?.raw, icon = element.icon)
    }
    if (item.kind == ItemKind.NOTE && item.content.look == ElementLook.TEXT.raw) {
        patch.fontSize?.let { size ->
            val old = item.content.fontSize
            item.content = item.content.copy(fontSize = size.value?.let(TextScale::validated))
            val k = TextScale.factor(item.content.fontSize) / TextScale.factor(old)
            if (k != 1.0) {
                if (patch.w == null) item.w = minOf(maxOf(swiftRound(item.w * k), 1.0), Geometry.MAX_SIZE)
                val h = item.h
                if (patch.h == null && h != null) item.h = minOf(maxOf(swiftRound(h * k), 1.0), Geometry.MAX_SIZE)
            }
        }
    } else {
        if (patch.fontSize?.value != null) {
            throw LienzoException.invalid(
                "fontSize only applies to text elements (card is ${item.element?.id ?: item.kind.raw})", hint = "turn it into text first (element text)",
            )
        }
        if (item.content.fontSize != null) item.content = item.content.copy(fontSize = null)
    }
    patch.title?.let { title ->
        when (item.kind) {
            // A typed link/video title survives a refresh (LinkPreviewMode.REFRESH).
            ItemKind.LINK, ItemKind.VIDEO -> item.content = item.content.copy(title = title.ifEmpty { null }, titleEdited = if (title.isEmpty()) null else true)
            ItemKind.IMAGE -> item.content = item.content.copy(title = title.ifEmpty { null })
            ItemKind.COLUMN -> {
                val t = title.trimSwiftWhitespaceAndNewlines()
                if (t.isEmpty()) throw LienzoException.invalid("a column needs a title")
                item.content = item.content.copy(title = t)
            }
            ItemKind.BOARD -> {
                val target = item.content.linkedBoardId ?: throw LienzoException.invalid("board card has no board")
                renameBoard(target, title)
            }
            ItemKind.NOTE -> throw LienzoException.invalid("notes have no separate title", hint = "edit the first line with --text")
            ItemKind.REF -> throw LienzoException.invalid("a reference card shows its target's title")
        }
    }
    patch.url?.let { raw ->
        if (item.kind != ItemKind.LINK && item.kind != ItemKind.VIDEO) throw LienzoException.invalid("--url only applies to links and videos")
        val url = URLTools.normalize(raw) ?: throw LienzoException.invalid("invalid URL: $raw")
        if (item.kind == ItemKind.VIDEO) {
            val vid = YouTube.videoId(url) ?: throw LienzoException.invalid("not a YouTube URL: $url", hint = "add it as a new link card instead")
            if (vid != item.content.videoId) {
                // The preview described the previous video (its title too, unless this patch gives one).
                if (patch.title == null) item.content = item.content.copy(title = null, titleEdited = null)
                item.content = item.content.copy(imageURL = YouTube.thumbnailURL(vid), imageAssetId = null, channel = null)
            }
            item.content = item.content.copy(videoId = vid)
        } else {
            val vid = YouTube.videoId(url)
            if (vid != null) {
                // A link pointing at a YouTube video becomes a playable video card (as `addItem` does).
                item.kind = ItemKind.VIDEO
                var c = item.content.copy(videoId = vid)
                if (patch.title == null && url != item.content.url) c = c.copy(title = null, titleEdited = null)
                item.content = c.copy(
                    summary = null, siteName = null, imageURL = YouTube.thumbnailURL(vid), imageAssetId = null, iconAssetId = null,
                    contentType = null,
                )
                if (patch.w == null && item.w == ItemKind.LINK.defaultWidth) item.w = ItemKind.VIDEO.defaultWidth
                if (patch.h == null) item.h = null
            } else if (url != item.content.url) {
                // Metadata described the previous URL.
                var c = item.content
                if (patch.title == null) c = c.copy(title = null, titleEdited = null)
                item.content = c.copy(
                    summary = null, imageURL = null, imageAssetId = null, iconAssetId = null, contentType = null,
                    siteName = ParsedUrl.parse(url)?.host,
                )
            }
        }
        item.content = item.content.copy(url = url)
    }
    patch.summary?.let { s ->
        if (item.kind != ItemKind.LINK) throw LienzoException.invalid("summary only applies to links")
        item.content = item.content.copy(summary = s.ifEmpty { null })
    }
    patch.siteName?.let { s ->
        if (item.kind != ItemKind.LINK) throw LienzoException.invalid("siteName only applies to links")
        item.content = item.content.copy(siteName = s.ifEmpty { null })
    }
    patch.imageURL?.let { s ->
        if (item.kind != ItemKind.LINK && item.kind != ItemKind.VIDEO) throw LienzoException.invalid("imageURL only applies to links and videos")
        item.content = item.content.copy(imageURL = s.ifEmpty { null })
    }
    patch.imageAssetId?.let { a ->
        if (item.kind != ItemKind.LINK && item.kind != ItemKind.VIDEO) throw LienzoException.invalid("imageAssetId only applies to links and videos")
        if (a.isNotEmpty() && store.asset(a) == null) throw LienzoException.notFound("asset", a)
        item.content = item.content.copy(imageAssetId = a.ifEmpty { null })
    }
    patch.iconAssetId?.let { a ->
        if (item.kind != ItemKind.LINK) throw LienzoException.invalid("iconAssetId only applies to links")
        if (a.isNotEmpty() && store.asset(a) == null) throw LienzoException.notFound("asset", a)
        item.content = item.content.copy(iconAssetId = a.ifEmpty { null })
    }
    patch.contentType?.let { s ->
        if (item.kind != ItemKind.LINK) throw LienzoException.invalid("contentType only applies to links")
        item.content = item.content.copy(contentType = s.ifEmpty { null })
    }
    patch.channel?.let { s ->
        if (item.kind != ItemKind.VIDEO) throw LienzoException.invalid("channel only applies to videos")
        item.content = item.content.copy(channel = s.ifEmpty { null })
    }
    patch.linkedBoardId?.let { target ->
        if (item.kind != ItemKind.REF) throw LienzoException.invalid("only reference cards can be retargeted")
        if (store.board(target) == null) throw LienzoException.notFound("board", target)
        item.content = item.content.copy(linkedBoardId = target)
        if (patch.linkedItemId == null) item.content = item.content.copy(linkedItemId = null)
    }
    patch.linkedItemId?.let { targetItem ->
        if (item.kind != ItemKind.REF) throw LienzoException.invalid("only reference cards can be retargeted")
        targetItem.value?.let { tid ->
            val t = store.item(tid)
            if (t == null || t.boardId != item.content.linkedBoardId) throw LienzoException.notFound("card in target board", tid)
        }
        item.content = item.content.copy(linkedItemId = targetItem.value)
    }
    patch.color?.let { item.color = it.value }
    patch.w?.let { w ->
        Geometry.validateSize(w, "width")
        val oldH = item.h
        if (item.kind == ItemKind.IMAGE && patch.h == null && oldH != null && item.w > 0) item.h = swiftRound(oldH * w / item.w)
        item.w = w
    }
    patch.h?.let { h ->
        h.value?.let { Geometry.validateSize(it, "height") }
        item.h = h.value
    }
    patch.z?.let { item.z = it }
    if (patch.x != null || patch.y != null) {
        patch.x?.let { Geometry.validateCoordinate(it, "x") }
        patch.y?.let { Geometry.validateCoordinate(it, "y") }
        item.x = patch.x ?: item.x
        item.y = patch.y ?: item.y
        item.parentItemId = null
    }
    return commit(item, before)
}

// MARK: - Items: move

fun Writer.moveItems(ids: List<String>, target: MoveTarget): List<Item> {
    if (ids.isEmpty()) return emptyList()
    val items = ids.map { store.requireItem(it) }
    val idSet = items.mapTo(LinkedHashSet()) { it.id }
    when (target) {
        is MoveTarget.To -> {
            Geometry.validateCoordinate(target.x, "x")
            Geometry.validateCoordinate(target.y, "y")
            return translate(items, target.x - items[0].x, target.y - items[0].y)
        }
        is MoveTarget.By -> return translate(items, target.dx, target.dy)
        is MoveTarget.Near -> {
            val anchor = store.requireItem(target.itemId)
            if (anchor.id in idSet) throw LienzoException.invalid("cannot place an item next to itself")
            val result = ArrayList<Item>()
            for (i in items) {
                if (i.boardId != anchor.boardId) {
                    throw LienzoException.invalid("item ${i.id} is on another board than ${anchor.id}", hint = "move it to the board first")
                }
                val n = i.copy(parentItemId = null)
                val h = frameHeight(n)
                val excluding = idSet - result.map { it.id }.toSet()
                val pos = position(n.w, h, n.boardId, Placement.Near(anchor.id, target.direction), excluding)
                n.x = pos.x; n.y = pos.y
                result.add(commit(n, i))
            }
            return result
        }
        is MoveTarget.IntoColumn -> {
            val column = requireColumn(target.columnId, items[0].boardId)
            val result = ArrayList<Item>()
            var insertAt = target.index
            for (i in items) {
                if (i.boardId != column.boardId) throw LienzoException.invalid("item ${i.id} is on another board than the column")
                if (i.kind == ItemKind.COLUMN) throw LienzoException.invalid("columns cannot be nested")
                if (i.id == column.id) throw LienzoException.invalid("cannot put a column inside itself")
                val n = i.copy(parentItemId = column.id)
                n.sortIndex = sortIndexInColumn(column.id, insertAt, setOf(i.id))
                val pos = columnSlot(column, n.sortIndex)
                n.x = pos.x; n.y = pos.y
                result.add(commit(n, i))
                insertAt = insertAt?.let { it + 1 }
            }
            return result
        }
        MoveTarget.OutOfColumn -> {
            val result = ArrayList<Item>()
            for (i in items) {
                val colId = i.parentItemId
                if (colId == null) { result.add(i); continue }
                val n = i.copy(parentItemId = null)
                val anchor = store.item(colId)
                val placement: Placement = anchor?.let { Placement.Near(it.id, PlacementDirection.RIGHT) } ?: Placement.Auto
                val pos = position(n.w, n.estimatedHeight, n.boardId, placement, setOf(i.id))
                n.x = pos.x; n.y = pos.y
                result.add(commit(n, i))
            }
            return result
        }
        is MoveTarget.ToBoard -> {
            // `[[Board#Card]]` links to the moved cards (and path links to boards reparented through their
            // board cards) follow them, rewritten in this batch (see `keepingWikiLinks`).
            val heldBoards = LinkedHashSet<String>()
            val heldItems = LinkedHashSet<String>()
            for (i in items) {
                if (i.boardId == target.boardId) continue
                val linked = i.content.linkedBoardId
                if (i.kind == ItemKind.BOARD && linked != null) {
                    val t = wikiTargetsOfBoardMove(linked)
                    heldBoards.addAll(t.first); heldItems.addAll(t.second)
                } else {
                    heldItems.add(i.id)
                    if (i.kind == ItemKind.COLUMN) store.columnChildren(i.id).mapTo(heldItems) { it.id }
                }
            }
            return keepingWikiLinks(heldBoards, heldItems) { moveItemsToBoard(items, idSet, target) }
        }
    }
}

/** `moveItems(ToBoard)` without the wiki link rewrite (the caller holds the links). */
private fun Writer.moveItemsToBoard(input: List<Item>, idSet: Set<String>, target: MoveTarget.ToBoard): List<Item> {
    val dest = store.requireBoard(target.boardId)
    val result = ArrayList<Item>()
    val items = input.sortedBy { if (it.parentItemId == null) 0 else 1 }
    // Everything that travels: the given cards plus the cards inside moved columns (board cards
    // reparent their board instead and stay out of this set).
    val moving = LinkedHashSet<String>()
    val followers = HashMap<String, List<Item>>()
    for (i in items) {
        if (i.boardId == dest.id || i.kind == ItemKind.BOARD) continue
        moving.add(i.id)
        if (i.kind == ItemKind.COLUMN) {
            val kids = store.columnChildren(i.id).filter { it.id !in idSet }
            followers[i.id] = kids
            kids.mapTo(moving) { it.id }
        }
    }
    // Connections cannot span boards: drop those whose other end stays behind.
    val moved = ArrayList<Item>()
    val columnDelta = HashMap<String, Pair<Double, Double>>()
    for (id in moving) {
        for (c in store.connectionsOf(id)) {
            val other = if (c.fromId == id) c.toId else c.fromId
            if (other !in moving) deleteConnection(c)
        }
    }
    for (i in items) {
        if (i.boardId == dest.id) { result.add(i); continue }
        val linked = i.content.linkedBoardId
        if (i.kind == ItemKind.BOARD && linked != null) {
            // Moving a board card reparents its board.
            reparentBoard(linked, dest.id, placement = target.placement)
            store.item(i.id)?.let { result.add(it) }
            continue
        }
        val n = i.copy(boardId = dest.id)
        i.parentItemId?.let { p -> if (p !in idSet) n.parentItemId = null }
        n.z = nextZ(dest.id)
        val p = n.parentItemId
        val d = p?.let { columnDelta[it] }
        if (d != null) {
            n.x += d.first; n.y += d.second
        } else if (p == null) {
            // Cards moved before this one are already on the destination: they are obstacles too.
            val pos = position(n.w, frameHeight(n), dest.id, target.placement, emptySet())
            n.x = pos.x; n.y = pos.y
        }
        val committed = commit(n, i)
        result.add(committed)
        moved.add(committed)
        if (i.kind == ItemKind.COLUMN) columnDelta[i.id] = Pair(committed.x - i.x, committed.y - i.y)
        // Children of a moved column follow it, keeping their offset from the column.
        for (child in followers[i.id] ?: emptyList<Item>()) {
            val c = child.copy(boardId = dest.id)
            c.x += committed.x - i.x; c.y += committed.y - i.y
            moved.add(commit(c, child))
        }
    }
    // Connections whose both ends moved follow them to the destination board.
    val seen = HashSet<String>()
    for (item in moved) {
        for (c in store.connectionsOf(item.id)) {
            if (c.boardId == dest.id || !seen.add(c.id)) continue
            val f = store.item(c.fromId)
            val t = store.item(c.toId)
            if (f != null && t != null && f.boardId == dest.id && t.boardId == dest.id) commit(c.copy(boardId = dest.id), c)
        }
    }
    return result
}

private fun Writer.translate(items: List<Item>, dx: Double, dy: Double): List<Item> {
    if (!dx.isFinite() || !dy.isFinite()) throw LienzoException.invalid("the offset must be finite")
    return items.map { i ->
        val n = i.copy(x = i.x + dx, y = i.y + dy, parentItemId = null)
        Geometry.validateCoordinate(n.x, "x")
        Geometry.validateCoordinate(n.y, "y")
        commit(n, i)
    }
}

// MARK: - Items: duplicate / delete

/** Copies cards (columns bring their children; board cards become refs), with their inner connections. */
fun Writer.duplicateItems(ids: List<String>, dx: Double = 30.0, dy: Double = 30.0): List<Item> {
    val originals = ids.map { store.requireItem(it) }.toMutableList()
    for (o in originals.toList()) {
        if (o.kind != ItemKind.COLUMN) continue
        for (c in store.columnChildren(o.id)) if (originals.none { it.id == c.id }) originals.add(c)
    }
    val map = LinkedHashMap<String, String>()
    for (o in originals) map[o.id] = IdGenerator.make()
    val created = ArrayList<Item>()
    for (o in originals.sortedBy { if (it.kind == ItemKind.COLUMN) 0 else 1 }) {
        val n = o.copy(id = map.getValue(o.id), createdAt = LienzoClock.now(), x = o.x + dx, y = o.y + dy, z = nextZ(o.boardId), deleted = false)
        o.parentItemId?.let { p -> n.parentItemId = map[p] ?: p }
        if (o.kind == ItemKind.BOARD) {
            n.kind = ItemKind.REF
            n.content = ItemContent(linkedBoardId = o.content.linkedBoardId)
        }
        n.version = 0
        created.add(commit(n, null))
    }
    for (o in originals) {
        for (c in store.connectionsOf(o.id)) {
            if (c.fromId != o.id) continue
            val f = map[c.fromId] ?: continue
            val t = map[c.toId] ?: continue
            commit(c.copy(id = IdGenerator.make(), fromId = f, toId = t, createdAt = LienzoClock.now()), null)
        }
    }
    val order = created.associateBy { it.id }
    return ids.mapNotNull { map[it]?.let { n -> order[n] } }
}

/** Deletes cards and/or connections by id (`withBoards`: board cards also delete their boards). */
fun Writer.delete(ids: List<String>, withBoards: Boolean = false): DeleteResult {
    val result = DeleteResult()
    for (id in ids) {
        val item = store.item(id)
        if (item != null) {
            result.merge(deleteItem(item, withBoards))
            continue
        }
        val c = store.connection(id)
        if (c != null) {
            deleteConnection(c)
            result.connections.add(c.id)
        } else if (store.item(id, includeDeleted = true) != null || store.connection(id, includeDeleted = true) != null) {
            continue // already deleted (e.g. a connection removed with its item)
        } else {
            throw LienzoException.notFound("item or connection", id)
        }
    }
    return result
}

internal fun Writer.deleteItem(item: Item, withBoard: Boolean): DeleteResult {
    val result = DeleteResult()
    for (c in store.connectionsOf(item.id)) {
        deleteConnection(c)
        result.connections.add(c.id)
    }
    if (item.kind == ItemKind.COLUMN) {
        val children = store.columnChildren(item.id)
        for (p in Geometry.columnChildPositions(item, children)) {
            val child = children.firstOrNull { it.id == p.id } ?: continue
            commit(child.copy(parentItemId = null, x = p.x, y = p.y), child)
        }
    }
    commit(item.copy(deleted = true), item)
    result.items.add(item.id)
    val linked = item.content.linkedBoardId
    if (withBoard && item.kind == ItemKind.BOARD && linked != null && store.board(linked) != null) result.merge(deleteBoard(linked))
    return result
}

internal fun Writer.deleteConnection(c: Connection) {
    commit(c.copy(deleted = true), c)
}

// MARK: - Placement helpers

internal fun Writer.requireColumn(id: String, boardId: String): Item {
    val c = store.item(id) ?: throw LienzoException.notFound("column", id)
    if (c.kind != ItemKind.COLUMN) throw LienzoException.invalid("$id is a ${c.kind.raw}, not a column")
    if (c.boardId != boardId) throw LienzoException.invalid("column $id is on another board")
    return c
}

internal fun Writer.sortIndexInColumn(columnId: String, index: Int?, excluding: Set<String>): Double {
    val children = store.columnChildren(columnId).filter { it.id !in excluding }
    if (children.isEmpty()) return 0.0
    if (index == null || index >= children.size) return floor(children.last().sortIndex) + 1
    if (index <= 0) return children[0].sortIndex - 1
    return (children[index - 1].sortIndex + children[index].sortIndex) / 2
}

internal fun Writer.columnSlot(column: Item, sortIndex: Double): Point {
    val before = store.columnChildren(column.id).filter { it.sortIndex < sortIndex }
    val y = before.fold(column.y + Geometry.COLUMN_HEADER) { acc, c -> acc + Geometry.childHeight(c, column) + Geometry.COLUMN_SPACING }
    return Point(column.x + Geometry.COLUMN_INSET, y)
}

internal fun Writer.frameHeight(item: Item): Double =
    if (item.kind == ItemKind.COLUMN) Geometry.columnHeight(item, store.columnChildren(item.id)) else item.estimatedHeight

internal fun Writer.position(w: Double, h: Double, boardId: String, placement: Placement, excluding: Set<String>): Point {
    if (placement is Placement.At) {
        Geometry.validateCoordinate(placement.x, "x")
        Geometry.validateCoordinate(placement.y, "y")
        return Point(placement.x, placement.y)
    }
    val frames = Geometry.frames(store.items(boardId))
    val occupied = frames.filterKeys { it !in excluding }.values.toList()
    return when (placement) {
        is Placement.At -> Point(placement.x, placement.y)
        Placement.Auto -> Geometry.findSlot(w, h, occupied)
        is Placement.Near -> {
            val anchor = store.item(placement.itemId) ?: throw LienzoException.notFound("item", placement.itemId)
            if (anchor.boardId != boardId) throw LienzoException.invalid("--near item ${placement.itemId} is on another board")
            val anchorFrame = frames[anchor.parentItemId ?: anchor.id] ?: Rect(anchor.x, anchor.y, anchor.w, anchor.estimatedHeight)
            Geometry.findSlot(w, h, occupied, anchorFrame, placement.direction)
        }
    }
}

// MARK: - Auto layout

/** Arranges a board's top-level cards (or `itemIds`) as grid, tree (by connections) or color clusters. */
fun Writer.autoLayout(boardId: String, mode: LayoutMode, itemIds: List<String>? = null): List<Item> {
    store.requireBoard(boardId)
    val all = store.items(boardId)
    val byId = all.associateBy { it.id }
    val frames = Geometry.frames(all)
    var selected = if (itemIds != null) {
        // The same card may be named twice (id and prefix, id and title): it moves once.
        itemIds.map { id -> byId[id] ?: throw LienzoException.notFound("item on this board", id) }.filter { it.id in frames }
            .distinctBy { it.id }
    } else all.filter { it.id in frames }
    if (selected.isEmpty()) return emptyList()
    selected = selected.sortedWith(compareBy<Item> { it.y }.thenBy { it.x })
    val nodes = selected.map { LayoutEngine.Node(it.id, frames.getValue(it.id).w, frames.getValue(it.id).h, it.color) }
    val selectedIds = selected.mapTo(HashSet()) { it.id }
    val positions = when (mode) {
        LayoutMode.GRID -> LayoutEngine.grid(nodes)
        LayoutMode.CLUSTER -> LayoutEngine.cluster(nodes)
        LayoutMode.TREE -> {
            val edges = store.connections(boardId).filter { it.fromId in selectedIds && it.toId in selectedIds }.map { Pair(it.fromId, it.toId) }
            LayoutEngine.tree(nodes, edges)
        }
    }
    val currentBox = Rect.boundingBox(selected.mapNotNull { frames[it.id] }) ?: Rect(0.0, 0.0, 0.0, 0.0)
    var ox = currentBox.x
    var oy = currentBox.y
    val others = frames.filterKeys { it !in selectedIds }.values.toList()
    val laidOut = nodes.map { n -> Rect(ox + positions.getValue(n.id).x, oy + positions.getValue(n.id).y, n.w, n.h) }
    if (others.isNotEmpty() && laidOut.any { Geometry.overlaps(it, others) != null }) {
        Rect.boundingBox(others)?.let { ob -> ox = ob.x; oy = ob.maxY + 80 }
    }
    val moved = ArrayList<Item>()
    for (i in selected) {
        val p = positions[i.id] ?: continue
        val n = i.copy(x = swiftRound(ox + p.x), y = swiftRound(oy + p.y))
        val dx = n.x - i.x
        val dy = n.y - i.y
        moved.add(commit(n, i))
        if (i.kind == ItemKind.COLUMN && (dx != 0.0 || dy != 0.0)) {
            for (c in store.columnChildren(i.id)) commit(c.copy(x = c.x + dx, y = c.y + dy), c)
        }
    }
    return moved
}
