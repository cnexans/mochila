// Graph of boards for the "Mapa de tableros" (twin of App/Shared/Model/BoardGraph.swift and BoardMapPlacement of
// BoardMapView.swift): child edges (hierarchy, solid) and reference edges (ref cards dashed, wiki links dotted),
// laid out as a tidy tree in abstract units (one unit between siblings and between levels).
import type { BoardListEntry, LienzoStore } from '../../core'
import type { Point, Size } from '../geometry'

export { boardMapVisible, toggleBoardMap } from './uiState'

export type BoardEdgeKind = 'child' | 'ref' | 'wiki'

export interface BoardGraphNode {
  id: string
  title: string
  path: string
  depth: number
  itemCount: number
  /** Position in layout units (x: sibling slots, y: depth). */
  position: Point
}

export interface BoardGraphEdge {
  from: string
  to: string
  kind: BoardEdgeKind
}

export interface BoardGraph {
  nodes: BoardGraphNode[]
  edges: BoardGraphEdge[]
}

export interface BoardReference {
  from: string
  to: string
  kind: 'ref' | 'wiki'
}

export const EMPTY_BOARD_GRAPH: BoardGraph = { nodes: [], edges: [] }

/** Layout size in units (max x, max y). */
export function graphExtent(graph: BoardGraph): Size {
  let width = 0
  let height = 0
  for (const node of graph.nodes) {
    width = Math.max(width, node.position.x)
    height = Math.max(height, node.position.y)
  }
  return { width, height }
}

/** Builds the graph from the board list (tree order) and board-to-board references. */
export function buildBoardGraph(entries: readonly BoardListEntry[], references: readonly BoardReference[]): BoardGraph {
  const ids = new Set(entries.map((e) => e.board.id))
  const children = new Map<string, BoardListEntry[]>()
  const roots: BoardListEntry[] = []
  for (const entry of entries) {
    const parent = entry.board.parentId
    if (parent != null && ids.has(parent) && parent !== entry.board.id) {
      const siblings = children.get(parent)
      if (siblings) siblings.push(entry)
      else children.set(parent, [entry])
    } else {
      roots.push(entry)
    }
  }
  const nodes: BoardGraphNode[] = []
  const edges: BoardGraphEdge[] = []
  let nextLeafX = 0
  const visited = new Set<string>()

  /** Places a subtree; returns the x of its root. */
  const place = (entry: BoardListEntry, depth: number): number => {
    visited.add(entry.board.id)
    const kids = (children.get(entry.board.id) ?? []).filter((kid) => !visited.has(kid.board.id))
    let x: number
    if (kids.length === 0 || depth > 64) {
      x = nextLeafX
      nextLeafX += 1
    } else {
      const xs = kids.map((kid) => {
        edges.push({ from: entry.board.id, to: kid.board.id, kind: 'child' })
        return place(kid, depth + 1)
      })
      x = (xs[0] + xs[xs.length - 1]) / 2
    }
    nodes.push({ id: entry.board.id, title: entry.board.title, path: entry.path, depth, itemCount: entry.itemCount, position: { x, y: depth } })
    return x
  }
  for (const root of roots) {
    if (visited.has(root.board.id)) continue
    place(root, 0)
    nextLeafX += 0.5 // a little air between separate trees
  }
  // Boards only reachable through a cycle (corrupt data) still get a node.
  for (const entry of entries) {
    if (visited.has(entry.board.id)) continue
    place(entry, 0)
    nextLeafX += 0.5
  }
  const key = (from: string, to: string) => `${from}\u0000${to}`
  const childPairs = new Set(edges.map((e) => key(e.from, e.to)))
  const referenceIndex = new Map<string, number>()
  for (const reference of references) {
    if (reference.from === reference.to || !ids.has(reference.from) || !ids.has(reference.to)) continue
    const k = key(reference.from, reference.to)
    // A reference along an existing child edge adds nothing.
    if (childPairs.has(k)) continue
    const existing = referenceIndex.get(k)
    if (existing == null) {
      referenceIndex.set(k, edges.length)
      edges.push({ from: reference.from, to: reference.to, kind: reference.kind })
    } else if (reference.kind === 'ref') {
      // One edge per pair of boards: a ref card wins over a wiki link.
      edges[existing] = { ...edges[existing], kind: 'ref' }
    }
  }
  // Tree order (parents first) for stable drawing.
  const order = new Map(entries.map((e, index) => [e.board.id, index]))
  nodes.sort((a, b) => (order.get(a.id) ?? 0) - (order.get(b.id) ?? 0))
  return { nodes, edges }
}

/** Reads the board list and every board's outgoing ref / wiki links. */
export function loadBoardGraph(store: LienzoStore): BoardGraph {
  return store.read(() => {
    const entries = store.boardList()
    const references: BoardReference[] = []
    for (const entry of entries) {
      for (const link of store.outgoingLinksFromBoard(entry.board.id)) {
        if (link.kind === 'ref' || link.kind === 'wiki') references.push({ from: entry.board.id, to: link.targetBoardId, kind: link.kind })
      }
    }
    return buildBoardGraph(entries, references)
  })
}

/** Maps layout units of a graph to points in a view of `size`. */
export interface BoardMapPlacement {
  origin: Point
  unit: Size
}

export const MAP_PADDING = 48
export const MAP_MAX_UNIT: Size = { width: 150, height: 96 }

export function boardMapPlacement(graph: BoardGraph, size: Size, padding = MAP_PADDING, maxUnit: Size = MAP_MAX_UNIT): BoardMapPlacement {
  const extent = graphExtent(graph)
  const availableW = Math.max(1, size.width - padding * 2)
  const availableH = Math.max(1, size.height - padding * 2)
  const ux = extent.width > 0 ? Math.min(maxUnit.width, availableW / extent.width) : 0
  const uy = extent.height > 0 ? Math.min(maxUnit.height, availableH / extent.height) : 0
  return {
    unit: { width: ux, height: uy },
    origin: { x: (size.width - extent.width * ux) / 2, y: (size.height - extent.height * uy) / 2 },
  }
}

export function placedPoint(placement: BoardMapPlacement, node: BoardGraphNode): Point {
  return { x: placement.origin.x + node.position.x * placement.unit.width, y: placement.origin.y + node.position.y * placement.unit.height }
}

/** SVG path of an edge between two placed points: straight for children, a gentle curve for references. */
export function edgePath(kind: BoardEdgeKind, a: Point, b: Point): string {
  if (kind === 'child') return `M${round(a.x)} ${round(a.y)}L${round(b.x)} ${round(b.y)}`
  const midX = (a.x + b.x) / 2
  const midY = (a.y + b.y) / 2
  const dx = b.x - a.x
  const dy = b.y - a.y
  const length = Math.max(1, Math.hypot(dx, dy))
  const bend = Math.min(28, length * 0.25)
  const cx = midX - (dy / length) * bend
  const cy = midY + (dx / length) * bend
  return `M${round(a.x)} ${round(a.y)}Q${round(cx)} ${round(cy)} ${round(b.x)} ${round(b.y)}`
}

function round(v: number): number {
  return Math.round(v * 10) / 10
}

/** Label of a node: the title, cut to `max` characters. */
export function nodeLabel(title: string, max = 18): string {
  const characters = [...title]
  return characters.length > max ? characters.slice(0, max - 1).join('') + '…' : title
}
