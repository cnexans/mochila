// Port of LienzoCore's text semantics (`SwiftText.kt`).
//
// Text helpers reproducing the Swift/Foundation semantics LienzoCore relies on, so titles, snippets and
// messages are identical on every platform:
// - Swift `String.count`/`prefix` count grapheme clusters (an emoji is one character);
// - `"\r\n"` is ONE Swift character, so LienzoCore normalizes line endings before splitting lines;
// - `CharacterSet.whitespaces` = Unicode Zs + tab + U+200B; `.whitespacesAndNewlines` adds U+000A–U+000D, U+0085, U+2028/2029;
// - `Double.description` ("20000000.0", "1e+20", "1e-05").
//
// Strings are UTF-16 (as on the JVM). Predicates taking a "char" take a UTF-16 code unit (`charCodeAt`) unless
// they say code point.

const ZS = /^\p{Zs}$/u
const WHITE_SPACE = /^\p{White_Space}$/u
const ALPHABETIC = /^\p{Alphabetic}$/u
const LETTER = /^\p{L}$/u
const ALNUM = /^[\p{L}\p{M}\p{N}]$/u
const MN_ME = /^[\p{Mn}\p{Me}]$/u

/** `CharacterSet.whitespaces`: Unicode Zs + tab + U+200B ZERO WIDTH SPACE (Foundation includes it). */
export function isSwiftWhitespace(c: number): boolean {
  if (c === 0x09 || c === 0x20 || c === 0x200b) return true
  if (c < 0x80) return false
  return ZS.test(String.fromCharCode(c))
}

export function isSwiftNewline(c: number): boolean {
  return (c >= 0x0a && c <= 0x0d) || c === 0x85 || c === 0x2028 || c === 0x2029
}

/** `trim { predicate }` over UTF-16 code units. */
export function trimWhere(s: string, predicate: (c: number) => boolean): string {
  let start = 0
  let end = s.length
  while (start < end && predicate(s.charCodeAt(start))) start++
  while (end > start && predicate(s.charCodeAt(end - 1))) end--
  return start === 0 && end === s.length ? s : s.substring(start, end)
}

/** `trimStart { predicate }` over UTF-16 code units. */
export function trimStartWhere(s: string, predicate: (c: number) => boolean): string {
  let start = 0
  while (start < s.length && predicate(s.charCodeAt(start))) start++
  return start === 0 ? s : s.substring(start)
}

/** `trimEnd { predicate }` over UTF-16 code units. */
export function trimEndWhere(s: string, predicate: (c: number) => boolean): string {
  let end = s.length
  while (end > 0 && predicate(s.charCodeAt(end - 1))) end--
  return end === s.length ? s : s.substring(0, end)
}

/** `trimmingCharacters(in: .whitespaces)` */
export function trimSwiftWhitespace(s: string): string {
  return trimWhere(s, isSwiftWhitespace)
}

/** `trimmingCharacters(in: .whitespacesAndNewlines)` */
export function trimSwiftWhitespaceAndNewlines(s: string): string {
  return trimWhere(s, (c) => isSwiftWhitespace(c) || isSwiftNewline(c))
}

/**
 * Kotlin `Char.isWhitespace()`: Unicode space separators (Zs, Zl, Zp) and the ASCII controls U+0009–U+000D,
 * U+001C–U+001F. (Unlike Java's `Character.isWhitespace`, the no-break spaces count.)
 */
export function isKotlinWhitespace(c: number): boolean {
  if (c === 0x20 || (c >= 0x09 && c <= 0x0d) || (c >= 0x1c && c <= 0x1f)) return true
  if (c < 0x80) return false
  return c === 0x2028 || c === 0x2029 || ZS.test(String.fromCharCode(c))
}

/** Kotlin `String.trim()`. */
export function trimKotlin(s: string): string {
  return trimWhere(s, isKotlinWhitespace)
}

/** Kotlin `Char.isLetter()` for a UTF-16 code unit (general category L*). */
export function isKotlinLetter(c: number): boolean {
  if (c < 0x80) return (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a)
  return LETTER.test(String.fromCharCode(c))
}

