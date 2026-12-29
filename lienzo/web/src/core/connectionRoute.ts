// Port of LienzoCore `ConnectionRoute.swift` / `ConnectionRoute.kt` (pinned by conformance/pure/connections.json).
import { Rect } from './geometry'
import { ElementLook } from './elements'
import type { ConnectionPoint, ConnectionShape } from './models'
import { MAX_CONNECTION_POINTS } from './models'

/** Ready-made forms of a connection: C, S and U curves; L, Z and U elbows. */
export type ConnectionPreset = 'straight' | 'curveC' | 'curveS' | 'curveU' | 'elbowL' | 'elbowZ' | 'elbowU'
export const connectionPresetShape: Record<ConnectionPreset, ConnectionShape> = {
  straight: 'straight', curveC: 'curved', curveS: 'curved', curveU: 'curved', elbowL: 'elbow', elbowZ: 'elbow', elbowU: 'elbow',
}
export function connectionPresetFrom(raw: string | null | undefined): ConnectionPreset | null {
  return raw != null && Object.prototype.hasOwnProperty.call(connectionPresetShape, raw) ? (raw as ConnectionPreset) : null
}

/** A draggable handle: bend point `vertices[index]`, or the stretch `pieces[index]`, which bends when dragged. */
export interface ConnectionHandle {
  kind: 'vertex' | 'stretch'
  index: number
  position: ConnectionPoint
}

export interface ConnectionBend {
  shape: ConnectionShape
  points: ConnectionPoint[] | null
}

/** Gap between a card border and the arrow ends. */
export const CONNECTION_GAP = 4
/** Radius of the rounded corners of an elbow (board units). */
const CORNER_RADIUS = 14
/** How far a U passes from the cards (board units). */
const U_MARGIN = 60
const CURVE_STEPS = 24
const CORNER_STEPS = 8

/**
 * Drawn path of a connection between two card frames: a polyline (curves and rounded corners are flattened), so
 * drawing, hit testing, the label position and trimming all use the same line. Works in any coordinate space:
 * frames, `vertices` and `scale` (points of that space per board unit) go together.
 */
export class ConnectionRoute {
  /** The whole polyline, from the source card to the target card. */
  readonly line: ConnectionPoint[]
  readonly length: number

  private constructor(
    readonly shape: ConnectionShape,
    private readonly from: Rect,
    private readonly to: Rect,
    private readonly scale: number,
    /** Bend points in the space of the frames, automatic ones included. */
    readonly vertices: ConnectionPoint[],
    /** The line between consecutive bend points (each starts where the last ended). */
    readonly pieces: ConnectionPoint[][],
  ) {
    this.line = pieces.flatMap((p, i) => (i === 0 ? p : p.slice(1)))
    this.length = lengthOf(this.line)
  }

  /**
   * Route between two card frames. `points` are the stored bend points (relative to the midpoint between both
   * centers, board units). `fromLook`, `toLook`: looks of the cards; arrows touch the outline of a shape, not its box.
   * Null when nothing sensible can be drawn: overlapping cards without bend points.
   */
  static between(
    from: Rect, to: Rect, shape: ConnectionShape, points: readonly ConnectionPoint[] | null = null, gap = CONNECTION_GAP, scale = 1,
    fromLook: ElementLook | null = null, toLook: ElementLook | null = null,
  ): ConnectionRoute | null {
    const mid = middle(from, to)
    let vertices: ConnectionPoint[]
    if (shape === 'straight') vertices = []
    else if (points && points.length > 0) vertices = points.map((p) => ({ x: mid.x + p.x * scale, y: mid.y + p.y * scale }))
    else if (shape === 'curved') vertices = arcVertices(from, to, gap, fromLook, toLook)
    else vertices = stepVertices(from, to, scale)
    if (vertices.length === 0) {
      const segment = straightSegment(from, to, gap, fromLook, toLook)
      return segment ? new ConnectionRoute(shape, from, to, scale, vertices, [segment]) : null
    }
    const nodes = [attach(shape, from, vertices[0], gap, fromLook), ...vertices, attach(shape, to, vertices[vertices.length - 1], gap, toLook)]
    const pieces = shape === 'curved' ? curvePieces(nodes) : elbowPieces(nodes, CORNER_RADIUS * scale)
    return new ConnectionRoute(shape, from, to, scale, vertices, pieces)
  }

