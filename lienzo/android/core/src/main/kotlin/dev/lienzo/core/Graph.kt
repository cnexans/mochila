package dev.lienzo.core

enum class GraphEdgeKind(override val raw: String) : RawEnum {
    CHILD("child"), REF("ref"), WIKI("wiki"), CONNECTION("connection"), CONTAINS("contains");
}

enum class TraversalDirection(override val raw: String) : RawEnum {
    IN("in"), OUT("out"), BOTH("both");

    companion object {
        fun from(raw: String?): TraversalDirection? = entries.firstOrNull { it.raw == raw }
    }
}

data class GraphNode(val entity: EntityType, val id: String, val boardId: String, val title: String, val kind: ItemKind?, val path: String) :
    JsonEncodable {
    val ref: EntityRef get() = EntityRef(entity, id)
    override fun toJson() = jsonObject("entity" to entity, "id" to id, "boardId" to boardId, "title" to title, "kind" to kind, "path" to path)
}

data class NeighborHit(
    val node: GraphNode,
    val depth: Int,
    val via: GraphEdgeKind,
    val direction: TraversalDirection,
    val from: EntityRef,
    val label: String?,
) : JsonEncodable {
    override fun toJson() = jsonObject("node" to node, "depth" to depth, "via" to via, "direction" to direction, "from" to from, "label" to label)
}

data class PathStep(val node: GraphNode, val via: GraphEdgeKind?, val direction: TraversalDirection?, val label: String?) : JsonEncodable {
    override fun toJson() = jsonObject("node" to node, "via" to via, "direction" to direction, "label" to label)
}

data class TreeRef(val itemId: String, val targetBoardId: String, val targetItemId: String?, val title: String, val targetPath: String) :
    JsonEncodable {
    override fun toJson() = jsonObject(
        "itemId" to itemId, "targetBoardId" to targetBoardId, "targetItemId" to targetItemId, "title" to title, "targetPath" to targetPath,
    )
}

data class TreeNode(
    val id: String,
    val title: String,
    val path: String,
    val permission: BoardPermission,
    val itemCount: Int,
    val children: List<TreeNode>,
    val refs: List<TreeRef>,
    val truncated: Boolean,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "id" to id, "title" to title, "path" to path, "permission" to permission, "itemCount" to itemCount, "children" to children,
        "refs" to refs, "truncated" to truncated,
    )
}

/** One card in `ls` order (columns followed by their cards). */
data class ItemSummary(
    val id: String,
    val kind: ItemKind,
    val title: String,
    val color: ItemColor?,
    val x: Double,
    val y: Double,
    val w: Double,
    val h: Double?,
    val outConnections: Int,
    val inConnections: Int,
    val columnId: String?,
    val columnTitle: String?,
    val children: List<String>?,
    val url: String?,
    val linkedBoardId: String?,
    val linkedItemId: String?,
    val updatedBy: String,
    val updatedAt: Double,
    /** Ref cards only: `true` when the target board or card was deleted. Null (omitted) otherwise. */
    val targetDeleted: Boolean? = null,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "id" to id, "kind" to kind, "title" to title, "color" to color, "x" to x, "y" to y, "w" to w, "h" to h,
        "outConnections" to outConnections, "inConnections" to inConnections, "columnId" to columnId, "columnTitle" to columnTitle,
        "children" to children, "url" to url, "linkedBoardId" to linkedBoardId, "linkedItemId" to linkedItemId,
        "updatedBy" to updatedBy, "updatedAt" to updatedAt, "targetDeleted" to targetDeleted,
    )
}

data class ItemDetail(
    val item: Item,
    val title: String,
    val boardPath: String,
    val boardTitle: String,
    val columnId: String?,
    val columnTitle: String?,
    val neighbors: List<NeighborHit>,
    val asset: Asset?,
    val deepLink: String,
    val wikiIssues: List<WikiLinkIssue>?,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "item" to item, "title" to title, "boardPath" to boardPath, "boardTitle" to boardTitle, "columnId" to columnId,
        "columnTitle" to columnTitle, "neighbors" to neighbors, "asset" to asset, "deepLink" to deepLink, "wikiIssues" to wikiIssues,
    )
}

