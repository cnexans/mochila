// The app model: library, navigation, current board, canvas interactions and user actions. Twin of the native
// apps' AppModel (App/Shared/Model/AppModel*.swift), LibraryModel, BoardDocument, NavigationModel and CanvasModel.
import { batch, computed, signal } from '@preact/signals'
import * as core from '../core'
import type {
  Board, BoardListEntry, Connection, FolderListEntry, Item, ItemColor, LienzoStore, Writer, WriteResult,
} from '../core'
import {
  CanvasLayout, CardMetrics, COLUMN_INSET, MIN_COLUMN_HEIGHT, PLACEMENT_PADDING, R, VP, freeOrigin,
} from './geometry'
import type { Point, Rect, Size, Viewport } from './geometry'
import { toggleTask } from './markdown'
import type { BrowserAssets, LibraryStorage } from './persist'
import {
  AGENT_HIGHLIGHT_MS, BOARD_PREVIEW_LIMIT, FLASH_MS, UNDO_LIMIT,
} from './state'
import type {
  AgentEdit, AgentPresence, BoardCardInfo, BoardDoc, CardDragState, ConfirmState, ConnectDragState, ContextMenuState,
  EditingState, FlashState, ImageCardInfo, InspectorTab, LabelEditingState, LinkPreviewInfo, MarqueeState, NudgeState,
  PaletteMode, PendingCard, RefCardInfo, ResizeState, StatusMessage, URLPromptKind, UndoEntry, WikiAutocompleteState,
} from './state'
import { userMessage } from './errors'
import { buildLibraryTree, checkLibraryMove, cycleMessage, folderDeletionCounts, folderDeletionText } from './ui/libraryTree'
import type { LibraryNode, LibraryRef } from './ui/libraryTree'

const USER = 'user'
const NUDGE_SAVE_DELAY = 400
/** How far right of a card the pointer still counts as hovering it (so the connect dot can be reached). */
const CONNECT_DOT_REACH = 28

const placeAt = (x: number, y: number): core.Placement => ({ type: 'at', x, y })
const PLACE_AUTO: core.Placement = { type: 'auto' }
const TEMPLATE_LANGUAGE_KEY = 'lienzo.templateLanguage'

/** The language last chosen in the template gallery; otherwise English for an English browser, Spanish for the rest. */
function storedTemplateLanguage(): core.TemplateLanguage {
  try {
    const stored = core.templateLanguageFrom(localStorage.getItem(TEMPLATE_LANGUAGE_KEY))
    if (stored) return stored
  } catch {
    // No storage (private mode, tests): fall through to the browser's language.
  }
  return typeof navigator !== 'undefined' && /^en\b/i.test(navigator.language ?? '') ? 'en' : 'es'
}

/** Whether a note already is this element. */
export function isElement(item: core.Item, preset: core.ElementPreset): boolean {
  return (item.content.look ?? null) === preset.look && (item.content.icon ?? null) === preset.icon
}

export class AppModel {
  // MARK: Library
  readonly boardList = signal<BoardListEntry[]>([])
  readonly boardsById = computed(() => new Map(this.boardList.value.map((e) => [e.board.id, e])))
  /** Sidebar folders (schema v4), tree order. */
  readonly folderList = signal<FolderListEntry[]>([])
  readonly foldersById = computed(() => new Map(this.folderList.value.map((e) => [e.folder.id, e])))
  /** Folders and boards as the sidebar shows them (`libraryTree.ts`). */
  readonly libraryTree = computed<LibraryNode[]>(() => buildLibraryTree(this.folderList.value, this.boardList.value))
  readonly undoEntries = signal<UndoEntry[]>([])
  readonly redoEntries = signal<UndoEntry[]>([])
  readonly agentEdits = signal<Map<string, AgentEdit>>(new Map())
  readonly agentPresence = signal<AgentPresence | null>(null)
  /** Bumps on every committed write. */
  readonly revision = signal(0)
  readonly pendingBatchCount = signal(0)
  /** Bumps when an asset's object URL becomes available. */
  readonly assetRevision = signal(0)
  private agentPurgeTimer: ReturnType<typeof setInterval> | null = null

  // MARK: Navigation
  readonly currentBoardId = signal<string | null>(null)
  readonly backStack = signal<string[]>([])
  readonly forwardStack = signal<string[]>([])

  // MARK: Document
  readonly doc = signal<BoardDoc | null>(null)
  readonly layout = signal<CanvasLayout>(CanvasLayout.empty)
  private measured = new Map<string, number>()
  private pendingHeights = new Map<string, number>()
  private heightFlushScheduled = false

  // MARK: Canvas
  readonly viewport = signal<Viewport>(VP.initial())
  readonly canvasSize = signal<Size>({ width: 0, height: 0 })
  /** Selected card ids in selection order. */
  readonly selection = signal<string[]>([])
  readonly selectionSet = computed(() => new Set(this.selection.value))
  readonly selectedConnectionId = signal<string | null>(null)
  readonly hoveredCardId = signal<string | null>(null)
  readonly drag = signal<CardDragState | null>(null)
  readonly resize = signal<ResizeState | null>(null)
  readonly connectDrag = signal<ConnectDragState | null>(null)
  readonly marquee = signal<MarqueeState | null>(null)
  readonly nudge = signal<NudgeState | null>(null)
  readonly editing = signal<EditingState | null>(null)
  readonly labelEditing = signal<LabelEditingState | null>(null)
  readonly wikiAutocomplete = signal<WikiAutocompleteState | null>(null)
  readonly flash = signal<FlashState | null>(null)
  readonly playingVideoId = signal<string | null>(null)
  readonly pendingCards = signal<PendingCard[]>([])
  /** Link cards whose preview is being fetched. */
  readonly loadingPreviews = signal<Set<string>>(new Set())
  readonly showsMinimap = signal(true)
  /** Last pointer position over the canvas (canvas points), for zooming around the cursor and pasting there. */
  pointer: Point | null = null
  private savedViewports = new Map<string, Viewport>()
  private needsInitialViewport = false
  private pendingFocusItemId: string | null = null
  private nudgeTimer: ReturnType<typeof setTimeout> | null = null
  /** A drag or resize cancelled with Escape: the rest of that gesture is ignored. */
  cancelledGestureId: string | null = null
  suppressedWikiLocation: number | null = null
  /** Replaces text in the open note editor (set by the editor component). */
  noteEditorReplace: ((start: number, length: number, text: string) => void) | null = null

  // MARK: Window
  readonly statusMessage = signal<StatusMessage | null>(null)
  /** «Elementos» is open. */
  readonly showsElements = signal(false)
  /** The template gallery («Plantillas»). */
  readonly showsTemplates = signal(false)
  /** Language of the words of a template (remembered in this browser). */
  readonly templateLanguage = signal<core.TemplateLanguage>(storedTemplateLanguage())
  readonly urlPrompt = signal<URLPromptKind | null>(null)
  readonly sidebarRenamingId = signal<string | null>(null)
  /** Folder whose sidebar row shows the rename field. */
  readonly folderRenamingId = signal<string | null>(null)
  /** The «Mover a…» picker of a board or folder. */
  readonly moveDialog = signal<LibraryRef | null>(null)
  /** Folder the sidebar should open (a folder just created or something just moved into it). */
  readonly revealFolderId = signal<string | null>(null)
  readonly sidebarVisible = signal(true)
  readonly inspector = signal<InspectorTab | null>(null)
  readonly palette = signal<{ mode: PaletteMode; query: string } | null>(null)
  readonly contextMenu = signal<ContextMenuState | null>(null)
  readonly confirm = signal<ConfirmState | null>(null)
  readonly exportDialog = signal<{ boardId: string } | null>(null)
  readonly lightbox = signal<{ assetId: string; mime: string; title: string } | null>(null)
  readonly helpVisible = signal(false)
  /** Batch whose changes the activity panel should reveal. */
  readonly revealedBatchId = signal<string | null>(null)
  /** False once another tab took the library over: this tab stops writing. */
  readonly ownsLibrary = signal(true)
  /** Storage problem to show (the library could not be saved). */
  readonly storageError = signal<string | null>(null)
  private statusSeq = 0
  private statusTimer: ReturnType<typeof setTimeout> | null = null
  private ownBatchIds = new Set<string>()
  /** Hooks installed by other modules (link previews, provenance, persistence of small settings). */
  onLinksCreated: ((items: Item[], batchId: string | null) => void) | null = null
  onBoardRemembered: ((boardId: string | null) => void) | null = null
  /** Actions provided by the insert / preview modules (installed at startup). */
  refreshLinkPreview: (itemId: string) => void = () => {}
  downloadImage: (itemId: string) => void = () => {}
  chooseImages: () => void = () => {}
  pasteFromClipboard: (splitLines: boolean) => void = () => {}
  dropOnCanvas: (data: DataTransfer, canvasPoint: Point) => void = () => {}
  chooseArchive: () => void = () => {}
  downloadAsset: (assetId: string) => void = () => {}
  exportBoard: (boardId: string, format: core.ExportFormat, withChildren: boolean) => void = () => {}
  /** Bumps when the color scheme changes (canvases redraw with the new theme colors). */
  readonly themeRevision = signal(0)

  constructor(
    readonly store: LienzoStore,
    readonly assets: BrowserAssets,
    readonly storage: LibraryStorage | null,
  ) {
    assets.onUrlReady = () => { this.assetRevision.value += 1 }
  }

  start(rememberedBoardId: string | null): void {
    this.refreshBoardList()
    const fromHash = core.DeepLink.parse(hashDeepLink(location.hash) ?? '')
    if (fromHash && this.boardsById.value.has(fromHash.boardId)) {
      this.open(fromHash.boardId, false, fromHash.itemId)
    } else if (rememberedBoardId && this.boardsById.value.has(rememberedBoardId)) {
      this.open(rememberedBoardId, false)
    } else if (this.boardList.value.length > 0) {
      this.open(this.boardList.value[0].board.id, false)
    }
  }

  // MARK: - Library

