// Canvas geometry shared by the web app: rectangles, the viewport transform, card layout and connection arrows.
// Same rules as the native apps (App/Shared/Canvas/CanvasLayout.swift, Viewport.swift, ConnectionGeometry.swift).
import type { Item } from '../core/models'
import { ElementLook, itemFontScale, itemLook } from '../core/elements'
import { estimatedHeight } from '../core/models'

export interface Point { x: number; y: number }
export interface Size { width: number; height: number }
export interface Rect { x: number; y: number; width: number; height: number }

export const R = {
  maxX: (r: Rect) => r.x + r.width,
  maxY: (r: Rect) => r.y + r.height,
  midX: (r: Rect) => r.x + r.width / 2,
  midY: (r: Rect) => r.y + r.height / 2,
  /** CGRect.intersects: touching edges do not intersect. */
  intersects(a: Rect, b: Rect): boolean {
    return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
  },
  contains(r: Rect, p: Point): boolean {
    return p.x >= r.x && p.x < r.x + r.width && p.y >= r.y && p.y < r.y + r.height
  },
  union(a: Rect, b: Rect): Rect {
    const x = Math.min(a.x, b.x)
    const y = Math.min(a.y, b.y)
    return { x, y, width: Math.max(a.x + a.width, b.x + b.width) - x, height: Math.max(a.y + a.height, b.y + b.height) - y }
  },
  unionAll(rects: Rect[]): Rect | null {
    let acc: Rect | null = null
    for (const r of rects) acc = acc ? R.union(acc, r) : r
    return acc
  },
  inset(r: Rect, dx: number, dy: number): Rect {
    return { x: r.x + dx, y: r.y + dy, width: r.width - dx * 2, height: r.height - dy * 2 }
  },
  offset(r: Rect, dx: number, dy: number): Rect {
    return { x: r.x + dx, y: r.y + dy, width: r.width, height: r.height }
  },
  fromPoints(a: Point, b: Point): Rect {
    return { x: Math.min(a.x, b.x), y: Math.min(a.y, b.y), width: Math.abs(a.x - b.x), height: Math.abs(a.y - b.y) }
  },
}

// MARK: - Viewport

/** Transform between board ("world") and canvas ("screen") coordinates: `screen = world * scale + offset`. */
export interface Viewport { x: number; y: number; scale: number }

export const VP = {
  minScale: 0.1,
  maxScale: 4,
  /** Factor applied by the zoom shortcuts. */
  zoomStep: 1.25,
  initial: (): Viewport => ({ x: 80, y: 80, scale: 1 }),

  toScreen: (v: Viewport, p: Point): Point => ({ x: p.x * v.scale + v.x, y: p.y * v.scale + v.y }),
  toWorld: (v: Viewport, p: Point): Point => ({ x: (p.x - v.x) / v.scale, y: (p.y - v.y) / v.scale }),
  rectToScreen: (v: Viewport, r: Rect): Rect => ({ x: r.x * v.scale + v.x, y: r.y * v.scale + v.y, width: r.width * v.scale, height: r.height * v.scale }),
  rectToWorld: (v: Viewport, r: Rect): Rect => ({ x: (r.x - v.x) / v.scale, y: (r.y - v.y) / v.scale, width: r.width / v.scale, height: r.height / v.scale }),
  visibleWorldRect: (v: Viewport, size: Size): Rect => VP.rectToWorld(v, { x: 0, y: 0, width: size.width, height: size.height }),
  pan: (v: Viewport, dx: number, dy: number): Viewport => ({ x: v.x + dx, y: v.y + dy, scale: v.scale }),

  /** Zooms to `newScale` (clamped) keeping the world point under `anchor` (screen) fixed. */
  zoomTo(v: Viewport, newScale: number, anchor: Point): Viewport {
    const clamped = Math.min(VP.maxScale, Math.max(VP.minScale, newScale))
    if (clamped === v.scale || !Number.isFinite(clamped)) return v
    const world = VP.toWorld(v, anchor)
    return { scale: clamped, x: anchor.x - world.x * clamped, y: anchor.y - world.y * clamped }
  },
  zoomBy: (v: Viewport, factor: number, anchor: Point): Viewport => VP.zoomTo(v, v.scale * factor, anchor),

  /** Centers `world` in a canvas of `size`. */
  center: (v: Viewport, world: Point, size: Size): Viewport => ({
    scale: v.scale, x: size.width / 2 - world.x * v.scale, y: size.height / 2 - world.y * v.scale,
  }),

  /** Viewport showing `content`: zoom to fit (between `minFitScale` and 1) with `margin` around, centered. */
  fitting(content: Rect, size: Size, margin = 60, minFitScale = 0.4): Viewport {
    if (!(size.width > 0 && size.height > 0 && content.width > 0 && content.height > 0)) return VP.initial()
    const sx = (size.width - margin * 2) / content.width
    const sy = (size.height - margin * 2) / content.height
    const scale = Math.min(1, Math.max(minFitScale, Math.min(sx, sy)))
    if (content.width * scale <= size.width - margin * 2 && content.height * scale <= size.height - margin * 2) {
      return VP.center({ x: 0, y: 0, scale }, { x: R.midX(content), y: R.midY(content) }, size)
    }
    // Too big even at the minimum fit scale: start at the top-left corner of the content.
    return { scale, x: margin - content.x * scale, y: margin - content.y * scale }
  },
}

