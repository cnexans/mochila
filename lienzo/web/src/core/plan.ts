// Port of LienzoCore `Plan.swift` / `Plan.kt`.
import { ElementPreset, TextScale } from './elements'
import { LienzoError } from './errors'
import { Geometry } from './geometry'
import type { Placement } from './geometry'
import { placementDirectionFrom } from './geometry'
import type { JsonObject, JsonValue } from './json'
import { arrayValue, boolValue, doubleValue, isJsonObject, jsonGet, objectValue, parseJson, stringValue } from './json'
import { layoutModeFrom, swiftRound } from './layout'
import type { BatchStatus, Board, ConnectionShape, ConnectionStyle, EntityType, Item, ItemColor, ItemContent, ItemKind } from './models'
import { connectionShapeFrom, connectionStyleFrom, itemColorParse, itemKindFrom } from './models'
import type { LienzoStore } from './store'
import { swiftLowercase, swiftParseDouble, trimSwiftWhitespace } from './swiftText'
import type { Some, Writer } from './writer'
import type { ItemPatch, MoveTarget, NewItem } from './writerOps'
import {
  addItem, addRef, autoLayout, connect, contentWith, createBoard, deleteBoard, deleteEntities, disconnect, disconnectBetween,
  editItem, itemPatchIsEmpty, moveItems, renameBoard,
} from './writerOps'

/**
 * A JSON plan: a list of ops applied atomically as one batch (port of LienzoCore's `Plan`). Accepted
 * forms: `[ops…]`, `{"ops": [...], "intent": "...", "board": "..."}` or a JSON string holding either.
 */
export interface Plan {
  ops: JsonValue[]
  intent: string | null
  board: string | null
}

export const Plan = {
  /** Parses a plan from JSON text or from an already parsed value. */
  parse(input: string | JsonValue): Plan {
    return typeof input === 'string' ? parsePlanText(input) : parsePlanValue(input)
  },
  parseText(text: string): Plan {
    return parsePlanText(text)
  },
  parseValue(value: JsonValue): Plan {
    return parsePlanValue(value)
  },
}

function parsePlanText(text: string): Plan {
  let value: JsonValue
  try {
    value = parseJson(text)
  } catch (e) {
    if (!(e instanceof LienzoError)) throw e
    throw LienzoError.invalid(`plan is not valid JSON: ${e.message}`)
  }
  return parsePlanValue(value)
}

function parsePlanValue(value: JsonValue): Plan {
  if (Array.isArray(value)) return { ops: value, intent: null, board: null }
  if (isJsonObject(value)) {
    const ops = arrayValue(jsonGet(value, 'ops')) ?? arrayValue(jsonGet(value, 'plan'))
    if (!ops) throw LienzoError.invalid('plan object needs an "ops" array')
    return { ops, intent: stringValue(jsonGet(value, 'intent')), board: stringValue(jsonGet(value, 'board')) }
  }
  if (typeof value === 'string') return parsePlanText(value)
  throw LienzoError.invalid('plan must be a JSON array of ops or an object with "ops"')
}

/** An entity created by a plan op. */
export interface PlanCreated {
  op: number
  ref: string | null
  entity: EntityType
  id: string
  kind: ItemKind | null
}

export function planCreatedToJson(c: PlanCreated): JsonObject {
  const o: JsonObject = { op: c.op }
  if (c.ref != null) o.ref = c.ref
  o.entity = c.entity
  o.id = c.id
  if (c.kind != null) o.kind = c.kind
  return o
}

/** Result of applying a plan. `refs` maps plan references to ids, in definition order. */
export interface PlanResult {
  batch: string | null
  status: BatchStatus | null
  refs: Map<string, string>
  created: PlanCreated[]
  changes: number
}

export function planResultToJson(r: PlanResult): JsonObject {
  const o: JsonObject = {}
  if (r.batch != null) o.batch = r.batch
  if (r.status != null) o.status = r.status
  const refs: JsonObject = {}
  for (const [k, v] of r.refs) Object.defineProperty(refs, k, { value: v, writable: true, enumerable: true, configurable: true })
  o.refs = refs
  o.created = r.created.map(planCreatedToJson)
  o.changes = r.changes
  return o
}

