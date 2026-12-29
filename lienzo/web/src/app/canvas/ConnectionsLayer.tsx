// Arrows between cards, drawn on one <canvas> (twin of ConnectionsLayer.swift); labels are DOM chips above it.
import { effect } from '@preact/signals'
import { useEffect, useRef } from 'preact/hooks'
import type { ConnectionPoint, ItemColor } from '../../core'
import { useApp } from '../context'
import type { Point } from '../geometry'
import { ConnectionGeometry, R, VP } from '../geometry'
import type { AppModel } from '../model'

function cssVar(el: Element, name: string): string {
  return getComputedStyle(el).getPropertyValue(name).trim() || '#888'
}

export function connectionColor(el: Element, color: ItemColor | null, selected: boolean): string {
  if (selected) return cssVar(el, '--selection')
  return color ? cssVar(el, `--accent-${color}`) : cssVar(el, '--connection')
}

/** Strokes `line` (already trimmed at the base of the head) and fills the head at `end`, along the last stretch. */
function drawArrow(ctx: CanvasRenderingContext2D, line: readonly ConnectionPoint[], start: Point, end: Point, lineWidth: number, head: number, dash: number[]) {
  ctx.lineWidth = lineWidth
  ctx.setLineDash(dash)
  ctx.lineCap = dash.length === 2 && dash[0] <= 1 ? 'round' : 'butt'
  ctx.lineJoin = 'round'
  ctx.beginPath()
  line.forEach((p, i) => (i === 0 ? ctx.moveTo(p.x, p.y) : ctx.lineTo(p.x, p.y)))
  ctx.stroke()
  ctx.setLineDash([])
  const last = line[line.length - 1]
  const base = last.x === end.x && last.y === end.y ? start : last
  const angle = Math.atan2(end.y - base.y, end.x - base.x)
  ctx.beginPath()
  ctx.moveTo(end.x, end.y)
  ctx.lineTo(end.x - Math.cos(angle - 0.45) * head, end.y - Math.sin(angle - 0.45) * head)
  ctx.lineTo(end.x - Math.cos(angle + 0.45) * head, end.y - Math.sin(angle + 0.45) * head)
  ctx.closePath()
  ctx.fill()
}

/** The straight arrow of a connection being dragged; the line stops at the base of the head. */
function drawStraightArrow(ctx: CanvasRenderingContext2D, start: Point, end: Point, lineWidth: number, head: number, dash: number[]) {
  const angle = Math.atan2(end.y - start.y, end.x - start.x)
  const base = { x: end.x - Math.cos(angle) * head * 0.8, y: end.y - Math.sin(angle) * head * 0.8 }
  drawArrow(ctx, [start, base], start, end, lineWidth, head, dash)
}

/** The connections of the open board with their arrows in screen coordinates. */
export function connectionRoutes(app: AppModel) {
  const doc = app.doc.value
  if (!doc) return []
  const out = []
  for (const connection of doc.snapshot.connections) {
    const route = app.connectionRoute(connection)
    if (route) out.push({ connection, route })
  }
  return out
}