  refreshBoardList(): void {
    try {
      this.boardList.value = this.store.boardList()
      this.folderList.value = this.store.folderList()
      this.pendingBatchCount.value = core.batches(this.store, 'pending', null, null, 500).length
    } catch (e) {
      console.error(e)
    }
  }

  entry(boardId: string): BoardListEntry | null {
    return this.boardsById.value.get(boardId) ?? null
  }

  folderEntry(folderId: string): FolderListEntry | null {
    return this.foldersById.value.get(folderId) ?? null
  }

  get hasBoard(): boolean {
    return this.currentBoardId.value != null && this.doc.value != null
  }

  get currentBoard(): Board | null {
    return this.doc.value?.snapshot.board ?? null
  }

  item(id: string): Item | null {
    return this.doc.value?.itemsById.get(id) ?? null
  }

  /** Titles of the cards of a board that a `[[Board#Card]]` link can name (wiki autocomplete). */
  cardTitles(boardId: string): string[] {
    const seen = new Set<string>()
    const out: string[] = []
    try {
      for (const item of this.store.items(boardId)) {
        if (item.kind === 'column' || item.kind === 'board' || item.kind === 'ref') continue
        const title = this.store.displayTitle(item).trim()
        if (!title || seen.has(title.toLowerCase())) continue
        seen.add(title.toLowerCase())
        out.push(title)
      }
    } catch (e) {
      console.error(e)
    }
    return out
  }

  /** Runs a user write as one batch (one undo step). Errors are shown; null on failure. */
  perform<T>(title: string, body: (w: Writer) => T, recordUndo = true): WriteResult<T> | null {
    if (!this.ownsLibrary.value) {
      this.show('Lienzo se abrió en otra pestaña: esta copia ya no guarda cambios', 'error')
      return null
    }
    if (this.nudge.value) this.flushNudge()
    try {
      const result = this.store.write(USER, title, body)
      if (result.batch) {
        this.ownBatchIds.add(result.batch.id)
        if (recordUndo) this.recordUndo(result.batch.id, title)
      }
      this.afterOwnWrite()
      return result
    } catch (e) {
      this.report(e)
      this.afterOwnWrite()
      return null
    }
  }

  /** A write made outside `perform` (preview fills continuing a batch): refreshes everything. */
  noteWrite(): void {
    this.afterOwnWrite()
  }

  afterOwnWrite(): void {
    batch(() => {
      this.revision.value += 1
      this.refreshBoardList()
      this.pruneNavigation()
      this.reloadCurrentBoard()
    })
  }

  private recordUndo(batchId: string, title: string): void {
    const entries = [...this.undoEntries.value, { batchId, title }]
    this.undoEntries.value = entries.length > UNDO_LIMIT ? entries.slice(entries.length - UNDO_LIMIT) : entries
    this.redoEntries.value = []
  }

  forgetUndo(batchId: string): void {
    this.undoEntries.value = this.undoEntries.value.filter((e) => e.batchId !== batchId)
    this.redoEntries.value = this.redoEntries.value.filter((e) => e.batchId !== batchId)
  }

  get canUndo(): boolean { return this.undoEntries.value.length > 0 }
  get canRedo(): boolean { return this.redoEntries.value.length > 0 }

  undo(): void { this.undoOrRedo(false) }
  redo(): void { this.undoOrRedo(true) }

  /** False (with a message) in a tab that no longer owns the library: nothing may be written. */
  private canWrite(): boolean {
    if (this.ownsLibrary.value) return true
    this.show('Lienzo se abrió en otra pestaña: esta copia ya no guarda cambios', 'error')
    return false
  }

  private undoOrRedo(redo: boolean): void {
    if (!this.canWrite()) return
    this.commitEditing()
    this.flushNudge()
    const from = redo ? this.redoEntries : this.undoEntries
    const to = redo ? this.undoEntries : this.redoEntries
    const entry = from.value[from.value.length - 1]
    if (!entry) return
    try {
      const result = this.store.write(USER, `${redo ? 'Rehacer' : 'Deshacer'}: ${entry.title}`, (w) => core.undoBatch(w, entry.batchId))
      from.value = from.value.slice(0, -1)
      if (result.batch) this.ownBatchIds.add(result.batch.id)
      const undoId = result.value.undoBatchId
      if (undoId) to.value = [...to.value, { batchId: undoId, title: entry.title }]
      this.afterOwnWrite()
      const n = result.value.conflicts.length
      if (n > 0) {
        this.show(n === 1 ? '1 cambio no se deshizo: se modificó después' : `${n} cambios no se deshicieron: se modificaron después`)
      }
    } catch (e) {
      from.value = from.value.slice(0, -1)
      this.report(e)
      this.afterOwnWrite()
    }
  }

  markAgentEdits(itemIds: string[], actor: string, imported = false): void {
    if (itemIds.length === 0) return
    const now = Date.now()
    const edits = new Map(this.agentEdits.value)
    for (const id of itemIds) edits.set(id, { actor, at: now, imported })
    this.agentEdits.value = edits
    if (this.agentPurgeTimer == null) {
      this.agentPurgeTimer = setInterval(() => this.purgeAgentEdits(), 1000)
    }
  }

  private purgeAgentEdits(): void {
    const cutoff = Date.now() - AGENT_HIGHLIGHT_MS
    const kept = new Map([...this.agentEdits.value].filter(([, e]) => e.at > cutoff))
    if (kept.size !== this.agentEdits.value.size) this.agentEdits.value = kept
    if (kept.size === 0 && this.agentPurgeTimer != null) {
      clearInterval(this.agentPurgeTimer)
      this.agentPurgeTimer = null
    }
  }

  // MARK: - Status

  show(text: string, style: 'info' | 'error' = 'info'): void {
    const message = { id: ++this.statusSeq, text, style }
    this.statusMessage.value = message
    if (this.statusTimer) clearTimeout(this.statusTimer)
    this.statusTimer = setTimeout(() => {
      if (this.statusMessage.value?.id === message.id) this.statusMessage.value = null
    }, 4000)
  }

  report(error: unknown): void {
    if (!(error instanceof core.LienzoError)) console.error(error)
    this.show(userMessage(error), 'error')
  }

  // MARK: - Navigation

  navigate(boardId: string, focusItem: string | null = null): void {
    this.open(boardId, true, focusItem)
  }

  open(boardId: string, recordHistory: boolean, focusItem: string | null = null): void {
    if (!this.store.board(boardId)) {
      this.show('El tablero ya no existe', 'error')
      return
    }
    this.commitEditing()
    this.commitLabelEditing()
    if (this.currentBoardId.value === boardId && this.doc.value?.snapshot.board.id === boardId) {
      if (focusItem) this.focus(focusItem)
      return
    }
    this.saveViewport()
    const current = this.currentBoardId.value
    batch(() => {
      if (recordHistory && current) {
        this.backStack.value = [...this.backStack.value, current].slice(-100)
        this.forwardStack.value = []
      }
      this.currentBoardId.value = boardId
      this.enterCurrentBoard(focusItem)
    })
  }

  get canGoBack(): boolean { return this.backStack.value.length > 0 }
  get canGoForward(): boolean { return this.forwardStack.value.length > 0 }

  goBack(): void { this.step(this.backStack, this.forwardStack) }
  goForward(): void { this.step(this.forwardStack, this.backStack) }

  private step(from: typeof this.backStack, to: typeof this.backStack): void {
    this.commitEditing()
    this.commitLabelEditing()
    this.pruneNavigation()
    const target = from.value[from.value.length - 1]
    if (!target) return
    this.saveViewport()
    batch(() => {
      from.value = from.value.slice(0, -1)
      if (this.currentBoardId.value) to.value = [...to.value, this.currentBoardId.value]
      this.currentBoardId.value = target
      this.enterCurrentBoard(null)
    })
  }

  get canGoToParent(): boolean {
    return this.currentBoard?.parentId != null
  }

  goToParent(): void {
    const board = this.currentBoard
    if (!board?.parentId) return
    this.navigate(board.parentId)
    const card = this.doc.value?.snapshot.items.find((i) => i.kind === 'board' && i.content.linkedBoardId === board.id)
    if (card) this.select(card.id)
  }

  private pruneNavigation(): void {
    const live = this.boardsById.value
    const dedupe = (stack: string[]) => {
      const out: string[] = []
      for (const id of stack) if (live.has(id) && out[out.length - 1] !== id) out.push(id)
      return out
    }
    const back = dedupe(this.backStack.value)
    const forward = dedupe(this.forwardStack.value)
    if (back.length !== this.backStack.value.length) this.backStack.value = back
    if (forward.length !== this.forwardStack.value.length) this.forwardStack.value = forward
  }

  private saveViewport(): void {
    const current = this.currentBoardId.value
    if (current) this.savedViewports.set(current, this.viewport.value)
  }

  private enterCurrentBoard(focusItem: string | null): void {
    this.flushNudge()
    this.resetInteractions()
    this.clearSelection()
    this.reloadCurrentBoard()
    const id = this.currentBoardId.value
    if (!id) return
    this.onBoardRemembered?.(id)
    const saved = this.savedViewports.get(id)
    if (saved) {
      this.viewport.value = saved
      this.needsInitialViewport = false
    } else {
      this.needsInitialViewport = true
    }
    this.pendingFocusItemId = focusItem
    this.applyPendingViewport()
  }

  /** Applies the first viewport of a board (fit to content) and a pending focus, once the canvas has a size. */
  applyPendingViewport(): void {
    const size = this.canvasSize.value
    if (!(size.width > 0 && size.height > 0)) return
    if (this.needsInitialViewport) {
      this.needsInitialViewport = false
      const bounds = this.layout.value.contentBounds
      this.viewport.value = bounds ? VP.fitting(bounds, size) : { x: size.width / 2 - 110, y: size.height / 3, scale: 1 }
    }
    if (this.pendingFocusItemId) {
      const item = this.pendingFocusItemId
      this.pendingFocusItemId = null
      this.focus(item)
    }
  }

