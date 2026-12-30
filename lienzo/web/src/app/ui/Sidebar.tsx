// Sidebar: the library tree (folders, then boards, with disclosure), the current board highlighted, inline rename
// (double-click, F2 or the context menu), new board / folder, «Mover a…», delete, and drag: a board row onto the
// canvas creates a reference card; a board or folder onto a folder row goes inside it, a board onto a board row
// becomes its sub-board, and onto the «Biblioteca» area goes to the root (twin of App/Lienzo/Window/SidebarView.swift).
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import * as core from '../../core'
import type { BoardListEntry, ExportFormat, FolderListEntry } from '../../core'
import { useApp } from '../context'
import type { AppModel } from '../model'
import type { ContextMenuItem } from '../state'
import { exportFormatTitle } from './activity'
import { checkLibraryMove, libraryAncestors, visibleLibraryRows } from './libraryTree'
import type { LibraryRef, LibraryRow } from './libraryTree'
import { IconBoard, IconChevron, IconFolder, IconFolderPlus, IconMore, IconPlus, IconTrash, IconUpload } from './icons'
import { copyBoardLink, requestExport, trashEntries } from './panelActions'
import { IconLock, IconMap, IconShield } from './panelIcons'
import { boardMapVisible, isNarrowScreen, toggleBoardMap, trashVisible } from './uiState'

/** Drag type of a board row (the canvas drop handler creates a reference card from it). */
import { BOARD_DRAG_TYPE } from '../insert'
export { BOARD_DRAG_TYPE }

/** Drag type of a folder row (only the sidebar accepts it). */
export const FOLDER_DRAG_TYPE = 'application/x-lienzo-folder'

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
  items.push({ label: 'Mover a…', action: () => { app.moveDialog.value = { kind: 'board', id: boardId } }, testId: 'sidebar.menu.moveTo' })
  if (entry.board.parentId != null || app.store.folderOfBoard(entry.board) != null) {
    items.push({ label: 'Mover a la raíz', action: () => app.moveBoard(boardId, null), testId: 'sidebar.menu.moveToRoot' })
  }
  items.push(
    { separator: true },
    { label: 'Eliminar…', destructive: true, action: () => app.requestDeleteBoard(boardId), testId: 'sidebar.menu.delete' },
  )
  return items
}

/** Context menu of a folder row. */
export function folderMenu(app: AppModel, folderId: string): ContextMenuItem[] {
  if (!app.folderEntry(folderId)) return []
  return [
    { label: 'Nuevo tablero', action: () => app.createBoard(null, folderId), testId: 'sidebar.menu.newBoardInFolder' },
    { label: 'Nueva carpeta', action: () => app.createFolder(folderId), testId: 'sidebar.menu.newFolder' },
    { label: 'Renombrar', action: () => { app.folderRenamingId.value = folderId }, testId: 'sidebar.menu.rename' },
    { label: 'Mover a…', action: () => { app.moveDialog.value = { kind: 'folder', id: folderId } }, testId: 'sidebar.menu.moveTo' },
    { separator: true },
    { label: 'Eliminar carpeta…', destructive: true, action: () => app.requestDeleteFolder(folderId), testId: 'sidebar.menu.deleteFolder' },
  ]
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

function RenameField({ id, title, folder }: { id: string; title: string; folder: boolean }) {
  const app = useApp()
  const input = useRef<HTMLInputElement>(null)
  const renaming = folder ? app.folderRenamingId : app.sidebarRenamingId
  useLayoutEffect(() => {
    input.current?.focus({ preventScroll: true })
    input.current?.select()
  }, [])
  const commit = () => {
    if (renaming.value !== id) return
    const draft = input.current?.value ?? ''
    renaming.value = null
    if (folder) app.renameFolder(id, draft)
    else app.renameBoard(id, draft)
  }
  const label = folder ? 'Nombre de la carpeta' : 'Nombre del tablero'
  return (
    <input
      ref={input}
      class="sb-rename"
      type="text"
      defaultValue={title}
      placeholder={label}
      aria-label={label}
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
          renaming.value = null
          focusRow(id)
        }
      }}
    />
  )
}

