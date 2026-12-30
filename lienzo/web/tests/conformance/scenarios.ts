// Scenario half of the conformance runner (a port of `ScenarioRun` / `ConformanceDump` in `ConformanceRunner.kt`,
// see lienzo/conformance/README.md): a fresh in-memory library, an optional seed with fixed ids, then steps whose
// normalized outputs are compared with the goldens.
import { basename } from 'node:path'
import {
  acceptBatch, activity, batchActivityToJson, batches, changes, discardBatch, undoBatch, undoReportToJson,
} from '../../src/core/batches'
import { LienzoError, candidateToJson } from '../../src/core/errors'
import {
  createFolder, deleteFolder, folderDeletionToJson, moveBoardTo, moveFolder, renameFolder,
} from '../../src/core/folders'
import { restoreTrash, trashEntryForEntity, trashList } from '../../src/core/trash'
import type { TrashEntry } from '../../src/core/trash'
import {
  archiveImportResultToJson, archiveToJson, decodeArchive, encodeArchiveBytes, exportArchive, importArchive, renderMarkdown,
} from '../../src/core/exchange'
import type { LienzoArchive } from '../../src/core/exchange'
import type { Placement } from '../../src/core/geometry'
import { placementDirectionFrom } from '../../src/core/geometry'
import {
  backlinkToJson, backlinks, boardInfo, boardInfoToJson, detail, itemDetailToJson, itemSummaryToJson, list, neighborHitToJson,
  neighbors, pathStepToJson, shortestPath, traversalDirectionFrom, tree, treeNodeToJson,
} from '../../src/core/graph'
import { Actor, IdGenerator, LienzoVersion } from '../../src/core/identifiers'
import type { JsonObject, JsonValue } from '../../src/core/json'
import { arrayValue, boolValue, doubleValue, isJsonObject, jsonGet, stringValue } from '../../src/core/json'
import { layoutModeFrom } from '../../src/core/layout'
import { markdownImportModeFrom, markdownImportResultToJson } from '../../src/core/markdownImport'
import type { Asset, ConnectionShape, ConnectionStyle, ItemColor } from '../../src/core/models'
import {
  assetToJson, batchStatusFrom, batchToJson, boardPermissionFrom, boardSnapshotToJson, boardToJson, changeToJson,
  connectionPointsFromJson, connectionShapeFrom, connectionStyleFrom, connectionToJson, folderToJson, itemColorFrom, itemColorParse, itemToJson, linkToJson, makeBoard, makeConnection,
} from '../../src/core/models'
import { Plan, applyPlan, planResultToJson } from '../../src/core/plan'
import { Schema } from '../../src/core/schema'
import type { ResolvedRef } from '../../src/core/store'
import {
  BOARD_COLUMNS, CONNECTION_COLUMNS, FOLDER_COLUMNS, ITEM_COLUMNS, LienzoStore, assetFromRow, batchFromRow, boardFromRow,
  boardListEntryToJson, changeFromRow, connectionFromRow, folderFromRow, folderListEntryToJson, itemFromRow, linkFromRow, resolvedRefBoardId, resolvedRefId, searchHitToJson,
  wikiLinkIssueToJson,
} from '../../src/core/store'
import type { Some, Writer } from '../../src/core/writer'
import { importMarkdown } from '../../src/core/writerMarkdownImport'
import type { ConnectionPatch, ItemPatch, MoveTarget } from '../../src/core/writerOps'
import {
  addLink, autoLayout, boardCreationToJson, connect, createBoard, deleteBoard, deleteEntities, deleteResultToJson, disconnect,
  disconnectBetween, duplicateItems, editItem, moveBoard, moveItems, renameBoard, setPermission, updateConnection,
} from '../../src/core/writerOps'
import { PureFunctions } from './pure'
import { CORPUS_ROOT, JsonDiff, TIMESTAMP_KEYS, UNDECODABLE_ARCHIVE, corpusPath, errorJson, expectedPath, loadJson, readBytes } from './support'

/** Steps that need the link-preview stack (HTTP fixtures, HTML metadata fetch, image re-encoding), which is not ported. */
export class PreviewStackNeeded extends Error {
  constructor(op: string) {
    super(`step '${op}' needs the link-preview stack, which is not ported`)
  }
}

const toInt = (d: number): number => Math.trunc(d)

function strip(v: JsonValue): JsonValue {
  if (Array.isArray(v)) return v.map(strip)
  if (isJsonObject(v)) {
    const o: JsonObject = {}
    for (const [k, value] of Object.entries(v)) if (!TIMESTAMP_KEYS.has(k)) o[k] = strip(value)
    return o
  }
  return v
}

