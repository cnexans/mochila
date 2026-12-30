package dev.lienzo.core

/** One row of [LienzoStore.folderList] (tree order: parents first, siblings by title). Twin of `FolderListEntry`. */
data class FolderListEntry(
    val folder: Folder,
    /** Folder path, e.g. `/Investigación/Papers` (folder titles; a namespace of its own, not a board path). */
    val path: String,
    /** 0 for folders at the library root. */
    val depth: Int,
    /** Live folders directly inside. */
    val folderCount: Int,
    /** Live boards directly inside. */
    val boardCount: Int,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "folder" to folder, "path" to path, "depth" to depth, "folderCount" to folderCount, "boardCount" to boardCount,
    )
}

/** Result of [Writer.deleteFolder]: every entity the delete soft-deleted. Twin of `FolderDeletion`. */
data class FolderDeletion(
    val folders: MutableList<String> = ArrayList(),
    val boards: MutableList<String> = ArrayList(),
    val items: MutableList<String> = ArrayList(),
    val connections: MutableList<String> = ArrayList(),
) : JsonEncodable {
    override fun toJson() = jsonObject("folders" to folders, "boards" to boards, "items" to items, "connections" to connections)
}

/** Where [Writer.moveBoard] (with a destination) puts a board. Twin of `BoardDestination`. */
sealed class BoardDestination {
    /** Top level of the library, outside any folder. */
    object Root : BoardDestination()

    /** Top level inside a folder (no board card anywhere). */
    data class InFolder(val folderId: String) : BoardDestination()

    /** Inside a board: its board card goes on that board's canvas. */
    data class InBoard(val boardId: String) : BoardDestination()
}

// MARK: - Folders (reads)

/** Folder by exact id (null if missing; deleted folders only when [includeDeleted]). */
fun LienzoStore.folder(id: String, includeDeleted: Boolean = false): Folder? =
    db.queryOne("SELECT $FOLDER_COLUMNS FROM folders WHERE id = ?" + (if (includeDeleted) "" else " AND deleted = 0"), id)?.let(::folderFromRow)

/** Folder by id or throws `not_found`. */
fun LienzoStore.requireFolder(id: String): Folder = folder(id) ?: throw LienzoException.notFound("folder", id)

/** All live folders ordered by title. */
fun LienzoStore.folders(): List<Folder> =
    db.query("SELECT $FOLDER_COLUMNS FROM folders WHERE deleted = 0 ORDER BY title COLLATE NOCASE, created_at").map(::folderFromRow)

/** Live folders directly inside [folderId] (null = the library root), by title. */
fun LienzoStore.childFolders(folderId: String?): List<Folder> {
    val all = folders()
    val live = all.mapTo(HashSet()) { it.id }
    return all.filter { f ->
        val p = f.parentId
        if (p == null || p !in live) folderId == null else p == folderId
    }
}

/** Ids of all live folders inside [folderId] (children, grandchildren, …). */
fun LienzoStore.folderDescendantIds(folderId: String): List<String> {
    val result = ArrayList<String>()
    val queue = ArrayDeque(listOf(folderId))
    val seen = hashSetOf(folderId)
    while (queue.isNotEmpty()) {
        val id = queue.removeFirst()
        for (row in db.query("SELECT id FROM folders WHERE parent_id = ? AND deleted = 0 ORDER BY title COLLATE NOCASE, created_at", id)) {
            val c = row.string("id") ?: continue
            if (!seen.add(c)) continue
            result.add(c); queue.add(c)
        }
    }
    return result
}

/** Folders from the root down to the folder's parent. */
fun LienzoStore.folderAncestors(folderId: String): List<Folder> {
    val chain = ArrayList<Folder>()
    val seen = hashSetOf(folderId)
    var current = folder(folderId, includeDeleted = true)?.parentId
    while (current != null && seen.add(current)) {
        val f = folder(current, includeDeleted = true) ?: break
        chain.add(0, f)
        current = f.parentId
    }
    return chain
}

/** Folder path like `/Investigación/Papers`. */
fun LienzoStore.folderPath(folderId: String): String {
    val f = folder(folderId, includeDeleted = true) ?: return "/"
    return "/" + (folderAncestors(folderId).map { it.title } + f.title).joinToString("/")
}

