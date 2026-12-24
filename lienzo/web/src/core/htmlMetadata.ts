// Port of LienzoCore `HTMLMetadata.swift` (`HtmlMetadata.kt`).
//
// Link previews read a few things out of HTML pages: meta tags, the title, the first <h1>, <link> icons, a meta
// refresh and the first large image of the article. The scanner is small and fully specified (docs/CORE_API.md § 15)
// so every platform gives identical results; it is not an HTML parser.
import type { JsonObject } from './json'
import { jsonObject } from './json'
import { URLTools } from './links'
import {
  INT_MAX, isSwiftNewline, isSwiftWhitespace, swiftLowercase, trimSwiftWhitespace, trimSwiftWhitespaceAndNewlines, trimWhere,
} from './swiftText'

/**
 * Swift's `split(separator:maxSplits:omittingEmptySubsequences: true)`: empty pieces are dropped and do not count
 * towards `maxSplits`; the rest of the string after the last split is one piece. `isSeparator` gets one UTF-16 unit.
 */
export function swiftSplit(s: string, isSeparator: (c: string) => boolean, maxSplits: number = INT_MAX): string[] {
  const result: string[] = []
  let start = 0
  let i = 0
  while (i < s.length) {
    if (isSeparator(s[i])) {
      let appended = false
      if (start !== i) {
        result.push(s.substring(start, i))
        appended = true
      }
      i++
      start = i
      if (appended && result.length === maxSplits) break
      continue
    }
    i++
  }
  if (start !== s.length) result.push(s.substring(start))
  return result
}

const NAMED_ENTITIES: { readonly [name: string]: string } = {
  amp: '&', lt: '<', gt: '>', quot: '"', apos: '\'', nbsp: '\u00A0', ensp: '\u2002', emsp: '\u2003',
  thinsp: '\u2009', zwnj: '\u200C', zwj: '\u200D', shy: '\u00AD', ndash: '–', mdash: '—', hellip: '…', laquo: '«',
  raquo: '»', lsaquo: '‹', rsaquo: '›', lsquo: '‘', rsquo: '’', sbquo: '‚', ldquo: '“', rdquo: '”', bdquo: '„',
  bull: '•', middot: '·', copy: '©', reg: '®', trade: '™', deg: '°', plusmn: '±', times: '×', divide: '÷', euro: '€',
  pound: '£', yen: '¥', cent: '¢', sect: '§', para: '¶', iexcl: '¡', iquest: '¿', ordf: 'ª', ordm: 'º', sup1: '¹',
  sup2: '²', sup3: '³', frac12: '½', frac14: '¼', frac34: '¾', micro: 'µ', dagger: '†', Dagger: '‡', permil: '‰',
  prime: '′', Prime: '″', Agrave: 'À', Aacute: 'Á', Acirc: 'Â', Atilde: 'Ã', Auml: 'Ä', Aring: 'Å', AElig: 'Æ',
  Ccedil: 'Ç', Egrave: 'È', Eacute: 'É', Ecirc: 'Ê', Euml: 'Ë', Igrave: 'Ì', Iacute: 'Í', Icirc: 'Î', Iuml: 'Ï',
  ETH: 'Ð', Ntilde: 'Ñ', Ograve: 'Ò', Oacute: 'Ó', Ocirc: 'Ô', Otilde: 'Õ', Ouml: 'Ö', Oslash: 'Ø', Ugrave: 'Ù',
  Uacute: 'Ú', Ucirc: 'Û', Uuml: 'Ü', Yacute: 'Ý', THORN: 'Þ', szlig: 'ß', agrave: 'à', aacute: 'á', acirc: 'â',
  atilde: 'ã', auml: 'ä', aring: 'å', aelig: 'æ', ccedil: 'ç', egrave: 'è', eacute: 'é', ecirc: 'ê', euml: 'ë',
  igrave: 'ì', iacute: 'í', icirc: 'î', iuml: 'ï', eth: 'ð', ntilde: 'ñ', ograve: 'ò', oacute: 'ó', ocirc: 'ô',
  otilde: 'õ', ouml: 'ö', oslash: 'ø', ugrave: 'ù', uacute: 'ú', ucirc: 'û', uuml: 'ü', yacute: 'ý', thorn: 'þ',
  yuml: 'ÿ', OElig: 'Œ', oelig: 'œ', Scaron: 'Š', scaron: 'š', Yuml: 'Ÿ',
}

/** Numeric references 128…159 mean their windows-1252 character (as in browsers). */
const C1_REMAP: { readonly [code: number]: number } = {
  0x80: 0x20ac, 0x82: 0x201a, 0x83: 0x0192, 0x84: 0x201e, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021,
  0x88: 0x02c6, 0x89: 0x2030, 0x8a: 0x0160, 0x8b: 0x2039, 0x8c: 0x0152, 0x8e: 0x017d, 0x91: 0x2018,
  0x92: 0x2019, 0x93: 0x201c, 0x94: 0x201d, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02dc,
  0x99: 0x2122, 0x9a: 0x0161, 0x9b: 0x203a, 0x9c: 0x0153, 0x9e: 0x017e, 0x9f: 0x0178,
}

