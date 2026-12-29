// Port of LienzoCore `Errors.swift` / `Errors.kt`.
import type { JsonValue } from './json'

/** Stable, machine-readable error codes (same raw values as LienzoCore). */
export type LienzoErrorCode =
  | 'not_found' | 'ambiguous' | 'readonly' | 'cycle' | 'invalid' | 'io' | 'database' | 'network' | 'conflict'

export const LienzoErrorCodes: Record<LienzoErrorCode, { exitCode: number }> = {
  not_found: { exitCode: 3 },
  ambiguous: { exitCode: 4 },
  readonly: { exitCode: 5 },
  cycle: { exitCode: 6 },
  invalid: { exitCode: 2 },
  io: { exitCode: 1 },
  database: { exitCode: 1 },
  network: { exitCode: 1 },
  conflict: { exitCode: 7 },
}

/** A candidate listed by an `ambiguous` error. */
export interface Candidate {
  id: string
  entity: string
  title: string
  path: string | null
}

export function candidateToJson(c: Candidate): JsonValue {
  const o: { [k: string]: JsonValue } = { id: c.id, entity: c.entity, title: c.title }
  if (c.path != null) o.path = c.path
  return o
}

/** True for errors thrown by the SQLite WASM module. */
export function isSqliteError(t: unknown): boolean {
  return t instanceof Error && (t.name === 'SQLite3Error' || t.constructor?.name === 'SQLite3Error')
}

/** The single error type thrown by the Lienzo core (Kotlin `LienzoException`, Swift `LienzoError`). */
export class LienzoError extends Error {
  readonly code: LienzoErrorCode
  readonly hint: string | null
  readonly candidates: Candidate[] | null

  constructor(code: LienzoErrorCode, message: string, hint: string | null = null, candidates: Candidate[] | null = null, cause?: unknown) {
    super(message, cause === undefined ? undefined : { cause })
    this.name = 'LienzoError'
    this.code = code
    this.hint = hint
    this.candidates = candidates
  }

  /** `{"error":{"code","message","hint","candidates"}}` */
  get jsonObject(): JsonValue {
    const e: { [k: string]: JsonValue } = { code: this.code, message: this.message }
    if (this.hint != null) e.hint = this.hint
    if (this.candidates != null) e.candidates = this.candidates.map(candidateToJson)
    return { error: e }
  }

  override toString(): string {
    return `${this.code}: ${this.message}`
  }

  /** Same error with `message` replaced (plan errors are prefixed with the op index). */
  withMessage(newMessage: string): LienzoError {
    const e = new LienzoError(this.code, newMessage, this.hint, this.candidates, this.cause)
    e.stack = this.stack
    return e
  }

  static notFound(what: string, ref: string, hint: string | null = null): LienzoError {
    return new LienzoError('not_found', `${what} not found: ${ref}`, hint)
  }

  static invalid(message: string, hint: string | null = null): LienzoError {
    return new LienzoError('invalid', message, hint)
  }

  /** Wraps anything thrown into a `LienzoError` (SQLite -> `database`, everything else -> `invalid`). */
  static wrap(t: unknown): LienzoError {
    if (t instanceof LienzoError) return t
    const message = t instanceof Error ? t.message || String(t) : String(t)
    return new LienzoError(isSqliteError(t) ? 'database' : 'invalid', message, null, null, t)
  }
}