function rowElement(id: string): HTMLElement | null {
  return document.querySelector<HTMLElement>(`.sidebar [data-row-id="${id}"]`)
}

/** Gives the keyboard focus back to a row once it is drawn again (after a rename). */
function focusRow(id: string): void {
  requestAnimationFrame(() => rowElement(id)?.focus({ preventScroll: true }))
}

interface RowProps {
  row: LibraryRow
  current: boolean
  tabStop: boolean
  dropTarget: DropState | null
  onToggle: (id: string, open?: boolean) => void
  onKey: (e: KeyboardEvent, row: LibraryRow) => void
  onDragStart: (e: DragEvent, ref: LibraryRef) => void
  onDragEnd: () => void
  onDragOver: (e: DragEvent, ref: LibraryRef) => void
  onDrop: (e: DragEvent, ref: LibraryRef) => void
}

/** How a row shows the drag over it: a valid drop, or one that would be refused (a cycle). */
type DropState = 'ok' | 'refused'

function dropClass(state: DropState | null): string | null {
  return state === 'ok' ? 'drop-target' : state === 'refused' ? 'drop-refused' : null
}

function Disclosure({ row, title, testId, onToggle }: { row: LibraryRow; title: string; testId: string; onToggle: (id: string) => void }) {
  if (!row.hasChildren) return <span class="sb-disclosure-space" aria-hidden="true" />
  return (
    <button
      type="button"
      class={`sb-disclosure${row.expanded ? ' open' : ''}`}
      tabIndex={-1}
      aria-label={row.expanded ? `Contraer ${title}` : `Expandir ${title}`}
      data-testid={testId}
      onClick={(e) => {
        e.stopPropagation()
        onToggle(row.node.id)
      }}
      onDblClick={(e) => e.stopPropagation()}
    >
      <IconChevron size={11} />
    </button>
  )
}

