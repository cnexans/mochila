// Window layout (twin of ContentView.swift, MainToolbar.swift and BreadcrumbView.swift).
import type { ComponentChildren } from 'preact'
import { CanvasView } from '../canvas/CanvasView'
import { AppContext, useApp } from '../context'
import { importArchives } from '../insert'
import { IS_MAC } from '../keyboard'
import type { AppModel } from '../model'
import { saveState } from '../saveState'
import { BoardMap } from './BoardMap'
import { toggleBoardMap } from './boardGraph'
import { CommandPalette } from './CommandPalette'
import { ElementsPanel } from './ElementsPanel'
import { TemplatesPanel } from './TemplatesPanel'
import {
  IconActivity, IconBack, IconBoard, IconTemplates, IconColumn, IconConnect, IconDownload, IconElements, IconForward, IconHelp, IconImage, IconInfo, IconLink,
  IconNote, IconRedo, IconSearch, IconSidebar, IconUndo, IconUp, IconUpload, IconVideo,
} from './icons'
import { Inspector } from './Inspector'
import { ConfirmDialog, ContextMenuLayer, ExportDialog, HelpSheet, Lightbox, MoveToDialog, Toast, TrashDialog, UrlPrompt } from './overlays'
import { trashEntries } from './panelActions'
import { trashVisible } from './uiState'
import { Sidebar } from './Sidebar'

const MOD = IS_MAC ? '⌘' : 'Ctrl+'

export interface BootAction { label: string; run: () => void; primary?: boolean }

export function BootScreen({ message, detail, action, actions }: { message: string; detail?: string; action?: BootAction; actions?: BootAction[] }) {
  return (
    <div class="boot" data-testid="boot">
      <div class="boot-title">Lienzo</div>
      <div>{message}</div>
      {detail ? <div class="secondary small">{detail}</div> : null}
      <div class="welcome-actions">
        {(actions ?? (action ? [{ ...action, primary: true }] : [])).map((a) => (
          <button key={a.label} type="button" class={`button${a.primary ? ' primary' : ''}`} onClick={a.run}>{a.label}</button>
        ))}
      </div>
    </div>
  )
}

function ToolButton({ label, help, testId, onClick, disabled, active, badge, children }: {
  label: string; help: string; testId: string; onClick: () => void; disabled?: boolean; active?: boolean; badge?: number
  children: ComponentChildren
}) {
  return (
    <button type="button" class={`tool${active ? ' active' : ''}`} title={help} aria-label={help} aria-pressed={active}
      data-testid={testId} disabled={disabled} onClick={onClick}>
      <span class="tool-icon">{children}{badge ? <span class="tool-badge" data-testid={`${testId}.badge`}>{badge}</span> : null}</span>
      <span class="tool-label">{label}</span>
    </button>
  )
}

