// Thin SQLite wrapper over the official SQLite WASM build, mirroring LienzoCore's `SQLiteDatabase` (SQLite.swift /
// Database.kt): typed rows, cached prepared statements and `writeTransaction` (BEGIN IMMEDIATE; nested calls become
// savepoints). The database lives in memory; `exportBytes` / `openBytes` move it to and from browser storage.
// Everything is synchronous once `loadSqlite()` has resolved.
import sqlite3InitModule from '@sqlite.org/sqlite-wasm'
import { LienzoError, isSqliteError } from './errors'
import { clampToInt, swiftDouble, swiftParseDouble } from './swiftText'

type Sqlite3 = Awaited<ReturnType<typeof sqlite3InitModule>>
type OoDb = InstanceType<Sqlite3['oo1']['DB']>
type OoStmt = ReturnType<OoDb['prepare']>

let sqlite3: Sqlite3 | null = null
let loading: Promise<Sqlite3> | null = null

/** Loads the SQLite WASM module (once). Must resolve before a `SqliteDatabase` is created. */
export function loadSqlite(): Promise<Sqlite3> {
  if (!loading) {
    loading = (sqlite3InitModule as unknown as (o?: object) => Promise<Sqlite3>)({ print: () => {}, printErr: () => {} }).then((s) => {
      sqlite3 = s
      return s
    })
  }
  return loading
}

/** A bindable value. Booleans bind as 0/1; integral numbers as INTEGER, others as REAL. */
export type SqlArg = string | number | bigint | boolean | Uint8Array | null | undefined

export type SqlColumnType = 'int' | 'double' | 'text' | 'blob' | 'null'

/** A result row with typed accessors (same conversions as LienzoCore's `SQLRow`). */
export class SqlRow {
  constructor(
    private readonly columns: Map<string, number>,
    readonly values: unknown[],
    readonly types: SqlColumnType[],
  ) {}

  /** Column names in query order. */
  get columnNames(): string[] {
    return [...this.columns.entries()].sort((a, b) => a[1] - b[1]).map((e) => e[0])
  }

  private at(name: string): [unknown, SqlColumnType] {
    const i = this.columns.get(name)
    return i === undefined ? [null, 'null'] : [this.values[i], this.types[i]]
  }

  isNull(name: string): boolean {
    return this.at(name)[1] === 'null'
  }

  string(name: string): string | null {
    const [v, t] = this.at(name)
    switch (t) {
      case 'text': return v as string
      case 'int': return String(v)
      case 'double': return swiftDouble(v as number)
      case 'blob': return new TextDecoder().decode(v as Uint8Array)
      default: return null
    }
  }

  double(name: string): number | null {
    const [v, t] = this.at(name)
    switch (t) {
      case 'double': return v as number
      case 'int': return Number(v)
      case 'text': return swiftParseDouble(v as string)
      default: return null
    }
  }

  /** Integer value (64-bit values beyond 2^53 lose precision; the schema never stores them). */
  long(name: string): number | null {
    const [v, t] = this.at(name)
    switch (t) {
      case 'int': return Number(v)
      case 'double': return Number.isNaN(v as number) ? 0 : Math.trunc(v as number)
      case 'text': return /^[+-]?\d+$/.test(v as string) ? Number(v) : null
      default: return null
    }
  }

  int(name: string): number | null {
    const l = this.long(name)
    return l == null ? null : clampToInt(l)
  }

  bool(name: string): boolean {
    return (this.long(name) ?? 0) !== 0
  }

  date(name: string): number {
    return this.double(name) ?? 0
  }

  blob(name: string): Uint8Array | null {
    const [v, t] = this.at(name)
    return t === 'blob' ? (v as Uint8Array) : null
  }
}

const TYPE_BY_CODE: Record<number, SqlColumnType> = { 1: 'int', 2: 'double', 3: 'text', 4: 'blob', 5: 'null' }

export class SqliteDatabase {
  private readonly db: OoDb
  private readonly s3: Sqlite3
  private readonly statementCache = new Map<string, OoStmt>()
  private depth = 0
  private closed = false

  /** Called after every outermost COMMIT (persistence hook of the web app). */
  onCommit: (() => void) | null = null

  /** Opens an empty in-memory database, or one restored from `bytes` (a database file image). */
  constructor(bytes?: Uint8Array | null) {
    if (!sqlite3) throw new LienzoError('io', 'SQLite is not loaded (await loadSqlite() first)')
    this.s3 = sqlite3
    try {
      this.db = new sqlite3.oo1.DB(':memory:', 'c')
      if (bytes && bytes.length > 0) {
        const p = sqlite3.wasm.allocFromTypedArray(bytes)
        const flags = sqlite3.capi.SQLITE_DESERIALIZE_FREEONCLOSE | sqlite3.capi.SQLITE_DESERIALIZE_RESIZEABLE
        const rc = sqlite3.capi.sqlite3_deserialize(this.db.pointer!, 'main', p, bytes.length, bytes.length, flags)
        this.db.checkRc(rc)
        // A file image written in WAL mode cannot be opened by the in-memory VFS until its header says "rollback".
        this.exec('PRAGMA journal_mode=DELETE')
      }
    } catch (e) {
      if (e instanceof LienzoError) throw e
      throw new LienzoError('io', `cannot open database: ${(e as Error).message}`)
    }
    this.exec('PRAGMA foreign_keys=OFF')
  }

  /** The database as a SQLite file image. */
  exportBytes(): Uint8Array {
    return this.s3.capi.sqlite3_js_db_export(this.db)
  }

