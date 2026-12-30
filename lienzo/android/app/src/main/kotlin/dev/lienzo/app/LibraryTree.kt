package dev.lienzo.app

import dev.lienzo.core.BoardListEntry
import dev.lienzo.core.FolderListEntry

/**
 * One row of the board tree (docs/SPEC.md «Folders», «Apps»): folders and boards in one depth-first list. In every
 * container the folders come first, then the boards, each by title (the core's orders); a board in a board is a
 * sub-board under it.
 */
sealed class TreeRow {
    abstract val depth: Int

    /** Collapse key: a board id, or `folder:<id>` (folders and boards never share a key). */
    abstract val key: String
    abstract val id: String
    abstract val title: String
    abstract val hasChildren: Boolean

    data class FolderRow(val entry: FolderListEntry, override val depth: Int) : TreeRow() {
        override val key get() = folderKey(entry.folder.id)
        override val id get() = entry.folder.id
        override val title get() = entry.folder.title
        override val hasChildren get() = entry.folderCount + entry.boardCount > 0
    }

    data class BoardRow(val entry: BoardListEntry, override val depth: Int) : TreeRow() {
        override val key get() = entry.board.id
        override val id get() = entry.board.id
        override val title get() = entry.board.title
        override val hasChildren get() = entry.childCount > 0
    }

    companion object {
        fun folderKey(id: String) = "folder:$id"
    }
}

/** What «Mover a…» moves. */
sealed class MoveSubject {
    abstract val id: String
    abstract val title: String

    data class Board(override val id: String, override val title: String) : MoveSubject()
    data class Folder(override val id: String, override val title: String) : MoveSubject()
}

/** One destination of the «Mover a…» picker. [id] is null for the root («Biblioteca (raíz)»). */
data class MoveDestination(val kind: Kind, val id: String?, val title: String, val depth: Int, val enabled: Boolean) {
    enum class Kind { ROOT, FOLDER, BOARD }
}

/** What deleting a folder takes with it (the confirmation counts). */
data class FolderContents(val folders: Int, val boards: Int, val cards: Int)

/** Pure tree building for [BoardTree] and the «Mover a…» picker (JVM-tested in LibraryTreeTest). */
object LibraryTree {
    /** Folders and boards as one depth-first list (see [TreeRow]). */
    fun rows(boards: List<BoardListEntry>, folders: List<FolderListEntry>): List<TreeRow> {
        val live = folders.mapTo(HashSet()) { it.folder.id }
        val childFolders = LinkedHashMap<String?, MutableList<FolderListEntry>>()
        for (f in folders) childFolders.getOrPut(f.folder.parentId?.takeIf { it in live }) { ArrayList() }.add(f)
        // Board subtrees (a top-level board and its sub-boards) by the folder holding the top-level board.
        val subtrees = LinkedHashMap<String?, MutableList<MutableList<BoardListEntry>>>()
        var current: MutableList<BoardListEntry>? = null
        for (e in boards) {
            if (e.depth == 0 || current == null) {
                val folder = e.board.folderId?.takeIf { e.board.parentId == null && it in live }
                current = ArrayList<BoardListEntry>().also { subtrees.getOrPut(folder) { ArrayList() }.add(it) }
            }
            current.add(e)
        }
        val out = ArrayList<TreeRow>(boards.size + folders.size)
        val visited = HashSet<String>()
        fun emit(folderId: String?, depth: Int) {
            for (f in childFolders[folderId].orEmpty()) {
                if (!visited.add(f.folder.id)) continue
                out.add(TreeRow.FolderRow(f, depth))
                emit(f.folder.id, depth + 1)
            }
            for (tree in subtrees[folderId].orEmpty()) {
                val base = tree.first().depth
                for (e in tree) out.add(TreeRow.BoardRow(e, depth + e.depth - base))
            }
        }
        emit(null, 0)
        return out
    }