  /** Bend points (relative, as stored) of `preset` between two card frames in board units; null = none. */
  static presetPoints(preset: ConnectionPreset, from: Rect, to: Rect): ConnectionPoint[] | null {
    const a = center(from)
    const b = center(to)
    let vertices: ConnectionPoint[] = []
    switch (preset) {
      // Automatic bends: they are computed again whenever the cards move.
      case 'straight': case 'curveC': case 'elbowZ': break
      case 'curveS': {
        const segment = straightSegment(from, to, CONNECTION_GAP)
        if (!segment) return null
        const [s, e] = segment
        const l = dist(s, e)
        const off = Math.max(l, 60) * 0.25
        const nx = ((e.y - s.y) / l) * off
        const ny = (-(e.x - s.x) / l) * off
        const p = lerp(s, e, 0.3)
        const q = lerp(s, e, 0.7)
        vertices = [{ x: p.x + nx, y: p.y + ny }, { x: q.x - nx, y: q.y - ny }]
        break
      }
      case 'curveU': case 'elbowU':
        if (Math.abs(b.x - a.x) >= Math.abs(b.y - a.y)) {
          const y = Math.max(Rect.maxY(from), Rect.maxY(to)) + U_MARGIN
          vertices = [{ x: a.x, y }, { x: b.x, y }]
        } else {
          const x = Math.max(Rect.maxX(from), Rect.maxX(to)) + U_MARGIN
          vertices = [{ x, y: a.y }, { x, y: b.y }]
        }
        break
      case 'elbowL': {
        const corner = { x: b.x, y: a.y }
        const other = { x: a.x, y: b.y }
        if (isOutside(corner, from) && isOutside(corner, to)) vertices = [corner]
        else if (isOutside(other, from) && isOutside(other, to)) vertices = [other]
        break
      }
    }
    return vertices.length === 0 ? null : relative(vertices, from, to, 1)
  }

  get start(): ConnectionPoint { return this.line[0] }
  get end(): ConnectionPoint { return this.line[this.line.length - 1] }
  /** Halfway along the line: where the label goes. */
  get midpoint(): ConnectionPoint { return pointAlong(this.line, this.length / 2) }

  distance(x: number, y: number): number {
    let best = Infinity
    for (let i = 1; i < this.line.length; i++) best = Math.min(best, segmentDistance(x, y, this.line[i - 1], this.line[i]))
    return best
  }

  /** Bounding box of the line (it may leave the box of both cards). */
  get bounds(): Rect {
    let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity
    for (const p of this.line) {
      minX = Math.min(minX, p.x); minY = Math.min(minY, p.y)
      maxX = Math.max(maxX, p.x); maxY = Math.max(maxY, p.y)
    }
    return { x: minX, y: minY, w: maxX - minX, h: maxY - minY }
  }

  /** The line without its last `distance` (room for the arrowhead); whole when it is shorter than that. */
  trimmed(distance: number): ConnectionPoint[] {
    if (this.length <= distance) return this.line
    const target = this.length - distance
    const out = [this.line[0]]
    let done = 0
    for (let i = 1; i < this.line.length; i++) {
      const a = this.line[i - 1]
      const b = this.line[i]
      const d = dist(a, b)
      if (done + d >= target) {
        out.push(lerp(a, b, d > 0 ? (target - done) / d : 0))
        return out
      }
      done += d
      out.push(b)
    }
    return out
  }

  /**
   * Handles to show on a selected connection. Stretches shorter than `minLength` get none; with `avoidsLabel` the
   * handle of the stretch under the label moves away from it.
   */
  handles(minLength: number, avoidsLabel: boolean): ConnectionHandle[] {
    const out: ConnectionHandle[] = this.vertices.map((position, index) => ({ kind: 'vertex', index, position }))
    if (this.vertices.length >= MAX_CONNECTION_POINTS) return out
    let before = 0
    this.pieces.forEach((piece, index) => {
      const l = lengthOf(piece)
      if (l >= minLength) {
        const hidden = avoidsLabel && Math.abs(before + l / 2 - this.length / 2) < l / 4
        out.push({ kind: 'stretch', index, position: pointAlong(piece, hidden ? l / 4 : l / 2) })
      }
      before += l
    })
    return out
  }