/** Applies a plan to a board (`boardRef`, else the plan's `board`) as one batch. */
export function applyPlan(store: LienzoStore, plan: Plan, boardRef: string | null, actor: string, intent: string | null = null): PlanResult {
  const ref = boardRef ?? plan.board
  if (ref == null) throw LienzoError.invalid('apply needs a board')
  const board = store.resolveBoard(ref)
  const result = store.write(actor, intent ?? plan.intent, (w) => applyPlanInWrite(w, plan, board.id))
  return { ...result.value, batch: result.batch?.id ?? null, status: result.batch?.status ?? null, changes: result.changeCount }
}

/** Applies a plan inside this write; errors are prefixed with `op #<index> (<name>)`. */
export function applyPlanInWrite(w: Writer, plan: Plan, boardId: string): PlanResult {
  const ctx = new PlanContext(w, boardId)
  plan.ops.forEach((op, index) => {
    try {
      ctx.run(op, index)
    } catch (e) {
      if (e instanceof LienzoError) {
        const name = stringValue(jsonGet(op, 'op')) ?? '?'
        throw e.withMessage(`op #${index} (${name}): ${e.message}`)
      }
      throw LienzoError.invalid(`op #${index}: ${String(e)}`)
    }
  })
  return { batch: w.batchId, status: null, refs: ctx.refs, created: ctx.created, changes: w.recordedChangeCount }
}

class PlanContext {
  readonly refs = new Map<string, string>()
  readonly created: PlanCreated[] = []

  constructor(readonly writer: Writer, readonly boardId: string) {}

  get store(): LienzoStore {
    return this.writer.store
  }

  // MARK: field access

  str(o: JsonObject, key: string): string | null {
    const v = jsonGet(o, key)
    if (v == null) return null
    return stringValue(v)
  }

  num(o: JsonObject, key: string): number | null {
    const v = jsonGet(o, key)
    if (v == null) return null
    const d = doubleValue(v)
    if (d == null || !Number.isFinite(d)) throw LienzoError.invalid(`'${key}' must be a number`)
    return d
  }

  int(o: JsonObject, key: string): number | null {
    const d = this.num(o, key)
    if (d == null) return null
    if (swiftRound(d) !== d) throw LienzoError.invalid(`'${key}' must be an integer`)
    if (Math.abs(d) > Geometry.MAX_INTEGER_FIELD) throw LienzoError.invalid(`'${key}' is out of range`)
    return Math.trunc(d)
  }

  pair(o: JsonObject, key: string): [number, number] | null {
    const v = jsonGet(o, key)
    if (v == null) return null
    const a = arrayValue(v)
    if (a && a.length === 2) {
      const x = doubleValue(a[0])
      const y = doubleValue(a[1])
      if (x != null && y != null) return [x, y]
    }
    const obj = objectValue(v)
    if (obj) {
      const x = doubleValue(jsonGet(obj, 'x')) ?? doubleValue(jsonGet(obj, 'dx'))
      const y = doubleValue(jsonGet(obj, 'y')) ?? doubleValue(jsonGet(obj, 'dy'))
      if (x != null && y != null) return [x, y]
    }
    const s = stringValue(v)
    if (s != null) {
      const parts = s.split(',').map((p) => swiftParseDouble(trimSwiftWhitespace(p)))
      if (parts.length === 2 && parts[0] != null && parts[1] != null) return [parts[0], parts[1]]
    }
    throw LienzoError.invalid(`'${key}' must be [x, y]`)
  }

  refName(o: JsonObject): string | null {
    let r = this.str(o, 'ref') ?? this.str(o, 'as') ?? this.str(o, '$ref') ?? this.str(o, 'name')
    if (r == null || r.length === 0) return null
    if (r.startsWith('$')) r = r.substring(1)
    return r
  }

