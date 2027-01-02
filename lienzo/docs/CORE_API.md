# LienzoCore — public API

`import LienzoCore`. Library target in `Sources/LienzoCore`, no AppKit/UIKit/SwiftUI (Foundation, SQLite3,
ImageIO, CryptoKit only). Swift 5 language mode, macOS 14 / iOS 17.

This document is the contract for the CLI (`Sources/lienzo`), the MCP server and the macOS app. Everything
listed here is `public`. Behavior described here is covered by `Tests/LienzoCoreTests`.

---

## 0. Quick start

```swift
import LienzoCore

let store = try LienzoStore()                          // $LIENZO_HOME or ~/Library/Application Support/Lienzo
let actor = Actor.normalize(cliActorFlag ?? env["LIENZO_ACTOR"])  // "agent:cli" by default; app uses Actor.user

// Reads: plain methods on the store.
let board = try store.resolveBoard("/Investigación/Lanzamiento Q1")
let md = try store.renderMarkdown(boardId: board.id)

// Writes: ONE call to `write` = ONE batch = ONE SQLite transaction.
let result = try store.write(actor: actor, intent: "brainstorm") { w in
    let a = try w.addNote(to: board.id, text: "Idea", color: .yellow)
    let b = try w.addNote(to: board.id, text: "Riesgo", color: .red, placement: .near(itemId: a.id, direction: .right))
    try w.connect(from: a.id, to: b.id, label: "amenaza")
    return [a, b]
}
result.value        // [Item]
result.batch?.id    // batch id (nil if nothing changed)
result.batch?.status // .applied or .pending (agent on a `confirm` board)
```

Errors are always `LienzoError` (see §2). Map to CLI exit codes with `error.code.exitCode` and to JSON with
`error.jsonObject`.

---

## 1. Library, store, threading

### `LibraryLocation` (struct)
| Member | Semantics |
| --- | --- |
| `init(root: URL)` | Explicit library directory. |
| `static func resolve(environment: [String:String] = ProcessInfo...environment) -> LibraryLocation` | `$LIENZO_HOME` (tilde-expanded) if set and non-empty, else `~/Library/Application Support/Lienzo/`. |
| `static func resolve(home: String?) -> LibraryLocation` | `--home` override if non-empty, else `resolve()`. |
| `root: URL`, `path: String` | Library dir (path is the `object` of change notifications). |
| `databaseURL` | `<root>/lienzo.sqlite` (+ `-wal`, `-shm`). |
| `assetsURL`, `assetURL(_ id:)` | `<root>/assets/`, `<root>/assets/<sha256>` (raw bytes, no extension). |
| `ensureExists() throws` | Creates root + assets dir (`io` error on failure). |

### `LienzoStore` (final class, `@unchecked Sendable`)
| Member | Semantics |
| --- | --- |
| `init(location: LibraryLocation = .resolve()) throws` | Creates dirs, opens SQLite (WAL, `busy_timeout=5000`, `synchronous=NORMAL`), runs migrations (`PRAGMA user_version`, currently 1) inside `BEGIN IMMEDIATE`. |
| `convenience init(home: URL) throws` | Same with `LibraryLocation(root: home)`. |
| `location: LibraryLocation` | |
| `postsNotifications: Bool` (default `true`) | Post `dev.lienzo.changed` after commits (§10). |
| `write<T>(actor: String, intent: String? = nil, continuing: String? = nil, _ body: (Writer) throws -> T) throws -> WriteResult<T>` | `continuing`: append to that existing batch instead of a new one (create → fill link previews as one undo step, §15; `conflict` if it was undone/discarded). Runs `body` as ONE batch inside ONE `BEGIN IMMEDIATE` transaction. If `body` throws, everything is rolled back, nothing is recorded, the error is rethrown (non-Lienzo errors wrapped with `LienzoError.wrap`). A batch row is stored only if ≥1 change was recorded. Nested `write` calls on the same store (same thread) join the outer write (returned `WriteResult.batch` is nil for the inner call). Posts notifications after commit if anything changed (entities or batch statuses). |
| `currentWriter: Writer?` | Writer of the write in progress on this store (for helpers called inside `write`). |
| `read<T>(_ body: () throws -> T) throws -> T` | Runs reads in one read transaction (consistent snapshot). Never call `write` inside `read`. |
| `integrityCheck() throws -> String` | `PRAGMA integrity_check` (`"ok"` when healthy). |
| `dataVersion() throws -> Int` | `PRAGMA data_version` (changes when another connection commits). |
| `latestSeq() throws -> Int` | `MAX(changes.seq)`, 0 if empty. |
| `rebuildIndexes() throws` | Rebuilds links index + FTS tables from scratch (repair tool; recorded as a user write with 0 changes). |

`WriteResult<Value>`: `value: Value`, `batch: Batch?` (nil when nothing changed), `changeCount: Int`,
`boardIds: Set<String>` (boards touched, including previous boards of moved entities and parents of boards).

### Threading & multi-process notes
- A store owns ONE SQLite connection guarded by a recursive lock: every method is thread-safe; calls are serialized.
  A `write` holds the lock for its whole duration (other threads using the same store wait).
- Several stores (same or different processes) may open the same library concurrently. Writers coordinate via
  `BEGIN IMMEDIATE` + 5 s busy timeout. If the lock is not obtained in 5 s → `LienzoError(.database, "database is busy…")`.
- Read methods may be called inside a `write` body (same connection; they see the uncommitted changes).
- App guidance: keep one store for the main thread (reads + user writes) and, if you do heavy background work
  (imports, link fetching), use a second `LienzoStore` instance on a background queue.
- Never hold a `Writer` outside its `write` closure.
- Async APIs (`importAsset(remoteURL:)`, `LinkPreviewer.preview`, `fillLinkPreview`) do their network outside any write;
  never do network inside a `write` body. To complete a card later in the same undo step, use `write(…, continuing:)` (§15).

---

## 2. Errors

`struct LienzoError: Error, Codable, Hashable, Sendable, LocalizedError`
- `code: LienzoErrorCode`, `message: String`, `hint: String?`, `candidates: [Candidate]?`
- `init(_ code:, _ message:, hint: = nil, candidates: = nil)`
- `jsonObject: JSONValue` → `{"error":{"code","message","hint"?,"candidates"?:[{"id","entity","title","path"?}]}}`
- `static func wrap(_ error: Error) -> LienzoError` (DecodingError→invalid, URLError→network, Cocoa/POSIX→io, else invalid)
- `description` = `"<code>: <message>"`, `errorDescription` = message.

`enum LienzoErrorCode: String` (raw values are the JSON codes) and `exitCode`:

| case | raw | exitCode | when |
| --- | --- | --- | --- |
| `.notFound` | `not_found` | 3 | reference matched nothing; missing board/item/connection/batch/asset; no path |
| `.ambiguous` | `ambiguous` | 4 | reference matched several entities (`candidates` filled) |
| `.readonly` | `readonly` | 5 | agent write on a `readonly` board; agent trying to `acceptBatch` |
| `.cycle` | `cycle` | 6 | `moveBoard` into itself/descendant |
| `.invalid` | `invalid` | 2 | bad input/state (kind mismatch, bad URL, empty title, title with `/`, malformed plan, batch already undone, …) |
| `.io` | `io` | 1 | filesystem |
| `.database` | `database` | 1 | SQLite error, busy timeout |
| `.network` | `network` | 1 | asset download failure |
| `.conflict` | `conflict` | 7 | nothing was done because everything involved changed later (CLI/MCP `undo` where every entity conflicts; the batch keeps its status, no batch is written) |

`struct Candidate { id, entity ("board"|"item"|"connection"|"batch"), title, path? }`.

Plan errors are prefixed with the op index: `"op #2 (connect): unknown plan reference '$x'"`.

---

## 3. Identifiers, actors, JSON

- `IDGenerator.make() -> String`: 10 chars from `abcdefghijkmnpqrstuvwxyz23456789`. `isID(_:)`, `isPrefix(_:)` (4–10 alphabet chars).
- `Actor.user` = `"user"`; `Actor.defaultCLI` = `"agent:cli"`.
  `Actor.isAgent(_:)` → true for everything except `user` / `user:<name>`.
  `Actor.normalize(_ raw: String?)` → `""`/nil → `agent:cli`; `user`, `user:*`, `agent:*` kept; anything else → `agent:<raw>`.
  `Actor.displayName(_:)` → strips `agent:`/`user:`.
- `LienzoVersion.current` (`"0.3.0"`), `LienzoVersion.schema` (1).
- `LienzoJSON.encoder` (sorted keys, dates as unix seconds, no slash escaping), `.prettyEncoder`, `.compactEncoder`,
  `.decoder` (dates from unix seconds), `LienzoJSON.string(_ value, pretty:)`.
  **Always use these coders for LienzoCore models** so `Date`s are unix seconds.
- `enum JSONValue: Codable, Hashable` — `.null .bool .number(Double) .string .array .object`.
  Accessors: `subscript(key)`, `stringValue` (numbers/bools stringified), `doubleValue`, `boolValue` (accepts "true"/"1"/…),
  `arrayValue`, `objectValue`, `isNull`, `description` (compact JSON). `JSONValue.from(encodable)`, `value.decode(T.self)`.
  Integral numbers encode as integers.

---

## 4. Models (all `Codable, Hashable, Sendable`; JSON keys = property names, nil optionals omitted)

### Enums
- `ItemKind: String` — `note link video image board ref column`; `defaultWidth` (note 220, link 260, video 320, image 240, board 220, ref 220, column 260).
- `ItemColor: String` — `white yellow green blue red purple`. `ItemColor.parse(_ raw: String?) -> ItemColor??`:
  nil/""/`default`/`none`/`null` → `.some(nil)` (clear); valid name → `.some(color)`; unknown → `nil` (reject).
- `BoardPermission: String` — `free confirm readonly`.
- `ConnectionStyle: String` — `solid dashed dotted`.
- `ConnectionShape: String` — `straight curved elbow`. `ConnectionPreset: String` — `straight curveC curveS curveU elbowL elbowZ elbowU`
  (the «Forma» menu; `shape` gives the shape of each).
- `BatchStatus: String` — `applied pending undone discarded`.
- `EntityType: String` — `board item connection`.
- `ChangeOp: String` — `create update delete` (restoring a soft-deleted entity is recorded as `create`).
- `LinkKind: String` — `child ref wiki connection`.

### `ItemContent`
Fields (all optional): `text` (note markdown), `url` (link/video), `title` (link/video/image/column; for
board/ref cards only used inside archives for targets outside the archive), `summary`, `imageURL` (link preview image source;
video thumbnail), `siteName`, `assetId` (image), `videoId` (video), `linkedBoardId` (board/ref), `linkedItemId` (ref),
`imageAssetId` (link/video: stored preview image), `iconAssetId` (link: stored site icon), `contentType` (link: page/file mime),
`channel` (video: YouTube channel), `titleEdited` (link/video: `true` when the title was typed by hand through `editItem`, so a
refresh keeps it; absent otherwise). See §15. `assetIds` = `[assetId, imageAssetId, iconAssetId]` present.
Helpers `ItemContent.note(_:)`, `ItemContent.column(_:)`.

### `Board`
`id, title, parentId?, permission, folderId?, createdAt, updatedAt, updatedBy, version, deleted`, `deepLink` (`lienzo://b/<id>`).
`folderId` (schema v4): the folder of a top-level board; nil whenever `parentId` is set (the writer clears it); a missing or
deleted folder means the root. Never written to archives.

### `Folder` (schema v4)
`id, title, parentId? (parent folder; nil = root), createdAt, updatedAt, updatedBy, version, deleted`. Organization only:
no canvas, cards, permission or links (SPEC «Folders»). `EntityType.folder` in the change log (`boardId` nil).

### `Item`
`id, boardId, kind, x, y, w, h? (nil = auto height), z, color?, parentItemId? (column), sortIndex (Double; ascending
order in column), content, createdAt, updatedAt, updatedBy, version, deleted`.
- `intrinsicTitle: String?` — note first line stripped of markdown (≤80 chars), link/video title or URL, image title, column title.
- `estimatedHeight: Double` — `h` if set, else: note `24 + lines*19` (wrap at `(w-24)/7.2` chars/line), link 90 (+`w*0.52` when `imageURL` or `imageAssetId` is set),
  video `w*9/16+56`, image `w*0.75`, board 140, ref 90, column 120 (use `Geometry.columnHeight` for real column height).
- `deepLink` → `lienzo://b/<boardId>#<id>`.
- **Elements**: a note is drawn as a sticky note, free text or a shape when `content.look` is set (`ElementLook`: sticky, text, rectangle,
  pill, ellipse, diamond, parallelogram, hexagon, cylinder, queue, cloud), with an optional `content.icon` above the text of a shape
  (`ElementIcon`: our own two-tone set, lines plus tint). Both are kept as text: an unknown look is drawn as a plain note, an unknown icon is not drawn, and edits keep them.
  `item.look` / `item.element` read them. `ElementPreset` is the catalogue shown by the apps and named by `element` in the CLI, plans and
  MCP; it is generated with the icons from `elements/` by `scripts/generate-elements.py` (`--check` tells whether it is current).
  `ElementLook.paths(width:height:scale:)` gives the outline and the inner lines, `textArea` the share of the box for text and
  `estimatedHeight` its height; auto height is at least `minHeight(width:)` (a sticky is square). Pinned by `conformance/pure/elements.json`
  and `s21_elements`.
