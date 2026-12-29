// Actions of the panels that are not part of AppModel (twins of small AppModel+*.swift helpers).
import * as core from '../../core'
import type { ExportFormat } from '../../core'
import { copyText } from '../model'
import type { AppModel } from '../model'
import { agentDisplayName } from './activity'
import type { PaletteCommand, PaletteEntry } from './palette'
import { exportFormatChoice } from './uiState'

/** Opens the export dialog of a board with `format` preselected. */
export function requestExport(app: AppModel, boardId: string | null, format: ExportFormat | null = null): void {
  if (!boardId) return
  if (format) exportFormatChoice.value = format
  app.exportDialog.value = { boardId }
}

export function copyBoardLink(app: AppModel, boardId: string): void {
  const link = core.DeepLink.board(boardId)
  void copyText(link)
  app.show(`Enlace copiado: ${link}`)
}

/** Board permission for agents (activity panel picker). */
export function setBoardPermission(app: AppModel, boardId: string, permission: core.BoardPermission): void {
  if (app.entry(boardId)?.board.permission === permission) return
  app.setPermission(boardId, permission)
}

/** Whether `boardId` may become a child of `parentId` (null = root): not itself, not inside its own subtree. */
export function canMoveBoard(app: AppModel, boardId: string, parentId: string | null): boolean {
  const board = app.entry(boardId)?.board
  if (!board || board.parentId === parentId) return false
  if (parentId == null) return true
  if (parentId === boardId || !app.entry(parentId)) return false
  try {
    return !app.store.descendantIds(boardId).includes(parentId)
  } catch {
    return false
  }
}

// MARK: - Trash

export function trashEntries(app: AppModel): core.TrashEntry[] {
  try {
    return core.trashList(app.store)
  } catch {
    return []
  }
}

/** Who deleted a trash entry: "Tú", "Claude", "Otro dispositivo". */
export function trashActorName(actor: string): string {
  if (core.Actor.isSync(actor)) return 'Otro dispositivo'
  return core.Actor.isAgent(actor) ? agentDisplayName(actor) : 'Tú'
}

/** Restores a trash entry (one undo step) and opens what came back. */
export function restoreTrashEntry(app: AppModel, entry: core.TrashEntry): void {
  const result = app.perform('Restaurar de la papelera', (w) => core.restoreTrash(w, entry.id))
  if (!result) return
  if (entry.entity === 'board') {
    if (app.entry(entry.entityId)) app.navigate(entry.entityId)
    app.show(`Se restauró el tablero «${entry.title}»`)
  } else {
    const item = app.store.item(entry.entityId)
    if (item && app.entry(item.boardId)) app.navigate(item.boardId, item.id)
    app.show(`Se restauró «${entry.title}»`)
  }
}

// MARK: - Palette

/** Runs a palette entry. Search commands keep the palette open in search mode; everything else closes it first. */
export function activatePaletteEntry(app: AppModel, entry: PaletteEntry): void {
  const action = entry.action
  if (action.type === 'command' && action.command.type === 'search') {
    app.openPalette('search', action.command.query)
    return
  }
  app.palette.value = null
  switch (action.type) {
    case 'openBoard':
      app.navigate(action.boardId)
      break
    case 'openItem':
      app.navigate(action.boardId, action.itemId)
      break
    case 'command':
      runPaletteCommand(app, action.command)
      break
  }
}

export function runPaletteCommand(app: AppModel, command: PaletteCommand): void {
  switch (command.type) {
    case 'newNote':
      if (command.text) app.createNoteWithText(command.text)
      else app.createNote()
      break
    case 'showElements':
      app.showsElements.value = true
      break
    case 'newElement':
      app.createElement(core.ElementPreset.required(command.id))
      break
    case 'newColumn':
      app.createColumn()
      break
    case 'newChildBoard':
      app.createChildBoardCard(command.title ? command.title : null)
      break
    case 'addLink':
      if (command.url) app.createLink(command.url, 'link')
      else app.urlPrompt.value = 'link'
      break
    case 'addVideo':
      app.urlPrompt.value = 'video'
      break
    case 'addImages':
      app.chooseImages()
      break
    case 'search':
      app.openPalette('search', command.query)
      break
    case 'showInspector':
      app.inspector.value = command.tab
      break
    case 'importArchive':
      app.chooseArchive()
      break
    case 'export':
      requestExport(app, app.currentBoardId.value, command.format)
      break
  }
}