const HEX_ONLY = /^[0-9a-fA-F]+$/
const DEC_ONLY = /^[0-9]+$/

/** Whitespace and entity rules shared by every text value a link preview stores (port of `HTMLText`). */
export const HtmlText = {
  /**
   * Whitespace for collapsing: ASCII whitespace (space, \t, \n, \v, \f, \r), U+0085, U+00A0, U+1680,
   * U+2000…U+200A, U+2028, U+2029, U+202F, U+205F, U+3000.
   */
  isSpace(cp: number): boolean {
    return (cp >= 0x09 && cp <= 0x0d) || cp === 0x20 || cp === 0x85 || cp === 0xa0 || cp === 0x1680 ||
      (cp >= 0x2000 && cp <= 0x200a) || cp === 0x2028 || cp === 0x2029 || cp === 0x202f || cp === 0x205f || cp === 0x3000
  },

  /** Collapses runs of whitespace to one space and trims both ends. */
  collapse(s: string): string {
    let out = ''
    let pendingSpace = false
    // Every space is in the BMP: UTF-16 units are enough.
    let runStart = -1
    for (let i = 0; i < s.length; i++) {
      if (HtmlText.isSpace(s.charCodeAt(i))) {
        if (runStart >= 0) { out += s.substring(runStart, i); runStart = -1 }
        pendingSpace = out.length > 0
      } else if (runStart < 0) {
        if (pendingSpace) { out += ' '; pendingSpace = false }
        runStart = i
      }
    }
    if (runStart >= 0) out += s.substring(runStart)
    return out
  },

  /** Collapsed text cut to `max` Unicode scalars (the last one replaced by `…` when cut); null when empty. */
  clean(s: string | null | undefined, max: number): string | null {
    if (s == null) return null
    const c = HtmlText.collapse(s)
    if (c.length === 0) return null
    if (c.length <= max) return c // UTF-16 units ≥ scalars
    // Offset after `max - 1` scalars, or -1 when the text has at most `max`.
    let count = 0
    let end = -1
    let i = 0
    while (i < c.length) {
      if (count === max - 1) end = i
      const cp = c.codePointAt(i)!
      i += cp > 0xffff ? 2 : 1
      count++
    }
    if (count <= max) return c
    if (end < 0) end = 0
    while (end > 0 && HtmlText.isSpace(c.charCodeAt(end - 1))) end--
    return c.substring(0, end) + '…'
  },

  /** Named entities decoded by `decodeEntities` (case-sensitive; a `;` is required). */
  namedEntities: NAMED_ENTITIES,

  /**
   * Decodes `&name;` (see `namedEntities`), `&#ddd;` and `&#xhh;`. The `;` must be within the first 12 characters
   * starting at `&`. Unknown names, code points 0, above U+10FFFF or surrogates stay literal.
   */
  decodeEntities(s: string): string {
    if (!s.includes('&')) return s
    let out = ''
    let i = 0
    while (i < s.length) {
      if (s[i] === '&') {
        const window = Math.min(s.length, i + 12)
        const found = s.indexOf(';', i)
        if (found >= i && found < window) {
          const name = s.substring(i + 1, found)
          if (Object.prototype.hasOwnProperty.call(NAMED_ENTITIES, name)) {
            out += NAMED_ENTITIES[name]
            i = found + 1
            continue
          }
          if (name.startsWith('#')) {
            const num = name.substring(1)
            const isHex = num.startsWith('x') || num.startsWith('X')
            const digits = isHex ? num.substring(1) : num
            if (digits.length > 0 && (isHex ? HEX_ONLY : DEC_ONLY).test(digits)) {
              // UInt32: values past 2^32 - 1 do not parse (at most 10 digits fit the window: exact as a number).
              let code = parseInt(digits, isHex ? 16 : 10)
              if (code <= 0xffffffff) {
                code = C1_REMAP[code] ?? code
                if (code !== 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff)) {
                  out += String.fromCodePoint(code)
                  i = found + 1
                  continue
                }
              }
            }
          }
        }
      }
      out += s[i]
      i++
    }
    return out
  },
}

/** Start or end tag; attribute names lowercased, values entity-decoded, first occurrence wins. */
export interface HtmlTagToken {
  type: 'tag'
  name: string
  attrs: Map<string, string>
  isEnd: boolean
}

/** Text between tags (entity-decoded), and the whole content of `<title>` / `<textarea>`. */
export interface HtmlTextToken {
  type: 'text'
  text: string
}