- **Templates** (docs/SPEC.md «Templates»): `Templates` is the catalogue generated from `templates/` by
  `scripts/generate-templates.py` (`--check`) for the three cores, each entry with its `.lienzo` archive in Spanish and English;
  `useTemplate(id, language, target)` imports it on a new board or, through `importArchive(…, into)`, below the cards of a board that
  exists. Not in the CLI or MCP yet.
- **Text sizes**: a `text` element may store `content.fontSize` (board units at 100 % zoom; `TextScale`: default 18, 8…400, one decimal,
  the default stored as absent). No other card keeps one: `addItem` and `editItem` refuse it (`invalid`) and a note that becomes
  another element loses it; archive imports and sync clamp it (`TextScale.sanitized`) and drop it where it does not apply.
  `item.fontScale` (size / 18, 1 for every other card) scales the letters, line height and padding of the text in every app and in
  `estimatedHeight` / `minHeight(width:fontScale:)`. `TextScale.scaled(width:height:fontSize:toWidth:toHeight:)` is the corner drag of
  the apps: the larger ratio wins, width and size move together (whole units, within `TextScale.minWidth`…`maxWidth` = 40…4000) so
  the text wraps the same. `TextScale.width(_:fontSize:)` is the width of a new text element with a size (the preset width scaled).
  Pinned by `conformance/pure/elements.json` (`text.*`) and `s23_text_sizes`.
- Positions are top-left in board coordinates (y grows downward). Items inside a column keep approximate canvas
  coordinates (column x + 12, stacked y) but are drawn inside the column; `Geometry.frames` excludes them.

### `Connection`
`id, boardId, fromId, toId, label?, color?, style?, shape?, points?, createdAt, updatedAt, updatedBy, version, deleted`. Both ends on the same board.
- `shape` nil = never chosen (Mac and iPad draw it straight, Android with its default curve). `points: [ConnectionPoint]?` are the bend
  points `{x, y}` in board units relative to the midpoint between both card centers, so they follow the cards; nil = automatic. Stored
  points are finite, within ±10,000,000 and at most 32; an empty list is nil.
- `ConnectionRoute.between(_:_:shape:points:gap:scale:fromLook:toLook:)` computes the drawn polyline between two frames; with looks, arrows stop at the
  outline of a shape instead of at its box (nil for overlapping cards
  without bend points): `line`, `vertices`, `pieces`, `midpoint`, `distance(toX:y:)`, `bounds`, `trimmed(by:)`, and for editing
  `handles`, `dragging`, `removingVertex` and `presetPoints`. Pinned by `conformance/pure/connections.json`.

### `Asset`
`id (sha256 hex), mime, size, originalName?, width?, height? (pixels, EXIF-rotated), createdAt`, `isImage`.

### `Batch`
`id, actor, intent?, status, createdAt, undoOf?` (id of the batch this one undid).

### `Change`
`seq, batchId, boardId? (board entities: the board itself), entity, entityId, op, actor, before: JSONValue?, after: JSONValue?, at`.
`before`/`after` are the full entity JSON (same shape as the model). `afterVersion: Int?`.
`affectedBoardIds: Set<String>` = `boardId` ∪ previous `boardId` (cross-board moves) ∪ board parents (old/new). Use this to
decide which boards to reload.

### `Link` (row of the links index)
`sourceBoardId, sourceItemId?, targetBoardId, targetItemId?, kind`.
- `child`: parent board (+ its board card id) → child board. Derived from `boards.parent_id`.
- `ref`: ref card → target board/item. `wiki`: note → resolved `[[…]]`/`lienzo://` targets. `connection`: from item → to item.
Rebuilt automatically on every write.

### `BoardSnapshot`
`board, path, items (live, ordered by z then createdAt), connections (live)`.

### `DeepLink`
`DeepLink.board(id)`, `DeepLink.item(boardId:itemId:)`, `DeepLink.parse(_:) -> (boardId, itemId?)?` (accepts `lienzo://b/<b>` and `lienzo://b/<b>#<i>`).

---

## 5. Reading (methods on `LienzoStore`, all `throws`)

Boards
- `board(_ id, includeDeleted: false) -> Board?`, `requireBoard(_ id) -> Board` (`not_found`)
- `boards(includeDeleted: false) -> [Board]` (by title), `rootBoards()`, `children(of:)`
- `ancestors(of:) -> [Board]` (root first, excluding the board), `descendantIds(of:) -> [String]` (BFS)
- `path(of boardId) -> String` → `/A/B`
- `itemCount(in:) -> Int` (includes cards inside columns)
- `boardList() -> [BoardListEntry]` — tree order (parents first, siblings by title). `BoardListEntry { board, path, depth (0 = root), itemCount, childCount }`. Boards whose parent is missing are listed as roots. Use for `lienzo boards` and the sidebar.
- Folders: `folder(_ id, includeDeleted: false) -> Folder?`, `requireFolder(_:)` (`not_found`), `folders()` (by title),
  `childFolders(of: String?)` (nil = root; a folder whose parent is gone counts as a root), `folderDescendantIds(of:)` (BFS),
  `folderAncestors(of:)`, `folderPath(of:) -> "/A/B"`, `boards(inFolder: String?)` (live top-level boards; nil = the root,
  including boards whose folder is gone), `folderOfBoard(_ Board) -> String?`,
  `folderList() -> [FolderListEntry]` — tree order. `FolderListEntry { folder, path, depth, folderCount, boardCount }`.
  The sidebar tree is `folderList()` + `boardList()`: in each container folders first, then boards, both by title.
- `boardInfo(_ boardId) -> BoardInfo` — `{ board, path, deepLink, itemCount, children: [Board], backlinks: [Backlink] (ref/wiki/child links from OTHER boards to the board or any of its cards), linksTo: [GraphNode] (distinct ref/wiki targets of this board's cards) }` ("Este tablero" panel).

Items / connections
- `item(_ id, includeDeleted: false) -> Item?`, `requireItem(_:)`
- `items(in boardId) -> [Item]` (live, z order), `columnChildren(_ columnId) -> [Item]` (sortIndex order)
- `previewItems(in boardId, limit:) -> [Item]` — first `limit` top-level cards in reading order (board-card previews)
- `connection(_ id, includeDeleted:)`, `connections(in boardId)`, `connections(of itemId)` (either end)
- `snapshot(of boardId) -> BoardSnapshot` (single read transaction; ~8 ms for 500 cards)
- `displayTitle(of item) -> String` — card title rules: note first line; link/video title (or URL); column title; image title or file name;
  board card → linked board title; ref card → target board title, or `"Board › Card"` for card refs.
  Fallbacks are user-visible, hence Spanish: `Nota sin título` (empty note), `Enlace` / `Video`, `Columna`, `Imagen`,
  `Tablero` / `Referencia` (target unknown). `sanitizeTitle` of a blank string is `Sin título`.

Links index
- `outgoingLinks(fromBoard:)`, `outgoingLinks(fromItem:)`, `incomingLinks(toBoard:, includeItems: false)`, `incomingLinks(toItem:)` → `[Link]` (raw index rows; may point at deleted entities — use the graph APIs below for filtered results).

Assets
- `asset(_ id) -> Asset?`, `assets() -> [Asset]`, `assetURL(_ id) -> URL` (non-throwing), `assetData(_ id) -> Data` (`io`).

Batches / change log (§9)

---

## 6. Addressing / resolution

`resolve(_ ref: String, contextBoardId: String? = nil) throws -> ResolvedRef`

`enum ResolvedRef: Hashable { case root, board(Board), item(Item), connection(Connection) }` with `id: String?` and `boardId: String?`.

Order of attempts (first match wins; deleted entities never match):
1. `/` → `.root`.
2. Deep link `lienzo://b/<boardId>` → board; `lienzo://b/<boardId>#<itemId>` → item (must be on that board).
3. Path starting with `/`: titles along the parent chain, case-insensitive, accent-SENSITIVE (`/investigacion` ≠ `/Investigación`).
   Several boards matching the same path → `ambiguous`. A path may end with `#<card title or id>` (`/A/B#Riesgos`).
4. Exact id of a board, item or connection.
5. Id prefix (4–10 chars of the id alphabet) across boards, items, connections; >1 → `ambiguous`.
6. Board title (case-insensitive) if unique; >1 → `ambiguous` (candidates carry paths).
7. `<board-ref>#<card title or id>` (board-ref = any board form above; tries every `#` split, so titles containing `#` work).
8. Card title or id inside `contextBoardId` (when given).
Else `not_found` (hint lists accepted forms).

Card titles are matched exactly (case-insensitive) against `displayTitle`. Card lookup in a board also accepts the id or a unique id prefix.

Typed helpers:
- `resolveBoard(_ ref) -> Board` — `invalid` for items/connections/root, except board/ref cards which resolve to their target board.
- `resolveParent(_ ref: String?) -> Board?` — nil/""/`/` → nil (root).
- `resolveFolder(_ ref) -> Folder` — exact id, folder path `/A/B` (case-insensitive titles; `ambiguous` when a level matches
  several), unique id prefix (≥ 4), unique title (`ambiguous` otherwise); `/` → `invalid`. Folders never match `resolve`.
- `resolveFolderParent(_ ref: String?) -> Folder?` — nil/""/`/` → nil (root).
- `resolveItem(_ ref, contextBoardId: nil) -> Item` — `invalid` when the ref is a board/connection.
- `resolveConnection(_ ref) -> Connection`.
- `resolveBatch(_ ref) -> Batch` — exact id or unique prefix (≥4).
- `findCard(_ ref, in boardId) -> Item` — id, id prefix, or exact display title within a board.

---

## 7. Writing (methods on `Writer`, only inside `store.write { w in … }`, all `throws`)

`Writer` properties: `store`, `actor`, `batchId`, `intent` (settable), `isPending` (batch will be pending),
`recordedChangeCount`.

Every mutation: bumps `version` (+1), sets `updatedAt`/`updatedBy` (= actor), records a change with before/after
JSON, updates the links index and FTS. Writes that change nothing are skipped (no change recorded). Soft delete only
(`deleted = 1`).

### Permissions (applied inside every mutation)
- User actors are never blocked.
- Agent writing to an entity on a `readonly` board (or renaming / changing permission / deleting a readonly board,
  or creating a child under it) → `readonly`; the whole write is rolled back. Hint: "ask the user to change it in the Lienzo
  app (Actividad ▸ Permisos)" — agents cannot relax a permission, so the hint never suggests a command.
- Agent writing to a `confirm` board → the batch is stored with status `pending` (changes are written normally).
- The permission checked is the board's permission at the time of the write (an agent cannot unlock a readonly board).
- `setPermission` by an agent may only make a board stricter (free → confirm → readonly); relaxing it (`confirm` → `free`,
  `readonly` → anything) → `readonly`, so an agent cannot escape the user's confirmation. `BoardPermission.strictness` orders them.
  Every board write by an agent runs the same check (`Writer.checkPermissionChange`), so an agent's `undoBatch` / `discardBatch`
  (CLI `undo` / `discard`, MCP `undo_batch`) of a batch that made a board stricter — the user's or its own — is rejected with
  `readonly` too (nothing is written). The user can undo it.
- Derived bookkeeping writes (ref cards retargeted because their target card changed board, wiki links rewritten by a rename,
  stored positions of column cards) skip permission checks.

### Placement
`enum Placement { case auto; case at(x:, y:); case near(itemId:, direction: PlacementDirection) }`,
`PlacementDirection: String { right, below }`.
- `.at` → exact. Coordinates must be finite and within ±`Geometry.maxCoordinate` (10 000 000), sizes within
  (0, `Geometry.maxSize` = 1 000 000]; otherwise `invalid` (also for `editItem` x/y/w/h and `moveItems` `.to`/`.by` results).
- `.near` → next to the anchor with 60 px gap (`right`: x = anchor.maxX+60, y = anchor.y; `below`: x = anchor.x, y = anchor.maxY+60),
  scanning down (right) or right (below) until no card is within 30 px. Anchor must be on the same board (`invalid`); an anchor
  inside a column uses the column frame.
- `.auto` → empty board (0,0); else first free cell scanning row-major from the content bounding box origin, cell = card size + 40,
  row width = max(1400, bbox width), 30 px padding. Never overlaps (see `Geometry`).
- A column placed with `.auto` / `.near` is sized by its height when it is created (empty = 120). When cards added to it later
  in the same write (`addItem` with `columnId`, `moveItems(.intoColumn)`, plan `add`/`move` with `in`, MCP `add_items` with `in`,
  or a taller card in it) make it overlap other cards, the writer re-places it with the same placement and its current height
  (`Writer.reflowAutoPlacedColumn`, recorded as a column move in the same batch). A column placed with `.at`, or moved
  explicitly earlier in the write, is never re-placed. Columns created by an earlier write keep their place.

