// The pure half of the conformance runner: the `PureFunctions` dispatch of `ConformanceRunner.kt`
// (`fn` → one function of the core, see lienzo/conformance/README.md § Pure functions).
import { basename } from 'node:path'
import { AssetInspector } from '../../src/core/assets'
import type { ConnectionBend } from '../../src/core/connectionRoute'
import { CONNECTION_GAP, ConnectionRoute, connectionPresetFrom, connectionPresetShape } from '../../src/core/connectionRoute'
import type { ElementPath } from '../../src/core/elements'
import { ElementIcon, ElementLook, ElementPreset, TextScale, elementLookFrom } from '../../src/core/elements'
import type { Candidate, LienzoErrorCode } from '../../src/core/errors'
import { LienzoError, LienzoErrorCodes } from '../../src/core/errors'
import { remapDeepLinks } from '../../src/core/exchange'
import type { Rect } from '../../src/core/geometry'
import { Geometry, Rect as Rects, placementDirectionFrom } from '../../src/core/geometry'
import { HtmlCharset, HtmlMetadata, HtmlText } from '../../src/core/htmlMetadata'
import { Actor, IdGenerator, LienzoVersion } from '../../src/core/identifiers'
import type { JsonObject, JsonValue } from '../../src/core/json'
import { arrayValue, doubleValue, jsonGet, requireTypedDbl, jsonObject, objectValue, requireStr, str as optStr, stringValue } from '../../src/core/json'
import type { LayoutNode } from '../../src/core/layout'
import { LayoutEngine } from '../../src/core/layout'
import { ArXiv, LinkMetadata, URLTools, YouTube } from '../../src/core/links'
import type { OutlineNode } from '../../src/core/markdownImport'
import { MarkdownOutline, outlineNoteText } from '../../src/core/markdownImport'
import { MarkdownText } from '../../src/core/markdownText'
import type { ConnectionPoint, Item, ItemKind } from '../../src/core/models'
import {
  DeepLink, ItemColors, ItemKinds, boardPermissionFrom, boardPermissionStrictness, connectionPointsFromJson, connectionShapeFrom, contentFromJson, estimatedHeight, intrinsicTitle,
  itemColorFrom, itemColorParse, itemKindDefaultWidth, itemKindFrom, makeItem,
} from '../../src/core/models'
import { NetworkAddress } from '../../src/core/networkAddress'
import { LienzoStore } from '../../src/core/store'
import { sanitizeBoardTitle, validateBoardTitle } from '../../src/core/writerOps'
import { CORPUS_ROOT, JsonDiff, check, corpusPath, errorJson, expectedPath, loadJson, readBytes } from './support'

/**
 * Functions of the corpus this runner does not run, with the reason. Their cases are reported as skipped and
 * left out of the comparison.
 */
export const PURE_SKIPS: ReadonlyMap<string, string> = new Map([
  // PreviewImaging.kt / PdfReader.kt / LinkPreview.kt: the network preview stack.
  ['pdf.usableTitle', 'preview stack not ported yet'],
  ['pdf.usableTitleForURL', 'preview stack not ported yet'],
  ['pdf.worstCase', 'preview stack not ported yet'],
  ['pdf.text', 'preview stack not ported yet'],
  ['preview.fittedSize', 'preview stack not ported yet'],
  ['preview.constants', 'preview stack not ported yet'],
])

/** Kotlin `Double.toInt()`: truncation, saturating at the 32-bit bounds, NaN → 0. */
function toInt(d: number): number {
  if (Number.isNaN(d)) return 0
  return Math.max(-2147483648, Math.min(2147483647, Math.trunc(d)))
}

function get(v: JsonValue, key: string): JsonValue | undefined {
  return jsonGet(v, key)
}
function strAt(v: JsonValue, key: string): string | null {
  return stringValue(get(v, key))
}
function dblAt(v: JsonValue, key: string): number | null {
  return doubleValue(get(v, key))
}
function arrAt(v: JsonValue | undefined, key: string): JsonValue[] {
  return arrayValue(v === undefined ? undefined : jsonGet(v, key)) ?? []
}