export type HtmlToken = HtmlTagToken | HtmlTextToken

const LT = 0x3c
const GT = 0x3e
const SLASH = 0x2f
const EQ = 0x3d

function isAsciiSpace(b: number): boolean {
  return b === 0x20 || b === 0x09 || b === 0x0a || b === 0x0c || b === 0x0d
}
function isAsciiLetter(b: number): boolean {
  return (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a)
}
function lowerAscii(s: string): string {
  return s.replace(/[A-Z]+/g, (m) => m.toLowerCase())
}

/**
 * Minimal HTML tokenizer (see `HtmlMetadata.parse`). Every delimiter is ASCII, so scanning the UTF-16 units of
 * the string gives the same tokens as scanning its UTF-8 bytes.
 */
export const HtmlScanner = {
  isAsciiSpace,

  /** Index of `needle` (ASCII, lowercase, matched case-insensitively for A–Z) at or after `from`, or -1. */
  find(needle: string, s: string, from: number): number {
    if (needle.length === 0 || s.length < needle.length) return -1
    const last = s.length - needle.length
    for (let i = from; i <= last; i++) {
      let k = 0
      while (k < needle.length) {
        let c = s.charCodeAt(i + k)
        if (c >= 0x41 && c <= 0x5a) c += 32
        if (c !== needle.charCodeAt(k)) break
        k++
      }
      if (k === needle.length) return i
    }
    return -1
  },

  /**
   * Calls `emit` for every token of `html`.
   * - `<!-- … -->` comments, `<!…>` and `<?…>` are skipped.
   * - `<` not followed by a letter (or `/` + letter) is text.
   * - Tag names: up to whitespace, `/` or `>`, lowercased. Attributes: name up to whitespace, `=`, `>` or `/`;
   *   value double- or single-quoted (to the matching quote) or unquoted (to whitespace or `>`).
   * - `<script>` and `<style>` content is skipped up to `</script` / `</style` (case-insensitive);
   *   `<title>` and `<textarea>` content is one text token up to its end tag.
   */
  scan(html: string, emit: (token: HtmlToken) => void): void {
    const n = html.length
    const at = (i: number) => html.charCodeAt(i)
    let i = 0
    while (i < n) {
      if (at(i) !== LT) {
        let j = html.indexOf('<', i)
        if (j < 0) j = n
        emit({ type: 'text', text: HtmlText.decodeEntities(html.substring(i, j)) })
        i = j
        continue
      }
      if (i + 3 < n && at(i + 1) === 0x21 && at(i + 2) === 0x2d && at(i + 3) === 0x2d) {
        const end = html.indexOf('-->', i + 4)
        i = end >= 0 ? end + 3 : n
        continue
      }
      if (i + 1 < n && (at(i + 1) === 0x21 || at(i + 1) === 0x3f)) {
        let j = i + 2
        while (j < n && at(j) !== GT) j++
        i = Math.min(n, j + 1)
        continue
      }
      let j = i + 1
      let isEnd = false
      if (j < n && at(j) === SLASH) { isEnd = true; j++ }
      if (!(j < n && isAsciiLetter(at(j)))) {
        emit({ type: 'text', text: '<' })
        i++
        continue
      }
      const nameStart = j
      while (j < n && !isAsciiSpace(at(j)) && at(j) !== SLASH && at(j) !== GT) j++
      const name = lowerAscii(html.substring(nameStart, j))
      const attrs = new Map<string, string>()
      while (j < n) {
        while (j < n && (isAsciiSpace(at(j)) || at(j) === SLASH)) j++
        if (j >= n) break
        if (at(j) === GT) { j++; break }
        const attrStart = j
        j++ // an attribute name has at least one character (even `=`)
        while (j < n && !isAsciiSpace(at(j)) && at(j) !== EQ && at(j) !== GT && at(j) !== SLASH) j++
        const attrName = lowerAscii(html.substring(attrStart, j))
        let k = j
        while (k < n && isAsciiSpace(at(k))) k++
        let value = ''
        if (k < n && at(k) === EQ) {
          k++
          while (k < n && isAsciiSpace(at(k))) k++
          if (k < n && (at(k) === 0x22 || at(k) === 0x27)) {
            const quote = at(k)
            const vs = k + 1
            let ve = vs
            while (ve < n && at(ve) !== quote) ve++
            value = html.substring(vs, ve)
            k = Math.min(n, ve + 1)
          } else {
            const vs = k
            while (k < n && !isAsciiSpace(at(k)) && at(k) !== GT) k++
            value = html.substring(vs, k)
          }
          j = k
        }
        if (!isEnd && !attrs.has(attrName)) attrs.set(attrName, HtmlText.decodeEntities(value))
      }
      emit({ type: 'tag', name, attrs: isEnd ? new Map() : attrs, isEnd })
      i = j
      if (!isEnd && (name === 'script' || name === 'style' || name === 'title' || name === 'textarea')) {
        const found = HtmlScanner.find(`</${name}`, html, i)
        const close = found >= 0 ? found : n
        if (name === 'title' || name === 'textarea') emit({ type: 'text', text: HtmlText.decodeEntities(html.substring(i, close)) })
        i = close
      }
    }
  },
}