export const ConformanceDump = {
  /** The schema of a library: `sqlite_master`, the columns of the entity tables and the versions. */
  schema(store: LienzoStore): JsonObject {
    const db = store.db
    const objects = db.query('SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY name').map(
      (r): JsonValue => ({ type: r.string('type') ?? '', name: r.string('name') ?? '', table: r.string('tbl_name') ?? '', sql: r.string('sql') }),
    )
    const columns: JsonObject = {}
    for (const table of ['boards', 'items', 'connections', 'assets', 'batches', 'changes', 'links', 'folders']) {
      columns[table] = db.query(`PRAGMA table_info(${table})`).map(
        (r): JsonValue => ({
          name: r.string('name') ?? '', type: r.string('type') ?? '', notnull: r.int('notnull') ?? 0, default: r.string('dflt_value'),
          pk: r.int('pk') ?? 0,
        }),
      )
    }
    return {
      userVersion: db.scalarInt('PRAGMA user_version'), schemaVersion: LienzoVersion.SCHEMA,
      journalMode: db.query('PRAGMA journal_mode')[0]?.string('journal_mode') ?? '', migrations: [...Schema.migrations], objects,
      columns,
    }
  },

  /** Every row of the library, timestamps stripped. */
  library(store: LienzoStore): JsonObject {
    const db = store.db
    const dump: JsonObject = {
      boards: db.query(`SELECT ${BOARD_COLUMNS} FROM boards ORDER BY rowid`).map((r) => strip(boardToJson(boardFromRow(r)))),
      items: db.query(`SELECT ${ITEM_COLUMNS} FROM items ORDER BY rowid`).map((r) => strip(itemToJson(itemFromRow(r)))),
      connections: db.query(`SELECT ${CONNECTION_COLUMNS} FROM connections ORDER BY rowid`).map((r) => strip(connectionToJson(connectionFromRow(r)))),
      assets: db.query('SELECT * FROM assets ORDER BY id').map((r) => strip(assetToJson(assetFromRow(r)))),
      batches: db.query('SELECT * FROM batches ORDER BY rowid').map((r) => strip(batchToJson(batchFromRow(r)))),
      changes: db.query('SELECT * FROM changes ORDER BY seq').map((r) => strip(changeToJson(changeFromRow(r)))),
      links: db.query('SELECT * FROM links').map((r) => linkToJson(linkFromRow(r))),
      itemsFts: db.query('SELECT item_id, board_id, kind, title, body FROM items_fts').map(
        (r): JsonValue => ({
          itemId: r.string('item_id') ?? '', boardId: r.string('board_id') ?? '', kind: r.string('kind') ?? '', title: r.string('title') ?? '',
          body: r.string('body') ?? '',
        }),
      ),
      boardsFts: db.query('SELECT board_id, title FROM boards_fts').map(
        (r): JsonValue => ({ boardId: r.string('board_id') ?? '', title: r.string('title') ?? '' }),
      ),
    }
    // Only libraries that ever had a folder list them, so older goldens stay as they were.
    const folders = db.query(`SELECT ${FOLDER_COLUMNS} FROM folders ORDER BY rowid`).map((r) => strip(folderToJson(folderFromRow(r))))
    if (folders.length > 0) dump.folders = folders
    return dump
  },

  /** A trash entry without its random id and timestamps. */
  trash(e: TrashEntry): JsonObject {
    return {
      entity: e.entity, entityId: e.entityId, boardId: e.boardId, parentId: e.parentId, cardId: e.cardId, title: e.title,
      batchId: e.batchId, actor: e.actor, restored: e.restoredAt != null,
    }
  },
}

const LABEL_REGEX = /@([A-Za-z_][A-Za-z0-9_]*)/g
const ID_REGEX = /(?<![A-Za-z0-9])[a-km-np-z2-9]{10}(?![A-Za-z0-9])/g

/** One scenario: a fresh library, optional seed with fixed ids, then steps (see conformance/README.md). */
export class ScenarioRun {
  readonly store: LienzoStore
  /** id -> stable name (`@label`, `@B1`, … or the id itself for seeded entities). */
  private readonly names = new Map<string, string>()
  /** label -> id (labels are written `@label` in step inputs). */
  private readonly labels = new Map<string, string>()
  private readonly counters = new Map<string, number>()
  private readonly archives = new Map<string, LienzoArchive>()
  private lastSeq = 0
  private lastBatchRow = 0

  constructor(private readonly root: string = CORPUS_ROOT) {
    this.store = new LienzoStore()
    this.store.postsNotifications = false
  }

  close(): void {
    this.store.close()
  }

  seed(seed: JsonValue): void {
    const actor = stringValue(jsonGet(seed, 'actor')) ?? Actor.USER
    const seeded: string[] = []
    const s = (v: JsonValue, key: string) => stringValue(jsonGet(v, key))
    this.store.write(actor, 'seed', (w) => {
      for (const b of arrayValue(jsonGet(seed, 'boards')) ?? []) {
        const board = makeBoard({
          id: this.fixedId(b), title: s(b, 'title') ?? '', parentId: s(b, 'parentId'),
          permission: boardPermissionFrom(s(b, 'permission') ?? 'free') ?? 'free',
        })
        w.commitBoard(board, null)
        seeded.push(board.id)
      }
      for (const i of arrayValue(jsonGet(seed, 'items')) ?? []) {
        const id = this.fixedId(i)
        if (s(i, 'boardId') == null) throw LienzoError.invalid('seed item needs boardId')
        w.commitItem(PureFunctions.item(i), null)
        seeded.push(id)
      }
      for (const c of arrayValue(jsonGet(seed, 'connections')) ?? []) {
        const color = s(c, 'color')
        const style = s(c, 'style')
        const conn = makeConnection({
          id: this.fixedId(c), boardId: s(c, 'boardId') ?? '', fromId: s(c, 'fromId') ?? '', toId: s(c, 'toId') ?? '', label: s(c, 'label'),
          color: color == null ? null : itemColorFrom(color), style: style == null ? null : connectionStyleFrom(style),
        })
        w.commitConnection(conn, null)
        seeded.push(conn.id)
      }
    })
    for (const id of seeded) {
      this.names.set(id, id)
      this.labels.set(id, id)
    }
    this.assignNames(new Map(), 'seed')
  }

