// Port of LienzoCore `JSONValue` / `Json.kt`.
import { LienzoError } from './errors'
import { clampToInt, swiftDouble, swiftParseDouble } from './swiftText'

/**
 * A dynamically typed JSON value (change snapshots, plans, archives): a plain JavaScript value.
 *
 * Objects keep insertion order in memory; encoding always sorts keys (like `LienzoJSON.encoder`), so the
 * text written by every implementation for the same value is stable and each decodes the others' output.
 */
export type JsonValue = null | boolean | number | string | JsonValue[] | { [key: string]: JsonValue }
export type JsonObject = { [key: string]: JsonValue }

/** True for the object form (not null, not an array). */
export function isJsonObject(v: unknown): v is JsonObject {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

/** `v[key]` for objects (own properties only); `undefined` when `v` is not an object or has no such key. */
export function jsonGet(v: JsonValue | undefined, key: string): JsonValue | undefined {
  if (!isJsonObject(v)) return undefined
  return Object.prototype.hasOwnProperty.call(v, key) ? v[key] : undefined
}

/** Sets an own property (`__proto__` included, which plain assignment would turn into the prototype). */
export function jsonSet(o: JsonObject, key: string, value: JsonValue): void {
  if (key === '__proto__') Object.defineProperty(o, key, { value, writable: true, enumerable: true, configurable: true })
  else o[key] = value
}

const TWO_63 = 9223372036854775808

/** Strings as-is; numbers and bools stringified (integral numbers without fraction). */
export function stringValue(v: JsonValue | undefined): string | null {
  if (typeof v === 'string') return v
  if (typeof v === 'number') {
    if (Number.isInteger(v)) {
      // A 64-bit integer conversion, saturating.
      if (v >= TWO_63) return '9223372036854775807'
      if (v <= -TWO_63) return '-9223372036854775808'
      return BigInt(v).toString()
    }
    return swiftDouble(v)
  }
  if (typeof v === 'boolean') return v ? 'true' : 'false'
  return null
}

export function doubleValue(v: JsonValue | undefined): number | null {
  if (typeof v === 'number') return v
  if (typeof v === 'string') return swiftParseDouble(v)
  return null
}

export function boolValue(v: JsonValue | undefined): boolean | null {
  if (typeof v === 'boolean') return v
  if (typeof v === 'number') return v !== 0
  if (typeof v === 'string') {
    switch (v.toLowerCase()) {
      case 'true': case '1': case 'yes': return true
      case 'false': case '0': case 'no': return false
    }
  }
  return null
}

export function arrayValue(v: JsonValue | undefined): JsonValue[] | null {
  return Array.isArray(v) ? v : null
}

export function objectValue(v: JsonValue | undefined): JsonObject | null {
  return isJsonObject(v) ? v : null
}

/** Builds a JSON object, dropping null and undefined values (like Swift `Codable` omitting nil optionals). */
export function jsonObject(fields: { [key: string]: JsonValue | undefined }): JsonObject {
  const o: JsonObject = {}
  for (const k of Object.keys(fields)) {
    const v = fields[k]
    if (v != null) jsonSet(o, k, v)
  }
  return o
}

/** Deepest nesting of arrays/objects accepted, as Foundation's JSON parser (deeper input is `invalid`). */
export const JSON_MAX_DEPTH = 512

/** Integral values within ±9e15 are written without a fraction (as `JSONValue` does); others as Swift writes doubles. */
export function formatNumber(d: number): string {
  if (!Number.isFinite(d)) throw new Error(`JSON cannot encode ${d}`)
  if (Number.isInteger(d) && Math.abs(d) < 9.0e15) return Object.is(d, -0) ? '0' : String(d)
  return swiftDouble(d)
}

function writeString(s: string, out: string[]): void {
  let r = '"'
  let from = 0
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i)
    let esc: string | null = null
    switch (c) {
      case 0x22: esc = '\\"'; break
      case 0x5c: esc = '\\\\'; break
      case 0x0a: esc = '\\n'; break
      case 0x0d: esc = '\\r'; break
      case 0x09: esc = '\\t'; break
      case 0x08: esc = '\\b'; break
      case 0x0c: esc = '\\f'; break
      default: if (c < 0x20) esc = `\\u${c.toString(16).padStart(4, '0')}`
    }
    if (esc != null) {
      r += s.substring(from, i) + esc
      from = i + 1
    }
  }
  out.push(from === 0 ? `${r}${s}"` : `${r}${s.substring(from)}"`)
}