function Toolbar() {
  const app = useApp()
  const has = app.currentBoardId.value != null && app.doc.value != null
  const pending = app.pendingBatchCount.value
  const save = saveState.value
  const undo = app.undoEntries.value
  const redo = app.redoEntries.value
  return (
    <header class="toolbar" aria-label="Herramientas">
      <div class="toolbar-group">
        <button type="button" class="icon-button" title={`Mostrar u ocultar la barra lateral (${MOD}\\)`} aria-label="Barra lateral"
          data-testid="toolbar.sidebar" onClick={() => { app.sidebarVisible.value = !app.sidebarVisible.value }}><IconSidebar size={16} /></button>
        <button type="button" class="icon-button" title={undo.length ? `Deshacer: ${undo[undo.length - 1].title} (${MOD}Z)` : 'Deshacer'}
          aria-label="Deshacer" data-testid="toolbar.undo" disabled={undo.length === 0} onClick={() => app.undo()}><IconUndo size={16} /></button>
        <button type="button" class="icon-button" title={redo.length ? `Rehacer: ${redo[redo.length - 1].title} (${IS_MAC ? '⇧⌘Z' : 'Ctrl+Y'})` : 'Rehacer'}
          aria-label="Rehacer" data-testid="toolbar.redo" disabled={redo.length === 0} onClick={() => app.redo()}><IconRedo size={16} /></button>
      </div>
      <div class="toolbar-group tools">
        <ToolButton label="Nota" help="Nueva nota (N)" testId="toolbar.newNote" disabled={!has} onClick={() => app.createNote()}><IconNote size={17} /></ToolButton>
        <ToolButton label="Elementos" help="Notas adhesivas, formas y piezas de sistemas (E)" testId="toolbar.elements" disabled={!has} onClick={() => { app.showsElements.value = true }}><IconElements size={17} /></ToolButton>
        <ToolButton label="Enlace" help="Añadir un enlace (L)" testId="toolbar.newLink" disabled={!has} onClick={() => { app.urlPrompt.value = 'link' }}><IconLink size={17} /></ToolButton>
        <ToolButton label="Imagen" help="Añadir imágenes (I)" testId="toolbar.newImage" disabled={!has} onClick={() => app.chooseImages()}><IconImage size={17} /></ToolButton>
        <ToolButton label="Video" help="Añadir un video de YouTube (V)" testId="toolbar.newVideo" disabled={!has} onClick={() => { app.urlPrompt.value = 'video' }}><IconVideo size={17} /></ToolButton>
        <ToolButton label="Columna" help="Nueva columna (C)" testId="toolbar.newColumn" disabled={!has} onClick={() => app.createColumn()}><IconColumn size={17} /></ToolButton>
        <ToolButton label="Tablero" help="Nuevo sub-tablero (B)" testId="toolbar.newBoard" disabled={!has} onClick={() => app.createChildBoardCard()}><IconBoard size={17} /></ToolButton>
        <ToolButton label="Plantillas" help="Empezar con una plantilla: retros, planes, mapas, diagramas" testId="toolbar.templates" onClick={() => { app.showsTemplates.value = true }}><IconTemplates size={17} /></ToolButton>
        <ToolButton label="Conectar" help="Conectar las tarjetas seleccionadas (K)" testId="toolbar.connect"
          disabled={!has || app.selection.value.length < 2} onClick={() => app.connectSelection()}><IconConnect size={17} /></ToolButton>
      </div>
      <div class="toolbar-group">
        <span class={`save-state ${save}`} data-testid="toolbar.saveState" role="status"
          title={save === 'error' ? 'No se pudo guardar en este navegador' : 'La biblioteca se guarda en este navegador'}>
          {save === 'saving' ? 'Guardando…' : save === 'error' ? 'Sin guardar' : 'Guardado'}
        </span>
        <ToolButton label="Abrir" help={`Importar un archivo .lienzo (${IS_MAC ? '⇧⌘O' : 'Ctrl+Shift+O'})`} testId="toolbar.import" onClick={() => app.chooseArchive()}><IconUpload size={17} /></ToolButton>
        <ToolButton label="Descargar" help={`Descargar este tablero como archivo (${IS_MAC ? '⇧⌘E' : 'Ctrl+Shift+E'})`} testId="toolbar.export" disabled={!has}
          onClick={() => { const id = app.currentBoardId.value; if (id) app.exportDialog.value = { boardId: id } }}><IconDownload size={17} /></ToolButton>
        <ToolButton label="Buscar" help={`Buscar en los tableros (${MOD}F)`} testId="toolbar.search" onClick={() => app.openPalette('search')}><IconSearch size={17} /></ToolButton>
        <ToolButton label="Este tablero" help="Este tablero: ruta, hijos y enlaces" testId="toolbar.info" disabled={!has}
          active={app.inspector.value === 'info'} onClick={() => app.toggleInspector('info')}><IconInfo size={17} /></ToolButton>
        <ToolButton label="Actividad" help={pending > 0 ? `Actividad: ${pending} ${pending === 1 ? 'cambio' : 'cambios'} por revisar` : 'Actividad reciente'}
          testId="toolbar.activity" active={app.inspector.value === 'activity'} badge={pending} onClick={() => app.toggleInspector('activity')}><IconActivity size={17} /></ToolButton>
        <button type="button" class="icon-button" title="Atajos de teclado (?)" aria-label="Ayuda" data-testid="toolbar.help"
          onClick={() => { app.helpVisible.value = true }}><IconHelp size={16} /></button>
      </div>
    </header>
  )
}