  close(): void {
    if (this.closed) return
    this.closed = true
    for (const s of this.statementCache.values()) {
      try { s.finalize() } catch { /* ignore */ }
    }
    this.statementCache.clear()
    this.db.close()
  }

  private error(e: unknown, sql: string): LienzoError {
    const msg = (e as Error).message || 'SQLite error'
    return new LienzoError('database', `${msg} in: ${sql}`)
  }

  /** Executes one or more statements without arguments (no statement caching). */
  exec(sql: string): void {
    try {
      this.db.exec(sql)
    } catch (e) {
      if (!isSqliteError(e)) throw e
      throw this.error(e, sql)
    }
  }

  private prepared(sql: string): OoStmt {
    const cached = this.statementCache.get(sql)
    if (cached) {
      cached.reset(true)
      return cached
    }
    const s = this.db.prepare(sql)
    this.statementCache.set(sql, s)
    return s
  }

  private bind(s: OoStmt, args: readonly SqlArg[]): void {
    for (let i = 0; i < args.length; i++) {
      const a = args[i]
      const idx = i + 1
      if (a === null || a === undefined) s.bind(idx, null)
      else if (typeof a === 'boolean') s.bind(idx, a ? 1 : 0)
      else s.bind(idx, a as never)
    }
  }

  /** Runs a statement; returns the number of changed rows. */
  run(sql: string, ...args: SqlArg[]): number {
    try {
      const s = this.prepared(sql)
      try {
        this.bind(s, args)
        while (s.step()) { /* drain */ }
      } finally {
        s.reset()
      }
      return this.db.changes()
    } catch (e) {
      if (!isSqliteError(e)) throw e
      throw this.error(e, sql)
    }
  }

  query(sql: string, ...args: SqlArg[]): SqlRow[] {
    return this.queryList(sql, args)
  }

  queryList(sql: string, args: readonly SqlArg[]): SqlRow[] {
    try {
      const s = this.prepared(sql)
      try {
        this.bind(s, args)
        const count = s.columnCount
        const columns = new Map<string, number>()
        for (let c = 0; c < count; c++) columns.set(s.getColumnName(c), c)
        const rows: SqlRow[] = []
        const capi = this.s3.capi
        while (s.step()) {
          const values: unknown[] = new Array(count)
          const types: SqlColumnType[] = new Array(count)
          for (let c = 0; c < count; c++) {
            const t = TYPE_BY_CODE[capi.sqlite3_column_type(s.pointer!, c)] ?? 'null'
            types[c] = t
            if (t === 'int') {
              const big = capi.sqlite3_column_int64(s.pointer!, c) as unknown as bigint | number
              const n = Number(big)
              values[c] = Number.isSafeInteger(n) ? n : big
            } else if (t === 'double') values[c] = capi.sqlite3_column_double(s.pointer!, c)
            else if (t === 'text') values[c] = s.getString(c)
            else if (t === 'blob') values[c] = s.getBlob(c)
            else values[c] = null
          }
          rows.push(new SqlRow(columns, values, types))
        }
        return rows
      } finally {
        s.reset()
      }
    } catch (e) {
      if (!isSqliteError(e)) throw e
      throw this.error(e, sql)
    }
  }

  queryOne(sql: string, ...args: SqlArg[]): SqlRow | null {
    return this.queryList(sql, args)[0] ?? null
  }

  scalarInt(sql: string, ...args: SqlArg[]): number {
    const row = this.queryList(sql, args)[0]
    if (!row || row.values.length === 0) return 0
    const v = row.values[0]
    switch (row.types[0]) {
      case 'int': return Number(v)
      case 'double': return Number.isNaN(v as number) ? 0 : Math.trunc(v as number)
      case 'text': return /^[+-]?\d+$/.test(v as string) ? Number(v) : 0
      default: return 0
    }
  }

  get transactionDepth(): number {
    return this.depth
  }

  get isInTransaction(): boolean {
    return this.depth > 0
  }

  /** Write transaction (BEGIN IMMEDIATE); nested calls use savepoints and roll back only their part. */
  writeTransaction<T>(body: () => T): T {
    if (this.depth > 0) {
      const name = `sp${this.depth}`
      this.exec(`SAVEPOINT ${name}`)
      this.depth++
      try {
        const result = body()
        this.depth--
        this.exec(`RELEASE ${name}`)
        return result
      } catch (t) {
        this.depth--
        try { this.exec(`ROLLBACK TO ${name}`) } catch { /* ignore */ }
        try { this.exec(`RELEASE ${name}`) } catch { /* ignore */ }
        throw t
      }
    }
    this.exec('BEGIN IMMEDIATE')
    this.depth = 1
    let result: T
    try {
      result = body()
      this.exec('COMMIT')
      this.depth = 0
    } catch (t) {
      this.depth = 0
      try { this.exec('ROLLBACK') } catch { /* ignore */ }
      throw t
    }
    this.onCommit?.()
    return result
  }

  /** Consistent read snapshot, or the enclosing transaction (a single connection: no BEGIN needed). */
  readTransaction<T>(body: () => T): T {
    return body()
  }

  get userVersion(): number {
    try { return this.scalarInt('PRAGMA user_version') } catch { return 0 }
  }

  setUserVersion(v: number): void {
    this.exec(`PRAGMA user_version = ${v}`)
  }

  integrityCheck(): string {
    return this.queryOne('PRAGMA integrity_check')?.string('integrity_check') ?? 'unknown'
  }
}