  /** null = key absent; `{ value: null }` = clear. */
  color(o: JsonObject): Some<ItemColor | null> | null {
    const v = jsonGet(o, 'color')
    if (v === undefined) return null
    const raw = v === null ? null : stringValue(v)
    const parsed = itemColorParse(raw)
    if (!parsed.valid) {
      throw LienzoError.invalid(`unknown color '${raw ?? ''}'`, 'use white, yellow, green, blue, red, purple or default')
    }
    return { value: parsed.color }
  }

  refId(value: string): string | null {
    if (!value.startsWith('$')) return null
    const name = value.substring(1)
    const id = this.refs.get(name)
    if (id === undefined) throw LienzoError.invalid(`unknown plan reference '${value}'`, `define it earlier with "ref": "${name}"`)
    return id
  }

  item(value: string): Item {
    const id = this.refId(value)
    if (id != null) return this.store.requireItem(id)
    return this.store.resolveItem(value, this.boardId)
  }

  board(value: string): Board {
    const id = this.refId(value)
    if (id != null) {
      const b = this.store.board(id)
      if (b) return b
      const linked = this.store.item(id)?.content.linkedBoardId
      const lb = linked != null ? this.store.board(linked) : null
      if (lb) return lb
      throw LienzoError.notFound('board', value)
    }
    return this.store.resolveBoard(value)
  }

  ids(o: JsonObject): string[] {
    const raw: string[] = []
    for (const v of arrayValue(jsonGet(o, 'ids')) ?? []) {
      const s = stringValue(v)
      if (s != null) raw.push(s)
    }
    const id = this.str(o, 'id')
    if (id != null) raw.push(id)
    if (raw.length === 0) throw LienzoError.invalid('needs "id" or "ids"')
    return raw
  }

  placement(o: JsonObject, board: string): Placement {
    const at = this.pair(o, 'at')
    if (at) return { type: 'at', x: at[0], y: at[1] }
    const x = this.num(o, 'x')
    if (x != null) {
      const y = this.num(o, 'y')
      if (y != null) return { type: 'at', x, y }
    }
    const near = this.str(o, 'near')
    if (near != null) {
      const anchor = this.item(near)
      const dir = placementDirectionFrom(this.str(o, 'dir') ?? 'right')
      if (!dir) throw LienzoError.invalid('dir must be right or below')
      if (anchor.boardId !== board) throw LienzoError.invalid(`near card ${anchor.id} is on another board`)
      return { type: 'near', itemId: anchor.id, direction: dir }
    }
    return { type: 'auto' }
  }

  remember(o: JsonObject, index: number, entity: EntityType, id: string, kind: ItemKind | null): void {
    const name = this.refName(o)
    if (name != null) this.refs.set(name, id)
    this.created.push({ op: index, ref: name, entity, id, kind })
  }

  // MARK: ops

  run(op: JsonValue, index: number): void {
    const o = objectValue(op)
    if (!o) throw LienzoError.invalid('op must be an object')
    const opName = this.str(o, 'op')
    const name = opName == null ? null : swiftLowercase(opName)
    if (name == null) throw LienzoError.invalid('missing "op"')
    switch (name) {
      case 'add': return this.add(o, index)
      case 'edit': case 'update': return this.edit(o)
      case 'move': return this.move(o)
      case 'connect': return this.connect(o, index)
      case 'disconnect': return this.disconnect(o)
      case 'rm': case 'delete': case 'remove': return this.remove(o)
      case 'link': return this.link(o, index)
      case 'board_new': case 'new_board': case 'create_board': return this.boardNew(o, index)
      case 'rename_board': return this.renameBoard(o)
      case 'layout': return this.layout(o)
      default:
        throw LienzoError.invalid(
          `unknown op '${name}'`, 'ops: add, edit, move, connect, disconnect, rm, link, board_new, rename_board, layout',
        )
    }
  }