/**
 * The folder a board is shown in: its `folderId` when it has no parent board and that folder is live; else null (the
 * root, or inside its parent board).
 */
fun LienzoStore.folderOfBoard(board: Board): String? {
    val f = board.folderId
    if (board.parentId != null || f == null || folder(f) == null) return null
    return f
}

/** Live top-level boards directly inside [folderId] (null = the library root), by title. */
fun LienzoStore.boardsInFolder(folderId: String?): List<Board> {
    val live = folders().mapTo(HashSet()) { it.id }
    return rootBoards().filter { b ->
        val f = b.folderId
        if (f == null || f !in live) folderId == null else f == folderId
    }
}

/** All live folders in tree order (parents before children, siblings by title) with counts. */
fun LienzoStore.folderList(): List<FolderListEntry> {
    val all = folders()
    val live = all.mapTo(HashSet()) { it.id }
    val byParent = HashMap<String?, MutableList<Folder>>()
    for (f in all) byParent.getOrPut(f.parentId?.takeIf { it in live }) { ArrayList() }.add(f)
    val boardCounts = HashMap<String, Int>()
    for (b in rootBoards()) {
        val f = b.folderId ?: continue
        if (f in live) boardCounts[f] = (boardCounts[f] ?: 0) + 1
    }
    val result = ArrayList<FolderListEntry>()
    val visited = HashSet<String>()
    fun visit(parent: String?, depth: Int, prefix: String) {
        for (f in byParent[parent] ?: emptyList<Folder>()) {
            if (!visited.add(f.id)) continue
            val path = prefix + "/" + f.title
            result.add(FolderListEntry(f, path, depth, byParent[f.id]?.size ?: 0, boardCounts[f.id] ?: 0))
            visit(f.id, depth + 1, path)
        }
    }
    visit(null, 0, "")
    return result
}

// MARK: - Folders (addressing)

/**
 * Resolves a folder: exact id, folder path (`/A/B`, titles case-insensitive), unique id prefix (≥ 4 chars) or unique
 * title. `/` is the root, not a folder (`invalid`; see [resolveFolderParent]).
 */
fun LienzoStore.resolveFolder(ref: String): Folder {
    val s = ref.trimSwiftWhitespace()
    if (s.isEmpty()) throw LienzoException.invalid("empty folder reference")
    if (s == "/") throw LienzoException.invalid("'/' is not a folder", hint = "use a folder path such as /Title")
    if (s.startsWith("/")) {
        var parent: String? = null
        var found: Folder? = null
        for (part in s.split('/').filter { it.isNotEmpty() }) {
            val key = titleKey(part)
            val matches = childFolders(parent).filter { titleKey(it.title) == key }
            if (matches.size > 1) {
                throw LienzoException(
                    LienzoErrorCode.AMBIGUOUS, "folder path '$s' matches ${matches.size} folders",
                    hint = "use the folder id", candidates = matches.map(::folderCandidate),
                )
            }
            val m = matches.firstOrNull()
                ?: throw LienzoException.notFound("folder path", s, hint = "use `lienzo folders` to see folder paths")
            found = m; parent = m.id
        }
        return found ?: throw LienzoException.notFound("folder path", s)
    }
    folder(s)?.let { return it }
    if (IdGenerator.isPrefix(s)) {
        val matches = db.query("SELECT $FOLDER_COLUMNS FROM folders WHERE deleted = 0 AND id LIKE ? ORDER BY id LIMIT 20", "$s%")
            .map(::folderFromRow)
        if (matches.size == 1) return matches[0]
        if (matches.size > 1) {
            throw LienzoException(
                LienzoErrorCode.AMBIGUOUS, "id prefix '$s' matches ${matches.size} folders",
                hint = "use more characters of the id", candidates = matches.map(::folderCandidate),
            )
        }
    }
    val key = titleKey(s)
    val titled = folders().filter { titleKey(it.title) == key }
    if (titled.size == 1) return titled[0]
    if (titled.size > 1) {
        throw LienzoException(
            LienzoErrorCode.AMBIGUOUS, "folder title '$s' matches ${titled.size} folders",
            hint = "use the folder path or id", candidates = titled.map(::folderCandidate),
        )
    }
    throw LienzoException.notFound("folder", s, hint = "use a folder path (/A/B), an id or id prefix, or a folder title")
}