/** What a link preview reads from an HTML page (`HtmlMetadata.parse`; port of `HTMLMetadata`). */
export interface HtmlMetadata {
  /** `og:title` → `twitter:title` → `<title>` → first `<h1>` (collapsed, ≤ 300 scalars). */
  title: string | null
  /** `og:description` → `description` → `twitter:description` (collapsed, ≤ 1000 scalars). */
  summary: string | null
  /** `og:site_name` (collapsed); null when absent. */
  siteName: string | null
  /** First of `imageURLs`. */
  imageURL: string | null
  /**
   * Image candidates in the order they are tried, each resolved to an absolute http(s) URL (unresolvable ones dropped,
   * duplicates removed): `og:image`, `og:image:url`, `og:image:secure_url`, `twitter:image`, `twitter:image:src`,
   * `<link rel="image_src">`, first large `<img>` inside `<article>`/`<main>`.
   */
  imageURLs: string[]
  /**
   * Icon candidates in the order they are tried: `apple-touch-icon(-precomposed)` links (largest `sizes` first),
   * `icon` links that are not SVG (largest first), then `/favicon.ico` of the page's origin.
   */
  iconURLs: string[]
  /** Target of `<meta http-equiv="refresh" content="N; url=…">` (absolute), if any. */
  refreshURL: string | null
  /** Charset declared by `<meta charset>` / `<meta http-equiv="content-type">` (lowercased label). */
  declaredCharset: string | null
  /** `citation_title` (scholarly pages, arXiv). */
  citationTitle: string | null
  /** Every `citation_author` value, in order. */
  citationAuthors: string[]
  /** True when the page has `og:title` or `og:image`. */
  hasOpenGraph: boolean
}

export function htmlMetadataToJson(m: HtmlMetadata): JsonObject {
  return jsonObject({
    title: m.title, summary: m.summary, siteName: m.siteName, imageURL: m.imageURL, imageURLs: [...m.imageURLs],
    iconURLs: [...m.iconURLs], refreshURL: m.refreshURL, declaredCharset: m.declaredCharset, citationTitle: m.citationTitle,
    citationAuthors: [...m.citationAuthors], hasOpenGraph: m.hasOpenGraph,
  })
}

interface Icon { href: string; size: number }

const MIN_INT64 = -(2n ** 63n)
const MAX_INT64 = 2n ** 63n - 1n
const SIGNED_DIGITS = /^[+-]?[0-9]+$/

function isRelSeparator(c: string): boolean {
  return c === ' ' || c === '\t' || c === '\n' || c === '\r' || c === '\f'
}

function stableSortedBySize(list: readonly Icon[]): string[] {
  return list
    .map((icon, index) => ({ icon, index }))
    .sort((a, b) => (a.icon.size !== b.icon.size ? b.icon.size - a.icon.size : a.index - b.index))
    .map((x) => x.icon.href)
}