  add(o: JsonObject, index: number): void {
    const boardRef = this.str(o, 'board')
    const dest = boardRef != null ? this.board(boardRef).id : this.boardId
    const kindRaw = swiftLowercase(this.str(o, 'kind') ?? 'note')
    const kind = itemKindFrom(kindRaw)
    if (!kind) throw LienzoError.invalid(`unknown kind '${kindRaw}'`, 'note, link, video, image, column, board, ref')
    const placement = this.placement(o, dest)
    const colorValue = this.color(o)?.value ?? null
    // A size alone makes free text.
    const fontSizeValue = jsonGet(o, 'fontSize')
    const elementRaw = this.str(o, 'element') ?? (fontSizeValue != null ? 'text' : null)
    const element = elementRaw != null ? ElementPreset.required(elementRaw) : null
    if (element && kind !== 'note') throw LienzoError.invalid(`"element" only applies to notes (kind is ${kind})`)
    if (kind === 'board') {
      const title = this.str(o, 'title') ?? this.str(o, 'text')
      if (title == null) throw LienzoError.invalid('board needs a title')
      const creation = createBoard(this.writer, title, dest, placement, 'free', colorValue)
      this.remember(o, index, 'board', creation.board.id, null)
      const n = this.refName(o)
      if (creation.card && n != null) this.refs.set(`${n}.card`, creation.card.id)
      return
    }
    let content: ItemContent = {}
    switch (kind) {
      case 'note':
        content = ElementPreset.content(element ?? ElementPreset.required('note'), this.str(o, 'text') ?? this.str(o, 'title') ?? '')
        {
          const size = this.num(o, 'fontSize')
          if (size != null) content.fontSize = size
        }
        break
      case 'column':
        content = contentWith({}, { title: this.str(o, 'title') ?? this.str(o, 'text') })
        break
      case 'link':
      case 'video':
        content = contentWith({}, {
          url: this.str(o, 'url'), title: this.str(o, 'title'), summary: this.str(o, 'summary'), imageURL: this.str(o, 'imageURL'),
          siteName: this.str(o, 'siteName'),
        })
        break
      case 'image': {
        content = contentWith({}, { title: this.str(o, 'title') })
        const a = this.str(o, 'assetId')
        const p = this.str(o, 'path')
        if (a != null) content = contentWith(content, { assetId: a })
        else if (p != null) {
          const reader = this.store.fileReader
          if (!reader) throw LienzoError.invalid('image "path" needs local files, which are not available here', 'import the image and use "assetId"')
          const file = reader(p)
          content = contentWith(content, { assetId: this.store.importAsset(file.data, file.name, null, true).id })
        } else throw LienzoError.invalid('image needs "path" (local file) or "assetId"')
        break
      }
      case 'ref': {
        const to = this.str(o, 'to') ?? this.str(o, 'target')
        if (to == null) throw LienzoError.invalid('ref needs "to"')
        const t = this.resolveTarget(to)
        content = contentWith({}, { linkedBoardId: t[0], linkedItemId: t[1] })
        break
      }
    }
    const width = this.num(o, 'w') ?? (element ? TextScale.width(element.width, element.look === 'text' ? content.fontSize : null) : null)
    const spec: NewItem = { kind, content, color: colorValue, w: width, h: this.num(o, 'h'), placement }
    const col = this.str(o, 'in') ?? this.str(o, 'column')
    if (col != null) {
      spec.columnId = this.item(col).id
      spec.columnIndex = this.int(o, 'index')
    }
    const created = addItem(this.writer, dest, spec)
    this.remember(o, index, 'item', created.id, created.kind)
  }

  resolveTarget(value: string): [string, string | null] {
    const id = this.refId(value)
    if (id != null) {
      const b = this.store.board(id)
      if (b) return [b.id, null]
      const i = this.store.requireItem(id)
      return [i.boardId, i.id]
    }
    const r = this.store.resolve(value)
    if (r.type === 'board') return [r.board.id, null]
    if (r.type === 'item') return [r.item.boardId, r.item.id]
    throw LienzoError.invalid(`'${value}' is not a board or card`)
  }

