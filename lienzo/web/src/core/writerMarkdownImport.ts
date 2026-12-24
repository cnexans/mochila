// Port of `Writer.importMarkdown` (the store half of LienzoCore `MarkdownImport.swift` / `MarkdownImport.kt`).
import { LienzoError } from './errors'
import { Geometry, Rect } from './geometry'
import { LayoutEngine, swiftRound } from './layout'
import type { LayoutNode } from './layout'
import type { MarkdownImportMode, MarkdownImportResult, OutlineNode } from './markdownImport'
import { MarkdownOutline, outlineNoteText } from './markdownImport'
import type { ItemColor } from './models'
import { estimatedHeight, makeItem } from './models'
import type { Writer } from './writer'
import { addItem, connect, createBoard, sanitizeBoardTitle } from './writerOps'

/** Imports Markdown as notes into `boardId`, or into a new board (titled from the first heading) under `parentId`. */
export function importMarkdown(
  w: Writer, markdown: string, boardId: string | null, title: string | null, parentId: string | null, mode: MarkdownImportMode,
): MarkdownImportResult {
  const store = w.store
  let target: string
  let created = false
  if (boardId != null) {
    target = store.requireBoard(boardId).id
  } else {
    const t = sanitizeBoardTitle(title ?? MarkdownOutline.title(markdown) ?? 'Importado')
    target = createBoard(w, t, parentId).board.id
    created = true
  }
  const existing = [...Geometry.frames(store.items(target)).values()]
  const box = Rect.boundingBox(existing)
  const ox = box ? box.x : 0
  const oy = box ? Rect.maxY(box) + 80 : 0
  const itemIds: string[] = []
  const connectionIds: string[] = []
  // Lay out first (sizes are estimated from the text) so every card is created in place.
  interface Pending { text: string; color: ItemColor | null; parent: number | null }
  const pending: Pending[] = []
  if (mode === 'notes') {
    for (const s of MarkdownOutline.sections(markdown)) pending.push({ text: s, color: null, parent: null })
  } else {
    const walk = (node: OutlineNode, parent: number | null, depth: number): void => {
      pending.push({ text: outlineNoteText(node), color: depth === 0 && node.isHeading ? 'yellow' : null, parent })
      const me = pending.length - 1
      for (const child of node.children) walk(child, me, depth + 1)
    }
    for (const root of MarkdownOutline.parse(markdown)) walk(root, null, 0)
  }
  if (pending.length === 0) throw LienzoError.invalid('nothing to import')
  const nodes: LayoutNode[] = pending.map((p, idx) => {
    const probe = makeItem({ boardId: target, kind: 'note', content: { text: p.text } })
    return { id: String(idx), w: probe.w, h: estimatedHeight(probe) }
  })
  const edges: [string, string][] = []
  pending.forEach((p, idx) => {
    if (p.parent != null) edges.push([String(p.parent), String(idx)])
  })
  const positions = mode === 'mindmap' ? LayoutEngine.tree(nodes, edges) : LayoutEngine.grid(nodes)
  const createdIds: string[] = []
  pending.forEach((p, idx) => {
    const pos = positions.get(String(idx)) ?? { x: 0, y: 0 }
    const it = addItem(w, target, {
      kind: 'note', content: { text: p.text }, color: p.color,
      placement: { type: 'at', x: swiftRound(ox + pos.x), y: swiftRound(oy + pos.y) },
    })
    createdIds.push(it.id)
    itemIds.push(it.id)
    if (p.parent != null) connectionIds.push(connect(w, createdIds[p.parent], it.id).id)
  })
  return { boardId: target, createdBoard: created, itemIds, connectionIds }
}