// MARK: - Card metrics and layout

/** Column constants of `LienzoCore.Geometry` (header, spacing, inset) and placement padding. */
export const COLUMN_HEADER = 44
export const COLUMN_SPACING = 8
export const COLUMN_INSET = 12
export const MIN_COLUMN_HEIGHT = 120
export const PLACEMENT_PADDING = 30
export const GRID_GAP = 40

export const CardMetrics = {
  minWidth: 120,
  /** Smallest side of a note with a look. */
  minElementSide: 40,
  maxWidth: 1600,
  /** Minimum rendered height of an auto-height card. */
  minAutoHeight: 40,

  /** Height of cards whose height does not depend on rendered content; null = auto (notes, links, refs). */
  fixedHeight(item: Item, width: number): number | null {
    if (itemLook(item)) return null
    // Images keep their aspect ratio when shown narrower (inside a column).
    if (item.kind === 'image' && item.h != null && item.w > 0) return (item.h * width) / item.w
    if (item.h != null) return item.h
    switch (item.kind) {
      case 'board': return 140
      case 'video': return (width * 9) / 16 + 56
      case 'image': return width * 0.75
      default: return null
    }
  },
}

/** World-space frames of every card of the current board, plus draw order and column membership. */
export class CanvasLayout {
  /** Frame of every live card, including cards inside columns. */
  readonly frames = new Map<string, Rect>()
  /** Back-to-front order: top-level cards by z, each column immediately followed by its children. */
  readonly drawOrder: string[] = []
  /** Column id of each card inside a column. */
  readonly columnOf = new Map<string, string>()
  /** Ordered children of each column. */
  readonly childrenOf = new Map<string, string[]>()
  /** Bounding box of all cards (null for an empty board). */
  contentBounds: Rect | null = null

  static readonly empty = new CanvasLayout([], new Map())

  /** `measured` holds rendered heights (world points) of auto-height cards. */
  constructor(items: Item[], measured: Map<string, number>) {
    const ids = new Set(items.map((i) => i.id))
    const children = new Map<string, Item[]>()
    const topLevel: Item[] = []
    for (const item of items) {
      if (item.parentItemId != null && ids.has(item.parentItemId)) {
        const list = children.get(item.parentItemId)
        if (list) list.push(item)
        else children.set(item.parentItemId, [item])
      } else topLevel.push(item)
    }
    // `items` arrive ordered by z then creation; keep that order for top-level cards.
    for (const item of topLevel) {
      const width = item.w
      if (item.kind === 'column') {
        const kids = (children.get(item.id) ?? []).slice().sort((a, b) => a.sortIndex - b.sortIndex || a.createdAt - b.createdAt)
        const innerWidth = Math.max(40, width - COLUMN_INSET * 2)
        let y = item.y + COLUMN_HEADER
        const kidIds: string[] = []
        for (const kid of kids) {
          const h = CanvasLayout.heightOf(kid, innerWidth, measured.get(kid.id))
          this.frames.set(kid.id, { x: item.x + COLUMN_INSET, y, width: innerWidth, height: h })
          y += h + COLUMN_SPACING
          kidIds.push(kid.id)
          this.columnOf.set(kid.id, item.id)
        }
        const stacked = Math.max(MIN_COLUMN_HEIGHT, y - item.y + COLUMN_INSET)
        this.frames.set(item.id, { x: item.x, y: item.y, width, height: item.h ?? stacked })
        this.childrenOf.set(item.id, kidIds)
        this.drawOrder.push(item.id, ...kidIds)
      } else {
        this.frames.set(item.id, { x: item.x, y: item.y, width, height: CanvasLayout.heightOf(item, width, measured.get(item.id)) })
        this.drawOrder.push(item.id)
      }
    }
    this.contentBounds = R.unionAll([...this.frames.values()])
  }

