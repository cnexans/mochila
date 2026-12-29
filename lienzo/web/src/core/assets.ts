// Port of LienzoCore `AssetInspector` (`Assets.kt`), plus the byte store that replaces the library's `assets/` directory.
import { sha256 as nobleSha256 } from '@noble/hashes/sha2.js'

/**
 * Where asset bytes live (the web has no library directory). Ids are the sha256 hex of the bytes, so a write of
 * an existing id stores the same content again.
 */
export interface AssetFiles {
  has(id: string): boolean
  read(id: string): Uint8Array | null
  write(id: string, bytes: Uint8Array): void
  delete(id: string): void
}

/** Asset bytes kept in memory. */
export class MemoryAssetFiles implements AssetFiles {
  private readonly files = new Map<string, Uint8Array>()

  has(id: string): boolean {
    return this.files.has(id)
  }

  read(id: string): Uint8Array | null {
    return this.files.get(id) ?? null
  }

  write(id: string, bytes: Uint8Array): void {
    this.files.set(id, bytes.slice())
  }

  delete(id: string): void {
    this.files.delete(id)
  }

  /** Ids of every stored file, in insertion order. */
  ids(): string[] {
    return [...this.files.keys()]
  }
}

const HEX = '0123456789abcdef'

function starts(b: Uint8Array, sig: readonly number[], offset = 0): boolean {
  if (b.length < offset + sig.length) return false
  for (let i = 0; i < sig.length; i++) if (b[offset + i] !== sig[i]) return false
  return true
}

const HEIC_BRANDS = new Set(['heic', 'heix', 'hevc', 'heim', 'heis', 'mif1', 'msf1'])

const MIME_BY_EXTENSION: { readonly [ext: string]: string } = {
  png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp',
  heic: 'image/heic', heif: 'image/heif', tif: 'image/tiff', tiff: 'image/tiff', bmp: 'image/bmp',
  svg: 'image/svg+xml', pdf: 'application/pdf', txt: 'text/plain', md: 'text/markdown',
  ico: 'image/x-icon',
}

/** Content sniffing for imported files (port of `AssetInspector`; image sizes parsed from headers). */
export const AssetInspector = {
  mimeType(data: Uint8Array, fileName: string | null = null): string {
    const b = data.subarray(0, Math.min(16, data.length))
    if (starts(b, [0x89, 0x50, 0x4e, 0x47])) return 'image/png'
    if (starts(b, [0xff, 0xd8, 0xff])) return 'image/jpeg'
    if (starts(b, [0x47, 0x49, 0x46, 0x38])) return 'image/gif'
    if (starts(b, [0x52, 0x49, 0x46, 0x46]) && starts(b, [0x57, 0x45, 0x42, 0x50], 8)) return 'image/webp'
    if (starts(b, [0x66, 0x74, 0x79, 0x70], 4)) {
      const brand = b.length >= 12 ? ascii(b, 8, 4) : ''
      if (HEIC_BRANDS.has(brand)) return 'image/heic'
      if (brand === 'avif') return 'image/avif'
    }
    if (starts(b, [0x49, 0x49, 0x2a, 0x00]) || starts(b, [0x4d, 0x4d, 0x00, 0x2a])) return 'image/tiff'
    if (starts(b, [0x42, 0x4d])) return 'image/bmp'
    if (starts(b, [0x25, 0x50, 0x44, 0x46])) return 'application/pdf'
    if (AssetInspector.isICO(data)) return 'image/x-icon'
    const head = data.subarray(0, Math.min(512, data.length))
    let text: string | null = null
    try {
      text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(head)
    } catch {
      text = null
    }
    if (text != null && text.includes('<svg')) return 'image/svg+xml'
    let ext = ''
    if (fileName != null) {
      const n = fileName.substring(fileName.lastIndexOf('/') + 1)
      const dot = n.lastIndexOf('.')
      ext = (dot > 0 ? n.substring(dot + 1) : '').toLowerCase()
    }
    return Object.prototype.hasOwnProperty.call(MIME_BY_EXTENSION, ext) ? MIME_BY_EXTENSION[ext] : 'application/octet-stream'
  },

  /** Windows icon (`.ico`): reserved 0, type 1, 1…255 images, and the directory fits in the data. */
  isICO(data: Uint8Array): boolean {
    if (data.length < 6) return false
    if (data[0] !== 0 || data[1] !== 0 || data[2] !== 1 || data[3] !== 0) return false
    const count = data[4] | (data[5] << 8)
    return count > 0 && data.length >= 6 + 16 * count
  },

  /** Largest entry of an icon directory (width/height byte 0 means 256). */
  icoSize(data: Uint8Array): [number, number] | null {
    if (!AssetInspector.isICO(data)) return null
    const count = data[4] | (data[5] << 8)
    let best: [number, number] | null = null
    for (let i = 0; i < count; i++) {
      const o = 6 + 16 * i
      const w = data[o] === 0 ? 256 : data[o]
      const h = data[o + 1] === 0 ? 256 : data[o + 1]
      if (best == null || w * h > best[0] * best[1]) best = [w, h]
    }
    return best
  },

  /**
   * Declared pixels (width × height) an image card may have (128 Mi ≈ 134 megapixels). Decoding costs memory in
   * proportion to pixels, not bytes: `importAsset(…, requireImage = true)` refuses larger images. Port of Swift
   * `AssetInspector.maxImagePixels`.
   */
  MAX_IMAGE_PIXELS: 2 ** 27,

  /** True when an image of `width` × `height` pixels is within `MAX_IMAGE_PIXELS` (false for a non-positive side). */
  fitsImageBudget(width: number, height: number): boolean {
    return width > 0 && height > 0 && width * height <= AssetInspector.MAX_IMAGE_PIXELS
  },

  /**
   * Pixel size as displayed (EXIF orientations 5–8 swap width and height), or null when unknown. Icons (`.ico`)
   * report their largest entry.
   */
  imageSize(data: Uint8Array): [number, number] | null {
    const ico = AssetInspector.icoSize(data)
    if (ico) return ico
    try {
      return ImageHeaders.size(data)
    } catch {
      return null
    }
  },

  /** EXIF orientation (1–8) of a JPEG or TIFF, 1 when absent. */
  exifOrientation(data: Uint8Array): number {
    try {
      return ImageHeaders.orientation(data) ?? 1
    } catch {
      return 1
    }
  },

  sha256(data: Uint8Array): string {
    const digest = nobleSha256(data)
    let s = ''
    for (let i = 0; i < digest.length; i++) s += HEX[digest[i] >> 4] + HEX[digest[i] & 15]
    return s
  },
}