data class Backlink(
    val kind: LinkKind,
    val sourceBoardId: String,
    val sourceBoardPath: String,
    val sourceItemId: String?,
    val sourceTitle: String,
    val snippet: String?,
    val targetBoardId: String,
    val targetItemId: String?,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "kind" to kind, "sourceBoardId" to sourceBoardId, "sourceBoardPath" to sourceBoardPath, "sourceItemId" to sourceItemId,
        "sourceTitle" to sourceTitle, "snippet" to snippet, "targetBoardId" to targetBoardId, "targetItemId" to targetItemId,
    )
}

/** Data for the board info panel. */
data class BoardInfo(
    val board: Board,
    val path: String,
    val deepLink: String,
    val itemCount: Int,
    val children: List<Board>,
    /** Links into the board or its cards from other boards. */
    val backlinks: List<Backlink>,
    /** "Enlaza a": distinct ref/wiki targets of this board's cards outside the board. */
    val linksTo: List<GraphNode>,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "board" to board, "path" to path, "deepLink" to deepLink, "itemCount" to itemCount, "children" to children,
        "backlinks" to backlinks, "linksTo" to linksTo,
    )
}

/** In-memory snapshot of the navigation graph. */
internal class GraphIndex {
    data class Edge(val to: EntityRef, val kind: GraphEdgeKind, val label: String?)

    val nodes = LinkedHashMap<EntityRef, GraphNode>()
    val out = HashMap<EntityRef, MutableList<Edge>>()
    val incoming = HashMap<EntityRef, MutableList<Edge>>()

    fun add(from: EntityRef, to: EntityRef, kind: GraphEdgeKind, label: String? = null) {
        if (from !in nodes || to !in nodes || from == to) return
        out.getOrPut(from) { ArrayList() }.add(Edge(to, kind, label))
        incoming.getOrPut(to) { ArrayList() }.add(Edge(from, kind, label))
    }

    fun edges(n: EntityRef, dir: TraversalDirection): List<Pair<Edge, TraversalDirection>> {
        val r = ArrayList<Pair<Edge, TraversalDirection>>()
        if (dir != TraversalDirection.IN) out[n]?.mapTo(r) { Pair(it, TraversalDirection.OUT) }
        if (dir != TraversalDirection.OUT) incoming[n]?.mapTo(r) { Pair(it, TraversalDirection.IN) }
        return r
    }
}

internal fun LienzoStore.graphIndex(): GraphIndex = read {
    val g = GraphIndex()
    val list = boardList()
    val paths = HashMap<String, String>()
    for (e in list) {
        paths[e.board.id] = e.path
        g.nodes[EntityRef(EntityType.BOARD, e.board.id)] = GraphNode(EntityType.BOARD, e.board.id, e.board.id, e.board.title, null, e.path)
    }
    val items = allItems().filter { it.boardId in paths }
    val byId = items.associateBy { it.id }
    for (i in items) {
        g.nodes[EntityRef(EntityType.ITEM, i.id)] = GraphNode(EntityType.ITEM, i.id, i.boardId, displayTitle(i), i.kind, paths[i.boardId] ?: "/")
    }
    for (e in list) {
        e.board.parentId?.let { p -> g.add(EntityRef(EntityType.BOARD, p), EntityRef(EntityType.BOARD, e.board.id), GraphEdgeKind.CHILD) }
    }
    for (i in items) {
        val me = EntityRef(EntityType.ITEM, i.id)
        g.add(EntityRef(EntityType.BOARD, i.boardId), me, GraphEdgeKind.CONTAINS)
        i.parentItemId?.let { p -> if (p in byId) g.add(EntityRef(EntityType.ITEM, p), me, GraphEdgeKind.CONTAINS) }
        when (i.kind) {
            ItemKind.BOARD -> i.content.linkedBoardId?.let { b -> g.add(me, EntityRef(EntityType.BOARD, b), GraphEdgeKind.CHILD) }
            ItemKind.REF -> {
                val t = i.content.linkedItemId
                if (t != null && t in byId) g.add(me, EntityRef(EntityType.ITEM, t), GraphEdgeKind.REF)
                else i.content.linkedBoardId?.let { b -> g.add(me, EntityRef(EntityType.BOARD, b), GraphEdgeKind.REF) }
            }
            else -> {}
        }
    }
    for (row in db.query("SELECT source_item_id, target_board_id, target_item_id FROM links WHERE kind = 'wiki'")) {
        val s = row.string("source_item_id") ?: continue
        val tb = row.string("target_board_id") ?: continue
        val target = row.string("target_item_id")?.let { EntityRef(EntityType.ITEM, it) } ?: EntityRef(EntityType.BOARD, tb)
        g.add(EntityRef(EntityType.ITEM, s), target, GraphEdgeKind.WIKI)
    }
    for (row in db.query("SELECT from_id, to_id, label FROM connections WHERE deleted = 0")) {
        val f = row.string("from_id") ?: continue
        val t = row.string("to_id") ?: continue
        g.add(EntityRef(EntityType.ITEM, f), EntityRef(EntityType.ITEM, t), GraphEdgeKind.CONNECTION, row.string("label"))
    }
    g
}