export const HtmlMetadata = {
  /** Maximum Unicode scalars of a title / summary. */
  MAX_TITLE: 300,
  MAX_SUMMARY: 1000,

  /**
   * Parses `html`; relative URLs resolve against `baseURL` (the page's final URL).
   *
   * Meta tags anywhere in the document count: key = `property` → `name` → `itemprop` (lowercased, collapsed),
   * value = `content` (entity-decoded, collapsed; empty values ignored); the first value of a key wins
   * (`citation_author` collects all). An `<img>` qualifies for the article image when it is inside an open
   * `<article>` or `<main>`, its `src` (else `data-src`) is not a `data:` URL nor `.svg`, and its `width` /
   * `height` attributes, when they are plain integers, are ≥ 200 / ≥ 100. `<title>` inside `<svg>` is ignored,
   * and so is an `<h1>` inside `<noscript>` (the "JavaScript is disabled" notice of challenge pages).
   */
  parse(html: string, baseURL: string | null): HtmlMetadata {
    const metas = new Map<string, string>()
    const authors: string[] = []
    let titleTag: string | null = null
    let h1: string | null = null
    let h1Buffer: string | null = null
    let svgDepth = 0
    let noscriptDepth = 0
    let contentDepth = 0
    let articleImage: string | null = null
    let imageSrc: string | null = null
    const touchIcons: Icon[] = []
    const icons: Icon[] = []
    let refresh: string | null = null
    let charset: string | null = null
    let pendingTitle = false

    const onMeta = (attrs: Map<string, string>) => {
      const equivRaw = attrs.get('http-equiv')
      const equiv = equivRaw === undefined ? null : swiftLowercase(trimSwiftWhitespace(equivRaw))
      const equivContent = attrs.get('content')
      if (equiv != null && equivContent !== undefined) {
        if (equiv === 'refresh' && refresh == null) refresh = HtmlMetadata.parseRefresh(equivContent)
        if (equiv === 'content-type' && charset == null) charset = HtmlCharset.charsetParameter(equivContent)
      }
      if (charset == null) {
        const c = attrs.get('charset')
        if (c !== undefined) {
          const label = HtmlCharset.cleanLabel(c)
          if (label.length > 0) charset = label
        }
      }
      const rawKey = attrs.get('property') ?? attrs.get('name') ?? attrs.get('itemprop')
      if (rawKey === undefined) return
      const content = attrs.get('content')
      if (content === undefined) return
      const key = swiftLowercase(HtmlText.collapse(rawKey))
      if (key.length === 0) return
      const value = HtmlText.clean(content, INT_MAX)
      if (value == null) return
      if (key === 'citation_author') authors.push(value)
      if (!metas.has(key)) metas.set(key, value)
    }

    const onLink = (attrs: Map<string, string>) => {
      const hrefRaw = attrs.get('href')
      const href = hrefRaw === undefined ? null : HtmlText.collapse(hrefRaw)
      if (href == null || href.length === 0) return
      const rels = swiftSplit(swiftLowercase(attrs.get('rel') ?? ''), isRelSeparator)
      const size = HtmlMetadata.largestSize(attrs.get('sizes') ?? null)
      if (rels.includes('image_src') && imageSrc == null) imageSrc = href
      if (rels.includes('apple-touch-icon') || rels.includes('apple-touch-icon-precomposed')) {
        touchIcons.push({ href, size })
      } else if (rels.includes('icon')) {
        const type = swiftLowercase(attrs.get('type') ?? '')
        if (!type.includes('svg') && !HtmlMetadata.isSvgPath(href)) icons.push({ href, size })
      }
    }

    const onImg = (attrs: Map<string, string>) => {
      if (contentDepth <= 0 || articleImage != null) return
      const collapsed = (key: string) => {
        const v = attrs.get(key)
        return v === undefined ? '' : HtmlText.collapse(v)
      }
      let src = collapsed('src')
      if (src.length === 0 || swiftLowercase(src).startsWith('data:')) src = collapsed('data-src')
      if (src.length === 0 || swiftLowercase(src).startsWith('data:') || HtmlMetadata.isSvgPath(src)) return
      const wRaw = attrs.get('width')
      const w = wRaw === undefined ? null : HtmlMetadata.swiftInt(trimSwiftWhitespace(wRaw))
      if (w != null && w < 200) return
      const hRaw = attrs.get('height')
      const h = hRaw === undefined ? null : HtmlMetadata.swiftInt(trimSwiftWhitespace(hRaw))
      if (h != null && h < 100) return
      articleImage = src
    }

    HtmlScanner.scan(html, (token) => {
      if (token.type === 'text') {
        if (pendingTitle) {
          // The text right after a `<title>` tag is its whole content.
          titleTag = HtmlText.clean(token.text, HtmlMetadata.MAX_TITLE)
          pendingTitle = false
        } else if (h1Buffer != null) {
          h1Buffer += token.text
        }
        return
      }
      const { name, attrs, isEnd } = token
      pendingTitle = name === 'title' && !isEnd && svgDepth === 0 && titleTag == null
      if (name === 'svg') svgDepth = Math.max(0, svgDepth + (isEnd ? -1 : 1))
      else if (name === 'noscript') noscriptDepth = Math.max(0, noscriptDepth + (isEnd ? -1 : 1))
      else if (name === 'article' || name === 'main') contentDepth = Math.max(0, contentDepth + (isEnd ? -1 : 1))
      else if (name === 'h1') {
        if (isEnd) {
          if (h1Buffer != null && h1 == null) {
            const cleaned = HtmlText.clean(h1Buffer, HtmlMetadata.MAX_TITLE)
            if (cleaned != null) h1 = cleaned
          }
          h1Buffer = null
        } else if (h1 == null && noscriptDepth === 0) {
          h1Buffer = ''
        }
      } else if (name === 'meta' && !isEnd) onMeta(attrs)
      else if (name === 'link' && !isEnd) onLink(attrs)
      else if (name === 'img' && !isEnd) onImg(attrs)
    })

    const resolve = (raw: string | null | undefined): string | null => (raw == null ? null : URLTools.resolve(raw, baseURL))
    const meta = (key: string): string | null => metas.get(key) ?? null
    const titleSource = [meta('og:title'), meta('twitter:title'), titleTag, h1].find((t) => HtmlText.clean(t, HtmlMetadata.MAX_TITLE) != null) ?? null
    const title = HtmlText.clean(titleSource, HtmlMetadata.MAX_TITLE)
    let summary: string | null = null
    for (const candidate of [meta('og:description'), meta('description'), meta('twitter:description')]) {
      summary = HtmlText.clean(candidate, HtmlMetadata.MAX_SUMMARY)
      if (summary != null) break
    }
    // A description that only repeats the title (Amazon: og:description = og:title) would show the text twice.
    if (summary != null && summary === HtmlText.clean(titleSource, HtmlMetadata.MAX_SUMMARY)) summary = null
    const imageURLs: string[] = []
    for (const candidate of [
      meta('og:image'), meta('og:image:url'), meta('og:image:secure_url'), meta('twitter:image'), meta('twitter:image:src'),
      imageSrc, articleImage,
    ]) {
      const u = resolve(candidate)
      if (u != null && !imageURLs.includes(u)) imageURLs.push(u)
    }
    const iconURLs: string[] = []
    const addIcon = (u: string | null) => {
      if (u != null && !iconURLs.includes(u)) iconURLs.push(u)
    }
    for (const i of stableSortedBySize(touchIcons)) addIcon(resolve(i))
    for (const i of stableSortedBySize(icons)) addIcon(resolve(i))
    const origin = baseURL == null ? null : URLTools.origin(baseURL)
    if (origin != null) addIcon(`${origin}/favicon.ico`)
    return {
      title,
      summary,
      siteName: HtmlText.clean(meta('og:site_name'), HtmlMetadata.MAX_TITLE),
      imageURL: imageURLs.length > 0 ? imageURLs[0] : null,
      imageURLs,
      iconURLs,
      refreshURL: resolve(refresh),
      declaredCharset: charset,
      citationTitle: HtmlText.clean(meta('citation_title'), HtmlMetadata.MAX_TITLE),
      citationAuthors: authors,
      hasOpenGraph: metas.has('og:title') || metas.has('og:image'),
    }
  },

  /** Swift `Int(String)`: optional sign then ASCII digits only, 64-bit (null past that range). */
  swiftInt(s: string): number | null {
    if (!SIGNED_DIGITS.test(s)) return null
    const v = BigInt(s.startsWith('+') ? s.substring(1) : s)
    if (v < MIN_INT64 || v > MAX_INT64) return null
    return Number(v)
  },

  /** `sizes="32x32 16x16"` → 32 (largest width; `any` or garbage → 0). */
  largestSize(sizes: string | null): number {
    if (sizes == null) return 0
    let best = 0
    for (const token of swiftSplit(swiftLowercase(sizes), (c) => c === ' ')) {
      const parts = swiftSplit(token, (c) => c === 'x')
      if (parts.length === 2) {
        const w = HtmlMetadata.swiftInt(parts[0])
        if (w != null && HtmlMetadata.swiftInt(parts[1]) != null) best = Math.max(best, w)
      }
    }
    return best
  },

  isSvgPath(href: string): boolean {
    const pieces = swiftSplit(href, (c) => c === '?', 1)
    const path = pieces.length > 0 ? pieces[0] : href
    return swiftLowercase(path).endsWith('.svg')
  },

  /** `"0; url=/x"`, `"0;URL='x'"`, `"5, url=x"` → `x`; no URL → null. */
  parseRefresh(content: string): string | null {
    const sep = content.search(/[;,]/)
    if (sep < 0) return null
    let rest = trimSwiftWhitespaceAndNewlines(content.substring(sep + 1))
    if (swiftLowercase(rest).startsWith('url')) {
      const afterURL = trimSwiftWhitespace(rest.substring(3))
      if (afterURL.startsWith('=')) rest = trimSwiftWhitespace(afterURL.substring(1))
    }
    const q = rest.length > 0 ? rest[0] : ''
    if (q === "'" || q === '"') {
      rest = rest.substring(1)
      const end = rest.indexOf(q)
      if (end >= 0) rest = rest.substring(0, end)
    }
    const url = trimSwiftWhitespaceAndNewlines(rest)
    return url.length === 0 ? null : url
  },
}

