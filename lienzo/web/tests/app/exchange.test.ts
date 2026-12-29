// The files the native apps write open in the web core, and what the web exports the native apps can read back:
// every archive of the shared corpus is imported and re-exported, and the result must describe the same boards.
import { beforeAll, describe, expect, it } from 'vitest'
import { LienzoStore, MemoryAssetFiles, decodeArchive, encodeArchiveBytes, exportArchive, importArchive, loadSqlite } from '../../src/core'
import type { LienzoArchive } from '../../src/core'
import { exportFileName, restoringAuthorship, scanProvenance, truncatedFileBaseName, classifyText, insertTitle } from '../../src/app/insert'
import { corpusPath, readBytes } from '../conformance/support'

const ARCHIVES = ['kotlin-core.lienzo', 'swift-cli.lienzo', 'structure.lienzo', 'previews.lienzo', 'crafted.lienzo']

function shape(a: LienzoArchive) {
  const live = <T extends { deleted: boolean }>(l: T[]) => l.filter((e) => !e.deleted)
  return {
    boards: live(a.boards).map((b) => b.title).sort(),
    kinds: live(a.items).map((i) => i.kind).sort(),
    // Deep links are rewritten to the new ids on import, so their ids are left out of the comparison.
    texts: live(a.items).map((i) => (i.content.text ?? i.content.title ?? i.content.url ?? '').replace(/lienzo:\/\/b\/[a-z0-9#]+/g, 'lienzo://…')).sort(),
    connections: live(a.connections).length,
    assets: a.assets.map((x) => x.id).sort(),
  }
}

describe('.lienzo round trip', () => {
  beforeAll(async () => { await loadSqlite() })

  for (const name of ARCHIVES) {
    it(`${name}: import → export → import keeps the content`, () => {
      const original = decodeArchive(readBytes(corpusPath('archives', name)))
      const first = new LienzoStore(null, new MemoryAssetFiles())
      const imported = first.write('user', 'import', (w) => importArchive(w, original, null)).value
      expect(imported.boardCount).toBeGreaterThan(0)
      const exported = exportArchive(first, imported.rootBoardId, true, true)
      const bytes = encodeArchiveBytes(exported)

      // A second library (another device) reads the exported file.
      const again = decodeArchive(bytes)
      const second = new LienzoStore(null, new MemoryAssetFiles())
      const reimported = second.write('user', 'import', (w) => importArchive(w, again, null)).value
      const final = exportArchive(second, reimported.rootBoardId, true, true)

      expect(shape(final)).toEqual(shape(exported))
      expect(reimported.itemCount).toBe(imported.itemCount)
      expect(reimported.connectionCount).toBe(imported.connectionCount)
      // Crafted archives may carry assets under a wrong id; the first import normalizes them, so compare with the export.
      expect(reimported.assetCount).toBe(exported.assets.length)
      // Asset bytes survive (content-addressed ids are equal on both sides).
      for (const asset of exported.assets) expect(second.assetData(asset.id).length).toBe(first.assetData(asset.id).length)
      first.close()
      second.close()
    })
  }
})

describe('insert helpers', () => {
  it('classifies pasted text', () => {
    expect(classifyText('  ')).toEqual([])
    expect(classifyText('hola\nmundo')).toEqual([{ type: 'text', text: 'hola\nmundo' }])
    expect(classifyText('https://example.com/a\nexample.org')).toEqual([
      { type: 'url', url: 'https://example.com/a' }, { type: 'url', url: 'https://example.org' },
    ])
    expect(classifyText('lienzo://b/abc234#def567')).toEqual([{ type: 'url', url: 'lienzo://b/abc234#def567' }])
    expect(classifyText('mira https://example.com')).toEqual([{ type: 'text', text: 'mira https://example.com' }])
  })

  it('titles batches like the native apps', () => {
    expect(insertTitle([{ type: 'note', text: 'a' }], 'paste')).toBe('Pegar nota')
    expect(insertTitle([{ type: 'link', url: 'https://a.example' }, { type: 'link', url: 'https://b.example' }], 'drop')).toBe('Soltar 2 enlaces')
    expect(insertTitle([{ type: 'link', url: 'https://youtu.be/dQw4w9WgXcQ' }], 'paste')).toBe('Pegar video')
    expect(insertTitle([{ type: 'note', text: 'a' }, { type: 'link', url: 'https://a.example' }], 'paste')).toBe('Pegar 2 tarjetas')
  })

  it('builds safe export file names', () => {
    expect(exportFileName('Plan: Q3/Q4?', 'lienzo')).toBe('Plan- Q3-Q4-.lienzo')
    expect(exportFileName('   ', 'md')).toBe('Tablero.md')
    const long = 'ñ'.repeat(300)
    const cut = truncatedFileBaseName(long, 200)
    expect(cut.endsWith('…')).toBe(true)
    expect(new TextEncoder().encode(cut.normalize('NFD')).length).toBeLessThanOrEqual(200)
    expect(truncatedFileBaseName('corto', 200)).toBe('corto')
  })

  it('restores agent authorship only on untouched entities', () => {
    const archive = decodeArchive(readBytes(corpusPath('archives', 'kotlin-core.lienzo')))
    const item = archive.items[0]
    const marks = { boards: {}, connections: {}, items: { [item.id]: { actor: 'agent:claude', version: item.version, batchId: 'b' } } }
    expect(restoringAuthorship(archive, marks).items[0].updatedBy).toBe('agent:claude')
    marks.items[item.id].version = item.version + 1
    expect(restoringAuthorship(archive, marks).items[0].updatedBy).toBe(item.updatedBy)
    const scanned = scanProvenance({ ...archive, items: archive.items.map((i) => ({ ...i, updatedBy: 'agent:claude' })) })
    expect(scanned?.actor).toBe('agent:claude')
    expect(scanned?.itemIds.length).toBe(archive.items.filter((i) => !i.deleted).length)
  })
})