// Byte readers that throw past the end of the data (callers treat a throw as "unknown"), with 32-bit values
// kept as non-negative numbers.

function u8(d: Uint8Array, i: number): number {
  if (i < 0 || i >= d.length) throw new RangeError(`index ${i} out of bounds (${d.length})`)
  return d[i]
}
function be16(d: Uint8Array, i: number): number { return (u8(d, i) << 8) | u8(d, i + 1) }
function le16(d: Uint8Array, i: number): number { return u8(d, i) | (u8(d, i + 1) << 8) }
function be32(d: Uint8Array, i: number): number { return be16(d, i) * 0x10000 + be16(d, i + 2) }
function le32(d: Uint8Array, i: number): number { return le16(d, i) + le16(d, i + 2) * 0x10000 }
function le24(d: Uint8Array, i: number): number { return u8(d, i) | (u8(d, i + 1) << 8) | (u8(d, i + 2) << 16) }

/** `count` bytes at `offset` as ASCII text (bytes above 0x7F become U+FFFD). */
function ascii(d: Uint8Array, offset: number, count: number): string {
  if (offset < 0 || offset + count > d.length) throw new RangeError(`range ${offset}+${count} out of bounds (${d.length})`)
  let s = ''
  for (let i = 0; i < count; i++) s += d[offset + i] < 0x80 ? String.fromCharCode(d[offset + i]) : '\uFFFD'
  return s
}

/** A 32-bit value reinterpreted as a signed integer. */
function toInt(v: number): number { return v | 0 }

function isSofMarker(marker: number): boolean {
  return marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc
}

interface TiffTags { w: number | null; h: number | null; o: number | null }