const CANONICAL_CHARSETS: { readonly [label: string]: string } = {}
function canonicalGroup(canonical: string, ...labels: string[]): void {
  for (const l of labels) (CANONICAL_CHARSETS as { [label: string]: string })[l] = canonical
}
canonicalGroup('utf-8', 'utf-8', 'utf8', 'unicode-1-1-utf-8')
canonicalGroup('utf-16le', 'utf-16', 'utf-16le')
canonicalGroup('utf-16be', 'utf-16be')
canonicalGroup('windows-1252', 'windows-1252', 'cp1252', 'x-cp1252', 'iso-8859-1', 'iso8859-1', 'iso_8859-1', 'latin1', 'l1', 'us-ascii', 'ascii')
canonicalGroup('iso-8859-15', 'iso-8859-15', 'iso8859-15', 'iso_8859-15', 'latin-9', 'l9')
canonicalGroup('iso-8859-2', 'iso-8859-2', 'iso8859-2', 'latin2', 'l2')
canonicalGroup('windows-1250', 'windows-1250', 'cp1250')
canonicalGroup('windows-1251', 'windows-1251', 'cp1251')
canonicalGroup('koi8-r', 'koi8-r', 'koi8r')
canonicalGroup('shift_jis', 'shift_jis', 'shift-jis', 'sjis', 'x-sjis', 'ms932', 'windows-31j', 'ms_kanji', 'csshiftjis')
canonicalGroup('euc-jp', 'euc-jp')
canonicalGroup('iso-2022-jp', 'iso-2022-jp')
canonicalGroup('gb18030', 'gb18030', 'gbk', 'gb2312', 'x-gbk', 'cp936')
canonicalGroup('big5', 'big5', 'big5-hkscs', 'x-x-big5')
canonicalGroup('euc-kr', 'euc-kr', 'ks_c_5601-1987', 'windows-949')

