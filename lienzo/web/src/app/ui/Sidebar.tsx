// Sidebar: board hierarchy with disclosure, the current board highlighted, inline rename (double-click, F2 or the
// context menu), new board, delete, and drag: a board row onto the canvas creates a reference card, onto another
// row moves the board there (twin of App/Lienzo/Window/SidebarView.swift).
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import * as core from '../../core'
import type { BoardListEntry, ExportFormat } from '../../core'
import { useApp } from '../context'
import type { AppModel } from '../model'
import type { ContextMenuItem } from '../state'
import { exportFormatTitle } from './activity'
import { buildBoardTree, visibleBoardRows } from './boardTree'
import type { VisibleBoardRow } from './boardTree'
import { IconBoard, IconChevron, IconMore, IconPlus, IconTrash, IconUpload } from './icons'
import { TrashDialog } from './overlays'
import { canMoveBoard, copyBoardLink, requestExport, trashEntries } from './panelActions'
import { IconLock, IconMap, IconShield } from './panelIcons'
import { boardMapVisible, isNarrowScreen, toggleBoardMap, trashVisible } from './uiState'

/** Drag type of a board row (the canvas drop handler creates a reference card from it). */
import { BOARD_DRAG_TYPE } from '../insert'
export { BOARD_DRAG_TYPE }

const EXPORT_FORMATS: readonly ExportFormat[] = ['md', 'json', 'lienzo']

/** Context menu of a board row (same items as the native sidebar). */
export function boardMenu(app: AppModel, boardId: string): ContextMenuItem[] {
  const entry = app.entry(boardId)
  if (!entry) return []
  const items: ContextMenuItem[] = [
    { label: 'Abrir', action: () => app.navigate(boardId), testId: 'sidebar.menu.open' },
    { label: 'Nuevo sub-tablero', action: () => app.createBoard(boardId), testId: 'sidebar.menu.newChild' },
    { label: 'Renombrar', action: () => { app.sidebarRenamingId.value = boardId }, testId: 'sidebar.menu.rename' },
    { label: 'Copiar enlace', action: () => copyBoardLink(app, boardId), testId: 'sidebar.menu.copyLink' },
    {
      label: 'Exportar',
      testId: 'sidebar.menu.export',
      submenu: EXPORT_FORMATS.map((format) => ({
        label: `${exportFormatTitle(format)}…`, action: () => requestExport(app, boardId, format), testId: `sidebar.menu.export.${format}`,
      })),
    },
  ]
  if (entry.board.parentId != null) {
    items.push({ label: 'Mover a la raíz', action: () => app.moveBoard(boardId, null), testId: 'sidebar.menu.moveToRoot' })
  }
  items.push(
    { separator: true },
    { label: 'Eliminar…', destructive: true, action: () => app.requestDeleteBoard(boardId), testId: 'sidebar.menu.delete' },
  )
  return items
}

function PermissionIcon({ permission }: { permission: core.BoardPermission }) {
  switch (permission) {
    case 'free': return <IconBoard size={14} />
    case 'confirm': return <IconShield size={14} />
    case 'readonly': return <IconLock size={14} />
  }
}

function permissionHint(permission: core.BoardPermission): string | undefined {
  switch (permission) {
    case 'free': return undefined
    case 'confirm': return 'Los agentes piden confirmación en este tablero'
    case 'readonly': return 'Sólo lectura para los agentes'
  }
}

