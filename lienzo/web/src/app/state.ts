// State types of the web app (twins of App/Shared/Canvas/CanvasModel.swift and App/Shared/Model/*.swift).
import type { Asset, Board, BoardSnapshot, Connection, Item, ItemColor, ItemKind } from '../core/models'
import type { Point, Rect } from './geometry'

/** A recent change by an agent, shown as a purple outline and badge on the card. */
export interface AgentEdit {
  actor: string
  /** Unix ms. */
  at: number
  /** The card arrived in an imported `.lienzo` file. */
  imported: boolean
}
export const AGENT_HIGHLIGHT_MS = 10_000

export interface BoardCardTile { kind: ItemKind; color: ItemColor | null; title: string }
export interface BoardCardInfo {
  boardId: string
  title: string
  itemCount: number
  childCount: number
  preview: BoardCardTile[]
  exists: boolean
}
export const BOARD_PREVIEW_LIMIT = 6

export interface RefCardInfo {
  targetBoardId: string | null
  targetItemId: string | null
  boardTitle: string
  path: string
  cardTitle: string | null
  exists: boolean
}

export interface ImageCardInfo { title: string; assetId: string | null; pixelWidth: number | null; pixelHeight: number | null }
export interface LinkPreviewInfo { imageAssetId: string | null; iconAssetId: string | null; imagePixelWidth: number | null; imagePixelHeight: number | null }

/** Everything the canvas needs to draw the current board. */
export interface BoardDoc {
  snapshot: BoardSnapshot
  ancestors: Board[]
  itemsById: Map<string, Item>
  connectionsById: Map<string, Connection>
  boardCards: Map<string, BoardCardInfo>
  refCards: Map<string, RefCardInfo>
  images: Map<string, ImageCardInfo>
  linkPreviews: Map<string, LinkPreviewInfo>
}

export interface ColumnDropTarget { columnId: string; index: number }

export interface CardDragState {
  /** Dragged top-level ids (cards inside a selected column move with it). */
  ids: string[]
  startFrames: Map<string, Rect>
  anchorId: string
  /** World point where the drag started. */
  startPointer: Point
  /** World translation. */
  dx: number
  dy: number
  dropTarget: ColumnDropTarget | null
}

export interface ResizeState { id: string; startWidth: number; width: number; startPointerX: number
  /** Only notes with a box of their own change height; `height` is null until the pointer moves vertically. */
  startHeight: number | null; startPointerY: number; height: number | null
  /**
   * `size`: every card but free text. Free text: `scale` (corner) changes its letters and width together
   * (`TextScale`), `wrap` (left-edge bar) only the width it wraps at, keeping the right edge.
   */
  mode?: 'size' | 'scale' | 'wrap'
  /** `scale`: size of the letters at the start and the one shown (null = default); `factor`: how much it grew. */
  startFontSize?: number | null
  fontSize?: number | null
  factor?: number
  /** `wrap`: left edge (world) at the start and the one shown. */
  startX?: number
  x?: number
}
export interface ConnectDragState { fromId: string; pointer: Point; targetId: string | null }
export interface MarqueeState { startWorld: Point; current: Point; baseSelection: string[] }
export interface NudgeState { ids: string[]; dx: number; dy: number }
export interface FlashState { itemId: string; startedAt: number }
export const FLASH_MS = 1600

export type EditingMode = 'noteText' | 'title'
export interface EditingState {
  itemId: string
  mode: EditingMode
  text: string
  original: string
  /** Batch that created the note being edited: an empty new note is removed without an undo step. */
  creationBatchId: string | null
  /** The editor opens with its text selected, so typing replaces it. */
  selectsAll?: boolean
}
export interface LabelEditingState { connectionId: string; text: string; original: string }

export interface WikiAutocompleteState {
  itemId: string
  query: string
  /** UTF-16 range of `[[query` in the editor text. */
  start: number
  length: number
  /** Caret rectangle relative to the editor (CSS px, unscaled). */
  caret: Rect
  selectedIndex: number
}

/** Placeholder drawn while pasted or dropped content is downloaded. */
export interface PendingCard { id: string; boardId: string; frame: Rect; label: string }

export interface StatusMessage { id: number; text: string; style: 'info' | 'error' }
export type URLPromptKind = 'link' | 'video'
export type InspectorTab = 'info' | 'activity'
export type PaletteMode = 'quick' | 'goToBoard' | 'search'

export interface UndoEntry { batchId: string; title: string }
export const UNDO_LIMIT = 200

export interface AgentPresence { actor: string; at: number }

export interface ContextMenuItem {
  label?: string
  action?: () => void
  checked?: boolean
  destructive?: boolean
  disabled?: boolean
  separator?: boolean
  submenu?: ContextMenuItem[]
  testId?: string
}
export interface ContextMenuState { x: number; y: number; items: ContextMenuItem[] }

export interface ConfirmState {
  title: string
  message: string
  confirmLabel: string
  destructive?: boolean
  onConfirm: () => void
}

export type InsertPayload =
  | { type: 'text'; text: string }
  | { type: 'url'; url: string }
  | { type: 'file'; file: File }
  | { type: 'imageData'; data: Uint8Array; name: string | null }

export type PreparedInsert =
  | { type: 'note'; text: string }
  | { type: 'link'; url: string }
  | { type: 'image'; asset: Asset }
  | { type: 'ref'; boardId: string; itemId: string | null }
  | { type: 'archive'; archive: unknown; fileName: string }

export type InsertGesture = 'paste' | 'drop' | 'importFile'