/**
 * `TextDecoder` labels of a canonical charset (WHATWG encodings: `shift_jis` is CP932 and `euc-kr` is CP949, as
 * Apple's DOS Japanese / DOS Korean; `big5` includes HKSCS).
 */
const DECODER_LABELS: { readonly [canonical: string]: string } = {
  'utf-16le': 'utf-16le', 'utf-16be': 'utf-16be', shift_jis: 'shift_jis', gb18030: 'gb18030', big5: 'big5', 'euc-kr': 'euc-kr',
  'iso-8859-15': 'iso-8859-15', 'iso-8859-2': 'iso-8859-2', 'windows-1250': 'windows-1250', 'windows-1251': 'windows-1251',
  'koi8-r': 'koi8-r', 'euc-jp': 'euc-jp', 'iso-2022-jp': 'iso-2022-jp',
}

const CP1252_HIGH: readonly number[] = [
  0x20ac, -1, 0x201a, 0x0192, 0x201e, 0x2026, 0x2020, 0x2021, 0x02c6, 0x2030, 0x0160, 0x2039, 0x0152, -1, 0x017d, -1,
  -1, 0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014, 0x02dc, 0x2122, 0x0161, 0x203a, 0x0153, -1, 0x017e, 0x0178,
]

/** Bytes as text, one UTF-16 unit per byte given by `map`. */
function mapBytes(bytes: Uint8Array, map: (b: number) => number): string {
  const parts: string[] = []
  const chunk = new Uint16Array(Math.min(bytes.length, 8192))
  for (let i = 0; i < bytes.length; i += chunk.length) {
    const n = Math.min(chunk.length, bytes.length - i)
    for (let k = 0; k < n; k++) chunk[k] = map(bytes[i + k])
    parts.push(String.fromCharCode(...chunk.subarray(0, n)))
  }
  return parts.join('')
}

/**
 * Character set detection and decoding of HTML bodies (port of `HTMLCharset`).
 *
 * Order: byte order mark → `charset` of the Content-Type header → `<meta charset>` / `<meta http-equiv=
 * "content-type">` in the first 4096 bytes → UTF-8 when the bytes are valid UTF-8 (an incomplete sequence at the very
 * end, from a cut body, is allowed) → windows-1252. Labels map to the canonical names of `canonical`; unknown labels
 * are ignored.
 */
