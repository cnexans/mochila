// Board tree of the sidebar (twin of App/Shared/Model/BoardTreeNode.swift).
import type { BoardListEntry } from '../../core'

export interface BoardTreeNode {
  entry: BoardListEntry
  children: BoardTreeNode[]
}

/** Builds the tree from `LienzoStore.boardList()` (tree order: parents first). */
export function buildBoardTree(list: readonly BoardListEntry[]): BoardTreeNode[] {
  const ids = new Set(list.map((e) => e.board.id))
  const childrenOf = new Map<string, BoardListEntry[]>()
  const roots: BoardListEntry[] = []
  for (const entry of list) {
    const parent = entry.board.parentId
    if (parent != null && ids.has(parent) && parent !== entry.board.id) {
      const siblings = childrenOf.get(parent)
      if (siblings) siblings.push(entry)
      else childrenOf.set(parent, [entry])
    } else {
      roots.push(entry)
    }
  }
  // Depth guard: the core rejects cycles, but never recurse forever on corrupt data.
  const node = (entry: BoardListEntry, depth: number): BoardTreeNode => ({
    entry,
    children: depth > 64 ? [] : (childrenOf.get(entry.board.id) ?? []).map((child) => node(child, depth + 1)),
  })
  return roots.map((root) => node(root, 0))
}

export interface VisibleBoardRow {
  entry: BoardListEntry
  depth: number
  hasChildren: boolean
  expanded: boolean
  parentId: string | null
}

/** Rows of the tree as drawn: children only under expanded nodes. */
export function visibleBoardRows(tree: readonly BoardTreeNode[], expanded: ReadonlySet<string>): VisibleBoardRow[] {
  const rows: VisibleBoardRow[] = []
  const visit = (node: BoardTreeNode, depth: number, parentId: string | null) => {
    const id = node.entry.board.id
    const open = node.children.length > 0 && expanded.has(id)
    rows.push({ entry: node.entry, depth, hasChildren: node.children.length > 0, expanded: open, parentId })
    if (open) for (const child of node.children) visit(child, depth + 1, id)
  }
  for (const root of tree) visit(root, 0, null)
  return rows
}
