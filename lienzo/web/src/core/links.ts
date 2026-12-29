// Port of LienzoCore `Links.swift` (`Links.kt`): URL parsing and recognition for links, videos and papers.
import { HtmlMetadata, HtmlText, swiftSplit } from './htmlMetadata'
import type { JsonObject } from './json'
import { jsonObject } from './json'
import {
  graphemeCount, graphemes, isKotlinDigit, isKotlinLetter, isSwiftLetter, swiftLowercase, trimEndWhere, trimSwiftWhitespace,
  trimSwiftWhitespaceAndNewlines,
} from './swiftText'

const SCHEME_RE = /^([A-Za-z][A-Za-z0-9+.\-]*):/
const HEX_DIGITS = '0123456789ABCDEFabcdef'
const MAX_INT64 = 2n ** 63n - 1n

function isHex(c: string | undefined): boolean {
  return c !== undefined && c.length === 1 && HEX_DIGITS.includes(c)
}

function isAsciiDigits(s: string): boolean {
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i)
    if (c < 0x30 || c > 0x39) return false
  }
  return true
}

function isAsciiAlnum(c: number): boolean {
  return (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a)
}

function allUnits(s: string, predicate: (c: number) => boolean): boolean {
  for (let i = 0; i < s.length; i++) if (!predicate(s.charCodeAt(i))) return false
  return true
}

function hasNonAscii(s: string): boolean {
  for (let i = 0; i < s.length; i++) if (s.charCodeAt(i) > 0x7f) return true
  return false
}

function substringAfterLast(s: string, delimiter: string): string {
  const i = s.lastIndexOf(delimiter)
  return i < 0 ? s : s.substring(i + delimiter.length)
}

/** Digits (ASCII) as a 64-bit number in canonical decimal form (`080` → `80`), or null past that range / when empty. */
function longString(digits: string): string | null {
  if (digits.length === 0 || !isAsciiDigits(digits)) return null
  const v = BigInt(digits)
  return v > MAX_INT64 ? null : v.toString()
}

const utf8 = new TextEncoder()

/**
 * Lenient RFC 3986 split of a URL string, following what Foundation's `URL(string:)`/`URLComponents`
 * accept: a scheme is optional, an authority follows "//", the port must be numeric.
 */
export interface ParsedUrl {
  scheme: string | null
  host: string | null
  port: string | null
  path: string
  query: string | null
  fragment: string | null
}

export const ParsedUrl = {
  /** Query items, percent-decoded (`+` is kept, as `URLComponents.queryItems` does). */
  queryItems(url: ParsedUrl): Array<[string, string | null]> | null {
    const q = url.query
    if (q == null) return null
    if (q.length === 0) return []
    return q.split('&').map((part): [string, string | null] => {
      const eq = part.indexOf('=')
      return eq < 0
        ? [ParsedUrl.percentDecode(part), null]
        : [ParsedUrl.percentDecode(part.substring(0, eq)), ParsedUrl.percentDecode(part.substring(eq + 1))]
    })
  },

  lastPathComponent(url: ParsedUrl): string {
    return substringAfterLast(trimEndWhere(url.path, (c) => c === 0x2f), '/')
  },

  parse(s: string): ParsedUrl | null {
    if (s.length === 0 || /[ \n\t\r]/.test(s)) return null
    let rest = s
    let scheme: string | null = null
    const m = SCHEME_RE.exec(s)
    if (m) {
      scheme = m[1]
      rest = s.substring(m[0].length)
    }
    let fragment: string | null = null
    const hash = rest.indexOf('#')
    if (hash >= 0) {
      fragment = rest.substring(hash + 1)
      rest = rest.substring(0, hash)
    }
    let query: string | null = null
    const question = rest.indexOf('?')
    if (question >= 0) {
      query = rest.substring(question + 1)
      rest = rest.substring(0, question)
    }
    let host: string | null = null
    let port: string | null = null
    let path = rest
    if (rest.startsWith('//')) {
      const afterSlashes = rest.substring(2)
      const slash = afterSlashes.indexOf('/')
      const authority = slash >= 0 ? afterSlashes.substring(0, slash) : afterSlashes
      path = slash >= 0 ? afterSlashes.substring(slash) : ''
      const hostPort = substringAfterLast(authority, '@')
      if (hostPort.startsWith('[')) {
        const close = hostPort.indexOf(']')
        if (close < 0) return null
        host = hostPort.substring(1, close)
        const after = hostPort.substring(close + 1)
        if (after.length > 0) {
          if (!after.startsWith(':')) return null
          port = after.substring(1)
        }
      } else {
        const colon = hostPort.lastIndexOf(':')
        if (colon >= 0) {
          host = hostPort.substring(0, colon)
          port = hostPort.substring(colon + 1)
        } else host = hostPort
      }
      if (port != null && !allUnits(port, isKotlinDigit)) return null
      host = ParsedUrl.percentDecode(host)
    }
    return { scheme, host, port, path, query, fragment }
  },

  /**
   * Percent-decodes `s` (UTF-8, invalid sequences replaced by U+FFFD; `+` is kept); `s` itself when an escape is
   * malformed.
   */
  percentDecode(s: string): string {
    if (!s.includes('%')) return s
    const bytes: number[] = []
    let i = 0
    while (i < s.length) {
      const c = s[i]
      if (c === '%') {
        if (!isHex(s[i + 1]) || !isHex(s[i + 2])) return s
        bytes.push(parseInt(s.substring(i + 1, i + 3), 16))
        i += 3
      } else {
        const cp = s.codePointAt(i)!
        const n = cp > 0xffff ? 2 : 1
        if (cp < 0x80) bytes.push(cp)
        else for (const b of utf8.encode(s.substring(i, i + n))) bytes.push(b)
        i += n
      }
    }
    return new TextDecoder('utf-8', { fatal: false, ignoreBOM: true }).decode(new Uint8Array(bytes))
  },
}

