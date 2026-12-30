// Port of LienzoCore `Folders.swift` (schema v4, SPEC «Folders»): the folder writes and `moveBoard` to a destination.
// The folder reads (`folder`, `folderList`, `resolveFolder`, …) are methods of `LienzoStore` (store.ts).
import { LienzoError } from './errors'
import type { Placement } from './geometry'
import type { JsonObject } from './json'
import type { Board, Folder } from './models'
import { makeFolder } from './models'
import { containsLineBreak, trimSwiftWhitespaceAndNewlines } from './swiftText'
import { keepingWikiLinks } from './wikiRewrite'
import type { Writer } from './writer'
import { deleteBoard, moveBoard, reparentBoard, wikiTargetsOfBoardMove } from './writerOps'

/** Result of `deleteFolder`: every entity the delete soft-deleted. */
export interface FolderDeletion {
  folders: string[]
  boards: string[]
  items: string[]
  connections: string[]
}

export function folderDeletionToJson(d: FolderDeletion): JsonObject {
  return { folders: [...d.folders], boards: [...d.boards], items: [...d.items], connections: [...d.connections] }
}

/** Where `moveBoardTo` puts a board. */
export type BoardDestination =
  /** Top level of the library, outside any folder. */
  | { type: 'root' }
  /** Top level inside a folder (no board card anywhere). */
  | { type: 'folder'; folderId: string }
  /** Inside a board: its board card goes on that board's canvas. */
  | { type: 'board'; boardId: string }

export const BoardDestination = {
  root: { type: 'root' } as BoardDestination,
  folder: (folderId: string): BoardDestination => ({ type: 'folder', folderId }),
  board: (boardId: string): BoardDestination => ({ type: 'board', boardId }),
}

/** Folder titles follow the board rules: trimmed, non-empty, single line, no `/` (`invalid`). */
export function validateFolderTitle(raw: string): string {
  const t = trimSwiftWhitespaceAndNewlines(raw)
  if (t.length === 0) throw LienzoError.invalid('folder title cannot be empty')
  if (t.includes('/')) throw LienzoError.invalid("folder titles cannot contain '/' (it separates path components)")
  if (containsLineBreak(t)) throw LienzoError.invalid('folder titles must be a single line')
  return t
}

/** Creates a folder at the root or inside `parentId` (a live folder). Title rules: `validateFolderTitle`. */
export function createFolder(w: Writer, title: string, parentId: string | null = null): Folder {
  const t = validateFolderTitle(title)
  if (parentId != null) w.store.requireFolder(parentId)
  return w.commitFolder(makeFolder({ title: t, parentId, updatedBy: w.actor }), null)
}

/** Renames a folder. Folders are not part of any path or link, so nothing else changes. */
export function renameFolder(w: Writer, id: string, title: string): Folder {
  const before = w.store.requireFolder(id)
  return w.commitFolder({ ...before, title: validateFolderTitle(title) }, before)
}

/** Moves a folder into another folder (null = the root). Throws `cycle` when the target is the folder or a folder inside it. */
export function moveFolder(w: Writer, id: string, parentId: string | null): Folder {
  const store = w.store
  const before = store.requireFolder(id)
  if (parentId != null) {
    const target = store.requireFolder(parentId)
    const inside = store.folderDescendantIds(id)
    if (parentId === id || inside.includes(parentId)) {
      throw new LienzoError(
        'cycle', `cannot move folder '${before.title}' into '${target.title}': it would be inside itself`,
        'choose a folder outside the folder being moved',
      )
    }
  }
  return w.commitFolder({ ...before, parentId }, before)
}

/**
 * Soft-deletes a folder, the folders inside it and every board in them (each as `deleteBoard`: sub-boards, cards,
 * connections). One write, so one undo and one trash entry bring everything back. Agents follow the permission of
 * each board inside (a read-only board makes the whole delete fail with `readonly`).
 */
export function deleteFolder(w: Writer, id: string): FolderDeletion {
  const store = w.store
  const root = store.requireFolder(id)
  const folderIds = [root.id, ...store.folderDescendantIds(root.id)]
  const result: FolderDeletion = { folders: [], boards: [], items: [], connections: [] }
  for (const folderId of folderIds) {
    for (const board of store.boardsInFolder(folderId)) {
      if (!store.board(board.id)) continue
      const r = deleteBoard(w, board.id)
      result.boards.push(...r.boards)
      result.items.push(...r.items)
      result.connections.push(...r.connections)
    }
  }
  // Deepest first, so children are gone before their parents.
  for (const folderId of [...folderIds].reverse()) {
    const f = store.folder(folderId)
    if (!f) continue
    w.commitFolder({ ...f, deleted: true }, f)
    result.folders.push(f.id)
  }
  return result
}

/**
 * Moves a board to the root, into a folder or into a board. Into a board this is `moveBoard` (cycle check, board card
 * on the new parent, wiki links kept). To the root or a folder the board becomes top-level: its board card leaves the
 * old parent, and the wiki links its new path breaks are rewritten; between folders and the root nothing but the
 * folder changes (folders are not part of board paths).
 */
export function moveBoardTo(w: Writer, id: string, destination: BoardDestination, placement: Placement = { type: 'auto' }): Board {
  switch (destination.type) {
    case 'board': return moveBoard(w, id, destination.boardId, placement)
    case 'root':
    case 'folder': {
      const folderId = destination.type === 'folder' ? w.store.requireFolder(destination.folderId).id : null
      const held = wikiTargetsOfBoardMove(w, id)
      return keepingWikiLinks(w, held.boards, held.items, () => reparentBoard(w, id, null, placement, { value: folderId }))
    }
  }
}