  private fixedId(v: JsonValue): string {
    const id = stringValue(jsonGet(v, 'id'))
    if (id == null || !IdGenerator.isId(id)) throw LienzoError.invalid('seed ids must be 10 chars of the id alphabet')
    return id
  }

  /** Runs one step and returns its normalized output. Throws `PreviewStackNeeded` (before touching the library). */
  step(raw: JsonValue): JsonValue {
    const s = this.substitute(raw)
    const stepLabels = new Map<string, string>()
    let result: JsonValue
    try {
      result = this.execute(s, stepLabels)
    } catch (e) {
      if (e instanceof PreviewStackNeeded) throw e
      if (e instanceof LienzoError) result = errorJson(e)
      else result = { error: { code: 'unexpected', message: e instanceof Error ? `${e.name}: ${e.message}\n${e.stack ?? ''}` : String(e) } }
    }
    try {
      this.assignNames(stepLabels, stringValue(jsonGet(s, 'nameBatch')))
    } catch {
      // As on the other platforms: naming never fails a step.
    }
    const normalized = this.normalize(result)
    return stringValue(jsonGet(s, 'do')) === 'snapshot' ? this.sortIndexes(normalized) : normalized
  }

  /** Index tables have no meaningful order: sort them by their (normalized) keys. */
  private sortIndexes(v: JsonValue): JsonValue {
    if (!isJsonObject(v)) return v
    const o: JsonObject = { ...v }
    const key = (e: JsonValue, fields: string[]) => fields.map((f) => stringValue(jsonGet(e, f)) ?? '').join('\u0001')
    const sorted = (name: string, fields: string[]) => {
      const a = arrayValue(o[name])
      if (!a) return
      o[name] = [...a].sort((x, y) => compareUtf16(key(x, fields), key(y, fields)))
    }
    sorted('links', ['sourceBoardId', 'sourceItemId', 'targetBoardId', 'targetItemId', 'kind'])
    sorted('itemsFts', ['itemId'])
    sorted('boardsFts', ['boardId'])
    return o
  }

  private str(s: JsonValue, key: string): string | null {
    const v = jsonGet(s, key)
    if (v == null) return null
    return stringValue(v)
  }

  private req(s: JsonValue, key: string): string {
    const v = this.str(s, key)
    if (v == null) throw LienzoError.invalid(`step needs '${key}'`)
    return v
  }

  private num(s: JsonValue, key: string): number | null {
    return doubleValue(jsonGet(s, key))
  }

  private ids(s: JsonValue, key = 'ids'): string[] {
    return (arrayValue(jsonGet(s, key)) ?? []).map((v) => {
      const ref = stringValue(v)
      if (ref == null) throw LienzoError.invalid('bad id')
      return this.resolveId(ref)
    })
  }

  private resolveId(ref: string): string {
    const id = resolvedRefId(this.store.resolve(ref))
    if (id == null) throw LienzoError.invalid("'/' is not an entity")
    return id
  }

  private batchId(s: JsonValue): string {
    return this.store.resolveBatch(this.req(s, 'batch')).id
  }

