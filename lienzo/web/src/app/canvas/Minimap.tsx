// Overview of the board in a corner (twin of MinimapView.swift): cards, the visible area, click or drag to move.
import { effect } from '@preact/signals'
import { useEffect, useRef } from 'preact/hooks'
import { useApp } from '../context'
import type { Point, Rect } from '../geometry'
import { R, VP } from '../geometry'
import type { AppModel } from '../model'

const WIDTH = 190
const HEIGHT = 124
const PADDING = 8

function geometry(app: AppModel): { world: Rect; scale: number; offset: Point } | null {
  const content = app.layout.peek().contentBounds
  if (!content) return null
  const visible = VP.visibleWorldRect(app.viewport.peek(), app.canvasSize.peek())
  const world = R.union(content, visible)
  if (!(world.width > 0 && world.height > 0)) return null
  const scale = Math.min((WIDTH - PADDING * 2) / world.width, (HEIGHT - PADDING * 2) / world.height)
  return {
    world, scale,
    offset: { x: (WIDTH - world.width * scale) / 2 - world.x * scale, y: (HEIGHT - world.height * scale) / 2 - world.y * scale },
  }
}

export function Minimap() {
  const app = useApp()
  const ref = useRef<HTMLCanvasElement>(null)
  const hasContent = app.layout.value.contentBounds != null

  useEffect(() => {
    const canvas = ref.current
    if (!canvas) return
    let frame = 0
    const draw = () => {
      frame = 0
      const dpr = Math.min(window.devicePixelRatio || 1, 3)
      if (canvas.width !== WIDTH * dpr) {
        canvas.width = WIDTH * dpr
        canvas.height = HEIGHT * dpr
      }
      const ctx = canvas.getContext('2d')
      if (!ctx) return
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
      ctx.clearRect(0, 0, WIDTH, HEIGHT)
      const g = geometry(app)
      if (!g) return
      const style = getComputedStyle(canvas)
      const layout = app.layout.peek()
      const selected = app.selectionSet.peek()
      const map = (r: Rect): Rect => ({ x: r.x * g.scale + g.offset.x, y: r.y * g.scale + g.offset.y, width: r.width * g.scale, height: r.height * g.scale })
      const cardColor = style.getPropertyValue('--minimap-card').trim() || '#bbb'
      const selectionColor = style.getPropertyValue('--selection').trim() || '#06c'
      for (const id of layout.drawOrder) {
        if (layout.columnOf.has(id)) continue
        const frame = app.displayFrame(id)
        if (!frame) continue
        const r = map(frame)
        ctx.fillStyle = selected.has(id) ? selectionColor : cardColor
        ctx.fillRect(r.x, r.y, Math.max(1.5, r.width), Math.max(1.5, r.height))
      }
      const view = map(VP.visibleWorldRect(app.viewport.peek(), app.canvasSize.peek()))
      ctx.strokeStyle = selectionColor
      ctx.lineWidth = 1.5
      ctx.globalAlpha = 0.12
      ctx.fillStyle = selectionColor
      ctx.fillRect(view.x, view.y, view.width, view.height)
      ctx.globalAlpha = 1
      ctx.strokeRect(view.x, view.y, view.width, view.height)
    }
    const dispose = effect(() => {
      void app.layout.value; void app.viewport.value; void app.canvasSize.value; void app.selection.value
      void app.drag.value; void app.nudge.value; void app.resize.value; void app.themeRevision.value
      if (!frame) frame = requestAnimationFrame(draw)
    })
    return () => {
      dispose()
      if (frame) cancelAnimationFrame(frame)
    }
  }, [app, hasContent])

  if (!hasContent) return null

  const moveTo = (e: PointerEvent) => {
    const canvas = ref.current
    const g = geometry(app)
    if (!canvas || !g) return
    const rect = canvas.getBoundingClientRect()
    app.centerViewport({ x: (e.clientX - rect.left - g.offset.x) / g.scale, y: (e.clientY - rect.top - g.offset.y) / g.scale })
  }

  return (
    <canvas
      ref={ref}
      class="minimap"
      data-interactive
      data-testid="canvas.minimap"
      role="img"
      aria-label="Minimapa del tablero"
      style={{ width: `${WIDTH}px`, height: `${HEIGHT}px` }}
      onPointerDown={(e) => {
        e.stopPropagation()
        ;(e.currentTarget as HTMLCanvasElement).setPointerCapture(e.pointerId)
        moveTo(e)
      }}
      onPointerMove={(e) => { if (e.buttons & 1 || e.pointerType === 'touch') { if ((e.currentTarget as HTMLCanvasElement).hasPointerCapture(e.pointerId)) moveTo(e) } }}
    />
  )
}