function newline(out: string[], indent: number): void {
  out.push('\n', '  '.repeat(indent))
}

function write(v: JsonValue | undefined, out: string[], pretty: boolean, indent: number): void {
  if (v === null || v === undefined) { out.push('null'); return }
  switch (typeof v) {
    case 'boolean': out.push(v ? 'true' : 'false'); return
    case 'number': out.push(formatNumber(v)); return
    case 'string': writeString(v, out); return
  }
  if (Array.isArray(v)) {
    if (v.length === 0) { out.push('[]'); return }
    out.push('[')
    for (let i = 0; i < v.length; i++) {
      if (i > 0) out.push(',')
      if (pretty) newline(out, indent + 1)
      write(v[i], out, pretty, indent + 1)
    }
    if (pretty) newline(out, indent)
    out.push(']')
    return
  }
  // Keys in UTF-16 code unit order; fields whose value is `undefined` are dropped.
  const keys = Object.keys(v).filter((k) => v[k] !== undefined).sort()
  if (keys.length === 0) { out.push('{}'); return }
  out.push('{')
  for (let i = 0; i < keys.length; i++) {
    if (i > 0) out.push(',')
    if (pretty) newline(out, indent + 1)
    writeString(keys[i], out)
    out.push(pretty ? ' : ' : ':')
    write(v[keys[i]], out, pretty, indent + 1)
  }
  if (pretty) newline(out, indent)
  out.push('}')
}

/** Compact (pretty = false) or 2-space indented JSON, keys sorted, slashes not escaped. */
export function encodeJson(value: JsonValue | undefined, pretty = false): string {
  const out: string[] = []
  write(value, out, pretty, 0)
  return out.join('')
}

/** Parses JSON text; throws `LienzoError` (`invalid`) on malformed input. */
export function parseJson(text: string): JsonValue {
  return new JsonParser(text).parseDocument()
}

/**
 * Parses a JSON document given as bytes, decoded like Foundation's `JSONDecoder` does (`JsonText`): UTF-8,
 * UTF-16 or UTF-32 detected from a byte order mark or the null bytes of the first characters, and invalid
 * byte sequences rejected (`invalid`) instead of being replaced by U+FFFD.
 */
export function parseJsonBytes(bytes: Uint8Array): JsonValue {
  return new JsonParser(JsonText.decode(bytes)).parseDocument(false)
}

/** Same names as the Kotlin `Json` object. */
export const Json = {
  parse(input: string | Uint8Array): JsonValue {
    return typeof input === 'string' ? parseJson(input) : parseJsonBytes(input)
  },
  encode: encodeJson,
  formatNumber,
  maxDepth: JSON_MAX_DEPTH,
}

export interface JsonTextEncoding {
  /** `UTF-8`, `UTF-16LE`, `UTF-16BE`, `UTF-32LE` or `UTF-32BE`. */
  charset: string
  bomLength: number
  unitSize: number
}

/**
 * Text encoding of JSON bytes, detected like Foundation's `JSONDecoder` (so a `.lienzo` saved by a Windows editor
 * as "Unicode" decodes on every platform): a byte order mark selects UTF-8 (`EF BB BF`), UTF-32BE (`00 00 FE FF`),
 * UTF-16LE (`FF FE`, which also catches a UTF-32LE mark: its text then fails to parse, as on Swift) or UTF-16BE
 * (`FE FF`); without one, the null bytes of the first four bytes pick UTF-32BE (`00 00 00 x`), UTF-32LE
 * (`x 00 00 00`), UTF-16BE (`00 x 00 y`) or UTF-16LE (`x 00 y 00`); anything else is UTF-8. Decoding is strict
 * (malformed sequences and unpaired surrogates are `invalid`), except that an incomplete last UTF-16/32 code unit
 * is ignored, as Foundation does.
 */
