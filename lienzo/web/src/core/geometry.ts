// Port of LienzoCore `Geometry` (`Geometry.kt`).
import { LienzoError } from './errors'
import type { JsonObject } from './json'
import type { Item } from './models'
import { estimatedHeight } from './models'
import { swiftDouble } from './swiftText'

/** Axis-aligned rectangle in board coordinates. */
export interface Rect {
  x: number
  y: number
  w: number
  h: number
}

export const Rect = {
  make(x: number, y: number, w: number, h: number): Rect {
    return { x, y, w, h }
  },
  maxX(r: Rect): number {
    return r.x + r.w
  },
  maxY(r: Rect): number {
    return r.y + r.h
  },
  inset(r: Rect, d: number): Rect {
    return { x: r.x - d, y: r.y - d, w: r.w + 2 * d, h: r.h + 2 * d }
  },
  intersects(r: Rect, o: Rect): boolean {
    return r.x < o.x + o.w && o.x < r.x + r.w && r.y < o.y + o.h && o.y < r.y + r.h
  },
  union(r: Rect, o: Rect): Rect {
    const nx = Math.min(r.x, o.x)
    const ny = Math.min(r.y, o.y)
    return { x: nx, y: ny, w: Math.max(r.x + r.w, o.x + o.w) - nx, h: Math.max(r.y + r.h, o.y + o.h) - ny }
  },
  boundingBox(rects: readonly Rect[]): Rect | null {
    if (rects.length === 0) return null
    let r = rects[0]
    for (let i = 1; i < rects.length; i++) r = Rect.union(r, rects[i])
    return r
  },
  toJson(r: Rect): JsonObject {
    return { x: r.x, y: r.y, w: r.w, h: r.h }
  },
}

export function rectToJson(r: Rect): JsonObject {
  return Rect.toJson(r)
}

export type PlacementDirection = 'right' | 'below'
export function placementDirectionFrom(raw: string | null | undefined): PlacementDirection | null {
  return raw === 'right' || raw === 'below' ? raw : null
}

/** Where a new card goes. */
export type Placement =
  | { type: 'auto' }
  | { type: 'at'; x: number; y: number }
  | { type: 'near'; itemId: string; direction: PlacementDirection }

/** A point (x, y), used for placement results. */
export interface Point {
  x: number
  y: number
}

export interface ChildPosition {
  id: string
  x: number
  y: number
}

