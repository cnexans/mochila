// Library tree of the sidebar and of the «Mover a…» picker: folders and boards (SPEC «Folders»). In every container
// the folders come first, then the boards, each by title (the store lists both by title).
import type { BoardListEntry, FolderListEntry, LienzoStore } from '../../core'

export type LibraryNode =
  | { kind: 'folder'; id: string; title: string; entry: FolderListEntry; children: LibraryNode[] }
  | { kind: 'board'; id: string; title: string; entry: BoardListEntry; children: LibraryNode[] }

/** What is being moved, or a place to drop it. */
export interface LibraryRef {
  kind: 'folder' | 'board'
  id: string
}

/**
 * Builds the tree from `LienzoStore.folderList()` and `boardList()` (both in tree order, siblings by title). A folder
 * whose parent is gone counts as a root; a top-level board whose folder is gone, as a board at the root.
 */
export function buildLibraryTree(folders: readonly FolderListEntry[], boards: readonly BoardListEntry[]): LibraryNode[] {
  const folderIds = new Set(folders.map((f) => f.folder.id))
  const boardIds = new Set(boards.map((b) => b.board.id))
  const folderChildren = new Map<string | null, FolderListEntry[]>()
  for (const f of folders) {
    const p = f.folder.parentId
    const key = p != null && folderIds.has(p) && p !== f.folder.id ? p : null
    const list = folderChildren.get(key)
    if (list) list.push(f)
    else folderChildren.set(key, [f])
  }
  const boardChildren = new Map<string, BoardListEntry[]>()
  const boardsInFolder = new Map<string | null, BoardListEntry[]>()
  for (const b of boards) {
    const parent = b.board.parentId
    if (parent != null && boardIds.has(parent) && parent !== b.board.id) {
      const list = boardChildren.get(parent)
      if (list) list.push(b)
      else boardChildren.set(parent, [b])
      continue
    }
    const folder = b.board.folderId != null && folderIds.has(b.board.folderId) ? b.board.folderId : null
    const list = boardsInFolder.get(folder)
    if (list) list.push(b)
    else boardsInFolder.set(folder, [b])
  }
  // Depth guard: the core rejects cycles, but never recurse forever on corrupt data.
  const boardNode = (entry: BoardListEntry, depth: number): LibraryNode => ({
    kind: 'board', id: entry.board.id, title: entry.board.title, entry,
    children: depth > 64 ? [] : (boardChildren.get(entry.board.id) ?? []).map((c) => boardNode(c, depth + 1)),
  })
  const container = (folderId: string | null, depth: number): LibraryNode[] => [
    ...(depth > 64 ? [] : folderChildren.get(folderId) ?? []).map((f): LibraryNode => ({
      kind: 'folder', id: f.folder.id, title: f.folder.title, entry: f, children: container(f.folder.id, depth + 1),
    })),
    ...(boardsInFolder.get(folderId) ?? []).map((b) => boardNode(b, depth)),
  ]
  return container(null, 0)
}

export interface LibraryRow {
  node: LibraryNode
  depth: number
  hasChildren: boolean
  expanded: boolean
  /** Id of the row this one is inside (folder or board), null at the root. */
  parentId: string | null
}

/** Rows of the tree as drawn: children only under expanded nodes (every node when `expanded` is null). */
export function visibleLibraryRows(tree: readonly LibraryNode[], expanded: ReadonlySet<string> | null): LibraryRow[] {
  const rows: LibraryRow[] = []
  const visit = (node: LibraryNode, depth: number, parentId: string | null) => {
    const open = node.children.length > 0 && (expanded == null || expanded.has(node.id))
    rows.push({ node, depth, hasChildren: node.children.length > 0, expanded: open, parentId })
    if (open) for (const child of node.children) visit(child, depth + 1, node.id)
  }
  for (const root of tree) visit(root, 0, null)
  return rows
}

/** Ids of the rows above `id` (outermost first): what the sidebar expands to show it. */
export function libraryAncestors(tree: readonly LibraryNode[], id: string): string[] {
  const path: string[] = []
  const find = (nodes: readonly LibraryNode[]): boolean => {
    for (const n of nodes) {
      if (n.id === id) return true
      path.push(n.id)
      if (find(n.children)) return true
      path.pop()
    }
    return false
  }
  return find(tree) ? path : []
}

