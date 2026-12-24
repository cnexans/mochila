// Port of LienzoCore `NetworkAddress` (`NetworkAddress.kt`).
import { ParsedUrl, URLTools } from './links'
import { swiftLowercase } from './swiftText'

function isHexDigit(c: string): boolean {
  return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

function allChars(s: string, predicate: (c: string) => boolean): boolean {
  for (let i = 0; i < s.length; i++) if (!predicate(s[i])) return false
  return true
}

/**
 * Private-network detection for link previews (the SSRF guard of the previewer and its transport). Port
 * of Swift `NetworkAddress`; pinned by `conformance/pure/link_previews.json` (`url.isPrivateHost`).
 *
 * A link the user pastes may point anywhere, but what a page makes the previewer fetch (redirects, meta refresh,
 * og:image, icons) must not reach the user's own machine or LAN unless the user's URL itself is there.
 */
export const NetworkAddress = {
  /** Host names that never leave the local network (after lowercasing and dropping one trailing dot). */
  PRIVATE_SUFFIXES: ['.localhost', '.local', '.internal', '.lan', '.home.arpa'] as readonly string[],

  /**
   * True when `raw` names the local machine or a private / link-local / reserved network: `localhost` and
   * `PRIVATE_SUFFIXES`, a host without any dot, and IP literals in `isPrivate`. IPv4 literals are read like
   * `inet_aton` (`127.1`, `2130706433`, `0x7f.0.0.1`, `0177.0.0.1`); IPv6 literals may be bracketed and carry a zone.
   */
  isPrivateHost(raw: string): boolean {
    let host = swiftLowercase(raw)
    if (host.startsWith('[') && host.endsWith(']') && host.length >= 2) host = host.substring(1, host.length - 1)
    const zone = host.indexOf('%')
    if (zone >= 0) host = host.substring(0, zone)
    if (host.endsWith('.')) host = host.substring(0, host.length - 1)
    if (host.length === 0) return true
    const v4 = NetworkAddress.parseIPv4(host)
    if (v4) return NetworkAddress.isPrivate(v4)
    if (host.includes(':')) {
      const v6 = NetworkAddress.parseIPv6(host)
      return v6 ? NetworkAddress.isPrivate(v6) : true
    }
    if (host === 'localhost' || NetworkAddress.PRIVATE_SUFFIXES.some((s) => host.endsWith(s))) return true
    return !host.includes('.')
  },

  /** Host of an absolute URL is private (`isPrivateHost`); false when the URL has no host. */
  isPrivateURL(url: string): boolean {
    const host = ParsedUrl.parse(url)?.host
    if (host == null || host.length === 0) return false
    return NetworkAddress.isPrivateHost(URLTools.percentDecodeOrNull(host) ?? host)
  },

  /** Bytes of an IPv4 (4) or IPv6 (16) address are private (same ranges as Swift `NetworkAddress.isPrivate`). */
  isPrivate(b: Uint8Array): boolean {
    if (b.length === 4) {
      const a = b[0]
      const c = b[1]
      return a === 0 || a === 10 || a === 127 || (a === 100 && c >= 64 && c <= 127) || (a === 169 && c === 254) ||
        (a === 172 && c >= 16 && c <= 31) || (a === 192 && c === 168) || (a === 192 && c === 0 && b[2] === 0) ||
        (a === 198 && (c === 18 || c === 19)) || a >= 224
    }
    if (b.length !== 16) return true
    if (b.every((x) => x === 0)) return true
    if ((b[0] & 0xfe) === 0xfc) return true
    if (b[0] === 0xfe && ((b[1] & 0xc0) === 0x80 || (b[1] & 0xc0) === 0xc0)) return true
    if (b[0] === 0xff) return true
    const v4 = b.slice(12, 16)
    const zero = (from: number, to: number) => {
      for (let i = from; i < to; i++) if (b[i] !== 0) return false
      return true
    }
    if (zero(0, 10) && ((b[10] === 0xff && b[11] === 0xff) || (b[10] === 0 && b[11] === 0))) return NetworkAddress.isPrivate(v4)
    if (b[0] === 0x00 && b[1] === 0x64 && b[2] === 0xff && b[3] === 0x9b && zero(4, 12)) return NetworkAddress.isPrivate(v4)
    return false
  },

  /** `inet_aton` forms: 1–4 parts, each decimal, octal (leading `0`) or hex (`0x`); the last part fills the rest. */
  parseIPv4(s: string): Uint8Array | null {
    const parts = s.split('.')
    if (parts.length < 1 || parts.length > 4) return null
    const values: number[] = []
    for (const p of parts) {
      let digits = p
      let radix = 10
      if (digits.startsWith('0x') || digits.startsWith('0X')) {
        radix = 16
        digits = digits.substring(2)
      } else if (digits.length > 1 && digits.startsWith('0')) {
        radix = 8
        digits = digits.substring(1)
      }
      if (digits.length === 0 || digits.length > 12 || !allChars(digits, isHexDigit)) return null
      // At most 12 digits: below 2^48, exact as a number.
      let v = 0
      for (let i = 0; i < digits.length; i++) {
        const dv = parseInt(digits[i], 16)
        if (dv >= radix) return null
        v = v * radix + dv
      }
      values.push(v)
    }
    for (let i = 0; i < values.length - 1; i++) if (values[i] > 255) return null
    const lastBytes = 4 - (values.length - 1)
    const last = values[values.length - 1]
    if (last >= 2 ** (8 * lastBytes)) return null
    const out = new Uint8Array(4)
    let k = 0
    for (let i = 0; i < values.length - 1; i++) out[k++] = values[i]
    for (let i = lastBytes - 1; i >= 0; i--) out[k++] = Math.floor(last / 2 ** (8 * i)) % 256
    return out
  },

  /** An IPv6 literal (`::` compression, trailing dotted IPv4) as 16 bytes; null when malformed. */
  parseIPv6(s: string): Uint8Array | null {
    if (s.length === 0 || !allChars(s, (c) => isHexDigit(c) || c === ':' || c === '.')) return null
    const halves = s.split('::')
    if (halves.length > 2) return null
    const groups = (text: string): number[] | null => {
      if (text.length === 0) return []
      const out: number[] = []
      const parts = text.split(':')
      for (let i = 0; i < parts.length; i++) {
        const p = parts[i]
        if (p.includes('.')) {
          if (i !== parts.length - 1) return null
          const octets = p.split('.')
          if (octets.length !== 4) return null
          const bytes: number[] = []
          for (const o of octets) {
            if (o.length === 0 || o.length > 3 || !allChars(o, (c) => c >= '0' && c <= '9')) return null
            const v = Number(o)
            if (v > 255) return null
            bytes.push(v)
          }
          out.push((bytes[0] << 8) | bytes[1])
          out.push((bytes[2] << 8) | bytes[3])
        } else {
          if (p.length === 0 || p.length > 4) return null
          out.push(parseInt(p, 16))
        }
      }
      return out
    }
    const head = groups(halves[0])
    if (head == null) return null
    let all: number[]
    if (halves.length === 2) {
      const tail = groups(halves[1])
      if (tail == null) return null
      if (head.length + tail.length > 7) return null
      all = [...head, ...new Array<number>(8 - head.length - tail.length).fill(0), ...tail]
    } else {
      if (head.length !== 8) return null
      all = head
    }
    const out = new Uint8Array(16)
    all.forEach((g, i) => {
      out[2 * i] = g >> 8
      out[2 * i + 1] = g & 0xff
    })
    return out
  },
}