  edit(o: JsonObject): void {
    for (const raw of this.ids(o)) {
      const it = this.item(raw)
      let h: Some<number | null> | null = null
      const text = this.str(o, 'text')
      const title = this.str(o, 'title')
      const url = this.str(o, 'url')
      const summary = this.str(o, 'summary')
      const color = this.color(o)
      const x = this.num(o, 'x')
      const y = this.num(o, 'y')
      const w = this.num(o, 'w')
      const hv = jsonGet(o, 'h')
      if (hv !== undefined) {
        h = hv === null || stringValue(hv)?.toLowerCase() === 'auto' ? { value: null } : { value: this.num(o, 'h') }
      }
      const z = this.int(o, 'z')
      const elementRaw = this.str(o, 'element')
      const element = elementRaw != null ? ElementPreset.required(elementRaw) : null
      const fv = jsonGet(o, 'fontSize')
      let fontSize: Some<number | null> | null = null
      if (fv !== undefined) {
        fontSize = fv === null || stringValue(fv)?.toLowerCase() === 'default' ? { value: null } : { value: this.num(o, 'fontSize') }
      }
      const patch: ItemPatch = { text, title, url, summary, element, color, x, y, w, h, z, fontSize }
      const col = this.str(o, 'in') ?? this.str(o, 'column')
      if (col != null) {
        editItem(this.writer, it.id, patch)
        moveItems(this.writer, [it.id], { type: 'intoColumn', columnId: this.item(col).id, index: this.int(o, 'index') })
        continue
      }
      if (itemPatchIsEmpty(patch)) throw LienzoError.invalid('edit needs at least one field')
      editItem(this.writer, it.id, patch)
    }
  }

  private moveTarget(o: JsonObject): MoveTarget {
    const to = this.pair(o, 'to')
    if (to) return { type: 'to', x: to[0], y: to[1] }
    const x = this.num(o, 'x')
    if (x != null) {
      const y = this.num(o, 'y')
      if (y != null) return { type: 'to', x, y }
    }
    const by = this.pair(o, 'by')
    if (by) return { type: 'by', dx: by[0], dy: by[1] }
    const near = this.str(o, 'near')
    if (near != null) {
      const dir = placementDirectionFrom(this.str(o, 'dir') ?? 'right')
      if (!dir) throw LienzoError.invalid('dir must be right or below')
      return { type: 'near', itemId: this.item(near).id, direction: dir }
    }
    const col = this.str(o, 'in') ?? this.str(o, 'column')
    if (col != null) return { type: 'intoColumn', columnId: this.item(col).id, index: this.int(o, 'index') }
    if (boolValue(jsonGet(o, 'out')) === true) return { type: 'outOfColumn' }
    const b = this.str(o, 'board')
    if (b != null) return { type: 'toBoard', boardId: this.board(b).id, placement: { type: 'auto' } }
    throw LienzoError.invalid('move needs to, by, near, in, out or board')
  }

  move(o: JsonObject): void {
    const items = this.ids(o).map((id) => this.item(id).id)
    moveItems(this.writer, items, this.moveTarget(o))
  }

  connect(o: JsonObject, index: number): void {
    const f = this.str(o, 'from')
    const t = this.str(o, 'to')
    if (f == null || t == null) throw LienzoError.invalid('connect needs from and to')
    let style: ConnectionStyle | null = null
    const s = this.str(o, 'style')
    if (s != null) {
      style = connectionStyleFrom(s.toLowerCase())
      if (!style) throw LienzoError.invalid('style must be solid, dashed or dotted')
    }
    let shape: ConnectionShape | null = null
    const sh = this.str(o, 'shape')
    if (sh != null) {
      shape = connectionShapeFrom(sh.toLowerCase())
      if (!shape) throw LienzoError.invalid('shape must be straight, curved or elbow')
    }
    const fromId = this.item(f).id
    const toId = this.item(t).id
    const c = connect(this.writer, fromId, toId, this.str(o, 'label'), this.color(o)?.value ?? null, style, shape)
    this.remember(o, index, 'connection', c.id, null)
  }

