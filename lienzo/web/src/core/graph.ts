// Port of LienzoCore `Graph.swift` / `Graph.kt`: navigation reads (tree, ls, detail, neighbors, paths, backlinks).
import { LienzoError } from './errors'
import { compareDouble } from './geometry'
import type { JsonObject } from './json'
import { MarkdownText } from './markdownText'
import type {
  Asset, Board, BoardPermission, EntityRef, EntityType, Item, ItemColor, ItemKind, Link, LinkKind,
} from './models'
import { DeepLink, assetToJson, boardToJson, itemToJson } from './models'
import type { BoardListEntry, LienzoStore, ResolvedRef, WikiLinkIssue } from './store'
import { ITEM_COLUMNS, itemFromRow, wikiLinkIssueToJson } from './store'
import { splitLines } from './swiftText'

export type GraphEdgeKind = 'child' | 'ref' | 'wiki' | 'connection' | 'contains'

export type TraversalDirection = 'in' | 'out' | 'both'
export function traversalDirectionFrom(raw: string | null | undefined): TraversalDirection | null {
  return raw === 'in' || raw === 'out' || raw === 'both' ? raw : null
}

export interface GraphNode {
  entity: EntityType
  id: string
  boardId: string
  title: string
  kind: ItemKind | null
  path: string
}

export function graphNodeToJson(n: GraphNode): JsonObject {
  const o: JsonObject = { entity: n.entity, id: n.id, boardId: n.boardId, title: n.title }
  if (n.kind != null) o.kind = n.kind
  o.path = n.path
  return o
}

export interface NeighborHit {
  node: GraphNode
  depth: number
  via: GraphEdgeKind
  direction: TraversalDirection
  from: EntityRef
  label: string | null
}

export function neighborHitToJson(h: NeighborHit): JsonObject {
  const o: JsonObject = {
    node: graphNodeToJson(h.node), depth: h.depth, via: h.via, direction: h.direction, from: { entity: h.from.entity, id: h.from.id },
  }
  if (h.label != null) o.label = h.label
  return o
}

export interface PathStep {
  node: GraphNode
  via: GraphEdgeKind | null
  direction: TraversalDirection | null
  label: string | null
}

export function pathStepToJson(s: PathStep): JsonObject {
  const o: JsonObject = { node: graphNodeToJson(s.node) }
  if (s.via != null) o.via = s.via
  if (s.direction != null) o.direction = s.direction
  if (s.label != null) o.label = s.label
  return o
}

export interface TreeRef {
  itemId: string
  targetBoardId: string
  targetItemId: string | null
  title: string
  targetPath: string
}

export function treeRefToJson(r: TreeRef): JsonObject {
  const o: JsonObject = { itemId: r.itemId, targetBoardId: r.targetBoardId }
  if (r.targetItemId != null) o.targetItemId = r.targetItemId
  o.title = r.title
  o.targetPath = r.targetPath
  return o
}

export interface TreeNode {
  id: string
  title: string
  path: string
  permission: BoardPermission
  itemCount: number
  children: TreeNode[]
  refs: TreeRef[]
  truncated: boolean
}

export function treeNodeToJson(n: TreeNode): JsonObject {
  return {
    id: n.id, title: n.title, path: n.path, permission: n.permission, itemCount: n.itemCount,
    children: n.children.map(treeNodeToJson), refs: n.refs.map(treeRefToJson), truncated: n.truncated,
  }
}

/** One card in `ls` order (columns followed by their cards). */
export interface ItemSummary {
  id: string
  kind: ItemKind
  title: string
  color: ItemColor | null
  x: number
  y: number
  w: number
  h: number | null
  outConnections: number
  inConnections: number
  columnId: string | null
  columnTitle: string | null
  children: string[] | null
  url: string | null
  linkedBoardId: string | null
  linkedItemId: string | null
  updatedBy: string
  updatedAt: number
  /** Ref cards only: `true` when the target board or card was deleted. Null (omitted) otherwise. */
  targetDeleted: boolean | null
}