  private execute(s: JsonValue, stepLabels: Map<string, string>): JsonValue {
    const store = this.store
    const op = stringValue(jsonGet(s, 'do')) ?? ''
    const actor = stringValue(jsonGet(s, 'actor')) ?? Actor.USER
    const intent = this.str(s, 'intent')
    const write = <T>(body: (w: Writer) => T): T => store.write(actor, intent, body).value
    const boardOrNull = (key: string): string | null => {
      const ref = this.str(s, key)
      return ref == null ? null : store.resolveBoard(ref).id
    }
    const flag = (key: string, fallback: boolean): boolean => boolValue(jsonGet(s, key)) ?? fallback
    const titled = (b: { id: string; title: string }): JsonObject => ({ id: b.id, title: b.title })
    switch (op) {
      // Writes
      case 'apply': {
        const plan = Plan.parseValue(jsonGet(s, 'plan') ?? null)
        const r = applyPlan(store, plan, this.str(s, 'board'), actor, intent)
        for (const [k, v] of r.refs) stepLabels.set(k.split('.').join('_'), v)
        return planResultToJson(r)
      }
      case 'createBoard': {
        const parent = store.resolveParent(this.str(s, 'parent'))
        const folderRef = this.str(s, 'folder')
        const folder = folderRef == null ? null : store.resolveFolder(folderRef)
        const permission = boardPermissionFrom(this.str(s, 'permission') ?? 'free') ?? 'free'
        const r = write((w) =>
          createBoard(w, this.req(s, 'title'), parent?.id ?? null, { type: 'auto' }, permission, null, folder?.id ?? null))
        const label = this.str(s, 'as')
        if (label != null) {
          stepLabels.set(label, r.board.id)
          if (r.card) stepLabels.set(label + '_card', r.card.id)
        }
        return boardCreationToJson(r)
      }
      case 'renameBoard': {
        const b = store.resolveBoard(this.req(s, 'board'))
        return boardToJson(write((w) => renameBoard(w, b.id, this.req(s, 'title'))))
      }
      case 'setPermission': {
        const b = store.resolveBoard(this.req(s, 'board'))
        const p = boardPermissionFrom(this.req(s, 'permission'))
        if (!p) throw LienzoError.invalid('bad permission')
        return boardToJson(write((w) => setPermission(w, b.id, p)))
      }
      case 'deleteBoard': {
        const b = store.resolveBoard(this.req(s, 'board'))
        return deleteResultToJson(write((w) => deleteBoard(w, b.id)))
      }
      case 'moveBoard': {
        const b = store.resolveBoard(this.req(s, 'board'))
        // `folder` (a folder reference) or `root: true` use `moveBoardTo`; otherwise `parent` as before.
        const folderRef = this.str(s, 'folder')
        if (folderRef != null) {
          const folder = store.resolveFolder(folderRef)
          return boardToJson(write((w) => moveBoardTo(w, b.id, { type: 'folder', folderId: folder.id })))
        }
        if (boolValue(jsonGet(s, 'root')) === true) return boardToJson(write((w) => moveBoardTo(w, b.id, { type: 'root' })))
        const parent = store.resolveParent(this.str(s, 'parent'))
        return boardToJson(write((w) => moveBoard(w, b.id, parent?.id ?? null)))
      }
      case 'createFolder': {
        const parent = store.resolveFolderParent(this.str(s, 'parent'))
        const f = write((w) => createFolder(w, this.req(s, 'title'), parent?.id ?? null))
        const label = this.str(s, 'as')
        if (label != null) stepLabels.set(label, f.id)
        return folderToJson(f)
      }
      case 'renameFolder': {
        const f = store.resolveFolder(this.req(s, 'folder'))
        return folderToJson(write((w) => renameFolder(w, f.id, this.req(s, 'title'))))
      }
      case 'moveFolder': {
        const f = store.resolveFolder(this.req(s, 'folder'))
        const parent = store.resolveFolderParent(this.str(s, 'parent'))
        return folderToJson(write((w) => moveFolder(w, f.id, parent?.id ?? null)))
      }
      case 'deleteFolder': {
        const f = store.resolveFolder(this.req(s, 'folder'))
        return folderDeletionToJson(write((w) => deleteFolder(w, f.id)))
      }
      case 'trashList': return trashList(store).map(ConformanceDump.trash)
      case 'restoreTrash': {
        const id = this.req(s, 'entity')
        const entry = trashEntryForEntity(store, id)
        if (!entry) throw LienzoError.notFound('trash entry', id)
        return ConformanceDump.trash(write((w) => restoreTrash(w, entry.id)))
      }
      case 'edit': {
        const id = this.resolveId(this.req(s, 'item'))
        const patch = this.itemPatch(jsonGet(s, 'patch') ?? {})
        return itemToJson(write((w) => editItem(w, id, patch)))
      }
      case 'move': {
        const items = this.ids(s)
        const target = this.moveTarget(jsonGet(s, 'target') ?? null)
        return write((w) => moveItems(w, items, target)).map(itemToJson)
      }
      case 'duplicate': {
        const items = this.ids(s)
        return write((w) => duplicateItems(w, items, this.num(s, 'dx') ?? 30.0, this.num(s, 'dy') ?? 30.0)).map(itemToJson)
      }
      case 'delete': {
        const items = this.ids(s)
        return deleteResultToJson(write((w) => deleteEntities(w, items, flag('withBoards', false))))
      }
      case 'connect': {
        const from = this.resolveId(this.req(s, 'from'))
        const to = this.resolveId(this.req(s, 'to'))
        const color = this.colorValue(s)?.value ?? null
        const styleRaw = this.str(s, 'style')
        let style: ConnectionStyle | null = null
        if (styleRaw != null) {
          style = connectionStyleFrom(styleRaw)
          if (!style) throw LienzoError.invalid('bad style')
        }
        const shapeRaw = this.str(s, 'shape')
        const shape: ConnectionShape | null = connectionShapeFrom(shapeRaw)
        if (shapeRaw != null && !shape) throw LienzoError.invalid('bad shape')
        return connectionToJson(write((w) => connect(w, from, to, this.str(s, 'label'), color, style, shape)))
      }
      case 'updateConnection': {
        const id = this.resolveId(this.req(s, 'id'))
        const patch: ConnectionPatch = {}
        const label = jsonGet(s, 'label')
        if (label !== undefined) patch.label = { value: label === null ? null : stringValue(label) }
        const color = this.colorValue(s)
        if (color) patch.color = color
        const st = jsonGet(s, 'style')
        if (st !== undefined) {
          const raw = st === null ? null : stringValue(st)
          patch.style = { value: raw == null ? null : connectionStyleFrom(raw) }
        }
        const sh = jsonGet(s, 'shape')
        if (sh !== undefined) patch.shape = { value: sh === null ? null : connectionShapeFrom(stringValue(sh)) }
        const pts = jsonGet(s, 'points')
        if (pts !== undefined) patch.points = { value: pts === null ? null : connectionPointsFromJson(pts) }
        return connectionToJson(write((w) => updateConnection(w, id, patch)))
      }
      case 'disconnect': {
        const id = this.str(s, 'id')
        if (id != null) {
          const cid = this.resolveId(id)
          return connectionToJson(write((w) => disconnect(w, cid)))
        }
        const from = this.resolveId(this.req(s, 'from'))
        const to = this.resolveId(this.req(s, 'to'))
        return write((w) => disconnectBetween(w, from, to)).map(connectionToJson)
      }
      case 'layout': {
        const b = store.resolveBoard(this.req(s, 'board'))
        const mode = layoutModeFrom(this.req(s, 'mode'))
        if (!mode) throw LienzoError.invalid('bad mode')
        const items = jsonGet(s, 'items') === undefined ? null : this.ids(s, 'items')
        return write((w) => autoLayout(w, b.id, mode, items)).map(itemToJson)
      }
      case 'undo': {
        const id = this.batchId(s)
        return undoReportToJson(write((w) => undoBatch(w, id)))
      }
      case 'accept': {
        const id = this.batchId(s)
        return batchToJson(write((w) => acceptBatch(w, id)))
      }
      case 'discard': {
        const id = this.batchId(s)
        return undoReportToJson(write((w) => discardBatch(w, id)))
      }
      case 'importMarkdown': {
        const board = boardOrNull('board')
        const parent = store.resolveParent(this.str(s, 'parent'))
        const mode = markdownImportModeFrom(this.str(s, 'mode') ?? 'mindmap')
        if (!mode) throw LienzoError.invalid('bad mode')
        const r = write((w) => importMarkdown(w, this.req(s, 'markdown'), board, this.str(s, 'title'), parent?.id ?? null, mode))
        const label = this.str(s, 'as')
        if (label != null) stepLabels.set(label, r.boardId)
        return markdownImportResultToJson(r)
      }
      case 'importAsset': {
        const file = this.req(s, 'file')
        const bytes = readBytes(corpusPathIn(this.root, file))
        return assetToJson(store.importAsset(bytes, this.str(s, 'name') ?? basename(file), null, flag('requireImage', false)))
      }
      case 'exportArchive': {
        const b = store.resolveBoard(this.req(s, 'board'))
        const a = exportArchive(store, b.id, flag('withChildren', false), flag('includeAssetData', true))
        // Round trip through the file encoding, as a real export/import does.
        const decoded = decodeArchive(encodeArchiveBytes(a))
        this.archives.set(this.req(s, 'as'), decoded)
        const out = archiveToJson(decoded)
        if (boolValue(jsonGet(s, 'dataSummary')) === true) {
          // Asset bytes are pinned by `assets`; here only whether they travel.
          const assets = arrayValue(out.assets)
          if (assets) {
            out.assets = assets.map((asset) => {
              if (!isJsonObject(asset)) return asset
              const ao: JsonObject = { ...asset }
              ao.hasData = ao.data != null
              delete ao.data
              return ao
            })
          }
        }
        return out
      }
      case 'importArchive': {
        const label = this.str(s, 'archive')
        let archive: LienzoArchive
        if (label != null) {
          const known = this.archives.get(label)
          if (!known) throw LienzoError.invalid(`unknown archive ${label}`)
          archive = known
        } else {
          archive = decodeArchive(readBytes(corpusPathIn(this.root, this.req(s, 'file'))))
        }
        const parent = store.resolveParent(this.str(s, 'parent'))
        const linkFrom = boardOrNull('linkFrom')
        const r = write((w) => importArchive(w, archive, parent?.id ?? null, linkFrom))
        const as = this.str(s, 'as')
        if (as != null) stepLabels.set(as, r.rootBoardId)
        // Ids generated for entities the import skipped never reach the library: mark them.
        const out = archiveImportResultToJson(r)
        const m: JsonObject = {}
        for (const [k, id] of r.idMap) {
          const exists = store.board(id, true) != null || store.item(id, true) != null || store.connection(id, true) != null
          m[k] = exists ? id : '(unused)'
        }
        out.idMap = m
        return out
      }
      case 'decodeArchive': {
        const text = this.str(s, 'text')
        const data = text != null ? new TextEncoder().encode(text) : readBytes(corpusPathIn(this.root, this.req(s, 'file')))
        // The detail after "not a valid .lienzo file: " is the JSON library's own wording: only the outcome is pinned.
        let a: LienzoArchive
        try {
          a = decodeArchive(data)
        } catch (e) {
          if (!(e instanceof LienzoError) || !e.message.startsWith(UNDECODABLE_ARCHIVE)) throw e
          throw new LienzoError(e.code, UNDECODABLE_ARCHIVE.replace(/: $/, ''))
        }
        return { root: a.root, boards: a.boards.length, items: a.items.length, connections: a.connections.length, assets: a.assets.length }
      }
      // Link previews (recorded HTTP fixtures under conformance/http/<case>/): the preview stack is not ported.
      case 'previewLink': case 'fillLink': case 'refreshLink': case 'fillLinks': case 'refreshLinks':
        throw new PreviewStackNeeded(op)
      case 'addLink': {
        if (this.str(s, 'http') != null) throw new PreviewStackNeeded('addLink with http')
        const b = store.resolveBoard(this.req(s, 'board'))
        let placement: Placement = { type: 'auto' }
        const x = this.num(s, 'x')
        const y = this.num(s, 'y')
        if (x != null && y != null) placement = { type: 'at', x, y }
        const near = this.str(s, 'near')
        if (near != null) {
          placement = { type: 'near', itemId: this.resolveId(near), direction: placementDirectionFrom(this.str(s, 'dir') ?? 'right') ?? 'right' }
        }
        const created = store.write(actor, intent, (w) => addLink(w, b.id, this.req(s, 'url'), this.str(s, 'title'), null, null, placement))
        const as = this.str(s, 'as')
        if (as != null) stepLabels.set(as, created.value.id)
        return { placeholder: itemToJson(created.value), batchId: created.batch?.id ?? null }
      }
      case 'assets': {
        const sorted = [...store.assets()].sort(
          (a, b) => compareUtf16(a.originalName ?? '', b.originalName ?? '') || compareUtf16(a.id, b.id),
        )
        return sorted.map(assetJson)
      }
      // Reads
      case 'resolve': {
        const context = boardOrNull('context')
        return resolvedJson(store.resolve(this.req(s, 'ref'), context))
      }
      case 'resolveBoard': return titled(store.resolveBoard(this.req(s, 'ref')))
      case 'resolveParent': {
        const b = store.resolveParent(this.str(s, 'ref'))
        return b ? titled(b) : null
      }
      case 'resolveItem': {
        const context = boardOrNull('context')
        const i = store.resolveItem(this.req(s, 'ref'), context)
        return { id: i.id, title: store.displayTitle(i) }
      }
      case 'findCard': {
        const b = store.resolveBoard(this.req(s, 'board'))
        const i = store.findCard(this.req(s, 'ref'), b.id)
        return { id: i.id, title: store.displayTitle(i) }
      }
      case 'displayTitle': return store.displayTitle(store.requireItem(this.resolveId(this.req(s, 'item'))))
      case 'resolveWikiTarget': {
        const r = store.resolveWikiTarget(this.req(s, 'target'), boardOrNull('from'))
        switch (r.type) {
          case 'resolved': return { resolved: { boardId: r.boardId, itemId: r.itemId } }
          case 'unresolved': return { unresolved: true }
          case 'ambiguous': return { ambiguous: r.candidates.map(candidateToJson) }
        }
        break
      }
      case 'wikiLinkIssues': {
        const item = this.str(s, 'item')
        if (item != null) return store.wikiLinkIssues(store.requireItem(this.resolveId(item))).map(wikiLinkIssueToJson)
        const out: JsonObject = {}
        for (const [id, issues] of store.wikiLinkIssuesInBoard(store.resolveBoard(this.req(s, 'board')).id)) {
          out[id] = issues.map(wikiLinkIssueToJson)
        }
        return out
      }
      case 'previewItems':
        return store.previewItems(store.resolveBoard(this.req(s, 'board')).id, toInt(this.num(s, 'limit') ?? 10.0)).map(itemToJson)
      case 'children': return store.children(store.resolveBoard(this.req(s, 'board')).id).map(titled)
      case 'rootBoards': return store.rootBoards().map(titled)
      case 'folderList': return store.folderList().map(folderListEntryToJson)
      case 'resolveFolder': return folderToJson(store.resolveFolder(this.req(s, 'ref')))
      case 'snapshot': return ConformanceDump.library(store)
      case 'boardSnapshot': return boardSnapshotToJson(store.snapshot(store.resolveBoard(this.req(s, 'board')).id))
      case 'markdown': {
        const b = store.resolveBoard(this.req(s, 'board'))
        return renderMarkdown(store, b.id, toInt(this.num(s, 'depth') ?? 0.0))
      }
      case 'search': {
        const board = boardOrNull('board')
        const kindRaw = this.str(s, 'kind')
        const kind = kindRaw == null ? null : PureFunctions.kind(kindRaw)
        const hits = store.search(this.req(s, 'query'), board, kind, toInt(this.num(s, 'limit') ?? 50.0))
        return hits.map((h) => {
          const o = searchHitToJson(h)
          delete o.rank
          return o
        })
      }
      case 'tree': {
        const depth = this.num(s, 'depth')
        return tree(store, boardOrNull('board'), depth == null ? null : toInt(depth)).map(treeNodeToJson)
      }
      case 'boardList': return store.boardList().map(boardListEntryToJson)
      case 'list': return list(store, store.resolveBoard(this.req(s, 'board')).id).map(itemSummaryToJson)
      case 'detail': return itemDetailToJson(detail(store, this.resolveId(this.req(s, 'item'))))
      case 'neighbors': {
        const ref = store.resolve(this.req(s, 'ref'))
        const dir = traversalDirectionFrom(this.str(s, 'dir') ?? 'both') ?? 'both'
        return neighbors(store, ref, toInt(this.num(s, 'depth') ?? 1.0), dir).map(neighborHitToJson)
      }
      case 'backlinks': return backlinks(store, store.resolve(this.req(s, 'ref'))).map(backlinkToJson)
      case 'path': {
        const from = store.resolve(this.req(s, 'from'))
        const to = store.resolve(this.req(s, 'to'))
        return shortestPath(store, from, to, flag('directed', false)).map(pathStepToJson)
      }
      case 'boardInfo': return boardInfoToJson(boardInfo(store, store.resolveBoard(this.req(s, 'board')).id))
      case 'batches': {
        const statusRaw = this.str(s, 'status')
        const status = statusRaw == null ? null : batchStatusFrom(statusRaw)
        return batches(store, status, this.str(s, 'actorFilter'), boardOrNull('board')).map(batchToJson)
      }
      case 'activity':
        return activity(store, boardOrNull('board'), toInt(this.num(s, 'since') ?? 0.0), toInt(this.num(s, 'limit') ?? 20.0)).map(
          batchActivityToJson,
        )
      case 'changes': return changes(store, toInt(this.num(s, 'since') ?? 0.0), boardOrNull('board')).map(changeToJson)
    }
    throw LienzoError.invalid(`unknown step '${op}'`)
  }