  focus(itemId: string): void {
    const frame = this.layout.value.frame(itemId)
    if (!frame) {
      this.show('La tarjeta ya no existe', 'error')
      return
    }
    let v = this.viewport.value
    if (v.scale < 0.6) v = { ...v, scale: 1 }
    this.viewport.value = VP.center(v, { x: R.midX(frame), y: R.midY(frame) }, this.canvasSize.value)
    this.select(itemId)
    const flash = { itemId, startedAt: Date.now() }
    this.flash.value = flash
    setTimeout(() => {
      if (this.flash.value === flash) this.flash.value = null
    }, FLASH_MS)
  }

  toggleInspector(tab: InspectorTab): void {
    this.inspector.value = this.inspector.value === tab ? null : tab
  }

  /** Opens a `lienzo://b/<board>[#<item>]` deep link. */
  openDeepLink(link: string): boolean {
    const parsed = core.DeepLink.parse(link)
    if (!parsed) return false
    this.navigate(parsed.boardId, parsed.itemId)
    return true
  }

  /** A link clicked inside a note: deep links and wiki links navigate; web links open in a new tab. */
  openNoteLink(href: string): void {
    if (href.toLowerCase().startsWith('lienzo://')) {
      if (!this.openDeepLink(href)) this.show('Enlace no compatible', 'error')
      return
    }
    this.openExternal(href)
  }

  openWikiTarget(target: string): void {
    try {
      const r = this.store.resolveWikiTarget(target, this.currentBoardId.value)
      if (r.type === 'resolved') {
        this.navigate(r.boardId, r.itemId)
        return
      }
      if (r.type === 'ambiguous') {
        this.show(`«${target}» coincide con varios tableros: usa la ruta (/A/B) en el enlace`, 'error')
        return
      }
      const resolved = this.store.resolve(target, this.currentBoardId.value)
      if (resolved.type === 'board') this.navigate(resolved.board.id)
      else if (resolved.type === 'item') this.navigate(resolved.item.boardId, resolved.item.id)
      else if (resolved.type === 'connection') this.navigate(resolved.connection.boardId)
    } catch {
      this.show(`No se encontró «${target}»`, 'error')
    }
  }

  openExternal(urlString: string | null | undefined): void {
    if (!urlString) return
    let url: URL
    try {
      url = new URL(urlString)
    } catch {
      this.show(`Enlace no compatible: ${urlString}`, 'error')
      return
    }
    if (!['http:', 'https:', 'mailto:'].includes(url.protocol)) {
      this.show(`Enlace no compatible: ${url.protocol.replace(':', '')}`, 'error')
      return
    }
    window.open(url.href, '_blank', 'noopener,noreferrer')
  }

  // MARK: - Document

  reloadCurrentBoard(): void {
    const id = this.currentBoardId.value
    if (!id) {
      this.clearDocument()
      return
    }
    const editing = this.editing.value
    const editedFrame = editing ? this.displayFrame(editing.itemId) : null
    try {
      this.loadDocument(id)
      this.pruneSelection()
      this.pruneInteractions()
      const doc = this.doc.value!
      if (editing && !doc.itemsById.has(editing.itemId)) {
        this.editing.value = null
        this.wikiAutocomplete.value = null
        this.rescueEditedText(editing, editedFrame, id)
      }
      const label = this.labelEditing.value
      if (label && !doc.connectionsById.has(label.connectionId)) this.labelEditing.value = null
      const playing = this.playingVideoId.value
      if (playing && !doc.itemsById.has(playing)) this.playingVideoId.value = null
    } catch {
      this.editing.value = null
      this.labelEditing.value = null
      this.boardDidDisappear()
    }
  }

  private loadDocument(boardId: string): void {
    const store = this.store
    const switching = boardId !== this.doc.value?.snapshot.board.id
    const snapshot = store.snapshot(boardId)
    const doc: BoardDoc = {
      snapshot,
      ancestors: store.ancestors(boardId),
      itemsById: new Map(snapshot.items.map((i) => [i.id, i])),
      connectionsById: new Map(snapshot.connections.map((c) => [c.id, c])),
      boardCards: new Map(),
      refCards: new Map(),
      images: new Map(),
      linkPreviews: new Map(),
    }
    for (const item of snapshot.items) {
      if (item.kind === 'board') doc.boardCards.set(item.id, this.boardCardInfo(item))
      else if (item.kind === 'ref') doc.refCards.set(item.id, this.refCardInfo(item))
      else if (item.kind === 'image') doc.images.set(item.id, this.imageInfo(item))
      else if (item.kind === 'link' || item.kind === 'video') {
        const info = this.linkPreviewInfo(item)
        if (info) doc.linkPreviews.set(item.id, info)
      }
    }
    if (switching) {
      this.measured.clear()
      this.pendingHeights.clear()
    } else {
      for (const id of [...this.measured.keys()]) if (!doc.itemsById.has(id)) this.measured.delete(id)
    }
    batch(() => {
      this.doc.value = doc
      this.layout.value = new CanvasLayout(snapshot.items, this.measured)
    })
  }

  private clearDocument(): void {
    this.measured.clear()
    batch(() => {
      this.doc.value = null
      this.layout.value = CanvasLayout.empty
    })
  }

  private boardCardInfo(item: Item): BoardCardInfo {
    const store = this.store
    const linked = item.content.linkedBoardId
    const board = linked ? store.board(linked) : null
    if (!linked || !board) {
      return { boardId: linked ?? '', title: item.content.title ?? 'Tablero eliminado', itemCount: 0, childCount: 0, preview: [], exists: false }
    }
    const preview = store.previewItems(linked, BOARD_PREVIEW_LIMIT).map((child) => ({
      kind: child.kind,
      color: child.color,
      title: child.kind === 'board' || child.kind === 'ref' ? safely(() => store.displayTitle(child), '') : (core.intrinsicTitle(child) ?? ''),
    }))
    return { boardId: linked, title: board.title, itemCount: store.itemCount(linked), childCount: store.children(linked).length, preview, exists: true }
  }

  private refCardInfo(item: Item): RefCardInfo {
    const store = this.store
    const linked = item.content.linkedBoardId ?? null
    const targetItemId = item.content.linkedItemId ?? null
    const board = linked ? store.board(linked) : null
    if (!linked || !board) {
      return { targetBoardId: linked, targetItemId, boardTitle: item.content.title ?? 'Tablero eliminado', path: '', cardTitle: null, exists: false }
    }
    let cardTitle: string | null = null
    let exists = true
    if (targetItemId) {
      const target = store.item(targetItemId)
      if (target && target.boardId === linked) cardTitle = store.displayTitle(target)
      else {
        exists = false
        cardTitle = 'Tarjeta eliminada'
      }
    }
    return { targetBoardId: linked, targetItemId, boardTitle: board.title, path: store.path(linked), cardTitle, exists }
  }

  private imageInfo(item: Item): ImageCardInfo {
    const assetId = item.content.assetId ?? null
    const asset = assetId ? this.store.asset(assetId) : null
    const title = item.content.title ? item.content.title : (asset?.originalName ?? 'Imagen')
    return { title, assetId: asset ? assetId : null, pixelWidth: asset?.width ?? null, pixelHeight: asset?.height ?? null }
  }

  private linkPreviewInfo(item: Item): LinkPreviewInfo | null {
    const image = item.content.imageAssetId ? this.store.asset(item.content.imageAssetId) : null
    const icon = item.content.iconAssetId ? this.store.asset(item.content.iconAssetId) : null
    if (!image && !icon) return null
    return { imageAssetId: image?.id ?? null, iconAssetId: icon?.id ?? null, imagePixelWidth: image?.width ?? null, imagePixelHeight: image?.height ?? null }
  }

  /** Object URL of a stored asset for `<img>`, or null while it loads (cards re-render via `assetRevision`). */
  assetUrl(assetId: string | null | undefined): string | null {
    if (!assetId) return null
    void this.assetRevision.value
    const asset = this.store.asset(assetId)
    return asset ? this.assets.url(assetId, asset.mime) : null
  }

  reportMeasuredHeight(id: string, height: number): void {
    if (!Number.isFinite(height) || height <= 0) return
    const current = this.pendingHeights.get(id) ?? this.measured.get(id)
    if (current != null && Math.abs(current - height) < 0.5) return
    this.pendingHeights.set(id, height)
    if (this.heightFlushScheduled) return
    this.heightFlushScheduled = true
    queueMicrotask(() => {
      this.heightFlushScheduled = false
      const doc = this.doc.value
      if (!doc || this.pendingHeights.size === 0) return
      let changed = false
      for (const [k, h] of this.pendingHeights) {
        if (!doc.itemsById.has(k)) continue
        const old = this.measured.get(k)
        if (old != null && Math.abs(old - h) < 0.5) continue
        this.measured.set(k, h)
        changed = true
      }
      this.pendingHeights.clear()
      if (changed) {
        this.layout.value = new CanvasLayout(doc.snapshot.items, this.measured)
        this.applyPendingViewport()
      }
    })
  }

  private rescueEditedText(editing: EditingState, frame: Rect | null, boardId: string): void {
    const text = editing.text
    if (text === editing.original || text.trim().length === 0) return
    if (editing.mode === 'noteText' && this.entry(boardId)) {
      const placement = frame ? placeAt(Math.round(frame.x), Math.round(frame.y)) : PLACE_AUTO
      const result = this.perform('Recuperar nota', (w) => core.addNote(w, boardId, text, null, null, placement))
      if (result) {
        this.select(result.value.id)
        this.show('La nota se eliminó mientras la editabas: tu texto se guardó en una nota nueva')
        return
      }
    }
    void copyText(text)
    this.show('La tarjeta se eliminó mientras la editabas: el texto se copió al portapapeles')
  }

