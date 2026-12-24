// Block-level markdown for note cards (port of App/Shared/Cards/MarkdownParser.swift): headings, paragraphs
// (line breaks kept), bullet / numbered lists, checklists, quotes, fenced code and rules; inline bold, italic,
// strikethrough, code, links, `[[wiki links]]` and bare URLs.
import { MarkdownText } from '../core/markdownText'

export type BlockKind =
  | { type: 'heading'; level: number }
  | { type: 'paragraph' }
  | { type: 'bullet'; indent: number }
  | { type: 'ordered'; indent: number; number: string }
  | { type: 'task'; indent: number; checked: boolean }
  | { type: 'quote' }
  | { type: 'code' }
  | { type: 'rule' }
  | { type: 'spacer' }

export interface MarkdownBlock {
  /** Index of the first source line (unique per note; used for checklist toggling). */
  line: number
  kind: BlockKind
  /** Raw markdown of the block's text (inline syntax not yet interpreted). */
  text: string
}

const trimSpaces = (s: string) => s.replace(/^[ \t]+|[ \t]+$/g, '')

function indentLevel(line: string): number {
  let spaces = 0
  for (const c of line) {
    if (c === ' ') spaces += 1
    else if (c === '\t') spaces += 2
    else break
  }
  return Math.floor(spaces / 2)
}

function listItem(line: string, index: number): MarkdownBlock | null {
  const indent = indentLevel(line)
  const body = line.replace(/^[ \t]+/, '')
  if (body.length === 0) return null
  const first = body[0]
  if (first === '-' || first === '*' || first === '+') {
    if (body[1] !== ' ') return null
    const content = body.slice(2)
    if (content.length >= 3 && content[0] === '[' && content[2] === ']') {
      const mark = content[1]
      if (mark === ' ' || mark === 'x' || mark === 'X') {
        const after = content.slice(3)
        if (after.length === 0 || after[0] === ' ') {
          return { line: index, kind: { type: 'task', indent, checked: mark !== ' ' }, text: after.replace(/^ +/, '') }
        }
      }
    }
    return { line: index, kind: { type: 'bullet', indent }, text: content }
  }
  const digits = /^\p{N}+/u.exec(body)?.[0]
  if (digits) {
    const rest = body.slice(digits.length)
    if ([...digits].length > 9 || (rest[0] !== '.' && rest[0] !== ')') || rest[1] !== ' ') return null
    return { line: index, kind: { type: 'ordered', indent, number: `${digits}.` }, text: rest.slice(2) }
  }
  return null
}

function heading(trimmed: string, index: number): MarkdownBlock | null {
  const hashes = /^#+/.exec(trimmed)?.[0]
  if (!hashes || hashes.length > 6) return null
  const rest = trimmed.slice(hashes.length)
  if (rest[0] !== ' ') return null
  return { line: index, kind: { type: 'heading', level: hashes.length }, text: trimSpaces(rest) }
}

function rule(trimmed: string, index: number): MarkdownBlock | null {
  const compact = trimmed.replaceAll(' ', '')
  if (compact.length < 3) return null
  const c = compact[0]
  if (c !== '-' && c !== '*' && c !== '_') return null
  for (const ch of compact) if (ch !== c) return null
  return { line: index, kind: { type: 'rule' }, text: '' }
}