  private colorValue(s: JsonValue): Some<ItemColor | null> | null {
    const v = jsonGet(s, 'color')
    if (v === undefined) return null
    const parsed = itemColorParse(v === null ? null : stringValue(v))
    if (!parsed.valid) throw LienzoError.invalid('bad color')
    return { value: parsed.color }
  }

  private itemPatch(p: JsonValue): ItemPatch {
    const patch: ItemPatch = {
      text: this.str(p, 'text'), title: this.str(p, 'title'), url: this.str(p, 'url'), summary: this.str(p, 'summary'),
      imageURL: this.str(p, 'imageURL'), siteName: this.str(p, 'siteName'), color: this.colorValue(p), x: this.num(p, 'x'),
      y: this.num(p, 'y'), w: this.num(p, 'w'),
    }
    const h = jsonGet(p, 'h')
    if (h !== undefined) patch.h = { value: h === null ? null : doubleValue(h) }
    const z = this.num(p, 'z')
    if (z != null) patch.z = toInt(z)
    const linkedBoard = this.str(p, 'linkedBoardId')
    if (linkedBoard != null) patch.linkedBoardId = this.store.resolveBoard(linkedBoard).id
    const linkedItem = jsonGet(p, 'linkedItemId')
    if (linkedItem !== undefined) {
      const ref = stringValue(linkedItem)
      patch.linkedItemId = { value: ref == null ? null : this.resolveId(ref) }
    }
    return patch
  }