function RenameField({ entry }: { entry: BoardListEntry }) {
  const app = useApp()
  const input = useRef<HTMLInputElement>(null)
  const id = entry.board.id
  useLayoutEffect(() => {
    input.current?.focus({ preventScroll: true })
    input.current?.select()
  }, [])
  const commit = () => {
    if (app.sidebarRenamingId.value !== id) return
    const draft = input.current?.value ?? ''
    app.sidebarRenamingId.value = null
    app.renameBoard(id, draft)
  }
  return (
    <input
      ref={input}
      class="sb-rename"
      type="text"
      defaultValue={entry.board.title}
      placeholder="Nombre del tablero"
      aria-label="Nombre del tablero"
      autocomplete="off"
      spellcheck={false}
      data-testid="sidebar.renameField"
      onClick={(e) => e.stopPropagation()}
      onDblClick={(e) => e.stopPropagation()}
      onPointerDown={(e) => e.stopPropagation()}
      onBlur={commit}
      onKeyDown={(e) => {
        if (e.isComposing) return
        // Typing a name never reaches the tree keys or the canvas shortcuts.
        e.stopPropagation()
        if (e.key === 'Enter') {
          e.preventDefault()
          commit()
          focusRow(id)
        } else if (e.key === 'Escape') {
          e.preventDefault()
          app.sidebarRenamingId.value = null
          focusRow(id)
        }
      }}
    />
  )
}

function rowElement(id: string): HTMLElement | null {
  return document.querySelector<HTMLElement>(`.sidebar [data-board-id="${id}"]`)
}

/** Gives the keyboard focus back to a row once it is drawn again (after a rename). */
function focusRow(id: string): void {
  requestAnimationFrame(() => rowElement(id)?.focus({ preventScroll: true }))
}

interface RowProps {
  row: VisibleBoardRow
  current: boolean
  tabStop: boolean
  dropTarget: boolean
  onToggle: (id: string, open?: boolean) => void
  onKey: (e: KeyboardEvent, row: VisibleBoardRow) => void
  onDragStart: (e: DragEvent, id: string) => void
  onDragEnd: () => void
  onDragOver: (e: DragEvent, id: string) => void
  onDrop: (e: DragEvent, id: string) => void
}

function SidebarRow({ row, current, tabStop, dropTarget, onToggle, onKey, onDragStart, onDragEnd, onDragOver, onDrop }: RowProps) {
  const app = useApp()
  const { entry } = row
  const board = entry.board
  const renaming = app.sidebarRenamingId.value === board.id

  const open = () => {
    if (renaming) return
    if (board.id !== app.currentBoardId.value) app.navigate(board.id)
    // The floating sidebar of narrow screens gets out of the way.
    if (isNarrowScreen()) app.sidebarVisible.value = false
  }
  const showMenu = (x: number, y: number) => {
    app.contextMenu.value = { x, y, items: boardMenu(app, board.id) }
  }
  const classes = ['sb-row']
  if (current) classes.push('current')
  if (dropTarget) classes.push('drop-target')
  if (renaming) classes.push('renaming')

  return (
    <div
      class={classes.join(' ')}
      role="treeitem"
      aria-level={row.depth + 1}
      aria-selected={current ? 'true' : 'false'}
      aria-current={current ? 'page' : undefined}
      aria-expanded={row.hasChildren ? (row.expanded ? 'true' : 'false') : undefined}
      aria-label={board.title}
      tabIndex={tabStop ? 0 : -1}
      style={{ paddingLeft: `${6 + row.depth * 14}px` }}
      data-board-id={board.id}
      data-testid={`sidebar.board.${board.id}`}
      draggable={!renaming}
      onClick={open}
      onDblClick={() => { app.sidebarRenamingId.value = board.id }}
      onKeyDown={(e) => onKey(e, row)}
      onContextMenu={(e) => {
        e.preventDefault()
        const rect = (e.currentTarget as HTMLElement).getBoundingClientRect()
        // Opened from the keyboard (Menu key, Shift+F10) the event has no pointer position.
        const fromKeyboard = e.clientX === 0 && e.clientY === 0
        showMenu(fromKeyboard ? rect.left + 24 : e.clientX, fromKeyboard ? rect.bottom : e.clientY)
      }}
      onDragStart={(e) => onDragStart(e, board.id)}
      onDragEnd={onDragEnd}
      onDragOver={(e) => onDragOver(e, board.id)}
      onDrop={(e) => onDrop(e, board.id)}
    >
      {row.hasChildren ? (
        <button
          type="button"
          class={`sb-disclosure${row.expanded ? ' open' : ''}`}
          tabIndex={-1}
          aria-label={row.expanded ? `Contraer ${board.title}` : `Expandir ${board.title}`}
          data-testid={`sidebar.board.${board.id}.disclosure`}
          onClick={(e) => {
            e.stopPropagation()
            onToggle(board.id)
          }}
          onDblClick={(e) => e.stopPropagation()}
        >
          <IconChevron size={11} />
        </button>
      ) : <span class="sb-disclosure-space" aria-hidden="true" />}
      <span class="sb-icon" title={permissionHint(board.permission)} aria-hidden="true"><PermissionIcon permission={board.permission} /></span>
      {renaming ? <RenameField entry={entry} /> : (
        <>
          <span class="sb-title ellipsis">{board.title}</span>
          {entry.itemCount > 0 ? <span class="sb-count" aria-label={entry.itemCount === 1 ? '1 tarjeta' : `${entry.itemCount} tarjetas`}>{entry.itemCount}</span> : null}
          <button
            type="button"
            class="sb-more"
            tabIndex={-1}
            aria-label={`Acciones de ${board.title}`}
            title="Acciones"
            data-testid={`sidebar.board.${board.id}.more`}
            onClick={(e) => {
              e.stopPropagation()
              const rect = (e.currentTarget as HTMLElement).getBoundingClientRect()
              showMenu(rect.left, rect.bottom + 2)
            }}
            onDblClick={(e) => e.stopPropagation()}
          >
            <IconMore size={14} />
          </button>
        </>
      )}
    </div>
  )
}