  /** Height of a non-column card rendered at `width`. */
  static heightOf(item: Item, width: number, measured: number | undefined): number {
    const fixed = CardMetrics.fixedHeight(item, width)
    if (fixed != null) return fixed
    const look = itemLook(item)
    // The stored height of an element is a minimum: it grows with its text, which is never cut.
    if (look && measured != null) return Math.max(item.h ?? ElementLook.minHeight(look, width, itemFontScale(item)), Math.ceil(measured))
    if (measured != null && measured > 0) return measured
    return estimatedHeight({ ...item, w: width })
  }

  frame(id: string): Rect | null {
    return this.frames.get(id) ?? null
  }

  /** Cards (any level) whose frame intersects `rect`, in draw order. */
  idsIntersecting(rect: Rect): string[] {
    return this.drawOrder.filter((id) => {
      const f = this.frames.get(id)
      return f != null && R.intersects(f, rect)
    })
  }

  /** Ids to render for a visible world rect: every card intersecting it, plus the children of visible columns. */
  visibleIds(rect: Rect): string[] {
    const result: string[] = []
    for (const id of this.drawOrder) {
      const f = this.frames.get(id)
      if (!f) continue
      const column = this.columnOf.get(id)
      if (column != null) {
        const cf = this.frames.get(column)
        if (cf && R.intersects(cf, rect)) result.push(id)
      } else if (R.intersects(f, rect)) result.push(id)
    }
    return result
  }

  /** Topmost card containing `point`, skipping `excluded` ids and cards rejected by `accept`. */
  topmostItem(point: Point, excluded: ReadonlySet<string> = new Set(), accept: (id: string) => boolean = () => true): string | null {
    for (let i = this.drawOrder.length - 1; i >= 0; i--) {
      const id = this.drawOrder[i]
      if (excluded.has(id)) continue
      const column = this.columnOf.get(id)
      if (column != null && excluded.has(column)) continue
      const f = this.frames.get(id)
      if (f && R.contains(f, point) && accept(id)) return id
    }
    return null
  }

  /** Insertion index inside `columnId` for a card dropped at world `y`, ignoring `excluded` cards. */
  insertionIndex(columnId: string, y: number, excluded: ReadonlySet<string>): number {
    let index = 0
    for (const kid of (this.childrenOf.get(columnId) ?? []).filter((k) => !excluded.has(k))) {
      const f = this.frames.get(kid)
      if (!f) continue
      if (y > R.midY(f)) index += 1
      else break
    }
    return index
  }

  /** World y of the insertion line drawn for `index` in a column (drop indicator). */
  insertionLineY(columnId: string, index: number, excluded: ReadonlySet<string>): number | null {
    const column = this.frames.get(columnId)
    if (!column) return null
    const kids = (this.childrenOf.get(columnId) ?? []).filter((k) => !excluded.has(k)).map((k) => this.frames.get(k)).filter((f): f is Rect => f != null)
    if (kids.length === 0) return column.y + COLUMN_HEADER - COLUMN_SPACING / 2
    if (index < kids.length) return kids[index].y - COLUMN_SPACING / 2
    return R.maxY(kids[kids.length - 1]) + COLUMN_SPACING / 2
  }
}

// MARK: - Connections

export interface Segment { start: Point; end: Point }

