// Overlays above the window: context menus, confirmation, status toast, image lightbox, URL prompt, export dialog,
// keyboard help and the trash (twins of URLPromptSheet.swift, StatusToast of CommonViews.swift and the native menus,
// alerts and save panels of the Mac app), and the «Mover a…» picker of boards and folders.
import { useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import type { ExportFormat } from '../../core'
import { useApp } from '../context'
import type { ContextMenuItem } from '../state'
import { cardCountText, exportFormatTitle, relativeTime } from './activity'
import { IconBoard, IconCheck, IconChevron, IconClose, IconDownload, IconFolder, IconSidebar, IconTrash, KindIcon } from './icons'
import { moveDestinations } from './libraryTree'
import type { LibraryRef, MoveDestinationRow } from './libraryTree'
import { Modal, useEscape, useInterval, useRestoreFocus } from './modal'
import { restoreTrashEntry, trashActorName, trashEntries } from './panelActions'
import { IconInfoFill, IconWarningFill } from './panelIcons'
import { SHORTCUT_GROUPS, isApplePlatform, shortcutCaps } from './shortcuts'
import { exportFormatChoice, trashVisible } from './uiState'

// MARK: - Context menu

const MENU_MARGIN = 6

interface MenuListProps {
  items: ContextMenuItem[]
  /** Preferred top-left corner (viewport points). */
  x: number
  y: number
  /** Item of the parent menu this submenu hangs from: it flips to its left side when there is no room. */
  anchor?: DOMRect
  /** The menu was opened with the keyboard: its first item starts highlighted. */
  keyboard: boolean
  closeAll: () => void
  /** Closes this submenu and gives the focus back to its parent. */
  back?: () => void
}

const selectable = (item: ContextMenuItem) => !item.separator && !item.disabled

function MenuList({ items, x, y, anchor, keyboard, closeAll, back }: MenuListProps) {
  const root = useRef<HTMLDivElement>(null)
  const [active, setActive] = useState<number>(() => (keyboard ? items.findIndex(selectable) : -1))
  const [submenu, setSubmenu] = useState<{ index: number; rect: DOMRect; keyboard: boolean } | null>(null)
  const [position, setPosition] = useState<{ left: number; top: number } | null>(null)

  // Placed after measuring: kept inside the viewport, submenus flipped to the other side when needed. Until then the
  // menu is transparent, not hidden: a hidden element cannot take the focus.
  useLayoutEffect(() => {
    const el = root.current
    if (!el) return
    const width = el.offsetWidth
    const height = el.offsetHeight
    const maxLeft = window.innerWidth - width - MENU_MARGIN
    const maxTop = window.innerHeight - height - MENU_MARGIN
    let left = x
    if (left > maxLeft) left = anchor ? anchor.left - width + 3 : maxLeft
    left = Math.max(MENU_MARGIN, Math.min(left, maxLeft))
    const top = Math.max(MENU_MARGIN, Math.min(y, maxTop))
    setPosition({ left, top })
    // A submenu opened by hovering leaves the focus (and the arrow keys) on its parent.
    if (!anchor || keyboard) el.focus({ preventScroll: true })
  }, [x, y])

  const step = (from: number, delta: number): number => {
    const n = items.length
    for (let k = 1; k <= n; k++) {
      const index = (((from + delta * k) % n) + n) % n
      if (selectable(items[index])) return index
    }
    return from
  }

  const openSubmenu = (index: number, viaKeyboard: boolean) => {
    const row = root.current?.querySelector<HTMLElement>(`[data-index="${index}"]`)
    if (!row || !items[index]?.submenu?.length) return
    setSubmenu({ index, rect: row.getBoundingClientRect(), keyboard: viaKeyboard })
  }

  const activate = (index: number, viaKeyboard: boolean) => {
    const item = items[index]
    if (!item || !selectable(item)) return
    if (item.submenu) {
      openSubmenu(index, viaKeyboard)
      return
    }
    closeAll()
    item.action?.()
  }

  const onKeyDown = (e: KeyboardEvent) => {
    let handled = true
    switch (e.key) {
      case 'ArrowDown': setActive(step(active < 0 ? -1 : active, 1)); setSubmenu(null); break
      case 'ArrowUp': setActive(step(active < 0 ? 0 : active, -1)); setSubmenu(null); break
      case 'Home': setActive(step(-1, 1)); setSubmenu(null); break
      case 'End': setActive(step(0, -1)); setSubmenu(null); break
      case 'ArrowRight': if (active >= 0 && items[active]?.submenu && selectable(items[active])) openSubmenu(active, true); break
      case 'ArrowLeft': if (back) back(); break
      case 'Enter':
      case ' ': if (active >= 0) activate(active, true); break
      case 'Tab': closeAll(); break
      default: handled = false
    }
    // No key typed in a menu reaches the canvas shortcuts.
    e.stopPropagation()
    if (handled) e.preventDefault()
  }

  const open = submenu ? items[submenu.index] : null
  return (
    <>
      <div
        ref={root}
        class="ctx-menu"
        role="menu"
        tabIndex={-1}
        style={position ? { left: `${position.left}px`, top: `${position.top}px` } : { left: `${x}px`, top: `${y}px`, opacity: 0, pointerEvents: 'none' }}
        onKeyDown={onKeyDown}
        onContextMenu={(e) => e.preventDefault()}
      >
        {items.map((item, index) => {
          if (item.separator) return <div key={index} class="ctx-separator" role="separator" />
          const hasSubmenu = item.submenu != null
          const isOpen = submenu?.index === index
          const classes = ['ctx-item']
          if (index === active || isOpen) classes.push('active')
          if (item.destructive) classes.push('destructive')
          if (item.disabled) classes.push('disabled')
          return (
            <div
              key={index}
              class={classes.join(' ')}
              role={item.checked != null ? 'menuitemcheckbox' : 'menuitem'}
              aria-checked={item.checked != null ? (item.checked ? 'true' : 'false') : undefined}
              aria-disabled={item.disabled ? 'true' : undefined}
              aria-haspopup={hasSubmenu ? 'menu' : undefined}
              aria-expanded={hasSubmenu ? (isOpen ? 'true' : 'false') : undefined}
              data-index={index}
              data-testid={item.testId}
              onPointerEnter={() => {
                if (item.disabled) {
                  setActive(-1)
                  setSubmenu(null)
                  return
                }
                if (document.activeElement !== root.current) root.current?.focus({ preventScroll: true })
                setActive(index)
                if (hasSubmenu) openSubmenu(index, false)
                else setSubmenu(null)
              }}
              onClick={(e) => {
                e.stopPropagation()
                activate(index, false)
              }}
            >
              <span class="ctx-check" aria-hidden="true">{item.checked ? <IconCheck size={13} /> : null}</span>
              <span class="ctx-label">{item.label}</span>
              {hasSubmenu ? <span class="ctx-arrow" aria-hidden="true"><IconChevron size={12} /></span> : null}
            </div>
          )
        })}
      </div>
      {submenu && open?.submenu ? (
        <MenuList
          key={submenu.index}
          items={open.submenu}
          x={submenu.rect.right - 3}
          y={submenu.rect.top - 5}
          anchor={submenu.rect}
          keyboard={submenu.keyboard}
          closeAll={closeAll}
          back={() => {
            setSubmenu(null)
            root.current?.focus({ preventScroll: true })
          }}
        />
      ) : null}
    </>
  )
}

function ContextMenu({ items, x, y }: { items: ContextMenuItem[]; x: number; y: number }) {
  const app = useApp()
  const layer = useRef<HTMLDivElement>(null)
  const close = () => { app.contextMenu.value = null }
  useRestoreFocus()
  useEscape(true, close)
  useLayoutEffect(() => {
    const outside = (e: Event) => {
      if (e.target instanceof Node && layer.current?.contains(e.target)) return
      close()
    }
    window.addEventListener('pointerdown', outside, true)
    window.addEventListener('wheel', outside, { capture: true, passive: true })
    window.addEventListener('resize', close)
    window.addEventListener('blur', close)
    return () => {
      window.removeEventListener('pointerdown', outside, true)
      window.removeEventListener('wheel', outside, true)
      window.removeEventListener('resize', close)
      window.removeEventListener('blur', close)
    }
  }, [])
  return (
    <div ref={layer} class="ctx-layer" data-testid="contextMenu">
      <MenuList items={items} x={x} y={y} keyboard={false} closeAll={close} />
    </div>
  )
}

/** Renders `app.contextMenu`. Closes on a press outside, Escape, a window resize, or after running an item. */
export function ContextMenuLayer() {
  const app = useApp()
  const state = app.contextMenu.value
  const seq = useRef({ state, key: 0 })
  if (seq.current.state !== state) seq.current = { state, key: seq.current.key + 1 }
  if (!state || state.items.length === 0) return null
  return <ContextMenu key={seq.current.key} items={state.items} x={state.x} y={state.y} />
}

// MARK: - Confirmation

/** Renders `app.confirm` (delete a board…). Enter confirms, Escape cancels. */
export function ConfirmDialog() {
  const app = useApp()
  const state = app.confirm.value
  if (!state) return null
  const cancel = () => { app.confirm.value = null }
  const confirm = () => {
    app.confirm.value = null
    state.onConfirm()
  }
  return (
    <Modal
      title={state.title}
      role="alertdialog"
      class="confirm-dialog"
      testId="confirm"
      width={380}
      onClose={cancel}
      onSubmit={confirm}
      initialFocus="[data-testid='confirm.ok']"
      footer={
        <>
          <button type="button" class="button" data-testid="confirm.cancel" onClick={cancel}>Cancelar</button>
          <button type="button" class={`button ${state.destructive ? 'destructive' : 'primary'}`} data-testid="confirm.ok" onClick={confirm}>
            {state.confirmLabel}
          </button>
        </>
      }
    >
      <p class="modal-message">{state.message}</p>
    </Modal>
  )
}

// MARK: - Status toast

/** Transient message at the bottom of the window (`app.statusMessage`). */
export function Toast() {
  const app = useApp()
  const message = app.statusMessage.value
  if (!message) return null
  const error = message.style === 'error'
  return (
    <div class="toast-layer">
      <div key={message.id} class={`toast${error ? ' error' : ''}`} role={error ? 'alert' : 'status'} aria-live={error ? 'assertive' : 'polite'} data-testid="status.message">
        <span class="toast-icon" aria-hidden="true">{error ? <IconWarningFill size={15} /> : <IconInfoFill size={15} />}</span>
        <span class="toast-text">{message.text}</span>
        <button type="button" class="toast-close" aria-label="Cerrar" title="Cerrar" onClick={() => { app.statusMessage.value = null }}>
          <IconClose size={11} />
        </button>
      </div>
    </div>
  )
}

// MARK: - Lightbox

function LightboxView({ assetId, title }: { assetId: string; title: string }) {
  const app = useApp()
  const root = useRef<HTMLDivElement>(null)
  const close = () => { app.lightbox.value = null }
  useRestoreFocus()
  useEscape(true, close)
  useLayoutEffect(() => {
    root.current?.focus({ preventScroll: true })
  }, [])
  const url = app.assetUrl(assetId)
  return (
    <div
      ref={root}
      class="lightbox"
      role="dialog"
      aria-modal="true"
      aria-label={title}
      tabIndex={-1}
      data-testid="lightbox"
      onClick={close}
      onKeyDown={(e) => {
        if (!e.metaKey && !e.ctrlKey) e.stopPropagation()
        if (e.key === 'Tab') {
          // Two buttons: keep the focus on them.
          const buttons = [...(root.current?.querySelectorAll<HTMLElement>('button') ?? [])]
          const index = buttons.indexOf(document.activeElement as HTMLElement)
          e.preventDefault()
          buttons[(index + (e.shiftKey ? -1 : 1) + buttons.length) % buttons.length]?.focus()
        }
      }}
    >
      <div class="lightbox-bar" onClick={(e) => e.stopPropagation()}>
        <span class="lightbox-title ellipsis">{title}</span>
        <button type="button" class="lightbox-button" data-testid="lightbox.download" onClick={() => app.downloadAsset(assetId)}>
          <IconDownload size={15} /> Descargar
        </button>
        <button type="button" class="lightbox-button icon-only" aria-label="Cerrar" title="Cerrar (Esc)" data-testid="lightbox.close" onClick={close}>
          <IconClose size={15} />
        </button>
      </div>
      <div class="lightbox-stage">
        {url ? <img class="lightbox-image" src={url} alt={title} draggable={false} data-testid="lightbox.image" /> : <span class="spinner" role="status" aria-label="Cargando imagen" />}
      </div>
    </div>
  )
}

/** Renders `app.lightbox`: the image at full size. Escape or a click closes it. */
export function Lightbox() {
  const app = useApp()
  const state = app.lightbox.value
  if (!state) return null
  return <LightboxView key={state.assetId} assetId={state.assetId} title={state.title} />
}

// MARK: - URL prompt

function UrlPromptDialog({ kind }: { kind: 'link' | 'video' }) {
  const app = useApp()
  const [text, setText] = useState('')
  const input = useRef<HTMLInputElement>(null)
  const close = () => { app.urlPrompt.value = null }
  const confirm = () => {
    const raw = text.trim()
    if (raw.length === 0) return
    // The card appears at once; its preview loads on the canvas.
    if (app.createLink(raw, kind)) app.urlPrompt.value = null
    else input.current?.select()
  }
  // Browsers ask for permission when a page reads the clipboard on its own: a paste button instead.
  const canPaste = typeof navigator !== 'undefined' && typeof navigator.clipboard?.readText === 'function'
  const paste = () => {
    navigator.clipboard.readText().then(
      (clip) => {
        const first = clip.trim()
        if (first.length > 0) setText(first.split('\n')[0])
        input.current?.focus()
      },
      () => app.show('El navegador no permitió leer el portapapeles', 'error'),
    )
  }
  return (
    <Modal
      title={kind === 'video' ? 'Añadir video de YouTube' : 'Añadir enlace'}
      class="url-prompt"
      testId="sheet.url"
      width={440}
      onClose={close}
      onSubmit={confirm}
      initialFocus="input"
      footerStart={canPaste ? <button type="button" class="button" data-testid="sheet.url.paste" onClick={paste}>Pegar</button> : null}
      footer={
        <>
          <button type="button" class="button" data-testid="sheet.url.cancel" onClick={close}>Cancelar</button>
          <button type="button" class="button primary" data-testid="sheet.url.confirm" disabled={text.trim().length === 0} onClick={confirm}>Añadir</button>
        </>
      }
    >
      <input
        ref={input}
        class="text-field"
        type="text"
        inputMode="url"
        autocomplete="off"
        autocapitalize="off"
        autocorrect="off"
        spellcheck={false}
        aria-label={kind === 'video' ? 'URL del video de YouTube' : 'URL del enlace'}
        placeholder={kind === 'video' ? 'https://www.youtube.com/watch?v=…' : 'https://…'}
        value={text}
        data-testid="sheet.url.field"
        onInput={(e) => setText((e.currentTarget as HTMLInputElement).value)}
      />
    </Modal>
  )
}

/** Renders `app.urlPrompt`: asks for the URL of a new link or YouTube video card. */
export function UrlPrompt() {
  const app = useApp()
  const kind = app.urlPrompt.value
  if (!kind) return null
  return <UrlPromptDialog key={kind} kind={kind} />
}

// MARK: - Export

const EXPORT_FORMATS: readonly { format: ExportFormat; extension: string; detail: string }[] = [
  { format: 'md', extension: '.md', detail: 'Texto legible para otras apps de notas' },
  { format: 'json', extension: '.json', detail: 'Datos del tablero para programas' },
  { format: 'lienzo', extension: '.lienzo', detail: 'Copia completa con imágenes, para importar en Lienzo' },
]

function ExportDialogView({ boardId }: { boardId: string }) {
  const app = useApp()
  const entry = app.entry(boardId)
  const [format, setFormat] = useState<ExportFormat>(exportFormatChoice.value)
  const [withChildren, setWithChildren] = useState(false)
  const close = () => { app.exportDialog.value = null }
  const hasChildren = (entry?.childCount ?? 0) > 0
  const confirm = () => {
    exportFormatChoice.value = format
    app.exportDialog.value = null
    app.exportBoard(boardId, format, withChildren && hasChildren)
  }
  if (!entry) return null
  return (
    <Modal
      title="Exportar tablero"
      class="export-dialog"
      testId="export"
      width={420}
      onClose={close}
      onSubmit={confirm}
      initialFocus="input[type='radio']:checked"
      footer={
        <>
          <button type="button" class="button" data-testid="export.cancel" onClick={close}>Cancelar</button>
          <button type="button" class="button primary" data-testid="export.confirm" onClick={confirm}>Exportar</button>
        </>
      }
    >
      <p class="modal-message ellipsis">«{entry.board.title}» · {cardCountText(entry.itemCount)}</p>
      <div class="export-formats" role="radiogroup" aria-label="Formato">
        {EXPORT_FORMATS.map((option) => (
          <label key={option.format} class={`export-format${format === option.format ? ' selected' : ''}`}>
            <input
              type="radio"
              name="export-format"
              value={option.format}
              checked={format === option.format}
              data-testid={`export.format.${option.format}`}
              onChange={() => setFormat(option.format)}
            />
            <span class="export-format-text">
              <span class="export-format-title">{exportFormatTitle(option.format)} <span class="secondary">({option.extension})</span></span>
              <span class="secondary small">{option.detail}</span>
            </span>
          </label>
        ))}
      </div>
      <label class={`checkbox-row${hasChildren ? '' : ' disabled'}`}>
        <input
          type="checkbox"
          checked={withChildren && hasChildren}
          disabled={!hasChildren}
          data-testid="export.includeChildren"
          onChange={(e) => setWithChildren((e.currentTarget as HTMLInputElement).checked)}
        />
        <span>Incluir sub-tableros</span>
        {!hasChildren ? <span class="secondary small">(este tablero no tiene)</span> : null}
      </label>
    </Modal>
  )
}

/** Renders `app.exportDialog`: format and "Incluir sub-tableros", then `app.exportBoard`. */
export function ExportDialog() {
  const app = useApp()
  const state = app.exportDialog.value
  void app.revision.value
  if (!state) return null
  return <ExportDialogView key={state.boardId} boardId={state.boardId} />
}

// MARK: - Keyboard help

/** Renders the keyboard shortcuts while `app.helpVisible`. */
export function HelpSheet() {
  const app = useApp()
  const apple = useMemo(isApplePlatform, [])
  if (!app.helpVisible.value) return null
  const close = () => { app.helpVisible.value = false }
  return (
    <Modal title="Atajos de teclado" class="help-sheet" testId="help" width={640} onClose={close} closeButton initialFocus=".modal-close">
      <div class="help-groups">
        {SHORTCUT_GROUPS.map((group) => (
          <section key={group.title} class="help-group" aria-label={group.title}>
            <h3 class="panel-heading">{group.title}</h3>
            <table class="help-table">
              <tbody>
                {group.shortcuts.map((shortcut) => (
                  <tr key={shortcut.keys + shortcut.label}>
                    <th scope="row">{shortcut.label}</th>
                    <td>
                      {shortcutCaps(shortcut.keys, apple).map((caps, index) => (
                        <span key={index} class="keys">
                          {index > 0 ? <span class="keys-or">o</span> : null}
                          {caps.map((cap, i) => <kbd key={i}>{cap}</kbd>)}
                        </span>
                      ))}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </section>
        ))}
      </div>
    </Modal>
  )
}

// MARK: - Trash

function TrashDialogView() {
  const app = useApp()
  const [now, setNow] = useState(() => Date.now())
  useInterval(() => setNow(Date.now()), 30_000)
  void app.revision.value
  const entries = trashEntries(app)
  const close = () => { trashVisible.value = false }
  return (
    <Modal title="Papelera" class="trash-dialog" testId="trash" width={460} onClose={close} closeButton initialFocus=".modal-close">
      {entries.length === 0 ? (
        <div class="panel-placeholder">
          <IconTrash size={26} />
          <div>La papelera está vacía</div>
        </div>
      ) : (
        <>
          <p class="modal-message secondary">Carpetas, tableros y tarjetas eliminados que todavía se pueden restaurar.</p>
          <ul class="trash-list">
            {entries.map((entry) => (
              <li key={entry.id} class="trash-row" data-testid={`trash.entry.${entry.id}`}>
                <span class="trash-icon" aria-hidden="true">
                  {entry.entity === 'folder' ? <IconFolder size={15} /> : entry.entity === 'board' ? <IconBoard size={15} /> : <KindIcon kind="note" size={15} />}
                </span>
                <span class="trash-text">
                  <span class="trash-title ellipsis">
                    {entry.title.length > 0 ? entry.title
                      : entry.entity === 'folder' ? 'Carpeta sin nombre' : entry.entity === 'board' ? 'Tablero sin título' : 'Tarjeta sin título'}
                  </span>
                  <span class="secondary small ellipsis">
                    {entry.entity === 'folder' ? 'Carpeta con su contenido' : entry.entity === 'board' ? 'Tablero'
                      : `Tarjeta de «${app.entry(entry.boardId)?.board.title ?? 'tablero eliminado'}»`}
                    {' · '}{trashActorName(entry.actor)}{' · '}{relativeTime(entry.deletedAt, now)}
                  </span>
                </span>
                <button type="button" class="button small" data-testid={`trash.restore.${entry.id}`} onClick={() => restoreTrashEntry(app, entry)}>Restaurar</button>
              </li>
            ))}
          </ul>
        </>
      )}
    </Modal>
  )
}

/** "Papelera": deleted folders, boards and cards that can still be restored. Shown while `trashVisible` (uiState.ts). */
export function TrashDialog() {
  if (!trashVisible.value) return null
  return <TrashDialogView />
}

// MARK: - Mover a…

function destinationIcon(row: MoveDestinationRow) {
  switch (row.kind) {
    case 'root': return <IconSidebar size={14} />
    case 'folder': return <IconFolder size={14} />
    case 'board': return <IconBoard size={14} />
  }
}

function MoveToDialogView({ item }: { item: LibraryRef }) {
  const app = useApp()
  const tree = app.libraryTree.value
  const close = () => { app.moveDialog.value = null }
  const title = item.kind === 'board' ? app.entry(item.id)?.board.title : app.folderEntry(item.id)?.folder.title
  const rows = useMemo(() => moveDestinations(tree, item), [tree, item.kind, item.id])
  if (title == null) return null
  const choose = (row: MoveDestinationRow) => {
    if (row.disabled) return
    close()
    app.moveLibraryItem(item, row.id == null ? null : { kind: row.kind === 'folder' ? 'folder' : 'board', id: row.id })
  }
  return (
    <Modal
      title={`Mover «${title}» a…`}
      class="move-dialog"
      testId="moveTo.sheet"
      width={400}
      onClose={close}
      initialFocus=".move-row:not([disabled])"
      footer={<button type="button" class="button" data-testid="moveTo.cancel" onClick={close}>Cancelar</button>}
    >
      <p class="modal-message secondary">
        {item.kind === 'folder' ? 'Elige la carpeta de destino o la raíz de la biblioteca.' : 'Elige una carpeta, un tablero (como sub-tablero) o la raíz.'}
      </p>
      <div class="move-list" role="listbox" aria-label="Destinos">
        {rows.map((row) => (
          <button
            key={row.id ?? 'root'}
            type="button"
            role="option"
            aria-selected="false"
            class={`move-row${row.kind === 'root' ? ' root' : ''}`}
            disabled={row.disabled}
            style={{ paddingLeft: `${8 + row.depth * 16}px` }}
            data-testid={row.id == null ? 'moveTo.destination.root' : `moveTo.destination.${row.id}`}
            onClick={() => choose(row)}
          >
            <span class="move-icon" aria-hidden="true">{destinationIcon(row)}</span>
            <span class="ellipsis">{row.title}</span>
          </button>
        ))}
      </div>
    </Modal>
  )
}

/** «Mover a…»: `app.moveDialog` (a board or folder) goes to the root, a folder or (boards only) a board. */
export function MoveToDialog() {
  const app = useApp()
  const item = app.moveDialog.value
  void app.revision.value
  if (!item) return null
  return <MoveToDialogView key={`${item.kind}:${item.id}`} item={item} />
}