/** Minimal header parsers for PNG, JPEG (+EXIF orientation), GIF, WebP, BMP, TIFF and HEIF/AVIF. */
export const ImageHeaders = {
  size(d: Uint8Array): [number, number] | null {
    const mime = AssetInspector.mimeType(d)
    let r: [number, number] | null = null
    switch (mime) {
      case 'image/png': r = d.length >= 24 ? [toInt(be32(d, 16)), toInt(be32(d, 20))] : null; break
      case 'image/gif': r = d.length >= 10 ? [le16(d, 6), le16(d, 8)] : null; break
      case 'image/bmp': r = d.length >= 26 ? [toInt(le32(d, 18)), toInt(Math.abs(toInt(le32(d, 22))))] : null; break
      case 'image/webp': r = webp(d); break
      case 'image/jpeg': r = jpeg(d); break
      case 'image/tiff': r = tiff(d, 0, d.length); break
      case 'image/heic':
      case 'image/avif': r = heif(d); break
    }
    if (r == null) return null
    return r[0] > 0 && r[1] > 0 ? r : null
  },

  orientation(d: Uint8Array): number | null {
    switch (AssetInspector.mimeType(d)) {
      case 'image/jpeg': {
        let i = 2
        let found: number | null = null
        while (i + 4 <= d.length) {
          if (u8(d, i) !== 0xff) break
          const marker = u8(d, i + 1)
          if (marker === 0xff) { i++; continue }
          if (marker === 0xd8 || (marker >= 0xd0 && marker <= 0xd7) || marker === 0x01) { i += 2; continue }
          if (marker === 0xda || isSofMarker(marker)) break
          const len = be16(d, i + 2)
          if (marker === 0xe1 && i + 10 <= d.length && ascii(d, i + 4, 4) === 'Exif') {
            const o = exifOrientation(d, i + 10, Math.min(d.length, i + 2 + len))
            if (o != null) found = o
          }
          i += 2 + len
        }
        return found
      }
      case 'image/tiff': return tiffTags(d, 0, d.length)?.o ?? null
      default: return null
    }
  },
}

function webp(d: Uint8Array): [number, number] | null {
  if (d.length < 30) return null
  switch (ascii(d, 12, 4)) {
    case 'VP8 ': return [le16(d, 26) & 0x3fff, le16(d, 28) & 0x3fff]
    case 'VP8L': {
      const bits = le32(d, 21)
      return [(bits & 0x3fff) + 1, ((bits >>> 14) & 0x3fff) + 1]
    }
    case 'VP8X': return [le24(d, 24) + 1, le24(d, 27) + 1]
    default: return null
  }
}

function jpeg(d: Uint8Array): [number, number] | null {
  let i = 2
  let orientation = 1
  while (i + 4 <= d.length) {
    if (u8(d, i) !== 0xff) return null
    const marker = u8(d, i + 1)
    if (marker === 0xff) { i++; continue }
    if (marker === 0xd8 || (marker >= 0xd0 && marker <= 0xd7) || marker === 0x01) { i += 2; continue }
    const len = be16(d, i + 2)
    if (marker === 0xe1 && i + 10 <= d.length && ascii(d, i + 4, 4) === 'Exif') {
      const o = exifOrientation(d, i + 10, Math.min(d.length, i + 2 + len))
      if (o != null) orientation = o
    }
    if (isSofMarker(marker)) {
      if (i + 9 > d.length) return null
      const h = be16(d, i + 5)
      const w = be16(d, i + 7)
      return orientation >= 5 && orientation <= 8 ? [h, w] : [w, h]
    }
    i += 2 + len
  }
  return null
}

/** Reads IFD0 of a TIFF structure at `start`; returns (width, height, orientation). */
function tiffTags(d: Uint8Array, start: number, end: number): TiffTags | null {
  if (start + 8 > end) return null
  const little = u8(d, start) === 0x49
  const r16 = (o: number) => (little ? le16(d, start + o) : be16(d, start + o))
  const r32 = (o: number) => (little ? le32(d, start + o) : be32(d, start + o))
  const ifd = toInt(r32(4))
  if (ifd < 0 || start + ifd + 2 > end) return null
  const n = r16(ifd)
  const tags: TiffTags = { w: null, h: null, o: null }
  for (let k = 0; k < n; k++) {
    const e = ifd + 2 + k * 12
    if (start + e + 12 > end) break
    const tag = r16(e)
    const type = r16(e + 2)
    const value = type === 3 ? r16(e + 8) : toInt(r32(e + 8))
    if (tag === 0x0100) tags.w = value
    else if (tag === 0x0101) tags.h = value
    else if (tag === 0x0112) tags.o = value
  }
  return tags
}

function exifOrientation(d: Uint8Array, start: number, end: number): number | null {
  return tiffTags(d, start, end)?.o ?? null
}

function tiff(d: Uint8Array, start: number, end: number): [number, number] | null {
  const t = tiffTags(d, start, end)
  if (t == null || t.w == null || t.h == null) return null
  return t.o != null && t.o >= 5 && t.o <= 8 ? [t.h, t.w] : [t.w, t.h]
}