### Boards
- `createBoard(title:, parentId: String? = nil, placement: .auto, permission: .free, cardColor: ItemColor? = nil) -> BoardCreation`
  `BoardCreation { board: Board, card: Item? }`. With a parent, also creates a `board` card (`content.linkedBoardId`) in the parent.
  Title: trimmed, non-empty, single line, no `/` (`invalid`).
- `renameBoard(_ id, title:) -> Board` — `[[wiki links]]` that resolved to the board (or to a descendant, for path links) and no
  longer do are rewritten in the same write (see Wiki links § 12), so the rename and its link fixes undo together.
- `setPermission(_ id, _ permission) -> Board`
- `moveBoard` (and `moveItems(.board)`, which reparents the board of a moved board card) also rewrites the `[[wiki links]]` that the
  move breaks: path links to the board or a descendant and `[[Parent#Board]]` links to its board card (see Wiki links § 12).
- `deleteBoard(_ id) -> DeleteResult` — soft-deletes the board, all descendants, all their cards and connections, and the board
  card in the parent. Ref cards elsewhere stay (dangling).
- `moveBoard(_ id, toParent: String?, placement: .auto) -> Board` — nil = root. `cycle` when the target is the board or a
  descendant. The board card moves to the new parent (auto placement, its connections are dropped); created if missing;
  deleted when moving to root.

`DeleteResult { items: [String], connections: [String], boards: [String] }`.

### Folders (schema v4, SPEC «Folders»)
- `createFolder(title:, parentId: String? = nil) -> Folder` — title as boards (`validateFolderTitle`: «folder title …»
  messages, `invalid`); parent must be a live folder (`not_found`).
- `renameFolder(_ id, title:) -> Folder` — nothing else changes (folders are in no path or link).
- `moveFolder(_ id, toParent: String?) -> Folder` — nil = root; `cycle` into itself or a folder inside it.
- `deleteFolder(_ id) -> FolderDeletion { folders, boards, items, connections }` — the folder, its folders (deepest
  last) and every board in them through `deleteBoard`; one batch, one trash entry (entity `folder`).
- `createBoard(…, folderId:)` — only without `parentId` (`invalid` otherwise); the folder must be live.
- `moveBoard(_ id, to: BoardDestination, placement:)` with `BoardDestination { root, folder(id), board(id) }`:
  `.board` = `moveBoard(toParent:)`; `.root` / `.folder` make the board top-level (board card removed from the old
  parent, path wiki links kept as for a move to the root) and set `folderId`. `moveBoard(_:toParent: nil)` keeps the
  folder of a board that is already top-level (so sync detaches and other existing callers never empty a folder).
- Permissions: folders have none (any actor); every board touched keeps its own (`readonly` blocks an agent's
  `deleteFolder` or move of that board; the write rolls back whole).
- Sync: a board write whose only change is `folderId` marks no board dirty (`sync_dirty`), and folder rows never do.

### Cards
`struct NewItem { kind, content, color?, w?, h?, placement = .auto, columnId?, columnIndex? }` with factories
`.note(_ text, color:, placement:)`, `.column(_ title, placement:)`, `.link(_ url, title:, metadata: LinkMetadata?, placement:)`,
`.image(assetId:, title:, placement:)`, `.ref(boardId:, itemId:, placement:)`.

- `addItem(to boardId, _ spec: NewItem) -> Item` — validation per kind:
  - note: `text` (may be empty).
  - link: URL normalized (`URLTools.normalize`; scheme-less → https). **YouTube URLs become `video` cards** (videoId + thumbnail set).
    `siteName` defaults to host. Invalid URL → `invalid`. Preview asset ids that do not exist are dropped. `NewItem.link` copies
    `channel`/`contentType` from the metadata. The preview itself is written afterwards (§15 `fillLinkPreview`).
  - video: must be YouTube (`invalid` otherwise). Default width 320 (also when converted from link).
  - image: `assetId` must exist (`not_found`); `h` defaults to `w * height/width` of the asset.
  - ref: `linkedBoardId` must be a live board; `linkedItemId` (optional) must be a live card on it (`not_found`).
  - column: non-empty title.
  - board: rejected (`invalid`) — use `createBoard`.
  - `columnId`: must be a live column on the same board; columns cannot be nested. `columnIndex` nil = append.
  - New cards get `z = max(z)+1`.
- Convenience: `addNote(to:, text:, color:, w:, placement:, columnId:)`, `addLink(to:, url:, title:, metadata:, color:, placement:, columnId:)`,
  `addColumn(to:, title:, color:, placement:)`, `addImage(to:, assetId:, title:, w:, placement:, columnId:)`,
  `addRef(to:, targetBoardId:, targetItemId:, color:, placement:)`.
- `editItem(_ id, _ patch: ItemPatch) -> Item`. `ItemPatch` fields (nil = unchanged; double optionals: `.some(nil)` clears):
  `text` (note only), `fontSize` (text elements only: `.some(nil)` = default; without `w`/`h` in the same patch the width and a stored
  height are scaled with the letters), `element` (note only: turns it into that `ElementPreset`; a new look brings the preset width and auto height
  unless the patch sets them), `title` (link/video/image/column; on a **board card renames the board**; note/ref → `invalid`),
  `url` (link/video; video URL must be YouTube; changing a link URL clears title/summary/imageURL/imageAssetId/iconAssetId/contentType
  unless title given in the same patch (a video whose id changes loses title/imageAssetId/channel, the title kept only when given
  in the same patch; the same video id keeps everything); a link/video `title` sets `titleEdited` (`""` clears both), a new URL
  clears `titleEdited` with the title;
  a link whose new URL is a YouTube video **becomes a `video` card** — videoId, thumbnail, width 320 when it had the default link width),
  `summary`/`siteName` (link), `imageURL` (link/video), `imageAssetId` (link/video; must exist, `""` clears), `iconAssetId` /
  `contentType` (link), `channel` (video), `color: ItemColor??`, `x`, `y` (setting x or y takes the card out of its column),
  `w` (>0; images keep aspect ratio unless `h` given), `h: Double??` (`.some(nil)` = auto), `z`,
  `linkedBoardId` / `linkedItemId: String??` (ref retarget). `isEmpty`.
- `moveItems(_ ids, to: MoveTarget) -> [Item]` (input order):
  - `.to(x:, y:)` first card to (x,y), the others keep their offsets. Takes cards out of columns.
  - `.by(dx:, dy:)` translate. Takes cards out of columns.
  - `.near(itemId:, direction:)` each card placed in turn next to the anchor (same board required).
  - `.intoColumn(columnId:, index: Int?)` insert in order at index (nil = append). Same board, no columns inside columns.
  - `.outOfColumn` placed to the right of the former column.
  - `.board(boardId:, placement:)` move to another board, each card placed in turn (`.auto`/`.near`): cards moved before it are
    obstacles too, so several cards never share a slot. Connections to cards left behind are deleted, connections among
    travelling cards (including the cards of a moved column) move with them; moving a board card reparents its board
    (`moveBoard`); a moved column takes its cards (keeping their place in it).
  - Whenever a card changes board, live `ref` cards pointing at it get the new `linkedBoardId` (recorded in the same batch).
- `duplicateItems(_ ids, dx: 30, dy: 30) -> [Item]` — copies (new ids) offset by (dx,dy); column children copied with their column;
  connections among copied cards duplicated; board cards duplicate as `ref` cards. Returns copies of the given ids in order.
- **Cards in a column** store the position the column stacks them at (`Geometry.columnChildPositions`): whenever a column moves,
  resizes, or gains / loses / reorders / resizes cards, the stored `x`/`y` of its cards are updated in place in the same write. Those
  values are derived (like the links index): no version bump and no change record, so `ls`/`cat`/`show`/exports report where the
  card is drawn and moving a column never turns the undo of the batch that added its cards into a conflict.
- `delete(_ ids, withBoards: false) -> DeleteResult` — ids may be cards or connections. Deleting a card deletes its connections;
  deleting a column releases its cards onto the canvas at their stacked positions; deleting a board card keeps the child board unless
  `withBoards`. Ids already deleted are ignored; unknown ids → `not_found`.

### Connections
- `connect(from:, to:, label: nil, color: nil, style: nil, shape: nil) -> Connection` — same board (`invalid` otherwise), not self.
  If a live from→to connection exists it is updated with the non-nil values and returned (no duplicates).
- `updateConnection(_ id, _ patch: ConnectionPatch) -> Connection` — `ConnectionPatch { label: String??, color: ItemColor??, style: ConnectionStyle??, shape: ConnectionShape??, points: [ConnectionPoint]?? }`.
  Changing the shape without `points` drops the bend points of the previous one.
- `disconnect(_ id) -> Connection`; `disconnect(from:, to:) -> [Connection]` (from→to, else to→from; `not_found` if none).

### Layout
- `autoLayout(board:, mode: LayoutMode, itemIds: [String]? = nil) -> [Item]` — `LayoutMode { grid, tree, cluster }`.
  Moves only `itemIds` (default: all top-level cards; column cards follow their column); a card named twice (id and prefix, id
  and title) counts once. The block keeps the top-left of the
  moved cards' bounding box, or is placed 80 px below the other cards if it would overlap them.
  grid = rows in reading order (gap 40, row width 1400); tree = layered left→right following connections from roots
  (layer gap 100, parents centered on children); cluster = groups by color (yellow, green, blue, red, purple, white, none), grid per
  group, groups side by side (gap 120).
- Pure engine for the app/tests: `LayoutEngine.grid(_ nodes, rowWidth:)`, `.tree(_ nodes, edges: [(from, to)])`, `.cluster(_ nodes)`
  with `LayoutEngine.Node(id:, w:, h:, color:)` → `[id: (x, y)]` relative to (0,0).

### Batches
- `undoBatch(_ batchId) -> UndoReport` — see §9.
- `acceptBatch(_ batchId) -> Batch` — pending → applied. **User only** (agents get `readonly`, hint: ask the user to accept it in
  the app). Not pending → `invalid`. The CLI `accept` therefore needs the user actor: it is meant for the human (the app's
  "Aceptar" button, or `lienzo accept <id> --actor user` typed by the user); agents must never impersonate the user.
- `discardBatch(_ batchId) -> UndoReport` — pending only; undoes it and marks it `discarded`. Agents may discard.
  Reverting unconfirmed work needs no confirmation: the discarding batch (and any undo of a `pending` batch) is stored
  as `applied`, even when an agent does it on a `confirm` board. Undoing an `applied` batch on a `confirm` board is still `pending`.

### Imports
- `importArchive(_ archive: LienzoArchive, parentId: String?, linkFrom: String? = nil, placement: .auto) -> ArchiveImportResult` (§11)
- `importMarkdown(_ markdown, boardId: String?, title: String? = nil, parentId: String? = nil, mode: MarkdownImportMode) -> MarkdownImportResult` (§11)
- `apply(_ plan: Plan, boardId:) -> PlanResult` (§8; prefer `store.apply`).

---

## 8. Plan engine (`apply`, shared by CLI `apply` and MCP `apply_plan`)

```swift
let plan = try Plan.parse(data)                  // Data, or Plan.parse(JSONValue) (MCP arguments)
let result = try store.apply(plan, board: "<board ref>", actor: actor, intent: intentFlag)
// Previews of the created link/video cards, in the plan's batch (skip with --no-fetch); see §15.
let links = result.created.filter { $0.kind == .link || $0.kind == .video }.map(\.id)
_ = try await store.fillLinkPreviews(itemIds: links, actor: actor, continuing: result.batch, using: LinkPreviewer())
print(try LienzoJSON.string(result))            // {"batch","changes","created":[...],"refs":{...},"status"}
```

- `struct Plan { intent: String?, board: String?, ops: [JSONValue] }`, `Plan(ops:intent:board:)`.
  Accepted JSON: `[op, …]` or `{"intent": "...", "board": "<ref>", "ops": [op, …]}` (`"plan"` accepted as alias of `ops`;
  a JSON string containing a plan is also accepted).
- `LienzoStore.apply(_ plan, board boardRef: String?, actor:, intent: String? = nil) throws -> PlanResult` — board = `boardRef ?? plan.board`
  (`invalid` if none), intent = `intent ?? plan.intent`. ONE transaction, ONE batch; any error rolls back everything (nothing written,
  no batch). Error messages are prefixed `op #<index> (<op>):`.
- `PlanResult { batch: String?, status: BatchStatus?, refs: [String: String], created: [PlanCreated], changes: Int }`,
  `PlanCreated { op: Int, ref: String?, entity: EntityType, id: String, kind: ItemKind? }`.
- `Plan.fetchingLinkMetadata(using:) async -> Plan` (legacy, text only) fills `title/summary/imageURL/siteName` of `add` link/video
  ops that have a `url` and no `title`. The CLI and MCP no longer use it: they apply first and then `fillLinkPreviews` (above), which
  also stores the image/icon and keeps a given title.