export const HtmlCharset = {
  /** Canonical charset name for a label, or null when unsupported. */
  canonical(label: string): string | null {
    const l = HtmlCharset.cleanLabel(label)
    return Object.prototype.hasOwnProperty.call(CANONICAL_CHARSETS, l) ? CANONICAL_CHARSETS[l] : null
  },

  /** Lowercased, trimmed (whitespace, newlines and quotes). */
  cleanLabel(s: string): string {
    return swiftLowercase(trimWhere(s, (c) => isSwiftWhitespace(c) || isSwiftNewline(c) || c === 0x22 || c === 0x27))
  },

  /** `charset` parameter of a Content-Type value. */
  charsetParameter(contentType: string): string | null {
    for (const part of swiftSplit(contentType, (c) => c === ';').slice(1)) {
      const kv = swiftSplit(part, (c) => c === '=', 1)
      if (kv.length !== 2 || swiftLowercase(trimSwiftWhitespace(kv[0])) !== 'charset') continue
      const v = HtmlCharset.cleanLabel(kv[1])
      return v.length === 0 ? null : v
    }
    return null
  },

  /** Charset to decode `data` with (canonical name). */
  detect(data: Uint8Array, headerCharset: string | null): string {
    if (data.length >= 3 && data[0] === 0xef && data[1] === 0xbb && data[2] === 0xbf) return 'utf-8'
    if (data.length >= 2 && data[0] === 0xff && data[1] === 0xfe) return 'utf-16le'
    if (data.length >= 2 && data[0] === 0xfe && data[1] === 0xff) return 'utf-16be'
    const fromHeader = headerCharset == null ? null : HtmlCharset.canonical(headerCharset)
    if (fromHeader != null) return fromHeader
    const head = mapBytes(data.subarray(0, Math.min(4096, data.length)), (b) => b) // bytes as Latin-1
    const declared = HtmlMetadata.parse(head, null).declaredCharset
    let c = declared == null ? null : HtmlCharset.canonical(declared)
    if (c != null) {
      // A page cannot declare itself UTF-16 in ASCII markup: it is UTF-8 (WHATWG).
      if (c.startsWith('utf-16')) c = 'utf-8'
      return c
    }
    return HtmlCharset.isUTF8(data) ? 'utf-8' : 'windows-1252'
  },

  /** True when `data` is valid UTF-8, allowing one incomplete sequence at the very end. */
  isUTF8(data: Uint8Array): boolean {
    const n = data.length
    let i = 0
    while (i < n) {
      const c = data[i]
      let len: number
      if (c < 0x80) { i++; continue }
      else if (c >= 0xc2 && c <= 0xdf) len = 2
      else if (c >= 0xe0 && c <= 0xef) len = 3
      else if (c >= 0xf0 && c <= 0xf4) len = 4
      else return false
      if (i + len > n) {
        // Cut in the middle of a character: fine if what is there is a valid prefix.
        for (let k = 1; k < n - i; k++) if ((data[i + k] & 0xc0) !== 0x80) return false
        return true
      }
      for (let k = 1; k < len; k++) if ((data[i + k] & 0xc0) !== 0x80) return false
      if (c === 0xe0 && data[i + 1] < 0xa0) return false
      if (c === 0xed && data[i + 1] > 0x9f) return false
      if (c === 0xf0 && data[i + 1] < 0x90) return false
      if (c === 0xf4 && data[i + 1] > 0x8f) return false
      i += len
    }
    return true
  },

  /**
   * Decodes `data` with a canonical charset (BOM dropped). Invalid sequences: UTF-8 is decoded lossily (one U+FFFD
   * per maximal invalid subpart, like Swift); other charsets fall back to windows-1252.
   */
  decode(data: Uint8Array, charset: string): string {
    let bytes = data
    if (charset === 'utf-8') {
      if (bytes.length >= 3 && bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf) bytes = bytes.subarray(3)
      return HtmlCharset.decodeUTF8Lossy(bytes)
    }
    if (charset === 'utf-16le' || charset === 'utf-16be') {
      if (bytes.length >= 2) {
        const a = bytes[0]
        const b = bytes[1]
        if ((a === 0xff && b === 0xfe) || (a === 0xfe && b === 0xff)) bytes = bytes.subarray(2)
      }
      // Foundation ignores a trailing odd byte.
      if (bytes.length % 2 === 1) bytes = bytes.subarray(0, bytes.length - 1)
    }
    if (charset === 'windows-1252') return HtmlCharset.decodeWindows1252(bytes)
    const label = Object.prototype.hasOwnProperty.call(DECODER_LABELS, charset) ? DECODER_LABELS[charset] : null
    if (label != null) {
      try {
        return new TextDecoder(label, { fatal: true, ignoreBOM: true }).decode(bytes)
      } catch {
        // Unsupported by this runtime, or malformed text: windows-1252 below.
      }
    }
    return HtmlCharset.decodeWindows1252(bytes)
  },

  /**
   * windows-1252 as Foundation decodes it: bytes it leaves undefined (0x81, 0x8D, 0x8F, 0x90, 0x9D) make the whole
   * text fall back to ISO Latin-1.
   */
  decodeWindows1252(bytes: Uint8Array): string {
    let undefinedByte = false
    for (let i = 0; i < bytes.length; i++) {
      const b = bytes[i]
      if (b >= 0x80 && b <= 0x9f && CP1252_HIGH[b - 0x80] < 0) { undefinedByte = true; break }
    }
    return mapBytes(bytes, (b) => (!undefinedByte && b >= 0x80 && b <= 0x9f ? CP1252_HIGH[b - 0x80] : b))
  },

  /** UTF-8 with one U+FFFD per maximal invalid subpart (Swift's `String(decoding:as: UTF8.self)`). */
  decodeUTF8Lossy(bytes: Uint8Array): string {
    // The WHATWG decoder replaces maximal invalid subparts the same way.
    return new TextDecoder('utf-8', { fatal: false, ignoreBOM: true }).decode(bytes)
  },
}
