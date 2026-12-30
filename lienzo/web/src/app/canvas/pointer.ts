// Pointer, wheel and touch input of the canvas: taps, double taps, card drags, marquee, panning, zooming,
// resizing and connecting. Hit testing goes through the DOM (`data-card`, `data-handle`, `data-interactive`).
import type { Point } from '../geometry'
import { VP } from '../geometry'
import type { AppModel } from '../model'
import { backgroundMenu, cardMenu, connectionMenu } from './menus'

const DRAG_THRESHOLD = 4
const DOUBLE_TAP_MS = 400
const DOUBLE_TAP_DISTANCE = 12
const LONG_PRESS_MS = 520
/** A finger must rest this long on an unselected card before dragging moves the card instead of the canvas. */
const TOUCH_DRAG_HOLD_MS = 180

type Gesture =
  | { kind: 'card'; pointerId: number; id: string; start: Point; moved: boolean; extend: boolean; target: Element; pan: boolean; last: Point }
  | { kind: 'background'; pointerId: number; start: Point; moved: boolean; extend: boolean; pan: boolean; last: Point }
  | { kind: 'pan'; pointerId: number; last: Point }
  | { kind: 'resize'; pointerId: number; id: string; start: Point; wrap: boolean }
  | { kind: 'connect'; pointerId: number; id: string }