interface HeifProp { type: string; body: number; end: number }

/**
 * HEIF/AVIF: the size of the primary item (`pitm`), from the `ispe` property associated with it in
 * `ipma` (rotated by its `irot`: 90°/270° swap width and height), like ImageIO. Grid-coded images
 * (iPhone, macOS and Samsung "high efficiency" photos) list the tiles' `ispe` first, so the first
 * `ispe` box is not the image size. Files without `pitm`/`ipma` fall back to the first `ispe`.
 */
function heif(d: Uint8Array): [number, number] | null {
  const props: HeifProp[] = []
  let primary: number | null = null
  const associations = new Map<number, number[]>()

  const parseIpma = (body: number, end: number): void => {
    if (body + 8 > end) return
    const version = u8(d, body)
    const wideIndex = (u8(d, body + 3) & 1) === 1
    let i = body + 4
    const count = be32(d, i)
    i += 4
    let n = 0
    while (n < count && i < end) {
      let itemId: number
      if (version < 1) {
        if (i + 2 > end) return
        itemId = be16(d, i)
        i += 2
      } else {
        if (i + 4 > end) return
        itemId = be32(d, i)
        i += 4
      }
      if (i + 1 > end) return
      const k = u8(d, i)
      i += 1
      const indices: number[] = []
      for (let j = 0; j < k; j++) {
        if (wideIndex) {
          if (i + 2 > end) return
          indices.push(be16(d, i) & 0x7fff)
          i += 2
        } else {
          if (i + 1 > end) return
          indices.push(u8(d, i) & 0x7f)
          i += 1
        }
      }
      if (!associations.has(itemId)) associations.set(itemId, indices)
      n++
    }
  }

  const walk = (start: number, end: number, depth: number): void => {
    let i = start
    while (i + 8 <= end && depth < 8) {
      let len = be32(d, i)
      const type = ascii(d, i + 4, 4)
      let header = 8
      if (len === 1 && i + 16 <= end) {
        len = be32(d, i + 8) * 0x100000000 + be32(d, i + 12)
        header = 16
      } else if (len === 0) len = end - i
      if (len < header || i + len > end) return
      const boxEnd = i + len
      const body = i + header
      switch (type) {
        case 'meta': walk(body + 4, boxEnd, depth + 1); break
        case 'iprp': walk(body, boxEnd, depth + 1); break
        case 'ipco': {
          // Children in order: `ipma` refers to them by 1-based index.
          let j = body
          while (j + 8 <= boxEnd) {
            let plen = be32(d, j)
            let pheader = 8
            if (plen === 1 && j + 16 <= boxEnd) {
              plen = be32(d, j + 8) * 0x100000000 + be32(d, j + 12)
              pheader = 16
            } else if (plen === 0) plen = boxEnd - j
            if (plen < pheader || j + plen > boxEnd) break
            props.push({ type: ascii(d, j + 4, 4), body: j + pheader, end: j + plen })
            j = j + plen
          }
          break
        }
        case 'ipma': parseIpma(body, boxEnd); break
        case 'pitm':
          if (body + 6 <= boxEnd) {
            primary = u8(d, body) === 0 ? be16(d, body + 4) : body + 8 <= boxEnd ? be32(d, body + 4) : null
          }
          break
      }
      i = boxEnd
    }
  }
  walk(0, d.length, 0)

  const ispe = (p: HeifProp): [number, number] | null =>
    p.body + 12 <= p.end ? [toInt(be32(d, p.body + 4)), toInt(be32(d, p.body + 8))] : null
  const quarterTurn = (p: HeifProp): boolean => p.body < p.end && (u8(d, p.body) & 0x3) % 2 === 1

  const indices = primary == null ? undefined : associations.get(primary)
  const associated = indices?.map((k) => props[k - 1]).filter((p): p is HeifProp => p !== undefined)
  let size: [number, number] | null
  let rotated: boolean
  if (associated != null && associated.some((p) => p.type === 'ispe')) {
    size = ispe(associated.find((p) => p.type === 'ispe')!)
    rotated = associated.some((p) => p.type === 'irot' && quarterTurn(p))
  } else {
    const first = props.find((p) => p.type === 'ispe')
    size = first ? ispe(first) : null
    rotated = props.some((p) => p.type === 'irot' && quarterTurn(p))
  }
  if (size == null) return null
  return rotated ? [size[1], size[0]] : size
}