export function itemSummaryToJson(s: ItemSummary): JsonObject {
  const o: JsonObject = { id: s.id, kind: s.kind, title: s.title }
  if (s.color != null) o.color = s.color
  o.x = s.x
  o.y = s.y
  o.w = s.w
  if (s.h != null) o.h = s.h
  o.outConnections = s.outConnections
  o.inConnections = s.inConnections
  if (s.columnId != null) o.columnId = s.columnId
  if (s.columnTitle != null) o.columnTitle = s.columnTitle
  if (s.children != null) o.children = [...s.children]
  if (s.url != null) o.url = s.url
  if (s.linkedBoardId != null) o.linkedBoardId = s.linkedBoardId
  if (s.linkedItemId != null) o.linkedItemId = s.linkedItemId
  o.updatedBy = s.updatedBy
  o.updatedAt = s.updatedAt
  if (s.targetDeleted != null) o.targetDeleted = s.targetDeleted
  return o
}

export interface ItemDetail {
  item: Item
  title: string
  boardPath: string
  boardTitle: string
  columnId: string | null
  columnTitle: string | null
  neighbors: NeighborHit[]
  asset: Asset | null
  deepLink: string
  wikiIssues: WikiLinkIssue[] | null
}

export function itemDetailToJson(d: ItemDetail): JsonObject {
  const o: JsonObject = { item: itemToJson(d.item), title: d.title, boardPath: d.boardPath, boardTitle: d.boardTitle }
  if (d.columnId != null) o.columnId = d.columnId
  if (d.columnTitle != null) o.columnTitle = d.columnTitle
  o.neighbors = d.neighbors.map(neighborHitToJson)
  if (d.asset != null) o.asset = assetToJson(d.asset)
  o.deepLink = d.deepLink
  if (d.wikiIssues != null) o.wikiIssues = d.wikiIssues.map(wikiLinkIssueToJson)
  return o
}

export interface Backlink {
  kind: LinkKind
  sourceBoardId: string
  sourceBoardPath: string
  sourceItemId: string | null
  sourceTitle: string
  snippet: string | null
  targetBoardId: string
  targetItemId: string | null
}

export function backlinkToJson(b: Backlink): JsonObject {
  const o: JsonObject = { kind: b.kind, sourceBoardId: b.sourceBoardId, sourceBoardPath: b.sourceBoardPath }
  if (b.sourceItemId != null) o.sourceItemId = b.sourceItemId
  o.sourceTitle = b.sourceTitle
  if (b.snippet != null) o.snippet = b.snippet
  o.targetBoardId = b.targetBoardId
  if (b.targetItemId != null) o.targetItemId = b.targetItemId
  return o
}

/** Data for the board info panel. */
export interface BoardInfo {
  board: Board
  path: string
  deepLink: string
  itemCount: number
  children: Board[]
  /** Links into the board or its cards from other boards. */
  backlinks: Backlink[]
  /** "Enlaza a": distinct ref/wiki targets of this board's cards outside the board. */
  linksTo: GraphNode[]
}

export function boardInfoToJson(i: BoardInfo): JsonObject {
  return {
    board: boardToJson(i.board), path: i.path, deepLink: i.deepLink, itemCount: i.itemCount,
    children: i.children.map(boardToJson), backlinks: i.backlinks.map(backlinkToJson), linksTo: i.linksTo.map(graphNodeToJson),
  }
}

interface Edge {
  to: EntityRef
  kind: GraphEdgeKind
  label: string | null
}

const refKey = (r: EntityRef) => `${r.entity}:${r.id}`
const boardRef = (id: string): EntityRef => ({ entity: 'board', id })
const itemRef = (id: string): EntityRef => ({ entity: 'item', id })