export function parseMarkdown(text: string): MarkdownBlock[] {
  const lines = text.replaceAll('\r\n', '\n').split('\n')
  const blocks: MarkdownBlock[] = []
  const append = (b: MarkdownBlock) => {
    if (b.kind.type === 'spacer' && (blocks.length === 0 || blocks[blocks.length - 1].kind.type === 'spacer')) return
    blocks.push(b)
  }
  let index = 0
  while (index < lines.length) {
    const line = lines[index]
    const trimmed = trimSpaces(line)
    if (trimmed.startsWith('```')) {
      const code: string[] = []
      const start = index
      index += 1
      while (index < lines.length && !trimSpaces(lines[index]).startsWith('```')) {
        code.push(lines[index])
        index += 1
      }
      index += 1 // closing fence (or end of text)
      append({ line: start, kind: { type: 'code' }, text: code.join('\n') })
      continue
    }
    if (trimmed.length === 0) {
      append({ line: index, kind: { type: 'spacer' }, text: '' })
      index += 1
      continue
    }
    const single = listItem(line, index) ?? heading(trimmed, index) ?? rule(trimmed, index)
    if (single) {
      append(single)
      index += 1
      continue
    }
    if (trimmed.startsWith('>')) {
      const quote: string[] = []
      const start = index
      while (index < lines.length) {
        const t = trimSpaces(lines[index])
        if (!t.startsWith('>')) break
        quote.push(trimSpaces(t.slice(1)))
        index += 1
      }
      append({ line: start, kind: { type: 'quote' }, text: quote.join('\n') })
      continue
    }
    // Paragraph: consecutive plain lines, line breaks preserved.
    const paragraph: string[] = []
    const start = index
    while (index < lines.length) {
      const l = lines[index]
      const t = trimSpaces(l)
      if (t.length === 0 || t.startsWith('```') || t.startsWith('>')) break
      if (paragraph.length > 0 && (listItem(l, index) || heading(t, index) || rule(t, index))) break
      paragraph.push(l)
      index += 1
    }
    append({ line: start, kind: { type: 'paragraph' }, text: paragraph.join('\n') })
  }
  if (blocks.length && blocks[blocks.length - 1].kind.type === 'spacer') blocks.pop()
  return blocks
}

/** Toggles the checkbox of a checklist line (`- [ ]` ⇄ `- [x]`); null if it is not a task line. */
export function toggleTask(line: string): string | null {
  const block = listItem(line, 0)
  if (!block || block.kind.type !== 'task') return null
  const open = line.indexOf('[')
  if (open < 0) return null
  return line.slice(0, open + 1) + (block.kind.checked ? ' ' : 'x') + line.slice(open + 2)
}

// MARK: - Inline

/** Longest inline span (link, emphasis) looked for: keeps parsing linear on hostile or huge notes. */
const MAX_SPAN = 2000
/** Blocks longer than this are shown as plain text. */
export const MAX_INLINE_LENGTH = 20_000

export type Inline =
  | { type: 'text'; text: string }
  | { type: 'strong' | 'em' | 'del'; children: Inline[] }
  | { type: 'code'; text: string }
  | { type: 'link'; href: string; children: Inline[] }
  /** `[[Board]]`, `[[Board#Card]]`, `[[Board|alias]]`: `target` is `Board` or `Board#Card`. */
  | { type: 'wiki'; target: string; text: string }

const BARE_URL = /(?:https?:\/\/|www\.)[^\s<>"'`]+/giu
const TRAILING_PUNCT = /[.,;:!?)\]}'"»]+$/u

function pushText(out: Inline[], text: string) {
  if (!text) return
  // Bare web URLs are linked too.
  let last = 0
  for (const m of text.matchAll(BARE_URL)) {
    let url = m[0]
    const trail = TRAILING_PUNCT.exec(url)
    if (trail) {
      // Keep a closing parenthesis that balances one inside the URL (Wikipedia-style links).
      let cut = trail[0]
      if (cut.startsWith(')') && url.slice(0, -cut.length).includes('(')) cut = cut.slice(1)
      url = url.slice(0, url.length - cut.length)
    }
    if (!url || /^www\.$/i.test(url)) continue
    const start = m.index!
    if (start > last) out.push({ type: 'text', text: text.slice(last, start) })
    out.push({ type: 'link', href: /^www\./i.test(url) ? `http://${url}` : url, children: [{ type: 'text', text: url }] })
    last = start + url.length
  }
  if (last < text.length) out.push({ type: 'text', text: text.slice(last) })
}

function isWordChar(c: string | undefined): boolean {
  return c != null && /[\p{L}\p{N}]/u.test(c)
}

