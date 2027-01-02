// The board canvas (twin of CanvasView.swift): dotted background, cards in a transformed world layer,
// arrows on a <canvas>, marquee, drop indicator, pending cards, zoom control and minimap.
import { memo } from 'preact/compat'
import { useEffect, useLayoutEffect, useRef } from 'preact/hooks'
import { ElementLook, ElementPreset, TextScale, itemFontScale, itemLook } from '../../core'
import type { Item } from '../../core'
import { useApp } from '../context'
import { CardMetrics, R, VP } from '../geometry'
import type { AppModel } from '../model'
import { AGENT_HIGHLIGHT_MS } from '../state'
import { IconFit, IconMinus, IconPlus } from '../ui/icons'
import { BoardCard, ColumnCard, ImageCard, LinkCard, NoteCard, RefCard, VideoCard } from './cards'
import { ElementFrame, ElementGlyph, elementTextOffset } from './elements'
import { ConnectionLabels, ConnectionsCanvas } from './ConnectionsLayer'
import { NoteEditor, TitleEditor } from './editors'
import { Minimap } from './Minimap'
import { FeaturedTemplates } from '../ui/TemplatesPanel'
import { installCanvasInput } from './pointer'

/** Margin (screen points) around the visible area in which cards stay mounted. */
const CULL_MARGIN = 600

// One observer for all auto-height cards.
/** `share`: part of the card's height the observed element may take (the text box inside a shape). */
const heightTargets = new WeakMap<Element, { app: AppModel; id: string; share: number }>()
const heightObserver = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver((entries) => {
  for (const entry of entries) {
    const target = heightTargets.get(entry.target)
    if (target) target.app.reportMeasuredHeight(target.id, (entry.target as HTMLElement).offsetHeight / target.share)
  }
})

const CardContent = memo(function CardContent({ item, editing, playing, loading, childCount, revision }: {
  item: Item; editing: boolean; playing: boolean; loading: boolean; childCount: number
  /** Changes when derived info (assets, board previews) may have changed. */
  revision: number
}) {
  void revision
  const app = useApp()
  const doc = app.doc.peek()
  switch (item.kind) {
    case 'note':
      return editing ? <NoteEditor app={app} itemId={item.id} /> : <NoteCard item={item} />
    case 'link':
      return <>
        <LinkCard item={item} preview={doc?.linkPreviews.get(item.id) ?? null} app={app} loading={loading} />
        {editing ? <div class="title-editor-bar"><TitleEditor app={app} itemId={item.id} placeholder="Título del enlace" /></div> : null}
      </>
    case 'video':
      return <>
        <VideoCard item={item} preview={doc?.linkPreviews.get(item.id) ?? null} app={app} playing={playing} loading={loading} />
        {editing ? <div class="title-editor-bar"><TitleEditor app={app} itemId={item.id} placeholder="Título del video" /></div> : null}
      </>
    case 'image':
      return <>
        <ImageCard item={item} info={doc?.images.get(item.id) ?? null} app={app} />
        {editing ? <div class="title-editor-bar"><TitleEditor app={app} itemId={item.id} placeholder="Título de la imagen" /></div> : null}
      </>
    case 'board':
      return editing
        ? <div class="board-card"><TitleEditor app={app} itemId={item.id} placeholder="Nombre del tablero" /></div>
        : <BoardCard info={doc?.boardCards.get(item.id) ?? null} />
    case 'ref':
      return <RefCard info={doc?.refCards.get(item.id) ?? null} />
    case 'column':
      return editing
        ? <div class="column-card"><div class="column-header"><TitleEditor app={app} itemId={item.id} placeholder="Columna" /></div></div>
        : <ColumnCard item={item} childCount={childCount} />
  }
})