/** Ids of everything inside a node (folders, boards and sub-boards), the node excluded. */
export function libraryDescendants(tree: readonly LibraryNode[], id: string): Set<string> {
  const out = new Set<string>()
  const collect = (n: LibraryNode) => {
    for (const c of n.children) {
      out.add(c.id)
      collect(c)
    }
  }
  const find = (nodes: readonly LibraryNode[]): boolean => {
    for (const n of nodes) {
      if (n.id === id) {
        collect(n)
        return true
      }
      if (find(n.children)) return true
    }
    return false
  }
  find(tree)
  return out
}

/** One destination of the «Mover a…» picker. */
export interface MoveDestinationRow {
  /** `root` for «Biblioteca (raíz)». */
  kind: 'root' | 'folder' | 'board'
  id: string | null
  title: string
  depth: number
  disabled: boolean
}

/**
 * Destinations for moving `item`: the root, then every folder and board as an indented tree. The item itself and
 * what is inside it are disabled, and so are boards when the item is a folder (folders never go inside a board).
 */
export function moveDestinations(tree: readonly LibraryNode[], item: LibraryRef): MoveDestinationRow[] {
  const inside = libraryDescendants(tree, item.id)
  const rows: MoveDestinationRow[] = [{ kind: 'root', id: null, title: 'Biblioteca (raíz)', depth: 0, disabled: false }]
  for (const row of visibleLibraryRows(tree, null)) {
    const n = row.node
    const disabled = n.id === item.id || inside.has(n.id) || (item.kind === 'folder' && n.kind === 'board')
    rows.push({ kind: n.kind, id: n.id, title: n.title, depth: row.depth + 1, disabled })
  }
  return rows
}

/** Where a sidebar row is now: the root, a folder or a board. */
export function containerOf(tree: readonly LibraryNode[], id: string): LibraryRef | null {
  const ancestors = libraryAncestors(tree, id)
  const parent = ancestors[ancestors.length - 1]
  if (parent == null) return null
  const find = (nodes: readonly LibraryNode[]): LibraryNode | null => {
    for (const n of nodes) {
      if (n.id === parent) return n
      const r = find(n.children)
      if (r) return r
    }
    return null
  }
  const node = find(tree)
  return node ? { kind: node.kind, id: node.id } : null
}

/**
 * Checks a move of `item` into `target` (null = the root). `ok`: it would change something; `same`: it is already
 * there; `cycle`: into itself or something inside it; `invalid`: a folder into a board.
 */
export function checkLibraryMove(
  tree: readonly LibraryNode[], item: LibraryRef, target: LibraryRef | null,
): 'ok' | 'same' | 'cycle' | 'invalid' {
  if (target != null) {
    if (target.id === item.id || libraryDescendants(tree, item.id).has(target.id)) return 'cycle'
    if (item.kind === 'folder' && target.kind === 'board') return 'invalid'
  }
  const current = containerOf(tree, item.id)
  if ((current?.id ?? null) === (target?.id ?? null)) return 'same'
  return 'ok'
}

/** «No se puede mover «X» dentro de sí mismo» (SPEC «Folders»). */
export function cycleMessage(title: string): string {
  return `No se puede mover «${title}» dentro de sí mismo`
}

/** «Se eliminarán 2 carpetas, 3 tableros y 12 tarjetas» (no trailing period). */
export function folderDeletionText(counts: { folders: number; boards: number; cards: number }): string {
  const count = (n: number, one: string, many: string) => (n === 1 ? `1 ${one}` : `${n} ${many}`)
  const parts = [count(counts.folders, 'carpeta', 'carpetas')]
  if (counts.boards > 0) parts.push(count(counts.boards, 'tablero', 'tableros'))
  if (counts.cards > 0) parts.push(count(counts.cards, 'tarjeta', 'tarjetas'))
  const list = parts.length === 1 ? parts[0] : `${parts.slice(0, -1).join(', ')} y ${parts[parts.length - 1]}`
  const plural = parts.length > 1 || counts.folders !== 1
  return `${plural ? 'Se eliminarán' : 'Se eliminará'} ${list}`
}

/** What deleting a folder takes with it: its folders (itself included), boards (sub-boards included) and their cards. */
export function folderDeletionCounts(store: LienzoStore, folderId: string): { folders: number; boards: number; cards: number } {
  const folderIds = [folderId, ...store.folderDescendantIds(folderId)]
  const boards = new Set<string>()
  for (const f of folderIds) {
    for (const b of store.boardsInFolder(f)) {
      boards.add(b.id)
      for (const d of store.descendantIds(b.id)) boards.add(d)
    }
  }
  let cards = 0
  for (const b of boards) cards += store.itemCount(b)
  return { folders: folderIds.length, boards: boards.size, cards }
}
