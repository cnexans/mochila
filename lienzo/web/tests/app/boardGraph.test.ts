// The board map (src/app/ui/boardGraph.ts) and the sidebar tree (src/app/ui/boardTree.ts).
import { beforeAll, describe, expect, it } from 'vitest'
import { LienzoStore, addNote, addRef, createBoard, loadSqlite, makeBoard } from '../../src/core'
import type { BoardListEntry } from '../../src/core'
import {
  boardMapPlacement, buildBoardGraph, edgePath, graphExtent, loadBoardGraph, nodeLabel, placedPoint,
} from '../../src/app/ui/boardGraph'
import { buildBoardTree, visibleBoardRows } from '../../src/app/ui/boardTree'

function entry(id: string, parentId: string | null, depth: number, itemCount = 0): BoardListEntry {
  return { board: makeBoard({ id, title: id.toUpperCase(), parentId }), path: `/${id}`, depth, itemCount, childCount: 0 }
}

// a ── b ── d      e (separate tree)
//  └── c
const LIST: BoardListEntry[] = [entry('a', null, 0, 3), entry('b', 'a', 1), entry('d', 'b', 2), entry('c', 'a', 1), entry('e', null, 0)]

describe('board graph', () => {
  it('lays the hierarchy out as a tidy tree', () => {
    const graph = buildBoardGraph(LIST, [])
    expect(graph.nodes.map((n) => n.id)).toEqual(['a', 'b', 'd', 'c', 'e'])
    const position = (id: string) => graph.nodes.find((n) => n.id === id)!.position
    expect(position('d')).toEqual({ x: 0, y: 2 })
    expect(position('b')).toEqual({ x: 0, y: 1 })
    expect(position('c')).toEqual({ x: 1, y: 1 })
    expect(position('a')).toEqual({ x: 0.5, y: 0 })
    // A little air between separate trees.
    expect(position('e')).toEqual({ x: 2.5, y: 0 })
    expect(graph.nodes[0]).toMatchObject({ title: 'A', depth: 0, itemCount: 3, path: '/a' })
    expect(graph.edges).toEqual([
      { from: 'a', to: 'b', kind: 'child' }, { from: 'b', to: 'd', kind: 'child' }, { from: 'a', to: 'c', kind: 'child' },
    ])
    expect(graphExtent(graph)).toEqual({ width: 2.5, height: 2 })
  })

  it('adds reference edges once per pair and skips redundant ones', () => {
    const graph = buildBoardGraph(LIST, [
      { from: 'c', to: 'e', kind: 'wiki' },
      { from: 'c', to: 'e', kind: 'ref' }, // same pair: the ref card wins
      { from: 'c', to: 'e', kind: 'wiki' },
      { from: 'e', to: 'c', kind: 'wiki' }, // the other direction is another edge
      { from: 'a', to: 'b', kind: 'ref' }, // along a child edge: adds nothing
      { from: 'b', to: 'a', kind: 'ref' }, // child to parent is kept
      { from: 'd', to: 'd', kind: 'ref' }, // self
      { from: 'd', to: 'gone', kind: 'ref' }, // unknown board
    ])
    expect(graph.edges.filter((e) => e.kind !== 'child')).toEqual([
      { from: 'c', to: 'e', kind: 'ref' }, { from: 'e', to: 'c', kind: 'wiki' }, { from: 'b', to: 'a', kind: 'ref' },
    ])
  })

  it('treats boards with a missing parent as roots and survives cycles', () => {
    const orphan = buildBoardGraph([entry('x', 'missing', 1), entry('y', 'x', 2)], [])
    expect(orphan.nodes.map((n) => [n.id, n.depth])).toEqual([['x', 0], ['y', 1]])
    const cycle = buildBoardGraph([entry('p', 'q', 0), entry('q', 'p', 1), entry('s', 's', 0)], [])
    expect(cycle.nodes.map((n) => n.id).sort()).toEqual(['p', 'q', 's'])
    expect(buildBoardGraph([], [])).toEqual({ nodes: [], edges: [] })
  })

  it('places nodes inside the view', () => {
    const graph = buildBoardGraph(LIST, [])
    const size = { width: 400, height: 300 }
    const placement = boardMapPlacement(graph, size, 20, { width: 100, height: 80 })
    // Width: (400 - 40) / 2.5 = 144 → capped at 100; height: (300 - 40) / 2 = 130 → capped at 80.
    expect(placement.unit).toEqual({ width: 100, height: 80 })
    expect(placement.origin).toEqual({ x: 75, y: 70 })
    for (const node of graph.nodes) {
      const p = placedPoint(placement, node)
      expect(p.x).toBeGreaterThanOrEqual(20)
      expect(p.x).toBeLessThanOrEqual(size.width - 20)
      expect(p.y).toBeGreaterThanOrEqual(20)
      expect(p.y).toBeLessThanOrEqual(size.height - 20)
    }
    const tight = boardMapPlacement(graph, { width: 140, height: 90 }, 20, { width: 100, height: 80 })
    expect(tight.unit).toEqual({ width: 40, height: 25 })
    // A single board sits in the middle.
    const single = buildBoardGraph([entry('a', null, 0)], [])
    const center = boardMapPlacement(single, size)
    expect(placedPoint(center, single.nodes[0])).toEqual({ x: 200, y: 150 })
  })

  it('draws child edges straight and references curved', () => {
    expect(edgePath('child', { x: 0, y: 0 }, { x: 10, y: 20.26 })).toBe('M0 0L10 20.3')
    expect(edgePath('ref', { x: 0, y: 0 }, { x: 100, y: 0 })).toBe('M0 0Q50 25 100 0')
    expect(edgePath('wiki', { x: 0, y: 0 }, { x: 0, y: 40 })).toBe('M0 0Q-10 20 0 40')
  })

  it('cuts long labels', () => {
    expect(nodeLabel('Corto')).toBe('Corto')
    expect(nodeLabel('Un título bastante largo')).toBe('Un título bastant…')
    expect(nodeLabel('abcdef', 4)).toBe('abc…')
  })
})

