// Port of LienzoCore `Elements.swift` (pinned by conformance/pure/elements.json).
import { GENERATED_ELEMENTS, GENERATED_ELEMENT_GROUPS, GENERATED_ELEMENT_ICONS, GENERATED_ELEMENT_TINTS } from './elementsGenerated'
import { LienzoError } from './errors'
import type { Item, ItemContent } from './models'
import { graphemeCount, splitLines } from './swiftText'

/**
 * How a note is drawn (`ItemContent.look`; absent = the plain card). Sticky notes, free text and diagram shapes are all
 * notes: they share the text, links, search, columns and connections, and one can be turned into another.
 */
export const ElementLooks = [
  'sticky', 'text', 'rectangle', 'pill', 'ellipse', 'diamond', 'parallelogram', 'hexagon', 'cylinder', 'queue', 'cloud',
] as const
export type ElementLook = (typeof ElementLooks)[number]

export function elementLookFrom(raw: string | null | undefined): ElementLook | null {
  return ElementLooks.find((l) => l === raw) ?? null
}

/** One drawing command in absolute coordinates: M (2 numbers), L (2), C (6) or Z (0). */
export interface ElementCommand { op: string; values: number[] }
export type ElementPath = ElementCommand[]

/** The path as an SVG `d` attribute. */
export function elementPathData(path: ElementPath): string {
  return path.map((c) => [c.op, ...c.values].join(' ')).join(' ')
}

/** Parses the generated icon paths (only M, L, C and Z, absolute, separated by spaces). */
function parsePath(d: string): ElementPath {
  const out: ElementPath = []
  for (const token of d.split(' ')) {
    if (/^[A-Z]$/.test(token)) out.push({ op: token, values: [] })
    else out[out.length - 1].values.push(Number(token))
  }
  return out
}

/**
 * Icons an element may show, by name (`ItemContent.icon`), in a 48 × 48 box: lines stroked 2 wide with round caps and
 * joins, over an optional tint filled at 18% opacity with the same color.
 */
export const ElementIcon = {
  box: 48,
  /** SVG `d` of the lines and of the tint; null for a name this version does not know: the element is drawn without icon. */
  data(name: string | null | undefined): { path: string; tint: string | null } | null {
    if (name == null || !Object.prototype.hasOwnProperty.call(GENERATED_ELEMENT_ICONS, name)) return null
    return { path: GENERATED_ELEMENT_ICONS[name], tint: GENERATED_ELEMENT_TINTS[name] ?? null }
  },
  path(name: string): ElementPath | null {
    const d = ElementIcon.data(name)
    return d ? parsePath(d.path) : null
  },
  tint(name: string): ElementPath | null {
    const d = ElementIcon.data(name)
    return d?.tint != null ? parsePath(d.tint) : null
  },
}

const K = 0.5522847498307936
const TEXT_AREAS: Record<ElementLook, { w: number; h: number }> = {
  sticky: { w: 1, h: 1 }, text: { w: 1, h: 1 }, rectangle: { w: 1, h: 1 }, pill: { w: 0.84, h: 1 }, ellipse: { w: 0.76, h: 0.76 },
  diamond: { w: 0.62, h: 0.6 }, parallelogram: { w: 0.76, h: 1 }, hexagon: { w: 0.76, h: 1 }, cylinder: { w: 1, h: 0.72 },
  queue: { w: 0.8, h: 1 }, cloud: { w: 0.72, h: 0.68 },
}

/** Slant of a parallelogram and corner of a hexagon, inside a box. */
const slant = (w: number, h: number): number => Math.min(w * 0.18, h * 0.5)
/** Half the depth of the lid of a cylinder. */
const lid = (along: number): number => Math.min(along * 0.14, 14)

function command(op: string, ...values: number[]): ElementCommand { return { op, values } }

function polygon(points: [number, number][]): ElementPath {
  return [...points.map((p, i) => command(i === 0 ? 'M' : 'L', ...p)), command('Z')]
}

function roundedRect(w: number, h: number, r: number): ElementPath {
  const c = r * (1 - K)
  return [
    command('M', r, 0), command('L', w - r, 0), command('C', w - c, 0, w, c, w, r), command('L', w, h - r),
    command('C', w, h - c, w - c, h, w - r, h), command('L', r, h), command('C', c, h, 0, h - c, 0, h - r),
    command('L', 0, r), command('C', 0, c, c, 0, r, 0), command('Z'),
  ]
}