References inside ops: any string that designates a card/board/connection may be `"$name"` (an id created earlier in the plan;
unknown name → `invalid`). Names are set by `"ref"`, `"as"`, `"$ref"` or `"name"` on creating ops. `board_new` (and `add` with
kind board) also defines `"$name.card"` = its board card id. Other strings go through the resolver with the plan board as
context, so plain card titles of the plan board work.

Ops (`"op"` is case-insensitive; aliases in parentheses):

| op | fields |
| --- | --- |
| `add` | `kind` (note\|link\|video\|image\|column\|board\|ref; default note), `text`, `title`, `url`, `summary`, `imageURL`, `siteName`, `path` (image: local file, imported as asset) or `assetId`, `to` (ref target `<board>[#card]` or `$name`), `color`, `w`, `h`, placement (`x`+`y`, or `at: [x,y]` / `"x,y"` / `{x,y}`, or `near` + `dir` right\|below), `in`/`column` (+ `index`), `board` (other board; default plan board). `kind: board` creates a child board (`title`). |
| `edit` (`update`) | `id`/`ids`, `text`, `title`, `url`, `summary`, `color` (`"default"`/null clears), `x`, `y`, `w`, `h` (`"auto"`/null clears), `z`, `in`/`column` (+`index`) |
| `move` | `id`/`ids` and one of `to: [x,y]` (or `x`+`y`), `by: [dx,dy]`, `near` (+`dir`), `in` (+`index`), `out: true`, `board` |
| `connect` | `from`, `to`, `label`, `color`, `style` (solid\|dashed\|dotted), `shape` (straight\|curved\|elbow) |
| `disconnect` | `id`, or `from` + `to` |
| `rm` (`delete`, `remove`) | `id`/`ids` (cards/connections; `$name` of a plan-created board deletes it), `withBoard` |
| `link` | `to` (`<board>[#card]` or `$name`), placement fields, `color`, `board` (source; default plan board) → ref card |
| `board_new` (`new_board`, `create_board`) | `title`, `parent` (default plan board; `"/"` or null = root), placement fields, `color` |
| `rename_board` | `board` (default plan board), `title` |
| `layout` | `mode` (grid\|tree\|cluster), `items` (default all), `board` |

Example:
```json
{"intent":"mapa","ops":[
 {"op":"add","text":"Tema central","ref":"root","color":"yellow"},
 {"op":"add","text":"Subtema","ref":"a","near":"$root","dir":"right"},
 {"op":"connect","from":"$root","to":"$a","label":"incluye"},
 {"op":"board_new","title":"Detalle","ref":"det"},
 {"op":"add","text":"dentro","board":"$det"},
 {"op":"layout","mode":"tree"}]}
```

---

## 9. Batches, change log, undo

Reading (on `LienzoStore`):
- `batch(_ id) -> Batch?`
- `batches(status: BatchStatus? = nil, actor: String? = nil, boardId: String? = nil, limit: 50) -> [Batch]` (newest first; `boardId` = batches with a change whose `board_id` is that board)
- `changes(inBatch:) -> [Change]` (seq order)
- `changes(since: Int = 0, boardId: String? = nil, limit: 1000) -> [Change]` (seq > since, ascending)
- `activity(boardId: nil, since: 0, limit: 20) -> [BatchActivity]` — batches with changes after `since` (optionally on a board), newest
  batch first, each with its changes (filtered to seq > since). `BatchActivity { batch, changes, boardIds, counts: ["item.create": n, …], firstSeq, lastSeq }`.
- `batchActivity(_ batchId) -> BatchActivity`
- `lastAgentBatch(within: TimeInterval? = nil) -> Batch?` — latest batch by a non-user actor (for "Claude conectado"; pass 60).

Undo (`Writer.undoBatch`): for every entity the batch changed (collapsed per entity: earliest `before`, latest `after`).
Entities are applied in two phases, containers first: everything that comes back or changes (boards parents-first, then
columns, cards, connections), then everything that goes away (connections, cards, columns, boards children-first); ties
keep reverse seq order. Each row is re-read right before it is written, so a cascade from an earlier step (a removed card
takes its connections; a removed column releases its cards) is never overwritten with a stale row: every entity appears
at most once in the undo batch and its version always advances. This makes undo → undo-of-undo (redo) round trips exact.
- If the entity's current version is higher than the version the batch left it at (someone changed it later) AND its current
  state differs from the state the batch left (`UndoState.same`: compares the row with the batch's last `after`, ignoring
  `version`, `updatedAt`, `updatedBy`, `createdAt`, and x/y of cards that stay in the same column) → skipped and reported as
  `UndoConflict { entity, entityId, expectedVersion, currentVersion?, currentUpdatedBy?, reason }` (reason
  `"modified after the batch by <actor>"`). Later changes that were all reverted (their batches undone) leave the state the
  batch left, so undoing B and then A on the same card works: ⌘Z ⌘Z in the app, "Deshacer todo" over several agent batches
  (newest first, one write), `lienzo undo` of each batch newest first. A later change that is live again (redo) is a conflict.
  Late link-preview fills (`PreviewFill`: a preview written into a batch after another batch changed the card, § 15) count as
  part of the state, not as later changes: the state "the batch left" is its last other change plus those fills, and an undo
  of another batch keeps them.
- Otherwise restored to `before` (entities created by the batch are soft-deleted; deleted ones are restored, recorded as `create`).
- Referential integrity: removing a card works like `delete` (connections made to it later are removed too and listed in
  `UndoReport.cascaded`; cards put into a removed column are released). A board is NOT removed while it holds cards or child
  boards that this undo does not remove (later work is kept): the board and its board card become conflicts. Nothing is
  restored into a container that is gone: a card whose board was deleted, a board whose parent was deleted, a connection whose
  endpoint was deleted or moved → conflict. A card restored into a column that no longer exists lands on the canvas.
- Folders (entity `folder`) follow the same rules: restored parents first (folders before boards), removed children
  first; a folder is not removed while it holds boards or folders this undo does not remove (conflict); a folder whose
  parent folder is gone, or whose restore would make a cycle, is a conflict. A board restored into a folder that is gone
  lands at the root (no conflict). Trash (`restoreTrash`): a folder entry restores its folders, boards, cards and
  connections; the folder goes back under its parent folder when live, else to the root; a board entry goes back into its
  folder when live, else to the root. `TrashEntry.entity` is `board` | `item` | `folder` (`boardId` = the folder id).
