package dev.lienzo.core

/**
 * Keeps `[[wiki links]]` working when the board or card they point at is renamed or moved (port of LienzoCore's
 * `Writer+WikiRewrite.swift`). Reparenting a board changes the paths of the board and its descendants; moving
 * a card to another board changes the board part of `[[Board#Card]]`.
 *
 * Renames rewrite the board / card part of every link that resolved to the renamed target before the rename
 * and no longer does after it, in the same write (same batch, undone together). The new text is the first
 * form that resolves back to the same target from the note's board: the original text, then the new title
 * (or the new path when the link used a path), then the id (with the new title as alias when the link had
 * none). The alias is kept.
 */
internal class HeldWikiLink(val link: WikiLink, val boardId: String, val itemId: String?)

internal class HeldWikiNote(val note: Item, val preferredBoardIds: Set<String>, val links: List<HeldWikiLink>)

/** Runs [body] (a rename / retitle) and then rewrites the links to [boardIds] / [itemIds] that stopped resolving. */
internal fun <T> Writer.keepingWikiLinks(boardIds: Set<String>, itemIds: Set<String>, body: () -> T): T {
    val held = wikiLinksResolving(boardIds, itemIds)
    val result = body()
    for (entry in held) rewriteWikiLinks(entry)
    return result
}

internal fun Writer.wikiLinksResolving(boardIds: Set<String>, itemIds: Set<String>): List<HeldWikiNote> {
    if (boardIds.isEmpty() && itemIds.isEmpty()) return emptyList()
    val boardList = boardIds.sorted()
    val itemList = itemIds.sorted()
    val conditions = ArrayList<String>()
    if (boardList.isNotEmpty()) conditions.add("target_board_id IN (${boardList.joinToString(", ") { "?" }})")
    if (itemList.isNotEmpty()) conditions.add("target_item_id IN (${itemList.joinToString(", ") { "?" }})")
    val rows = db.queryList(
        "SELECT DISTINCT source_item_id FROM links WHERE kind = 'wiki' AND source_item_id IS NOT NULL " +
            "AND (${conditions.joinToString(" OR ")}) ORDER BY source_item_id",
        boardList + itemList,
    )
    val result = ArrayList<HeldWikiNote>()
    for (noteId in rows.mapNotNull { it.string("source_item_id") }) {
        val note = store.item(noteId) ?: continue
        val text = note.content.text
        if (note.kind != ItemKind.NOTE || text == null) continue
        val preferred = store.currentWikiTargetBoards(note.id)
        val links = ArrayList<HeldWikiLink>()
        for (w in MarkdownText.wikiLinks(text)) {
            val r = store.resolveWikiLink(w.board, w.card, note.boardId, preferred) as? WikiLinkResolution.Resolved ?: continue
            if (r.boardId in boardIds || (r.itemId != null && r.itemId in itemIds)) links.add(HeldWikiLink(w, r.boardId, r.itemId))
        }
        if (links.isNotEmpty()) result.add(HeldWikiNote(note, preferred, links))
    }
    return result
}

private fun Writer.rewriteWikiLinks(entry: HeldWikiNote) {
    // The note itself may have been edited or deleted by the same operation: leave it alone then.
    val current = store.item(entry.note.id) ?: return
    val text = current.content.text ?: return
    if (text != entry.note.content.text) return
    val out = StringBuilder()
    var cursor = 0
    var changed = false
    for (held in entry.links) {
        out.append(text, cursor, held.link.start)
        cursor = held.link.end
        val original = text.substring(held.link.start, held.link.end)
        val target = targetAfter(held)
        val replacement = if (target == null) null else {
            val still = store.resolveWikiLink(held.link.board, held.link.card, current.boardId, entry.preferredBoardIds)
            if (still == target) null else replacementLink(held, target, current.boardId, entry.preferredBoardIds)
        }
        if (replacement != null) {
            out.append(replacement)
            changed = changed || replacement != original
        } else {
            out.append(original)
        }
    }
    out.append(text, cursor, text.length)
    if (!changed) return
    val n = current.copy(content = current.content.copy(text = out.toString()))
    // Bookkeeping on behalf of the rename: notes on other boards follow even when they are read-only.
    maintenance { commit(n, current) }
}

/**
 * Where a held link must point after the operation: the same board, or the same card on the board it is on now
 * (a card moved to another board takes its links with it). Null when the target is gone.
 */
private fun Writer.targetAfter(held: HeldWikiLink): WikiLinkResolution.Resolved? {
    if (held.itemId != null) {
        val card = store.item(held.itemId) ?: return null
        return WikiLinkResolution.Resolved(card.boardId, card.id)
    }
    if (store.board(held.boardId) == null) return null
    return WikiLinkResolution.Resolved(held.boardId, null)
}

private fun Writer.replacementLink(held: HeldWikiLink, target: WikiLinkResolution.Resolved, fromBoardId: String, preferred: Set<String>): String? {
    val board = store.board(target.boardId) ?: return null
    val boardForms = listOf(held.link.board, if (held.link.board.startsWith("/")) store.path(board.id) else board.title, board.id)
    var cardForms: List<String?> = listOf(held.link.card)
    var cardTitle: String? = null
    var cardId: String? = null
    if (held.itemId != null) {
        val card = store.item(held.itemId) ?: return null
        cardTitle = store.displayTitle(card)
        cardId = card.id
        cardForms = listOf(held.link.card, cardTitle, card.id)
    }
    val seen = HashSet<String>()
    for (b in boardForms) {
        for (c in cardForms) {
            // An id reads badly in the note: without an alias of its own, the link shows the new title(s).
            var aliases: List<String?> = listOf(held.link.alias)
            if (held.link.alias == null && (b == board.id || (c != null && c == cardId))) {
                aliases = listOf(board.title + (cardTitle?.let { "#$it" } ?: ""), null)
            }
            for (alias in aliases) {
                val text = wikiLinkText(b, c, alias)
                if (!seen.add(text)) continue
                // The text must parse back into the same parts (titles may contain `#`, `|` or `]]`).
                val parsed = MarkdownText.wikiLinks(text)
                if (parsed.size != 1 || parsed[0].board != b || parsed[0].card != c || parsed[0].alias != alias) continue
                val r = store.resolveWikiLink(b, c, fromBoardId, preferred)
                if (r == target) return text
            }
        }
    }
    return null
}

internal fun wikiLinkText(board: String, card: String?, alias: String?): String =
    "[[" + board + (card?.let { "#$it" } ?: "") + (alias?.let { "|$it" } ?: "") + "]]"
