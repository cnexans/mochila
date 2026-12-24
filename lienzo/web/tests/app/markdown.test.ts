import { describe, expect, it } from 'vitest'
import { parseInline, parseMarkdown, toggleTask } from '../../src/app/markdown'
import { CanvasLayout, ConnectionGeometry, R, VP } from '../../src/app/geometry'
import { wikiQueryAt } from '../../src/app/canvas/editors'
import { previewPatch, refreshMessage } from '../../src/app/previews'
import { makeItem } from '../../src/core'

describe('note markdown', () => {
  it('parses blocks', () => {
    const blocks = parseMarkdown('# Título\n\n- [ ] uno\n- [x] dos\n1. tres\n> cita\n```\ncode\n```\n---\ntexto')
    expect(blocks.map((b) => b.kind.type)).toEqual(['heading', 'spacer', 'task', 'task', 'ordered', 'quote', 'code', 'rule', 'paragraph'])
    expect(blocks[2].kind).toMatchObject({ checked: false })
    expect(blocks[3].kind).toMatchObject({ checked: true })
    expect(blocks[2].line).toBe(2)
  })

  it('toggles checklist lines', () => {
    expect(toggleTask('- [ ] uno')).toBe('- [x] uno')
    expect(toggleTask('  * [x] dos')).toBe('  * [ ] dos')
    expect(toggleTask('texto')).toBeNull()
  })

  it('parses inline markup, links and wiki links', () => {
    const nodes = parseInline('**a** _b_ `c` [d](https://example.com) [[Tablero#Tarjeta|alias]] https://example.org.')
    const types = nodes.map((n) => n.type).filter((t) => t !== 'text')
    expect(types).toEqual(['strong', 'em', 'code', 'link', 'wiki', 'link'])
    const wiki = nodes.find((n) => n.type === 'wiki')
    expect(wiki).toMatchObject({ target: 'Tablero#Tarjeta', text: 'alias' })
    const bare = nodes.filter((n) => n.type === 'link')[1]
    expect(bare).toMatchObject({ href: 'https://example.org' })
  })

  it('stays fast on hostile notes', () => {
    const started = performance.now()
    parseInline('*a '.repeat(40000))
    parseInline('['.repeat(19000))
    parseInline('_x'.repeat(9000))
    for (const block of parseMarkdown(('*a '.repeat(3000) + '\n').repeat(40))) parseInline(block.text)
    expect(performance.now() - started).toBeLessThan(2000)
  })

  it('finds the wiki query before the caret', () => {
    expect(wikiQueryAt('ver [[Pla', 9)).toEqual({ start: 4, query: 'Pla' })
    expect(wikiQueryAt('ver [[Plan]] y', 14)).toBeNull()
    expect(wikiQueryAt('sin enlace', 5)).toBeNull()
  })
})

describe('canvas geometry', () => {
  it('zooms around an anchor and clamps', () => {
    const v = VP.zoomTo({ x: 0, y: 0, scale: 1 }, 2, { x: 100, y: 100 })
    expect(VP.toWorld(v, { x: 100, y: 100 })).toEqual({ x: 100, y: 100 })
    expect(VP.zoomTo(v, 99, { x: 0, y: 0 }).scale).toBe(VP.maxScale)
    expect(VP.zoomTo(v, 0.0001, { x: 0, y: 0 }).scale).toBe(VP.minScale)
  })

  it('lays out column children below the header and hit-tests the topmost card', () => {
    const column = makeItem({ id: 'col', boardId: 'b', kind: 'column', content: { title: 'C' }, x: 0, y: 0, w: 300 })
    const a = makeItem({ id: 'a', boardId: 'b', kind: 'note', content: { text: 'a' }, parentItemId: 'col', sortIndex: 0, w: 260 })
    const b = makeItem({ id: 'b', boardId: 'b', kind: 'note', content: { text: 'b' }, parentItemId: 'col', sortIndex: 1, w: 260 })
    const free = makeItem({ id: 'free', boardId: 'b', kind: 'note', content: { text: 'x' }, x: 500, y: 0, w: 200, z: 5 })
    const layout = new CanvasLayout([column, b, a, free], new Map([['a', 50], ['b', 70], ['free', 60]]))
    expect(layout.childrenOf.get('col')).toEqual(['a', 'b'])
    const fa = layout.frame('a')!
    const fb = layout.frame('b')!
    expect(fa.y).toBe(44)
    expect(fb.y).toBe(fa.y + 50 + 8)
    expect(layout.frame('col')!.height).toBeGreaterThanOrEqual(fb.y + 70)
    expect(layout.topmostItem({ x: fa.x + 5, y: fa.y + 5 })).toBe('a')
    expect(layout.topmostItem({ x: 510, y: 10 })).toBe('free')
    expect(layout.insertionIndex('col', fb.y + 60, new Set())).toBe(2)
    expect(layout.drawOrder.indexOf('col')).toBeLessThan(layout.drawOrder.indexOf('a'))
  })

  it('draws arrows border to border', () => {
    const s = ConnectionGeometry.segment({ x: 0, y: 0, width: 100, height: 100 }, { x: 300, y: 0, width: 100, height: 100 })!
    expect(s.start.x).toBeGreaterThanOrEqual(100)
    expect(s.end.x).toBeLessThanOrEqual(300)
    expect(ConnectionGeometry.distance({ x: 200, y: 60 }, s.start, s.end)).toBeCloseTo(10, 5)
    expect(R.intersects({ x: 0, y: 0, width: 10, height: 10 }, { x: 10, y: 0, width: 10, height: 10 })).toBe(false)
  })
})

describe('link previews', () => {
  const link = makeItem({ id: 'l', boardId: 'b', kind: 'link', content: { url: 'https://example.com', title: 'Mío' } })
  const fetched = { title: 'Sitio', summary: 'Resumen', imageURL: 'https://example.com/i.png', siteName: 'Example', channel: null, contentType: 'text/html', image: null }

  it('fills only empty fields on creation and overwrites on refresh', () => {
    expect(previewPatch(link, fetched, null, false)).toEqual({ summary: 'Resumen', imageURL: 'https://example.com/i.png', siteName: 'Example', contentType: 'text/html' })
    expect(previewPatch(link, fetched, 'asset1', true)).toMatchObject({ title: 'Sitio', imageAssetId: 'asset1' })
  })

  it('reports refresh outcomes', () => {
    expect(refreshMessage(['unavailable']).style).toBe('error')
    expect(refreshMessage(['updated']).text).toBe('Vista previa actualizada')
    expect(refreshMessage(['unchanged']).text).toBe('La vista previa ya estaba al día')
  })
})