  private boardDidDisappear(): void {
    const doc = this.doc.value
    const fallback = [...(doc?.ancestors ?? [])].reverse().find((b) => this.entry(b.id))?.id ?? this.boardList.value[0]?.board.id ?? null
    this.pruneNavigation()
    if (fallback) {
      this.currentBoardId.value = null
      this.open(fallback, false)
      this.show('El tablero ya no existe')
    } else {
      batch(() => {
        this.currentBoardId.value = null
        this.clearDocument()
        this.clearSelection()
        this.resetInteractions()
      })
      this.onBoardRemembered?.(null)
    }
  }

  // MARK: - Selection

  isSelected(id: string): boolean { return this.selectionSet.value.has(id) }

  select(id: string): void {
    batch(() => {
      this.selection.value = [id]
      this.selectedConnectionId.value = null
    })
  }

  setSelection(ids: string[]): void {
    batch(() => {
      this.selection.value = [...new Set(ids)]
      if (ids.length > 0) this.selectedConnectionId.value = null
    })
  }

  addToSelection(id: string): void {
    if (!this.isSelected(id)) this.setSelection([...this.selection.value, id])
  }

  toggleSelection(id: string): void {
    if (this.isSelected(id)) this.selection.value = this.selection.value.filter((x) => x !== id)
    else this.addToSelection(id)
  }

  selectConnection(id: string): void {
    batch(() => {
      this.selection.value = []
      this.selectedConnectionId.value = id
    })
  }

  clearSelection(): void {
    batch(() => {
      if (this.selection.value.length) this.selection.value = []
      this.selectedConnectionId.value = null
    })
  }

  selectAll(): void {
    this.setSelection(this.layout.value.drawOrder)
  }

  private pruneSelection(): void {
    const doc = this.doc.value
    if (!doc) return
    const kept = this.selection.value.filter((id) => doc.itemsById.has(id))
    if (kept.length !== this.selection.value.length) this.selection.value = kept
    const c = this.selectedConnectionId.value
    if (c && !doc.connectionsById.has(c)) this.selectedConnectionId.value = null
  }

  resetInteractions(): void {
    batch(() => {
      this.drag.value = null
      this.resize.value = null
      this.connectDrag.value = null
      this.marquee.value = null
      this.nudge.value = null
      this.editing.value = null
      this.labelEditing.value = null
      this.wikiAutocomplete.value = null
      this.flash.value = null
      this.playingVideoId.value = null
      this.hoveredCardId.value = null
      this.contextMenu.value = null
    })
    this.cancelledGestureId = null
  }

  private pruneInteractions(): void {
    const doc = this.doc.value
    if (!doc) return
    const has = (id: string) => doc.itemsById.has(id)
    const drag = this.drag.value
    if (drag) {
      if (!has(drag.anchorId)) this.drag.value = null
      else {
        const live = drag.ids.filter(has)
        if (live.length !== drag.ids.length) {
          this.drag.value = {
            ...drag, ids: live,
            startFrames: new Map([...drag.startFrames].filter(([k]) => live.includes(k))),
            dropTarget: drag.dropTarget && has(drag.dropTarget.columnId) ? drag.dropTarget : null,
          }
        }
      }
    }
    const resize = this.resize.value
    if (resize && !has(resize.id)) this.resize.value = null
    const connect = this.connectDrag.value
    if (connect) {
      if (!has(connect.fromId)) this.connectDrag.value = null
      else if (connect.targetId && !has(connect.targetId)) this.connectDrag.value = { ...connect, targetId: null }
    }
    if (this.cancelledGestureId && !has(this.cancelledGestureId)) this.cancelledGestureId = null
    const nudge = this.nudge.value
    if (nudge) {
      const live = nudge.ids.filter(has)
      if (live.length === 0) this.nudge.value = null
      else if (live.length !== nudge.ids.length) this.nudge.value = { ...nudge, ids: live }
    }
  }

  // MARK: - Frames and hit testing

  /** Frame of a card as drawn now: layout frame plus the live drag / nudge / resize in progress. */
  displayFrame(id: string): Rect | null {
    const layout = this.layout.value
    let frame = layout.frame(id)
    if (!frame) return null
    const column = layout.columnOf.get(id)
    const drag = this.drag.value
    if (drag && (drag.startFrames.has(id) || (column != null && drag.startFrames.has(column)))) {
      const start = drag.startFrames.get(id) ?? frame
      frame = R.offset(start, drag.dx, drag.dy)
    }
    const nudge = this.nudge.value
    if (nudge && (nudge.ids.includes(id) || (column != null && nudge.ids.includes(column)))) frame = R.offset(frame, nudge.dx, nudge.dy)
    const resize = this.resize.value
    if (resize) {
      if (resize.id === id) {
        frame = { ...frame, width: resize.width }
        if (resize.mode === 'wrap' && resize.x != null) frame.x = resize.x
        const item = this.item(id)
        if (item) {
          if (core.itemLook(item)) {
            const shown = resize.mode === 'scale' ? this.scaledPreview(item, resize) : resize.height == null ? item : { ...item, h: resize.height }
            frame.height = CanvasLayout.heightOf(shown, resize.width, this.measured.get(id))
          }
          const fixed = CardMetrics.fixedHeight(item, resize.width)
          if (fixed != null) frame.height = fixed
        }
      } else if (column === resize.id) {
        frame = { ...frame, width: Math.max(40, resize.width - COLUMN_INSET * 2) }
      }
    }
    return frame
  }

  get visibleCenter(): Point {
    const size = this.canvasSize.value
    return VP.toWorld(this.viewport.value, { x: size.width / 2, y: size.height / 2 })
  }

  get screenCenter(): Point {
    const size = this.canvasSize.value
    return { x: size.width / 2, y: size.height / 2 }
  }

  canvasHovered(point: Point | null): void {
    this.pointer = point
    let id: string | null = null
    if (point) {
      const world = VP.toWorld(this.viewport.value, point)
      id = this.layout.value.topmostItem(world)
      const current = this.hoveredCardId.value
      if (id == null && current) {
        const frame = this.displayFrame(current)
        const reach = CONNECT_DOT_REACH / Math.max(this.viewport.value.scale, 0.01)
        if (frame && R.contains({ ...frame, width: frame.width + reach }, world)) id = current
      }
    }
    if (this.hoveredCardId.value !== id) this.hoveredCardId.value = id
  }

  /** The arrow of a connection in screen coordinates; null when a card is missing or both overlap. */
  connectionRoute(c: core.Connection): core.ConnectionRoute | null {
    const from = this.displayFrame(c.fromId)
    const to = this.displayFrame(c.toId)
    if (!from || !to) return null
    const v = this.viewport.value
    const screen = (r: Rect): core.Rect => {
      const q = VP.rectToScreen(v, r)
      return { x: q.x, y: q.y, w: q.width, h: q.height }
    }
    return core.ConnectionRoute.between(screen(from), screen(to), c.shape ?? 'straight', c.points, core.CONNECTION_GAP, v.scale,
      core.itemLook(this.item(c.fromId)), core.itemLook(this.item(c.toId)))
  }

  /** Connection whose arrow passes within `tolerance` screen points of `point` (canvas points). */
  connectionNear(point: Point, tolerance = 6): string | null {
    const doc = this.doc.value
    if (!doc) return null
    let best: { id: string; distance: number } | null = null
    for (const c of doc.snapshot.connections) {
      const route = this.connectionRoute(c)
      if (!route) continue
      const d = route.distance(point.x, point.y)
      if (d <= tolerance && d < (best?.distance ?? Infinity)) best = { id: c.id, distance: d }
    }
    return best?.id ?? null
  }

  // MARK: - Pointer interactions

  cardTapped(id: string, extend: boolean): void {
    if (this.editing.value?.itemId === id) return
    this.commitEditing()
    this.commitLabelEditing()
    if (extend) this.toggleSelection(id)
    else this.select(id)
  }

  cardDoubleTapped(id: string): void {
    if (this.editing.value?.itemId === id) return
    this.select(id)
    this.openItem(id)
  }

  backgroundTapped(point: Point): void {
    this.commitEditing()
    this.commitLabelEditing()
    const connection = this.connectionNear(point)
    if (connection) this.selectConnection(connection)
    else this.clearSelection()
  }

  backgroundDoubleTapped(point: Point): void {
    const connection = this.connectionNear(point)
    if (connection) {
      this.startLabelEditing(connection)
      return
    }
    this.createNote(VP.toWorld(this.viewport.value, point))
  }

  /** `location` in canvas points; `extend` = shift held when the drag began. */
  cardDragChanged(id: string, start: Point, location: Point, extend: boolean): void {
    if (this.cancelledGestureId === id) return
    if (this.drag.value && this.drag.value.anchorId !== id) this.drag.value = null
    if (!this.drag.value && !this.beginCardDrag(id, VP.toWorld(this.viewport.value, start), extend)) return
    const drag = this.drag.value
    if (!drag) return
    const pointer = VP.toWorld(this.viewport.value, location)
    const next = { ...drag, dx: pointer.x - drag.startPointer.x, dy: pointer.y - drag.startPointer.y }
    next.dropTarget = this.columnDropTarget(next, pointer)
    this.drag.value = next
  }

  private beginCardDrag(id: string, startPointer: Point, extend: boolean): boolean {
    if (this.editing.value?.itemId === id || !this.item(id)) return false
    this.commitEditing()
    this.commitLabelEditing()
    if (!this.isSelected(id)) {
      if (extend) this.addToSelection(id)
      else this.select(id)
    }
    const layout = this.layout.value
    const selected = this.selection.value.filter((s) => layout.frame(s))
    const selectedSet = new Set(selected)
    const ids = selected.filter((s) => {
      const column = layout.columnOf.get(s)
      return column == null || !selectedSet.has(column)
    })
    this.flushNudge()
    this.drag.value = {
      ids, startFrames: new Map(ids.map((i) => [i, layout.frame(i)!])), anchorId: id, startPointer, dx: 0, dy: 0, dropTarget: null,
    }
    return true
  }