/** Components of a URL as Foundation keeps them (percent-encoded). */
export interface UrlParts {
  scheme: string | null
  authority: string | null
  path: string
  query: string | null
  fragment: string | null
}

export function urlPartsToString(p: UrlParts): string {
  let s = ''
  if (p.scheme != null) s += `${p.scheme}:`
  if (p.authority != null) s += `//${p.authority}`
  s += p.path
  if (p.query != null) s += `?${p.query}`
  if (p.fragment != null) s += `#${p.fragment}`
  return s
}

const UNRESERVED = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~'
const SUB_DELIMS = "!$&'()*+,;="
const PATH_CHARS = `${UNRESERVED}${SUB_DELIMS}:@/`
const QUERY_CHARS = `${PATH_CHARS}?`
const USER_CHARS = `${UNRESERVED}${SUB_DELIMS}:`
const HOST_CHARS = UNRESERVED + SUB_DELIMS
const HEX_UPPER = '0123456789ABCDEF'

function percentByte(b: number): string {
  return `%${HEX_UPPER[b >> 4]}${HEX_UPPER[b & 0xf]}`
}

function isValidComponent(component: string, allowed: string): boolean {
  let i = 0
  while (i < component.length) {
    const c = component[i]
    if (c === '%') {
      if (i + 2 >= component.length) return false
      if (!isHex(component[i + 1]) || !isHex(component[i + 2])) return false
      i += 3
      continue
    }
    if (c.charCodeAt(0) > 0x7f || !allowed.includes(c)) return false
    i++
  }
  return true
}

/** The component as written when it is valid, else every character outside `allowed` percent-encoded. */
function encodedComponent(component: string, allowed: string): string {
  if (isValidComponent(component, allowed)) return component
  let out = ''
  for (const b of utf8.encode(component)) {
    if (b < 0x80 && allowed.includes(String.fromCharCode(b))) out += String.fromCharCode(b)
    else out += percentByte(b)
  }
  return out
}

/**
 * IDNA `ToASCII` of a host (`ñ.com` → `xn--ida.com`) through the platform's URL parser, label by label (labels
 * that are already ASCII stay as written); null when a label cannot be converted.
 */
function idnToASCII(host: string): string | null {
  const labels = host.split(/[.\u3002\uFF0E\uFF61]/)
  const out: string[] = []
  for (const label of labels) {
    if (!hasNonAscii(label)) {
      out.push(label)
      continue
    }
    let ascii: string
    try {
      ascii = new URL(`https://${label}/`).hostname
    } catch {
      return null
    }
    if (ascii.length === 0 || hasNonAscii(ascii)) return null
    out.push(ascii)
  }
  return out.join('.')
}

function encodeAuthority(authority: string): string | null {
  const at = authority.lastIndexOf('@')
  const user = at >= 0 ? `${encodedComponent(authority.substring(0, at), USER_CHARS)}@` : ''
  const hostPort = authority.substring(at + 1)
  let host: string
  let port: string | null = null
  if (hostPort.startsWith('[')) {
    const close = hostPort.indexOf(']')
    if (close < 0) return null
    host = hostPort.substring(0, close + 1)
    const after = hostPort.substring(close + 1)
    if (after.length > 0) {
      if (!after.startsWith(':')) return null
      port = after.substring(1)
    }
  } else {
    const colon = hostPort.lastIndexOf(':')
    host = colon >= 0 ? hostPort.substring(0, colon) : hostPort
    if (colon >= 0) port = hostPort.substring(colon + 1)
    if (hasNonAscii(host)) {
      const ascii = idnToASCII(host)
      if (ascii == null) return null
      host = ascii
    }
    if (!isValidComponent(host, HOST_CHARS)) return null
  }
  if (port != null && !isAsciiDigits(port)) return null
  return user + host + (port != null ? `:${port}` : '')
}

/**
 * Foundation's `URL(string:)` and `URL(string:relativeTo:).absoluteURL` (macOS 14+), as LienzoCore uses them for
 * link-preview images (`LinkMetadata.parse`):
 * - `URL(string:)` splits the string into components and percent-encodes (UTF-8, uppercase hex) every component
 *   that is not valid as written, `%` included (`"a b%41"` -> `"a%20b%2541"`); valid components stay as they are.
 *   The host goes through IDNA (`ñ.com` -> `xn--ida.com`); a host with other invalid characters, a non-numeric port
 *   or a schemeless string whose first path segment holds `:` is rejected (null).
 * - resolution follows RFC 3986 §5.2: a query-only reference keeps the base path, dot segments are removed from
 *   merged and absolute paths. Like Foundation, a network-path reference (`//host/a/../b`) keeps its path as is.
 */