/** In-memory snapshot of the navigation graph. */
export class GraphIndex {
  readonly nodes = new Map<string, GraphNode>()
  private readonly out = new Map<string, Edge[]>()
  private readonly incoming = new Map<string, Edge[]>()

  node(r: EntityRef): GraphNode | null {
    return this.nodes.get(refKey(r)) ?? null
  }

  setNode(n: GraphNode): void {
    this.nodes.set(refKey({ entity: n.entity, id: n.id }), n)
  }

  add(from: EntityRef, to: EntityRef, kind: GraphEdgeKind, label: string | null = null): void {
    const f = refKey(from)
    const t = refKey(to)
    if (!this.nodes.has(f) || !this.nodes.has(t) || f === t) return
    push(this.out, f, { to, kind, label })
    push(this.incoming, t, { to: from, kind, label })
  }

  edges(n: EntityRef, dir: TraversalDirection): Array<[Edge, TraversalDirection]> {
    const r: Array<[Edge, TraversalDirection]> = []
    if (dir !== 'in') for (const e of this.out.get(refKey(n)) ?? []) r.push([e, 'out'])
    if (dir !== 'out') for (const e of this.incoming.get(refKey(n)) ?? []) r.push([e, 'in'])
    return r
  }
}

function push<V>(m: Map<string, V[]>, k: string, v: V): void {
  const list = m.get(k)
  if (list) list.push(v)
  else m.set(k, [v])
}

export function graphIndex(store: LienzoStore): GraphIndex {
  return store.read(() => {
    const g = new GraphIndex()
    const list = store.boardList()
    const paths = new Map<string, string>()
    for (const e of list) {
      paths.set(e.board.id, e.path)
      g.setNode({ entity: 'board', id: e.board.id, boardId: e.board.id, title: e.board.title, kind: null, path: e.path })
    }
    const items = store.allItems().filter((i) => paths.has(i.boardId))
    const byId = new Map(items.map((i) => [i.id, i]))
    for (const i of items) {
      g.setNode({ entity: 'item', id: i.id, boardId: i.boardId, title: store.displayTitle(i), kind: i.kind, path: paths.get(i.boardId) ?? '/' })
    }
    for (const e of list) {
      if (e.board.parentId != null) g.add(boardRef(e.board.parentId), boardRef(e.board.id), 'child')
    }
    for (const i of items) {
      const me = itemRef(i.id)
      g.add(boardRef(i.boardId), me, 'contains')
      if (i.parentItemId != null && byId.has(i.parentItemId)) g.add(itemRef(i.parentItemId), me, 'contains')
      if (i.kind === 'board') {
        if (i.content.linkedBoardId != null) g.add(me, boardRef(i.content.linkedBoardId), 'child')
      } else if (i.kind === 'ref') {
        const t = i.content.linkedItemId
        if (t != null && byId.has(t)) g.add(me, itemRef(t), 'ref')
        else if (i.content.linkedBoardId != null) g.add(me, boardRef(i.content.linkedBoardId), 'ref')
      }
    }
    for (const row of store.db.query("SELECT source_item_id, target_board_id, target_item_id FROM links WHERE kind = 'wiki'")) {
      const s = row.string('source_item_id')
      const tb = row.string('target_board_id')
      if (s == null || tb == null) continue
      const ti = row.string('target_item_id')
      g.add(itemRef(s), ti != null ? itemRef(ti) : boardRef(tb), 'wiki')
    }
    for (const row of store.db.query('SELECT from_id, to_id, label FROM connections WHERE deleted = 0')) {
      const f = row.string('from_id')
      const t = row.string('to_id')
      if (f == null || t == null) continue
      g.add(itemRef(f), itemRef(t), 'connection', row.string('label'))
    }
    return g
  })
}

function entityRef(r: ResolvedRef): EntityRef {
  switch (r.type) {
    case 'board': return boardRef(r.board.id)
    case 'item': return itemRef(r.item.id)
    case 'connection': return itemRef(r.connection.fromId)
    case 'root': throw LienzoError.invalid("'/' is not a graph node")
  }
}