  private columnDropTarget(drag: CardDragState, pointer: Point) {
    if (drag.ids.some((i) => this.item(i)?.kind === 'column')) return null
    const excluded = new Set(drag.ids)
    const layout = this.layout.value
    const column = layout.topmostItem(pointer, excluded, (i) => this.item(i)?.kind === 'column')
    return column ? { columnId: column, index: layout.insertionIndex(column, pointer.y, excluded) } : null
  }

  cardDragEnded(id: string, start: Point, location: Point, extend: boolean): void {
    if (this.cancelledGestureId === id) {
      this.cancelledGestureId = null
      return
    }
    this.cardDragChanged(id, start, location, extend)
    const drag = this.drag.value
    if (!drag || drag.anchorId !== id) return
    this.drag.value = null
    const ids = drag.ids.filter((i) => this.item(i))
    if (ids.length === 0) return
    const target = drag.dropTarget
    if (target) {
      if (!this.item(target.columnId)) return
      this.perform(ids.length === 1 ? 'Mover a columna' : `Mover ${ids.length} tarjetas a columna`, (w) =>
        core.moveItems(w, ids, core.MoveTarget.intoColumn(target.columnId, target.index)))
      return
    }
    if (Math.abs(drag.dx) < 0.5 && Math.abs(drag.dy) < 0.5) return
    // A card dragged out of its column leaves it at the drop point (editing x/y clears its column).
    this.perform(ids.length === 1 ? 'Mover tarjeta' : `Mover ${ids.length} tarjetas`, (w) => {
      for (const i of ids) {
        const startFrame = drag.startFrames.get(i)
        if (!startFrame) continue
        core.editItem(w, i, { x: Math.round(startFrame.x + drag.dx), y: Math.round(startFrame.y + drag.dy) })
      }
    })
  }

  marqueeChanged(start: Point, current: Point, extend: boolean): void {
    if (!this.marquee.value) {
      this.commitEditing()
      this.commitLabelEditing()
      this.marquee.value = { startWorld: VP.toWorld(this.viewport.value, start), current, baseSelection: extend ? this.selection.value : [] }
    }
    const marquee = { ...this.marquee.value!, current }
    this.marquee.value = marquee
    const world = R.fromPoints(marquee.startWorld, VP.toWorld(this.viewport.value, current))
    this.setSelection([...marquee.baseSelection, ...this.layout.value.idsIntersecting(world)])
    if (marquee.baseSelection.length === 0 && this.selection.value.length === 0) this.selectedConnectionId.value = null
  }

  marqueeEnded(): void {
    this.marquee.value = null
  }

  connectDragChanged(fromId: string, location: Point): void {
    if (!this.connectDrag.value) {
      this.commitEditing()
      this.commitLabelEditing()
    }
    const world = VP.toWorld(this.viewport.value, location)
    const target = this.layout.value.topmostItem(world, new Set([fromId]))
    this.connectDrag.value = { fromId, pointer: location, targetId: target }
  }

  connectDragEnded(fromId: string, location: Point): void {
    this.connectDragChanged(fromId, location)
    const state = this.connectDrag.value
    this.connectDrag.value = null
    const target = state?.targetId
    if (!target || target === fromId) return
    this.perform('Conectar tarjetas', (w) => core.connect(w, fromId, target))
  }

  /** Free text being scaled, as it will be: its letters at the size shown and a stored height grown with them. */
  scaledPreview(item: Item, resize: ResizeState): Item {
    const content: Item['content'] = { ...item.content }
    if (resize.fontSize != null) content.fontSize = resize.fontSize
    else delete content.fontSize
    return { ...item, content, h: item.h == null ? null : item.h * (resize.factor ?? 1) }
  }

  /**
   * Free text: the corner (`wrap` false) scales its letters with its width (`TextScale`, the direction the pointer
   * moved most sets the ratio); `wrap` (its left-edge bar) changes only the width it wraps at, keeping the right edge.
   */
  resizeChanged(id: string, start: Point, location: Point, wrap = false): void {
    if (this.cancelledGestureId === id) return
    if (this.resize.value && this.resize.value.id !== id) this.resize.value = null
    const v = this.viewport.value
    if (!this.resize.value) {
      this.commitEditing()
      const frame = this.layout.value.frame(id)
      const item = this.item(id)
      if (!item || !frame) return
      this.flushNudge()
      const look = core.itemLook(item)
      this.resize.value = {
        id, startWidth: frame.width, width: frame.width, startPointerX: (start.x - v.x) / v.scale,
        startHeight: look && look !== 'text' ? frame.height : null, startPointerY: (start.y - v.y) / v.scale, height: null,
      }
      if (look === 'text') {
        this.resize.value = {
          ...this.resize.value, mode: wrap ? 'wrap' : 'scale', startHeight: frame.height, startX: frame.x, x: frame.x,
          startFontSize: item.content.fontSize ?? null, fontSize: item.content.fontSize ?? null, factor: 1,
        }
      }
    }
    const resize = this.resize.value!
    const delta = (location.x - v.x) / v.scale - resize.startPointerX
    if (resize.mode === 'wrap') {
      const width = Math.round(Math.min(core.TextScale.maxWidth, Math.max(core.TextScale.minWidth, resize.startWidth - delta)))
      if (width !== resize.width) this.resize.value = { ...resize, width, x: resize.startX! + resize.startWidth - width }
      return
    }
    if (resize.mode === 'scale') {
      const dy = (location.y - v.y) / v.scale - resize.startPointerY
      const w = resize.startWidth, h = Math.max(1, resize.startHeight ?? 1)
      const k = Math.abs(delta) / w >= Math.abs(dy) / h ? (w + delta) / w : (h + dy) / h
      const s = core.TextScale.scaled(w, h, resize.startFontSize, w * k, h * k)
      if (s.width !== resize.width || s.fontSize !== resize.fontSize) this.resize.value = { ...resize, width: s.width, fontSize: s.fontSize, factor: s.factor }
      return
    }
    const minWidth = core.itemLook(this.item(id)) ? CardMetrics.minElementSide : CardMetrics.minWidth
    const width = Math.round(Math.min(CardMetrics.maxWidth, Math.max(minWidth, resize.startWidth + delta)))
    let height = resize.height
    if (resize.startHeight != null) {
      const dy = (location.y - v.y) / v.scale - resize.startPointerY
      // Untouched until the pointer moves vertically, so a sideways drag keeps the automatic height.
      if (height != null || Math.abs(dy) >= 2) {
        height = Math.round(Math.min(CardMetrics.maxWidth, Math.max(CardMetrics.minElementSide, resize.startHeight + dy)))
      }
    }
    if (width !== resize.width || height !== resize.height) this.resize.value = { ...resize, width, height }
  }

  resizeEnded(id: string, start: Point, location: Point, wrap = false): void {
    if (this.cancelledGestureId === id) {
      this.cancelledGestureId = null
      return
    }
    this.resizeChanged(id, start, location, wrap)
    const resize = this.resize.value
    if (!resize || resize.id !== id) return
    this.resize.value = null
    if (resize.mode === 'scale') {
      const item = this.item(id)
      if (Math.abs(resize.width - resize.startWidth) < 1 || !item) return
      const h = item.h == null ? null : { value: Math.min(core.Geometry.MAX_SIZE, Math.max(1, Math.round(item.h * (resize.factor ?? 1)))) }
      this.perform('Cambiar tamaño del texto', (w) => core.editItem(w, id, { w: resize.width, h, fontSize: { value: resize.fontSize ?? null } }))
      return
    }
    if (resize.mode === 'wrap') {
      if (Math.abs(resize.width - resize.startWidth) < 1 || !this.item(id)) return
      this.perform('Cambiar ancho del texto', (w) => core.editItem(w, id, { x: resize.x ?? resize.startX, w: resize.width }))
      return
    }
    if ((Math.abs(resize.width - resize.startWidth) < 1 && resize.height == null) || !this.item(id)) return
    this.perform('Cambiar tamaño', (w) => core.editItem(w, id, { w: resize.width, h: resize.height == null ? null : { value: resize.height } }))
  }

  // MARK: - Viewport

  pan(dx: number, dy: number): void {
    this.viewport.value = VP.pan(this.viewport.value, dx, dy)
  }

  zoom(factor: number, around: Point | null = null): void {
    this.viewport.value = VP.zoomBy(this.viewport.value, factor, around ?? this.pointer ?? this.screenCenter)
  }

  zoomIn(): void { this.zoom(VP.zoomStep, this.pointer ?? this.screenCenter) }
  zoomOut(): void { this.zoom(1 / VP.zoomStep, this.pointer ?? this.screenCenter) }
  resetZoom(): void { this.viewport.value = VP.zoomTo(this.viewport.value, 1, this.pointer ?? this.screenCenter) }

  zoomToFit(): void {
    const bounds = this.layout.value.contentBounds
    if (bounds) this.viewport.value = VP.fitting(bounds, this.canvasSize.value, 60, VP.minScale)
  }

  get zoomPercent(): number {
    return Math.round(this.viewport.value.scale * 100)
  }

  centerViewport(world: Point): void {
    this.viewport.value = VP.center(this.viewport.value, world, this.canvasSize.value)
  }

  /** Shows the given cards (used by "Ver cambios" and search results). */
  frameItems(ids: string[]): void {
    const frames = ids.map((i) => this.layout.value.frame(i)).filter((f): f is Rect => f != null)
    const bounds = R.unionAll(frames)
    if (bounds) this.viewport.value = VP.fitting(bounds, this.canvasSize.value, 120, VP.minScale)
  }

  // MARK: - Keyboard

  returnKeyPressed(): void {
    const selection = this.selection.value
    if (selection.length === 1) this.startEditing(selection[0])
    else if (this.selectedConnectionId.value) this.startLabelEditing(this.selectedConnectionId.value)
  }

  escapeKeyPressed(): void {
    if (this.contextMenu.value) { this.contextMenu.value = null; return }
    if (this.editing.value) { this.commitEditing(); return }
    if (this.labelEditing.value) { this.commitLabelEditing(); return }
    if (this.connectDrag.value) { this.connectDrag.value = null; return }
    const drag = this.drag.value
    if (drag) {
      this.cancelledGestureId = drag.anchorId
      this.drag.value = null
      return
    }
    const resize = this.resize.value
    if (resize) {
      this.cancelledGestureId = resize.id
      this.resize.value = null
      return
    }
    if (this.playingVideoId.value) { this.playingVideoId.value = null; return }
    this.clearSelection()
  }