function errorCodeFrom(raw: string): LienzoErrorCode | null {
  return Object.prototype.hasOwnProperty.call(LienzoErrorCodes, raw) ? (raw as LienzoErrorCode) : null
}

export const PureFunctions = {
  /** Runs one function of the corpus; throws `LienzoError` for errors that are recorded outputs. */
  run(fn: string, input: JsonValue | undefined, root: string | null = CORPUS_ROOT): JsonValue {
    const v: JsonValue = input ?? null
    const str = (): string | null => (v === null ? null : stringValue(v))
    const s = (): string => stringValue(v) ?? ''
    switch (fn) {
      case 'id.alphabet': return IdGenerator.ALPHABET
      case 'id.length': return IdGenerator.LENGTH
      case 'id.generated': {
        const n = toInt(doubleValue(v) ?? 100.0)
        const ids: string[] = []
        for (let i = 0; i < n; i++) ids.push(IdGenerator.make())
        return { allValid: ids.every((id) => IdGenerator.isId(id)), distinct: new Set(ids).size === n }
      }
      case 'id.isID': return IdGenerator.isId(s())
      case 'id.isPrefix': return IdGenerator.isPrefix(s())
      case 'actor.normalize': return Actor.normalize(str())
      case 'actor.isAgent': return Actor.isAgent(s())
      case 'actor.displayName': return Actor.displayName(s())
      case 'version.schema': return LienzoVersion.SCHEMA
      case 'kind.all': return [...ItemKinds]
      case 'kind.defaultWidth': return itemKindDefaultWidth[PureFunctions.kind(s())]
      case 'color.all': return [...ItemColors]
      case 'color.parse': {
        const parsed = itemColorParse(str())
        return parsed.valid ? { color: parsed.color } : { invalid: true }
      }
      case 'permission.strictness': {
        const p = boardPermissionFrom(s())
        if (p == null) throw LienzoError.invalid('bad permission')
        return boardPermissionStrictness[p]
      }
      case 'error.exitCode': {
        const code = errorCodeFrom(s())
        if (code == null) throw LienzoError.invalid('bad code')
        return LienzoErrorCodes[code].exitCode
      }
      case 'error.json': {
        let candidates: Candidate[] | null = null
        const c = get(v, 'candidates')
        if (c !== undefined) {
          const list = arrayValue(c)
          if (list == null) throw LienzoError.invalid('bad candidates')
          candidates = list.map((it) => ({
            id: requireStr(it, 'id'), entity: requireStr(it, 'entity'), title: requireStr(it, 'title'), path: optStr(it, 'path'),
          }))
        }
        return new LienzoError(errorCodeFrom(strAt(v, 'code') ?? '') ?? 'invalid', strAt(v, 'message') ?? '', strAt(v, 'hint'), candidates).jsonObject
      }
      case 'url.normalize': return URLTools.normalize(s())
      case 'url.looksLikeURL': return URLTools.looksLikeURL(s())
      case 'youtube.videoId': return YouTube.videoId(s())
      case 'youtube.isValidId': return YouTube.isValidId(s())
      case 'youtube.urls': return { watch: YouTube.watchURL(s()), embed: YouTube.embedURL(s()), thumbnail: YouTube.thumbnailURL(s()) }
      case 'deeplink.parse': {
        const p = DeepLink.parse(s())
        if (p == null) return null
        return { boardId: p.boardId, itemId: p.itemId ?? null }
      }
      case 'deeplink.format': {
        const b = strAt(v, 'boardId') ?? ''
        const i = strAt(v, 'itemId')
        return i != null ? DeepLink.item(b, i) : DeepLink.board(b)
      }
      case 'markdown.wikiLinks':
        return MarkdownText.wikiLinks(s()).map((w) => ({ board: w.board, card: w.card, alias: w.alias, range: [w.start, w.end] }))
      case 'markdown.deepLinks':
        return MarkdownText.deepLinks(s()).map((d) => ({ boardId: d.boardId, itemId: d.itemId }))
      case 'markdown.firstLineTitle': {
        const text = strAt(v, 'text') ?? ''
        const m = dblAt(v, 'maxLength')
        return m != null ? MarkdownText.firstLineTitle(text, toInt(m)) : MarkdownText.firstLineTitle(text)
      }
      case 'markdown.strip': return MarkdownText.strip(s())
      case 'markdown.snippet': {
        const text = strAt(v, 'text') ?? ''
        const m = dblAt(v, 'maxLength')
        return m != null ? MarkdownText.snippet(text, toInt(m)) : MarkdownText.snippet(text)
      }
      case 'item.intrinsicTitle': return intrinsicTitle(PureFunctions.item(v))
      case 'board.validateTitle': return validateBoardTitle(s())
      case 'board.sanitizeTitle': return sanitizeBoardTitle(s())
      case 'search.ftsQuery': return LienzoStore.ftsQuery(s())
      case 'archive.remapDeepLinks': {
        const map = new Map<string, string>()
        const raw = objectValue(get(v, 'map')) ?? {}
        for (const k of Object.keys(raw)) {
          const x = stringValue(raw[k])
          if (x != null) map.set(k, x)
        }
        return remapDeepLinks(strAt(v, 'text') ?? '', map)
      }
      case 'geometry.estimatedHeight': return estimatedHeight(PureFunctions.item(v))
      case 'geometry.columnHeight':
        return Geometry.columnHeight(PureFunctions.item(get(v, 'column') ?? null), PureFunctions.items(get(v, 'children')))
      case 'geometry.columnChildPositions':
        return Geometry.columnChildPositions(PureFunctions.item(get(v, 'column') ?? null), PureFunctions.items(get(v, 'children')))
          .map((p) => ({ id: p.id, x: p.x, y: p.y }))
      case 'geometry.frames': {
        const out: JsonObject = {}
        for (const [id, r] of Geometry.frames(PureFunctions.items(v))) out[id] = PureFunctions.rectJson(r)
        return out
      }
      case 'geometry.findSlot': {
        const occupied = arrAt(v, 'occupied').map(PureFunctions.rect)
        const nearRaw = get(v, 'near')
        const near = nearRaw === undefined ? null : PureFunctions.rect(nearRaw)
        const dir = placementDirectionFrom(strAt(v, 'direction') ?? 'right') ?? 'right'
        const p = Geometry.findSlot(dblAt(v, 'w') ?? 0.0, dblAt(v, 'h') ?? 0.0, occupied, near, dir)
        return [p.x, p.y]
      }
      case 'geometry.validateCoordinate':
        Geometry.validateCoordinate(doubleValue(v) ?? NaN, 'x')
        return { ok: true }
      case 'geometry.validateSize':
        Geometry.validateSize(doubleValue(v) ?? NaN, 'width')
        return { ok: true }
      case 'element.catalog':
        return {
          groups: ElementPreset.groups.map((g) => [g.id, g.title]),
          elements: ElementPreset.all.map((e) => [e.id, e.title, e.group, e.look, e.icon, e.width]),
        }
      case 'element.icon': {
        const p = ElementIcon.path(s())
        const tint = ElementIcon.tint(s())
        return p ? { path: PureFunctions.pathJson(p), tint: tint ? PureFunctions.pathJson(tint) : null } : null
      }
      case 'element.search': return ElementPreset.search(s()).map((e) => e.id)
      case 'element.paths': {
        const look = elementLookFrom(strAt(v, 'look'))
        if (!look) throw LienzoError.invalid('bad look')
        const w = dblAt(v, 'w') ?? 0
        const p = ElementLook.paths(look, w, dblAt(v, 'h') ?? 0, dblAt(v, 'scale') ?? 1)
        const area = ElementLook.textArea(look)
        return {
          outline: PureFunctions.pathJson(p.outline), detail: p.detail ? PureFunctions.pathJson(p.detail) : null,
          minHeight: ElementLook.minHeight(look, w), isShape: ElementLook.isShape(look), textArea: [area.w, area.h],
        }
      }
      case 'text.constants':
        return {
          defaultFontSize: TextScale.defaultFontSize, minFontSize: TextScale.minFontSize, maxFontSize: TextScale.maxFontSize,
          minWidth: TextScale.minWidth, maxWidth: TextScale.maxWidth,
        }
      case 'text.validated': return TextScale.validated(doubleValue(v) ?? NaN)
      case 'text.sanitized': return TextScale.sanitized(dblAt(v, 'fontSize'), strAt(v, 'look'))
      case 'text.width': return TextScale.width(dblAt(v, 'w') ?? 0, dblAt(v, 'fontSize'))
      case 'text.scaled': {
        const r = TextScale.scaled(dblAt(v, 'w') ?? 0, dblAt(v, 'h') ?? 0, dblAt(v, 'fontSize'), dblAt(v, 'toW') ?? 0, dblAt(v, 'toH') ?? 0)
        return { w: r.width, fontSize: r.fontSize, factor: r.factor }
      }
      case 'connection.route': {
        const r = PureFunctions.connectionRoute(v)
        return r ? PureFunctions.routeJson(r) : null
      }
      case 'connection.preset': {
        const preset = connectionPresetFrom(strAt(v, 'preset'))
        if (!preset) throw LienzoError.invalid('bad preset')
        const points = ConnectionRoute.presetPoints(preset, PureFunctions.rect(get(v, 'from')!), PureFunctions.rect(get(v, 'to')!))
        return PureFunctions.bendJson({ shape: connectionPresetShape[preset], points })
      }
      case 'connection.drag': {
        const handle = get(v, 'handle')!
        const at = get(v, 'at')!
        return PureFunctions.bendJson(PureFunctions.connectionRoute(v)!.dragging(
          strAt(handle, 'kind') === 'vertex' ? 'vertex' : 'stretch', toInt(dblAt(handle, 'index')!),
          requireTypedDbl(at, 'x'), requireTypedDbl(at, 'y'), dblAt(v, 'snap') ?? 0))
      }
      case 'connection.removeVertex':
        return PureFunctions.bendJson(PureFunctions.connectionRoute(v)!.removingVertex(toInt(dblAt(v, 'index')!)))
      case 'rect.ops': {
        const rs = (arrayValue(v) ?? []).map(PureFunctions.rect)
        const box = Rects.boundingBox(rs)
        return {
          intersects: Rects.intersects(rs[0], rs[1]), union: PureFunctions.rectJson(Rects.union(rs[0], rs[1])),
          inset: PureFunctions.rectJson(Rects.inset(rs[0], 5.0)), boundingBox: box ? PureFunctions.rectJson(box) : null,
          maxX: Rects.maxX(rs[1]), maxY: Rects.maxY(rs[1]),
        }
      }
      case 'layout.grid': {
        const ns = PureFunctions.nodes(get(v, 'nodes'))
        const w = dblAt(v, 'rowWidth')
        return PureFunctions.positionsJson(w != null ? LayoutEngine.grid(ns, w) : LayoutEngine.grid(ns))
      }
      case 'layout.tree': {
        const edges: Array<[string, string]> = []
        for (const e of arrAt(v, 'edges')) {
          const a = arrayValue(e)
          if (a == null || a.length !== 2) continue
          const f = stringValue(a[0])
          const t = stringValue(a[1])
          if (f == null || t == null) continue
          edges.push([f, t])
        }
        return PureFunctions.positionsJson(LayoutEngine.tree(PureFunctions.nodes(get(v, 'nodes')), edges))
      }
      case 'layout.cluster': return PureFunctions.positionsJson(LayoutEngine.cluster(PureFunctions.nodes(get(v, 'nodes'))))
      case 'outline.title': return MarkdownOutline.title(s())
      case 'outline.parse': return MarkdownOutline.parse(s()).map(PureFunctions.outlineJson)
      case 'outline.sections': return MarkdownOutline.sections(s())
      case 'asset.mimeType': {
        const [data, name] = PureFunctions.assetInput(v, root)
        return AssetInspector.mimeType(data, name)
      }
      case 'asset.imageSize': {
        const size = AssetInspector.imageSize(PureFunctions.assetInput(v, root)[0])
        return size ? { width: size[0], height: size[1] } : null
      }
      case 'metadata.parse': {
        const m = LinkMetadata.parse(strAt(v, 'html') ?? '', strAt(v, 'baseURL'))
        return { url: m.url, title: m.title, summary: m.summary, imageURL: m.imageURL, siteName: m.siteName }
      }
      case 'metadata.decodeEntities': return LinkMetadata.decodeEntities(s())
      case 'html.metadata': {
        const m = HtmlMetadata.parse(strAt(v, 'html') ?? '', strAt(v, 'baseURL'))
        return {
          title: m.title, summary: m.summary, siteName: m.siteName, imageURL: m.imageURL, imageURLs: [...m.imageURLs],
          iconURLs: [...m.iconURLs], refreshURL: m.refreshURL, declaredCharset: m.declaredCharset, citationTitle: m.citationTitle,
          citationAuthors: [...m.citationAuthors], hasOpenGraph: m.hasOpenGraph,
        }
      }
      case 'html.collapse': return HtmlText.collapse(s())
      case 'html.clean': return HtmlText.clean(strAt(v, 'text'), toInt(dblAt(v, 'max') ?? 300.0))
      case 'html.charsetParameter': return HtmlCharset.charsetParameter(s())
      case 'html.canonicalCharset': return HtmlCharset.canonical(s())
      case 'html.detectCharset': return HtmlCharset.detect(PureFunctions.assetInput(v, root)[0], strAt(v, 'headerCharset'))
      case 'html.decode': {
        const data = PureFunctions.assetInput(v, root)[0]
        const charset = strAt(v, 'charset') ?? HtmlCharset.detect(data, strAt(v, 'headerCharset'))
        return HtmlCharset.decode(data, charset)
      }
      case 'url.resolve': return URLTools.resolve(strAt(v, 'ref') ?? '', strAt(v, 'base'))
      case 'url.origin': return URLTools.origin(s())
      case 'url.host': return URLTools.host(s())
      case 'url.readableTitle': return URLTools.readableTitle(s())
      case 'url.fileTitle': return URLTools.fileTitle(s())
      case 'url.isPrivateHost': return NetworkAddress.isPrivateHost(s())
      case 'url.isPrivateURL': return NetworkAddress.isPrivateURL(s())
      case 'youtube.previewURLs':
        return { oEmbed: YouTube.oEmbedURL(s()), maxres: YouTube.maxResThumbnailURL(s()), hq: YouTube.thumbnailURL(s()) }
      case 'arxiv.paperId': return ArXiv.paperId(s())
      case 'arxiv.isPDF': return ArXiv.isPDF(s())
      case 'arxiv.authorsSummary': {
        const authors: string[] = []
        for (const a of arrayValue(v) ?? []) {
          const x = stringValue(a)
          if (x != null) authors.push(x)
        }
        return ArXiv.authorsSummary(authors)
      }
      default: throw LienzoError.invalid(`unknown conformance function '${fn}'`)
    }
  },

  kind(raw: string): ItemKind {
    const k = itemKindFrom(raw)
    if (k == null) throw LienzoError.invalid(`bad kind ${raw}`)
    return k
  },

  /** Bytes of an asset input: `{"file": "assets/x.png"}` (under the corpus), `{"base64": …}` or `{"text": …}`, with an optional `name`. */
  assetInput(v: JsonValue, root: string | null = CORPUS_ROOT): [Uint8Array, string | null] {
    const name = strAt(v, 'name')
    const file = strAt(v, 'file')
    if (file != null) {
      if (root == null) throw LienzoError.invalid('no corpus root')
      return [readBytes(root === CORPUS_ROOT ? corpusPath(file) : `${root}/${file}`), name ?? basename(file)]
    }
    const b64 = strAt(v, 'base64')
    if (b64 != null) {
      // Strict, like `java.util.Base64.getDecoder()`: the standard alphabet with correct padding (or none).
      if (!/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}(?:==)?|[A-Za-z0-9+/]{3}=?)?$/.test(b64)) throw LienzoError.invalid('bad base64')
      const buf = Buffer.from(b64, 'base64')
      return [new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength).slice(), name]
    }
    return [new TextEncoder().encode(strAt(v, 'text') ?? ''), name]
  },

  /** Item from a partial JSON object (missing fields take the model defaults). */
  item(v: JsonValue): Item {
    const k = PureFunctions.kind(strAt(v, 'kind') ?? 'note')
    const content = contentFromJson(get(v, 'content') ?? {})
    const colorRaw = strAt(v, 'color')
    return makeItem({
      id: strAt(v, 'id') ?? 'item222222', boardId: strAt(v, 'boardId') ?? 'board22222', kind: k,
      x: dblAt(v, 'x') ?? 0.0, y: dblAt(v, 'y') ?? 0.0, w: dblAt(v, 'w') ?? itemKindDefaultWidth[k], h: dblAt(v, 'h'),
      z: toInt(dblAt(v, 'z') ?? 0.0), color: colorRaw == null ? null : itemColorFrom(colorRaw),
      parentItemId: strAt(v, 'parentItemId'), sortIndex: dblAt(v, 'sortIndex') ?? 0.0, content,
    })
  },

  items(v: JsonValue | undefined): Item[] {
    return (arrayValue(v) ?? []).map(PureFunctions.item)
  },

  rect(v: JsonValue): Rect {
    return { x: dblAt(v, 'x') ?? 0.0, y: dblAt(v, 'y') ?? 0.0, w: dblAt(v, 'w') ?? 0.0, h: dblAt(v, 'h') ?? 0.0 }
  },

  connectionRoute(v: JsonValue): ConnectionRoute | null {
    const shape = connectionShapeFrom(strAt(v, 'shape'))
    if (!shape) throw LienzoError.invalid('bad shape')
    const points = get(v, 'points')
    return ConnectionRoute.between(
      PureFunctions.rect(get(v, 'from')!), PureFunctions.rect(get(v, 'to')!), shape,
      points === undefined ? null : connectionPointsFromJson(points), dblAt(v, 'gap') ?? CONNECTION_GAP, dblAt(v, 'scale') ?? 1,
      elementLookFrom(strAt(v, 'fromLook')), elementLookFrom(strAt(v, 'toLook')))
  },

  pathJson(p: ElementPath): JsonValue {
    return p.map((c) => [c.op, ...c.values])
  },

  /** The route's bends, ends and measures, plus samples of the line (every 8th point) and its handles. */
  routeJson(r: ConnectionRoute): JsonObject {
    const point = (p: ConnectionPoint): JsonObject => ({ x: p.x, y: p.y })
    const trimmed = r.trimmed(8)
    return {
      vertices: r.vertices.map(point), start: point(r.start), end: point(r.end), midpoint: point(r.midpoint), length: r.length,
      bounds: PureFunctions.rectJson(r.bounds), count: r.line.length, samples: r.line.filter((_, i) => i % 8 === 0).map(point),
      trimmedEnd: point(trimmed[trimmed.length - 1]), distanceToOrigin: r.distance(0, 0),
      handles: r.handles(40, true).map((h) => ({ kind: h.kind, index: h.index, position: point(h.position) })),
    }
  },

  bendJson(b: ConnectionBend): JsonObject {
    return b.points ? { shape: b.shape, points: b.points.map((p) => ({ x: p.x, y: p.y })) } : { shape: b.shape }
  },

  rectJson(r: Rect): JsonObject {
    return { x: r.x, y: r.y, w: r.w, h: r.h }
  },

  nodes(v: JsonValue | undefined): LayoutNode[] {
    return (arrayValue(v) ?? []).map((it) => {
      const c = strAt(it, 'color')
      return { id: strAt(it, 'id') ?? '', w: dblAt(it, 'w') ?? 0.0, h: dblAt(it, 'h') ?? 0.0, color: c == null ? null : itemColorFrom(c) }
    })
  },

  positionsJson(p: Map<string, { x: number; y: number }>): JsonObject {
    const out: JsonObject = {}
    for (const [id, point] of p) out[id] = [point.x, point.y]
    return out
  },

  outlineJson(n: OutlineNode): JsonObject {
    return jsonObject({
      text: n.text, body: [...n.body], isHeading: n.isHeading, noteText: outlineNoteText(n), children: n.children.map(PureFunctions.outlineJson),
    })
  },
}

