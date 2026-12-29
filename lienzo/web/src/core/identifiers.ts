// Port of LienzoCore `Identifiers.swift` / `Identifiers.kt`.
import { trimSwiftWhitespaceAndNewlines } from './swiftText'

/** Library version and schema version (`PRAGMA user_version`). */
export const LienzoVersion = { CURRENT: '0.2.0', SCHEMA: 2 } as const

/** Random short ids: 10 chars from an alphabet without ambiguous glyphs (no l, o, 0, 1). */
export const IdGenerator = {
  ALPHABET: 'abcdefghijkmnpqrstuvwxyz23456789',
  LENGTH: 10,

  make(): string {
    // 32 symbols: 5 bits per byte, no modulo bias.
    const bytes = new Uint8Array(10)
    globalThis.crypto.getRandomValues(bytes)
    let s = ''
    for (let i = 0; i < 10; i++) s += IdGenerator.ALPHABET[bytes[i] & 31]
    return s
  },

  /** True when `s` looks like a full id (10 chars of the alphabet). */
  isId(s: string): boolean {
    return s.length === 10 && [...s].every((c) => IdGenerator.ALPHABET.includes(c))
  },

  /** True when `s` could be an id prefix (4–10 chars of the alphabet). */
  isPrefix(s: string): boolean {
    return s.length >= 4 && s.length <= 10 && [...s].every((c) => IdGenerator.ALPHABET.includes(c))
  },
}

/** Actor strings: `user` for the app, `agent:<name>` for agents. */
export const Actor = {
  USER: 'user',
  DEFAULT_CLI: 'agent:cli',

  /** Agents are every actor that is not the human user (`user` or `user:<name>`) nor a synced device (`sync:…`). */
  isAgent(actor: string): boolean {
    return !(actor === 'user' || actor.startsWith('user:') || Actor.isSync(actor))
  },

  /** Changes applied from another of the user's devices by local sync. */
  isSync(actor: string): boolean {
    return actor.startsWith('sync:')
  },

  /** `claude` -> `agent:claude`, `user` stays `user`, empty -> `agent:cli`. */
  normalize(raw: string | null | undefined): string {
    const s = trimSwiftWhitespaceAndNewlines(raw ?? '')
    if (s.length === 0) return Actor.DEFAULT_CLI
    if (s === 'user' || s.startsWith('user:') || s.startsWith('agent:')) return s
    return `agent:${s}`
  },

  /** `agent:claude-code` -> `claude-code`, `user` -> `user`. */
  displayName(actor: string): string {
    if (actor.startsWith('agent:')) return actor.substring(6)
    if (actor.startsWith('user:')) return actor.substring(5)
    return actor
  },
}