function Breadcrumb() {
  const app = useApp()
  const doc = app.doc.value
  if (!doc) return null
  void app.backStack.value
  void app.forwardStack.value
  const ancestors = doc.ancestors
  const collapsed = ancestors.length > 3 ? ancestors.slice(1, ancestors.length - 1) : []
  const shown = collapsed.length > 0 ? [ancestors[0], ancestors[ancestors.length - 1]] : ancestors
  return (
    <nav class="breadcrumb" aria-label="Ruta del tablero" data-testid="breadcrumb">
      <button type="button" class="icon-button small" title={`Atrás (${MOD}[)`} aria-label="Atrás" data-testid="breadcrumb.back"
        disabled={!app.canGoBack} onClick={() => app.goBack()}><IconBack size={14} /></button>
      <button type="button" class="icon-button small" title={`Adelante (${MOD}])`} aria-label="Adelante" data-testid="breadcrumb.forward"
        disabled={!app.canGoForward} onClick={() => app.goForward()}><IconForward size={14} /></button>
      <button type="button" class="icon-button small" title={`Tablero padre (${MOD}↑)`} aria-label="Tablero padre" data-testid="breadcrumb.parent"
        disabled={!app.canGoToParent} onClick={() => app.goToParent()}><IconUp size={14} /></button>
      <div class="breadcrumb-path">
        {shown.map((ancestor, index) => (
          <>
            <button key={ancestor.id} type="button" class="crumb" data-testid={`breadcrumb.board.${ancestor.id}`} onClick={() => app.navigate(ancestor.id)}>{ancestor.title}</button>
            <span class="crumb-sep" aria-hidden="true">›</span>
            {index === 0 && collapsed.length > 0 ? (
              <>
                <button type="button" class="crumb" title={collapsed.map((b) => b.title).join(' › ')} aria-label="Tableros intermedios"
                  onClick={(e) => {
                    const r = (e.currentTarget as HTMLElement).getBoundingClientRect()
                    app.contextMenu.value = { x: r.left, y: r.bottom + 4, items: collapsed.map((b) => ({ label: b.title, action: () => app.navigate(b.id) })) }
                  }}>…</button>
                <span class="crumb-sep" aria-hidden="true">›</span>
              </>
            ) : null}
          </>
        ))}
        <span class="crumb current" data-testid="breadcrumb.current">{doc.snapshot.board.title}</span>
        {doc.snapshot.board.permission !== 'free' ? (
          <span class="crumb-lock" title="Permiso de los agentes en este tablero">{doc.snapshot.board.permission === 'readonly' ? 'solo lectura para agentes' : 'los agentes piden confirmación'}</span>
        ) : null}
      </div>
    </nav>
  )
}

function Welcome() {
  const app = useApp()
  return (
    <div class="welcome" data-testid="welcome"
      onDragOver={(e) => e.preventDefault()}
      onDrop={(e) => {
        e.preventDefault()
        const files = [...(e.dataTransfer?.files ?? [])]
        if (files.length) void importArchives(app, files)
      }}>
      <div class="welcome-title">Lienzo</div>
      <p>Tableros visuales que viven en este navegador: sin cuenta y sin servidor. Abre un archivo <code>.lienzo</code> para editarlo aquí, o descárgalo para llevarlo a las apps de Mac, iPad y Android.</p>
      <div class="welcome-actions">
        <button type="button" class="button primary" data-testid="welcome.newBoard" onClick={() => app.createBoard(null)}>Nuevo tablero</button>
        <button type="button" class="button" data-testid="welcome.import" onClick={() => app.chooseArchive()}>Abrir archivo .lienzo…</button>
      </div>
      <p class="secondary small">También puedes soltar aquí un archivo .lienzo.</p>
      {app.revision.value >= 0 && trashEntries(app).length > 0 ? (
        <button type="button" class="button small" data-testid="welcome.trash" onClick={() => { trashVisible.value = true }}>Papelera</button>
      ) : null}
    </div>
  )
}

function Banners() {
  const app = useApp()
  return (
    <>
      {!app.ownsLibrary.value ? (
        <div class="banner error" role="alert" data-testid="banner.lostOwnership">
          Lienzo se abrió en otra pestaña: esta copia ya no guarda cambios.
          <button type="button" class="button small" onClick={() => location.reload()}>Recargar aquí</button>
        </div>
      ) : null}
      {app.storageError.value ? (
        <div class="banner error" role="alert" data-testid="banner.storage">
          {app.storageError.value}
          <button type="button" class="button small" onClick={() => { app.storageError.value = null }}>Entendido</button>
        </div>
      ) : null}
    </>
  )
}

export function App({ app }: { app: AppModel }) {
  const hasBoards = app.boardList.value.length > 0 || app.folderList.value.length > 0
  const showCanvas = app.currentBoardId.value != null && app.doc.value != null
  return (
    <AppContext.Provider value={app}>
      <div class="app" data-testid="app">
        <Toolbar />
        <Banners />
        <div class="main">
          {app.sidebarVisible.value && hasBoards ? <Sidebar /> : null}
          <div class="center">
            {showCanvas ? <><Breadcrumb /><CanvasView /></> : <Welcome />}
          </div>
          {app.inspector.value ? <Inspector /> : null}
        </div>
        <BoardMap />
        <TrashDialog />
        <CommandPalette />
        <ElementsPanel />
        <TemplatesPanel />
        <UrlPrompt />
        <ExportDialog />
        <MoveToDialog />
        <ConfirmDialog />
        <Lightbox />
        <HelpSheet />
        <ContextMenuLayer />
        <Toast />
      </div>
    </AppContext.Provider>
  )
}

export { toggleBoardMap }