- Restores are normal writes: new batch (the writer's batch, with `undoOf` = undone batch id, default intent `"undo <id>: <intent>"`),
  permission-checked (an agent restoring a board to a less strict permission → `readonly`, see §7), versions keep increasing, links/FTS updated.
- The undone batch gets status `undone` (unless every entity conflicted). Undoing an `undone`/`discarded` batch → `invalid`.
  When every entity conflicts, `undoBatch` returns the report with no restores (`undoBatchId` nil, status unchanged); the CLI
  `undo` / MCP `undo_batch` turn that into a `conflict` error (exit 7) whose message lists the conflicts.
- Undoing a `pending` batch never makes the undo batch `pending` (see `discardBatch`).
- Undo of an undo batch re-applies the original changes.

`UndoReport { undoneBatchId, undoBatchId: String?, restored: [EntityRef], conflicts: [UndoConflict], cascaded: [EntityRef], status: BatchStatus }`,
`EntityRef { entity: EntityType, id: String }`.

Typical CLI/app usage:
```swift
let r = try store.write(actor: actor) { try $0.undoBatch(try store.resolveBatch(ref).id) }
```

---

## 10. Observing changes (app live reload, `lienzo watch`)

After every committed write that changed something, the store posts (unless `postsNotifications == false`):
- in-process: `NotificationCenter.default`, name `.lienzoLibraryChanged` (`"dev.lienzo.changed"`), object = library path;
- macOS only: `DistributedNotificationCenter.default()`, name `"dev.lienzo.changed"`, object = library path (`ChangeNotifier.distributedName`).
`ChangeNotifier.post(libraryPath:)` posts both manually.

`final class ChangeObserver`:
```swift
let observer = ChangeObserver(store: store, since: lastSeenSeq /* nil = from now */, boardId: nil,
                              pollInterval: 0.2, queue: .main) { changes in
    // ascending seq, ≤ pageSize (500) per call; reload Set(changes.flatMap(\.affectedBoardIds))
}
observer.start()   // idempotent; checks immediately
observer.stop()
observer.checkNow()          // force a check (e.g. when the app becomes active)
observer.lastSeq             // highest seq consumed
try observer.drain()         // synchronous: returns new changes and advances lastSeq without calling the handler
```
Wake-ups: in-process notification, distributed notification (delivered only while the main run loop runs — apps, or
`RunLoop.main.run()` in a CLI), and a polling timer on `max(seq)` that always works (also under `dispatchMain()`).
With `boardId`, only changes whose `affectedBoardIds` contain it are delivered (lastSeq still advances).
`watch` recipe: `ChangeObserver(store:, since: sinceFlag ?? latest, boardId:, queue: .main) { for c in $0 { print(json(c)) } }; start(); RunLoop.main.run()`.

Fallback for the app: compare `store.dataVersion()` / `store.latestSeq()` on activation.

---

## 11. Export / import

### Markdown outline
`renderMarkdown(boardId:, depth: Int = 0, wikiIssues: Bool = false) -> String` (`show --format md`, MCP `read_board` md, `export --format md`;
`wikiIssues: true` — used by `show`/MCP, not by exports — adds `  ⚠ wiki link [[…]] unresolved` / `ambiguous: /A/X \`id\`, …` under notes):
```
# <title>

`<boardId>` · <path> · permission: <p> · <N> cards · <M> connections

## Column: <title> `<id>` (<color>)
- [<kind>] **<title>** `<id>` (<color>) — <kind extras>
  > <further note lines>
  → <target title> `<toId>` "<label>"
## Cards                       (only when there are columns)
- … free cards in reading order (y, then x) …
## Connections
- <from title> `<fromId>` → <to title> `<toId>` — "<label>" `<connectionId>`
```
Blank note lines render as a bare `  >`. Kind extras: link `— <url>` (+ `> summary`), video `— ▶ <url>`, image `— image W×H mime`, board `— ▸ sub-board · N cards · <path>`,
ref `— ↗ <path>[#<itemId>]` (+ ` (deleted)` when the target board or card was deleted). Empty board: `_(empty board)_`. `depth > 0` appends the same rendering (heading level +1) for each
linked child/ref board, recursively `depth` levels (each board once).

### Archive (`.lienzo` / JSON)
`LienzoArchive { format: "lienzo", version: 1, exportedAt, root, boards, items, connections, assets: [ArchiveAsset] }`,
`ArchiveAsset { id, mime, originalName?, size?, width?, height?, data?: base64 }`.
- `store.exportArchive(boardId:, withChildren: false, includeAssetData: true) -> LienzoArchive` — root board's `parentId` is nil in the
  archive. `assets` = image cards' `assetId`, then link/video `imageAssetId` and `iconAssetId`, in card order, deduplicated. Board/ref cards whose target is outside the archive carry the target title in `content.title`.
- `store.export(boardId:, format: ExportFormat, withChildren: false) -> Data` — `ExportFormat { md, json, lienzo }`;
  json = pretty archive without asset data; lienzo = compact archive with base64 assets; md = `renderMarkdown` (all depths when withChildren).
- `LienzoArchive.decode(_ data) throws -> LienzoArchive` (validates format/version/root; `invalid`), `archive.encoded(pretty:) -> Data`.
  Decoding is `JSONDecoder`'s, which the Kotlin port reproduces (conformance s14): UTF-8, or UTF-16/32 detected from a byte order
  mark or null bytes; invalid UTF-8, unpaired `\uD800` escapes, numbers outside the JSON grammar (`01`, `1.`, `.5`) or range
  (`1e400`, `1e-400`) and integers beyond 64 bits are `invalid`; a repeated key keeps its first value.
- `Writer.importArchive(_:, parentId:, linkFrom:, placement:) -> ArchiveImportResult` — NEW ids for everything (all references remapped:
  parents, boardIds, column membership, ref/board targets, connection ends). Root under `parentId` (board card created at `placement`)
  or root level. Assets stored with sha256 dedupe (same ids); a link/video `imageAssetId`/`iconAssetId` whose asset is not in
  the library after that (not carried, or an id that is not the sha256 of its data) is dropped (the URLs stay). `linkFrom` → adds a `ref` card to the imported root on that board.
  Targets outside the archive: kept if they exist in this library (board cards become ref cards), otherwise ref cards become notes
  `↗ <title>` and board cards are dropped; images whose asset is missing become notes (`🖼 <title>`, or `🖼 imagen no disponible (<sha8>)` without a title). `lienzo://b/<id>[#<id>]` deep links inside
  note text are rewritten to the new ids (ids not in the archive are left unchanged). Boards whose parent chain does not reach the
  archive root (crafted cycles) are attached to the imported root. Coordinates/sizes are clamped to the accepted ranges, `z` to
  ±`Geometry.maxIntegerField`. The card structure of crafted files is repaired so every card is drawn and no write can reach
  another board: `parentItemId` is kept only when it names a column of the same board (not the card itself; columns are never
  nested, notes never contain cards); a connection is imported only when both ends are two distinct cards on the connection's
  own board; a ref card's `linkedItemId` only when that card is on the target board; a `board` card stays a `board` card only
  when its board's parent (in the archive) is the card's board and no earlier card claimed that board — otherwise it becomes a
  `ref` card (so `rm --with-board` on it never deletes the board it sits on, or an ancestor). Asset `data` must be canonical
  base64 (`Base64Text.isCanonical`: standard alphabet, length a multiple of 4, at most two `=` at the end), else `invalid`.
  Creation times follow the archive order (boards, items and connections, each spaced by 10 µs), so lists ordered by creation
  (connections, `show`, ties of the outline) read like the original instead of following the random new ids.
  `ArchiveImportResult { rootBoardId, idMap: [old: new], boardCount, itemCount, connectionCount, assetCount, rootCardId?, refCardId? }`.

### Markdown import
`Writer.importMarkdown(_ markdown, boardId: String?, title: String? = nil, parentId: String? = nil, mode: .mindmap | .notes) -> MarkdownImportResult`
- `boardId == nil` → creates a board titled `title ?? first "# " heading ?? "Importado"` (sanitized) under `parentId` (nil = root).
- mindmap: each heading/bullet → note (paragraph lines appended to the previous node's text), connections parent→child,
  tree layout; top-level headings are yellow.
- notes: one note per heading section (heading line + body); text before the first heading split by blank lines; grid layout.
- The block is placed at (0,0) on an empty board, else 80 px below existing content. Every card is created in place.
- Empty input → `invalid`.
- `MarkdownImportResult { boardId, createdBoard, itemIds, connectionIds }`.
- Pure helpers: `MarkdownOutline.parse(_) -> [OutlineNode]` (`OutlineNode { text, body, isHeading, children, noteText }`),
  `MarkdownOutline.sections(_) -> [String]`, `MarkdownOutline.title(of:) -> String?`.

---

## 12. Navigation / graph (on `LienzoStore`)

Nodes are boards and cards. Edges (`GraphEdgeKind`): `child` (parent board → child board; board card → its board), `ref`
(ref card → target board/card), `wiki` (note → resolved `[[…]]`/deep-link target), `connection` (card → card, labeled),
`contains` (board → each of its cards, including cards in columns; column → its cards).
`TraversalDirection { in, out, both }`.

- `tree(from rootBoardId: String? = nil, depth: Int? = nil) -> [TreeNode]` — roots when nil. `depth` nil = unlimited, 0 = only the
  given level. `TreeNode { id, title, path, permission, itemCount, children: [TreeNode], refs: [TreeRef], truncated }`,
  `TreeRef { itemId, targetBoardId, targetItemId?, title, targetPath (path[#card title]) }` (ref cards = `↗` leaves).
- `list(board:) -> [ItemSummary]` (`ls`) — columns' cards right after their column; others in reading order.
  `ItemSummary { id, kind, title, color?, x, y, w, h?, outConnections, inConnections, columnId?, columnTitle?, children? (column card ids),
  url?, linkedBoardId?, linkedItemId?, updatedBy, updatedAt, targetDeleted? }`. `targetDeleted: true` only on `ref` cards whose
  target board or target card was deleted (`refTargetDeleted(_ item)`; the app draws them as "Tablero eliminado"); omitted otherwise.
- `detail(of itemId) -> ItemDetail` (`cat`) — `{ item, title, boardPath, boardTitle, columnId?, columnTitle?, neighbors (depth 1, both
  directions, excluding the containing board), asset?, deepLink, wikiIssues? }` (`wikiIssues`: notes' `[[…]]` links that do not
  resolve, omitted when none; see Wiki links).
- `neighbors(of: ResolvedRef, depth: 1, direction: .both) -> [NeighborHit]` — BFS over all edge kinds, crossing boards (entering a board
  yields its cards next). Start excluded, each node once, ordered by depth.
  `NeighborHit { node: GraphNode, depth, via: GraphEdgeKind, direction (.out = edge from→node, .in = node→from), from: EntityRef, label? }`,
  `GraphNode { entity (.board/.item), id, boardId, title, kind?, path, ref }`. A connection ref starts from its `from` card.
- `shortestPath(from: ResolvedRef, to: ResolvedRef, directed: false) -> [PathStep]` — BFS; undirected by default. First step has no `via`.
  `PathStep { node, via?, direction?, label? }`. No path → `not_found`.
- `backlinks(to: ResolvedRef) -> [Backlink]` — board: `ref`/`wiki`/`child` links pointing at the board itself; card: `ref`/`wiki`/`connection`
  links pointing at it. Only live sources. `Backlink { kind: LinkKind, sourceBoardId, sourceBoardPath, sourceItemId?, sourceTitle,
  snippet? (wiki: note line with the link; connection: label; ref: "↗ title"), targetBoardId, targetItemId? }`.
- `boardInfo(_:)` — see §5.

### Wiki links
`MarkdownText.wikiLinks(in:) -> [WikiLink]` parses `[[Board]]`, `[[Board#Card]]`, `[[Board|alias]]`, `[[Board#Card|alias]]`
(`WikiLink { board, card?, alias?, range }`; empty/multi-line links ignored). Board part = any board reference form (title, path, id);
card part = card title or id. Unresolvable/ambiguous links are not indexed (they are reported, see below).
- **Same-title boards**: when the board part matches several boards (e.g. after importing a `.lienzo` with a board titled like an
  existing one), the candidate nearest the note's board wins: the board itself (0), a child (1), a sibling (2; root boards are
  siblings of each other), then ancestors (parent 3, grandparent 4, …); farther boards do not rank. A tie (or no ranked candidate)
  is broken by the board the note already links to, so an existing link keeps resolving when another board with the same title
  appears; otherwise the link is ambiguous. The app's click on a wiki link uses the same rule (`resolveWikiTarget`).
- `resolveWikiLink(board:card:fromBoardId:preferredBoardIds:) -> WikiLinkResolution` (`.resolved(boardId:itemId:)`, `.unresolved`,
  `.ambiguous([Candidate])`), `resolveWikiBoard(_:fromBoardId:preferredBoardIds:) -> (board?, candidates?)`,
  `resolveWikiTarget(_ "Board#Card", fromBoardId:)` (split at the first `#`, like the parser).
- `wikiLinkIssues(of note: Item) -> [WikiLinkIssue]`, `wikiLinkIssues(inBoard:) -> [noteId: [WikiLinkIssue]]` —
  `WikiLinkIssue { text ("[[…]]"), board, card?, problem (.unresolved | .ambiguous), candidates? }`. Reported by `cat`
  (`wikiIssues` in JSON, `⚠` lines in text), `show` (JSON `wikiIssues` keyed by note id, only when non-empty; md `⚠` line under
  the note) and MCP `read_board` / `get_item` / board resources. `LienzoStore.wikiIssueLine(_:)` = the md line. `MarkdownText.deepLinks(in:)` finds
`lienzo://b/<id>[#<item>]`. The links index is maintained on every write, including re-resolution of notes mentioning a board/card
title or id that was created, renamed, deleted or moved to another board in the write; when a board is reparented every note with
`[[…]]`/`lienzo://` links is re-resolved (path links depend on the parent chain).
- **Renames and moves rewrite links** (`Writer+WikiRewrite.swift`): `renameBoard`, retitling a card (`editItem` with `text` /
  `title` / `url`), reparenting a board (`moveBoard`, also through a board card moved with `moveItems(.board)`: paths of the board
  and its descendants change, its board card changes board) and moving cards to another board (`moveItems(.board)`, cards of a
  moved column included) rewrite the board / card part of every live note link that resolved to the renamed / moved board (or a
  descendant, for paths) or card before the write and no longer resolves to it after (a moved card is expected on its new board:
  `[[A#Card]]` becomes `[[B#Card]]`, or a path / the id when the title `B` is ambiguous from the note). The new text is the first form that parses back to the same parts and
  resolves to the same target from the note's board: the original text, then the new title (the new path when the link used a
  path), then the id — with `title[#card]` as alias when the link had none, so the note still reads well. Aliases are kept; links
  that still resolve (ids, untouched titles) are left alone; a note edited by the same write is not touched. The rewrite is a
  maintenance commit in the rename's / move's batch (notes on read-only boards follow too) and is undone with it.
Other helpers: `MarkdownText.firstLineTitle(_:maxLength:)`, `MarkdownText.strip(_:)`, `MarkdownText.snippet(_:maxLength:)`,
`MarkdownText.normalizeLineEndings(_:)` / `lines(_:omittingEmpty:)` / `containsLineBreak(_:)`.
- **Line endings**: Swift treats `\r\n` as ONE `Character`, so splitting on `"\n"` never splits Windows text. Every line-based
  helper normalizes `\r\n` and a lone `\r` to `\n` first: note titles (`firstLineTitle`, so `Notas#Lista de compras` finds a
  CRLF note), `estimatedHeight`, `MarkdownOutline.title/parse/sections` (markdown import: a CRLF document's board is titled by its
  first heading), the md rendering of notes, backlink snippets and wiki links (a `[[…]]` spanning `\r` is ignored like one spanning
  `\n`). Board titles reject `\r` as well as `\n` (`invalid`); `sanitizeTitle` turns any line break into a space. Stored note text
  is kept as written.

---

## 13. Search

`search(_ text, boardId: String? = nil, kind: ItemKind? = nil, limit: 50) -> [SearchHit]` (FTS5, `unicode61 remove_diacritics 2`):
every term must match as a prefix, case- and accent-insensitive. Indexed: card display title + note text, URL, summary, site name,
image file name; board titles (separate table). `boardId` limits cards to that board and board hits to its direct children; `kind`
filters cards (`.board` also includes board-title hits; other kinds exclude them). Sorted by bm25 (board title hits get a small boost).
`SearchHit { entity (.board/.item), id, boardId, boardPath, kind?, title, snippet?, rank }`. Blank query → `[]`.
Snippet matches are wrapped in `SearchHit.matchStart` / `matchEnd` = `⟦` `⟧` (U+27E6/U+27E7), chosen so they cannot be confused
with `[[wiki]]` links, markdown brackets or Spanish «» quotes in the text (`⟦precios⟧ de [[Roadmap]]`).

---

## 14. Assets

- `store.importAsset(data:, originalName: nil, mime: nil, requireImage: false) -> Asset` — sha256 id; writes `assets/<sha>` atomically if
  missing; inserts the row if missing (first import's name wins). Mime by magic bytes (png, jpeg, gif, webp, heic, avif, tiff, bmp, pdf, svg)
  else extension. Image pixel size via ImageIO. Empty data → `invalid`. Not part of the change log, no batch. Assets are never collected,
  so callers that make an image card pass `requireImage: true`: content whose BYTES are not an image (the name and a declared mime are
  not trusted) throws `invalid` ("<name> is not an image (…)") before anything is stored. Used by CLI `add image`, MCP `add_items`
  images, plan `path` images, and the apps' paste / drop / share of images.
- `store.importAsset(fileURL:, requireImage: false) -> Asset` (`io` if unreadable).
- `store.importAsset(remoteURL:, using: LinkPreviewer = LinkPreviewer(), requireImage: false) async throws -> Asset` — http(s)
  download through `previewer.download(url, accept: acceptImage, maxBytes: maxImageBytes)` (`network` "download failed: …" on
  failure) or file URL. The download follows the previewer's rules: its transport (so `LIENZO_HTTP_FIXTURES` replays and tests never
  touch the network), identity encoding (a compressed body that could inflate past the cap is refused), ≤ 5 MB (a longer body →
  `tooLarge`, never read whole), redirects followed by hand (≤ 10) under the private-network guard (a public URL redirecting to
  127.0.0.1 → `refused` without a request), the 20 s session deadline. Disabled (`LIENZO_NO_NETWORK=1` without fixtures) → `network`
  before any request (CLI `add image <url>`, MCP `add_items` images).
- `LinkPreviewer.download(_ url, accept:, maxBytes:) async -> Result<RemoteFile, RemoteDownloadError>` — `RemoteFile { url (final),
  response }`; `RemoteDownloadError`: `disabled`, `unsupported` (not http(s)), `refused` (private address), `unreachable`,
  `timeout`, `tooLarge`, `status(Int)`, `failed(String)`.
