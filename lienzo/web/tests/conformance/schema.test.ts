// A fresh library must have the schema recorded in lienzo/conformance/schema.json. The journal mode is not
// compared: a browser library is an in-memory database (no WAL).
import { beforeAll, describe, expect, it } from 'vitest'
import { SqliteDatabase, loadSqlite } from '../../src/core/database'
import { LienzoVersion } from '../../src/core/identifiers'
import type { JsonObject } from '../../src/core/json'
import { isJsonObject } from '../../src/core/json'
import { LienzoStore } from '../../src/core/store'
import { ConformanceDump } from './scenarios'
import { JsonDiff, corpusPath, loadJson } from './support'

describe('conformance schema', () => {
  beforeAll(async () => {
    await loadSqlite()
  })

  it('a fresh library matches schema.json', () => {
    const store = new LienzoStore()
    const actual = ConformanceDump.schema(store)
    const expected = loadJson(corpusPath('schema.json'))
    expect(isJsonObject(expected)).toBe(true)
    const e: JsonObject = { ...(expected as JsonObject) }
    delete e.journalMode
    delete actual.journalMode
    const failures: string[] = []
    JsonDiff.compare(e, actual, '$', failures)
    store.close()
    expect(failures, failures.join('\n')).toEqual([])
  })

  it('reopening a library does not migrate again', () => {
    const store = new LienzoStore()
    const bytes = store.db.exportBytes()
    store.close()
    const reopened = new LienzoStore(new SqliteDatabase(bytes))
    expect(reopened.db.scalarInt('PRAGMA user_version')).toBe(LienzoVersion.SCHEMA)
    expect(ConformanceDump.schema(reopened).objects).toEqual(ConformanceDump.schema(new LienzoStore()).objects)
    reopened.close()
  })
})
