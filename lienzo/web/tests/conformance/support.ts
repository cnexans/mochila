// Shared helpers of the conformance runner (a port of `ConformanceRunner.kt`, see lienzo/conformance/README.md):
// corpus files, error encoding and the comparison with the goldens. Used by the pure runner (`pure.ts`) and the
// scenario runner (`scenarios.ts`).
import { existsSync, readFileSync, readdirSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { LienzoError } from '../../src/core/errors'
import type { JsonObject, JsonValue } from '../../src/core/json'
import { encodeJson, isJsonObject, jsonGet, parseJsonBytes } from '../../src/core/json'

/** The corpus directory (pure/, scenarios/, schema.json, archives/, assets/, http/). */
export const CORPUS_ROOT = fileURLToPath(new URL('../../../conformance', import.meta.url))

/** Absolute path of a file under the corpus (`assets/pixel.png`). */
export function corpusPath(...relative: string[]): string {
  return join(CORPUS_ROOT, ...relative)
}

/** Bytes of a file (absolute path). */
export function readBytes(path: string): Uint8Array {
  const b = readFileSync(path)
  return new Uint8Array(b.buffer, b.byteOffset, b.byteLength).slice()
}

/** Parses a JSON file (absolute path) like the core does (`parseJsonBytes`). */
export function loadJson(path: string): JsonValue {
  return parseJsonBytes(readBytes(path))
}

/** Input files of a corpus directory (`pure`, `scenarios`): `*.json` without the goldens, sorted. */
export function fixtures(dir: string): string[] {
  let names: string[]
  try {
    names = readdirSync(corpusPath(dir))
  } catch {
    return []
  }
  return names.filter((n) => n.endsWith('.json') && !n.endsWith('.expected.json')).sort()
}

/** Every case as `pure/<file>`, `schema/schema.json` or `scenarios/<file>`, in a stable order. */
export function cases(): string[] {
  return [...fixtures('pure').map((n) => `pure/${n}`), 'schema/schema.json', ...fixtures('scenarios').map((n) => `scenarios/${n}`)]
}

/** Timestamps are dropped from outputs before they are compared. */
export const TIMESTAMP_KEYS: ReadonlySet<string> = new Set(['createdAt', 'updatedAt', 'at', 'exportedAt'])

/** Prefix of the `invalid` error for archives that are not valid JSON of the right shape. */
export const UNDECODABLE_ARCHIVE = 'not a valid .lienzo file: '

/** A thrown `LienzoError` as recorded in outputs: `{"error": {"code", "message", "hint"?, "candidates"?}}`. */
export function errorJson(e: LienzoError): JsonObject {
  return { error: jsonGet(e.jsonObject, 'error') ?? null }
}

/** Runs `body`; a thrown `LienzoError` becomes its `errorJson` (anything else propagates). */
export function orErrorJson(body: () => JsonValue): JsonValue {
  try {
    return body()
  } catch (e) {
    if (e instanceof LienzoError) return errorJson(e)
    throw e
  }
}

function show(v: JsonValue | undefined): string {
  return v === undefined ? 'undefined' : encodeJson(v)
}

export const JsonDiff = {
  /** Numbers compare with a 1e-6 relative tolerance; everything else exactly. */
  compare(e: JsonValue, a: JsonValue, path: string, failures: string[]): void {
    if (typeof e === 'number' && typeof a === 'number') {
      if (Math.abs(e - a) > 1e-6 * Math.max(1.0, Math.abs(e), Math.abs(a))) failures.push(`${path}: expected ${e}, got ${a}`)
    } else if (isJsonObject(e) && isJsonObject(a)) {
      const keys = [...new Set([...Object.keys(e), ...Object.keys(a)])].sort()
      for (const k of keys) {
        const xv = jsonGet(e, k)
        const yv = jsonGet(a, k)
        if (xv === undefined) { failures.push(`${path}.${k}: unexpected key (value ${show(yv)})`); continue }
        if (yv === undefined) { failures.push(`${path}.${k}: missing (expected ${show(xv)})`); continue }
        JsonDiff.compare(xv, yv, `${path}.${k}`, failures)
      }
    } else if (Array.isArray(e) && Array.isArray(a)) {
      if (e.length !== a.length) failures.push(`${path}: expected ${e.length} elements, got ${a.length}: ${show(a)}`)
      for (let i = 0; i < Math.min(e.length, a.length); i++) JsonDiff.compare(e[i], a[i], `${path}[${i}]`, failures)
    } else if (e !== a) {
      failures.push(`${path}: expected ${show(e)}, got ${show(a)}`)
    }
  },
}

/** Path of the golden of an input file (`x.json` → `x.expected.json`). */
export function expectedPath(file: string): string {
  return join(dirname(file), basename(file).replace(/\.json$/, '') + '.expected.json')
}

/**
 * Differences between `actual` and the golden of `file` (absolute path of the input; `expectedOnly`: the file is
 * the golden itself). Empty = conforms.
 */
export function check(file: string, actual: JsonValue, expectedOnly = false): string[] {
  const expectedFile = expectedOnly ? file : expectedPath(file)
  if (!existsSync(expectedFile)) {
    return [`missing ${basename(expectedFile)}: record it with LIENZO_CONFORMANCE_RECORD=1 swift test --filter ConformanceTests`]
  }
  const failures: string[] = []
  JsonDiff.compare(loadJson(expectedFile), actual, '$', failures)
  return failures
}