export const JsonText = {
  detect(b: Uint8Array, count: number = b.length): JsonTextEncoding {
    const enc = (charset: string, bomLength: number, unitSize: number): JsonTextEncoding => ({ charset, bomLength, unitSize })
    if (count >= 3 && b[0] === 0xef && b[1] === 0xbb && b[2] === 0xbf) return enc('UTF-8', 3, 1)
    if (count >= 4 && b[0] === 0 && b[1] === 0 && b[2] === 0xfe && b[3] === 0xff) return enc('UTF-32BE', 4, 4)
    if (count >= 2 && b[0] === 0xff && b[1] === 0xfe) return enc('UTF-16LE', 2, 2)
    if (count >= 2 && b[0] === 0xfe && b[1] === 0xff) return enc('UTF-16BE', 2, 2)
    if (count >= 4) {
      const z = [b[0] === 0, b[1] === 0, b[2] === 0, b[3] === 0]
      if (z[0] && z[1] && z[2]) return enc('UTF-32BE', 0, 4)
      if (z[1] && z[2] && z[3]) return enc('UTF-32LE', 0, 4)
      if (z[0] && z[2]) return enc('UTF-16BE', 0, 2)
      if (z[1] && z[3]) return enc('UTF-16LE', 0, 2)
      return enc('UTF-8', 0, 1)
    }
    if (count >= 2 && b[0] === 0) return enc('UTF-16BE', 0, 2)
    if (count >= 2 && b[1] === 0) return enc('UTF-16LE', 0, 2)
    return enc('UTF-8', 0, 1)
  },

  /** Decodes a whole document (`invalid` on malformed text). */
  decode(bytes: Uint8Array): string {
    const e = JsonText.detect(bytes)
    let end = bytes.length
    end -= (end - e.bomLength) % e.unitSize
    const body = bytes.subarray(e.bomLength, end)
    const text = e.unitSize === 1 ? decodeUtf8Strict(body) : e.unitSize === 2 ? decodeUtf16Strict(body, e.charset === 'UTF-16LE') : decodeUtf32Strict(body, e.charset === 'UTF-32LE')
    if (text == null) throw new LienzoError('invalid', `malformed JSON: the text is not valid ${e.charset}`)
    return text
  },
}

/** Strict UTF-8 (a byte order mark is kept as U+FEFF); null when malformed. */
export function decodeUtf8Strict(bytes: Uint8Array): string | null {
  try {
    return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)
  } catch {
    return null
  }
}

const CHUNK = 8192

function decodeUtf16Strict(b: Uint8Array, littleEndian: boolean): string | null {
  const n = b.length >> 1
  const units = new Uint16Array(n)
  for (let i = 0; i < n; i++) units[i] = littleEndian ? b[2 * i] | (b[2 * i + 1] << 8) : (b[2 * i] << 8) | b[2 * i + 1]
  for (let i = 0; i < n; i++) {
    const u = units[i]
    if (u >= 0xd800 && u <= 0xdbff) {
      const low = i + 1 < n ? units[i + 1] : 0
      if (low < 0xdc00 || low > 0xdfff) return null
      i++
    } else if (u >= 0xdc00 && u <= 0xdfff) return null
  }
  const parts: string[] = []
  for (let i = 0; i < n; i += CHUNK) parts.push(String.fromCharCode(...units.subarray(i, Math.min(n, i + CHUNK))))
  return parts.join('')
}

function decodeUtf32Strict(b: Uint8Array, littleEndian: boolean): string | null {
  const n = b.length >> 2
  const parts: string[] = []
  let chunk: number[] = []
  for (let i = 0; i < n; i++) {
    const o = 4 * i
    const cp = littleEndian
      ? (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16)) + b[o + 3] * 0x1000000
      : b[o] * 0x1000000 + ((b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3])
    if (cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)) return null
    chunk.push(cp)
    if (chunk.length >= CHUNK) { parts.push(String.fromCodePoint(...chunk)); chunk = [] }
  }
  if (chunk.length > 0) parts.push(String.fromCodePoint(...chunk))
  return parts.join('')
}

/**
 * Integer literals that fit a signed 64-bit integer although their `Double` is ±2^63 (`9223372036854775807`
 * decodes as a Swift `Int`, `9223372036854775808` does not, and both are the same number): the keys of each
 * parsed object holding one. Everything else about "fits 64 bits" follows from the number itself.
 */
const int64Literals = new WeakMap<object, Set<string>>()

const MIN_INT64 = -(2n ** 63n)
const MAX_INT64 = 2n ** 63n - 1n

/** Groups: 1 = integer and fraction digits, 2 = fraction, 3 = exponent. */
const NUMBER_GRAMMAR = /^-?((?:0|[1-9][0-9]*)(\.[0-9]+)?)([eE][+-]?[0-9]+)?$/

/**
 * Recursive-descent JSON parser (RFC 8259, nesting limited to `JSON_MAX_DEPTH`) over a string. Besides whole
 * documents (`parseDocument`) it reads values piece by piece (`beginObject` / `nextKey`, `beginArray` /
 * `hasNextElement`).
 */
export class JsonParser {
  private readonly s: string
  private i = 0
  private depth = 0
  private first: boolean[] = []
  /** Set by `parseNumber` when the literal just read needs the `int64Literals` mark. */
  private lastFitsInt64 = false