    /** Rows shown when the rows whose [TreeRow.key] is in [collapsed] hide what is inside them. */
    fun visible(rows: List<TreeRow>, collapsed: Set<String>): List<TreeRow> {
        val out = ArrayList<TreeRow>()
        var hideBelow: Int? = null
        for (r in rows) {
            val h = hideBelow
            if (h != null && r.depth > h) continue
            hideBelow = null
            out.add(r)
            if (r.key in collapsed) hideBelow = r.depth
        }
        return out
    }

    /** Folder path (`/A/B`) or board path of a row, for the filtered list. */
    fun path(row: TreeRow): String = when (row) {
        is TreeRow.FolderRow -> row.entry.path
        is TreeRow.BoardRow -> row.entry.path
    }

    /** Rows whose title or path contains [query] (case-insensitive), flat. */
    fun filter(rows: List<TreeRow>, query: String): List<TreeRow> {
        val q = query.trim().lowercase()
        if (q.isEmpty()) return rows
        return rows.filter { it.title.lowercase().contains(q) || path(it).lowercase().contains(q) }
    }

    /** Index range of the rows inside the row at [index] (those after it with a greater depth). */
    private fun inside(rows: List<TreeRow>, index: Int): IntRange {
        val depth = rows[index].depth
        var end = index + 1
        while (end < rows.size && rows[end].depth > depth) end++
        return (index + 1) until end
    }

    /**
     * Destinations of «Mover a…»: the root, then every folder and board as a tree. The item itself and what is inside
     * it are disabled (a cycle), and so are boards for a folder (a folder never goes inside a board).
     */
    fun destinations(rows: List<TreeRow>, subject: MoveSubject): List<MoveDestination> {
        val self = rows.indexOfFirst {
            when (subject) {
                is MoveSubject.Board -> it is TreeRow.BoardRow && it.id == subject.id
                is MoveSubject.Folder -> it is TreeRow.FolderRow && it.id == subject.id
            }
        }
        val blocked = if (self < 0) IntRange.EMPTY else self..inside(rows, self).last.coerceAtLeast(self)
        val out = ArrayList<MoveDestination>(rows.size + 1)
        out.add(MoveDestination(MoveDestination.Kind.ROOT, null, "Biblioteca (raíz)", 0, true))
        rows.forEachIndexed { i, r ->
            val enabled = i !in blocked && !(subject is MoveSubject.Folder && r is TreeRow.BoardRow)
            out.add(
                when (r) {
                    is TreeRow.FolderRow -> MoveDestination(MoveDestination.Kind.FOLDER, r.id, r.title, r.depth + 1, enabled)
                    is TreeRow.BoardRow -> MoveDestination(MoveDestination.Kind.BOARD, r.id, r.title, r.depth + 1, enabled)
                },
            )
        }
        return out
    }

    /** What deleting the folder [folderId] takes: it and the folders inside, their boards and sub-boards, their cards. */
    fun contents(rows: List<TreeRow>, folderId: String): FolderContents {
        val self = rows.indexOfFirst { it is TreeRow.FolderRow && it.id == folderId }
        if (self < 0) return FolderContents(0, 0, 0)
        var folders = 1
        var boards = 0
        var cards = 0
        for (i in inside(rows, self)) {
            when (val r = rows[i]) {
                is TreeRow.FolderRow -> folders++
                is TreeRow.BoardRow -> { boards++; cards += r.entry.itemCount }
            }
        }
        return FolderContents(folders, boards, cards)
    }

    /** Ids of the boards inside the folder [folderId] (any depth), e.g. to warn about synced ones. */
    fun boardIds(rows: List<TreeRow>, folderId: String): List<String> {
        val self = rows.indexOfFirst { it is TreeRow.FolderRow && it.id == folderId }
        if (self < 0) return emptyList()
        return inside(rows, self).mapNotNull { (rows[it] as? TreeRow.BoardRow)?.id }
    }
}