const CardShell = memo(function CardShell({ id }: { id: string }) {
  const app = useApp()
  const ref = useRef<HTMLDivElement>(null)
  const textRef = useRef<HTMLDivElement>(null)
  const item = app.item(id)
  const look = itemLook(item)
  const share = look ? ElementLook.textArea(look).h : 1
  const frame = app.displayFrame(id)
  const layout = app.layout.value
  const auto = item != null && item.kind !== 'column' && frame != null && CardMetrics.fixedHeight(item, frame.width) == null

  useLayoutEffect(() => {
    const el = look ? textRef.current : ref.current
    if (!el || !auto || !heightObserver) return
    heightTargets.set(el, { app, id, share })
    heightObserver.observe(el)
    app.reportMeasuredHeight(id, el.offsetHeight / share)
    return () => {
      heightObserver.unobserve(el)
      heightTargets.delete(el)
    }
  }, [app, id, auto, look, share])

  if (!item || !frame) return null
  const selected = app.selectionSet.value.has(id)
  const editing = app.editing.value?.itemId === id
  const drag = app.drag.value
  const column = layout.columnOf.get(id)
  const dragging = drag != null && (drag.startFrames.has(id) || (column != null && drag.startFrames.has(column)))
  const agent = app.agentEdits.value.get(id)
  const agentActive = agent != null && Date.now() - agent.at < AGENT_HIGHLIGHT_MS
  const flash = app.flash.value?.itemId === id
  const connect = app.connectDrag.value
  const isTarget = connect?.targetId === id || drag?.dropTarget?.columnId === id
  const hovered = app.hoveredCardId.value === id
  const idle = !drag && !app.resize.value && !app.marquee.value && !editing
  const showConnect = idle && (hovered || connect?.fromId === id) && app.selection.value.length <= 1
  const showResize = idle && selected && app.selection.value.length === 1 && column == null
  const classes = ['card', `kind-${item.kind}`]
  if (item.color) classes.push(`color-${item.color}`)
  if (selected) classes.push('selected')
  if (editing) classes.push('editing')
  if (dragging) classes.push('dragging')
  if (agentActive) classes.push('agent')
  if (flash) classes.push('flash')
  if (isTarget) classes.push('target')
  if (column != null) classes.push('in-column')
  if (look) classes.push('element', `look-${look}`, ElementLook.isShape(look) ? 'shape' : 'plain')
  const style: Record<string, string> = {
    left: `${frame.x}px`, top: `${frame.y}px`, width: `${frame.width}px`,
  }
  if (!auto || look) style.height = `${frame.height}px`
  // Free text at its own size (`TextScale`), or the one it is being scaled to.
  if (look === 'text') {
    const resize = app.resize.value
    const scale = resize?.id === id && resize.mode === 'scale' ? TextScale.factor(resize.fontSize) : itemFontScale(item)
    if (scale !== 1) style['--text-scale'] = String(scale)
  }
  return (
    <div ref={ref} class={classes.join(' ')} style={style} data-card={id} data-kind={item.kind} data-testid={`card.${id}`}
      data-selected={selected ? 'true' : undefined} role="group" aria-label={ariaLabel(app, item)}>
      {look ? <ElementFrame look={look} width={frame.width} height={frame.height} /> : null}
      <div class="card-content">
        <div ref={textRef} class={look ? 'element-text' : 'card-body'} style={look ? elementTextOffset(look, frame.width, frame.height) : undefined}>
          {look ? <ElementGlyph item={item} /> : null}
          <CardContent item={item} editing={editing} playing={app.playingVideoId.value === id}
            loading={app.loadingPreviews.value.has(id)} childCount={layout.childrenOf.get(id)?.length ?? 0}
            revision={app.assetRevision.value + app.revision.value} />
        </div>
      </div>
      {agentActive ? <div class="agent-badge" data-testid={`card.${id}.agentBadge`} title="Tarjeta resaltada">{agent!.imported ? 'importada' : agent!.actor}</div> : null}
      {showResize && look === 'sticky' ? (
        <button type="button" class="sticky-add" data-interactive data-testid={`card.${id}.addSticky`} title="Añadir otra nota adhesiva debajo" aria-label="Añadir otra nota adhesiva debajo"
          style={{ transform: `scale(${1 / app.viewport.value.scale})` }} onClick={() => app.createElement(ElementPreset.required('sticky'), item)}><IconPlus size={14} /></button>
      ) : null}
      {showResize ? <div class={`resize-handle${look ? ' corner' : ''}`} data-handle="resize" data-testid={`card.${id}.resize`} role="separator"
        aria-label={look === 'text' ? 'Cambiar tamaño del texto' : 'Cambiar tamaño'} /> : null}
      {showResize && look === 'text' ? <div class="wrap-handle" data-handle="wrap" data-testid={`card.${id}.wrap`} role="separator" aria-label="Cambiar ancho del texto" /> : null}
      {showConnect ? <div class="connect-dot" data-handle="connect" data-testid={`card.${id}.connect`} role="button" aria-label="Conectar" title="Arrastra hasta otra tarjeta para conectar" /> : null}
    </div>
  )
})

function ariaLabel(app: AppModel, item: Item): string {
  const doc = app.doc.peek()
  switch (item.kind) {
    case 'note': return `Nota: ${(item.content.text ?? '').split('\n')[0].slice(0, 80)}`
    case 'link': return `Enlace: ${item.content.title ?? item.content.url ?? ''}`
    case 'video': return `Video: ${item.content.title ?? item.content.url ?? ''}`
    case 'image': return `Imagen: ${doc?.images.get(item.id)?.title ?? ''}`
    case 'board': return `Tablero: ${doc?.boardCards.get(item.id)?.title ?? ''}`
    case 'ref': return `Referencia: ${doc?.refCards.get(item.id)?.cardTitle ?? doc?.refCards.get(item.id)?.boardTitle ?? ''}`
    case 'column': return `Columna: ${item.content.title ?? ''}`
  }
}