// MARK: - tree

/** Board hierarchy from `rootBoardId` (null = all roots) down to `depth` levels (null = unlimited). */
export function tree(store: LienzoStore, rootBoardId: string | null = null, depth: number | null = null): TreeNode[] {
  return store.read(() => {
    const list = store.boardList()
    const byParent = new Map<string, BoardListEntry[]>()
    const roots: BoardListEntry[] = []
    for (const e of list) {
      if (e.depth === 0) roots.push(e)
      else if (e.board.parentId != null) push(byParent, e.board.parentId, e)
    }
    const paths = new Map(list.map((e) => [e.board.id, e.path]))
    const refsByBoard = new Map<string, TreeRef[]>()
    for (const row of store.db.query(`SELECT ${ITEM_COLUMNS} FROM items WHERE deleted = 0 AND kind = 'ref' ORDER BY y, x`)) {
      const i = itemFromRow(row)
      const t = i.content.linkedBoardId
      if (t == null) continue
      const tp = paths.get(t)
      if (tp === undefined) continue
      const linkedItemId = i.content.linkedItemId ?? null
      let title = store.targetTitle(t, linkedItemId)
      let targetPath = tp
      if (linkedItemId != null) {
        targetPath += `#${title}`
        title = store.displayTitle(i)
      }
      push(refsByBoard, i.boardId, { itemId: i.id, targetBoardId: t, targetItemId: linkedItemId, title, targetPath })
    }
    const build = (e: BoardListEntry, level: number): TreeNode => {
      const kids = byParent.get(e.board.id) ?? []
      const cut = depth != null ? level >= depth : false
      return {
        id: e.board.id, title: e.board.title, path: e.path, permission: e.board.permission, itemCount: e.itemCount,
        children: cut ? [] : kids.map((k) => build(k, level + 1)), refs: refsByBoard.get(e.board.id) ?? [],
        truncated: cut && kids.length > 0,
      }
    }
    if (rootBoardId != null) {
      const e = list.find((x) => x.board.id === rootBoardId)
      if (!e) throw LienzoError.notFound('board', rootBoardId)
      return [build(e, 0)]
    }
    return roots.map((r) => build(r, 0))
  })
}

// MARK: - ls / cat

export function list(store: LienzoStore, boardId: string): ItemSummary[] {
  return store.read(() => {
    store.requireBoard(boardId)
    const items = store.items(boardId)
    const conns = store.connections(boardId)
    const outC = new Map<string, number>()
    const inC = new Map<string, number>()
    for (const c of conns) {
      outC.set(c.fromId, (outC.get(c.fromId) ?? 0) + 1)
      inC.set(c.toId, (inC.get(c.toId) ?? 0) + 1)
    }
    const byId = new Map(items.map((i) => [i.id, i]))
    const children = new Map<string, Item[]>()
    for (const i of items) if (i.parentItemId != null && byId.has(i.parentItemId)) push(children, i.parentItemId, i)
    for (const kids of children.values()) kids.sort((a, b) => compareDouble(a.sortIndex, b.sortIndex))
    const ordered: Item[] = []
    const top = items
      .filter((i) => i.parentItemId == null || !byId.has(i.parentItemId))
      .sort((a, b) => compareDouble(a.y, b.y) || compareDouble(a.x, b.x))
    for (const i of top) {
      ordered.push(i)
      if (i.kind === 'column') ordered.push(...(children.get(i.id) ?? []))
    }
    return ordered.map((i): ItemSummary => {
      const col = i.parentItemId != null ? byId.get(i.parentItemId) ?? null : null
      return {
        id: i.id, kind: i.kind, title: store.displayTitle(i), color: i.color, x: i.x, y: i.y, w: i.w, h: i.h,
        outConnections: outC.get(i.id) ?? 0, inConnections: inC.get(i.id) ?? 0, columnId: col?.id ?? null,
        columnTitle: col?.content.title ?? null,
        children: i.kind === 'column' ? (children.get(i.id) ?? []).map((c) => c.id) : null,
        url: i.content.url ?? null, linkedBoardId: i.content.linkedBoardId ?? null, linkedItemId: i.content.linkedItemId ?? null,
        updatedBy: i.updatedBy, updatedAt: i.updatedAt, targetDeleted: store.refTargetDeleted(i) ? true : null,
      }
    })
  })
}

