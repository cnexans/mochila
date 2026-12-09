package dev.lienzo.app

import dev.lienzo.core.BoardListEntry

/**
 * `[[` autocomplete in the note editor (docs/SPEC.md: `[[Board title]]` / `[[Board title#Card]]`).
 * Pure text logic, unit-tested on the JVM.
 */
object WikiAutocomplete {
    /** An open `[[query` before the cursor: `start` is the index of `[[`. */
    data class Query(val start: Int, val text: String)

    /** The `[[…` being typed at `cursor`, if any (no `]]`, newline or second `[[` after it). */
    fun query(text: String, cursor: Int): Query? {
        if (cursor < 2 || cursor > text.length) return null
        val before = text.substring(0, cursor)
        val open = before.lastIndexOf("[[")
        if (open < 0) return null
        val typed = before.substring(open + 2)
        if (typed.contains("]]") || typed.contains('\n') || typed.contains("[[") || typed.length > 80) return null
        return Query(open, typed)
    }

    /** Boards matching the query: exact, prefix, word-prefix, substring, then path matches (ties keep tree order). */
    fun suggestions(boards: List<BoardListEntry>, query: String, excludeBoardId: String? = null, limit: Int = 6): List<BoardListEntry> {
        val q = query.substringBefore('#').trim().lowercase()
        val candidates = boards.filter { it.board.id != excludeBoardId }
        if (q.isEmpty()) return candidates.take(limit)
        fun score(e: BoardListEntry): Int? {
            val t = e.board.title.lowercase()
            return when {
                t == q -> 0
                t.startsWith(q) -> 1
                t.split(' ', '-', '_').any { it.startsWith(q) } -> 2
                t.contains(q) -> 3
                e.path.lowercase().contains(q) -> 4
                else -> null
            }
        }
        return candidates.mapNotNull { e -> score(e)?.let { e to it } }
            .sortedBy { it.second }
            .map { it.first }
            .take(limit)
    }

    /** Text written inside `[[…]]` for a board: its title when unique (case-insensitive), else its path. */
    fun linkTarget(entry: BoardListEntry, boards: List<BoardListEntry>): String {
        val key = entry.board.title.lowercase()
        val unique = boards.count { it.board.title.lowercase() == key } == 1
        return if (unique && !entry.board.title.startsWith("/")) entry.board.title else entry.path
    }

    /** Replaces `[[query` (and an already typed `]]` right after the cursor) with `[[target]]`; returns text + new cursor. */
    fun complete(text: String, cursor: Int, query: Query, target: String): Pair<String, Int> {
        var end = cursor
        if (text.startsWith("]]", end)) end += 2
        val link = "[[$target]]"
        val result = text.substring(0, query.start) + link + text.substring(end)
        return result to (query.start + link.length)
    }
}