/** Swift `Character.isWhitespace` (Unicode White_Space). */
export function isUnicodeWhitespace(c: number): boolean {
  return isKotlinWhitespace(c) || c === 0x85
}

/** Unicode `White_Space` property of a code point. */
export function isWhiteSpaceProperty(cp: number): boolean {
  return WHITE_SPACE.test(String.fromCodePoint(cp))
}

let segmenter: Intl.Segmenter | null = null
function graphemeSegmenter(): Intl.Segmenter {
  return (segmenter ??= new Intl.Segmenter(undefined, { granularity: 'grapheme' }))
}

/** True when every UTF-16 unit is below U+0300 and not `\r` (then each unit is one grapheme cluster). */
function isSimpleText(s: string): boolean {
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i)
    if (c >= 0x300 || c === 0x0d) return false
  }
  return true
}

/** Number of grapheme clusters (Swift `String.count`). */
export function graphemeCount(s: string): number {
  if (isSimpleText(s)) return s.length
  return graphemeEnds(s, Number.MAX_SAFE_INTEGER).length
}

/** First `n` grapheme clusters (Swift `String.prefix(n)`). */
export function graphemePrefix(s: string, n: number): string {
  if (n <= 0) return ''
  if (isSimpleText(s)) return s.length <= n ? s : s.substring(0, n)
  const ends = graphemeEnds(s, n)
  return ends.length === 0 ? '' : s.substring(0, ends[ends.length - 1])
}

/** The grapheme clusters of the string (Swift `Array(string)`). */
export function graphemes(s: string): string[] {
  if (isSimpleText(s)) return s.split('')
  let start = 0
  return graphemeEnds(s, Number.MAX_SAFE_INTEGER).map((end) => {
    const g = s.substring(start, end)
    start = end
    return g
  })
}

/** Swift `Character.isLetter`: the first scalar is Alphabetic. */
export function isSwiftLetter(character: string): boolean {
  if (character.length === 0) return false
  return ALPHABETIC.test(String.fromCodePoint(character.codePointAt(0)!))
}

/**
 * End offsets of the first `limit` grapheme clusters of `s`, as Swift (Unicode 15.1+) splits them. Engines whose
 * ICU predates Unicode 15.1 have no rule GB9c, which keeps Indic conjuncts together (क + ् + ष is ONE character
 * in Swift): boundaries are merged where GB9c applies (a no-op on newer engines, which never break there).
 */
function graphemeEnds(s: string, limit: number): number[] {
  let checkConjuncts = false
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i)
    if (c >= 0x0900 && c <= 0x0d7f) { checkConjuncts = true; break }
  }
  const ends: number[] = []
  for (const seg of graphemeSegmenter().segment(s)) {
    const next = seg.index + seg.segment.length
    if (checkConjuncts && next < s.length && joinsIndicConjunct(s, next)) continue
    ends.push(next)
    if (ends.length >= limit) break
  }
  return ends
}

function codePointBefore(s: string, i: number): number {
  const low = s.charCodeAt(i - 1)
  if (low >= 0xdc00 && low <= 0xdfff && i >= 2) {
    const high = s.charCodeAt(i - 2)
    if (high >= 0xd800 && high <= 0xdbff) return (high - 0xd800) * 0x400 + (low - 0xdc00) + 0x10000
  }
  return low
}

/**
 * GB9c: `\p{InCB=Consonant} [\p{InCB=Extend}\p{InCB=Linker}]* \p{InCB=Linker} [\p{InCB=Extend}\p{InCB=Linker}]* ×
 * \p{InCB=Consonant}`: no break at `offset`.
 */
function joinsIndicConjunct(s: string, offset: number): boolean {
  if (!isInCBConsonant(s.codePointAt(offset)!)) return false
  let i = offset
  let sawLinker = false
  while (i > 0) {
    const cp = codePointBefore(s, i)
    i -= cp > 0xffff ? 2 : 1
    if (isInCBLinker(cp)) sawLinker = true
    else if (isInCBExtend(cp)) { /* keep scanning */ }
    else return sawLinker && isInCBConsonant(cp)
  }
  return false
}

