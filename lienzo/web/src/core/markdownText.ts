// Port of LienzoCore `MarkdownText` (`MarkdownText.kt`).
import {
  UNICODE_D, UNICODE_S, UNICODE_W, containsLineBreak, graphemeCount, graphemePrefix, isUnicodeWhitespace, splitLines,
  trimSwiftWhitespace,
} from './swiftText'

/** A `[[Board]]`, `[[Board#Card]]` or `[[Board|alias]]` link in note text. `start`/`end` are UTF-16 offsets. */
export interface WikiLink {
  board: string
  card: string | null
  alias: string | null
  start: number
  end: number
}

/** A `lienzo://b/<board>[#<item>]` deep link found in text. */
export interface DeepLinkRef {
  boardId: string
  itemId: string | null
}

const deepLinkRegex = /lienzo:\/\/b\/([a-z0-9]+)(?:#([a-z0-9]+))?/gi

const S = `[${UNICODE_S}]`
const D = `[${UNICODE_D}]`
const NOT_W = `[^${UNICODE_W}]`

const leadingMarkers = new RegExp(`^(?:#{1,6}${S}+|>${S}*|[-*+]${S}+(?:\\[[ xX]\\]${S}+)?|${D}+[.)]${S}+|\\[[ xX]\\]${S}+)+`, 'u')

const inlineRules: ReadonlyArray<readonly [RegExp, string]> = [
  // Images ![alt](url) -> alt, links [text](url) -> text, wiki [[a|b]] -> b, [[a]] -> a.
  [/!\[([^\]]*)\]\([^)]*\)/gu, '$1'],
  [/\[([^\]]+)\]\([^)]*\)/gu, '$1'],
  [/\[\[([^\]|]+)\|([^\]]+)\]\]/gu, '$2'],
  [/\[\[([^\]]+)\]\]/gu, '$1'],
  // Emphasis / code / strikethrough markers.
  [/(\*\*|__|~~|`)/gu, ''],
  [new RegExp(`(^|${NOT_W})[*_]([^*_]+)[*_](?=$|${NOT_W})`, 'gu'), '$1$2'],
]

const INLINE_MARKERS = /[[*_`~!]/

function expand(m: RegExpExecArray, template: string): string {
  let out = ''
  let i = 0
  while (i < template.length) {
    const c = template[i]
    if (c === '\\' && i + 1 < template.length) {
      out += template[i + 1]
      i += 2
      continue
    }
    if (c === '$' && i + 1 < template.length && template[i + 1] >= '0' && template[i + 1] <= '9') {
      const g = template.charCodeAt(i + 1) - 0x30
      if (g < m.length) out += m[g] ?? ''
      i += 2
      continue
    }
    out += c
    i++
  }
  return out
}

/** Plain-text helpers over the Markdown subset used in notes (port of LienzoCore's `MarkdownText`). */
export const MarkdownText = {
  /** Wiki links in order of appearance. Links spanning lines and empty targets are skipped. */
  wikiLinks(text: string): WikiLink[] {
    const result: WikiLink[] = []
    let searchStart = 0
    for (;;) {
      const open = text.indexOf('[[', searchStart)
      if (open < 0) break
      const close = text.indexOf(']]', open + 2)
      if (close < 0) break
      let inner = text.substring(open + 2, close)
      // A nested "[[" means the first opener was unterminated: restart from the inner one.
      const nested = inner.indexOf('[[')
      if (nested >= 0) {
        searchStart = open + 2 + nested
        continue
      }
      searchStart = close + 2
      if (containsLineBreak(inner)) continue
      let alias: string | null = null
      const bar = inner.indexOf('|')
      if (bar >= 0) {
        alias = trimSwiftWhitespace(inner.substring(bar + 1))
        inner = inner.substring(0, bar)
      }
      let board = inner
      let card: string | null = null
      const hash = inner.indexOf('#')
      if (hash >= 0) {
        board = inner.substring(0, hash)
        card = trimSwiftWhitespace(inner.substring(hash + 1)) || null
      }
      board = trimSwiftWhitespace(board)
      if (board.length === 0) continue
      result.push({ board, card, alias: alias || null, start: open, end: close + 2 })
    }
    return result
  },

  /** Deep links in order of appearance. */
  deepLinks(text: string): DeepLinkRef[] {
    if (!text.includes('lienzo://')) return []
    const r: DeepLinkRef[] = []
    for (const m of text.matchAll(deepLinkRegex)) r.push({ boardId: m[1], itemId: m[2] ?? null })
    return r
  },

  /** First non-empty line with Markdown markers stripped, truncated to `maxLength` (with "…"). */
  firstLineTitle(text: string, maxLength = 80): string | null {
    for (const raw of splitLines(text, true)) {
      const s = MarkdownText.strip(raw)
      if (s.length > 0) {
        if (graphemeCount(s) > maxLength) return graphemePrefix(s, maxLength - 1) + '…'
        return s
      }
    }
    return null
  },

  /** Removes Markdown markers from one line (headings, quotes, bullets, checkboxes, emphasis, links). */
  strip(line: string): string {
    let s = trimSwiftWhitespace(line)
    if (s.length === 0) return s
    s = s.replace(leadingMarkers, '')
    if (!INLINE_MARKERS.test(s)) return trimSwiftWhitespace(s)
    for (const [re, template] of inlineRules) s = MarkdownText.replaceTemplate(re, s, template)
    return trimSwiftWhitespace(s)
  },

  /** NSRegularExpression-style template replacement (`$n` of a group that did not match = ""). `re` must be global. */
  replaceTemplate(re: RegExp, s: string, template: string): string {
    let out = ''
    let last = 0
    re.lastIndex = 0
    for (;;) {
      const m = re.exec(s)
      if (!m) break
      out += s.substring(last, m.index) + expand(m, template)
      last = m.index + m[0].length
      if (m[0].length === 0) {
        // Step over an empty match by one code point (as the JVM matcher does).
        const cp = s.codePointAt(re.lastIndex)
        re.lastIndex += cp !== undefined && cp > 0xffff ? 2 : 1
        if (re.lastIndex > s.length) break
      }
    }
    return out + s.substring(last)
  },

  /** Whitespace collapsed to single spaces, truncated to `maxLength` (with "…"). */
  snippet(text: string, maxLength = 120): string {
    const words: string[] = []
    let start = -1
    for (let i = 0; i < text.length; i++) {
      if (isUnicodeWhitespace(text.charCodeAt(i))) {
        if (start >= 0) { words.push(text.substring(start, i)); start = -1 }
      } else if (start < 0) start = i
    }
    if (start >= 0) words.push(text.substring(start))
    const collapsed = words.join(' ')
    if (graphemeCount(collapsed) <= maxLength) return collapsed
    return graphemePrefix(collapsed, maxLength - 1) + '…'
  },
}