/** Parses inline markdown (no wiki links: they are cut out before). */
function parseSpans(src: string): Inline[] {
  const out: Inline[] = []
  let buf = ''
  let i = 0
  const flush = () => {
    pushText(out, buf)
    buf = ''
  }
  while (i < src.length) {
    const c = src[i]
    if (c === '\\' && i + 1 < src.length && /[\\`*_{}[\]()#+\-.!~|<>]/.test(src[i + 1])) {
      buf += src[i + 1]
      i += 2
      continue
    }
    if (c === '`') {
      const ticks = /^`+/.exec(src.slice(i))![0]
      const close = src.indexOf(ticks, i + ticks.length)
      if (close > 0) {
        flush()
        out.push({ type: 'code', text: src.slice(i + ticks.length, close) })
        i = close + ticks.length
        continue
      }
    }
    if (c === '[') {
      const m = /^\[((?:\\.|[^\]\\])*)\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)/.exec(src.slice(i, i + MAX_SPAN))
      if (m) {
        flush()
        out.push({ type: 'link', href: m[2], children: parseSpans(m[1]) })
        i += m[0].length
        continue
      }
    }
    if (c === '<') {
      const m = /^<((?:https?:\/\/|mailto:)[^>\s]+)>/.exec(src.slice(i, i + MAX_SPAN))
      if (m) {
        flush()
        out.push({ type: 'link', href: m[1], children: [{ type: 'text', text: m[1] }] })
        i += m[0].length
        continue
      }
    }
    if (c === '*' || c === '_' || c === '~') {
      const run = new RegExp(`^\\${c}+`).exec(src.slice(i, i + 8))![0]
      const n = c === '~' ? (run.length >= 2 ? 2 : 0) : Math.min(run.length, 2)
      const before = src[i - 1]
      const after = src[i + n]
      // Opening delimiter: followed by non-space; `_` must not be inside a word (snake_case stays literal).
      const canOpen = n > 0 && after != null && !/\s/.test(after) && !(c === '_' && isWordChar(before))
      if (canOpen) {
        const delim = c.repeat(n)
        let search = i + n
        let close = -1
        const limit = Math.min(src.length, i + MAX_SPAN)
        while (search < limit) {
          const at = src.indexOf(delim, search)
          if (at < 0 || at >= limit) break
          const prev = src[at - 1]
          const next = src[at + n]
          if (prev !== '\\' && !/\s/.test(prev) && !(c === '_' && isWordChar(next)) && !(n === 1 && (next === c || prev === c))) {
            close = at
            break
          }
          search = at + 1
        }
        if (close > i + n - 1 && close >= i + n) {
          flush()
          const children = parseSpans(src.slice(i + n, close))
          out.push({ type: c === '~' ? 'del' : n === 2 ? 'strong' : 'em', children })
          i = close + n
          continue
        }
      }
      buf += run.slice(0, Math.max(1, n))
      i += Math.max(1, n)
      continue
    }
    buf += c
    i += 1
  }
  flush()
  return out
}

const inlineCache = new Map<string, Inline[]>()

/** Renders inline markdown; wiki links become `wiki` nodes. */
export function parseInline(source: string): Inline[] {
  if (source.length > MAX_INLINE_LENGTH) return [{ type: 'text', text: source }]
  const hit = inlineCache.get(source)
  if (hit) return hit
  const out: Inline[] = []
  let cursor = 0
  for (const link of MarkdownText.wikiLinks(source)) {
    if (link.start > cursor) out.push(...parseSpans(source.slice(cursor, link.start)))
    const target = link.card != null ? `${link.board}#${link.card}` : link.board
    const text = link.alias ?? (link.card != null ? `${link.board} › ${link.card}` : link.board)
    out.push({ type: 'wiki', target, text })
    cursor = link.end
  }
  if (cursor < source.length) out.push(...parseSpans(source.slice(cursor)))
  if (inlineCache.size > 4000) inlineCache.clear()
  inlineCache.set(source, out)
  return out
}

const blockCache = new Map<string, MarkdownBlock[]>()

export function cachedBlocks(text: string): MarkdownBlock[] {
  let hit = blockCache.get(text)
  if (!hit) {
    hit = parseMarkdown(text)
    if (blockCache.size > 2000) blockCache.clear()
    blockCache.set(text, hit)
  }
  return hit
}