export function installCanvasInput(root: HTMLElement, app: AppModel): () => void {
  let gesture: Gesture | null = null
  let lastTap: { id: string | null; at: number; point: Point } | null = null
  let spaceHeld = false
  let lastLinkTap = -Infinity
  let longPress: ReturnType<typeof setTimeout> | null = null
  const touches = new Map<number, Point>()
  let pinch: { distance: number; center: Point } | null = null
  let safariScale = 1

  const local = (e: { clientX: number; clientY: number }): Point => {
    const r = root.getBoundingClientRect()
    return { x: e.clientX - r.left, y: e.clientY - r.top }
  }
  const cardIdOf = (target: EventTarget | null): string | null =>
    target instanceof Element ? (target.closest('[data-card]')?.getAttribute('data-card') ?? null) : null
  const isInteractive = (target: EventTarget | null) => target instanceof Element && target.closest('[data-interactive]') != null
  const clearLongPress = () => {
    if (longPress) clearTimeout(longPress)
    longPress = null
  }
  const setCursor = (c: string) => { root.style.cursor = c }

  const openMenu = (target: EventTarget | null, client: { clientX: number; clientY: number }) => {
    const point = local(client)
    const id = cardIdOf(target)
    app.commitEditing()
    app.commitLabelEditing()
    if (id) {
      if (!app.isSelected(id)) app.select(id)
      app.contextMenu.value = { x: client.clientX, y: client.clientY, items: cardMenu(app, id) }
      return
    }
    const connection = app.connectionNear(point, 8)
    if (connection) {
      app.selectConnection(connection)
      app.contextMenu.value = { x: client.clientX, y: client.clientY, items: connectionMenu(app, connection) }
      return
    }
    app.contextMenu.value = { x: client.clientX, y: client.clientY, items: backgroundMenu(app, VP.toWorld(app.viewport.value, point)) }
  }

  const cancelGesture = () => {
    clearLongPress()
    if (!gesture) return
    if (gesture.kind === 'card' && app.drag.value) app.drag.value = null
    if (gesture.kind === 'background') app.marqueeEnded()
    if (gesture.kind === 'resize') app.resize.value = null
    if (gesture.kind === 'connect') app.connectDrag.value = null
    try { root.releasePointerCapture(gesture.pointerId) } catch { /* not captured */ }
    gesture = null
    app.cancelledGestureId = null
    setCursor('')
  }

  const onPointerDown = (e: PointerEvent) => {
    if (isInteractive(e.target)) return
    const point = local(e)
    if (e.pointerType === 'touch') {
      if (e.isPrimary) touches.clear()
      touches.set(e.pointerId, point)
      if (touches.size === 2) {
        cancelGesture()
        const [a, b] = [...touches.values()]
        pinch = { distance: Math.hypot(a.x - b.x, a.y - b.y), center: { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 } }
        return
      }
      if (touches.size > 2) return
    }
    if (gesture) return
    root.focus({ preventScroll: true })
    app.contextMenu.value = null
    if (e.button === 2) return
    const capture = () => { try { root.setPointerCapture(e.pointerId) } catch { /* gone */ } }
    if (e.button === 1 || (e.button === 0 && spaceHeld)) {
      e.preventDefault()
      gesture = { kind: 'pan', pointerId: e.pointerId, last: point }
      setCursor('grabbing')
      capture()
      return
    }
    if (e.button !== 0) return
    const target = e.target as Element
    const handle = target.closest('[data-handle]')
    const id = cardIdOf(target)
    if (handle && id) {
      e.preventDefault()
      const kind = handle.getAttribute('data-handle')
      gesture = kind === 'resize' || kind === 'wrap'
        ? { kind: 'resize', pointerId: e.pointerId, id, start: point, wrap: kind === 'wrap' }
        : { kind: 'connect', pointerId: e.pointerId, id }
      capture()
      return
    }
    const extend = e.shiftKey || e.metaKey || e.ctrlKey
    const touch = e.pointerType === 'touch'
    if (id) {
      gesture = { kind: 'card', pointerId: e.pointerId, id, start: point, moved: false, extend, target, pan: false, last: point }
    } else {
      gesture = { kind: 'background', pointerId: e.pointerId, start: point, moved: false, extend, pan: touch, last: point }
    }
    capture()
    if (touch) {
      const downAt = performance.now()
      const g = gesture
      if (g.kind === 'card') {
        // Dragging right away pans the canvas unless the card is already selected.
        (g as { downAt?: number }).downAt = downAt
      }
      clearLongPress()
      longPress = setTimeout(() => {
        longPress = null
        if (gesture !== g || (g.kind !== 'card' && g.kind !== 'background') || g.moved) return
        cancelGesture()
        openMenu(target, e)
      }, LONG_PRESS_MS)
    }
  }

  const onPointerMove = (e: PointerEvent) => {
    const point = local(e)
    if (e.pointerType === 'touch' && touches.has(e.pointerId)) {
      touches.set(e.pointerId, point)
      if (pinch && touches.size >= 2) {
        const [a, b] = [...touches.values()]
        const distance = Math.hypot(a.x - b.x, a.y - b.y)
        const center = { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 }
        app.pan(center.x - pinch.center.x, center.y - pinch.center.y)
        if (pinch.distance > 0 && distance > 0) app.zoom(distance / pinch.distance, center)
        pinch = { distance, center }
        return
      }
    }
    if (!gesture) {
      if (e.pointerType === 'mouse') app.canvasHovered(isInteractive(e.target) && !cardIdOf(e.target) ? null : point)
      return
    }
    if (e.pointerId !== gesture.pointerId) return
    switch (gesture.kind) {
      case 'pan':
        app.pan(point.x - gesture.last.x, point.y - gesture.last.y)
        gesture.last = point
        break
      case 'resize':
        app.resizeChanged(gesture.id, gesture.start, point, gesture.wrap)
        break
      case 'connect':
        app.connectDragChanged(gesture.id, point)
        break
      case 'card': {
        if (!gesture.moved) {
          if (Math.hypot(point.x - gesture.start.x, point.y - gesture.start.y) < DRAG_THRESHOLD) return
          gesture.moved = true
          clearLongPress()
          if (e.pointerType === 'touch') {
            const held = performance.now() - ((gesture as { downAt?: number }).downAt ?? 0)
            gesture.pan = !app.isSelected(gesture.id) && held < TOUCH_DRAG_HOLD_MS
          }
          if (app.editing.value?.itemId === gesture.id) gesture.pan = true
        }
        if (gesture.pan) app.pan(point.x - gesture.last.x, point.y - gesture.last.y)
        else app.cardDragChanged(gesture.id, gesture.start, point, gesture.extend)
        gesture.last = point
        break
      }
      case 'background': {
        if (!gesture.moved) {
          if (Math.hypot(point.x - gesture.start.x, point.y - gesture.start.y) < DRAG_THRESHOLD) return
          gesture.moved = true
          clearLongPress()
        }
        if (gesture.pan) app.pan(point.x - gesture.last.x, point.y - gesture.last.y)
        else app.marqueeChanged(gesture.start, point, gesture.extend)
        gesture.last = point
        break
      }
    }
  }

  const tap = (id: string | null, point: Point, extend: boolean, target: Element | null) => {
    const now = performance.now()
    const isDouble = lastTap != null && lastTap.id === id && now - lastTap.at < DOUBLE_TAP_MS &&
      Math.hypot(point.x - lastTap.point.x, point.y - lastTap.point.y) < DOUBLE_TAP_DISTANCE
    lastTap = isDouble ? null : { id, at: now, point }
    if (id == null) {
      if (isDouble) app.backgroundDoubleTapped(point)
      else app.backgroundTapped(point)
      return
    }
    if (app.editing.value?.itemId === id) return
    if (!extend && target) {
      const link = target.closest('[data-href]')
      const wiki = target.closest('[data-wiki]')
      const task = target.closest('[data-task]')
      if (link || wiki || task) {
        lastTap = null
        // The second click of a double click must not open the link again.
        if ((link || wiki) && now - lastLinkTap < DOUBLE_TAP_MS) return
        lastLinkTap = now
        app.commitEditing()
        if (link) app.openNoteLink(link.getAttribute('data-href') ?? '')
        else if (wiki) app.openWikiTarget(wiki.getAttribute('data-wiki') ?? '')
        else if (task) app.toggleChecklist(id, Number(task.getAttribute('data-task')))
        return
      }
    }
    if (isDouble && !extend) app.cardDoubleTapped(id)
    else app.cardTapped(id, extend)
  }

  const onPointerUp = (e: PointerEvent) => {
    if (e.pointerType === 'touch') {
      touches.delete(e.pointerId)
      if (touches.size < 2) pinch = null
    }
    if (!gesture || e.pointerId !== gesture.pointerId) return
    clearLongPress()
    const g = gesture
    const point = local(e)
    gesture = null
    setCursor(spaceHeld ? 'grab' : '')
    try { root.releasePointerCapture(e.pointerId) } catch { /* not captured */ }
    const cancelled = e.type === 'pointercancel'
    if (cancelled) app.cancelledGestureId = null
    switch (g.kind) {
      case 'pan':
        break
      case 'resize':
        if (cancelled) app.resize.value = null
        else app.resizeEnded(g.id, g.start, point, g.wrap)
        break
      case 'connect':
        if (cancelled) app.connectDrag.value = null
        else app.connectDragEnded(g.id, point)
        break
      case 'card':
        if (cancelled) app.drag.value = null
        else if (!g.moved) tap(g.id, point, g.extend, g.target)
        else if (!g.pan) app.cardDragEnded(g.id, g.start, point, g.extend)
        break
      case 'background':
        if (!g.moved && !cancelled) tap(null, point, g.extend, null)
        else if (!g.pan) app.marqueeEnded()
        break
    }
  }

  const onWheel = (e: WheelEvent) => {
    if (e.target instanceof Element && e.target.closest('[data-scrollable]')) return
    e.preventDefault()
    const unit = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? root.clientHeight : 1
    const point = local(e)
    if (e.ctrlKey || e.metaKey) {
      const delta = Math.max(-40, Math.min(40, e.deltaY * unit))
      app.zoom(Math.exp(-delta * 0.01), point)
    } else if (e.shiftKey && e.deltaX === 0) {
      app.pan(-e.deltaY * unit, 0)
    } else {
      app.pan(-e.deltaX * unit, -e.deltaY * unit)
    }
  }

  const onContextMenu = (e: MouseEvent) => {
    if (e.target instanceof Element && e.target.closest('textarea, input')) return
    e.preventDefault()
    if (gesture) cancelGesture()
    openMenu(e.target, e)
  }

  const onLeave = () => { if (!gesture) app.canvasHovered(null) }

  const typing = (t: EventTarget | null) =>
    t instanceof HTMLElement && (t.tagName === 'INPUT' || t.tagName === 'TEXTAREA' || t.tagName === 'SELECT' || t.isContentEditable)
  const onKeyDown = (e: KeyboardEvent) => {
    if (e.code !== 'Space' || typing(e.target) || e.repeat) return
    if (e.target instanceof HTMLElement && e.target.tagName === 'BUTTON') return
    spaceHeld = true
    if (!gesture) setCursor('grab')
    e.preventDefault()
  }
  const onKeyUp = (e: KeyboardEvent) => {
    if (e.code !== 'Space') return
    spaceHeld = false
    if (!gesture) setCursor('')
  }
  // A touch that ends outside the canvas (or is never reported as ended) must not count as a finger still down.
  const onWindowPointerEnd = (e: PointerEvent) => {
    if (e.pointerType !== 'touch' || !touches.has(e.pointerId)) return
    touches.delete(e.pointerId)
    if (touches.size < 2) pinch = null
  }
  const onBlur = () => {
    touches.clear()
    pinch = null
    spaceHeld = false
    if (!gesture) setCursor('')
  }

  // Safari trackpad pinch.
  const onGestureStart = (e: Event) => {
    e.preventDefault()
    safariScale = 1
  }
  const onGestureChange = (e: Event) => {
    e.preventDefault()
    const scale = (e as unknown as { scale: number }).scale
    if (!(scale > 0)) return
    app.zoom(scale / safariScale, local(e as unknown as MouseEvent))
    safariScale = scale
  }

  const onDragOver = (e: DragEvent) => {
    if (!e.dataTransfer) return
    e.preventDefault()
    e.dataTransfer.dropEffect = 'copy'
  }
  const onDrop = (e: DragEvent) => {
    if (!e.dataTransfer) return
    e.preventDefault()
    app.dropOnCanvas(e.dataTransfer, local(e))
  }

  root.addEventListener('pointerdown', onPointerDown)
  root.addEventListener('pointermove', onPointerMove)
  root.addEventListener('pointerup', onPointerUp)
  root.addEventListener('pointercancel', onPointerUp)
  root.addEventListener('pointerleave', onLeave)
  root.addEventListener('wheel', onWheel, { passive: false })
  root.addEventListener('contextmenu', onContextMenu)
  root.addEventListener('gesturestart', onGestureStart)
  root.addEventListener('gesturechange', onGestureChange)
  root.addEventListener('dragover', onDragOver)
  root.addEventListener('drop', onDrop)
  window.addEventListener('keydown', onKeyDown)
  window.addEventListener('keyup', onKeyUp)
  window.addEventListener('blur', onBlur)
  window.addEventListener('pointerup', onWindowPointerEnd)
  window.addEventListener('pointercancel', onWindowPointerEnd)
  return () => {
    window.removeEventListener('pointerup', onWindowPointerEnd)
    window.removeEventListener('pointercancel', onWindowPointerEnd)
    clearLongPress()
    root.removeEventListener('pointerdown', onPointerDown)
    root.removeEventListener('pointermove', onPointerMove)
    root.removeEventListener('pointerup', onPointerUp)
    root.removeEventListener('pointercancel', onPointerUp)
    root.removeEventListener('pointerleave', onLeave)
    root.removeEventListener('wheel', onWheel)
    root.removeEventListener('contextmenu', onContextMenu)
    root.removeEventListener('gesturestart', onGestureStart)
    root.removeEventListener('gesturechange', onGestureChange)
    root.removeEventListener('dragover', onDragOver)
    root.removeEventListener('drop', onDrop)
    window.removeEventListener('keydown', onKeyDown)
    window.removeEventListener('keyup', onKeyUp)
    window.removeEventListener('blur', onBlur)
  }
}