- **Pixel budget** (`AssetInspector.maxImagePixels` = 2^27 ≈ 134 M, `fitsImageBudget(width:height:)`): with `requireImage: true`
  an image declaring more pixels throws `invalid` ("<name> is too large: W×H pixels (at most 134 megapixels)", hint "scale the
  image down before adding it") before anything is stored: a 17 KB PNG can declare 144 M pixels, and drawing it would decode
  gigabytes. Apps should check the same budget before decoding any asset (`AssetInspector.fitsImageBudget`).
- Then `w.addImage(to:, assetId:)`.
- `AssetInspector.mimeType(of:fileName:)`, `.imageSize(of:)`, `.sha256(_:)`.

---

## 15. Links, YouTube, link previews

### URLs
- `URLTools.normalize(_:) -> String?` (trim; `//x` and scheme-less hosts get `https://`; URIs with an explicit opaque scheme such as
  `mailto:a@b.c` are kept as-is (`host:port` like `example.com:8080` is still a host); rejects spaces/no host),
  `URLTools.looksLikeURL(_:)` (paste detection, web URLs only): `http(s)://` URLs; without a scheme, a dotted host with a letter TLD
  plus more evidence, so file names stay text (`README.md`, `package.json`, `node.js`, `Lienzo.app` → false): a `www.` host, a TLD in
  `URLTools.commonTLDs` (`claude.ai`, `example.com`, `midominio.es`), or a path / query for other TLDs that are not in
  `URLTools.fileExtensions` (`example.museum/x`). Same lists in the Kotlin port.
- `URLTools.resolve(_ ref, against base: String?) -> String?` — every URL a page gives (`href`, `src`, `content`, `Location`, refresh
  target) goes through it: trim whitespace, drop tabs/CR/LF; percent-encode as UTF-8 every byte outside RFC 3986 unreserved+reserved
  (`%` stays only before two hex digits, else `%25`); a non-ASCII host becomes punycode (IDNA); RFC 3986 reference resolution
  against `base` (dot segments removed); only `http`/`https` with a host of `[A-Za-z0-9.-]` (or `[IPv6]`) → else nil; fragment
  dropped; scheme and host lowercased; empty path → `/`. Pinned by `conformance/pure/link_previews.json` (`url.resolve`).
- `URLTools.origin(of:)` (`scheme://host[:port]`, lowercased), `URLTools.host(of:)` (lowercased).
- `URLTools.readableTitle(_ url) -> String` — a title made from the URL when the page cannot be read, `"<words> · <host without
  www.>"`, else just the host. Segments are percent-decoded; "reads like words" = an extension of `URLTools.strippedExtensions`
  (pages, images, documents) removed, split on `- _ + . ~` and spaces, ≥ 2 words with a letter, or one all-letter word of ≥ 4
  letters; never `URLTools.genericSegments` (index/default/home/main/amp/wp-content/wp-includes/wp-admin). The first rule that
  applies wins:
  0. on a `URLTools.profileHosts` host (x.com, twitter.com, mobile.twitter.com, instagram.com) the first segment, when it is an
     account name (`[A-Za-z0-9._-]`, 1–64, not in `reservedProfileSegments`) → `@name` (`x.com/AnthropicAI/status/1` →
     `@AnthropicAI · x.com`);
  1. the LAST segment when it reads like words (first letter uppercased);
  2. the first `@name` segment (`tiktok.com/@nasa/video/7` → `@nasa · tiktok.com`);
  3. the nearest parent segment with ≥ 2 words (one-word folders such as `/blog/` or `/docs/` never qualify);
  4. a trailing numeric id (≥ 2 segments, the last 1–12 ASCII digits) after a segment that reads like words (one word allowed) →
     `<Words> <id>` (`stackoverflow.com/questions/11227809` → `Questions 11227809 · stackoverflow.com`; longer ids such as tweet
     ids are not kept);
  5. an Amazon product (`amazon.<tld>` host; `/dp/<ASIN>`, `/gp/product/<ASIN>`, `/gp/aw/d/<ASIN>`; 10 of `[A-Z0-9]`) →
     `Producto <ASIN>`.
  `https://www.amazon.com/Apple-MacBook-13-inch-256GB-Storage/dp/B08N5WRWNW` → `Apple MacBook 13 inch 256GB Storage · amazon.com`.
- `URLTools.fileTitle(_ url) -> String?` — title of a linked file: with an extension in `strippedExtensions` the name is read as
  words (`Van_Gogh_-_Starry_Night.jpg` → `Van Gogh Starry Night`); other names stay as they are (`datos.zip`); nil without a path
  segment.
- `NetworkAddress.isPrivateHost(_:)` / `isPrivateURL(_:)` / `isPrivate(address:)` — the SSRF guard of previews: `localhost`,
  `.localhost/.local/.internal/.lan/.home.arpa`, hosts without a dot, and IP literals (IPv4 read like `inet_aton`: `127.1`,
  `2130706433`, `0x7f.0.0.1`; IPv6 bracketed/zoned, IPv4-mapped/compatible/NAT64 checked as IPv4) in 0/8, 10/8, 100.64/10, 127/8,
  169.254/16, 172.16/12, 192.0.0/24, 192.168/16, 198.18/15, ≥ 224/4, `::`, `::1`, fc00::/7, fe80::/10, fec0::/10, ff00::/8. Pinned by
  `conformance/pure/link_previews.json` (`url.isPrivateHost`).
- `NetworkPolicy.isEnabled` / `isEnabled(environment:)` — false when `LIENZO_NO_NETWORK` is `1`/`true`.
  `NetworkPolicy.fixturesDirectory()` (`LIENZO_HTTP_FIXTURES`), `recordDirectory()` (`LIENZO_HTTP_RECORD`).
- `YouTube.videoId(from:) -> String?` — youtube.com / www. / m. / music. / gaming. `watch?v=`, `youtu.be/<id>`, `/shorts/`, `/embed/`, `/live/`, `/v/`, `/e/`,
  youtube-nocookie.com `/embed/`, `attribution_link`; validates 11 chars `[A-Za-z0-9_-]`. `YouTube.isValidId`, `watchURL`, `embedURL`
  (youtube-nocookie), `thumbnailURL` (`i.ytimg.com/vi/<id>/hqdefault.jpg`), `maxResThumbnailURL` (`…/maxresdefault.jpg`),
  `oEmbedURL(id)` = `https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D<id>`.
- `ArXiv.paperId(from:)` — hosts `arxiv.org`, `www.arxiv.org`, `export.arxiv.org`, paths `/abs/<id>` and `/pdf/<id>[.pdf]`, new ids
  (`2306.00001`, `2306.00001v2`) and old ones (`hep-th/9901001`, `math.GT/0309136v1`); `ArXiv.isPDF`, `absURL(id)`
  (`https://arxiv.org/abs/<id>`), `pdfURL(id)` (`https://arxiv.org/pdf/<id>`), `authorsSummary([String])` (`Last, First` →
  `First Last`, joined with `, `, at most 5 then ` et al.`; nil when empty).

### Card fields written by previews
`ItemContent` (link): `title`, `summary`, `siteName`, `imageURL` (where the stored preview image came from), `imageAssetId` (the
preview image in the asset store), `iconAssetId` (site icon, only when there is no preview image), `contentType` (mime of the page or
file: `text/html`, `application/pdf`, `image/png`…). Video: `title`, `channel`, `imageURL` (thumbnail), `imageAssetId`.
Apps draw `imageAssetId` (falling back to loading `imageURL`), else the icon next to the site name.

### The resolution chain — `LinkPreviewer`
`struct LinkPreviewer: Sendable { timeout = 8 (per request), isEnabled, maxBytes = 1_000_000 (HTML bytes parsed), transport,
totalTimeout = 20 (whole preview) }`. `init(timeout:isEnabled:maxBytes:transport:totalTimeout:)`: `transport` nil = from the environment — `LIENZO_HTTP_FIXTURES=<dir>` replays
recorded responses (`FixtureTransport`; enabled even with `LIENZO_NO_NETWORK=1`), `LIENZO_HTTP_RECORD=<dir>` records live responses
(`RecordingTransport`), else `URLSessionTransport`. `isEnabled` nil = true with an explicit transport or fixtures, else
`NetworkPolicy.isEnabled`. (`LinkMetadataFetcher` is a deprecated alias; `fetch(_:) -> LinkMetadata?` returns only the text of a
fetched preview.)

`preview(_ url) async -> LinkPreview?` never throws; nil only when disabled or the URL is not http(s) with a host.

Every preview call has a **session**: a deadline (`totalTimeout`, 20 s: no request starts after it, each gets
`min(timeout, time left)`), the **origins found unreachable** (a transport error of kind `.unreachable`: that origin is asked
nothing more, so a dead host costs one request, not page + browser retry + favicon), and the **private-network guard**: unless
the user's own URL is on the user's network, no request goes to a private host (redirects, meta refresh, og:image, icons →
refused as `.blocked` without a request) and `HTTPRequest.allowPrivateNetwork` is false, so network transports also refuse hosts
that RESOLVE to a private address. The user's URL is on the user's network when it is private by itself
(`NetworkAddress.isPrivateURL`, e.g. `http://10.0.0.20/panel`, `http://nas.local/`) or when its host RESOLVES to a private
address: the previewer asks `transport.resolveHost(host, timeout: min(timeout, time left))` once, before the first request, and
an answer whose EVERY address is private (an intranet name, `nas.example.com` → 10.0.0.20, a Tailscale name → 100.64/10)
allows the private network for that whole preview. A mixed answer (a public address and 127.0.0.1: what an attacker's DNS can
return) keeps the guard, and so does no answer (nil or empty: unknown host, a transport without a resolver). Steps:

1. **YouTube** (`YouTube.videoId`): GET oEmbed (Accept JSON, ≤ 256 KB) → `title`, `channel` (= `author_name`); thumbnail: GET
   `maxresdefault.jpg`, and if that is not a usable 2xx image (YouTube answers 404 with a placeholder JPEG) `hqdefault.jpg`.
   `imageURL` = the thumbnail stored, else `hqdefault`. When oEmbed gives no title (401 for videos that cannot be embedded, or no
   `title`) or no thumbnail downloads, the watch page `https://www.youtube.com/watch?v=<id>` is loaded (default agent): if it ends
   on a watch host (`YouTube.isWatchPageHost`: youtube.com, www., m.; a consent redirect does not count) and has Open Graph, its
   title fills a missing title and its image candidates not tried yet (≤ `maxImageAttempts`) a missing image. Still no title (a
   removed or private video) → `YouTube.derivedTitle(id)` = `Video de YouTube · <id>` (never the bare URL).
   `declaredImageURL` = `hqdefault`. `kind = .video`, `source = .youtube`.
2. **arXiv** (`ArXiv.paperId`, abs or pdf): load the abs page (step 3 rules) → `title` = `citation_title` ?? page title,
   `summary` = `authorsSummary(citation_author…)` ?? description, `siteName` = og:site_name ?? host, `contentType` =
   `application/pdf` for `/pdf/` URLs else the page's; then GET the PDF and render page 1 (step 4) as the image; no render → icon
   chain. `declaredImageURL` = the PDF URL. Abs page unreadable → the generic chain below. `source = .arxiv`.
3. **Page load** (`load`): GET with Accept HTML (≤ 20 MB) following HTTP redirects (301/302/303/307/308 `Location`, resolved
   against the current URL; ≤ 10, else failure); final status must be 2xx. HTML = Content-Type `text/html` /
   `application/xhtml+xml`, or no Content-Type and a body starting with `<` (after BOM/whitespace). The first `maxBytes` of HTML are
   decoded (charset below) and parsed; a `<meta http-equiv="refresh" content="N; url=…">` pointing elsewhere is followed (≤ 3
   refreshes; any delay). **Bot wall** (`LinkPreviewer.isBotWall`): an `x-amzn-waf-action` header (AWS WAF: IMDb answers 202
   with a JavaScript challenge) → always; else with Open Graph (`og:title`/`og:image`) → never; else HTTP 202 with no title
   (meta or `<title>`/`<h1>`), or the lowercased HTML contains one of `LinkPreviewer.botWallMarkers` (`validatecaptcha`,
   `captcha-delivery.com`, `cf-chl-`, `challenges.cloudflare.com`, `px-captcha`, `_incapsula_resource`, `are you a robot`,
   `robot check`, `verify you are human`, `unusual traffic`, `automated access`, `awswaf`, `challenge.js`, `not a robot`).
   Failure (transport error, timeout, non-2xx, too many redirects) or bot wall → ONE retry of the whole load with the **browser user
   agent**; still nothing → step 6. Every later request of that preview (image, icons) uses the agent that worked.
4. **PDF** (not HTML and Content-Type `application/pdf` or body starting `%PDF-`): `title` = document info Title when it is a
   real title (`PreviewImaging.usablePDFTitle(_:url:)`: not junk such as `untitled`/`document`/`Presentación de PowerPoint`, no
   `Microsoft Word - …` prefix, not a file name like `rfeet.qrk` or `informe final.docx`, and not just the name of the URL's file
   — Title `sample` for `…/sample.pdf`, compared case-insensitively with whitespace collapsed, extension dropped) ?? first line
   of text on page 1 ?? `readableTitle`; page 1 rendered (crop box, rotation applied, longest side 1200 px, white background,
   JPEG 0.85); no render → `/favicon.ico`. `siteName` = host, `contentType = application/pdf`, `source = .pdf`. **Bodies cut at
   20 MB (`maxPageBytes`) are not parsed** (a PDF needs its cross-reference table, at the end): such a PDF gets the file title
   (`URLTools.fileTitle`) and the icon chain. This is a documented limit, not a partial parse.
   **Time**: the PDF is read off the cooperative pool (`LinkPreviewer.readPDF`): text first (`pdf(data, render: false)`), then the
   render (`renderFirstPage`), each bounded by `max(time left in the session, minPDFTime 3 s)`; a step past its time is abandoned
   (the preview goes on without it: no first line → readable title; no render → icon chain). CoreGraphics cannot be cancelled, so
   an abandoned render finishes in the background, but the operator budget below keeps renders short.
   **Decoding budget** (`PDFBudget`, decompression bombs): a small PDF can hold streams that inflate to gigabytes, and
   CoreGraphics decodes whole streams (no cap; drawing a page decodes the ToUnicode CMap of every font it uses). So streams are
   judged BEFORE anything decodes them, by their worst case: `/Length` × the maximum expansion of each filter
   (`PDFBudget.expansion`: Flate 1032, LZW 4096, RunLength 64, ASCII85 4, ASCIIHex/Crypt 1; other filters → unknown, which
   fails every check; a `/Length` that is not an integer → unknown; `worstCase(length:filters:)` saturates at `Int.max`).
   - Text (first line): page 1's own `/Contents` worst case ≤ `maxContentBytes` (256 MB), else no text is read; a font's
     ToUnicode CMap is used only when its worst case ≤ `maxToUnicodeBytes` (32 MB) and the document has used less than
     `maxCMapTotalBytes` (8 MB) of CMap text; only the first `maxCMapTextBytes` (2 MB) of a CMap are parsed. A composite font
     without a usable CMap is undecodable (no text from it). **CMap entries**: one `bfrange` line can stand for 65 536 (or, with
     4-byte codes, billions of) codes, so a CMap creates at most `maxCMapEntries` (65 536) entries and a document
     `maxCMapTotalEntries` (262 144): a `bfchar`/`bfrange` that would pass the budget stops the parse (a range is taken whole or
     not at all; the entries before it stay) and page 1 is then not rendered (`renderable == false`: a CMap cut at its budget is
     hostile, and some renderers — PDFBox, the JVM test backend — expand it whole; only fonts read before the first line is
     known are parsed, so a hostile CMap of a later font is not seen). **Code width**: a simple font (Type1, TrueType, Type3, MMType1) always reads one-byte
     codes, whatever its ToUnicode codespace says (Adobe PDF Library writes `<0000> <FFFF>` for them); only composite (Type0)
     fonts take the width from `codespacerange`.
   - Render: additionally, a walk over page 1's (inherited) resources (`PDFBudget.pageFits(page) -> (text, render)`): fonts
     (ToUnicode and Encoding streams each ≤ 32 MB, font files summed ≤ `maxFontBytes` 512 MB, Type3 CharProcs as content),
     XObjects (forms' content summed with the page's ≤ 256 MB and their resources walked; images' W × H, plus soft masks,
     summed ≤ `maxImagePixels` 64 M), patterns (as forms); depth ≤ `maxResourceDepth` 8, ≤ `maxResourceVisits` 4096 objects
     (each stream counted once). Anything past it → no render (title / first line still used; the icon chain instead).
   - **Render work** (`maxRenderOperators` 50 000): while reading the text, page 1's content operators that draw or build paths
     (`PDFBudget.renderOperators`: `m l c v y h re S s f F f* B B* b b* n W W* Tj TJ ' " sh Do`) are counted, a Form XObject's
     operators each time it is drawn (memoized per form, nested forms included up to `maxResourceDepth`, a form drawing itself →
     over). More → `PDFInfo.renderable == false`, no render: a 24 KB PDF of full-page strokes otherwise took minutes of CPU.
     Real documents draw a few thousand (an arXiv first page ~75, the IPCC summary ~2 400).
   Kotlin (own parser): every filter stage is also capped while decoding (32 MB, a CMap keeps a 2 MB prefix; a predictor row size
   that cannot fit is refused), and the content stream text is read from at most its first 16 MB. Kotlin counts render operators
   within that same 16 MB / 2 M tokens (content past it counts as over the budget) and treats a form whose stream it cannot decode
   as over; Swift (CoreGraphics) counts the whole stream. Both agree on every conformance fixture. Not checked: shadings and
   ExtGState soft masks. Pinned by `conformance/http/budget` (s18), `conformance/http/round7` (s19: CMap entries, render operators, Adobe
   one-byte CMaps, image bombs, mixed DNS answers) and the `pdf.worstCase` / `pdf.usableTitleForURL` / `pdf.text` pure functions.
5. **HTML** (`source = .html`) — `HTMLMetadata.parse(html:baseURL: finalURL)`:
   - `title`: og:title → twitter:title → `<title>` (first one outside `<svg>`; its raw text) → first non-empty `<h1>` text
     (never one inside `<noscript>`: "JavaScript is disabled") → `readableTitle`. ≤ 300 chars. A title that only names the site
     (`LinkPreviewer.isSiteNameOnly`: equal, case-insensitively, to the host without `www.`, its second-level label or
     og:site_name — Reddit's `<title>Reddit</title>`, og:title = og:site_name) loses to `readableTitle` when that has words
     from the path (`Programming · reddit.com`); on a home page it stays (`LinkPreviewer.pageTitle`).
   - `summary`: og:description → description → twitter:description. ≤ 1000 chars. Dropped (nil) when, cleaned, it equals the
     cleaned title source (og:title → twitter:title → `<title>`): Amazon repeats the title as description.
   - `siteName`: og:site_name → host of the final URL. `contentType`: page mime.
   - image candidates: og:image → og:image:url → og:image:secure_url → twitter:image → twitter:image:src → `<link rel="image_src">`
     → first `<img>` inside `<article>`/`<main>` (src, or data-src when src is empty/`data:`; not `data:`, not `.svg`; a declared
     numeric width < 200 or height < 100 disqualifies), each resolved against the final URL and deduplicated
     (`HTMLMetadata.imageURLs`; `imageURL` = the first). Up to `maxImageAttempts` (3) are tried in order until one downloads
     (Accept image, ≤ 5 MB, redirects, 2xx) as a raster image (not SVG) whose size reads; longer side > 1200 px → downscaled
     (below). `imageURL` is set ONLY when an image was stored; `declaredImageURL` = the first candidate either way.
   - no image → **icon chain**: `apple-touch-icon` / `apple-touch-icon-precomposed` links by declared size (largest of `sizes`,
     `any`/none = 0) descending, then `rel~=icon` links (not `type` svg, not `.svg`) by size, then `<origin>/favicon.ico`;
     deduplicated; the first of at most 4 that downloads as an image (ICO included) becomes `icon`.
   Meta keys come from `property` / `name` / `itemprop` (lowercased, first occurrence wins); values entity-decoded, whitespace
   collapsed (U+0009–000D, space, U+0085, NBSP, U+1680, U+2000–200A, U+2028/2029, U+202F, U+205F, U+3000), longer than the limit
   (in Unicode scalars) → the first limit−1 scalars, trailing whitespace removed, plus `…`; empty → nil.
   The scanner skips comments, `<!…>`, `<?…>`, `<script>`/`<style>` contents; `<title>`/`<textarea>` contents are raw text.
6. **Other files** (`source = .file`): `title` = `URLTools.fileTitle` of the final URL, `contentType` = mime (header, else sniffed); a
   raster image ≤ 5 MB is its own preview (`imageURL` = final URL); anything else → `/favicon.ico` icon.
7. **Derived** (`source = .derived`, nothing readable): `title = readableTitle(url)`, `siteName = host`, icon `/favicon.ico` (browser
   agent). `didFetch == false`.

Charset (`HTMLCharset.detect(data, headerCharset:)`): BOM (UTF-8/UTF-16LE/BE) → Content-Type `charset` → `<meta charset>` /
`<meta http-equiv=content-type>` in the first 4096 bytes (read as Latin-1) → UTF-8 when the bytes are valid UTF-8 (an incomplete
sequence at the very end allowed) → windows-1252. Labels (`HTMLCharset.canonical`): utf-8/utf8; utf-16/utf-16le → utf-16le; utf-16be;
latin1/iso-8859-1/us-ascii/ascii/windows-1252 → windows-1252; iso-8859-15; iso-8859-2; windows-1250; windows-1251; koi8-r;
shift_jis/sjis/windows-31j → shift_jis (CP932); euc-jp; iso-2022-jp; gb2312/gbk/gb18030 → gb18030; big5; euc-kr; unknown → ignored.
A `<meta>` declaring UTF-16 means UTF-8 (HTML rule). Entities: the named table of `HTMLText.namedEntities` (case-sensitive),
`&#N;`/`&#xN;` with 128–159 mapped as windows-1252; `&#0;`, surrogates and values > 0x10FFFF stay literal; `;` required.

Requests: `User-Agent` = `LinkPreviewer.userAgent` (`Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like
Gecko) Lienzo/<version>`) or `browserUserAgent` (Safari 18), `Accept` (`acceptHTML` / `acceptImage` / `acceptJSON`),
`Accept-Language: es-ES,es;q=0.9,en;q=0.8`. Limits: `maxPageBytes` 20 MB, `maxImageBytes` 5 MB, `maxJSONBytes` 256 KB,
`maxRedirects` 10, `maxRefreshes` 3, `maxIconAttempts` 4, `maxImageAttempts` 3, 8 s per request, 20 s per preview. No cookies,
no cache.

Images (`PreviewImaging`): `fittedSize(width:height:)` = nil when the longer side ≤ 1200, else scaled so it is 1200 (other side
rounded half-up, ≥ 1); `downscale` re-encodes with ImageIO (JPEG 0.85, PNG when the image has alpha). **Decode budget**
(`maxSourcePixels` = 2^26 = 64 M, `fitsDecodeBudget(width:height:)`): an image (og:image, a direct link, a thumbnail) declaring more
pixels than that is never decoded (a 17 KB one-bit PNG can declare 144 M pixels and a 2.4 MB one 19.6 G): no preview image (the
next candidate, then the icon chain). ICO files are recognised
(`AssetInspector`: `00 00 01 00`, count > 0, directory in range → `image/x-icon`, size of the largest entry). Re-encoded bytes differ
between platforms (`PreviewImage.reencoded == true`): conformance pins their mime and pixel size only.

`LinkPreview { url (normalized), finalURL?, kind (.link/.video), source, title?, summary?, siteName?, imageURL?,
declaredImageURL?, contentType?, channel?, videoId?, image: PreviewImage?, icon: PreviewImage?; didFetch; metadata }`
(`declaredImageURL`: the first image the page or video declares, stored or not; `image == nil` with it set = the download failed),
`PreviewImage { data, mime, width, height, sourceURL, originalName?, reencoded }`.

### Transports (testing)
`protocol HTTPTransport: Sendable { func send(_ HTTPRequest) async throws -> HTTPResponse; func resolveHost(_ host: String,
timeout: TimeInterval) async -> [[UInt8]]? }` — ONE request, redirects NOT followed (the previewer follows them).
`resolveHost` (default: nil) = the addresses (4 or 16 bytes) a host resolves to, used once per preview for the user's own host
(private network above); `URLSessionTransport` uses `getaddrinfo` bounded by `timeout`, Kotlin `OkHttpTransport`
runs its resolver (`InetAddress.getAllByName` by default) on a daemon thread. `HTTPRequest { url, userAgent: UserAgentKind (.default/.browser), accept, maxBytes, timeout,
allowPrivateNetwork = true; headers }`, `HTTPResponse { status, headers (lowercased names), body, truncated; header(_:), mimeType,
charset }`, `HTTPTransportError(message, kind: .other|.unreachable|.timeout|.blocked)`: `.unreachable` = no connection could be
made (DNS failure, refused, no route, connect timeout), `.timeout` = connected but no complete answer in time, `.blocked` = a
private address the request may not reach.
- `URLSessionTransport` — ephemeral session, no cookies/cache, body streamed and cut at `maxBytes` (`truncated`); the whole
  request bounded by `timeout`. Asks for `Accept-Encoding: identity`; a compressed answer is read only when it is
  gzip/x-gzip/deflate with a `Content-Length` ≤ `maxBytes / 1032` (it cannot inflate past `maxBytes`), any other is refused (no
  decompression bomb). With `allowPrivateNetwork == false`: private literals refused, the host resolved first (any private
  address → `.blocked`, no address → `.unreachable`), and the address actually connected to checked again (DNS rebinding).
  When the system's proxy settings route the URL through a proxy (`CFNetworkCopyProxiesForURL` names an HTTP/HTTPS/SOCKS
  proxy or a PAC file; ClashX, Surge, Proxyman, a corporate 10.x proxy), the lookup and the post-connect check are skipped:
  the address connected to is the proxy's and the proxy resolves the origin (as OkHttp does for proxied calls on Android);
  private literals are still refused. `URLSessionTaskMetrics.isProxyConnection` stays false for plain-HTTP proxying, so it
  cannot be the test. (Tests: `URLSessionTransport(httpProxyHost:port:)`, internal.)
  Kotlin: `OkHttpTransport(resolver = InetAddress::getAllByName)` (OkHttp, the same version Coil brings into the app), same
  rules (OkHttp's call timeout = the whole budget, connect timeout = what is left; failures before a connection is acquired are
  `.unreachable`). Its DNS-rebinding guard pins instead of re-checking: the call's `Dns` answers the host with the addresses
  that were checked and never resolves it again, so it can only connect to a vetted address.
- `FixtureTransport(directory:)` — replays `<dir>/exchanges.json`:
  `{"description"?, "hosts"?: {"name": ["address", …]}, "exchanges":[{"url", "ua"?: "default"|"browser", "status"?, "headers"?:
  {lowercase: value}, "body"?: "<file>", "error"?: "<message>", "errorKind"?: "unreachable"|"timeout"|"blocked"}]}`; a request
  takes the first exchange with the same URL and (when given) the same agent; none → error; `error` → error; body cut at
  `maxBytes`. `hosts` answers `resolveHost` (names lowercased; others → nil). `requests` lists what was asked. Fixtures live in
  `conformance/http/<case>/`.
- `RecordingTransport(base:directory:)` — sends and appends each exchange to that layout (bodies `NNN.<ext>`, only
  `content-type`/`location` kept). `LIENZO_HTTP_RECORD=<dir> lienzo add link …` records a case.

### Writing previews: create → fill as ONE undo step
```swift
// 1. The gesture: the card appears at once (placeholder: url, siteName = host; YouTube → video card).
let r = try store.write(actor: Actor.user, intent: "Pegar enlace") { try $0.addLink(to: board, url: url) }
// 2. Off the main thread: resolve and write into the SAME batch (⌘Z removes card + preview together).
let out = try await store.fillLinkPreview(itemId: r.value.id, actor: Actor.user, continuing: r.batch?.id,
                                          using: LinkPreviewer())
```
- `store.write(actor:intent:continuing: batchId)` appends to an existing batch (its actor/intent stay; `pending` when this write
  needs confirmation). Batch undone/discarded (or an undo batch) → `conflict`. An unknown id starts a batch with that id.
  Undo of a batch collapses per entity, so create + fill undo as one step.
- `store.fillLinkPreview(itemId:actor:continuing:intent:mode: .fill|.refresh, using:) async throws -> LinkPreviewOutcome` —
  resolves (network outside any write), stores image/icon (`importPreviewAssets`, sha256 dedupe), re-reads the card and writes.
  Never throws for network problems. `LinkPreviewOutcome { item?, preview?, batch?, changeCount, skipped?; changed }`, `skipped` ∈
  `disabled`, `not_a_link`, `deleted`, `url_changed` (the card's URL changed meanwhile), `batch_undone` (continuing an undone batch:
  nothing written), `unchanged`. **Deleted while loading**: in `.fill` mode continuing a batch (the card's creation), a card
  deleted meanwhile (its board alive) still gets the preview, written into the deleted card inside that batch, so undoing the
  delete brings the card back complete (a late preview fill) and undoing the creation still removes it; the outcome is
  `item == nil`, `skipped == "deleted"`, `changeCount` = the write. Without `continuing` (or in `.refresh`), a deleted card is
  skipped (`deleted`) without fetching anything. **Redo**: when the `continuing` batch was undone but the card was brought back since (its undo
  undone), the preview joins the batch that revived it (`revivalBatch`), so undoing that batch again removes card and preview
  together instead of leaving a placeholder forever.
- `store.fillLinkPreviews(itemIds:…, maxConcurrent: 4, onWrite: ((index, outcome) -> Void)? = nil)` — several cards, at most
  `maxConcurrent` previews at a time (`onWrite` is called after each card's write, on the calling task); each preview
  is WRITTEN AS SOON AS IT RESOLVES (one write per card, in completion order), so a slow host never keeps the other cards of a
  paste as placeholders. With `continuing` all join that batch; without it, the first write's new batch is continued by the
  others (still one undo step). Outcomes in input order; deleted cards → `deleted` (never `not_a_link`). The first database
  error is rethrown after the running previews finish (cards already written stay written).
- `store.writeLinkPreview(itemId:preview:actor:continuing:intent:mode:)` — write an already resolved preview.
- `Writer.applyLinkPreview(_ itemId, _ preview, assets: LinkPreviewAssets, mode:) -> Item` (inside a write; `invalid` when the card
  is not a link/video or its URL is not the preview's).
- **`.fill`** (after creation): sets only empty fields, plus placeholders (`siteName` = host, a video's `hqdefault` thumbnail).
  A title given at creation is kept. **`.refresh`** ("Actualizar vista previa", `lienzo refresh`, MCP `refresh_link`): a fetched
  preview replaces every preview field (cleared when the page no longer has it; title only when there is a new one and the card's
  title was not typed by hand — `titleEdited`, set by `editItem`; clear the title to let the page's back); a derived
  preview (offline) behaves like `.fill`, so a refresh never loses data. When only the image failed (the page still declares one:
  `declaredImageURL` set, `image` nil), the stored image, `imageURL` and icon are kept; a page that no longer declares an image
  clears them.
- A link whose preview is a YouTube video becomes a `video` card (width 260 → 320; summary/siteName/icon/contentType cleared).
- If the user edits the card (move…) before the fill lands, the fill still joins the creation batch; undoing the creation later
  undoes both. Undo treats such a **late preview fill** (a change of only preview fields, recorded into a batch after another
  batch had changed the card) as part of the card's state, not as later work: undoing the move restores the position and keeps the
  preview (no conflict), and undoing the creation compares against the state it left plus the preview. A real later edit (title,
  text…) still reports a conflict. Pinned by `conformance/scenarios/s16_review_round5.json` (and s18 for deleted cards and
  multi-card fills). Known gap: a title the user typed while the preview loaded wins over the preview's (`.fill` keeps it), so
  undoing that edit leaves the card without a title (apps show the URL); "Actualizar vista previa" fetches it again.
- Network inside `write` is never done; `Plan` apply in the CLI/MCP writes the cards, then fills created link/video cards
  continuing the plan's batch (`--no-fetch` skips it). The same for cards RE-POINTED by the write: `lienzo edit --url`, an `edit`
  op with `url`, MCP `update_items` with `url` — `editItem` clears the old page's preview and the new page's is fetched into the
  same batch (one undo restores the old card); `edit --no-fetch` / `lienzo mcp --no-fetch` / `LIENZO_NO_NETWORK` leave the
  cleared placeholder.

### Other metadata helpers
- `struct LinkMetadata { url, title?, summary?, imageURL?, siteName?, videoId?, channel?, contentType? }`;
  `LinkMetadata.parse(html:, baseURL:)` (HTMLMetadata chains; siteName falls back to the host), `LinkMetadata.decodeEntities(_:)`.
- `HTMLMetadata.parse(html:baseURL:)` → `{ title, summary, siteName, imageURL, iconURLs, refreshURL, declaredCharset, citationTitle,
  citationAuthors, hasOpenGraph }`; `HTMLText.collapse/clean/decodeEntities`; `HTMLCharset.detect/decode/canonical/charsetParameter`.

---

## 16. Geometry (shared with the app)

- `struct Rect { x, y, w, h, maxX, maxY, inset(by:) (grows), intersects(_:) (strict), union(_:), static boundingBox(_:) }`
- `Geometry.nearGap` 60, `gridGap` 40, `padding` 30, `minRowWidth` 1400, `columnHeader` 44, `columnSpacing` 8, `columnInset` 12.
- `Geometry.frames(of: [Item]) -> [String: Rect]` — estimated frames of top-level cards (cards in a live column excluded; columns sized by children).
- `Geometry.columnHeight(_ column:, children:)` = `h` or `max(120, 44 + Σ(childHeight+8) + 12)`, with
  `Geometry.childHeight(_:in:)` = image `h × innerWidth / w` (aspect kept at the column's inner width `columnInnerWidth` = w − 24), else `estimatedHeight`.
- `Geometry.columnChildPositions(column:, children:) -> [(id, x, y)]`.
- `Geometry.findSlot(w:, h:, occupied: [Rect], near: Rect? = nil, direction: .right) -> (x, y)` — the placement algorithm (§7).
  The grid scan is bounded (≤ 2 000 columns, ≤ 20 000 cells; then it places below the content), so absurd legacy coordinates never trap or hang.
- `Geometry.maxCoordinate` (1e7), `maxSize` (1e6), `maxIntegerField` (1e9, JSON `z`/`index`/MCP integers),
  `validateCoordinate(_:_:)`, `validateSize(_:_:)` (throw `invalid`).

---

## 17. Storage schema (v4) — for reference only (use the API)

`boards(id, title, parent_id, permission, created_at, updated_at, updated_by, version, deleted, folder_id)`,
`folders(id, title, parent_id, created_at, updated_at, updated_by, version, deleted)` (v4),
`items(id, board_id, kind, x, y, w, h, z, color, parent_item_id, sort_index REAL, content JSON, created_at, updated_at, updated_by, version, deleted)`,
`connections(id, board_id, from_id, to_id, label, color, style, …common, shape, points JSON)`,
`assets(id, mime, size, original_name, width, height, created_at)`,
`batches(id, actor, intent, status, created_at, undo_of)`,
`changes(seq PK AUTOINCREMENT, batch_id, board_id, entity, entity_id, op, actor, "before" JSON, "after" JSON, at)`,
`links(source_board_id, source_item_id, target_board_id, target_item_id, kind)`,
`items_fts` (FTS5: item_id, board_id, kind, title, body), `boards_fts` (FTS5: board_id, title).
Timestamps are unix seconds (REAL). Durability: WAL; a killed process never loses committed transactions.

---

## 18. Mapping cheat sheet (CLI / MCP → core)

| Command / tool | Core |
| --- | --- |
| `boards`, `list_boards` | `boardList()` |
| `board new`, `add board`, `create_board` | `w.createBoard(title:parentId:placement:)` (`resolveParent` for `--parent`) |
| `board rename` / `permission` / `rm` | `w.renameBoard`, `w.setPermission`, `w.deleteBoard` |
| `show`, `read_board` | `renderMarkdown(boardId:depth:)` (md) / `snapshot(of:)` or `exportArchive(…, includeAssetData:false)` (json); `/` → root boards |
| `add note/link/image/column`, `add_items` | `w.addItem` / helpers (`importAsset` for images) — or a `Plan` of `add` ops; links then `fillLinkPreviews(…, continuing: batch)` unless `--no-fetch` |
| `refresh`, `refresh_link` | `fillLinkPreview(itemId:, mode: .refresh)` (`network` error when disabled) |
| `edit`, `update_items` | `w.editItem(id, ItemPatch)`; `column` → `w.moveItems(.intoColumn)`; a new link/video `url` → `fillLinkPreviews(…, continuing: batch)` unless `--no-fetch` |
| `move` | `w.moveItems(ids, to: MoveTarget)` |
| `connect` / `disconnect` / `rm`, `delete` | `w.connect`, `w.disconnect`, `w.delete(ids, withBoards:)` |
| `link`, `link_board` | `w.addRef(to:targetBoardId:targetItemId:)` (target via `resolve`) |
| `mv`, `move_board` | `w.moveBoard(id, to: .board(p) / .root / .folder(resolveFolder(f)))` |
| `folders`, `list_folders` | `store.folderList()` |
| `folder new/rename/mv/rm`, `create_folder` / `rename_folder` / `move_folder` / `delete_folder` | `w.createFolder` / `renameFolder` / `moveFolder` / `deleteFolder` |
| `tree`, `get_tree` | `tree(from:depth:)` |
| `ls`, `list_items` | `list(board:)`; `/` → root boards (`boardList()` depth 0) |
| `cat`, `get_item` | `detail(of:)` |
| `neighbors` / `backlinks` / `path`, `find_path` | `neighbors(of:depth:direction:)` / `backlinks(to:)` / `shortestPath(from:to:)` |
| `layout`, `auto_layout` | `w.autoLayout(board:mode:itemIds:)` |
| `apply`, `apply_plan` | `Plan.parse` → `store.apply` → `fillLinkPreviews` of created links (same batch) |
| `import x.md` | `w.importMarkdown(text, boardId:, title:, parentId:, mode:)` |
| `import x.lienzo` | `LienzoArchive.decode` → `w.importArchive(_, parentId:, linkFrom:)` |
| `export` | `export(boardId:format:withChildren:)` |
| `search` | `search(_:boardId:kind:limit:)` |
| `activity`, `recent_activity` | `activity(boardId:since:limit:)` / `changes(since:boardId:limit:)` |
| `undo`, `undo_batch` | `w.undoBatch(resolveBatch(ref).id)` |
| `batches` | `batches(status:actor:boardId:limit:)` |
| `accept` / `discard` | `w.acceptBatch` (user only — deviation from the spec's plain `accept <batchId>`: agents get `readonly`) / `w.discardBatch` |
| `watch` | `ChangeObserver` |
| `open` | `DeepLink.board/item` from `resolve` |
| MCP `resources/list` / `read` | `boardList()` → `lienzo://board/<id>`; `renderMarkdown` |
