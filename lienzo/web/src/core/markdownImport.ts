// Port of LienzoCore `MarkdownOutline` (the pure part of `MarkdownImport.kt`).
import type { JsonObject } from './json'
import { MarkdownText } from './markdownText'
import { INT_MAX, UNICODE_D, UNICODE_S, splitLines, trimSwiftWhitespace, trimSwiftWhitespaceAndNewlines } from './swiftText'

/**
 * `mindmap`: headings and bullets become connected notes laid out as a tree.
 * `notes`: each section (heading + body, or paragraph before the first heading) becomes a note in a grid.
 */
export type MarkdownImportMode = 'mindmap' | 'notes'
export function markdownImportModeFrom(raw: string | null | undefined): MarkdownImportMode | null {
  return raw === 'mindmap' || raw === 'notes' ? raw : null
}

/** A heading or bullet of a Markdown outline, with the non-structural lines under it. */
export interface OutlineNode {
  text: string
  body: string[]
  isHeading: boolean
  children: OutlineNode[]
}

export function outlineNoteText(node: OutlineNode): string {
  return node.body.length === 0 ? node.text : `${node.text}\n\n${node.body.join('\n')}`
}

export interface MarkdownImportResult {
  boardId: string
  createdBoard: boolean
  itemIds: string[]
  connectionIds: string[]
}

export function markdownImportResultToJson(r: MarkdownImportResult): JsonObject {
  return { boardId: r.boardId, createdBoard: r.createdBoard, itemIds: [...r.itemIds], connectionIds: [...r.connectionIds] }
}

const S = `[${UNICODE_S}]`
const headingRe = new RegExp(`^#{1,6}${S}+`, 'u')
const closingHashes = new RegExp(`${S}+#+$`, 'u')
// `.` and `$` as the JVM reads them without MULTILINE/DOTALL (a line never holds `\n` or `\r` here, but may hold
// U+0085 / U+2028 / U+2029, which `.` does not cross).
const bulletRe = new RegExp(`^([ \\t]*)(?:[-*+]|[${UNICODE_D}]+[.)])${S}+([^\\n\\r\\u0085\\u2028\\u2029]*)(?:[\\n\\r\\u0085\\u2028\\u2029])?$`, 'u')

interface Flat { text: string; level: number; isHeading: boolean; body: string[] }

/** Markdown structure for imports (port of `MarkdownOutline`). */
export const MarkdownOutline = {
  /** Text of the first `# ` heading (markers stripped). */
  title(markdown: string): string | null {
    for (const line of splitLines(markdown, true)) {
      const t = trimSwiftWhitespace(line)
      if (t.startsWith('# ')) return MarkdownText.strip(t.substring(2))
    }
    return null
  },

  /** Forest of headings and bullets (bullets nest under the current heading by indentation). */
  parse(markdown: string): OutlineNode[] {
    const flat: Flat[] = []
    let inFence = false
    let headingLevel = 0
    const preamble: string[] = []
    const attach = (line: string) => {
      if (flat.length === 0) preamble.push(line)
      else flat[flat.length - 1].body.push(line)
    }
    for (const line of splitLines(markdown, false)) {
      const trimmed = trimSwiftWhitespace(line)
      if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
        inFence = !inFence
        attach(line)
        continue
      }
      if (inFence) { attach(line); continue }
      if (trimmed.length === 0) continue
      const hm = headingRe.exec(trimmed)
      if (hm) {
        let level = 0
        for (const c of hm[0]) if (c === '#') level++
        const text = trimSwiftWhitespace(trimmed.substring(hm[0].length)).replace(closingHashes, '')
        headingLevel = level
        flat.push({ text, level, isHeading: true, body: [] })
        continue
      }
      const bm = bulletRe.exec(line)
      if (bm) {
        let indent = 0
        for (const c of bm[1]) indent += c === '\t' ? 4 : 1
        let text = trimSwiftWhitespace(bm[2])
        if (text.startsWith('[ ] ') || text.startsWith('[x] ') || text.startsWith('[X] ')) text = `- ${text}`
        flat.push({ text, level: 6 + headingLevel + 1 + Math.trunc(indent / 2), isHeading: false, body: [] })
        continue
      }
      attach(trimmed)
    }
    if (preamble.length > 0) {
      // Text before the first heading/bullet is its own root and never takes children.
      flat.unshift({ text: preamble.join('\n'), level: INT_MAX, isHeading: false, body: [] })
    }
    // Build the forest with a level stack.
    const roots: OutlineNode[] = []
    const stack: Array<[number, OutlineNode]> = []
    for (const f of flat) {
      while (stack.length > 0 && stack[stack.length - 1][0] >= f.level) stack.pop()
      const node: OutlineNode = { text: f.text, body: [...f.body], isHeading: f.isHeading, children: [] }
      if (stack.length === 0) roots.push(node)
      else stack[stack.length - 1][1].children.push(node)
      stack.push([f.level, node])
    }
    return roots
  },

  /** Sections: each heading with its body; before the first heading, paragraphs split on blank lines. */
  sections(markdown: string): string[] {
    const result: string[] = []
    let current: string[] = []
    let inFence = false
    let sawHeading = false
    const flush = () => {
      const text = trimSwiftWhitespaceAndNewlines(current.join('\n'))
      if (text.length > 0) result.push(text)
      current = []
    }
    for (const line of splitLines(markdown, false)) {
      const t = trimSwiftWhitespace(line)
      if (t.startsWith('```') || t.startsWith('~~~')) inFence = !inFence
      if (!inFence && headingRe.test(t)) {
        flush()
        sawHeading = true
      } else if (!inFence && !sawHeading && t.length === 0) {
        flush()
        continue
      }
      current.push(line)
    }
    flush()
    return result
  },
}