  private moveTarget(t: JsonValue): MoveTarget {
    const to = arrayValue(jsonGet(t, 'to'))
    if (to && to.length === 2) return { type: 'to', x: doubleValue(to[0]) ?? 0.0, y: doubleValue(to[1]) ?? 0.0 }
    const by = arrayValue(jsonGet(t, 'by'))
    if (by && by.length === 2) return { type: 'by', dx: doubleValue(by[0]) ?? 0.0, dy: doubleValue(by[1]) ?? 0.0 }
    const near = this.str(t, 'near')
    if (near != null) {
      return { type: 'near', itemId: this.resolveId(near), direction: placementDirectionFrom(this.str(t, 'dir') ?? 'right') ?? 'right' }
    }
    const col = this.str(t, 'column')
    if (col != null) {
      const index = this.num(t, 'index')
      return { type: 'intoColumn', columnId: this.resolveId(col), index: index == null ? null : toInt(index) }
    }
    if (boolValue(jsonGet(t, 'out')) === true) return { type: 'outOfColumn' }
    const b = this.str(t, 'board')
    if (b != null) return { type: 'toBoard', boardId: this.store.resolveBoard(b).id, placement: { type: 'auto' } }
    throw LienzoError.invalid('bad move target')
  }

  // MARK: Names