  nudgeSelection(dx: number, dy: number): void {
    const layout = this.layout.value
    const ids = this.selection.value.filter((i) => this.item(i) && !layout.columnOf.has(i))
    if (ids.length === 0) return
    const nudge = this.nudge.value
    if (nudge && nudge.ids.join() === ids.join()) this.nudge.value = { ...nudge, dx: nudge.dx + dx, dy: nudge.dy + dy }
    else {
      this.flushNudge()
      this.nudge.value = { ids, dx, dy }
    }
    if (this.nudgeTimer) clearTimeout(this.nudgeTimer)
    this.nudgeTimer = setTimeout(() => this.flushNudge(), NUDGE_SAVE_DELAY)
  }

  flushNudge(): void {
    if (this.nudgeTimer) clearTimeout(this.nudgeTimer)
    this.nudgeTimer = null
    const nudge = this.nudge.value
    if (!nudge) return
    this.nudge.value = null
    const ids = nudge.ids.filter((i) => this.item(i))
    if (ids.length === 0 || (nudge.dx === 0 && nudge.dy === 0)) return
    this.perform('Mover tarjetas', (w) => core.moveItems(w, ids, core.MoveTarget.by(nudge.dx, nudge.dy)))
  }

  // MARK: - Creating cards

  /** Free spot for a new card of `size` near the center of what is visible. */
  creationOrigin(size: Size): Point {
    const layout = this.layout.value
    const occupied: Rect[] = []
    for (const id of layout.frames.keys()) {
      if (layout.columnOf.has(id)) continue
      const f = this.displayFrame(id)
      if (f) occupied.push(f)
    }
    const boardId = this.currentBoardId.value
    for (const p of this.pendingCards.value) if (p.boardId === boardId) occupied.push(p.frame)
    return freeOrigin(size, this.visibleCenter, occupied, PLACEMENT_PADDING)
  }

  createNote(at: Point | null = null): void {
    const boardId = this.currentBoardId.value
    if (!boardId) return
    this.commitEditing()
    this.commitLabelEditing()
    const origin = at ? { x: Math.round(at.x - 24), y: Math.round(at.y - 20) } : this.creationOrigin({ width: core.itemKindDefaultWidth.note, height: 60 })
    const result = this.perform('Nueva nota', (w) => core.addNote(w, boardId, '', null, null, placeAt(origin.x, origin.y)))
    if (!result) return
    this.select(result.value.id)
    this.startEditing(result.value.id, result.batch?.id ?? null)
  }

  createNoteWithText(text: string): void {
    const boardId = this.currentBoardId.value
    if (!boardId) return
    this.commitEditing()
    const probe = core.makeItem({ boardId: '', kind: 'note', content: { text } })
    const origin = this.creationOrigin({ width: probe.w, height: core.estimatedHeight(probe) })
    const result = this.perform('Nueva nota', (w) => core.addNote(w, boardId, text, null, null, placeAt(origin.x, origin.y)))
    if (result) this.select(result.value.id)
  }

  /**
   * Adds an element of the catalogue at the center of the canvas (or below `sibling`, with its color and size) and
   * starts editing its text. System pieces start with their name, selected so that typing replaces it.
   */
  createElement(preset: core.ElementPreset, sibling: core.Item | null = null): void {
    const boardId = this.currentBoardId.value
    if (!boardId) return
    if (!preset.look) return this.createNote()
    this.commitEditing()
    this.commitLabelEditing()
    const text = preset.icon == null && preset.id !== 'queue' ? '' : preset.title
    const content = core.ElementPreset.content(preset, text)
    let placement: core.Placement
    if (sibling) {
      placement = { type: 'near', itemId: sibling.id, direction: 'below' }
    } else {
      const probe = core.makeItem({ boardId: '', kind: 'note', content, w: preset.width })
      const origin = this.creationOrigin({ width: preset.width, height: core.estimatedHeight(probe) })
      placement = placeAt(origin.x, origin.y)
    }
    const result = this.perform(`Añadir ${preset.title.toLowerCase()}`, (w) => core.addItem(w, boardId, {
      kind: 'note', content, w: sibling?.w ?? preset.width, h: sibling?.h ?? null, color: sibling?.color ?? null, placement,
    }))
    if (!result) return
    this.select(result.value.id)
    // An empty text cannot be seen, so it goes away like an empty note; an empty shape stays.
    this.startEditing(result.value.id, preset.look === 'text' ? result.batch?.id ?? null : null, text.length > 0)
  }

  /** «Convertir en»: turns the notes among `ids` into an element. */
  convert(ids: string[], preset: core.ElementPreset): void {
    this.commitEditing()
    const notes = ids.filter((id) => {
      const item = this.item(id)
      return item?.kind === 'note' && !isElement(item, preset)
    })
    if (notes.length === 0) return
    this.perform(`Convertir en ${preset.title.toLowerCase()}`, (w) => {
      for (const id of notes) core.editItem(w, id, { element: preset })
    })
  }

  createColumn(): void {
    const boardId = this.currentBoardId.value
    if (!boardId) return
    this.commitEditing()
    const origin = this.creationOrigin({ width: core.itemKindDefaultWidth.column, height: MIN_COLUMN_HEIGHT })
    const result = this.perform('Nueva columna', (w) => core.addColumn(w, boardId, 'Columna', null, placeAt(origin.x, origin.y)))
    if (!result) return
    this.select(result.value.id)
    this.startEditing(result.value.id)
  }

  createChildBoardCard(requested: string | null = null): void {
    const boardId = this.currentBoardId.value
    if (!boardId) return
    this.commitEditing()
    const title = this.uniqueBoardTitle(requested ?? 'Nuevo tablero', boardId)
    const origin = this.creationOrigin({ width: core.itemKindDefaultWidth.board, height: 140 })
    const result = this.perform('Nuevo sub-tablero', (w) => core.createBoard(w, title, boardId, placeAt(origin.x, origin.y)))
    const card = result?.value.card
    if (!card) return
    this.select(card.id)
    if (requested == null) this.startEditing(card.id)
  }

  /** New root board (sidebar "+"), or child of `parentId`; opens it and starts renaming it in the sidebar. */
  /** `[[` autocomplete "Crear sub-tablero": a child board whose card goes next to the note being edited. */
  createBoardForWiki(title: string, noteId: string): string | null {
    const boardId = this.currentBoardId.value
    if (!boardId) return null
    const result = this.perform('Nuevo sub-tablero', (w) => core.createBoard(w, title, boardId, { type: 'near', itemId: noteId, direction: 'right' }))
    return result?.value.board.title ?? null
  }

  /** A new board under `parentId`, or (top-level) in `folderId`; opened with its name ready to edit. */
  createBoard(parentId: string | null, folderId: string | null = null): void {
    this.commitEditing()
    const title = this.uniqueBoardTitle('Nuevo tablero', parentId, parentId == null ? folderId : null)
    const result = this.perform('Nuevo tablero', (w) =>
      core.createBoard(w, title, parentId, PLACE_AUTO, 'free', null, parentId == null ? folderId : null))
    if (!result) return
    if (folderId != null && parentId == null) this.revealFolderId.value = folderId
    this.navigate(result.value.board.id)
    this.sidebarVisible.value = true
    this.sidebarRenamingId.value = result.value.board.id
  }

  setTemplateLanguage(language: core.TemplateLanguage): void {
    this.templateLanguage.value = language
    try {
      localStorage.setItem(TEMPLATE_LANGUAGE_KEY, language)
    } catch {
      // Private mode: the choice lasts for this visit.
    }
  }

  /**
   * Puts a template on the current board (below what it holds) or on a new board, as one undo step, and shows it.
   */
  useTemplate(id: string, target: 'here' | 'new'): void {
    const preset = core.Templates.named(id)
    if (!preset) return
    this.commitEditing()
    const language = this.templateLanguage.value
    const title = preset.title[language]
    const boardId = target === 'here' ? this.currentBoardId.value : null
    if (target === 'here' && boardId == null) return
    const result = this.perform(`Plantilla «${title}»`, (w) =>
      core.useTemplate(w, id, language, boardId != null ? { type: 'board', boardId } : { type: 'new', title: this.uniqueBoardTitle(title, null, null) }))
    if (!result) return
    this.showsTemplates.value = false
    const use = result.value
    if (use.createdBoard) {
      this.navigate(use.boardId)
      this.sidebarVisible.value = true
      this.zoomToFit()
    } else {
      const added = new Set(use.result.idMap.values())
      const frames = core.Geometry.frames(this.store.items(use.boardId))
      const box = core.Rect.boundingBox([...frames.entries()].filter(([itemId]) => added.has(itemId)).map(([, r]) => r))
      if (box) this.viewport.value = VP.fitting({ x: box.x, y: box.y, width: box.w, height: box.h }, this.canvasSize.value, 60, VP.minScale)
    }
    this.show(`Plantilla «${title}» añadida`)
  }

  renameBoard(id: string, raw: string): void {
    const title = raw.trim()
    const board = this.entry(id)?.board
    if (!board || title.length === 0 || title === board.title) return
    this.perform('Renombrar tablero', (w) => core.renameBoard(w, id, title))
  }

  /** Asks, then deletes a board with its sub-boards. */
  requestDeleteBoard(id: string): void {
    const entry = this.entry(id)
    if (!entry) return
    const descendants = this.store.descendantIds(id).length
    const parts = [entry.itemCount === 1 ? '1 tarjeta' : `${entry.itemCount} tarjetas`]
    if (descendants > 0) parts.push(descendants === 1 ? '1 sub-tablero' : `${descendants} sub-tableros`)
    this.confirm.value = {
      title: `¿Eliminar «${entry.board.title}»?`,
      message: `Se eliminará el tablero con ${parts.join(' y ')}. Puedes deshacerlo con Deshacer.`,
      confirmLabel: 'Eliminar',
      destructive: true,
      onConfirm: () => { this.perform('Eliminar tablero', (w) => core.deleteBoard(w, id)) },
    }
  }