/** Outcome of one case of a pure file. */
export interface PureCaseResult {
  index: number
  fn: string
  /** Reason when the function is in `PURE_SKIPS` (the case did not run). */
  skipped: string | null
  /** Differences from the golden (empty = conforms). */
  failures: string[]
}

/** The cases of a pure file (absolute path) as `{fn, in}` pairs; null when the file has no `cases`. */
export function pureCases(file: string): Array<{ fn: string; input: JsonValue | undefined }> | null {
  const list = arrayValue(jsonGet(loadJson(file), 'cases'))
  if (list == null) return null
  return list.map((c) => ({ fn: stringValue(jsonGet(c, 'fn')) ?? '', input: jsonGet(c, 'in') }))
}

/** Output of one case as recorded: `{fn, out}`, a thrown `LienzoError` as its error JSON. */
export function runPureCase(fn: string, input: JsonValue | undefined, root: string | null = CORPUS_ROOT): JsonObject {
  let out: JsonValue
  try {
    out = PureFunctions.run(fn, input, root)
  } catch (e) {
    if (!(e instanceof LienzoError)) throw e
    out = errorJson(e)
  }
  return { fn, out }
}

/** Runs every case of a pure file (absolute path) against its golden, case by case. */
export function runPureFile(file: string): PureCaseResult[] {
  const cases = pureCases(file)
  if (cases == null) return [{ index: 0, fn: '', skipped: null, failures: [`${basename(file)}: no cases`] }]
  let expected: JsonValue[] | null = null
  let missing: string | null = null
  try {
    expected = arrayValue(jsonGet(loadJson(expectedPath(file)), 'results'))
  } catch {
    missing = `missing ${basename(expectedPath(file))}`
  }
  const results: PureCaseResult[] = cases.map(({ fn, input }, index) => {
    const skipped = PURE_SKIPS.get(fn) ?? null
    if (skipped != null) return { index, fn, skipped, failures: [] }
    const failures: string[] = []
    if (expected == null) {
      failures.push(missing ?? `${basename(expectedPath(file))}: no results`)
    } else if (index >= expected.length) {
      failures.push(`$.results[${index}]: no recorded output`)
    } else {
      try {
        JsonDiff.compare(expected[index], runPureCase(fn, input), `$.results[${index}]`, failures)
      } catch (e) {
        failures.push(`${basename(file)} case #${index} (${fn}): unexpected error ${e instanceof Error ? e.stack ?? e.message : String(e)}`)
      }
    }
    return { index, fn, skipped, failures }
  })
  if (expected != null && expected.length !== cases.length) {
    results.push({ index: cases.length, fn: '', skipped: null, failures: [`$.results: expected ${expected.length} elements, got ${cases.length}`] })
  }
  return results
}

/**
 * Runs one pure file (name under `pure/`) like `ConformanceCorpus.pure`: its differences from the golden
 * (empty = conforms). With skipped functions the file is compared case by case; otherwise as a whole.
 */
export function pure(name: string): string[] {
  const file = corpusPath('pure', name)
  const cases = pureCases(file)
  if (cases == null) return [`${name}: no cases`]
  if (cases.some((c) => PURE_SKIPS.has(c.fn))) return runPureFile(file).flatMap((r) => r.failures)
  const outputs: JsonValue[] = []
  for (let index = 0; index < cases.length; index++) {
    try {
      outputs.push(runPureCase(cases[index].fn, cases[index].input))
    } catch (e) {
      return [`${name} case #${index} (${cases[index].fn}): unexpected error ${String(e)}`]
    }
  }
  return check(file, { results: outputs })
}