export const ConnectionGeometry = {
  /** Gap between a card border and the arrow ends. */
  gap: 4,

  /** Straight segment between the borders of two rects along the line joining their centers; null when they overlap. */
  segment(a: Rect, b: Rect, gap = 4): Segment | null {
    const ca = { x: R.midX(a), y: R.midY(a) }
    const cb = { x: R.midX(b), y: R.midY(b) }
    if (!(Math.hypot(cb.x - ca.x, cb.y - ca.y) > 1)) return null
    const start = ConnectionGeometry.borderPoint(a, cb, gap)
    const end = ConnectionGeometry.borderPoint(b, ca, gap)
    // When the rects overlap the border points cross; skip the arrow.
    const along = (end.x - start.x) * (cb.x - ca.x) + (end.y - start.y) * (cb.y - ca.y)
    return along > 2 ? { start, end } : null
  },

  /** Point where the ray from the center of `rect` toward `target` leaves the rect, pushed `gap` further. */
  borderPoint(rect: Rect, target: Point, gap: number): Point {
    const c = { x: R.midX(rect), y: R.midY(rect) }
    const dx = target.x - c.x
    const dy = target.y - c.y
    const length = Math.hypot(dx, dy)
    if (!(length > 0)) return c
    const tx = dx === 0 ? Infinity : rect.width / 2 / Math.abs(dx)
    const ty = dy === 0 ? Infinity : rect.height / 2 / Math.abs(dy)
    const t = Math.min(tx, ty)
    return { x: c.x + dx * t + (dx / length) * gap, y: c.y + dy * t + (dy / length) * gap }
  },

  /** Distance from `p` to the segment `a`–`b`. */
  distance(p: Point, a: Point, b: Point): number {
    const dx = b.x - a.x
    const dy = b.y - a.y
    const lengthSquared = dx * dx + dy * dy
    if (!(lengthSquared > 0)) return Math.hypot(p.x - a.x, p.y - a.y)
    const t = Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
    return Math.hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
  },

  /** Points of a triangle arrowhead with its tip at `tip`, pointing away from `from`. */
  arrowHead(tip: Point, from: Point, size: number): string {
    const angle = Math.atan2(tip.y - from.y, tip.x - from.x)
    const spread = Math.PI / 7
    const p1 = { x: tip.x - size * Math.cos(angle - spread), y: tip.y - size * Math.sin(angle - spread) }
    const p2 = { x: tip.x - size * Math.cos(angle + spread), y: tip.y - size * Math.sin(angle + spread) }
    return `${tip.x},${tip.y} ${p1.x},${p1.y} ${p2.x},${p2.y}`
  },
}

// MARK: - Free placement near the visible center

const FREE_ORIGIN_STEP = 20
const FREE_ORIGIN_RINGS = 120

/** Origin for a new card of `size` near `center` that does not overlap `occupied` (searching outward in rings). */
export function freeOrigin(size: Size, center: Point, occupied: Rect[], padding = PLACEMENT_PADDING): Point {
  const start = { x: Math.round(center.x - size.width / 2), y: Math.round(center.y - size.height / 2) }
  const reachPad = FREE_ORIGIN_RINGS * FREE_ORIGIN_STEP + padding
  const reach = R.inset({ ...start, ...size }, -reachPad, -reachPad)
  const nearby = occupied.filter((o) => R.intersects(o, reach))
  const isFree = (origin: Point) => {
    const padded = R.inset({ ...origin, ...size }, -padding, -padding)
    return !nearby.some((o) => R.intersects(o, padded))
  }
  if (isFree(start)) return start
  for (let ring = 1; ring <= FREE_ORIGIN_RINGS; ring++) {
    let best: { origin: Point; distance: number } | null = null
    for (let dy = -ring; dy <= ring; dy++) {
      const dxs = Math.abs(dy) === ring ? Array.from({ length: ring * 2 + 1 }, (_, i) => i - ring) : [-ring, ring]
      for (const dx of dxs) {
        const distance = Math.sqrt(dx * dx + dy * dy)
        if (best && best.distance <= distance) continue
        const candidate = { x: start.x + dx * FREE_ORIGIN_STEP, y: start.y + dy * FREE_ORIGIN_STEP }
        if (isFree(candidate)) best = { origin: candidate, distance }
      }
    }
    if (best) return best.origin
  }
  const bottom = occupied.length ? Math.max(...occupied.map(R.maxY)) : start.y
  return { x: start.x, y: Math.round(bottom + padding + GRID_GAP) }
}
