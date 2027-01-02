// The template bank (docs/SPEC.md «Templates»): ready-made boards in Spanish and English, generated from `templates/`
// by scripts/generate-templates.py. A template is a `.lienzo` archive; using one imports it, so what lands on the board
// are ordinary cards, columns, connections and sub-boards, in the caller's write (one batch, one undo).
import { LienzoError } from './errors'
import { decodeArchive, importArchive } from './exchange'
import type { ArchiveImportResult, LienzoArchive } from './exchange'
import { Geometry, Rect } from './geometry'
import type { ItemColor, ItemKind } from './models'
import { GENERATED_TEMPLATES, GENERATED_TEMPLATE_CATEGORIES } from './templatesGenerated'
import type { Writer } from './writer'
import { validateBoardTitle } from './writerOps'

/** Languages the bank is written in. */
export const TemplateLanguages = ['es', 'en'] as const
export type TemplateLanguage = (typeof TemplateLanguages)[number]
export function templateLanguageFrom(raw: string | null | undefined): TemplateLanguage | null {
  return TemplateLanguages.find((l) => l === raw) ?? null
}
export type LocalizedText = Record<TemplateLanguage, string>

export interface TemplateCategory { id: string; title: LocalizedText }

export interface TemplatePreset {
  id: string
  category: string
  /** Offered first, on an empty board. */
  featured: boolean
  title: LocalizedText
  summary: LocalizedText
  keywords: LocalizedText
  /** The `.lienzo` archive (compact JSON) in each language. */
  archive: LocalizedText
}

/** One card of a template's picture, in the unit square of its bounding box. */
export interface TemplatePreviewShape {
  x: number
  y: number
  w: number
  h: number
  kind: ItemKind
  look: string | null
  color: ItemColor | null
  /** In a column: drawn inside it. */
  inColumn: boolean
}
export interface TemplatePreview {
  /** Width / height of the whole template. */
  aspect: number
  shapes: TemplatePreviewShape[]
}

/** Where a template goes: onto a board that exists, or onto a new one. */
export type TemplateTarget =
  | { type: 'board'; boardId: string }
  | { type: 'new'; title?: string | null; parentId?: string | null }

export interface TemplateUse {
  templateId: string
  /** The board that got the cards (the new one, or the target). */
  boardId: string
  createdBoard: boolean
  result: ArchiveImportResult
}

const folded = (s: string): string => s.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()

export const Templates = {
  /** Categories that have templates, in catalogue order. */
  categories(): TemplateCategory[] {
    const used = new Set(GENERATED_TEMPLATES.map((t) => t.category))
    return GENERATED_TEMPLATE_CATEGORIES.filter((c) => used.has(c.id))
  },

  all(): TemplatePreset[] {
    return GENERATED_TEMPLATES
  },

  featured(): TemplatePreset[] {
    return GENERATED_TEMPLATES.filter((t) => t.featured)
  },

  inCategory(categoryId: string): TemplatePreset[] {
    return GENERATED_TEMPLATES.filter((t) => t.category === categoryId)
  },

  named(id: string): TemplatePreset | null {
    return GENERATED_TEMPLATES.find((t) => t.id === id) ?? null
  },

  required(id: string): TemplatePreset {
    const t = Templates.named(id)
    if (!t) throw LienzoError.notFound('template', id)
    return t
  },

  /**
   * Templates whose title, summary, keywords, id or category contain every word of `query`, in either language (case
   * and accents ignored); an empty query gives them all.
   */
  search(query: string): TemplatePreset[] {
    const words = folded(query).split(/\s+/).filter((w) => w.length > 0)
    const categories = new Map(GENERATED_TEMPLATE_CATEGORIES.map((c) => [c.id, c]))
    return GENERATED_TEMPLATES.filter((t) => {
      const c = categories.get(t.category)
      const text = folded([t.id, ...TemplateLanguages.flatMap((l) => [t.title[l], t.summary[l], t.keywords[l], c?.title[l] ?? ''])].join(' '))
      return words.every((w) => text.includes(w))
    })
  },

  /** The template's archive in `language`. */
  archive(id: string, language: TemplateLanguage): LienzoArchive {
    return decodeArchive(Templates.required(id).archive[language])
  },

  /** What the template's own board looks like, for a small picture of it. */
  preview(id: string): TemplatePreview {
    const archive = Templates.archive(id, 'es')
    const items = archive.items.filter((i) => i.boardId === archive.root)
    const frames = Geometry.frames(items)
    const box = Rect.boundingBox([...frames.values()])
    if (box == null || box.w <= 0 || box.h <= 0) return { aspect: 1, shapes: [] }
    const byId = new Map(items.map((i) => [i.id, i]))
    const shapes: TemplatePreviewShape[] = []
    const add = (id: string, r: Rect, inColumn: boolean): void => {
      const i = byId.get(id)!
      shapes.push({
        x: (r.x - box.x) / box.w, y: (r.y - box.y) / box.h, w: r.w / box.w, h: r.h / box.h,
        kind: i.kind, look: i.content.look ?? null, color: i.color, inColumn,
      })
    }
    for (const [id, r] of frames) {
      add(id, r, false)
      const column = byId.get(id)!
      if (column.kind !== 'column') continue
      const children = items.filter((i) => i.parentItemId === id).sort((a, b) => a.sortIndex - b.sortIndex)
      for (const p of Geometry.columnChildPositions(column, children)) {
        const child = byId.get(p.id)!
        add(p.id, { x: p.x, y: p.y, w: Math.max(40.0, column.w - Geometry.COLUMN_INSET * 2), h: Geometry.childHeight(child, column) }, true)
      }
    }
    return { aspect: box.w / box.h, shapes }
  },
}

/**
 * Puts a template on a board, below what the board holds, or on a new board (titled as the template unless `title` is
 * given). Everything is written in `w`'s batch.
 */
export function useTemplate(w: Writer, id: string, language: TemplateLanguage, target: TemplateTarget): TemplateUse {
  const archive = Templates.archive(id, language)
  if (target.type === 'board') {
    const result = importArchive(w, archive, null, null, { type: 'auto' }, target.boardId)
    return { templateId: id, boardId: target.boardId, createdBoard: false, result }
  }
  if (target.title != null) {
    const title = validateBoardTitle(target.title)
    archive.boards = archive.boards.map((b) => (b.id === archive.root ? { ...b, title } : b))
  }
  const result = importArchive(w, archive, target.parentId ?? null)
  return { templateId: id, boardId: result.rootBoardId, createdBoard: true, result }
}