  /**
   * Shape and bend points (relative, as stored) after dragging a handle of this route to (x, y). A straight arrow
   * becomes a curve. On an elbow, bend points align with their neighbours within `snap`, and a horizontal or
   * vertical stretch between two corners moves as a whole.
   */
  dragging(kind: ConnectionHandle['kind'], index: number, x: number, y: number, snap: number): ConnectionBend {
    const v = [...this.vertices]
    const shape: ConnectionShape = this.shape === 'straight' ? 'curved' : this.shape
    const result = (): ConnectionBend => ({ shape, points: relative(v, this.from, this.to, this.scale) })
    if (kind === 'stretch') {
      if (this.shape === 'elbow' && index > 0 && index < v.length) {
        const a = v[index - 1]
        const b = v[index]
        if (Math.abs(a.x - b.x) < 0.5 * this.scale) {
          v[index - 1] = { x, y: a.y }
          v[index] = { x, y: b.y }
          return result()
        }
        if (Math.abs(a.y - b.y) < 0.5 * this.scale) {
          v[index - 1] = { x: a.x, y }
          v[index] = { x: b.x, y }
          return result()
        }
      }
      v.splice(Math.min(index, v.length), 0, { x, y })
    } else {
      if (index < 0 || index >= v.length) return result()
      v[index] = { x, y }
    }
    if (shape === 'elbow') {
      const neighbours = [index > 0 ? v[index - 1] : center(this.from), index + 1 < v.length ? v[index + 1] : center(this.to)]
      v[index] = { x: snapped(x, neighbours.map((n) => n.x), snap), y: snapped(y, neighbours.map((n) => n.y), snap) }
    }
    return result()
  }

  /** Shape and bend points (relative) without bend point `index`; without bends the arrow is straight again. */
  removingVertex(index: number): ConnectionBend {
    const v = this.vertices.filter((_, i) => i !== index)
    return v.length === 0 ? { shape: 'straight', points: null } : { shape: this.shape, points: relative(v, this.from, this.to, this.scale) }
  }
}

// MARK: - Geometry

function relative(points: ConnectionPoint[], from: Rect, to: Rect, scale: number): ConnectionPoint[] {
  const mid = middle(from, to)
  return points.map((p) => ({ x: rounded((p.x - mid.x) / scale), y: rounded((p.y - mid.y) / scale) }))
}

/** To half a board unit: the midpoint of two centers often falls on one. */
function rounded(v: number): number { return Math.floor(v * 2 + 0.5) / 2 }

function center(r: Rect): ConnectionPoint { return { x: r.x + r.w / 2, y: r.y + r.h / 2 } }

function middle(from: Rect, to: Rect): ConnectionPoint { return lerp(center(from), center(to), 0.5) }

function lerp(a: ConnectionPoint, b: ConnectionPoint, t: number): ConnectionPoint {
  return { x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t }
}

function dist(a: ConnectionPoint, b: ConnectionPoint): number {
  const dx = b.x - a.x
  const dy = b.y - a.y
  return Math.sqrt(dx * dx + dy * dy)
}

function lengthOf(line: readonly ConnectionPoint[]): number {
  let l = 0
  for (let i = 1; i < line.length; i++) l += dist(line[i - 1], line[i])
  return l
}

function pointAlong(line: readonly ConnectionPoint[], distance: number): ConnectionPoint {
  let left = distance
  for (let i = 1; i < line.length; i++) {
    const d = dist(line[i - 1], line[i])
    if (d > 0 && left <= d) return lerp(line[i - 1], line[i], left / d)
    left -= d
  }
  return line[line.length - 1]
}

function segmentDistance(x: number, y: number, a: ConnectionPoint, b: ConnectionPoint): number {
  const dx = b.x - a.x
  const dy = b.y - a.y
  const l2 = dx * dx + dy * dy
  const t = l2 > 0 ? Math.max(0, Math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / l2)) : 0
  return dist({ x, y }, { x: a.x + t * dx, y: a.y + t * dy })
}