export const FoundationURL = {
  /** `URL(string:)`: the parsed, percent-encoded components, or null when Foundation rejects the string. */
  parse(s: string): UrlParts | null {
    if (s.length === 0) return null
    let rest = s
    let fragment: string | null = null
    const hash = rest.indexOf('#')
    if (hash >= 0) {
      fragment = rest.substring(hash + 1)
      rest = rest.substring(0, hash)
    }
    let query: string | null = null
    const question = rest.indexOf('?')
    if (question >= 0) {
      query = rest.substring(question + 1)
      rest = rest.substring(0, question)
    }
    let scheme: string | null = null
    const m = SCHEME_RE.exec(rest)
    if (m) {
      scheme = m[1]
      rest = rest.substring(m[0].length)
    }
    let authority: string | null = null
    let path = rest
    if (rest.startsWith('//')) {
      const a = rest.substring(2)
      const slash = a.indexOf('/')
      authority = encodeAuthority(slash >= 0 ? a.substring(0, slash) : a)
      if (authority == null) return null
      path = slash >= 0 ? a.substring(slash) : ''
    } else if (scheme == null) {
      const slash = path.indexOf('/')
      if ((slash >= 0 ? path.substring(0, slash) : path).includes(':')) return null
    }
    return {
      scheme, authority, path: encodedComponent(path, PATH_CHARS),
      query: query == null ? null : encodedComponent(query, QUERY_CHARS),
      fragment: fragment == null ? null : encodedComponent(fragment, QUERY_CHARS),
    }
  },

  /** `URL(string: ref, relativeTo: URL(string: base)).absoluteURL.absoluteString` (null when either is rejected). */
  resolve(ref: string, base: string): string | null {
    const r = FoundationURL.parse(ref)
    if (r == null) return null
    const b = FoundationURL.parse(base)
    if (b == null) return null
    if (r.scheme != null) return urlPartsToString(r)
    let resolved: UrlParts
    if (r.authority != null) {
      resolved = { scheme: b.scheme, authority: r.authority, path: r.path, query: r.query, fragment: r.fragment }
    } else if (r.path.length === 0) {
      resolved = { scheme: b.scheme, authority: b.authority, path: b.path, query: r.query ?? b.query, fragment: r.fragment }
    } else if (r.path.startsWith('/')) {
      resolved = { scheme: b.scheme, authority: b.authority, path: FoundationURL.removeDotSegments(r.path), query: r.query, fragment: r.fragment }
    } else {
      const merged = b.authority != null && b.path.length === 0
        ? `/${r.path}`
        : b.path.substring(0, b.path.lastIndexOf('/') + 1) + r.path
      resolved = { scheme: b.scheme, authority: b.authority, path: FoundationURL.removeDotSegments(merged), query: r.query, fragment: r.fragment }
    }
    return urlPartsToString(resolved)
  },

  /** RFC 3986 §5.2.4. */
  removeDotSegments(path: string): string {
    let input = path
    let out = ''
    while (input.length > 0) {
      if (input.startsWith('../')) input = input.substring(3)
      else if (input.startsWith('./')) input = input.substring(2)
      else if (input.startsWith('/./')) input = input.substring(2)
      else if (input === '/.') input = '/'
      else if (input.startsWith('/../') || input === '/..') {
        input = `/${input.substring(input === '/..' ? 3 : 4)}`
        const cut = out.lastIndexOf('/')
        out = out.substring(0, cut >= 0 ? cut : 0)
      } else if (input === '.' || input === '..') input = ''
      else {
        const next = input.indexOf('/', input.startsWith('/') ? 1 : 0)
        const segment = next >= 0 ? input.substring(0, next) : input
        out += segment
        input = input.substring(segment.length)
      }
    }
    return out
  },
}

/** ASCII bytes kept as they are when a URL from a page is made requestable (RFC 3986 unreserved + reserved). */
const URL_SAFE: boolean[] = (() => {
  const t = new Array<boolean>(128).fill(false)
  for (const c of "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=") t[c.charCodeAt(0)] = true
  return t
})()
const SCHEME_ONLY = /^[A-Za-z][A-Za-z0-9+.\-]*$/
const WORD_SEPARATORS = '-_+.~ '
const isWordSeparator = (c: string) => WORD_SEPARATORS.includes(c)
const isSlash = (c: string) => c === '/'

function isSchemeChar(c: number): boolean {
  return isAsciiAlnum(c) || c === 0x2b || c === 0x2d || c === 0x2e
}

function capitalizeFirst(text: string): string {
  const g = graphemes(text)
  return g.length > 0 ? g[0].toUpperCase() + text.substring(g[0].length) : text
}

/**
 * Host (percent-decoded, IPv6 without brackets, as Foundation's `URL.host`) and port (as a number in decimal
 * form, so `080` is `80`) of an authority; null when the port is not numeric.
 */
function splitAuthority(authority: string): [string, string | null] | null {
  const hostPort = substringAfterLast(authority, '@')
  let host: string
  let port: string | null = null
  if (hostPort.startsWith('[')) {
    const close = hostPort.indexOf(']')
    if (close < 0) return null
    host = hostPort.substring(1, close)
    const after = hostPort.substring(close + 1)
    if (after.startsWith(':')) port = after.substring(1)
  } else {
    const colon = hostPort.lastIndexOf(':')
    host = colon >= 0 ? hostPort.substring(0, colon) : hostPort
    if (colon >= 0) port = hostPort.substring(colon + 1)
  }
  if (port != null && !isAsciiDigits(port)) return null
  return [URLTools.percentDecodeOrNull(host) ?? host, port == null ? null : longString(port)]
}

function slugWords(segment0: string, allowSingle: boolean): string | null {
  let segment = segment0
  const dot = segment.lastIndexOf('.')
  if (dot >= 0 && URLTools.STRIPPED_EXTENSIONS.has(swiftLowercase(segment.substring(dot + 1)))) segment = segment.substring(0, dot)
  if (URLTools.GENERIC_SEGMENTS.has(swiftLowercase(segment))) return null
  const words = swiftSplit(segment, isWordSeparator)
  if (words.length >= 2) return words.some((w) => graphemes(w).some(isSwiftLetter)) ? words.join(' ') : null
  if (!allowSingle || words.length === 0) return null
  const w = words[0]
  const g = graphemes(w)
  return g.length >= 4 && g.every(isSwiftLetter) ? w : null
}

/** An account name: 1–64 characters of `[A-Za-z0-9._-]` with a letter or digit. */
function isHandle(s: string): boolean {
  return s.length > 0 && s.length <= 64 && /^[A-Za-z0-9._-]+$/.test(s) && /[A-Za-z0-9]/.test(s)
}