export function detail(store: LienzoStore, itemId: string): ItemDetail {
  const item = store.requireItem(itemId)
  const board = store.requireBoard(item.boardId)
  const col = item.parentItemId != null ? store.item(item.parentItemId) : null
  const hits = neighbors(store, { type: 'item', item }, 1, 'both')
    .filter((h) => !(h.node.entity === 'board' && h.node.id === item.boardId && h.via === 'contains'))
  const asset = item.content.assetId != null ? store.asset(item.content.assetId) : null
  const issues = store.wikiLinkIssues(item)
  return {
    item, title: store.displayTitle(item), boardPath: store.path(board.id), boardTitle: board.title, columnId: col?.id ?? null,
    columnTitle: col?.content.title ?? null, neighbors: hits, asset, deepLink: DeepLink.item(item.boardId, item.id),
    wikiIssues: issues.length === 0 ? null : issues,
  }
}

// MARK: - neighbors / path

/** Breadth-first neighbors up to `depth` hops (each node reported once, at its first depth). */
export function neighbors(store: LienzoStore, start: ResolvedRef, depth = 1, direction: TraversalDirection = 'both'): NeighborHit[] {
  const g = graphIndex(store)
  const origin = entityRef(start)
  if (!g.node(origin)) throw LienzoError.notFound('node', origin.id)
  const visited = new Set<string>([refKey(origin)])
  let frontier = [origin]
  const hits: NeighborHit[] = []
  for (let level = 1; level <= Math.max(1, depth); level++) {
    const next: EntityRef[] = []
    for (const n of frontier) {
      for (const [edge, dir] of g.edges(n, direction)) {
        const k = refKey(edge.to)
        if (visited.has(k)) continue
        visited.add(k)
        next.push(edge.to)
        hits.push({ node: g.node(edge.to)!, depth: level, via: edge.kind, direction: dir, from: n, label: edge.label })
      }
    }
    if (next.length === 0) break
    frontier = next
  }
  return hits
}

/** Shortest path (BFS; undirected unless `directed`). */
export function shortestPath(store: LienzoStore, from: ResolvedRef, to: ResolvedRef, directed = false): PathStep[] {
  const g = graphIndex(store)
  const a = entityRef(from)
  const b = entityRef(to)
  const startNode = g.node(a)
  if (!startNode) throw LienzoError.notFound('node', a.id)
  if (!g.node(b)) throw LienzoError.notFound('node', b.id)
  const bKey = refKey(b)
  if (refKey(a) === bKey) return [{ node: startNode, via: null, direction: null, label: null }]
  const prev = new Map<string, [EntityRef, Edge, TraversalDirection]>()
  const visited = new Set<string>([refKey(a)])
  const queue = [a]
  outer: for (let head = 0; head < queue.length; head++) {
    const n = queue[head]
    for (const [edge, dir] of g.edges(n, directed ? 'out' : 'both')) {
      const k = refKey(edge.to)
      if (visited.has(k)) continue
      visited.add(k)
      prev.set(k, [n, edge, dir])
      if (k === bKey) break outer
      queue.push(edge.to)
    }
  }
  if (!prev.has(bKey)) {
    throw new LienzoError('not_found', `no path from ${a.id} to ${b.id}`, directed ? 'try an undirected search' : null)
  }
  const steps: PathStep[] = []
  let cur = b
  for (;;) {
    const p = prev.get(refKey(cur))
    if (!p) break
    steps.push({ node: g.node(cur)!, via: p[1].kind, direction: p[2], label: p[1].label })
    cur = p[0]
  }
  steps.push({ node: startNode, via: null, direction: null, label: null })
  return steps.reverse()
}

