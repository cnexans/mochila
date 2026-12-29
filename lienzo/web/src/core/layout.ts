// Port of LienzoCore `LayoutEngine` (`Layout.kt`).
import type { Point } from './geometry'
import { Geometry } from './geometry'
import type { ItemColor } from './models'

export type LayoutMode = 'grid' | 'tree' | 'cluster'
export function layoutModeFrom(raw: string | null | undefined): LayoutMode | null {
  return raw === 'grid' || raw === 'tree' || raw === 'cluster' ? raw : null
}

/** Swift `Double.rounded()` (to nearest, ties away from zero). */
export function swiftRound(d: number): number {
  if (!Number.isFinite(d)) return d
  const a = Math.abs(d)
  const f = Math.floor(a)
  const r = a - f >= 0.5 ? f + 1 : f
  return d < 0 ? -r : r
}

export interface LayoutNode {
  id: string
  w: number
  h: number
  color?: ItemColor | null
}

/** Pure layout algorithms over card sizes (port of `LayoutEngine`); positions are relative to (0, 0). */
export const LayoutEngine = {
  GAP: 40.0,
  LAYER_GAP: 100.0,
  GROUP_GAP: 120.0,

  /** Rows left to right, wrapping at `rowWidth`. */
  grid(nodes: readonly LayoutNode[], rowWidth: number = Geometry.MIN_ROW_WIDTH): Map<string, Point> {
    const result = new Map<string, Point>()
    let x = 0.0
    let y = 0.0
    let rowH = 0.0
    for (const n of nodes) {
      if (x > 0 && x + n.w > rowWidth) {
        x = 0.0
        y += rowH + LayoutEngine.GAP
        rowH = 0.0
      }
      result.set(n.id, { x, y })
      x += n.w + LayoutEngine.GAP
      rowH = Math.max(rowH, n.h)
    }
    return result
  },

  /** Layered left-to-right tree over the edges (BFS spanning forest; parents centered on their children). */
  tree(nodes: readonly LayoutNode[], edges: ReadonlyArray<readonly [string, string]>): Map<string, Point> {
    const byId = new Map<string, LayoutNode>()
    for (const n of nodes) byId.set(n.id, n)
    const children = new Map<string, string[]>()
    const indegree = new Map<string, number>()
    for (const [f, t] of edges) {
      if (!byId.has(f) || !byId.has(t) || f === t) continue
      const list = children.get(f)
      if (list) list.push(t)
      else children.set(f, [t])
      indegree.set(t, (indegree.get(t) ?? 0) + 1)
    }
    const layer = new Map<string, number>()
    const treeChildren = new Map<string, string[]>()
    const roots: string[] = []
    const bfs = (root: string) => {
      layer.set(root, 0)
      roots.push(root)
      const queue = [root]
      let head = 0
      while (head < queue.length) {
        const n = queue[head++]
        for (const c of children.get(n) ?? []) {
          if (layer.has(c)) continue
          layer.set(c, layer.get(n)! + 1)
          const list = treeChildren.get(n)
          if (list) list.push(c)
          else treeChildren.set(n, [c])
          queue.push(c)
        }
      }
    }
    for (const n of nodes) if ((indegree.get(n.id) ?? 0) === 0 && !layer.has(n.id)) bfs(n.id)
    for (const n of nodes) if (!layer.has(n.id)) bfs(n.id)
    let maxLayer = 0
    for (const l of layer.values()) maxLayer = Math.max(maxLayer, l)
    const layerWidth = new Array<number>(maxLayer + 1).fill(0)
    for (const n of nodes) {
      const l = layer.get(n.id)!
      layerWidth[l] = Math.max(layerWidth[l], n.w)
    }
    const layerX = new Array<number>(maxLayer + 1).fill(0)
    for (let l = 1; l <= maxLayer; l++) layerX[l] = layerX[l - 1] + layerWidth[l - 1] + LayoutEngine.LAYER_GAP
    const result = new Map<string, Point>()
    let cursor = 0.0
    // Iterative post-order (a chain of thousands of cards must not overflow the stack).
    const spans = new Map<string, [number, number]>()
    const place = (rootId: string) => {
      const stack: Array<{ id: string; next: number }> = [{ id: rootId, next: 0 }]
      while (stack.length > 0) {
        const frame = stack[stack.length - 1]
        const id = frame.id
        const n = byId.get(id)!
        const x = layerX[layer.get(id)!]
        const kids = treeChildren.get(id) ?? []
        if (kids.length === 0) {
          result.set(id, { x, y: cursor })
          cursor += n.h + LayoutEngine.GAP
          spans.set(id, [cursor - n.h - LayoutEngine.GAP, cursor - LayoutEngine.GAP])
          stack.pop()
          continue
        }
        if (frame.next < kids.length) {
          stack.push({ id: kids[frame.next++], next: 0 })
          continue
        }
        let top = Number.MAX_VALUE
        let bottom = -Number.MAX_VALUE
        for (const k of kids) {
          const span = spans.get(k)!
          top = Math.min(top, span[0])
          bottom = Math.max(bottom, span[1])
        }
        const y = Math.max(top, (top + bottom) / 2 - n.h / 2)
        result.set(id, { x, y })
        cursor = Math.max(cursor, y + n.h + LayoutEngine.GAP)
        spans.set(id, [Math.min(top, y), Math.max(bottom, y + n.h)])
        stack.pop()
      }
    }
    for (const r of roots) {
      place(r)
      cursor += LayoutEngine.GAP
    }
    return result
  },

  /** Groups by color (yellow, green, blue, red, purple, white, none), each a square-ish grid. */
  cluster(nodes: readonly LayoutNode[]): Map<string, Point> {
    const order: Array<ItemColor | null> = ['yellow', 'green', 'blue', 'red', 'purple', 'white', null]
    const result = new Map<string, Point>()
    let offsetX = 0.0
    for (const color of order) {
      const group = nodes.filter((n) => (n.color ?? null) === color)
      if (group.length === 0) continue
      const cols = Math.max(1, Math.ceil(Math.sqrt(group.length)))
      let maxW = 0.0
      group.forEach((n, i) => { maxW = i === 0 ? n.w : Math.max(maxW, n.w) })
      const width = cols * (maxW + LayoutEngine.GAP) - LayoutEngine.GAP
      const local = LayoutEngine.grid(group, width + 1)
      for (const [id, p] of local) result.set(id, { x: p.x + offsetX, y: p.y })
      offsetX += width + LayoutEngine.GROUP_GAP
    }
    return result
  },
}