export const ElementLook = {
  /** Shapes center their text and icon; sticky and text do not. */
  isShape: (look: ElementLook): boolean => look !== 'sticky' && look !== 'text',

  /** Height of an element whose text fits, for its width (`h == null`). */
  minHeight(look: ElementLook, w: number): number {
    switch (look) {
      case 'sticky': return w
      case 'text': return 36
      case 'pill': return 60
      case 'rectangle': case 'parallelogram': case 'queue': return 84
      case 'hexagon': return 96
      case 'ellipse': return 100
      case 'cylinder': return 112
      case 'diamond': case 'cloud': return 120
    }
  },

  /** Share of the width and of the height taken by the text box inside the outline. */
  textArea: (look: ElementLook): { w: number; h: number } => TEXT_AREAS[look],

  /** Height estimated for a text, before it is drawn. `icon`: one goes above the text. */
  estimatedHeight(look: ElementLook, text: string, w: number, icon: boolean): number {
    const [char, line, pad] = look === 'sticky' ? [8.8, 22, 32] : look === 'text' ? [10.4, 27, 9] : [7.2, 18, 24]
    const area = TEXT_AREAS[look]
    const perLine = Math.max(4, Math.floor((w * area.w - pad) / char))
    let lines = 0
    for (const l of splitLines(text, false)) lines += Math.max(1, Math.ceil(graphemeCount(l) / perLine))
    const content = pad + lines * line + (icon ? 40 : 0)
    return Math.max(ElementLook.minHeight(look, w), Math.ceil(content / area.h))
  },

  /** Outline to fill and stroke, and lines only stroked over it (the lid of a cylinder). `scale`: points per board unit. */
  paths(look: ElementLook, w: number, h: number, scale = 1): { outline: ElementPath; detail: ElementPath | null } {
    const a = w / 2
    const b = h / 2
    const s = slant(w, h)
    const only = (outline: ElementPath) => ({ outline, detail: null })
    switch (look) {
      case 'text': case 'rectangle': return only(roundedRect(w, h, Math.min(10 * scale, Math.min(w, h) / 2)))
      case 'sticky': return only(roundedRect(w, h, Math.min(3 * scale, Math.min(w, h) / 2)))
      case 'pill': return only(roundedRect(w, h, Math.min(w, h) / 2))
      case 'ellipse':
        return only([
          command('M', w, b), command('C', w, b + K * b, a + K * a, h, a, h), command('C', a - K * a, h, 0, b + K * b, 0, b),
          command('C', 0, b - K * b, a - K * a, 0, a, 0), command('C', a + K * a, 0, w, b - K * b, w, b), command('Z'),
        ])
      case 'diamond': return only(polygon([[a, 0], [w, b], [a, h], [0, b]]))
      case 'parallelogram': return only(polygon([[s, 0], [w, 0], [w - s, h], [0, h]]))
      case 'hexagon': return only(polygon([[s, 0], [w - s, 0], [w, b], [w - s, h], [s, h], [0, b]]))
      case 'cylinder': {
        const r = Math.min(lid(h / scale) * scale, h / 2)
        return {
          outline: [
            command('M', 0, r), command('C', 0, r - K * r, a - K * a, 0, a, 0), command('C', a + K * a, 0, w, r - K * r, w, r),
            command('L', w, h - r), command('C', w, h - r + K * r, a + K * a, h, a, h),
            command('C', a - K * a, h, 0, h - r + K * r, 0, h - r), command('Z'),
          ],
          detail: [
            command('M', 0, r), command('C', 0, r + K * r, a - K * a, 2 * r, a, 2 * r),
            command('C', a + K * a, 2 * r, w, r + K * r, w, r),
          ],
        }
      }
      case 'queue': {
        const r = Math.min(lid(w / scale) * scale, w / 2)
        return {
          outline: [
            command('M', r, 0), command('L', w - r, 0), command('C', w - r + K * r, 0, w, b - K * b, w, b),
            command('C', w, b + K * b, w - r + K * r, h, w - r, h), command('L', r, h),
            command('C', r - K * r, h, 0, b + K * b, 0, b), command('C', 0, b - K * b, r - K * r, 0, r, 0), command('Z'),
          ],
          detail: [
            command('M', w - r, 0), command('C', w - r - K * r, 0, w - 2 * r, b - K * b, w - 2 * r, b),
            command('C', w - 2 * r, b + K * b, w - r - K * r, h, w - r, h),
          ],
        }
      }
      case 'cloud': {
        const at = (op: string, ...v: number[]) => command(op, ...v.map((x, i) => x * (i % 2 === 0 ? w : h)))
        return only([
          at('M', 0.24, 1), at('C', 0.09, 1, 0, 0.87, 0, 0.7), at('C', 0, 0.53, 0.09, 0.4, 0.2, 0.4), at('C', 0.2, 0.17, 0.33, 0, 0.5, 0),
          at('C', 0.65, 0, 0.77, 0.11, 0.81, 0.29), at('C', 0.92, 0.31, 1, 0.45, 1, 0.64), at('C', 1, 0.85, 0.9, 1, 0.76, 1), command('Z'),
        ])
      }
    }
  },

  /** Whether arrows stop at the outline instead of at the box. */
  hasOwnBorder(look: ElementLook): boolean {
    switch (look) {
      case 'sticky': case 'text': case 'rectangle': case 'cylinder': case 'queue': return false
      default: return true
    }
  },

  /** Whether a point is inside the outline of a `w` × `h` box, measured from its center. */
  contains(look: ElementLook, x: number, y: number, w: number, h: number): boolean {
    const a = w / 2
    const b = h / 2
    const ax = Math.abs(x)
    const ay = Math.abs(y)
    if (!(ax <= a && ay <= b && a > 0 && b > 0)) return false
    switch (look) {
      case 'sticky': case 'text': case 'rectangle': case 'cylinder': case 'queue': return true
      case 'pill': {
        const r = Math.min(a, b)
        const dx = Math.max(0, ax - (a - r))
        const dy = Math.max(0, ay - (b - r))
        return dx * dx + dy * dy <= r * r
      }
      case 'ellipse': return (x / a) * (x / a) + (y / b) * (y / b) <= 1
      case 'diamond': return ax / a + ay / b <= 1
      case 'hexagon': return ax <= a - slant(w, h) * (ay / b)
      case 'parallelogram': {
        // The top side starts `slant` further right than the bottom one.
        const shift = (slant(w, h) * (b - y)) / h
        return x >= -a + shift && x <= a - (slant(w, h) - shift)
      }
      case 'cloud': {
        const u = ax / a
        const v = ay / b
        return u * u * u + v * v * v <= 1
      }
    }
  },
}