// MARK: - backlinks

/** Incoming ref/wiki/child links to a board itself, or ref/wiki/connection links to a card (live sources only). */
export function backlinks(store: LienzoStore, target: ResolvedRef): Backlink[] {
  return store.read(() => {
    let links: Link[]
    switch (target.type) {
      case 'board':
        links = store.incomingLinksToBoard(target.board.id).filter((l) => l.kind !== 'connection')
        break
      case 'item':
        links = store.incomingLinksToItem(target.item.id)
        break
      case 'connection':
        links = store.incomingLinksToItem(target.connection.toId)
        break
      case 'root': throw LienzoError.invalid("'/' has no backlinks")
    }
    const out: Backlink[] = []
    for (const l of links) {
      const b = backlink(store, l)
      if (b) out.push(b)
    }
    return out
  })
}

export function backlink(store: LienzoStore, l: Link): Backlink | null {
  const sourceBoard = store.board(l.sourceBoardId)
  if (!sourceBoard) return null
  let title = sourceBoard.title
  let snippet: string | null = null
  const sid = l.sourceItemId
  if (sid != null) {
    const src = store.item(sid)
    if (!src) return null
    title = store.displayTitle(src)
    switch (l.kind) {
      case 'wiki': {
        const text = src.content.text ?? ''
        const line = splitLines(text, true).find((x) => x.includes('[[') || x.includes('lienzo://'))
        snippet = line !== undefined ? MarkdownText.snippet(line) : null
        break
      }
      case 'connection':
        snippet = store.connectionsOf(sid).find((c) => c.fromId === sid && c.toId === l.targetItemId)?.label ?? null
        break
      case 'ref':
        snippet = `↗ ${title}`
        break
      case 'child':
        snippet = null
        break
    }
  }
  return {
    kind: l.kind, sourceBoardId: l.sourceBoardId, sourceBoardPath: store.path(l.sourceBoardId), sourceItemId: l.sourceItemId,
    sourceTitle: title, snippet, targetBoardId: l.targetBoardId, targetItemId: l.targetItemId,
  }
}

// MARK: - board info

export function boardInfo(store: LienzoStore, boardId: string): BoardInfo {
  return store.read(() => {
    const b = store.requireBoard(boardId)
    const incoming = store.incomingLinksToBoard(boardId, true).filter((l) => l.kind !== 'connection' && l.sourceBoardId !== boardId)
    const back: Backlink[] = []
    for (const l of incoming) {
      const bl = backlink(store, l)
      if (bl) back.push(bl)
    }
    const targets: GraphNode[] = []
    const seen = new Set<string>()
    for (const l of store.outgoingLinksFromBoard(boardId)) {
      if (l.kind !== 'ref' && l.kind !== 'wiki') continue
      if (l.targetBoardId === boardId && l.targetItemId == null) continue
      const key = l.targetBoardId + '#' + (l.targetItemId ?? '')
      if (seen.has(key)) continue
      const tb = store.board(l.targetBoardId)
      if (!tb) continue
      seen.add(key)
      const ti = l.targetItemId != null ? store.item(l.targetItemId) : null
      if (ti) {
        targets.push({ entity: 'item', id: ti.id, boardId: ti.boardId, title: store.displayTitle(ti), kind: ti.kind, path: store.path(ti.boardId) })
      } else {
        targets.push({ entity: 'board', id: tb.id, boardId: tb.id, title: tb.title, kind: null, path: store.path(tb.id) })
      }
    }
    return {
      board: b, path: store.path(boardId), deepLink: DeepLink.board(b.id), itemCount: store.itemCount(boardId),
      children: store.children(boardId), backlinks: back, linksTo: targets,
    }
  })
}