  /** Names new ids: step labels first (sorted), then everything else in change-log / batch order. */
  private assignNames(stepLabels: ReadonlyMap<string, string>, batchLabel: string | null): void {
    for (const label of [...stepLabels.keys()].sort(compareUtf16)) {
      const id = stepLabels.get(label)!
      this.labels.set(label, id)
      if (!this.names.has(id)) this.names.set(id, `@${label}`)
    }
    const prefixes: Record<string, string> = { board: 'B', item: 'I', connection: 'C', folder: 'F' }
    for (const row of this.store.db.query('SELECT seq, entity, entity_id FROM changes WHERE seq > ? ORDER BY seq', this.lastSeq)) {
      this.lastSeq = Math.max(this.lastSeq, row.int('seq') ?? 0)
      const id = row.string('entity_id')
      if (id == null || this.names.has(id)) continue
      this.name(id, prefixes[row.string('entity') ?? ''] ?? 'X')
    }
    for (const row of this.store.db.query('SELECT rowid AS r, id FROM batches WHERE rowid > ? ORDER BY rowid', this.lastBatchRow)) {
      this.lastBatchRow = Math.max(this.lastBatchRow, row.int('r') ?? 0)
      const id = row.string('id')
      if (id == null || this.names.has(id)) continue
      if (batchLabel != null && !this.labels.has(batchLabel)) {
        this.names.set(id, `@${batchLabel}`)
        this.labels.set(batchLabel, id)
      } else {
        this.name(id, 'W')
      }
    }
  }

  private name(id: string, prefix: string): void {
    const n = (this.counters.get(prefix) ?? 0) + 1
    this.counters.set(prefix, n)
    this.names.set(id, `@${prefix}${n}`)
    this.labels.set(`${prefix}${n}`, id)
  }

  // MARK: Substitution / normalization

  private substitute(v: JsonValue): JsonValue {
    if (typeof v === 'string') return this.replaceLabels(v)
    if (Array.isArray(v)) return v.map((x) => this.substitute(x))
    if (isJsonObject(v)) {
      const o: JsonObject = {}
      for (const [k, value] of Object.entries(v)) o[k] = this.substitute(value)
      return o
    }
    return v
  }