function FolderRow({ row, entry, tabStop, dropTarget, onToggle, onKey, onDragStart, onDragEnd, onDragOver, onDrop }: Omit<RowProps, 'current'> & { entry: FolderListEntry }) {
  const app = useApp()
  const folder = entry.folder
  const renaming = app.folderRenamingId.value === folder.id
  const ref: LibraryRef = { kind: 'folder', id: folder.id }
  const showMenu = (x: number, y: number) => {
    app.contextMenu.value = { x, y, items: folderMenu(app, folder.id) }
  }
  const classes = ['sb-row', 'sb-folder']
  const drop = dropClass(dropTarget)
  if (drop) classes.push(drop)
  if (renaming) classes.push('renaming')
  const count = entry.folderCount + entry.boardCount
  return (
    <div
      class={classes.join(' ')}
      role="treeitem"
      aria-level={row.depth + 1}
      aria-selected="false"
      aria-expanded={row.hasChildren ? (row.expanded ? 'true' : 'false') : undefined}
      aria-label={`Carpeta ${folder.title}`}
      tabIndex={tabStop ? 0 : -1}
      style={{ paddingLeft: `${6 + row.depth * 14}px` }}
      data-row-id={folder.id}
      data-folder-id={folder.id}
      data-testid={`sidebar.folder.${folder.id}`}
      draggable={!renaming}
      onClick={() => { if (!renaming) onToggle(folder.id) }}
      onDblClick={() => { app.folderRenamingId.value = folder.id }}
      onKeyDown={(e) => onKey(e, row)}
      onContextMenu={(e) => {
        e.preventDefault()
        const rect = (e.currentTarget as HTMLElement).getBoundingClientRect()
        const fromKeyboard = e.clientX === 0 && e.clientY === 0
        showMenu(fromKeyboard ? rect.left + 24 : e.clientX, fromKeyboard ? rect.bottom : e.clientY)
      }}
      onDragStart={(e) => onDragStart(e, ref)}
      onDragEnd={onDragEnd}
      onDragOver={(e) => onDragOver(e, ref)}
      onDrop={(e) => onDrop(e, ref)}
    >
      <Disclosure row={row} title={folder.title} testId={`sidebar.folder.${folder.id}.disclosure`} onToggle={onToggle} />
      <span class="sb-icon" aria-hidden="true"><IconFolder size={14} /></span>
      {renaming ? <RenameField id={folder.id} title={folder.title} folder /> : (
        <>
          <span class="sb-title ellipsis">{folder.title}</span>
          {count > 0 ? <span class="sb-count" aria-label={count === 1 ? '1 elemento' : `${count} elementos`}>{count}</span> : null}
          <button
            type="button"
            class="sb-more"
            tabIndex={-1}
            aria-label={`Acciones de ${folder.title}`}
            title="Acciones"
            data-testid={`sidebar.folder.${folder.id}.more`}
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

function SidebarRow({ row, entry, current, tabStop, dropTarget, onToggle, onKey, onDragStart, onDragEnd, onDragOver, onDrop }: RowProps & { entry: BoardListEntry }) {
  const app = useApp()
  const board = entry.board
  const ref: LibraryRef = { kind: 'board', id: board.id }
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
  const drop = dropClass(dropTarget)
  if (drop) classes.push(drop)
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
      data-row-id={board.id}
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
      onDragStart={(e) => onDragStart(e, ref)}
      onDragEnd={onDragEnd}
      onDragOver={(e) => onDragOver(e, ref)}
      onDrop={(e) => onDrop(e, ref)}
    >
      <Disclosure row={row} title={board.title} testId={`sidebar.board.${board.id}.disclosure`} onToggle={onToggle} />
      <span class="sb-icon" title={permissionHint(board.permission)} aria-hidden="true"><PermissionIcon permission={board.permission} /></span>
      {renaming ? <RenameField id={board.id} title={board.title} folder={false} /> : (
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
  const tree = app.libraryTree.value
  const currentId = app.currentBoardId.value
  const ancestors = app.doc.value?.ancestors
  const reveal = app.revealFolderId.value
  const [expanded, setExpanded] = useState<Set<string>>(() => new Set(tree.map((n) => n.id)))
  const [dropTarget, setDropTarget] = useState<{ key: string; state: DropState } | null>(null)
  const dragging = useRef<LibraryRef | null>(null)
  void app.revision.value

  const expandAll = (ids: readonly string[]) => {
    setExpanded((previous) => {
      if (ids.every((id) => previous.has(id))) return previous
      const next = new Set(previous)
      for (const id of ids) next.add(id)
      return next
    })
  }

  // Expands the folders and boards above the current board.
  useEffect(() => {
    if (currentId) expandAll(libraryAncestors(tree, currentId))
  }, [currentId, ancestors?.map((a) => a.id).join('/'), tree])

  // Opens a folder something was just created or moved in.
  useEffect(() => {
    if (!reveal) return
    expandAll([...libraryAncestors(tree, reveal), reveal])
    app.revealFolderId.value = null
  }, [reveal, tree])

  const rows = useMemo(() => visibleLibraryRows(tree, expanded), [tree, expanded])
  const tabStopId = rows.some((r) => r.node.id === currentId) ? currentId : rows[0]?.node.id ?? null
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
    if (row) rowElement(row.node.id)?.focus()
  }

  const onKey = (e: KeyboardEvent, row: LibraryRow) => {
    if (e.target !== e.currentTarget || e.metaKey || e.ctrlKey || e.altKey) return
    const id = row.node.id
    const index = rows.findIndex((r) => r.node.id === id)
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
        if (row.node.kind === 'folder') toggle(id)
        else if (id !== app.currentBoardId.value) app.navigate(id)
        break
      case 'F2':
        if (row.node.kind === 'folder') app.folderRenamingId.value = id
        else app.sidebarRenamingId.value = id
        break
      default: handled = false
    }
    if (handled) {
      // The arrows move in the tree, not the cards of the canvas.
      e.preventDefault()
      e.stopPropagation()
    }
  }

  // MARK: Drag and drop

  const onDragStart = (e: DragEvent, ref: LibraryRef) => {
    if (!e.dataTransfer) return
    e.stopPropagation()
    dragging.current = ref
    if (ref.kind === 'board') {
      e.dataTransfer.setData(BOARD_DRAG_TYPE, ref.id)
      e.dataTransfer.setData('text/plain', core.DeepLink.board(ref.id))
      e.dataTransfer.effectAllowed = 'copyMove'
    } else {
      e.dataTransfer.setData(FOLDER_DRAG_TYPE, ref.id)
      e.dataTransfer.effectAllowed = 'move'
    }
  }
  const onDragEnd = () => {
    dragging.current = null
    setDropTarget(null)
  }
  /** Whether the dragged row may be dropped on `target` (null = the root): moves, or a refused cycle. */
  const dropState = (target: LibraryRef | null): DropState | null => {
    const item = dragging.current
    if (!item || item.id === target?.id) return null
    switch (checkLibraryMove(tree, item, target)) {
      case 'ok': return 'ok'
      case 'cycle': return 'refused'
      default: return null
    }
  }
  const onDragOver = (e: DragEvent, target: LibraryRef | null) => {
    // A row the item cannot go into is no drop target, and neither is the root area behind it.
    if (target && dragging.current) e.stopPropagation()
    const state = dropState(target)
    if (!state) {
      if (target && dropTarget) setDropTarget(null)
      return
    }
    e.preventDefault()
    e.stopPropagation()
    // A refused drop still reaches `onDrop`, which says why («No se puede mover «X» dentro de sí mismo»).
    if (e.dataTransfer) e.dataTransfer.dropEffect = 'move'
    const key = target?.id ?? ROOT_DROP
    if (dropTarget?.key !== key || dropTarget.state !== state) setDropTarget({ key, state })
  }
  const onDrop = (e: DragEvent, target: LibraryRef | null) => {
    const item = dragging.current
    const state = dropState(target)
    dragging.current = null
    setDropTarget(null)
    if (!item || !state) return
    e.preventDefault()
    e.stopPropagation()
    // A refused drop (a cycle) shows «No se puede mover «X» dentro de sí mismo».
    if (app.moveLibraryItem(item, target) && target) toggle(target.id, true)
  }
  const rowDrop = (id: string): DropState | null => (dropTarget?.key === id ? dropTarget.state : null)

  return (
    <nav class="sidebar" aria-label="Tableros" data-testid="sidebar">
      <div
        class={`sb-scroll${dropTarget?.key === ROOT_DROP ? ' drop-root' : ''}`}
        data-testid="sidebar.root"
        onDragOver={(e) => onDragOver(e, null)}
        onDragLeave={(e) => { if (e.target === e.currentTarget) setDropTarget(null) }}
        onDrop={(e) => onDrop(e, null)}
      >
        <div class="sb-section-title" id="sidebar-boards-title" title="Suelta aquí un tablero o una carpeta para llevarlo a la raíz">Biblioteca</div>
        <div class="sb-tree" role="tree" aria-labelledby="sidebar-boards-title">
          {rows.map((row) => row.node.kind === 'folder' ? (
            <FolderRow
              key={row.node.id}
              row={row}
              entry={row.node.entry}
              tabStop={row.node.id === tabStopId}
              dropTarget={rowDrop(row.node.id)}
              onToggle={toggle}
              onKey={onKey}
              onDragStart={onDragStart}
              onDragEnd={onDragEnd}
              onDragOver={onDragOver}
              onDrop={onDrop}
            />
          ) : (
            <SidebarRow
              key={row.node.id}
              row={row}
              entry={row.node.entry}
              current={row.node.id === currentId}
              tabStop={row.node.id === tabStopId}
              dropTarget={rowDrop(row.node.id)}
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
        <button type="button" class="sb-footer-button" title="Nueva carpeta en la raíz" data-testid="sidebar.newFolder" onClick={() => app.createFolder(null)}>
          <IconFolderPlus size={14} /><span>Nueva carpeta</span>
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
            title="Tableros, carpetas y tarjetas eliminados"
            data-testid="sidebar.trash"
            onClick={() => { trashVisible.value = true }}
          >
            <IconTrash size={14} /><span>Papelera</span>
            {trashCount > 0 ? <span class="sb-count" aria-label={trashCount === 1 ? '1 elemento' : `${trashCount} elementos`}>{trashCount}</span> : null}
          </button>
        </div>
      </div>
    </nav>
  )
}

/** Drop target key of the empty area of the list (move a board or folder to the root). */
const ROOT_DROP = '\u0000root'