/** `Indic_Conjunct_Break=Linker`: the viramas of Bengali, Devanagari, Gujarati, Malayalam, Oriya and Telugu. */
function isInCBLinker(cp: number): boolean {
  return cp === 0x094d || cp === 0x09cd || cp === 0x0acd || cp === 0x0b4d || cp === 0x0c4d || cp === 0x0d4d
}

const IN_CB_CONSONANT: ReadonlyArray<readonly [number, number]> = [
  [0x0915, 0x0939], [0x0958, 0x095f], [0x0978, 0x097f],
  [0x0995, 0x09a8], [0x09aa, 0x09b0], [0x09b2, 0x09b2], [0x09b6, 0x09b9], [0x09dc, 0x09dd], [0x09df, 0x09df], [0x09f0, 0x09f1],
  [0x0a95, 0x0aa8], [0x0aaa, 0x0ab0], [0x0ab2, 0x0ab3], [0x0ab5, 0x0ab9], [0x0af9, 0x0af9],
  [0x0b15, 0x0b28], [0x0b2a, 0x0b30], [0x0b32, 0x0b33], [0x0b35, 0x0b39], [0x0b5c, 0x0b5d], [0x0b5f, 0x0b5f], [0x0b71, 0x0b71],
  [0x0c15, 0x0c28], [0x0c2a, 0x0c39], [0x0c58, 0x0c5a],
  [0x0d15, 0x0d3a],
]

/** `Indic_Conjunct_Break=Consonant` (DerivedCoreProperties.txt, Unicode 15.1). */
function isInCBConsonant(cp: number): boolean {
  if (cp < 0x0915 || cp > 0x0d3a) return false
  for (const [a, b] of IN_CB_CONSONANT) if (cp >= a && cp <= b) return true
  return false
}

/** `Indic_Conjunct_Break=Extend`: combining marks (nukta, signs) and ZWJ, other than the linkers. */
function isInCBExtend(cp: number): boolean {
  if (cp === 0x200d) return true
  if (isInCBLinker(cp)) return false
  return MN_ME.test(String.fromCodePoint(cp))
}

/**
 * `text` with Windows (`\r\n`) and old Mac (`\r`) line endings turned into `\n` (LienzoCore's
 * `MarkdownText.normalizeLineEndings`; every line-based helper normalizes first).
 */
export function normalizeLineEndings(text: string): string {
  return text.indexOf('\r') < 0 ? text : text.replace(/\r\n?/g, '\n')
}

/** True when the text contains a line break (`\n` or `\r`): `MarkdownText.containsLineBreak`. */
export function containsLineBreak(text: string): boolean {
  return text.indexOf('\n') >= 0 || text.indexOf('\r') >= 0
}

/** `MarkdownText.lines`: the lines of the text after `normalizeLineEndings`. */
export function splitLines(s: string, omittingEmpty: boolean): string[] {
  const parts = normalizeLineEndings(s).split('\n')
  return omittingEmpty ? parts.filter((p) => p.length > 0) : parts
}

function isAscii(s: string): boolean {
  for (let i = 0; i < s.length; i++) if (s.charCodeAt(i) >= 0x80) return false
  return true
}

/**
 * Swift `String.lowercased()`: the full lowercase mapping of each code point on its own. Unlike JavaScript's
 * `toLowerCase()` there is no context: a final capital sigma becomes `σ`, never `ς`.
 */
export function swiftLowercase(s: string): string {
  if (isAscii(s)) return s.toLowerCase()
  let out = ''
  for (const ch of s) out += ch.toLowerCase() // one code point at a time: no casing context
  return out
}

/**
 * Comparison key for titles: two strings have the same key when Swift's `a.lowercased() == b.lowercased()`
 * holds. Swift `==` compares strings by Unicode canonical equivalence (precomposed `ó` U+00F3 equals `o` +
 * U+0301), so the key is the canonical decomposition (NFD) of the Swift lowercase mapping.
 */
export function titleKey(s: string): string {
  const lower = swiftLowercase(s)
  if (isAscii(lower)) return lower
  return lower.normalize('NFD')
}