  /** Moves a board under `parentId`, or to the root (outside any folder) when null. */
  moveBoard(id: string, parentId: string | null): void {
    this.moveLibraryItem({ kind: 'board', id }, parentId == null ? null : { kind: 'board', id: parentId })
  }

  /**
   * Moves a board or folder into a folder, a board (boards only) or the root (null), in one undoable step. A move into
   * itself or something inside it is refused with «No se puede mover «X» dentro de sí mismo»; one that changes
   * nothing does nothing. True when it moved.
   */
  moveLibraryItem(item: LibraryRef, target: LibraryRef | null): boolean {
    const title = item.kind === 'board' ? this.entry(item.id)?.board.title : this.folderEntry(item.id)?.folder.title
    if (title == null) return false
    if (target != null && (target.kind === 'board' ? !this.entry(target.id) : !this.folderEntry(target.id))) return false
    switch (checkLibraryMove(this.libraryTree.value, item, target)) {
      case 'same': return false
      case 'cycle':
        this.show(cycleMessage(title), 'error')
        return false
      case 'invalid':
        this.show('Una carpeta no puede ir dentro de un tablero', 'error')
        return false
      case 'ok': break
    }
    this.commitEditing()
    const result = item.kind === 'board'
      ? this.perform('Mover tablero', (w) => core.moveBoardTo(w, item.id, target == null
        ? core.BoardDestination.root
        : target.kind === 'folder' ? core.BoardDestination.folder(target.id) : core.BoardDestination.board(target.id)))
      : this.perform('Mover carpeta', (w) => core.moveFolder(w, item.id, target?.id ?? null))
    if (!result) return false
    if (target?.kind === 'folder') this.revealFolderId.value = target.id
    return true
  }

  // MARK: - Folders

  /** A new folder at the root or inside `parentId`, with its name ready to edit. */
  createFolder(parentId: string | null = null): void {
    this.commitEditing()
    const siblings = new Set(this.folderList.value
      .filter((e) => (e.folder.parentId ?? null) === parentId).map((e) => e.folder.title.toLowerCase()))
    let title = 'Nueva carpeta'
    for (let n = 2; siblings.has(title.toLowerCase()); n++) title = `Nueva carpeta ${n}`
    const result = this.perform('Nueva carpeta', (w) => core.createFolder(w, title, parentId))
    if (!result) return
    if (parentId != null) this.revealFolderId.value = parentId
    this.sidebarVisible.value = true
    this.folderRenamingId.value = result.value.id
  }

  renameFolder(id: string, raw: string): void {
    const title = raw.trim()
    const folder = this.folderEntry(id)?.folder
    if (!folder || title.length === 0 || title === folder.title) return
    this.perform('Renombrar carpeta', (w) => core.renameFolder(w, id, title))
  }

  /** Asks («Se eliminarán 2 carpetas, 3 tableros y 12 tarjetas»), then deletes a folder with everything inside. */
  requestDeleteFolder(id: string): void {
    const entry = this.folderEntry(id)
    if (!entry) return
    const counts = folderDeletionCounts(this.store, id)
    this.confirm.value = {
      title: `¿Eliminar la carpeta «${entry.folder.title}»?`,
      message: `${folderDeletionText(counts)}. Puedes deshacerlo con Deshacer o recuperarla de la Papelera.`,
      confirmLabel: 'Eliminar',
      destructive: true,
      onConfirm: () => { this.perform('Eliminar carpeta', (w) => core.deleteFolder(w, id)) },
    }
  }

  linkCreationHeight(url: string): number {
    const kind = core.YouTube.videoId(url) != null ? 'video' : 'link'
    return core.estimatedHeight(core.makeItem({ boardId: '', kind, content: kind === 'link' ? { url, imageURL: url } : { url } }))
  }

  createLink(raw: string, kind: URLPromptKind): boolean {
    const url = core.URLTools.normalize(raw)
    if (!url) {
      this.show('La URL no es válida', 'error')
      return false
    }
    const isVideo = core.YouTube.videoId(url) != null
    if (kind === 'video' && !isVideo) {
      this.show('No es un enlace de YouTube', 'error')
      return false
    }
    const boardId = this.currentBoardId.value
    if (!boardId) return false
    this.commitEditing()
    this.commitLabelEditing()
    const width = isVideo ? core.itemKindDefaultWidth.video : core.itemKindDefaultWidth.link
    const origin = this.creationOrigin({ width, height: this.linkCreationHeight(url) })
    const result = this.perform(isVideo ? 'Añadir video' : 'Añadir enlace', (w) =>
      core.addLink(w, boardId, url, null, null, null, placeAt(origin.x, origin.y)))
    if (!result) return false
    this.select(result.value.id)
    this.onLinksCreated?.([result.value], result.batch?.id ?? null)
    return true
  }

  /** Reference card to a board (dragged from the sidebar) at a world point. */
  createRef(targetBoardId: string, targetItemId: string | null, at: Point | null): void {
    const boardId = this.currentBoardId.value
    if (!boardId) return
    const w0 = core.itemKindDefaultWidth.ref
    const origin = at ? { x: Math.round(at.x - w0 / 2), y: Math.round(at.y - 20) } : this.creationOrigin({ width: w0, height: 90 })
    const result = this.perform('Añadir referencia', (w) =>
      core.addRef(w, boardId, targetBoardId, targetItemId, null, placeAt(origin.x, origin.y)))
    if (result) this.select(result.value.id)
  }

  connectSelection(): void {
    this.commitEditing()
    const ids = this.selection.value.filter((i) => this.item(i))
    if (ids.length < 2) {
      this.show('Selecciona dos o más tarjetas, o arrastra el punto del borde derecho de una tarjeta hasta otra')
      return
    }
    this.perform(ids.length === 2 ? 'Conectar tarjetas' : `Conectar ${ids.length} tarjetas`, (w) => {
      for (let i = 0; i + 1 < ids.length; i++) core.connect(w, ids[i], ids[i + 1])
    })
  }

  uniqueBoardTitle(base: string, parentId: string | null, folderId: string | null = null): string {
    const live = this.foldersById.value
    const folderOf = (b: Board) => (b.folderId != null && live.has(b.folderId) ? b.folderId : null)
    const siblings = new Set(this.boardList.value
      .filter((e) => e.board.parentId === parentId && (parentId != null || folderOf(e.board) === folderId))
      .map((e) => e.board.title.toLowerCase()))
    if (!siblings.has(base.toLowerCase())) return base
    let n = 2
    while (siblings.has(`${base} ${n}`.toLowerCase())) n += 1
    return `${base} ${n}`
  }

  // MARK: - Card actions

  /** The selection when `id` is part of it, else just `id` (context menu target). */
  targetIds(id: string): string[] {
    return this.isSelected(id) ? this.selection.value : [id]
  }

  get canDeleteSelection(): boolean {
    return this.selection.value.length > 0 || this.selectedConnectionId.value != null
  }

  deleteSelection(): void {
    this.commitEditing()
    const connection = this.selectedConnectionId.value
    if (connection) {
      this.deleteConnection(connection)
      return
    }
    this.deleteItems(this.selection.value)
  }

  deleteItems(ids: string[]): void {
    const live = ids.filter((i) => this.item(i))
    if (live.length === 0) return
    const editing = this.editing.value
    if (editing && live.includes(editing.itemId)) this.editing.value = null
    this.perform(live.length === 1 ? 'Eliminar tarjeta' : `Eliminar ${live.length} tarjetas`, (w) => core.deleteEntities(w, live))
    this.clearSelection()
  }

  deleteConnection(id: string): void {
    if (this.labelEditing.value?.connectionId === id) this.labelEditing.value = null
    this.perform('Eliminar conexión', (w) => core.deleteEntities(w, [id]))
    if (this.selectedConnectionId.value === id) this.selectedConnectionId.value = null
  }

  duplicateSelection(): void {
    this.duplicate(this.selection.value)
  }

  duplicate(ids: string[]): void {
    this.commitEditing()
    const live = ids.filter((i) => this.item(i))
    if (live.length === 0) return
    const result = this.perform(live.length === 1 ? 'Duplicar tarjeta' : `Duplicar ${live.length} tarjetas`, (w) => core.duplicateItems(w, live, 30, 30))
    if (result) this.setSelection(result.value.map((i) => i.id))
  }

  setColor(color: ItemColor | null, ids: string[]): void {
    const live = ids.filter((i) => {
      const item = this.item(i)
      return item != null && item.color !== color
    })
    if (live.length === 0) return
    this.perform('Cambiar color', (w) => {
      for (const i of live) core.editItem(w, i, { color: { value: color } })
    })
  }

  setConnectionColor(id: string, color: ItemColor | null): void {
    this.perform('Cambiar color', (w) => core.updateConnection(w, id, { color: { value: color } }))
  }

  setConnectionStyle(id: string, style: core.ConnectionStyle | null): void {
    this.perform('Cambiar estilo', (w) => core.updateConnection(w, id, { style: { value: style } }))
  }

  bringToFront(ids: string[]): void {
    const doc = this.doc.value
    const live = ids.filter((i) => this.item(i))
    if (!doc || live.length === 0) return
    let z = Math.max(0, ...doc.snapshot.items.map((i) => i.z))
    this.perform('Traer al frente', (w) => {
      for (const i of live) core.editItem(w, i, { z: ++z })
    })
  }

  moveOutOfColumn(ids: string[]): void {
    const layout = this.layout.value
    const live = ids.filter((i) => this.item(i) && layout.columnOf.has(i))
    if (live.length === 0) return
    this.perform('Sacar de la columna', (w) => core.moveItems(w, live, core.MoveTarget.outOfColumn))
  }