describe('board graph of a real library', () => {
  beforeAll(async () => {
    await loadSqlite()
  })

  it('reads the hierarchy, reference cards and wiki links', () => {
    const store = new LienzoStore()
    store.postsNotifications = false
    const root = store.write('user', (w) => createBoard(w, 'Raíz', null)).value.board
    const child = store.write('user', (w) => createBoard(w, 'Hijo', root.id)).value.board
    const other = store.write('user', (w) => createBoard(w, 'Otro', null)).value.board
    store.write('user', (w) => addRef(w, other.id, child.id))
    store.write('user', (w) => addNote(w, child.id, 'Mira [[Otro]]'))
    const graph = loadBoardGraph(store)
    // Nodes follow the board list (tree order).
    expect(graph.nodes.map((n) => n.id)).toEqual(store.boardList().map((e) => e.board.id))
    expect(graph.nodes.map((n) => n.title).sort()).toEqual(['Hijo', 'Otro', 'Raíz'])
    expect(graph.nodes.find((n) => n.id === child.id)).toMatchObject({ depth: 1, path: '/Raíz/Hijo', itemCount: 1 })
    expect(graph.edges).toContainEqual({ from: root.id, to: child.id, kind: 'child' })
    expect(graph.edges).toContainEqual({ from: other.id, to: child.id, kind: 'ref' })
    expect(graph.edges).toContainEqual({ from: child.id, to: other.id, kind: 'wiki' })
    expect(graph.edges.length).toBe(3)
    store.close()
  })
})

describe('sidebar tree', () => {
  it('nests boards under their parents', () => {
    const tree = buildBoardTree(LIST)
    expect(tree.map((n) => n.entry.board.id)).toEqual(['a', 'e'])
    expect(tree[0].children.map((n) => n.entry.board.id)).toEqual(['b', 'c'])
    expect(tree[0].children[0].children.map((n) => n.entry.board.id)).toEqual(['d'])
    expect(buildBoardTree([entry('x', 'missing', 1)]).map((n) => n.entry.board.id)).toEqual(['x'])
  })

  it('lists the visible rows for the expanded boards', () => {
    const tree = buildBoardTree(LIST)
    expect(visibleBoardRows(tree, new Set()).map((r) => r.entry.board.id)).toEqual(['a', 'e'])
    const rows = visibleBoardRows(tree, new Set(['a']))
    expect(rows.map((r) => [r.entry.board.id, r.depth, r.hasChildren, r.expanded, r.parentId])).toEqual([
      ['a', 0, true, true, null], ['b', 1, true, false, 'a'], ['c', 1, false, false, 'a'], ['e', 0, false, false, null],
    ])
    // An expanded board without children is not "expanded"; a collapsed parent hides expanded descendants.
    expect(visibleBoardRows(tree, new Set(['b', 'e'])).map((r) => r.entry.board.id)).toEqual(['a', 'e'])
    expect(visibleBoardRows(tree, new Set(['a', 'b'])).map((r) => r.entry.board.id)).toEqual(['a', 'b', 'd', 'c', 'e'])
  })
})