/** Swift `Double.description`. */
export function swiftDouble(d: number): string {
  if (Number.isNaN(d)) return 'nan'
  if (!Number.isFinite(d)) return d > 0 ? 'inf' : '-inf'
  if (d === 0) return Object.is(d, -0) ? '-0.0' : '0.0'
  const sign = d < 0 ? '-' : ''
  // Shortest round-trip digits: "d.ddde±x".
  const [mantissa, exponent] = Math.abs(d).toExponential().split('e')
  const digits = mantissa.replace('.', '')
  const exp10 = Number(exponent)
  if (exp10 < -4 || exp10 >= 16) {
    const m = digits.length > 1 ? `${digits[0]}.${digits.substring(1)}` : digits
    const e = Math.abs(exp10)
    return `${sign}${m}e${exp10 < 0 ? '-' : '+'}${e < 10 ? `0${e}` : e}`
  }
  const pointPos = exp10 + 1 // value = 0.<digits> * 10^pointPos
  if (pointPos <= 0) return `${sign}0.${'0'.repeat(-pointPos)}${digits}`
  if (pointPos >= digits.length) return `${sign}${digits}${'0'.repeat(pointPos - digits.length)}.0`
  return `${sign}${digits.substring(0, pointPos)}.${digits.substring(pointPos)}`
}

const DECIMAL_FLOAT = /^[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$/

/** Swift `Double(String)`: decimal floats, `inf`/`nan`; no surrounding whitespace allowed. */
export function swiftParseDouble(s: string): number | null {
  if (s.length === 0 || isKotlinWhitespace(s.charCodeAt(0)) || isKotlinWhitespace(s.charCodeAt(s.length - 1))) return null
  switch (s.toLowerCase()) {
    case 'inf': case '+inf': case 'infinity': case '+infinity': return Infinity
    case '-inf': case '-infinity': return -Infinity
    case 'nan': case '+nan': case '-nan': return NaN
  }
  if (!DECIMAL_FLOAT.test(s)) return null
  return Number(s)
}

export const INT_MAX = 2147483647
export const INT_MIN = -2147483648

/** `Int(clamping:)` for doubles as LienzoCore does it: NaN -> 0, out of range clamped (32-bit, as the Kotlin core). */
export function clampToInt(d: number): number {
  if (Number.isNaN(d)) return 0
  if (d >= INT_MAX) return INT_MAX
  if (d <= INT_MIN) return INT_MIN
  return Math.trunc(d)
}

/** Unicode alphanumerics as Foundation's `CharacterSet.alphanumerics` (L*, M*, N*), for a code point. */
export function isFoundationAlphanumeric(cp: number): boolean {
  if (cp < 0x80) return (cp >= 0x30 && cp <= 0x39) || (cp >= 0x41 && cp <= 0x5a) || (cp >= 0x61 && cp <= 0x7a)
  return ALNUM.test(String.fromCodePoint(cp))
}

let lastNow = 0

/** Monotonic wall clock in unix seconds: strictly increasing within the process (1 µs steps on ties). */
export const LienzoClock = {
  now(): number {
    let t = Date.now() / 1000
    if (t <= lastNow) t = lastNow + 1e-6
    lastNow = t
    return t
  },
}

/**
 * Regex class bodies (to put inside `[...]` of a `u`-flag regex) giving `\w`, `\s` and `\d` the Unicode semantics
 * of ICU (NSRegularExpression in the Swift core; `UNICODE_CHARACTER_CLASS` on the JVM).
 */
export const UNICODE_W = '\\p{Alphabetic}\\p{M}\\p{Nd}\\p{Pc}\\u200C\\u200D'
export const UNICODE_S = '\\p{White_Space}'
export const UNICODE_D = '\\p{Nd}'

const DECIMAL_DIGIT = /^\p{Nd}$/u

/** Kotlin `Char.isDigit()` for a UTF-16 code unit (general category Nd). */
export function isKotlinDigit(c: number): boolean {
  if (c < 0x80) return c >= 0x30 && c <= 0x39
  return DECIMAL_DIGIT.test(String.fromCharCode(c))
}