/**
 * An entry of the catalogue: a look with an icon and a starting width. `id` is what plans call `element`; a card stores
 * only the look and the icon.
 */
export interface ElementPreset {
  id: string
  /** Name shown by the apps (Spanish). */
  title: string
  group: string
  /** Null: the plain note. */
  look: ElementLook | null
  icon: string | null
  width: number
  keywords: string
}

export const ElementPreset = {
  all: GENERATED_ELEMENTS as readonly ElementPreset[],
  groups: GENERATED_ELEMENT_GROUPS as readonly { id: string; title: string }[],

  named(raw: string): ElementPreset | null {
    const id = raw.trim().toLowerCase()
    return GENERATED_ELEMENTS.find((e) => e.id === id) ?? null
  },

  /** `named`, or an `invalid` error that lists the elements. */
  required(raw: string): ElementPreset {
    const preset = ElementPreset.named(raw)
    if (!preset) throw LienzoError.invalid(`unknown element '${raw}'`, GENERATED_ELEMENTS.map((e) => e.id).join(', '))
    return preset
  },

  /** Elements whose name, id or keywords contain every word of `query` (case and accents ignored). */
  search(query: string): ElementPreset[] {
    const folded = (s: string) => s.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()
    const words = folded(query).split(/\s+/).filter((w) => w.length > 0)
    return GENERATED_ELEMENTS.filter((e) => {
      const text = folded(`${e.title} ${e.id} ${e.keywords}`)
      return words.every((w) => text.includes(w))
    })
  },

  /** Content of a new card of this element. */
  content(e: ElementPreset, text: string): ItemContent {
    const c: ItemContent = { text }
    if (e.look != null) c.look = e.look
    if (e.icon != null) c.icon = e.icon
    return c
  },
}

/** The look of a note; null for a plain note, for the other cards and for a look this version does not know. */
export function itemLook(item: Item | null | undefined): ElementLook | null {
  return item?.kind === 'note' ? elementLookFrom(item.content.look) : null
}