private fun entityRef(r: ResolvedRef): EntityRef = when (r) {
    is ResolvedRef.BoardRef -> EntityRef(EntityType.BOARD, r.board.id)
    is ResolvedRef.ItemRef -> EntityRef(EntityType.ITEM, r.item.id)
    is ResolvedRef.ConnectionRef -> EntityRef(EntityType.ITEM, r.connection.fromId)
    ResolvedRef.Root -> throw LienzoException.invalid("'/' is not a graph node")
}

// MARK: - tree

/** Board hierarchy from `rootBoardId` (null = all roots) down to `depth` levels (null = unlimited). */
fun LienzoStore.tree(rootBoardId: String? = null, depth: Int? = null): List<TreeNode> = read {
    val list = boardList()
    val byParent = HashMap<String, MutableList<BoardListEntry>>()
    val roots = ArrayList<BoardListEntry>()
    for (e in list) {
        if (e.depth == 0) roots.add(e) else e.board.parentId?.let { byParent.getOrPut(it) { ArrayList() }.add(e) }
    }
    val paths = list.associate { it.board.id to it.path }
    val refsByBoard = HashMap<String, MutableList<TreeRef>>()
    for (row in db.query("SELECT $ITEM_COLUMNS FROM items WHERE deleted = 0 AND kind = 'ref' ORDER BY y, x")) {
        val i = itemFromRow(row)
        val t = i.content.linkedBoardId ?: continue
        val tp = paths[t] ?: continue
        var title = targetTitle(t, i.content.linkedItemId)
        var targetPath = tp
        if (i.content.linkedItemId != null) {
            targetPath += "#$title"
            title = displayTitle(i)
        }
        refsByBoard.getOrPut(i.boardId) { ArrayList() }.add(TreeRef(i.id, t, i.content.linkedItemId, title, targetPath))
    }
    fun build(e: BoardListEntry, level: Int): TreeNode {
        val kids = byParent[e.board.id] ?: emptyList<BoardListEntry>()
        val cut = depth?.let { level >= it } ?: false
        return TreeNode(
            e.board.id, e.board.title, e.path, e.board.permission, e.itemCount,
            if (cut) emptyList() else kids.map { build(it, level + 1) }, refsByBoard[e.board.id] ?: emptyList(), cut && kids.isNotEmpty(),
        )
    }
    if (rootBoardId != null) {
        val e = list.firstOrNull { it.board.id == rootBoardId } ?: throw LienzoException.notFound("board", rootBoardId)
        listOf(build(e, 0))
    } else roots.map { build(it, 0) }
}

// MARK: - ls / cat

