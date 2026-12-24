// Port of LienzoCore `Writer+WikiRewrite.swift` / `WikiRewrite.kt`.
//
// Keeps `[[wiki links]]` working when the board or card they point at is renamed or moved. Reparenting a board
// changes the paths of the board and its descendants; moving a card to another board changes the board part of
// `[[Board#Card]]`.
//
// Renames rewrite the board / card part of every link that resolved to the renamed target before the rename
// and no longer does after it, in the same write (same batch, undone together). The new text is the first
// form that resolves back to the same target from the note's board: the original text, then the new title
// (or the new path when the link used a path), then the id (with the new title as alias when the link had
// none). The alias is kept.
import { MarkdownText } from './markdownText'
import type { WikiLink } from './markdownText'
import type { Item } from './models'
import { copyItem } from './models'
import type { WikiLinkResolution } from './store'
import { sameResolved } from './store'
import type { Writer } from './writer'

export interface HeldWikiLink {
  link: WikiLink
  boardId: string
  itemId: string | null
}

export interface HeldWikiNote {
  note: Item
  preferredBoardIds: Set<string>
  links: HeldWikiLink[]
}

type Resolved = Extract<WikiLinkResolution, { type: 'resolved' }>

/** Runs `body` (a rename / retitle) and then rewrites the links to `boardIds` / `itemIds` that stopped resolving. */
export function keepingWikiLinks<T>(w: Writer, boardIds: ReadonlySet<string>, itemIds: ReadonlySet<string>, body: () => T): T {
  const held = wikiLinksResolving(w, boardIds, itemIds)
  const result = body()
  for (const entry of held) rewriteWikiLinks(w, entry)
  return result
}

export function wikiLinksResolving(w: Writer, boardIds: ReadonlySet<string>, itemIds: ReadonlySet<string>): HeldWikiNote[] {
  if (boardIds.size === 0 && itemIds.size === 0) return []
  const store = w.store
  const boardList = [...boardIds].sort()
  const itemList = [...itemIds].sort()
  const conditions: string[] = []
  if (boardList.length > 0) conditions.push(`target_board_id IN (${boardList.map(() => '?').join(', ')})`)
  if (itemList.length > 0) conditions.push(`target_item_id IN (${itemList.map(() => '?').join(', ')})`)
  const rows = w.db.queryList(
    "SELECT DISTINCT source_item_id FROM links WHERE kind = 'wiki' AND source_item_id IS NOT NULL " +
      `AND (${conditions.join(' OR ')}) ORDER BY source_item_id`,
    [...boardList, ...itemList],
  )
  const result: HeldWikiNote[] = []
  for (const row of rows) {
    const noteId = row.string('source_item_id')
    if (noteId == null) continue
    const note = store.item(noteId)
    if (!note) continue
    const text = note.content.text
    if (note.kind !== 'note' || text == null) continue
    const preferred = store.currentWikiTargetBoards(note.id)
    const links: HeldWikiLink[] = []
    for (const wl of MarkdownText.wikiLinks(text)) {
      const r = store.resolveWikiLink(wl.board, wl.card, note.boardId, preferred)
      if (r.type !== 'resolved') continue
      if (boardIds.has(r.boardId) || (r.itemId != null && itemIds.has(r.itemId))) links.push({ link: wl, boardId: r.boardId, itemId: r.itemId })
    }
    if (links.length > 0) result.push({ note, preferredBoardIds: preferred, links })
  }
  return result
}

function rewriteWikiLinks(w: Writer, entry: HeldWikiNote): void {
  const store = w.store
  // The note itself may have been edited or deleted by the same operation: leave it alone then.
  const current = store.item(entry.note.id)
  if (!current) return
  const text = current.content.text
  if (text == null || text !== entry.note.content.text) return
  let out = ''
  let cursor = 0
  let changed = false
  for (const held of entry.links) {
    out += text.substring(cursor, held.link.start)
    cursor = held.link.end
    const original = text.substring(held.link.start, held.link.end)
    const target = targetAfter(w, held)
    let replacement: string | null = null
    if (target) {
      const still = store.resolveWikiLink(held.link.board, held.link.card, current.boardId, entry.preferredBoardIds)
      replacement = sameResolved(still, target) ? null : replacementLink(w, held, target, current.boardId, entry.preferredBoardIds)
    }
    if (replacement != null) {
      out += replacement
      changed = changed || replacement !== original
    } else {
      out += original
    }
  }
  out += text.substring(cursor)
  if (!changed) return
  const n = copyItem(current)
  n.content.text = out
  // Bookkeeping on behalf of the rename: notes on other boards follow even when they are read-only.
  w.maintenance(() => w.commitItem(n, current))
}

/**
 * Where a held link must point after the operation: the same board, or the same card on the board it is on now
 * (a card moved to another board takes its links with it). Null when the target is gone.
 */
function targetAfter(w: Writer, held: HeldWikiLink): Resolved | null {
  if (held.itemId != null) {
    const card = w.store.item(held.itemId)
    if (!card) return null
    return { type: 'resolved', boardId: card.boardId, itemId: card.id }
  }
  if (!w.store.board(held.boardId)) return null
  return { type: 'resolved', boardId: held.boardId, itemId: null }
}

function replacementLink(w: Writer, held: HeldWikiLink, target: Resolved, fromBoardId: string, preferred: ReadonlySet<string>): string | null {
  const store = w.store
  const board = store.board(target.boardId)
  if (!board) return null
  const boardForms = [held.link.board, held.link.board.startsWith('/') ? store.path(board.id) : board.title, board.id]
  let cardForms: Array<string | null> = [held.link.card]
  let cardTitle: string | null = null
  let cardId: string | null = null
  if (held.itemId != null) {
    const card = store.item(held.itemId)
    if (!card) return null
    cardTitle = store.displayTitle(card)
    cardId = card.id
    cardForms = [held.link.card, cardTitle, card.id]
  }
  const seen = new Set<string>()
  for (const b of boardForms) {
    for (const c of cardForms) {
      // An id reads badly in the note: without an alias of its own, the link shows the new title(s).
      let aliases: Array<string | null> = [held.link.alias]
      if (held.link.alias == null && (b === board.id || (c != null && c === cardId))) {
        aliases = [board.title + (cardTitle != null ? `#${cardTitle}` : ''), null]
      }
      for (const alias of aliases) {
        const text = wikiLinkText(b, c, alias)
        if (seen.has(text)) continue
        seen.add(text)
        // The text must parse back into the same parts (titles may contain `#`, `|` or `]]`).
        const parsed = MarkdownText.wikiLinks(text)
        if (parsed.length !== 1 || parsed[0].board !== b || (parsed[0].card ?? null) !== c || (parsed[0].alias ?? null) !== alias) continue
        const r = store.resolveWikiLink(b, c, fromBoardId, preferred)
        if (sameResolved(r, target)) return text
      }
    }
  }
  return null
}

export function wikiLinkText(board: string, card: string | null, alias: string | null): string {
  return '[[' + board + (card != null ? `#${card}` : '') + (alias != null ? `|${alias}` : '') + ']]'
}
