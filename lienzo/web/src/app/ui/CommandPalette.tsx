// Floating palette over the window: search, quick palette and "go to board"
// (twin of App/Shared/Window/CommandPaletteView.swift). ↑ ↓ move, ↩ opens, ⎋ or a click outside closes.
import { useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import { useApp } from '../context'
import type { AppModel } from '../model'
import type { PaletteMode } from '../state'
import { IconActivity, IconBoard, IconDoc, IconElements, IconInfo, IconSearch, IconSquareCheck, IconText, IconUpload, KindIcon } from './icons'
import { Segmented, trapTab, useEscape, useRestoreFocus } from './modal'
import {
  PALETTE_SCOPES, emptyResultsText, movedSelection, palettePlaceholder, paletteResults, paletteScopeTitle, resultCountText, snippetParts,
} from './palette'
import type { PaletteEntry, PaletteIcon, PaletteScope } from './palette'
import { activatePaletteEntry } from './panelActions'
import { IconBox, IconBraces, IconCommand, IconNewBoard } from './panelIcons'

/** Query and scope of the last search: the search palette reopens with them. */
let lastSearch: { query: string; scope: PaletteScope } | null = null

function EntryIcon({ icon }: { icon: PaletteIcon }) {
  switch (icon) {
    case 'currentBoard': return <IconSquareCheck size={15} />
    case 'search': return <IconSearch size={15} />
    case 'info': return <IconInfo size={15} />
    case 'activity': return <IconActivity size={15} />
    case 'import': return <IconUpload size={15} />
    case 'markdown': return <IconDoc size={15} />
    case 'json': return <IconBraces size={15} />
    case 'archive': return <IconBox size={15} />
    case 'newBoard': return <IconNewBoard size={15} />
    case 'elements': return <IconElements size={15} />
    case 'doc': return <IconText size={15} />
    default: return <KindIcon kind={icon} size={15} />
  }
}

function ModeIcon({ mode }: { mode: PaletteMode }) {
  switch (mode) {
    case 'search': return <IconSearch size={17} />
    case 'quick': return <IconCommand size={17} />
    case 'goToBoard': return <IconBoard size={17} />
  }
}

function PaletteRow({ entry, index, selected, onActivate, onHover }: {
  entry: PaletteEntry; index: number; selected: boolean; onActivate: () => void; onHover: () => void
}) {
  return (
    <div
      id={`palette-result-${index}`}
      class={`palette-row${selected ? ' selected' : ''}`}
      role="option"
      aria-selected={selected ? 'true' : 'false'}
      data-testid={`palette.result.${index}`}
      onMouseMove={onHover}
      // The field keeps the focus (and the keyboard) when a row is pressed.
      onMouseDown={(e) => e.preventDefault()}
      onClick={onActivate}
    >
      <span class="palette-row-icon" aria-hidden="true"><EntryIcon icon={entry.icon} /></span>
      <span class="palette-row-text">
        <span class="palette-row-title ellipsis">{entry.title}</span>
        {entry.snippet ? (
          <span class="palette-row-snippet clamp2">
            {snippetParts(entry.snippet).map((part, i) => (part.match ? <strong key={i}>{part.text}</strong> : <span key={i}>{part.text}</span>))}
          </span>
        ) : null}
        {entry.subtitle ? <span class="palette-row-subtitle ellipsis">{entry.subtitle}</span> : null}
      </span>
    </div>
  )
}

function PalettePanel({ app, mode, query }: { app: AppModel; mode: PaletteMode; query: string }) {
  const field = useRef<HTMLInputElement>(null)
  const list = useRef<HTMLDivElement>(null)
  const panel = useRef<HTMLDivElement>(null)
  const currentBoardId = app.currentBoardId.value
  // Reopening the search brings back its last scope; a search asked with a text ("Buscar «x»" of the quick palette,
  // "En todos los tableros") covers the whole library.
  const [scope, setScope] = useState<PaletteScope>(
    () => (mode === 'search' && query.length === 0 && lastSearch && currentBoardId ? lastSearch.scope : 'library'),
  )
  const [selectedIndex, setSelectedIndex] = useState(0)
  const revision = app.revision.value
  const boardList = app.boardList.value
  const hasBoard = currentBoardId != null && app.doc.value != null

  const close = () => { app.palette.value = null }
  useRestoreFocus()
  useEscape(true, close)

  // Opening the search palette brings back the last search, selected so typing replaces it.
  const remembered = useRef(lastSearch).current
  useLayoutEffect(() => {
    const input = field.current
    if (!input) return
    input.focus({ preventScroll: true })
    if (mode === 'search' && query.length === 0 && remembered && remembered.query.length > 0) {
      app.palette.value = { mode, query: remembered.query }
      input.value = remembered.query
      input.select()
    } else {
      input.setSelectionRange(input.value.length, input.value.length)
    }
  }, [mode])

  if (mode === 'search') lastSearch = { query, scope }

  const results = useMemo(
    () => paletteResults({ mode, query, scope }, {
      boardList,
      currentBoardId,
      hasBoard,
      search: (text, boardId, limit) => app.store.search(text, boardId, null, limit),
    }),
    [mode, query, scope, revision, boardList, currentBoardId, hasBoard],
  )
  const selected = Math.min(selectedIndex, Math.max(0, results.length - 1))

  useLayoutEffect(() => {
    list.current?.querySelector(`#palette-result-${selected}`)?.scrollIntoView({ block: 'nearest' })
  }, [selected, results])

  const setQuery = (value: string) => {
    if (value === query) return
    setSelectedIndex(0)
    app.palette.value = { mode, query: value }
  }
  const activate = (index: number) => {
    const entry = results[index]
    if (!entry) return
    setSelectedIndex(0)
    activatePaletteEntry(app, entry)
  }

  const onKeyDown = (e: KeyboardEvent) => {
    if (e.isComposing) return
    // Typing never reaches the canvas shortcuts; ⌘ / Ctrl combinations (⌘K, ⌘F…) still switch palettes.
    if (!e.metaKey && !e.ctrlKey) e.stopPropagation()
    switch (e.key) {
      case 'ArrowDown':
        e.preventDefault()
        setSelectedIndex(movedSelection(selected, 1, results.length))
        break
      case 'ArrowUp':
        e.preventDefault()
        setSelectedIndex(movedSelection(selected, -1, results.length))
        break
      case 'Enter':
        e.preventDefault()
        activate(selected)
        break
      case 'Tab':
        // The palette is modal: Tab stays between the field and the scope picker.
        if (panel.current) trapTab(e, panel.current)
        break
    }
  }

  const showResults = results.length > 0 || query.length > 0
  return (
    <div class="palette-layer" onPointerDown={(e) => { if (e.target === e.currentTarget) close() }}>
      <div ref={panel} class="palette" role="dialog" aria-modal="true" aria-label={palettePlaceholder(mode)} data-testid="palette" onKeyDown={onKeyDown}>
        <div class="palette-header">
          <span class="palette-mode-icon" aria-hidden="true"><ModeIcon mode={mode} /></span>
          <input
            ref={field}
            class="palette-field"
            type="text"
            role="combobox"
            aria-expanded={results.length > 0 ? 'true' : 'false'}
            aria-controls="palette-results"
            aria-autocomplete="list"
            aria-activedescendant={results.length > 0 ? `palette-result-${selected}` : undefined}
            aria-label={palettePlaceholder(mode)}
            placeholder={palettePlaceholder(mode)}
            autocomplete="off"
            autocapitalize="off"
            autocorrect="off"
            spellcheck={false}
            value={query}
            data-testid="palette.field"
            onInput={(e) => setQuery((e.currentTarget as HTMLInputElement).value)}
          />
          {mode === 'search' ? (
            <Segmented
              class="palette-scope"
              label="Alcance"
              testId="palette.scope"
              options={PALETTE_SCOPES.map((value) => ({ value, label: paletteScopeTitle(value) }))}
              value={currentBoardId == null ? 'library' : scope}
              disabled={currentBoardId == null}
              onChange={(value) => {
                setScope(value)
                setSelectedIndex(0)
              }}
            />
          ) : null}
        </div>
        {showResults ? (
          results.length === 0 ? (
            <div class="palette-empty" role="status" data-testid="palette.empty">{emptyResultsText(mode, query)}</div>
          ) : (
            <div ref={list} id="palette-results" class="palette-results" role="listbox" aria-label="Resultados">
              {results.map((entry, index) => (
                <PaletteRow
                  key={entry.id}
                  entry={entry}
                  index={index}
                  selected={index === selected}
                  onActivate={() => activate(index)}
                  onHover={() => { if (index !== selected) setSelectedIndex(index) }}
                />
              ))}
            </div>
          )
        ) : null}
        <div class="palette-footer">
          <span><kbd>↑</kbd><kbd>↓</kbd> navegar</span>
          <span><kbd>↩</kbd> abrir</span>
          <span><kbd>esc</kbd> cerrar</span>
          <span class="palette-footer-spacer" />
          {mode === 'search' && results.length > 0 ? <span data-testid="palette.count">{resultCountText(results.length)}</span> : null}
        </div>
      </div>
    </div>
  )
}

/** Renders `app.palette` (modes `quick`, `goToBoard` and `search`). */
export function CommandPalette() {
  const app = useApp()
  const state = app.palette.value
  if (!state) return null
  return <PalettePanel key={state.mode} app={app} mode={state.mode} query={state.query} />
}