function Cards() {
  const app = useApp()
  const layout = app.layout.value
  const size = app.canvasSize.value
  const v = app.viewport.value
  const visibleRect = VP.rectToWorld(v, { x: -CULL_MARGIN, y: -CULL_MARGIN, width: size.width + CULL_MARGIN * 2, height: size.height + CULL_MARGIN * 2 })
  const keep = new Set(layout.visibleIds(visibleRect))
  // Cards being edited, dragged or played stay mounted even when scrolled out of view.
  const editing = app.editing.value?.itemId
  if (editing) keep.add(editing)
  const playing = app.playingVideoId.value
  if (playing) keep.add(playing)
  const drag = app.drag.value
  if (drag) for (const id of drag.ids) { keep.add(id); for (const kid of layout.childrenOf.get(id) ?? []) keep.add(kid) }
  for (const id of app.selection.value) keep.add(id)
  return <>{layout.drawOrder.filter((id) => keep.has(id)).map((id) => <CardShell key={id} id={id} />)}</>
}

function DropIndicator() {
  const app = useApp()
  const drag = app.drag.value
  const target = drag?.dropTarget
  if (!drag || !target) return null
  const layout = app.layout.value
  const column = layout.frame(target.columnId)
  const y = layout.insertionLineY(target.columnId, target.index, new Set(drag.ids))
  if (!column || y == null) return null
  return <div class="drop-line" style={{ left: `${column.x + 12}px`, top: `${y - 1.5}px`, width: `${column.width - 24}px` }} />
}

function Marquee() {
  const app = useApp()
  const marquee = app.marquee.value
  if (!marquee) return null
  const start = VP.toScreen(app.viewport.value, marquee.startWorld)
  const r = R.fromPoints(start, marquee.current)
  return <div class="marquee" style={{ left: `${r.x}px`, top: `${r.y}px`, width: `${r.width}px`, height: `${r.height}px` }} />
}

function PendingCards() {
  const app = useApp()
  const boardId = app.currentBoardId.value
  return <>{app.pendingCards.value.filter((p) => p.boardId === boardId).map((p) => (
    <div key={p.id} class="pending-card" data-testid="card.pending"
      style={{ left: `${p.frame.x}px`, top: `${p.frame.y}px`, width: `${p.frame.width}px`, height: `${p.frame.height}px` }}>
      <span class="spinner" />
      <span class="ellipsis">{p.label}</span>
    </div>
  ))}</>
}

function ZoomControl() {
  const app = useApp()
  void app.viewport.value
  return (
    <div class="zoom-control" data-interactive>
      <button type="button" title="Alejar" aria-label="Alejar" data-testid="canvas.zoomOut" onClick={() => app.zoomOut()}><IconMinus size={14} /></button>
      <button type="button" class="zoom-percent" title="Tamaño real" data-testid="canvas.zoomPercent" onClick={() => app.resetZoom()}>{app.zoomPercent}%</button>
      <button type="button" title="Acercar" aria-label="Acercar" data-testid="canvas.zoomIn" onClick={() => app.zoomIn()}><IconPlus size={14} /></button>
      <button type="button" title="Ajustar a la ventana" aria-label="Ajustar a la ventana" data-testid="canvas.zoomFit" onClick={() => app.zoomToFit()}><IconFit size={14} /></button>
    </div>
  )
}

export function CanvasView() {
  const app = useApp()
  const rootRef = useRef<HTMLDivElement>(null)
  const worldRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    const root = rootRef.current
    if (!root) return
    const measure = () => {
      const size = { width: root.clientWidth, height: root.clientHeight }
      const old = app.canvasSize.peek()
      if (old.width !== size.width || old.height !== size.height) {
        app.canvasSize.value = size
        app.applyPendingViewport()
      }
    }
    measure()
    const observer = new ResizeObserver(measure)
    observer.observe(root)
    const dispose = installCanvasInput(root, app)
    return () => {
      observer.disconnect()
      dispose()
    }
  }, [app])

  const v = app.viewport.value
  const doc = app.doc.value
  const dot = 24 * v.scale
  const showDots = dot >= 8
  const empty = doc != null && doc.snapshot.items.length === 0 && app.pendingCards.value.length === 0
  return (
    <div ref={rootRef} class="canvas" data-testid="canvas" tabIndex={0} role="application"
      aria-label={doc ? `Lienzo de ${doc.snapshot.board.title}` : 'Lienzo'}
      style={showDots ? { backgroundSize: `${dot}px ${dot}px`, backgroundPosition: `${v.x}px ${v.y}px` } : { backgroundImage: 'none' }}>
      <ConnectionsCanvas />
      <div ref={worldRef} class="world" style={{ transform: `translate(${v.x}px, ${v.y}px) scale(${v.scale})` }}>
        <Cards />
        <DropIndicator />
        <PendingCards />
      </div>
      <ConnectionLabels />
      <Marquee />
      {empty ? (
        <div class="canvas-empty" data-testid="canvas.empty">
          <div class="canvas-empty-title">Tablero vacío</div>
          <div>Doble clic para crear una nota. Pega o arrastra texto, enlaces, imágenes o un archivo .lienzo.</div>
          <FeaturedTemplates />
        </div>
      ) : null}
      <ZoomControl />
      {app.showsMinimap.value ? <Minimap /> : null}
    </div>
  )
}