  private replaceLabels(s: string): string {
    if (!s.includes('@')) return s
    return s.replace(LABEL_REGEX, (match, label: string) => this.labels.get(label) ?? match)
  }

  private normalize(v: JsonValue): JsonValue {
    if (typeof v === 'string') return this.replaceIds(v)
    if (Array.isArray(v)) return v.map((x) => this.normalize(x))
    if (isJsonObject(v)) {
      const r: JsonObject = {}
      for (const [k, value] of Object.entries(v)) if (!TIMESTAMP_KEYS.has(k)) r[this.replaceIds(k)] = this.normalize(value)
      // Sets serialized as arrays sorted by raw id: compare them sorted by name.
      const ids = arrayValue(r.boardIds)
      if (ids) r.boardIds = [...ids].sort((a, b) => compareUtf16(stringValue(a) ?? '', stringValue(b) ?? ''))
      return r
    }
    return v
  }

  private replaceIds(s: string): string {
    if (s.length < 10) return s
    return s.replace(ID_REGEX, (id) => this.names.get(id) ?? id)
  }
}

/** String order of the JVM / Swift runners for ASCII keys (UTF-16 code units). */
function compareUtf16(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0
}

function corpusPathIn(root: string, relative: string): string {
  return root === CORPUS_ROOT ? corpusPath(...relative.split('/')) : `${root}/${relative}`
}

function resolvedJson(r: ResolvedRef): JsonObject {
  return { kind: r.type, id: resolvedRefId(r), boardId: resolvedRefBoardId(r) }
}

/** Asset row as the `assets` step reports it. */
function assetJson(a: Asset): JsonObject {
  return { id: a.id, mime: a.mime, originalName: a.originalName, width: a.width, height: a.height, size: a.size }
}

// MARK: - Running a scenario against its golden

export interface ScenarioOutcome {
  file: string
  /** Steps in the scenario. */
  total: number
  /** Steps run and compared with the golden. */
  verified: number
  /** Index of the first step that changes the library through the preview stack: nothing after it can run. */
  blockedAt: number | null
  blockedOp: string | null
  /** Read-only preview steps (`previewLink`) before `blockedAt`: not run, they leave the library untouched. */
  skipped: number[]
  /** Differences of the first mismatching step (empty = every verified step conforms). */
  failures: string[]
}

/** `previewLink` only fetches (no library access): later steps do not depend on it. */
function isStatelessPreview(step: JsonValue): boolean {
  return stringValue(jsonGet(step, 'do')) === 'previewLink'
}

/**
 * Runs `scenarios/<name>` and compares each step with its golden, stopping at the first mismatch. A step that
 * needs the preview stack and changes the library blocks the rest of the scenario.
 */
export function runScenario(name: string): ScenarioOutcome {
  const file = corpusPath('scenarios', name)
  const input = loadJson(file)
  const expected = arrayValue(jsonGet(loadJson(expectedPath(file)), 'steps')) ?? []
  const steps = arrayValue(jsonGet(input, 'steps')) ?? []
  const outcome: ScenarioOutcome = { file: name, total: steps.length, verified: 0, blockedAt: null, blockedOp: null, skipped: [], failures: [] }
  if (expected.length !== steps.length) {
    outcome.failures.push(`golden has ${expected.length} steps, scenario has ${steps.length}`)
    return outcome
  }
  const run = new ScenarioRun()
  try {
    const seed = jsonGet(input, 'seed')
    if (seed !== undefined) run.seed(seed)
    for (let index = 0; index < steps.length; index++) {
      const step = steps[index]
      if (isStatelessPreview(step)) {
        outcome.skipped.push(index)
        continue
      }
      let out: JsonValue
      try {
        out = run.step(step)
      } catch (e) {
        if (!(e instanceof PreviewStackNeeded)) throw e
        outcome.blockedAt = index
        outcome.blockedOp = stringValue(jsonGet(step, 'do')) ?? ''
        break
      }
      const actual: JsonObject = { step: index, do: jsonGet(step, 'do') ?? null, out }
      const failures: string[] = []
      JsonDiff.compare(expected[index], actual, `$.steps[${index}]`, failures)
      if (failures.length > 0) {
        outcome.failures = [`step ${index} (${stringValue(jsonGet(step, 'do')) ?? '?'}): ${JSON.stringify(step)}`, ...failures]
        break
      }
      outcome.verified++
    }
  } finally {
    run.close()
  }
  return outcome
}

/** One line per scenario: fully verified, or where it was truncated. */
export function describeOutcome(o: ScenarioOutcome): string {
  const skipped = o.skipped.length > 0 ? `, ${o.skipped.length} previewLink step(s) skipped` : ''
  if (o.failures.length > 0) return `${o.file}: MISMATCH after ${o.verified} matching step(s)`
  if (o.blockedAt != null) {
    return `${o.file}: blocked at step ${o.blockedAt} (${o.blockedOp}: preview stack not ported); ${o.verified}/${o.total} steps verified${skipped}`
  }
  if (o.skipped.length > 0) return `${o.file}: ${o.verified}/${o.total} steps verified${skipped}`
  return `${o.file}: fully verified (${o.verified}/${o.total} steps)`
}