  copyDeepLink(id: string): void {
    const item = this.item(id)
    if (!item) return
    const link = core.DeepLink.item(item.boardId, item.id)
    void copyText(link)
    this.show(`Enlace copiado: ${link}`)
  }

  copyID(id: string): void {
    void copyText(id)
    this.show(`ID copiado: ${id}`)
  }

  toggleChecklist(itemId: string, line: number): void {
    const item = this.item(itemId)
    if (this.editing.value?.itemId === itemId || !item || item.kind !== 'note') return
    const lines = (item.content.text ?? '').split('\n')
    const toggled = line >= 0 && line < lines.length ? toggleTask(lines[line]) : null
    if (toggled == null) return
    lines[line] = toggled
    const text = lines.join('\n')
    this.perform('Marcar tarea', (w) => core.editItem(w, itemId, { text }))
  }

  openItem(id: string): void {
    const item = this.item(id)
    const doc = this.doc.value
    if (!item || !doc) return
    switch (item.kind) {
      case 'note':
      case 'column':
        this.startEditing(id)
        break
      case 'board': {
        const info = doc.boardCards.get(id)
        if (!info?.exists) this.show('El sub-tablero ya no existe', 'error')
        else this.navigate(info.boardId)
        break
      }
      case 'ref': {
        const info = doc.refCards.get(id)
        if (!info?.targetBoardId || !this.store.board(info.targetBoardId)) {
          this.show('El destino de la referencia ya no existe', 'error')
          break
        }
        if (!info.exists) this.show('La tarjeta enlazada ya no existe; se abre su tablero', 'error')
        this.navigate(info.targetBoardId, info.exists ? info.targetItemId : null)
        break
      }
      case 'link':
        this.openExternal(item.content.url)
        break
      case 'video':
        this.playVideo(id)
        break
      case 'image': {
        const info = doc.images.get(id)
        const asset = info?.assetId ? this.store.asset(info.assetId) : null
        if (asset) this.lightbox.value = { assetId: asset.id, mime: asset.mime, title: info!.title }
        break
      }
    }
  }

  playVideo(id: string): void {
    const item = this.item(id)
    if (!item || item.kind !== 'video') return
    this.commitEditing()
    this.select(id)
    this.playingVideoId.value = id
  }

  openItemExternally(id: string): void {
    const item = this.item(id)
    if (item && (item.kind === 'link' || item.kind === 'video')) this.openExternal(item.content.url)
  }

  // MARK: - Editing

  startEditing(id: string, creationBatchId: string | null = null, selectsAll = false): void {
    const item = this.item(id)
    if (!item || this.editing.value?.itemId === id) return
    this.commitEditing()
    this.commitLabelEditing()
    let state: EditingState
    if (item.kind === 'note') {
      const text = item.content.text ?? ''
      state = { itemId: id, mode: 'noteText', text, original: text, creationBatchId, selectsAll }
    } else if (item.kind === 'ref') {
      this.openItem(id)
      return
    } else {
      const title = item.kind === 'board' ? (this.doc.value?.boardCards.get(id)?.title ?? '') : (item.content.title ?? '')
      state = { itemId: id, mode: 'title', text: title, original: title, creationBatchId: null }
    }
    batch(() => {
      this.select(id)
      this.playingVideoId.value = null
      this.editing.value = state
    })
  }

  updateEditingText(text: string): void {
    const editing = this.editing.value
    if (editing && editing.text !== text) this.editing.value = { ...editing, text }
  }

  /**
   * Saves the text of the open editor without closing it (the tab is being hidden or closed: what was typed must
   * not be lost). Titles and labels are simply committed.
   */
  checkpointEditing(): void {
    if (!this.ownsLibrary.value) return
    this.flushNudge()
    this.commitLabelEditing()
    const editing = this.editing.value
    if (!editing) return
    if (editing.mode !== 'noteText') return this.commitEditing()
    const item = this.item(editing.itemId)
    if (!item || editing.text === editing.original || editing.text.trim().length === 0) return
    const text = editing.text
    if (this.perform('Editar nota', (w) => core.editItem(w, item.id, { text }))) {
      const current = this.editing.value
      if (current && current.itemId === editing.itemId) this.editing.value = { ...current, original: text }
    }
  }

  /** True when an editor holds text that has not been written to the library. */
  get hasUnsavedEditing(): boolean {
    const e = this.editing.value
    const l = this.labelEditing.value
    return (e != null && e.text !== e.original) || (l != null && l.text !== l.original) || this.nudge.value != null
  }

  commitEditing(): void {
    const editing = this.editing.value
    if (!editing) return
    // A tab that lost the library cannot save: keep the editor open so the text can still be copied.
    if (!this.ownsLibrary.value && editing.text !== editing.original) {
      this.show('Lienzo se abrió en otra pestaña: copia el texto, esta copia ya no guarda cambios', 'error')
      return
    }
    batch(() => {
      this.editing.value = null
      this.wikiAutocomplete.value = null
    })
    this.suppressedWikiLocation = null
    const item = this.item(editing.itemId)
    if (!item) return
    if (editing.mode === 'noteText') {
      if (editing.text.trim().length === 0 && editing.creationBatchId) {
        this.perform('Eliminar nota vacía', (w) => core.deleteEntities(w, [item.id]), false)
        this.forgetUndo(editing.creationBatchId)
        return
      }
      if (editing.text === editing.original) return
      this.perform('Editar nota', (w) => core.editItem(w, item.id, { text: editing.text }))
    } else {
      const title = editing.text.trim()
      if (title === editing.original) return
      if (title.length === 0 && (item.kind === 'column' || item.kind === 'board')) return
      this.perform(item.kind === 'board' ? 'Renombrar tablero' : 'Editar título', (w) => core.editItem(w, item.id, { title }))
    }
  }

  cancelEditing(): void {
    const editing = this.editing.value
    if (!editing) return
    batch(() => {
      this.editing.value = null
      this.wikiAutocomplete.value = null
    })
    const item = this.item(editing.itemId)
    if (item && editing.mode === 'noteText' && editing.creationBatchId && editing.original.length === 0) {
      this.perform('Eliminar nota vacía', (w) => core.deleteEntities(w, [item.id]), false)
      this.forgetUndo(editing.creationBatchId)
    }
  }

  startLabelEditing(connectionId: string): void {
    const connection = this.doc.value?.connectionsById.get(connectionId)
    if (!connection) return
    this.commitEditing()
    this.commitLabelEditing()
    this.selectConnection(connectionId)
    const label = connection.label ?? ''
    this.labelEditing.value = { connectionId, text: label, original: label }
  }

  commitLabelEditing(): void {
    const editing = this.labelEditing.value
    if (!editing) return
    this.labelEditing.value = null
    const label = editing.text.trim()
    if (label === editing.original || !this.doc.value?.connectionsById.has(editing.connectionId)) return
    this.perform('Editar etiqueta', (w) => core.updateConnection(w, editing.connectionId, { label: { value: label.length ? label : null } }))
  }

  // MARK: - Batches (activity panel)

  undoBatch(batchId: string): void {
    if (!this.canWrite()) return
    this.commitEditing()
    try {
      const result = this.store.write(USER, 'Deshacer lote', (w) => core.undoBatch(w, batchId))
      this.forgetUndo(batchId)
      // Undoable like any other command: ⌘Z brings the batch back.
      if (result.batch) {
        this.ownBatchIds.add(result.batch.id)
        this.recordUndo(result.batch.id, 'Deshacer lote')
      }
      this.afterOwnWrite()
      const n = result.value.conflicts.length
      this.show(n === 0 ? 'Lote deshecho' : n === 1 ? 'Lote deshecho, salvo 1 cambio modificado después' : `Lote deshecho, salvo ${n} cambios modificados después`)
    } catch (e) {
      this.report(e)
      this.afterOwnWrite()
    }
  }

  acceptBatch(batchId: string): void {
    if (!this.canWrite()) return
    try {
      this.store.write(USER, 'Aceptar lote', (w) => core.acceptBatch(w, batchId))
      this.afterOwnWrite()
    } catch (e) {
      this.report(e)
    }
  }

  discardBatch(batchId: string): void {
    if (!this.canWrite()) return
    this.commitEditing()
    try {
      const result = this.store.write(USER, 'Descartar lote', (w) => core.discardBatch(w, batchId))
      this.forgetUndo(batchId)
      this.afterOwnWrite()
      const n = result.value.conflicts.length
      if (n > 0) this.show(n === 1 ? 'Lote descartado, salvo 1 cambio modificado después' : `Lote descartado, salvo ${n} cambios modificados después`)
    } catch (e) {
      this.report(e)
    }
  }

  setPermission(boardId: string, permission: core.BoardPermission): void {
    this.perform('Cambiar permiso', (w) => core.setPermission(w, boardId, permission))
  }

  openPalette(mode: PaletteMode, query = ''): void {
    this.commitEditing()
    this.commitLabelEditing()
    this.palette.value = { mode, query }
  }
}

function safely<T>(f: () => T, fallback: T): T {
  try { return f() } catch { return fallback }
}

/** `#lienzo://b/<id>` or `#/b/<id>[/<item>]` in the page URL as a deep link. */
export function hashDeepLink(hash: string): string | null {
  let h: string
  try {
    h = decodeURIComponent(hash.replace(/^#/, ''))
  } catch {
    return null
  }
  if (h.toLowerCase().startsWith('lienzo://')) return h
  const m = /^\/?b\/([^/#]+)(?:[/#](.+))?$/.exec(h)
  return m ? (m[2] ? `lienzo://b/${m[1]}#${m[2]}` : `lienzo://b/${m[1]}`) : null
}

export async function copyText(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text)
    return true
  } catch {
    // Fallback for browsers or contexts without the async clipboard API.
    const area = document.createElement('textarea')
    area.value = text
    area.style.position = 'fixed'
    area.style.opacity = '0'
    document.body.appendChild(area)
    area.select()
    let ok = false
    try { ok = document.execCommand('copy') } catch { ok = false }
    area.remove()
    return ok
  }
}