/** Free-slot placement and column metrics (port of `Geometry`). */
export const Geometry = {
  NEAR_GAP: 60.0,
  GRID_GAP: 40.0,
  PADDING: 30.0,
  MIN_ROW_WIDTH: 1400.0,
  COLUMN_HEADER: 44.0,
  COLUMN_SPACING: 8.0,
  COLUMN_INSET: 12.0,
  MAX_COORDINATE: 10_000_000.0,
  MAX_SIZE: 1_000_000.0,
  MAX_INTEGER_FIELD: 1_000_000_000.0,
  MAX_GRID_COLUMNS: 2_000,

  validateCoordinate(v: number, name = 'coordinate'): void {
    if (!Number.isFinite(v) || Math.abs(v) > Geometry.MAX_COORDINATE) {
      throw LienzoError.invalid(
        `${name} must be a finite number between -${Geometry.MAX_COORDINATE} and ${Geometry.MAX_COORDINATE} (got ${swiftDouble(v)})`,
      )
    }
  },

  validateSize(v: number, name: string): void {
    if (!Number.isFinite(v) || v <= 0 || v > Geometry.MAX_SIZE) {
      throw LienzoError.invalid(`${name} must be positive and at most ${Geometry.MAX_SIZE} (got ${swiftDouble(v)})`)
    }
  },

  columnInnerWidth(column: Item): number {
    return Math.max(40.0, column.w - Geometry.COLUMN_INSET * 2)
  },

  /** Height of a card inside a column (images scale to the column's inner width). */
  childHeight(child: Item, column: Item): number {
    const h = child.h
    if (child.kind === 'image' && h != null && child.w > 0) return (h * Geometry.columnInnerWidth(column)) / child.w
    return estimatedHeight(child)
  },

  /** Column height: explicit `h`, else header + children + inset (at least 120). */
  columnHeight(column: Item, children: readonly Item[]): number {
    if (column.h != null) return column.h
    let content = 0.0
    for (const c of children) content = content + Geometry.childHeight(c, column) + Geometry.COLUMN_SPACING
    return Math.max(120.0, Geometry.COLUMN_HEADER + content + Geometry.COLUMN_INSET)
  },

  /** Occupied rectangles of top-level cards (cards inside live columns are skipped), keyed by id, in input order. */
  frames(items: readonly Item[]): Map<string, Rect> {
    const children = new Map<string, Item[]>()
    for (const i of items) {
      if (i.parentItemId == null) continue
      const list = children.get(i.parentItemId)
      if (list) list.push(i)
      else children.set(i.parentItemId, [i])
    }
    const result = new Map<string, Rect>()
    const ids = new Set(items.map((i) => i.id))
    for (const i of items) {
      const p = i.parentItemId
      if (p != null && ids.has(p)) continue
      const h = i.kind === 'column'
        ? Geometry.columnHeight(i, [...(children.get(i.id) ?? [])].sort((a, b) => compareDouble(a.sortIndex, b.sortIndex)))
        : estimatedHeight(i)
      result.set(i.id, { x: i.x, y: i.y, w: i.w, h })
    }
    return result
  },

  /** Positions of a column's children (already sorted by `sortIndex`). */
  columnChildPositions(column: Item, children: readonly Item[]): ChildPosition[] {
    let y = column.y + Geometry.COLUMN_HEADER
    const result: ChildPosition[] = []
    for (const c of children) {
      result.push({ id: c.id, x: column.x + Geometry.COLUMN_INSET, y })
      y += Geometry.childHeight(c, column) + Geometry.COLUMN_SPACING
    }
    return result
  },

  overlaps(r: Rect, occupied: readonly Rect[]): Rect | null {
    const padded = Rect.inset(r, Geometry.PADDING)
    for (const o of occupied) if (Rect.intersects(padded, o)) return o
    return null
  },

  /**
   * Free slot for a `w`×`h` card: next to `near` (to its right or below, sliding past obstacles), or the
   * first free grid cell scanning rows from the content's bounding box (below the content as fallback).
   */
  findSlot(w: number, h: number, occupied: readonly Rect[], near: Rect | null = null, direction: PlacementDirection = 'right'): Point {
    if (near != null) {
      let cx = direction === 'right' ? Rect.maxX(near) + Geometry.NEAR_GAP : near.x
      let cy = direction === 'right' ? near.y : Rect.maxY(near) + Geometry.NEAR_GAP
      for (let n = 0; n < 10_000; n++) {
        const hit = Geometry.overlaps({ x: cx, y: cy, w, h }, occupied)
        if (hit == null) return { x: cx, y: cy }
        if (direction === 'right') cy = Math.max(cy + 1, Rect.maxY(hit) + Geometry.PADDING + 0.5)
        else cx = Math.max(cx + 1, Rect.maxX(hit) + Geometry.PADDING + 0.5)
      }
      return { x: cx, y: cy }
    }
    const bbox = Rect.boundingBox(occupied)
    if (bbox == null) return { x: 0.0, y: 0.0 }
    const cellW = w + Geometry.GRID_GAP
    const cellH = h + Geometry.GRID_GAP
    const rowWidth = Math.max(Geometry.MIN_ROW_WIDTH, bbox.w)
    // Clamped: a card with extreme coordinates must not make the scan explode (or trap).
    const rawCols = Math.floor(rowWidth / cellW)
    const cols = Number.isNaN(rawCols) ? 1 : Math.min(Geometry.MAX_GRID_COLUMNS, Math.max(1, rawCols))
    const below: Point = { x: bbox.x, y: Rect.maxY(bbox) + Geometry.GRID_GAP + Geometry.PADDING }
    // Bounded scan: past this many cells (sparse boards with far-away cards) go below the content.
    let budget = 20_000
    let row = 0
    for (;;) {
      const y = bbox.y + row * cellH
      for (let col = 0; col < cols; col++) {
        const x = bbox.x + col * cellW
        if (Geometry.overlaps({ x, y, w, h }, occupied) == null) return { x, y }
        budget -= 1
        if (budget <= 0) return below
      }
      row += 1
      // Below the bounding box every cell is free; this terminates.
      if (y > Rect.maxY(bbox) + cellH * 2) return below
    }
  },
}

/** Total order of doubles as `Double.compareTo` (NaN last, -0 before 0). */
export function compareDouble(a: number, b: number): number {
  if (a < b) return -1
  if (a > b) return 1
  if (a === b) {
    if (a !== 0) return 0
    const na = Object.is(a, -0)
    const nb = Object.is(b, -0)
    return na === nb ? 0 : na ? -1 : 1
  }
  const an = Number.isNaN(a)
  const bn = Number.isNaN(b)
  return an === bn ? 0 : an ? 1 : -1
}