  constructor(text: string) {
    this.s = text
  }

  /** Offset (UTF-16 units) of the next character. */
  get offset(): number {
    return this.i
  }

  private peek(): number {
    return this.i < this.s.length ? this.s.charCodeAt(this.i) : -1
  }

  private next(): number {
    return this.i < this.s.length ? this.s.charCodeAt(this.i++) : -1
  }

  fail(msg: string): never {
    throw new LienzoError('invalid', `malformed JSON: ${msg} at offset ${this.i}`)
  }

  /** `skipBom`: skip a leading U+FEFF (text input; byte input already dropped its mark in `JsonText`). */
  parseDocument(skipBom = true): JsonValue {
    if (skipBom) this.skipByteOrderMark()
    this.skipWs()
    const v = this.parseValue()
    this.expectEnd()
    return v
  }

  /**
   * Skips a leading UTF-8 byte order mark (U+FEFF, written by Windows editors), which Foundation's
   * `JSONDecoder` accepts. Call it once, before the first token of a document.
   */
  skipByteOrderMark(): void {
    if (this.i === 0 && this.peek() === 0xfeff) this.i++
  }

  /** Only whitespace may follow. */
  expectEnd(): void {
    this.skipWs()
    if (this.peek() >= 0) this.fail('trailing characters')
  }

  skipWs(): void {
    for (;;) {
      const c = this.peek()
      if (c === 0x20 || c === 0x0a || c === 0x0d || c === 0x09) this.i++
      else return
    }
  }

  /** The next non-whitespace character (not consumed), or -1 at the end. */
  peekToken(): number {
    this.skipWs()
    return this.peek()
  }

  /** Enters an array/object: a recursive-descent parser must not overflow the stack on crafted input. */
  private enter(): void {
    if (++this.depth > JSON_MAX_DEPTH) this.fail(`too many nested arrays or dictionaries (more than ${JSON_MAX_DEPTH})`)
  }

  parseValue(): JsonValue {
    this.lastFitsInt64 = false
    const c = this.peek()
    if (c < 0) this.fail('unexpected end')
    switch (c) {
      case 0x7b: return this.parseObject()
      case 0x5b: return this.parseArray()
      case 0x22: return this.parseString()
      case 0x74: return this.literal('true', true)
      case 0x66: return this.literal('false', false)
      case 0x6e: return this.literal('null', null)
    }
    if (c === 0x2d || (c >= 0x30 && c <= 0x39)) return this.parseNumber()
    return this.fail(`unexpected '${String.fromCharCode(c)}'`)
  }

  private literal<T extends JsonValue>(word: string, v: T): T {
    for (let k = 0; k < word.length; k++) {
      if (this.peek() !== word.charCodeAt(k)) this.fail(`expected ${word}`)
      this.i++
    }
    return v
  }

  // Containers, piece by piece: `beginObject`, then `nextKey` until null (each key followed by one value),
  // or `beginArray`, then `hasNextElement` before each element.

  /** Consumes `{` (the next token must be one). */
  beginObject(): void {
    if (this.peekToken() !== 0x7b) this.fail("expected '{'")
    this.enter()
    this.i++
    this.first[this.depth] = true
  }

  /** The next key of the current object (consuming the `:` after it), or null after its closing `}`. */
  nextKey(): string | null {
    this.skipWs()
    if (this.first[this.depth]) {
      this.first[this.depth] = false
      if (this.peek() === 0x7d) { this.i++; this.depth--; return null }
    } else {
      switch (this.peek()) {
        case 0x2c: this.i++; this.skipWs(); break
        case 0x7d: this.i++; this.depth--; return null
        case -1: this.fail('unterminated object')
        default: this.fail("expected ',' or '}'")
      }
    }
    if (this.peek() !== 0x22) this.fail('expected key')
    const k = this.parseString()
    this.skipWs()
    if (this.peek() !== 0x3a) this.fail("expected ':'")
    this.i++
    this.skipWs()
    return k
  }

  /** Consumes `[` (the next token must be one). */
  beginArray(): void {
    if (this.peekToken() !== 0x5b) this.fail("expected '['")
    this.enter()
    this.i++
    this.first[this.depth] = true
  }