fun LienzoStore.list(boardId: String): List<ItemSummary> = read {
    requireBoard(boardId)
    val items = items(boardId)
    val conns = connections(boardId)
    val outC = HashMap<String, Int>()
    val inC = HashMap<String, Int>()
    for (c in conns) {
        outC[c.fromId] = (outC[c.fromId] ?: 0) + 1
        inC[c.toId] = (inC[c.toId] ?: 0) + 1
    }
    val byId = items.associateBy { it.id }
    val children = HashMap<String, MutableList<Item>>()
    for (i in items) i.parentItemId?.let { p -> if (p in byId) children.getOrPut(p) { ArrayList() }.add(i) }
    for (k in children.keys) children[k] = children.getValue(k).sortedBy { it.sortIndex }.toMutableList()
    val ordered = ArrayList<Item>()
    val top = items.filter { it.parentItemId == null || byId[it.parentItemId] == null }.sortedWith(compareBy<Item> { it.y }.thenBy { it.x })
    for (i in top) {
        ordered.add(i)
        if (i.kind == ItemKind.COLUMN) ordered += children[i.id] ?: emptyList<Item>()
    }
    ordered.map { i ->
        val col = i.parentItemId?.let { byId[it] }
        ItemSummary(
            i.id, i.kind, displayTitle(i), i.color, i.x, i.y, i.w, i.h, outC[i.id] ?: 0, inC[i.id] ?: 0, col?.id, col?.content?.title,
            if (i.kind == ItemKind.COLUMN) (children[i.id] ?: emptyList<Item>()).map { it.id } else null,
            i.content.url, i.content.linkedBoardId, i.content.linkedItemId, i.updatedBy, i.updatedAt,
            if (refTargetDeleted(i)) true else null,
        )
    }
}

fun LienzoStore.detail(itemId: String): ItemDetail {
    val item = requireItem(itemId)
    val board = requireBoard(item.boardId)
    val col = item.parentItemId?.let { item(it) }
    val hits = neighbors(ResolvedRef.ItemRef(item), 1, TraversalDirection.BOTH)
        .filter { !(it.node.entity == EntityType.BOARD && it.node.id == item.boardId && it.via == GraphEdgeKind.CONTAINS) }
    val asset = item.content.assetId?.let { asset(it) }
    val issues = wikiLinkIssues(item)
    return ItemDetail(
        item, displayTitle(item), path(board.id), board.title, col?.id, col?.content?.title, hits, asset, item.deepLink,
        issues.ifEmpty { null },
    )
}

// MARK: - neighbors / path

/** Breadth-first neighbors up to `depth` hops (each node reported once, at its first depth). */
fun LienzoStore.neighbors(start: ResolvedRef, depth: Int = 1, direction: TraversalDirection = TraversalDirection.BOTH): List<NeighborHit> {
    val g = graphIndex()
    val origin = entityRef(start)
    if (origin !in g.nodes) throw LienzoException.notFound("node", origin.id)
    val visited = hashSetOf(origin)
    var frontier = listOf(origin)
    val hits = ArrayList<NeighborHit>()
    for (level in 1..maxOf(1, depth)) {
        val next = ArrayList<EntityRef>()
        for (n in frontier) {
            for ((edge, dir) in g.edges(n, direction)) {
                if (!visited.add(edge.to)) continue
                next.add(edge.to)
                hits.add(NeighborHit(g.nodes.getValue(edge.to), level, edge.kind, dir, n, edge.label))
            }
        }
        if (next.isEmpty()) break
        frontier = next
    }
    return hits
}