function snapped(v: number, targets: number[], snap: number): number {
  let best = v
  let gap = snap
  for (const t of targets) {
    if (Math.abs(t - v) <= gap) { best = t; gap = Math.abs(t - v) }
  }
  return best
}

function isOutside(p: ConnectionPoint, r: Rect): boolean {
  return p.x < r.x || p.x > Rect.maxX(r) || p.y < r.y || p.y > Rect.maxY(r)
}

/** Where the ray from the center of `r` toward `target` leaves it, pushed `gap` further. */
function borderPoint(r: Rect, target: ConnectionPoint, gap: number, look: ElementLook | null): ConnectionPoint {
  const c = center(r)
  const dx = target.x - c.x
  const dy = target.y - c.y
  const l = Math.sqrt(dx * dx + dy * dy)
  if (l <= 0) return c
  const tx = dx === 0 ? Infinity : r.w / 2 / Math.abs(dx)
  const ty = dy === 0 ? Infinity : r.h / 2 / Math.abs(dy)
  const t = Math.min(tx, ty)
  const border = outlinePoint(look, r, { x: c.x + dx * t, y: c.y + dy * t }, c)
  return { x: border.x + (dx / l) * gap, y: border.y + (dy / l) * gap }
}

/** Where the segment from the border of `r` to `inner` enters the outline of `look`; `outer` when `inner` is outside. */
function outlinePoint(look: ElementLook | null, r: Rect, outer: ConnectionPoint, inner: ConnectionPoint): ConnectionPoint {
  if (!look || !ElementLook.hasOwnBorder(look)) return outer
  const c = center(r)
  const inside = (p: ConnectionPoint) => ElementLook.contains(look, p.x - c.x, p.y - c.y, r.w, r.h)
  if (!inside(inner)) return outer
  let out = 0
  let into = 1
  for (let i = 0; i < 30; i++) {
    const m = (out + into) / 2
    if (inside(lerp(outer, inner, m))) into = m
    else out = m
  }
  return lerp(outer, inner, into)
}

/** End of the arrow at `r` when its first bend is `p`. An elbow leaves the side facing the bend at a right angle. */
function attach(shape: ConnectionShape, r: Rect, p: ConnectionPoint, gap: number, look: ElementLook | null): ConnectionPoint {
  if (shape === 'elbow') {
    const c = center(r)
    if (p.x >= r.x && p.x <= Rect.maxX(r)) {
      if (p.y < r.y) return { x: p.x, y: outlinePoint(look, r, { x: p.x, y: r.y }, { x: p.x, y: c.y }).y - gap }
      if (p.y > Rect.maxY(r)) return { x: p.x, y: outlinePoint(look, r, { x: p.x, y: Rect.maxY(r) }, { x: p.x, y: c.y }).y + gap }
    } else if (p.y >= r.y && p.y <= Rect.maxY(r)) {
      const left = p.x < r.x
      const side = outlinePoint(look, r, { x: left ? r.x : Rect.maxX(r), y: p.y }, { x: c.x, y: p.y }).x
      return { x: left ? side - gap : side + gap, y: p.y }
    }
  }
  return borderPoint(r, p, gap, look)
}

/** Segment between the borders along the line joining the centers; null when the cards overlap. */
function straightSegment(
  from: Rect, to: Rect, gap: number, fromLook: ElementLook | null = null, toLook: ElementLook | null = null,
): [ConnectionPoint, ConnectionPoint] | null {
  const a = center(from)
  const b = center(to)
  if (dist(a, b) <= 1) return null
  const start = borderPoint(from, b, gap, fromLook)
  const end = borderPoint(to, a, gap, toLook)
  // When the frames overlap the border points cross.
  if ((end.x - start.x) * (b.x - a.x) + (end.y - start.y) * (b.y - a.y) <= 2) return null
  return [start, end]
}

/** Automatic bend of a curve (C): halfway, to the left of the arrow's direction. */
function arcVertices(from: Rect, to: Rect, gap: number, fromLook: ElementLook | null, toLook: ElementLook | null): ConnectionPoint[] {
  const segment = straightSegment(from, to, gap, fromLook, toLook)
  if (!segment) return []
  const [s, e] = segment
  const m = lerp(s, e, 0.5)
  return [{ x: m.x + (e.y - s.y) * 0.25, y: m.y - (e.x - s.x) * 0.25 }]
}