  /** True when another element follows in the current array (positioned at it); false after its closing `]`. */
  hasNextElement(): boolean {
    this.skipWs()
    if (this.first[this.depth]) {
      this.first[this.depth] = false
      if (this.peek() === 0x5d) { this.i++; this.depth--; return false }
    } else {
      switch (this.peek()) {
        case 0x2c: this.i++; this.skipWs(); break
        case 0x5d: this.i++; this.depth--; return false
        case -1: this.fail('unterminated array')
        default: this.fail("expected ',' or ']'")
      }
    }
    return true
  }

  private parseObject(): JsonValue {
    const m: JsonObject = {}
    let marks: Set<string> | null = null
    this.beginObject()
    for (;;) {
      const k = this.nextKey()
      if (k === null) {
        if (marks) int64Literals.set(m, marks)
        return m
      }
      // A repeated key keeps its first value, as Foundation's JSONDecoder does.
      const v = this.parseValue()
      const fits = this.lastFitsInt64
      this.lastFitsInt64 = false
      if (!Object.prototype.hasOwnProperty.call(m, k)) {
        jsonSet(m, k, v)
        if (fits) (marks ??= new Set()).add(k)
      }
    }
  }

  private parseArray(): JsonValue {
    const a: JsonValue[] = []
    this.beginArray()
    while (this.hasNextElement()) a.push(this.parseValue())
    this.lastFitsInt64 = false
    return a
  }

  parseString(): string {
    if (this.peek() !== 0x22) this.fail('expected string')
    this.i++
    const s = this.s
    let out = ''
    let from = this.i
    for (;;) {
      if (this.i >= s.length) this.fail('unterminated string')
      const c = s.charCodeAt(this.i++)
      if (c === 0x22) return out + s.substring(from, this.i - 1)
      if (c === 0x5c) {
        out += s.substring(from, this.i - 1) + this.escape()
        from = this.i
      } else if (c < 0x20) {
        this.fail('control character in string')
      }
    }
  }

  /**
   * Reads the escape after a backslash and returns its character(s). A `\uD800`–`\uDBFF` escape must be
   * followed by a `\uDC00`–`\uDFFF` one (a surrogate pair); an unpaired surrogate is `invalid`, as on Swift.
   */
  private escape(): string {
    const e = this.next()
    if (e < 0) this.fail('bad escape')
    switch (e) {
      case 0x22: return '"'
      case 0x5c: return '\\'
      case 0x2f: return '/'
      case 0x62: return '\b'
      case 0x66: return '\f'
      case 0x6e: return '\n'
      case 0x72: return '\r'
      case 0x74: return '\t'
      case 0x75: {
        const code = this.hex4()
        if (code >= 0xd800 && code <= 0xdbff) {
          if (this.next() !== 0x5c || this.next() !== 0x75) this.fail('unpaired surrogate escape')
          const low = this.hex4()
          if (low < 0xdc00 || low > 0xdfff) this.fail('unpaired surrogate escape')
          return String.fromCharCode(code, low)
        }
        if (code >= 0xdc00 && code <= 0xdfff) this.fail('unpaired surrogate escape')
        return String.fromCharCode(code)
      }
    }
    return this.fail(`bad escape '\\${String.fromCharCode(e)}'`)
  }

  private hex4(): number {
    let code = 0
    for (let k = 0; k < 4; k++) {
      const h = this.peek()
      let d = -1
      if (h >= 0x30 && h <= 0x39) d = h - 0x30
      else if (h >= 0x61 && h <= 0x66) d = h - 0x61 + 10
      else if (h >= 0x41 && h <= 0x46) d = h - 0x41 + 10
      if (d < 0) this.fail('bad unicode escape')
      this.i++
      code = code * 16 + d
    }
    return code
  }

  private parseNumber(): JsonValue {
    const start = this.i
    if (this.peek() === 0x2d) this.i++
    for (;;) {
      const c = this.peek()
      if ((c >= 0x30 && c <= 0x39) || c === 0x2e || c === 0x65 || c === 0x45 || c === 0x2b || c === 0x2d) this.i++
      else break
    }
    const text = this.s.substring(start, this.i)
    // RFC 8259 grammar, as strict as Foundation: no leading zeros (`01`), no bare `.` (`1.`, `.5`), digits
    // after `e`; a value that overflows (`1e400`) or underflows to zero (`1e-400`) is rejected too.
    const m = NUMBER_GRAMMAR.exec(text)
    if (!m) this.fail(`bad number '${text}'`)
    const d = Number(text)
    if (Number.isNaN(d)) this.fail(`bad number '${text}'`)
    if (!Number.isFinite(d)) this.fail(`number out of range '${text}'`)
    if (d === 0 && /[1-9]/.test(m[1])) this.fail(`number out of range '${text}'`)
    if (m[2] === undefined && m[3] === undefined && Math.abs(d) >= TWO_63) {
      const exact = BigInt(text)
      this.lastFitsInt64 = exact >= MIN_INT64 && exact <= MAX_INT64
    }
    return d
  }
}