/** Shortest path (BFS; undirected unless `directed`). */
fun LienzoStore.shortestPath(from: ResolvedRef, to: ResolvedRef, directed: Boolean = false): List<PathStep> {
    val g = graphIndex()
    val a = entityRef(from)
    val b = entityRef(to)
    val startNode = g.nodes[a] ?: throw LienzoException.notFound("node", a.id)
    if (b !in g.nodes) throw LienzoException.notFound("node", b.id)
    if (a == b) return listOf(PathStep(startNode, null, null, null))
    val prev = HashMap<EntityRef, Triple<EntityRef, GraphIndex.Edge, TraversalDirection>>()
    val visited = hashSetOf(a)
    val queue = arrayListOf(a)
    var head = 0
    outer@ while (head < queue.size) {
        val n = queue[head++]
        for ((edge, dir) in g.edges(n, if (directed) TraversalDirection.OUT else TraversalDirection.BOTH)) {
            if (!visited.add(edge.to)) continue
            prev[edge.to] = Triple(n, edge, dir)
            if (edge.to == b) break@outer
            queue.add(edge.to)
        }
    }
    if (b !in prev) {
        throw LienzoException(LienzoErrorCode.NOT_FOUND, "no path from ${a.id} to ${b.id}", hint = if (directed) "try an undirected search" else null)
    }
    val steps = ArrayList<PathStep>()
    var cur = b
    while (true) {
        val (p, edge, dir) = prev[cur] ?: break
        steps.add(PathStep(g.nodes.getValue(cur), edge.kind, dir, edge.label))
        cur = p
    }
    steps.add(PathStep(startNode, null, null, null))
    return steps.reversed()
}

// MARK: - backlinks

/** Incoming ref/wiki/child links to a board itself, or ref/wiki/connection links to a card (live sources only). */
fun LienzoStore.backlinks(target: ResolvedRef): List<Backlink> = read {
    val links = when (target) {
        is ResolvedRef.BoardRef -> incomingLinksToBoard(target.board.id).filter { it.kind != LinkKind.CONNECTION }
        is ResolvedRef.ItemRef -> incomingLinksToItem(target.item.id)
        is ResolvedRef.ConnectionRef -> incomingLinksToItem(target.connection.toId)
        ResolvedRef.Root -> throw LienzoException.invalid("'/' has no backlinks")
    }
    links.mapNotNull { backlink(it) }
}

internal fun LienzoStore.backlink(l: Link): Backlink? {
    if (board(l.sourceBoardId) == null) return null
    var title = board(l.sourceBoardId)?.title ?: l.sourceBoardId
    var snippet: String? = null
    val sid = l.sourceItemId
    if (sid != null) {
        val src = item(sid) ?: return null
        title = displayTitle(src)
        snippet = when (l.kind) {
            LinkKind.WIKI -> {
                val text = src.content.text ?: ""
                text.splitLines(omittingEmpty = true).firstOrNull { it.contains("[[") || it.contains("lienzo://") }?.let { MarkdownText.snippet(it) }
            }
            LinkKind.CONNECTION -> connectionsOf(sid).firstOrNull { it.fromId == sid && it.toId == l.targetItemId }?.label
            LinkKind.REF -> "↗ $title"
            LinkKind.CHILD -> null
        }
    }
    return Backlink(l.kind, l.sourceBoardId, path(l.sourceBoardId), l.sourceItemId, title, snippet, l.targetBoardId, l.targetItemId)
}

// MARK: - board info

fun LienzoStore.boardInfo(boardId: String): BoardInfo = read {
    val b = requireBoard(boardId)
    val incoming = incomingLinksToBoard(boardId, includeItems = true).filter { it.kind != LinkKind.CONNECTION && it.sourceBoardId != boardId }
    val back = incoming.mapNotNull { backlink(it) }
    val targets = ArrayList<GraphNode>()
    val seen = HashSet<String>()
    for (l in outgoingLinksFromBoard(boardId)) {
        if (l.kind != LinkKind.REF && l.kind != LinkKind.WIKI) continue
        if (l.targetBoardId == boardId && l.targetItemId == null) continue
        val key = l.targetBoardId + "#" + (l.targetItemId ?: "")
        if (key in seen) continue
        val tb = board(l.targetBoardId) ?: continue
        seen.add(key)
        val ti = l.targetItemId?.let { item(it) }
        if (ti != null) {
            targets.add(GraphNode(EntityType.ITEM, ti.id, ti.boardId, displayTitle(ti), ti.kind, path(ti.boardId)))
        } else {
            targets.add(GraphNode(EntityType.BOARD, tb.id, tb.id, tb.title, null, path(tb.id)))
        }
    }
    BoardInfo(b, path(boardId), b.deepLink, itemCount(boardId), children(boardId), back, targets)
}