/** Automatic corners of an elbow (Z): halfway between the facing sides; none when the cards are aligned. */
function stepVertices(from: Rect, to: Rect, scale: number): ConnectionPoint[] {
  const a = center(from)
  const b = center(to)
  const gapX = Math.max(to.x - Rect.maxX(from), from.x - Rect.maxX(to))
  const gapY = Math.max(to.y - Rect.maxY(from), from.y - Rect.maxY(to))
  const room = 12 * scale
  if (gapX >= gapY) {
    if (gapX < room || Math.abs(b.y - a.y) < scale) return []
    const x = b.x > a.x ? (Rect.maxX(from) + to.x) / 2 : (Rect.maxX(to) + from.x) / 2
    return [{ x, y: a.y }, { x, y: b.y }]
  }
  if (gapY < room || Math.abs(b.x - a.x) < scale) return []
  const y = b.y > a.y ? (Rect.maxY(from) + to.y) / 2 : (Rect.maxY(to) + from.y) / 2
  return [{ x: a.x, y }, { x: b.x, y }]
}

/** Smooth curve through `nodes`: cubic stretches whose tangent at each inner node bisects its two stretches. */
function curvePieces(nodes: ConnectionPoint[]): ConnectionPoint[][] {
  const last = nodes.length - 1
  const tangent = (i: number): ConnectionPoint => {
    const before = dist(nodes[i - 1], nodes[i])
    const after = dist(nodes[i], nodes[i + 1])
    if (before <= 0 || after <= 0) return { x: 0, y: 0 }
    const x = (nodes[i].x - nodes[i - 1].x) / before + (nodes[i + 1].x - nodes[i].x) / after
    const y = (nodes[i].y - nodes[i - 1].y) / before + (nodes[i + 1].y - nodes[i].y) / after
    const l = Math.sqrt(x * x + y * y)
    return l <= 1e-9 ? { x: 0, y: 0 } : { x: x / l, y: y / l }
  }
  return nodes.slice(0, last).map((p, i) => {
    const q = nodes[i + 1]
    const reach = dist(p, q) * 0.38
    const out = i > 0 ? tangent(i) : null
    const into = i + 1 < last ? tangent(i + 1) : null
    const near = out ? { x: p.x + out.x * reach, y: p.y + out.y * reach } : null
    const far = into ? { x: q.x - into.x * reach, y: q.y - into.y * reach } : null
    // The ends have no direction of their own: they aim at the other control point.
    const c1 = near ?? lerp(p, far ?? q, 0.5)
    const c2 = far ?? lerp(q, c1, 0.5)
    return Array.from({ length: CURVE_STEPS + 1 }, (_, k) => {
      const t = k / CURVE_STEPS
      const u = 1 - t
      return {
        x: u * u * u * p.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * q.x,
        y: u * u * u * p.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * q.y,
      }
    })
  })
}

/** Straight stretches through `nodes` with rounded corners; each corner is split between its two stretches. */
function elbowPieces(nodes: ConnectionPoint[], radius: number): ConnectionPoint[][] {
  const pieces: ConnectionPoint[][] = []
  let piece = [nodes[0]]
  for (let i = 1; i < nodes.length - 1; i++) {
    const v = nodes[i]
    const before = dist(nodes[i - 1], v)
    const after = dist(v, nodes[i + 1])
    const r = Math.min(radius, Math.min(before, after) / 2)
    if (r <= 0) {
      piece.push(v)
      pieces.push(piece)
      piece = [v]
      continue
    }
    const p = lerp(v, nodes[i - 1], r / before)
    const q = lerp(v, nodes[i + 1], r / after)
    for (let k = 0; k <= CORNER_STEPS; k++) {
      const t = k / CORNER_STEPS
      const u = 1 - t
      const c = { x: u * u * p.x + 2 * u * t * v.x + t * t * q.x, y: u * u * p.y + 2 * u * t * v.y + t * t * q.y }
      piece.push(c)
      if (k === CORNER_STEPS / 2) {
        pieces.push(piece)
        piece = [c]
      }
    }
  }
  piece.push(nodes[nodes.length - 1])
  pieces.push(piece)
  return pieces
}