export function ConnectionsCanvas() {
  const app = useApp()
  const ref = useRef<HTMLCanvasElement>(null)
  useEffect(() => {
    const canvas = ref.current
    if (!canvas) return
    let frame = 0
    const draw = () => {
      frame = 0
      const size = app.canvasSize.peek()
      const dpr = Math.min(window.devicePixelRatio || 1, 3)
      const w = Math.max(1, Math.round(size.width * dpr))
      const h = Math.max(1, Math.round(size.height * dpr))
      if (canvas.width !== w || canvas.height !== h) {
        canvas.width = w
        canvas.height = h
      }
      const ctx = canvas.getContext('2d')
      if (!ctx) return
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
      ctx.clearRect(0, 0, size.width, size.height)
      const scale = app.viewport.peek().scale
      const lineWidth = Math.max(0.4, 1.6 * scale) // Arrows shrink and grow with the cards.
      const head = Math.max(1.5, 10 * scale)
      const selectedId = app.selectedConnectionId.peek()
      const bounds = { x: -40, y: -40, width: size.width + 80, height: size.height + 80 }
      for (const { connection, route } of connectionRoutes(app)) {
        const box = route.bounds
        if (!R.intersects(R.inset({ x: box.x, y: box.y, width: box.w, height: box.h }, -1, -1), bounds)) continue
        const selected = connection.id === selectedId
        const color = connectionColor(canvas, connection.color, selected)
        ctx.strokeStyle = color
        ctx.fillStyle = color
        const dash = connection.style === 'dashed' ? [8 * scale, 5 * scale] : connection.style === 'dotted' ? [0.01, 5 * scale] : []
        drawArrow(ctx, route.trimmed(head * 0.8), route.start, route.end, selected ? lineWidth + 1 : lineWidth, head, dash)
      }
      const connect = app.connectDrag.peek()
      if (connect) {
        const from = app.displayFrame(connect.fromId)
        if (from) {
          const v = app.viewport.peek()
          const fromRect = VP.rectToScreen(v, from)
          const target = connect.targetId ? app.displayFrame(connect.targetId) : null
          const segment = target
            ? ConnectionGeometry.segment(fromRect, VP.rectToScreen(v, target))
            : { start: ConnectionGeometry.borderPoint(fromRect, connect.pointer, ConnectionGeometry.gap), end: connect.pointer }
          if (segment && !R.contains(fromRect, connect.pointer)) {
            const color = cssVar(canvas, '--selection')
            ctx.strokeStyle = color
            ctx.fillStyle = color
            drawStraightArrow(ctx, segment.start, segment.end, lineWidth + 0.5, head, target ? [] : [6, 4])
          }
        }
      }
    }
    const dispose = effect(() => {
      // Subscriptions: everything the drawing depends on.
      void app.doc.value; void app.layout.value; void app.viewport.value; void app.canvasSize.value
      void app.drag.value; void app.nudge.value; void app.resize.value; void app.connectDrag.value
      void app.selectedConnectionId.value; void app.themeRevision.value
      if (!frame) frame = requestAnimationFrame(draw)
    })
    return () => {
      dispose()
      if (frame) cancelAnimationFrame(frame)
    }
  }, [app])
  return <canvas ref={ref} class="connections-canvas" aria-hidden="true" />
}

/** Label chips and the label editor, halfway along each arrow. */
export function ConnectionLabels() {
  const app = useApp()
  const editing = app.labelEditing.value
  const selectedId = app.selectedConnectionId.value
  const size = app.canvasSize.value
  const scale = app.viewport.value.scale
  const chips = []
  for (const { connection, route } of connectionRoutes(app)) {
    const isEditing = editing?.connectionId === connection.id
    const label = connection.label
    if (!isEditing && !label) continue
    const mid = route.midpoint
    if (!isEditing && (mid.x < -100 || mid.y < -40 || mid.x > size.width + 100 || mid.y > size.height + 40)) continue
    const style = { left: `${mid.x}px`, top: `${mid.y}px` }
    chips.push(isEditing ? (
      <LabelEditor key={connection.id} style={style} />
    ) : (
      <div key={connection.id} class={`connection-label${connection.id === selectedId ? ' selected' : ''}${connection.color ? ` accent-${connection.color}` : ''}`}
        style={{ ...style, transform: `translate(-50%, -50%) scale(${scale})` }} data-testid={`connection.label.${connection.id}`}>{label}</div>
    ))
  }
  return <div class="connection-labels">{chips}</div>
}

function LabelEditor({ style }: { style: { left: string; top: string } }) {
  const app = useApp()
  const ref = useRef<HTMLInputElement>(null)
  useEffect(() => {
    ref.current?.focus({ preventScroll: true })
    ref.current?.select()
  }, [])
  const editing = app.labelEditing.value
  return (
    <input
      ref={ref}
      class="connection-label editor"
      style={style}
      data-interactive
      data-testid="connection.labelEditor"
      aria-label="Etiqueta de la conexión"
      placeholder="Etiqueta"
      size={Math.max(8, (editing?.text.length ?? 0) + 1)}
      value={editing?.text ?? ''}
      onInput={(e) => {
        const current = app.labelEditing.value
        if (current) app.labelEditing.value = { ...current, text: (e.currentTarget as HTMLInputElement).value }
      }}
      onKeyDown={(e) => {
        e.stopPropagation()
        if (e.isComposing || e.keyCode === 229) return
        if (e.key === 'Enter' || e.key === 'Escape') { e.preventDefault(); app.commitLabelEditing() }
      }}
      onBlur={() => app.commitLabelEditing()}
      onPaste={(e) => e.stopPropagation()}
    />
  )
}