  disconnect(o: JsonObject): void {
    const id = this.str(o, 'id')
    if (id != null) {
      const rid = this.refId(id)
      if (rid != null) {
        disconnect(this.writer, rid)
        return
      }
      disconnect(this.writer, this.store.resolveConnection(id).id)
      return
    }
    const f = this.str(o, 'from')
    const t = this.str(o, 'to')
    if (f == null || t == null) throw LienzoError.invalid('disconnect needs id or from+to')
    disconnectBetween(this.writer, this.item(f).id, this.item(t).id)
  }

  remove(o: JsonObject): void {
    const withBoards = boolValue(jsonGet(o, 'withBoard')) ?? boolValue(jsonGet(o, 'withBoards')) ?? boolValue(jsonGet(o, 'with_board')) ?? false
    const resolved: string[] = []
    for (const raw of this.ids(o)) {
      const id = this.refId(raw)
      if (id != null) {
        // A board created earlier in the plan (`board_new`) can be removed by its ref.
        if (this.store.board(id)) {
          deleteBoard(this.writer, id)
          continue
        }
        resolved.push(id)
        continue
      }
      const r = this.store.resolve(raw, this.boardId)
      switch (r.type) {
        case 'item':
          resolved.push(r.item.id)
          break
        case 'connection':
          resolved.push(r.connection.id)
          break
        case 'board': throw LienzoError.invalid(`'${raw}' is a board (${r.board.id})`, 'delete boards with `board rm`')
        case 'root': throw LienzoError.invalid("cannot delete '/'")
      }
    }
    deleteEntities(this.writer, resolved, withBoards)
  }

  link(o: JsonObject, index: number): void {
    const to = this.str(o, 'to') ?? this.str(o, 'target')
    if (to == null) throw LienzoError.invalid('link needs "to"')
    const boardRef = this.str(o, 'board')
    const source = boardRef != null ? this.board(boardRef).id : this.boardId
    const t = this.resolveTarget(to)
    const color = this.color(o)?.value ?? null
    const card = addRef(this.writer, source, t[0], t[1], color, this.placement(o, source))
    this.remember(o, index, 'item', card.id, 'ref')
  }

  boardNew(o: JsonObject, index: number): void {
    const title = this.str(o, 'title')
    if (title == null) throw LienzoError.invalid('board_new needs a title')
    let parent: string | null = this.boardId
    if (jsonGet(o, 'parent') !== undefined) {
      const p = this.str(o, 'parent')
      parent = p != null && p !== '/' ? this.board(p).id : null
    }
    const where: Placement = parent != null ? this.placement(o, parent) : { type: 'auto' }
    const creation = createBoard(this.writer, title, parent, where, 'free', this.color(o)?.value ?? null)
    this.remember(o, index, 'board', creation.board.id, null)
    const n = this.refName(o)
    if (creation.card && n != null) this.refs.set(`${n}.card`, creation.card.id)
  }

  renameBoard(o: JsonObject): void {
    const title = this.str(o, 'title')
    if (title == null) throw LienzoError.invalid('rename_board needs a title')
    const boardRef = this.str(o, 'board')
    const b = boardRef != null ? this.board(boardRef) : this.store.requireBoard(this.boardId)
    renameBoard(this.writer, b.id, title)
  }

  layout(o: JsonObject): void {
    const mode = layoutModeFrom((this.str(o, 'mode') ?? 'grid').toLowerCase())
    if (!mode) throw LienzoError.invalid('mode must be grid, tree or cluster')
    const boardRef = this.str(o, 'board')
    const b = boardRef != null ? this.board(boardRef).id : this.boardId
    const list = arrayValue(jsonGet(o, 'items'))
    let items: string[] | null = null
    if (list) {
      items = []
      for (const v of list) {
        const s = stringValue(v)
        if (s != null) items.push(this.item(s).id)
      }
    }
    autoLayout(this.writer, b, mode, items)
  }
}
