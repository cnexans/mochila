// "Mapa de tableros": the board hierarchy as a tree graph (child edges solid, references between boards dashed,
// wiki links dotted). The current board is highlighted; a click on a node opens it.
// Twin of App/Shared/Window/BoardMapView.swift, shown as an overlay instead of a sidebar section.
import { useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import { useApp } from '../context'
import type { Size } from '../geometry'
import { cardCountText } from './activity'
import { EMPTY_BOARD_GRAPH, boardMapPlacement, edgePath, loadBoardGraph, nodeLabel, placedPoint } from './boardGraph'
import type { BoardGraph } from './boardGraph'
import { Modal } from './modal'
import { boardMapVisible } from './uiState'

const DEFAULT_SIZE: Size = { width: 760, height: 440 }
/** Horizontal room a label needs to be drawn for every node. */
const LABEL_MIN_UNIT = 84

function BoardMapDialog() {
  const app = useApp()
  const stage = useRef<HTMLDivElement>(null)
  const [size, setSize] = useState<Size>(DEFAULT_SIZE)
  const [hovered, setHovered] = useState<string | null>(null)
  const currentId = app.currentBoardId.value
  const revision = app.revision.value
  const close = () => { boardMapVisible.value = false }

  const graph = useMemo<BoardGraph>(() => {
    try {
      return loadBoardGraph(app.store)
    } catch {
      return EMPTY_BOARD_GRAPH
    }
  }, [revision])

  useLayoutEffect(() => {
    const el = stage.current
    if (!el) return
    const measure = () => {
      const width = el.clientWidth
      const height = el.clientHeight
      if (width > 0 && height > 0) setSize((previous) => (previous.width === width && previous.height === height ? previous : { width, height }))
    }
    measure()
    if (typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(measure)
    observer.observe(el)
    return () => observer.disconnect()
  }, [])

  const placement = useMemo(() => boardMapPlacement(graph, size), [graph, size])
  const points = useMemo(() => new Map(graph.nodes.map((node) => [node.id, placedPoint(placement, node)])), [graph, placement])
  // Labels for every board only when they fit; always for the current and the pointed board.
  const showAll = graph.nodes.length <= 6 || placement.unit.width === 0 || placement.unit.width >= LABEL_MIN_UNIT
  const labelLength = placement.unit.width > 0 ? Math.max(8, Math.min(26, Math.floor(placement.unit.width / 6.4))) : 26
  const hoveredNode = hovered ? graph.nodes.find((node) => node.id === hovered) ?? null : null
  const has = (kind: 'ref' | 'wiki') => graph.edges.some((edge) => edge.kind === kind)

  const open = (id: string) => {
    boardMapVisible.value = false
    if (id !== app.currentBoardId.value) app.navigate(id)
  }

  return (
    <Modal title="Mapa de tableros" class="board-map-dialog" testId="boardMap" onClose={close} closeButton initialFocus=".map-node.current, .map-node">
      <div ref={stage} class="board-map" role="group" aria-label="Mapa de tableros" data-testid="sidebar.boardMap">
        {graph.nodes.length === 0 ? <div class="panel-placeholder"><div>Todavía no hay tableros</div></div> : null}
        <svg class="board-map-svg" width={size.width} height={size.height} viewBox={`0 0 ${size.width} ${size.height}`} aria-hidden="true">
          {graph.edges.map((edge) => {
            const a = points.get(edge.from)
            const b = points.get(edge.to)
            if (!a || !b) return null
            const lit = hovered != null && (edge.from === hovered || edge.to === hovered)
            return <path key={`${edge.kind}:${edge.from}:${edge.to}`} class={`map-edge ${edge.kind}${lit ? ' lit' : ''}`} d={edgePath(edge.kind, a, b)} />
          })}
          {graph.nodes.map((node) => {
            const p = points.get(node.id)
            if (!p) return null
            const current = node.id === currentId
            const pointed = node.id === hovered
            const radius = current ? 7.5 : node.depth === 0 ? 6.5 : 5
            return (
              <g key={node.id}>
                {current || pointed ? <circle class={`map-halo${current ? ' current' : ''}`} cx={p.x} cy={p.y} r={radius + 3.5} /> : null}
                <circle class={`map-dot${current ? ' current' : ''}`} cx={p.x} cy={p.y} r={radius} />
                {showAll || current || pointed ? (
                  <text class={`map-label${current ? ' current' : ''}${pointed && !showAll ? ' pointed' : ''}`} x={p.x} y={p.y + radius + 14} text-anchor="middle">
                    {nodeLabel(node.title, pointed && !showAll ? 32 : labelLength)}
                  </text>
                ) : null}
              </g>
            )
          })}
        </svg>
        {graph.nodes.map((node) => {
          const p = points.get(node.id)
          if (!p) return null
          const current = node.id === currentId
          return (
            <button
              key={node.id}
              type="button"
              class={`map-node${current ? ' current' : ''}`}
              style={{ left: `${p.x}px`, top: `${p.y}px` }}
              title={node.path}
              aria-label={node.title}
              aria-current={current ? 'page' : undefined}
              data-testid={`sidebar.boardMap.node.${node.id}`}
              onClick={() => open(node.id)}
              onMouseEnter={() => setHovered(node.id)}
              onMouseLeave={() => setHovered((previous) => (previous === node.id ? null : previous))}
              onFocus={() => setHovered(node.id)}
              onBlur={() => setHovered((previous) => (previous === node.id ? null : previous))}
            />
          )
        })}
      </div>
      <div class="board-map-footer">
        <span class="board-map-status ellipsis" role="status">
          {hoveredNode ? `${hoveredNode.path} · ${cardCountText(hoveredNode.itemCount)}` : 'Haz clic en un tablero para abrirlo'}
        </span>
        <span class="board-map-legend" aria-hidden="true">
          <span class="legend-item"><svg width="22" height="8"><path class="map-edge child" d="M1 4H21" /></svg>sub-tablero</span>
          {has('ref') ? <span class="legend-item"><svg width="22" height="8"><path class="map-edge ref" d="M1 4H21" /></svg>referencia</span> : null}
          {has('wiki') ? <span class="legend-item"><svg width="22" height="8"><path class="map-edge wiki" d="M1 4H21" /></svg>enlace wiki</span> : null}
        </span>
      </div>
    </Modal>
  )
}

/** The map of boards, shown while `boardMapVisible` (see `toggleBoardMap`). */
export function BoardMap() {
  if (!boardMapVisible.value) return null
  return <BoardMapDialog />
}