/** Resolves a folder parent: null, empty or `/` -> null (the root); otherwise a folder. */
fun LienzoStore.resolveFolderParent(ref: String?): Folder? {
    if (ref == null) return null
    val t = ref.trimSwiftWhitespace()
    if (t.isEmpty() || t == "/") return null
    return resolveFolder(ref)
}

internal fun LienzoStore.folderCandidate(f: Folder) = Candidate(f.id, "folder", f.title, folderPath(f.id))

// MARK: - Folders (writes)

/** Folder titles follow the board rules: trimmed, non-empty, single line, no `/` (`invalid`). */
internal fun validateFolderTitle(raw: String): String {
    val t = raw.trimSwiftWhitespaceAndNewlines()
    if (t.isEmpty()) throw LienzoException.invalid("folder title cannot be empty")
    if (t.contains('/')) throw LienzoException.invalid("folder titles cannot contain '/' (it separates path components)")
    if (containsLineBreak(t)) throw LienzoException.invalid("folder titles must be a single line")
    return t
}

/** Creates a folder at the root or inside [parentId] (a live folder). Title rules: [validateFolderTitle]. */
fun Writer.createFolder(title: String, parentId: String? = null): Folder {
    val t = validateFolderTitle(title)
    if (parentId != null) store.requireFolder(parentId)
    return commit(Folder(title = t, parentId = parentId, updatedBy = actor), null)
}

/** Renames a folder. Folders are not part of any path or link, so nothing else changes. */
fun Writer.renameFolder(id: String, title: String): Folder {
    val before = store.requireFolder(id)
    return commit(before.copy(title = validateFolderTitle(title)), before)
}

/**
 * Moves a folder into another folder (null = the root). Throws `cycle` when the target is the folder or a folder
 * inside it.
 */
fun Writer.moveFolder(id: String, parentId: String?): Folder {
    val before = store.requireFolder(id)
    if (parentId != null) {
        val target = store.requireFolder(parentId)
        val inside = store.folderDescendantIds(id)
        if (parentId == id || parentId in inside) {
            throw LienzoException(
                LienzoErrorCode.CYCLE, "cannot move folder '${before.title}' into '${target.title}': it would be inside itself",
                hint = "choose a folder outside the folder being moved",
            )
        }
    }
    return commit(before.copy(parentId = parentId), before)
}

/**
 * Soft-deletes a folder, the folders inside it and every board in them (each as [deleteBoard]: sub-boards, cards,
 * connections). One write, so one undo and one trash entry bring everything back. Agents follow the permission of
 * each board inside (a read-only board makes the whole delete fail with `readonly`).
 */
fun Writer.deleteFolder(id: String): FolderDeletion {
    val root = store.requireFolder(id)
    val folderIds = listOf(root.id) + store.folderDescendantIds(root.id)
    val result = FolderDeletion()
    for (folderId in folderIds) {
        for (board in store.boardsInFolder(folderId)) {
            if (store.board(board.id) == null) continue
            val r = deleteBoard(board.id)
            result.boards += r.boards; result.items += r.items; result.connections += r.connections
        }
    }
    // Deepest first, so children are gone before their parents.
    for (folderId in folderIds.reversed()) {
        val f = store.folder(folderId) ?: continue
        commit(f.copy(deleted = true), f)
        result.folders.add(f.id)
    }
    return result
}

/**
 * Moves a board to the root, into a folder or into a board. Into a board this is [moveBoard] with a parent (cycle
 * check, board card on the new parent, wiki links kept). To the root or a folder the board becomes top-level: its
 * board card leaves the old parent, and the wiki links its new path breaks are rewritten; between folders and the root
 * nothing but the folder changes (folders are not part of board paths).
 */
fun Writer.moveBoard(id: String, destination: BoardDestination, placement: Placement = Placement.Auto): Board = when (destination) {
    is BoardDestination.InBoard -> moveBoard(id, destination.boardId, placement)
    BoardDestination.Root, is BoardDestination.InFolder -> {
        val folderId = (destination as? BoardDestination.InFolder)?.let { store.requireFolder(it.folderId).id }
        val held = wikiTargetsOfBoardMove(id)
        keepingWikiLinks(held.first, held.second) { reparentBoard(id, null, Some(folderId), placement) }
    }
}