const ASIN = /^[A-Z0-9]{10}$/

/** ASIN of an Amazon product URL (`/dp/<ASIN>`, `/gp/product/<ASIN>`, `/gp/aw/d/<ASIN>`; 10 of `[A-Z0-9]`). */
function amazonProductId(host: string, segments: readonly string[]): string | null {
  const labels = swiftSplit(host, (c) => c === '.')
  const i = labels.indexOf('amazon')
  if (i < 0 || i >= labels.length - 1) return null
  const asin = (k: number): string | null => {
    const s = segments[k]
    return s !== undefined && ASIN.test(s) ? s : null
  }
  for (let k = 0; k < segments.length; k++) {
    const s = segments[k]
    let found: string | null = null
    if (s === 'dp') found = asin(k + 1)
    if (found == null && s === 'product' && k > 0 && segments[k - 1] === 'gp') found = asin(k + 1)
    if (found == null && s === 'd' && k > 1 && segments[k - 1] === 'aw' && segments[k - 2] === 'gp') found = asin(k + 1)
    if (found != null) return found
  }
  return null
}

/** URL normalization and recognition (port of `URLTools`). */
export const URLTools = {
  /** Adds `https://` to bare domains; returns null when the text is not a usable URL. */
  normalize(raw: string): string | null {
    let s = trimSwiftWhitespaceAndNewlines(raw)
    if (s.length === 0 || s.includes(' ')) return null
    if (s.startsWith('//')) s = `https:${s}`
    if (!s.includes('://')) {
      const scheme = URLTools.opaqueScheme(s)
      if (scheme != null) {
        // `mailto:a@b.c`, `tel:+34…`: keep URIs with an explicit scheme instead of prefixing https://.
        if (graphemeCount(s) <= scheme.length + 1 || ParsedUrl.parse(s) == null) return null
        return s
      }
    }
    if (!s.includes('://')) {
      if (!s.includes('.') || s.startsWith('.')) return null
      s = `https://${s}`
    }
    const url = ParsedUrl.parse(s)
    if (url == null) return null
    const scheme = url.scheme?.toLowerCase()
    if (scheme == null || scheme.length === 0) return null
    if (scheme === 'http' || scheme === 'https') {
      if (url.host == null || url.host.length === 0) return null
    }
    return s
  },

  opaqueScheme(s: string): string | null {
    const colon = s.indexOf(':')
    if (colon < 0) return null
    const scheme = s.substring(0, colon)
    if (scheme.length === 0) return null
    const first = scheme.charCodeAt(0)
    if (!((first >= 0x61 && first <= 0x7a) || (first >= 0x41 && first <= 0x5a))) return null
    if (!allUnits(scheme, isSchemeChar)) return null
    const rest = s.substring(colon + 1)
    let digits = 0
    while (digits < rest.length && rest.charCodeAt(digits) >= 0x30 && rest.charCodeAt(digits) <= 0x39) digits++
    if (digits > 0 && (digits === rest.length || '/?#'.includes(rest[digits]))) return null
    return scheme.toLowerCase()
  },

  /**
   * True when the text looks like a web URL (paste detection). `http(s)://` URLs always do. Text without a scheme
   * needs a dotted host with a letter TLD (2+ letters) and more evidence, because file names (`README.md`,
   * `package.json`, `node.js`) have the same shape: a `www.` host, a common web TLD (`COMMON_TLDS`), or, for other
   * TLDs that are not file extensions (`FILE_EXTENSIONS`), a path or query (`example.museum/x`).
   */
  looksLikeURL(raw: string): boolean {
    const s = trimSwiftWhitespaceAndNewlines(raw)
    const lower = s.toLowerCase()
    if (lower.startsWith('http://') || lower.startsWith('https://')) return URLTools.normalize(s) != null
    if (s.includes(' ')) return false
    const n = URLTools.normalize(s)
    if (n == null) return false
    const url = ParsedUrl.parse(n)
    if (url == null || url.host == null) return false
    const host = url.host
    const labels = host.split('.').filter((l) => l.length > 0)
    const tld = (labels.length > 0 ? labels[labels.length - 1] : '').toLowerCase()
    if (!(host.includes('.') && graphemeCount(tld) >= 2 && allUnits(tld, isKotlinLetter))) return false
    if (host.toLowerCase().startsWith('www.') || URLTools.COMMON_TLDS.has(tld)) return true
    if (URLTools.FILE_EXTENSIONS.has(tld)) return false
    return (url.path.length > 0 && url.path !== '/') || (url.query != null && url.query.length > 0)
  },

  /**
   * Resolves a URL found in a page (`href`, `src`, `content`, `Location`, refresh target) against `base` (absolute;
   * null = `ref` must be absolute) and returns an absolute http(s) URL without fragment, or null.
   *
   * 1. Leading/trailing whitespace is trimmed; tabs, CR and LF inside are removed.
   * 2. Characters outside RFC 3986 unreserved + reserved are percent-encoded as UTF-8 (`%` not followed by two hex
   *    digits becomes `%25`), except non-ASCII characters of the authority, whose host goes through IDNA (punycode).
   * 3. RFC 3986 reference resolution (dot segments removed), as Foundation's `URL(string:relativeTo:)`.
   * 4. The scheme must be http/https and the host only `[A-Za-z0-9.-]` (or an IPv6 literal).
   * 5. Scheme and host are lowercased; an empty path becomes `/`.
   */
  resolve(ref: string, base: string | null): string | null {
    const raw = trimSwiftWhitespaceAndNewlines(ref).replace(/[\t\n\r]/g, '')
    if (raw.length === 0) return null
    // Authority range (char offsets) when the reference has one.
    let authorityStart: number | null = null
    if (raw.startsWith('//')) {
      authorityStart = 2
    } else {
      const r = raw.indexOf('://')
      if (r >= 0 && SCHEME_ONLY.test(raw.substring(0, r))) authorityStart = r + 3
    }
    let authorityEnd = raw.length
    if (authorityStart != null) {
      const rel = raw.substring(authorityStart).search(/[/?#]/)
      if (rel >= 0) authorityEnd = authorityStart + rel
    }
    const rawBytes = utf8.encode(raw)
    let encoded = ''
    let hasHostText = false
    let offset = 0
    let byteOffset = 0
    let prefixCount = 0
    let authorityCount = 0
    for (const ch of graphemes(raw)) {
      const inAuthority = authorityStart != null && offset >= authorityStart && offset < authorityEnd
      if (authorityStart != null) {
        if (offset < authorityStart) prefixCount++
        else if (offset < authorityEnd) authorityCount++
      }
      const bytes = utf8.encode(ch)
      if (inAuthority && hasNonAscii(ch)) {
        hasHostText = true
        encoded += ch
      } else {
        for (let k = 0; k < bytes.length; k++) {
          const b = bytes[k]
          if (b === 0x25) {
            const at = byteOffset + k + 1
            const isEscape = at + 1 < rawBytes.length && isHex(String.fromCharCode(rawBytes[at])) && isHex(String.fromCharCode(rawBytes[at + 1]))
            encoded += isEscape ? '%' : '%25'
          } else if (b < 0x80 && URL_SAFE[b]) encoded += String.fromCharCode(b)
          else encoded += percentByte(b)
        }
      }
      offset += ch.length
      byteOffset += bytes.length
    }
    let text = encoded
    if (hasHostText) {
      // IDNA: the authority's host to ASCII (`ñ.com` → `xn--ida.com`), as Foundation's `URL(string:)` does.
      const chars = graphemes(text)
      if (prefixCount + authorityCount > chars.length) return null
      const authority = chars.slice(prefixCount, prefixCount + authorityCount).join('')
      const probe = FoundationURL.parse(`https://${authority}/`)?.authority
      if (probe == null) return null
      const split = splitAuthority(probe)
      if (split == null) return null
      const [host, port] = split
      if (host.length === 0 || hasNonAscii(host)) return null
      const at = authority.lastIndexOf('@')
      const rebuilt = (at >= 0 ? authority.substring(0, at + 1) : '') + host + (port != null ? `:${port}` : '')
      text = chars.slice(0, prefixCount).join('') + rebuilt + chars.slice(prefixCount + authorityCount).join('')
    }
    const resolved = base != null && FoundationURL.parse(base) != null
      ? FoundationURL.resolve(text, base)
      : (() => {
          const p = FoundationURL.parse(text)
          return p == null ? null : urlPartsToString(p)
        })()
    if (resolved == null) return null
    const parts = FoundationURL.parse(resolved)
    if (parts == null || parts.scheme == null) return null
    const scheme = parts.scheme.toLowerCase()
    if (scheme !== 'http' && scheme !== 'https') return null
    const host = parts.authority == null ? null : splitAuthority(parts.authority)?.[0]
    if (host == null || host.length === 0) return null
    const hostOK = /^[A-Za-z0-9.-]+$/.test(host) || (host.includes(':') && /^[0-9a-fA-F:.]+$/.test(host))
    if (!hostOK) return null
    let s = resolved
    const hash = s.indexOf('#')
    if (hash >= 0) s = s.substring(0, hash)
    // Scheme and host in lowercase: `scheme://[userinfo@]host…`.
    const sep = s.indexOf('://')
    if (sep < 0) return null
    const afterScheme = sep + 3
    const relEnd = s.substring(afterScheme).search(/[/?]/)
    const outEnd = relEnd >= 0 ? afterScheme + relEnd : s.length
    const authority = s.substring(afterScheme, outEnd)
    const at = authority.lastIndexOf('@')
    const userinfo = at >= 0 ? authority.substring(0, at + 1) : ''
    const hostPort = at >= 0 ? authority.substring(at + 1) : authority
    // An empty path is "/" (what goes on the wire): `https://ex.com?q` → `https://ex.com/?q`.
    const rest = s.substring(outEnd)
    return `${scheme}://${userinfo}${swiftLowercase(hostPort)}${rest.startsWith('/') ? '' : '/'}${rest}`
  },

  /** `removingPercentEncoding`: null when an escape is malformed or the bytes are not UTF-8. */
  percentDecodeOrNull(s: string): string | null {
    if (!s.includes('%')) return s
    const bytes: number[] = []
    let i = 0
    while (i < s.length) {
      const c = s[i]
      if (c === '%') {
        if (!isHex(s[i + 1]) || !isHex(s[i + 2])) return null
        bytes.push(parseInt(s.substring(i + 1, i + 3), 16))
        i += 3
      } else {
        const cp = s.codePointAt(i)!
        const n = cp > 0xffff ? 2 : 1
        if (cp < 0x80) bytes.push(cp)
        else for (const b of utf8.encode(s.substring(i, i + n))) bytes.push(b)
        i += n
      }
    }
    try {
      return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(new Uint8Array(bytes))
    } catch {
      return null
    }
  },

  /** `scheme://host[:port]` of an absolute URL (scheme and host lowercased). */
  origin(url: string): string | null {
    const c = ParsedUrl.parse(url)
    if (c == null || c.scheme == null) return null
    const scheme = c.scheme.toLowerCase()
    if (c.host == null || c.host.length === 0) return null
    const port = c.port == null ? null : longString(c.port)
    return `${scheme}://${swiftLowercase(c.host)}${port != null ? `:${port}` : ''}`
  },

  /** Lowercased host of a URL (null when it has none). */
  host(url: string): string | null {
    const parts = FoundationURL.parse(url)
    if (parts == null || parts.authority == null) return null
    const h = splitAuthority(parts.authority)?.[0]
    return h == null || h.length === 0 ? null : swiftLowercase(h)
  },

  /** Extensions dropped from a path segment before it is read as words: pages, images and documents. */
  STRIPPED_EXTENSIONS: new Set([
    'html', 'htm', 'shtml', 'xhtml', 'php', 'asp', 'aspx', 'jsp', 'cgi', 'pdf',
    'jpg', 'jpeg', 'png', 'gif', 'webp', 'avif', 'heic', 'heif', 'svg', 'bmp', 'tif', 'tiff', 'ico',
    'doc', 'docx', 'odt', 'rtf', 'txt', 'md', 'xls', 'xlsx', 'ods', 'csv', 'ppt', 'pptx', 'odp', 'key', 'pages',
    'numbers', 'epub',
  ]) as ReadonlySet<string>,
  /** Segments never used as a readable title (compared lowercased, after the extension is dropped). */
  GENERIC_SEGMENTS: new Set(['index', 'default', 'home', 'main', 'amp', 'wp-content', 'wp-includes', 'wp-admin']) as ReadonlySet<string>,
  /** Hosts whose first path segment is an account (`x.com/anthropicai/status/…` → `@anthropicai · x.com`). */
  PROFILE_HOSTS: new Set(['x.com', 'twitter.com', 'mobile.twitter.com', 'instagram.com']) as ReadonlySet<string>,
  /** First segments of `PROFILE_HOSTS` that are sections, not accounts. */
  RESERVED_PROFILE_SEGMENTS: new Set([
    'i', 'home', 'search', 'explore', 'hashtag', 'intent', 'share', 'settings', 'messages', 'notifications', 'compose',
    'login', 'signup', 'about', 'tos', 'privacy', 'p', 'reel', 'reels', 'stories', 'accounts', 'direct', 'tv',
  ]) as ReadonlySet<string>,

  /**
   * Title for a URL whose page could not be read: `"<words> · <host>"`, or `<host>` alone (port of Swift
   * `URLTools.readableTitle`; same rules, in order):
   * 0. on a `PROFILE_HOSTS` host, its first segment when it is an account name not in `RESERVED_PROFILE_SEGMENTS` → `@name`;
   * 1. the LAST path segment when it reads like words (extension of `STRIPPED_EXTENSIONS` dropped, split on `- _ + . ~`
   *    and spaces: ≥ 2 words with a letter, or one all-letter word of ≥ 4 letters; never `GENERIC_SEGMENTS`);
   * 2. the first `@name` segment;
   * 3. the nearest parent segment with ≥ 2 words (a slug), never a one-word folder;
   * 4. an Amazon product id → `Producto <ASIN>`.
   */
  readableTitle(url: string): string {
    const comps = ParsedUrl.parse(url)
    if (comps == null || comps.host == null || comps.host.length === 0) return url
    let host = swiftLowercase(comps.host)
    if (host.startsWith('www.') && graphemeCount(host) > 4) host = host.substring(4)
    const segments = swiftSplit(comps.path, isSlash).map((p) => URLTools.percentDecodeOrNull(p) ?? p)
    const titled = (text0: string, capitalize: boolean): string => {
      const text = capitalize ? capitalizeFirst(text0) : text0
      const max = HtmlMetadata.MAX_TITLE - graphemeCount(host) - 3
      const cleaned = max >= 1 ? HtmlText.clean(text, max) : null
      return `${cleaned ?? text} · ${host}`
    }
    const first = segments.length > 0 ? segments[0] : null
    if (URLTools.PROFILE_HOSTS.has(host) && first != null && !URLTools.RESERVED_PROFILE_SEGMENTS.has(swiftLowercase(first)) && isHandle(first)) {
      return titled(`@${first}`, false)
    }
    const last = segments.length > 0 ? segments[segments.length - 1] : null
    if (last != null) {
      const words = slugWords(last, true)
      if (words != null) return titled(words, true)
    }
    const handle = segments.find((s) => s.startsWith('@') && isHandle(s.substring(1)))
    if (handle !== undefined) return titled(handle, false)
    for (let k = segments.length - 2; k >= 0; k--) {
      const words = slugWords(segments[k], false)
      if (words != null) return titled(words, true)
    }
    // An id at the end (`/questions/11227809`): the word before it plus the id.
    if (segments.length >= 2 && last != null && last.length >= 1 && last.length <= 12 && isAsciiDigits(last)) {
      const words = slugWords(segments[segments.length - 2], true)
      if (words != null) return titled(`${words} ${last}`, true)
    }
    const asin = amazonProductId(host, segments)
    if (asin != null) return titled(`Producto ${asin}`, false)
    return host
  },

  /**
   * Title of a linked file from its name (last path segment, percent-decoded): with an extension in
   * `STRIPPED_EXTENSIONS` the name is read as words (`Fronalpstock_big.jpg` → `Fronalpstock big`); other names are
   * kept as they are. Null when the path has no segment.
   */
  fileTitle(url: string): string | null {
    const parsed = ParsedUrl.parse(url)
    if (parsed == null) return null
    const pieces = swiftSplit(parsed.path, isSlash)
    if (pieces.length === 0) return null
    const raw = pieces[pieces.length - 1]
    const name = URLTools.percentDecodeOrNull(raw) ?? raw
    const dot = name.lastIndexOf('.')
    if (dot < 0 || !URLTools.STRIPPED_EXTENSIONS.has(swiftLowercase(name.substring(dot + 1)))) return name
    const words = swiftSplit(name.substring(0, dot), isWordSeparator)
    if (words.length === 0) return name
    return capitalizeFirst(words.join(' '))
  },

  /** TLDs that make a scheme-less `name.tld` a link on their own (same list as Swift `URLTools.commonTLDs`). */
  COMMON_TLDS: new Set([
    'com', 'net', 'org', 'edu', 'gov', 'mil', 'int', 'info', 'biz', 'io', 'dev', 'ai', 'co', 'me', 'tv', 'ly',
    'gg', 'fm', 'to', 'xyz', 'site', 'online', 'store', 'shop', 'tech', 'blog', 'page', 'news', 'cloud', 'live',
    'studio', 'design', 'art', 'wiki', 'club', 'top', 'space', 'website', 'digital', 'media', 'network', 'link',
    'email', 'agency', 'academy', 'social', 'group', 'world', 'today', 'life', 'pro', 'cat', 'eus', 'gal',
    'es', 'mx', 'ar', 'cl', 'pe', 've', 'uy', 'ec', 'bo', 'cr', 'gt', 'hn', 'ni', 'pa', 'do', 'cu', 'sv', 'br',
    'pt', 'uk', 'de', 'fr', 'it', 'nl', 'eu', 'us', 'ca', 'au', 'nz', 'jp', 'cn', 'kr', 'in', 'ru', 'ch', 'se',
    'no', 'dk', 'fi', 'be', 'at', 'ie', 'cz', 'gr', 'tr', 'il', 'za', 'sg', 'hk', 'tw', 'vn', 'th', 'ph',
  ]) as ReadonlySet<string>,

  /** File extensions never treated as a TLD without `www.` (same list as Swift `URLTools.fileExtensions`). */
  FILE_EXTENSIONS: new Set([
    'md', 'markdown', 'txt', 'rtf', 'json', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'html', 'htm', 'css', 'scss',
    'less', 'xml', 'plist', 'yaml', 'yml', 'toml', 'ini', 'cfg', 'conf', 'env', 'py', 'rb', 'go', 'rs', 'swift',
    'kt', 'kts', 'java', 'cc', 'cpp', 'hpp', 'cs', 'mm', 'sh', 'zsh', 'bash', 'fish', 'pl', 'pm', 'php', 'sql',
    'csv', 'tsv', 'log', 'lock', 'pdf', 'png', 'jpg', 'jpeg', 'gif', 'webp', 'heic', 'svg', 'tif', 'tiff', 'bmp',
    'ico', 'zip', 'gz', 'tar', 'tgz', 'rar', 'dmg', 'pkg', 'app', 'exe', 'dll', 'so', 'dylib', 'mov', 'mp4',
    'mp3', 'wav', 'aac', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'key', 'pages', 'numbers', 'lienzo',
    'gradle', 'sum', 'mod', 'ipynb', 'lua', 'dart', 'vue', 'svelte', 'xcodeproj', 'pbxproj', 'storyboard',
    'xib', 'strings', 'entitlements', 'framework', 'bundle', 'sqlite', 'db', 'bak', 'tmp', 'old', 'orig',
  ]) as ReadonlySet<string>,
}

const YOUTUBE_HOSTS: ReadonlySet<string> = new Set(['youtube.com', 'm.youtube.com', 'music.youtube.com', 'youtube-nocookie.com', 'gaming.youtube.com'])
const YOUTUBE_ID_PATHS: ReadonlySet<string> = new Set(['shorts', 'embed', 'live', 'v', 'e'])
const WATCH_PAGE_HOSTS: ReadonlySet<string> = new Set(['youtube.com', 'www.youtube.com', 'm.youtube.com'])

/** YouTube URL recognition (port of `YouTube`). */
export const YouTube = {
  /** Video id of watch/short/embed/live/youtu.be/attribution URLs, or null. */
  videoId(raw: string): string | null {
    let s = trimSwiftWhitespaceAndNewlines(raw)
    if (!s.includes('://')) s = `https://${s}`
    const comps = ParsedUrl.parse(s)
    if (comps == null || comps.host == null) return null
    const host = comps.host.toLowerCase()
    const h = host.startsWith('www.') ? host.substring(4) : host
    const path = comps.path.split('/').filter((p) => p.length > 0).map((p) => ParsedUrl.percentDecode(p))
    const queryValue = (name: string): string | null => ParsedUrl.queryItems(comps)?.find((q) => q[0] === name)?.[1] ?? null
    let candidate: string | null = null
    if (h === 'youtu.be') {
      candidate = path.length > 0 ? path[0] : null
    } else if (YOUTUBE_HOSTS.has(h)) {
      if (path.length === 0 || path[0] === 'watch') {
        candidate = queryValue('v')
      } else if (YOUTUBE_ID_PATHS.has(path[0]) && path.length >= 2) {
        candidate = path[1]
      } else if (path[0] === 'attribution_link') {
        const u = queryValue('u')
        if (u != null) return YouTube.videoId(`https://www.youtube.com${u}`)
      }
    }
    if (candidate == null) return null
    return YouTube.isValidId(candidate) ? candidate : null
  },

  isValidId(id: string): boolean {
    return id.length === 11 && /^[A-Za-z0-9_-]+$/.test(id)
  },

  watchURL(id: string): string {
    return `https://www.youtube.com/watch?v=${id}`
  },
  /** Hosts whose page is a real watch page (a redirect elsewhere, e.g. `consent.youtube.com`, is not). */
  isWatchPageHost(host: string): boolean {
    return WATCH_PAGE_HOSTS.has(swiftLowercase(host))
  },
  embedURL(id: string): string {
    return `https://www.youtube-nocookie.com/embed/${id}`
  },
  /** `hqdefault.jpg` (480×360, always exists): the placeholder thumbnail and the preview fallback. */
  thumbnailURL(id: string): string {
    return `https://i.ytimg.com/vi/${id}/hqdefault.jpg`
  },
  /** Title of a video whose own title cannot be read (removed, private or invalid id): `Video de YouTube · <id>`. */
  derivedTitle(id: string): string {
    return `Video de YouTube · ${id}`
  },
  /** `maxresdefault.jpg` (1280×720; missing for many videos, Shorts in particular). */
  maxResThumbnailURL(id: string): string {
    return `https://i.ytimg.com/vi/${id}/maxresdefault.jpg`
  },
  /** oEmbed endpoint for a video (title, `author_name` = channel). */
  oEmbedURL(id: string): string {
    return `https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D${id}`
  },
}

const ARXIV_HOSTS: ReadonlySet<string> = new Set(['arxiv.org', 'www.arxiv.org', 'export.arxiv.org'])
const ARXIV_NEW_STYLE = /^[0-9]{4}\.[0-9]{4,5}(v[0-9]+)?$/
const ARXIV_OLD_STYLE = /^[a-z-]+(\.[A-Z]{2})?\/[0-9]{7}(v[0-9]+)?$/

/** arXiv paper URLs (`/abs/<id>`, `/pdf/<id>[.pdf]`) on arxiv.org, www.arxiv.org and export.arxiv.org. */
export const ArXiv = {
  /**
   * Paper id with optional version: new style `2306.00001`, `2306.00001v2`, or old style `hep-th/9901001`,
   * `math.GT/0309136v1`. Null for other URLs.
   */
  paperId(url: string): string | null {
    const c = ParsedUrl.parse(url)
    if (c == null || c.host == null) return null
    if (!ARXIV_HOSTS.has(swiftLowercase(c.host))) return null
    const parts = swiftSplit(ParsedUrl.percentDecode(c.path), isSlash)
    if (parts.length < 2 || (parts[0] !== 'abs' && parts[0] !== 'pdf')) return null
    let id = parts.slice(1).join('/')
    if (parts[0] === 'pdf' && swiftLowercase(id).endsWith('.pdf')) id = id.substring(0, id.length - 4)
    if (!ARXIV_NEW_STYLE.test(id) && !ARXIV_OLD_STYLE.test(id)) return null
    return id
  },

  /** True for `/pdf/` URLs. */
  isPDF(url: string): boolean {
    const c = ParsedUrl.parse(url)
    return c != null && ParsedUrl.percentDecode(c.path).startsWith('/pdf/')
  },

  absURL(id: string): string {
    return `https://arxiv.org/abs/${id}`
  },
  pdfURL(id: string): string {
    return `https://arxiv.org/pdf/${id}`
  },

  /**
   * `citation_author` values as a summary: `"Last, First"` becomes `"First Last"`; at most 5 names joined with
   * `", "`, then `" et al."` when there are more. Null for no authors.
   */
  authorsSummary(authors: readonly string[]): string | null {
    const names: string[] = []
    for (const raw of authors) {
      const a = HtmlText.collapse(raw)
      if (a.length === 0) continue
      const parts = a.split(', ')
      names.push(parts.length === 2 ? `${parts[1]} ${parts[0]}` : a)
    }
    if (names.length === 0) return null
    return names.slice(0, 5).join(', ') + (names.length > 5 ? ' et al.' : '')
  },
}

/**
 * Network switch: `LIENZO_NO_NETWORK=1` (or `true`) in an environment map turns off every request the core
 * makes (link previews, image downloads), so tests and offline runs never reach the network. A browser has no
 * process environment: callers pass their own settings.
 */
export const NetworkPolicy = {
  /** False when `LIENZO_NO_NETWORK` is `1` / `true` (case-insensitive) in `environment`. */
  isEnabled(environment: { readonly [name: string]: string | undefined } = {}): boolean {
    const value = trimSwiftWhitespace(environment.LIENZO_NO_NETWORK ?? '').toLowerCase()
    return !(value === '1' || value === 'true')
  },
}

/** Metadata of a web page (the text part of a link preview). */
export interface LinkMetadata {
  url: string
  title: string | null
  summary: string | null
  imageURL: string | null
  siteName: string | null
  /** YouTube video id when the URL is a video. */
  videoId: string | null
  /** YouTube channel (oEmbed `author_name`). */
  channel: string | null
  /** Mime type of the page (`text/html`, `application/pdf`, …). */
  contentType: string | null
}

export function linkMetadataToJson(m: LinkMetadata): JsonObject {
  return jsonObject({
    url: m.url, title: m.title, summary: m.summary, imageURL: m.imageURL, siteName: m.siteName, videoId: m.videoId,
    channel: m.channel, contentType: m.contentType,
  })
}

export const LinkMetadata = {
  make(url: string, fields: Partial<Omit<LinkMetadata, 'url'>> = {}): LinkMetadata {
    return {
      url, title: fields.title ?? null, summary: fields.summary ?? null, imageURL: fields.imageURL ?? null,
      siteName: fields.siteName ?? null, videoId: fields.videoId ?? null, channel: fields.channel ?? null,
      contentType: fields.contentType ?? null,
    }
  },

  /** Title, summary, image and site name of an HTML page (`HtmlMetadata.parse`; site name falls back to the host). */
  parse(html: string, baseURL: string | null): LinkMetadata {
    const m = HtmlMetadata.parse(html, baseURL)
    const siteName = m.siteName ?? (baseURL == null ? null : ParsedUrl.parse(baseURL)?.host ?? null)
    return LinkMetadata.make(baseURL ?? '', { title: m.title, summary: m.summary, imageURL: m.imageURL, siteName })
  },

  /** Decodes HTML entities (`HtmlText.decodeEntities`). */
  decodeEntities(s: string): string {
    return HtmlText.decodeEntities(s)
  },
}