// MARK: - Typed accessors used when decoding models

export function str(v: JsonValue | undefined, key: string): string | null {
  const x = jsonGet(v, key)
  return x == null ? null : stringValue(x)
}

export function dbl(v: JsonValue | undefined, key: string): number | null {
  const x = jsonGet(v, key)
  return x == null ? null : doubleValue(x)
}

export function int(v: JsonValue | undefined, key: string): number | null {
  const d = dbl(v, key)
  return d == null ? null : clampToInt(d)
}

export function bool(v: JsonValue | undefined, key: string): boolean | null {
  const x = jsonGet(v, key)
  return x == null ? null : boolValue(x)
}

/**
 * A string field decoded like Swift's `Codable` (`JSONDecoder`) decodes model fields: absent or null → null; any
 * other JSON type (a number, a bool) is `invalid` instead of being converted. Used by the entity decoders
 * (archives and change snapshots), so a `.lienzo` file decodes the same on every platform.
 */
export function typedStr(v: JsonValue | undefined, key: string): string | null {
  const x = jsonGet(v, key)
  if (x == null) return null
  if (typeof x !== 'string') throw new LienzoError('invalid', `"${key}" must be a string`)
  return x
}

/** A boolean field decoded like Swift's `Codable` (see `typedStr`): `0`/`"true"` are `invalid`. */
export function typedBool(v: JsonValue | undefined, key: string): boolean | null {
  const x = jsonGet(v, key)
  if (x == null) return null
  if (typeof x !== 'boolean') throw new LienzoError('invalid', `"${key}" must be a boolean`)
  return x
}

/** A number field decoded like Swift's `Codable` (see `typedStr`): strings such as `"auto"` are `invalid`. */
export function typedDbl(v: JsonValue | undefined, key: string): number | null {
  const x = jsonGet(v, key)
  if (x == null) return null
  if (typeof x !== 'number') throw new LienzoError('invalid', `"${key}" must be a number`)
  return x
}

export function requireTypedStr(v: JsonValue | undefined, key: string): string {
  const s = typedStr(v, key)
  if (s == null) throw new LienzoError('invalid', `missing "${key}"`)
  return s
}

export function requireTypedDbl(v: JsonValue | undefined, key: string): number {
  const d = typedDbl(v, key)
  if (d == null) throw new LienzoError('invalid', `missing number "${key}"`)
  return d
}

export function requireStr(v: JsonValue | undefined, key: string): string {
  const s = str(v, key)
  if (s == null) throw new LienzoError('invalid', `missing "${key}"`)
  return s
}

/**
 * An integer field decoded like Swift's `Int` (`Codable`): a JSON number without a fractional part (`3`, `3.0`,
 * `3e2`); strings, fractions (`1.5`) and values outside the 64-bit range are `invalid`. Clamped to 32 bits.
 */
export function strictInt(v: JsonValue | undefined, key: string): number | null {
  const x = jsonGet(v, key)
  if (x == null) return null
  if (typeof x !== 'number') throw new LienzoError('invalid', `"${key}" must be an integer`)
  // An integer literal decodes when it fits 64 bits (its Double may round up to 2^63); other forms (`3.0`,
  // `9.2e18`) must be integral and below 2^63 in magnitude.
  if (int64Literals.get(v as object)?.has(key)) return clampToInt(x)
  if (!Number.isFinite(x) || !Number.isInteger(x) || Math.abs(x) >= TWO_63) {
    throw new LienzoError('invalid', `"${key}" must be an integer (got ${swiftDouble(x)})`)
  }
  return clampToInt(x)
}

export function requireInt(v: JsonValue | undefined, key: string): number {
  const n = strictInt(v, key)
  if (n == null) throw new LienzoError('invalid', `missing integer "${key}"`)
  return n
}

export function requireDbl(v: JsonValue | undefined, key: string): number {
  const d = dbl(v, key)
  if (d == null) throw new LienzoError('invalid', `missing number "${key}"`)
  return d
}

export function requireBool(v: JsonValue | undefined, key: string): boolean {
  const x = jsonGet(v, key)
  if (typeof x !== 'boolean') throw new LienzoError('invalid', `missing bool "${key}"`)
  return x
}