export function Sidebar() {
  const app = useApp()
  const boardList = app.boardList.value
  const currentId = app.currentBoardId.value
  const ancestors = app.doc.value?.ancestors
  const [expanded, setExpanded] = useState<Set<string>>(() => new Set(boardList.filter((e) => e.depth === 0).map((e) => e.board.id)))
  const [dropTarget, setDropTarget] = useState<string | null>(null)
  const dragging = useRef<string | null>(null)
  void app.revision.value

  // Expands the ancestors of the current board.
  useEffect(() => {
    if (!ancestors || ancestors.length === 0) return
    setExpanded((previous) => {
      if (ancestors.every((a) => previous.has(a.id))) return previous
      const next = new Set(previous)
      for (const a of ancestors) next.add(a.id)
      return next
    })
  }, [currentId, ancestors?.map((a) => a.id).join('/')])

  const tree = useMemo(() => buildBoardTree(boardList), [boardList])
  const rows = useMemo(() => visibleBoardRows(tree, expanded), [tree, expanded])
  const tabStopId = rows.some((r) => r.entry.board.id === currentId) ? currentId : rows[0]?.entry.board.id ?? null
  const trashCount = trashEntries(app).length

  const toggle = (id: string, open?: boolean) => {
    setExpanded((previous) => {
      const next = new Set(previous)
      if (open ?? !next.has(id)) next.add(id)
      else next.delete(id)
      return next
    })
  }

  const focusAt = (index: number) => {
    const row = rows[Math.max(0, Math.min(rows.length - 1, index))]
    if (row) rowElement(row.entry.board.id)?.focus()
  }

  const onKey = (e: KeyboardEvent, row: VisibleBoardRow) => {
    if (e.target !== e.currentTarget || e.metaKey || e.ctrlKey || e.altKey) return
    const id = row.entry.board.id
    const index = rows.findIndex((r) => r.entry.board.id === id)
    let handled = true
    switch (e.key) {
      case 'ArrowDown': focusAt(index + 1); break
      case 'ArrowUp': focusAt(index - 1); break
      case 'Home': focusAt(0); break
      case 'End': focusAt(rows.length - 1); break
      case 'ArrowRight':
        if (row.hasChildren && !row.expanded) toggle(id, true)
        else if (row.hasChildren) focusAt(index + 1)
        break
      case 'ArrowLeft':
        if (row.hasChildren && row.expanded) toggle(id, false)
        else if (row.parentId) rowElement(row.parentId)?.focus()
        break
      case 'Enter':
      case ' ':
        if (id !== app.currentBoardId.value) app.navigate(id)
        break
      case 'F2': app.sidebarRenamingId.value = id; break
      default: handled = false
    }
    if (handled) {
      // The arrows move in the tree, not the cards of the canvas.
      e.preventDefault()
      e.stopPropagation()
    }
  }

  // MARK: Drag and drop

  const onDragStart = (e: DragEvent, id: string) => {
    if (!e.dataTransfer) return
    dragging.current = id
    e.dataTransfer.setData(BOARD_DRAG_TYPE, id)
    e.dataTransfer.setData('text/plain', core.DeepLink.board(id))
    e.dataTransfer.effectAllowed = 'copyMove'
  }
  const onDragEnd = () => {
    dragging.current = null
    setDropTarget(null)
  }
  const onDragOver = (e: DragEvent, targetId: string | null) => {
    const id = dragging.current
    if (!id || !canMoveBoard(app, id, targetId)) return
    e.preventDefault()
    e.stopPropagation()
    if (e.dataTransfer) e.dataTransfer.dropEffect = 'move'
    const key = targetId ?? ROOT_DROP
    if (dropTarget !== key) setDropTarget(key)
  }
  const onDrop = (e: DragEvent, targetId: string | null) => {
    const id = dragging.current
    dragging.current = null
    setDropTarget(null)
    if (!id || !canMoveBoard(app, id, targetId)) return
    e.preventDefault()
    e.stopPropagation()
    app.moveBoard(id, targetId)
    if (targetId) toggle(targetId, true)
  }

  return (
    <nav class="sidebar" aria-label="Tableros" data-testid="sidebar">
      <div
        class={`sb-scroll${dropTarget === ROOT_DROP ? ' drop-root' : ''}`}
        onDragOver={(e) => onDragOver(e, null)}
        onDragLeave={(e) => { if (e.target === e.currentTarget) setDropTarget(null) }}
        onDrop={(e) => onDrop(e, null)}
      >
        <div class="sb-section-title" id="sidebar-boards-title">Tableros</div>
        <div class="sb-tree" role="tree" aria-labelledby="sidebar-boards-title">
          {rows.map((row) => (
            <SidebarRow
              key={row.entry.board.id}
              row={row}
              current={row.entry.board.id === currentId}
              tabStop={row.entry.board.id === tabStopId}
              dropTarget={dropTarget === row.entry.board.id}
              onToggle={toggle}
              onKey={onKey}
              onDragStart={onDragStart}
              onDragEnd={onDragEnd}
              onDragOver={onDragOver}
              onDrop={onDrop}
            />
          ))}
        </div>
      </div>
      <div class="sb-footer">
        <button type="button" class="sb-footer-button" title="Nuevo tablero raíz" data-testid="sidebar.newBoard" onClick={() => app.createBoard(null)}>
          <IconPlus size={14} /><span>Nuevo tablero</span>
        </button>
        <button
          type="button"
          class="sb-footer-button"
          aria-pressed={boardMapVisible.value ? 'true' : 'false'}
          title="Mapa de tableros"
          data-testid="sidebar.boardMap.toggle"
          onClick={toggleBoardMap}
        >
          <IconMap size={14} /><span>Mapa de tableros</span>
        </button>
        <div class="sb-footer-row">
          <button type="button" class="sb-footer-button" title="Importar un archivo .lienzo" data-testid="sidebar.import" onClick={() => app.chooseArchive()}>
            <IconUpload size={14} /><span>Importar…</span>
          </button>
          <button
            type="button"
            class="sb-footer-button"
            title="Tableros y tarjetas eliminados"
            data-testid="sidebar.trash"
            onClick={() => { trashVisible.value = true }}
          >
            <IconTrash size={14} /><span>Papelera</span>
            {trashCount > 0 ? <span class="sb-count" aria-label={trashCount === 1 ? '1 elemento' : `${trashCount} elementos`}>{trashCount}</span> : null}
          </button>
        </div>
      </div>
      <TrashDialog />
    </nav>
  )
}

/** Drop target key of the empty area of the list (move a board to the root). */
const ROOT_DROP = '\u0000root'
