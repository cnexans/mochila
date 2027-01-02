# LibretaCore API

`LibretaCore` is the Swift core shared by the macOS app, the iPad app and the `libreta` CLI. `android/core` is its
Kotlin port: same names (Kotlin conventions), same behavior, pinned by `conformance/` (see conformance/README.md).
Allowed frameworks: Foundation, SQLite3, CoreGraphics, ImageIO, CryptoKit, JavaScriptCore.

The core has two halves:

- **Storage** (this document's first part, implemented): model, SQLite library, undo log, assets, search, trash,
  `.libreta` exchange.
- **Ink / Render / Paper / Covers / Math / PDF** (second part): drawing, typesetting and PDF, with the signatures the
  apps and the storage half use (owners may extend them, never break them).

Conventions: every error thrown by the core is a `LibretaError` (Spanish `message`, optional `hint`); coordinates are
PDF points of the page, origin top-left, y down; timestamps are Int64 ms UTC; ids are 16 characters of
`abcdefghijkmnpqrstuvwxyz23456789` (assets: lowercase sha256 hex).

---

## Core

### Errors — `Core/Errors.swift`

```swift
enum LibretaErrorCode: String { notFound = "not_found", invalid, io, database, conflict }   // .exitCode: 3, 4, 5, 1, 6
struct LibretaError: Error { code; message: String; hint: String?; jsonObject  /* {"error":{code,message,hint?}} */
                             static func wrap(_ error: Error) -> LibretaError; static func notFound(_ what:, _ ref:) }
```

`conflict` means "nothing done" (nothing to undo/redo). The CLI maps codes to exit statuses (usage errors are 2).

### JSON — `Core/JSONValue.swift`, `Core/CanonicalJSON.swift`

- `JSONValue` (`null/bool/number(Double)/string/array/object`): accessors `stringValue`, `doubleValue`, `intValue`,
  `int64Value`, `boolValue`, `arrayValue`, `objectValue`, `isNull`, `subscript(key)`; `.int(_)`, `.int64(_)`;
  `JSONValue.parse(Data|String)`.
- `JSONParser.parse(_:)` — strict RFC 8259: no BOM, no trailing content, no duplicate keys, no lone surrogates,
  numbers must be finite, depth ≤ 512. Keys that are canonically equivalent (NFC-equal, e.g. «é» precomposed and
  decomposed) are duplicates; strings are kept exactly as written (a leading U+FEFF inside a string stays). Errors: `JSON no válido: <qué> (byte N)` (N = UTF-8 byte offset).
- `CanonicalJSON.data/string(_:)` — the byte-exact writer used for every `*_json` column, the operation log and
  `.libreta`: compact; keys sorted by UTF-16 code units; strings escape only `"`, `\` and U+0000–U+001F (`\b \f \n \r
  \t`, others `\u00xx` lowercase); numbers: `-0` → `0`, integral |v| < 1e21 as integers, otherwise the shortest
  round-tripping digits (closest on ties) laid out like ECMAScript `Number.prototype.toString`.
  `CanonicalJSON.number(_:)`, `digits(_:)`, `sortedKeys(_:)`.

### Ids, clock, sort keys, version

- `IDGenerator.make()`, `make(using:)`, `isID(_:)`, `isAssetID(_:)`.
- `LibretaClock { now: () -> Int64 }`: `.system`, `.stepping(from:step:)`; `millisecondsPerDay`.
- `SortKey.between(a, b)` / `between(a, b, count:)` / `isValid(_:)` — base-62 fractional indexing (the CC0
  `fractional-indexing` algorithm): `between(nil, nil) = "a0"`, after `a0` → `a1`, before `a0` → `Zz`, between `a0`
  and `a1` → `a0V`. Keys compare as bytes. Invalid or unordered input throws `invalid`. Keys are at most
  `SortKey.maxLength` (4096) characters: longer ones are invalid (`.libreta` import refuses them), and a key that
  would grow past it throws `invalid` «Clave de orden demasiado larga (máximo 4096 caracteres)». The midpoint is
  iterative and linear in the keys' length (review round 5: hostile 200 KB keys hung or overflowed the stack).
- `LibretaVersion.current` ("0.2.0"), `.schema` (migrations count), `.exchange` (`.libreta` version, 1).

## Geometry and graphics — `Geometry/`

`Point`, `Size`, `Rect {x, y, w, h; minX…maxY; json; bounding(_:); union; intersects; contains; insetBy; outsetBy;
extentStable}`, `AffineTransform {identity, translation, scale, rotation, concatenating, apply, scaleFactor}`,
`RGBAColor (init?(hex: "#RRGGBB" | "#RRGGBBAA"); hex → "#RRGGBBAA" uppercase; hexRGB)`, `PathCommand`, `FillRule`,
`VectorPath (polygon(_:), controlBounds)`, `BlendMode (normal, multiply)`, `GrainTexture {seed, scale, strength}`,
`Paint {color, opacity, blend, grain}`, `LineStyle {color, width, dash}`. These are the vocabulary of display lists.

## Model — `Model/`

- `PaperSpec {template, color, size, orientation, margin, width, height}` — `PaperTemplate` (blank, ruled-narrow,
  ruled-medium, ruled-wide, grid-5, grid-10, dots, cornell, staff, isometric, flashcards, columns-2, columns-3,
  legal-pad, calligraphy, guitar-tab; `isSecondGeneration` for the last six), `PaperGroup` (essentials, writing, music: the
  pickers' sections, `displayName` and `templates`), `PaperColor` (white, organic, yellow,
  black), `PaperSize` (a4, letter, a5, legal, custom), `PaperOrientation`. `.default` = ruled-medium / organic / A4
  portrait / no margin. Standard sizes fix width/height (landscape swaps); custom keeps them (orientation derived).
  `init(json:)` validates (`papel: …` errors), `json`, `with(...)`, `pageSize`.
- `CoverSpec {design, color "#RRGGBB", showTitle, imageAssetId?}` — `CoverDesign` (classic-green, classic-blue,
  classic-red, classic-mustard, classic-gray, classic-pink, linen, kraft, leather, geometric, waves, dots, stripes,
  terrazzo, gingham, gradient, photo, none); `photo` requires `imageAssetId`, other designs drop it.
  `.default` = classic-green `#2F4A3A`.
- `PageBackground`: `.none` / `.pdf(assetId:pageIndex:)` / `.image(assetId:)`; `json` (`null` or `{kind,…}`).
- `ElementContent`: `.stroke(StrokeStyle, blob: Data)` / `.text(TextData)` / `.image(ImageData)`; `kind`, `dataJSON`,
  `strokeBlob`, `strokePoints()`, `assetId`, `static stroke(_:points:)` (encodes), `init(kind:data:strokeBlob:)`
  (validates), `bounds()` (strokes: point bounds grown by `StrokeBounds.inflation = 1.5 × width`; text: frame; image:
  the rotated frame's axis-aligned bounds; always `extentStable`).
- `StrokeStyle {tool: InkTool (ballpoint, fountain, pencil, marker, highlighter), color "#RRGGBBAA", width
  0.05…500, shape?: StrokeShape {kind, params}, grain?: UInt64}`. `grain` (stored as `"grain"`, 16 lowercase hex
  digits) is the pencil grain seed of a stroke that is a copy with a new id; nil → the id's seed.
  `ElementContent.keepingGrain(of: id)` gives a pencil stroke without one the seed of element `id` (used by eraser
  pieces, `Lasso.duplicate`, `pasteboardData`, copied pages and imported notebooks).
- `TextData {frame, markdown, mode (markdown|plain), font (system|serif|mono|hand), size 1…1000, color, align
  (left|center|right|justify), math: [MathCache {tex, display, svg, width, height, depth}]}`; `searchText`.
  Defaults: size 14, color `#1C1C1EFF`, align left.
- `ImageData {frame, rotation (degrees), crop? (image px), assetId}`; `bounds`.
- `Folder`, `Notebook`, `Page`, `Element`, `Asset` (row structs with `json`), `NotebookSummary {notebook, pageCount,
  firstPage}`, `NotebookSort` (modified, created, name, manual), `NotebookFilter` (all, folder(id?), favorites,
  recent(limit:), trash), `Base64Text.isCanonical`, `Limits` (maxCoordinate 1e6, maxTitleLength 200 code points,
  maxTextBytes 1 MB, maxMathSVGBytes 2 MB, maxFormulasPerText 500, maxMathBytesPerText 8 MB, strokeWidthRange,
  textSizeRange). A text element with more `math` entries or SVG bytes than those is `invalid`.

### Stroke blob (LBS1) — `Model/StrokeBlob.swift`

`StrokePoint {x, y, pressure: Double? (0…1, nil = mouse/finger), tilt (0…90°), azimuth (0…360°), time (ms from
the first point)}`. `StrokeBlob.encode(_:)`, `decode(_:) -> (points, pressureAbsent)`, `quantized(_:)`,
`roundHalfAway(_:)`.

Bytes: `"LBS1"`, u32 LE point count, u8 flags (bit 0 = pressure absent; other bits must be 0), then per point:
zig-zag LEB128 varints of Δx, Δy in 1/20 pt (first point relative to 0,0; coordinates rounded half away from zero to
the grid), u8 pressure (round(p × 255), 128 when absent), u8 tilt (round(t / 90 × 255)), u8 azimuth
(round(a / 360 × 256) mod 256), unsigned LEB128 Δt in ms (times rounded half away from zero, made non-decreasing).
Inputs are clamped to their ranges; |coordinate| > 1e6, non-finite values or > 100 000 points throw. Decoding
rejects bad magic, unknown flags, truncated data, overlong varints and trailing bytes (`Trazo dañado: …`).

### Text — `Text/MarkdownPlain.swift`

`MarkdownPlain.plainText(_:)`: the plain text indexed for search — block markers (headings, quotes, lists, task boxes,
tables, rules, fences) and inline markers (emphasis, code, links → their text, images → alt text, autolinks)
removed, backslash escapes of ASCII punctuation resolved, `$…$`/`$$…$$` delimiters removed with the TeX kept verbatim,
whitespace collapsed per line, at most one blank line in a row. Linear in the input whatever it holds: links and
images nest at most 32 deep (`maxLinkDepth`; deeper brackets stay literal), and formulas are protected and restored
by single scans (text already containing the private-use placeholder characters is kept as is).

## Library — `Storage/`, `Library/`

### Location and store

- `LibraryLocation.resolve(environment:)` — `$LIBRETA_HOME`, else `~/Library/Application Support/Libreta`
  (Android: `filesDir/libreta`); `resolve(home:)`; `databaseURL` (`libreta.sqlite`), `assetsURL`, `assetURL(id)`
  (`assets/<first 2 hex>/<sha256>`), `temporaryURL` (`tmp/`, for streamed imports and exports; entries older than a
  day are removed by `collectGarbage`), `makeTemporaryDirectory(prefix:)`, `ensureExists()`.
- `LibretaStore(location:clock:)` / `LibretaStore(home:clock:)` — opens (creating and migrating) the library.
  SQLite WAL, `synchronous=FULL`, `fullfsync` and `checkpoint_fullfsync` (Apple), `foreign_keys=ON`, `busy_timeout`; one connection per store, calls serialized by a
  lock (use one store per process; several processes may share a library). A newer schema than the code knows is
  refused (`invalid`).
- `write { … }` — one `BEGIN IMMEDIATE` transaction (nested calls join it; a thrown error rolls everything back).
  Every notebook whose pages/elements changed gets `updated_at` bumped once at commit. `read { … }`.
- Maintenance: `integrityCheck()`, `foreignKeyCheck()`, `dataVersion()` (changes when another connection commits:
  poll it to reload), `schemaVersion`.

Schema v1 (exact SQL in `conformance/schema.json`): `folders`, `notebooks`, `pages`, `elements` (with
`min_x, min_y, max_x, max_y` bounds), `assets`, `operations` (undo log), `search_docs` + `search_fts` (FTS5,
`unicode61 remove_diacritics 2`, external content kept in sync by triggers).

### Folders and notebooks — `Store+Library.swift`

`folder`, `requireFolder`, `folders(parentId:)` (live, manual order), `allFolders`, `createFolder(title:parentId:)`,
`renameFolder`, `moveFolder(_:to:)` (refuses cycles: `No se puede mover una carpeta dentro de sí misma`).
`notebook`, `requireNotebook`, `notebooks(_ filter:, sort:) -> [NotebookSummary]`, `createNotebook(title:folderId:
cover:paper:)` (with its first page), `renameNotebook`, `setCover`, `setDefaultPaper` (new pages use it),
`setFavorite`, `moveNotebook(_:to:)`, `markOpened(_:pageId:)` (recent list + last page), `duplicateNotebook` (deep
copy, title + " (copia)", right after the original).

Titles are sanitized (`Titles.sanitize`: control and space runs → one space, trimmed, cut at 200 code points);
an empty title is `invalid` on rename and `Sin título` on creation. Sorts (ties broken deterministically):
modified = `updated_at` desc, `created_at` desc, id; created = `created_at` desc, id; name = `Titles.collationKey`
(NFD, marks removed, lowercased, final sigma ς as σ) by UTF-16, then the exact title by UTF-16 code units (NFC and
NFD spellings are distinct), `created_at`, id; manual = `sort_key`, id.
A trashed folder cannot receive notebooks or folders.

### Pages — `Store+Pages.swift`

`PagePosition` (start, end, after(id), before(id)). `page`, `requirePage`, `pages(notebookId:includeDeleted:)`,
`pageCount`, `pageNumber(_:)` (1-based among live pages), `page(notebookId:number:)`, `addPage(notebookId:at:paper:)`,
`insertPages(notebookId:at:specs:)` (paper + background each; backgrounds are validated: the asset exists, a PDF
page index is below its page count, an image background is an image), `duplicatePage` (right after it, with its
elements), `deletePages` (to the trash; a notebook keeps at least one live page: `Una libreta necesita al menos una
página`), `restorePages` (back in place), `movePages(_:to:)` (keeps their relative order), `setBookmarked`,
`setPaper(_ PaperChange, pageIds:)`, `setPaperForAllPages(_:notebookId:)`, `setBackground(_:pageId:)`.
`PaperChange {template?, color?, size?, orientation?, margin?}.applied(to: page)` — content never moves; pages with a
background keep their size (only template/color/margin apply).

### Elements — `Store+Elements.swift`

`element`, `requireElement`, `elements(pageId:)` (bottom to top: `z_key`, id), `elements(pageId:intersecting:)`
(culling by stored bounds), `elementCount`, `addElements(_:pageId:)` / `addElement` (on top, in order),
`updateElements(_:)` (content, page and z key; bounds recomputed), `removeElements(_:)` (missing ids ignored),
`replaceElements(_:with:pageId:)` (precise eraser: the pieces take the erased elements' place in the z order),
`bringToFront(_:)`. Content is validated on every write (blob decodes and is not empty, assets exist and are images,
bounds finite and within 2 × 1e6).

### Undo / redo — `OperationLog.swift`

```swift
let log = try OperationLog(store: store, notebookId: id, sessionId: "…")     // one per open notebook window
let (value, record) = try log.perform(.transform) { …store writes… }          // one gesture = one undo step
try log.undo(); try log.redo(); log.canUndo; log.canRedo
OperationLog.entries(store:notebookId:sessionId:limit:)                        // newest first
```

`perform` runs the body in one transaction and records every page/element row change (`RowChange {table, id,
before, after}`) as one `op` row, persisted in the same commit (autosave). Changes outside the log's notebook make it
throw and roll back; a body that changes nothing records nothing (`record == nil`). `undo()` applies the inverse
changes of the session's latest `done` op (in reverse order) and records an `undo` entry; `redo()` re-applies the most
recently undone op (`redo` entry). A new op discards the session's undone ops (no redo after a new action). Undo and
redo throw `conflict` when there is nothing to do. Before applying, they check that every row the op touched is still
as the op left it (undo: its last `after` image) or found it (redo: its first `before`); when another session changed
one since — or applying it would leave a notebook without live pages (`Store.leavesANotebookWithoutPages`, e.g. undoing
an «add page» after another session deleted the other pages), or would give a page or element a sort key another live
page of its notebook or element of its page holds now (`Store.reusesATakenKey`, e.g. another session moved a page into
the gap a page move left; review round 5) — they throw `conflict` `OperationLog.undoConflict` «Otro
cambio impide deshacer» / `redoConflict` «Otro cambio impide rehacer», mark the op `discarded` (the next undo reaches
the one before) and change nothing else
(`conformance/scenarios/undo_sessions.json`). Sessions are separate histories (the CLI writes as `cli`); the log
survives relaunches (same session id = same history). Entries older than 30 days are pruned by `runMaintenance`.
Kinds (`OperationKind`): add, remove, erase, transform, recolor, restyle, edit-text, page.add, page.duplicate,
page.delete, page.move, page.bookmark, page.paper, other. Convenience wrappers: `addElements`, `removeElements`,
`replaceElements`, `updateElements(_:kind:)`, `addPage`, `duplicatePage`, `deletePages`, `movePages`, `setBookmarked`,
`setPaper`, `setPaperForAllPages`. `OperationRecord {seq, notebookId, sessionId, entry (op|undo|redo), kind,
targetSeq, state (done|undone|discarded|applied), changes, createdAt}`, `json(includeChanges:)`.

### Search — `Store+Search.swift`

`search(_ query:, limit:) -> [SearchHit {kind (notebook|text|pdf), notebookId, notebookTitle, pageId?, pageNumber?,
elementId?, text, matches: [Range<Int>], snippet}]` over live notebook titles, text elements (`MarkdownPlain`) and PDF
page text; terms are prefix-matched, all must match, accents and case ignored. `text` is the snippet as shown (no
markers: the user's own « » are text; one line: line breaks become one space per run, review round 6) and
`matches` the matched terms in it as UTF-16 ranges; draw those. `snippet`
is the legacy form with the matches between « » (ambiguous when the text has guillemets). JSON: `text`, `matches`
(`[[from, to]]`), `snippet`. FTS5 marks matches with U+0001/U+0002, which are removed from every indexed text. `LibretaStore.ftsQuery(_:)`
(terms split at whitespace, `"` removed by Unicode scalar — a quote followed by a combining mark is one Character —,
each term a quoted prefix),
`setPageText(_:text:)` (PDF text of a page), `pageText(_:)`, `rebuildSearchIndex()`. The writer keeps the index in
sync on every change.

### Trash and maintenance — `Store+Trash.swift`

`trashFolder` (the folder and its live subtree get the same `deleted_at`), `restoreFolder` (restores what was trashed
with it; items whose parent is still trashed go to the root), `trashNotebook`, `restoreNotebook`, `trash() ->
TrashContents {folders, notebooks, pages}` (top-level items only), `deleteFolderForever`, `deleteNotebookForever`,
`deletePagesForever` (only from the trash), `runMaintenance() -> MaintenanceReport {purgedFolders, purgedNotebooks,
purgedPages, prunedOperations, deletedAssets}` (run at launch: purges trash older than 30 days, prunes the log,
collects unreferenced assets).

## Assets — `Assets/`

- `AssetInspector.mimeType(of:)` (sniffed from the bytes: image/png, image/jpeg, image/gif, image/webp,
  image/heic, image/heif, image/avif, image/tiff, image/bmp, application/pdf, else application/octet-stream), `sha256(_:)`, `imageSize(of:)` (orientation applied),
  `pdfPageCount(of:)` (nil when it needs a password or, like `PDFImporter.open`, a page of a ≤ 2000-page file cannot be
  read); file variants read without loading the file: `mimeType(ofFile:)`, `imageInfo(ofFile:)` (width, height,
  EXIF orientation), `pdfPageCount(ofFile:)`.
- `asset`, `requireAsset`, `assetURL`, `assetData` (verifies the file is there), `storeAsset(data:mime:width:height:
  pageCount:)` (by sha256, deduplicated; the file is written to a temporary file, flushed with `F_FULLFSYNC`, renamed
  into place and its directory flushed before the row commits, so a crash never leaves a row without its file).
- `importImage(data:)` / `importImage(fileURL:)` — refuses non-images (`El archivo no es una imagen compatible`),
  > 50 MB, > 100 Mpx; PNG/JPEG with no EXIF rotation and longest side ≤ 4096 are stored byte for byte; everything else is
  re-encoded with the orientation applied and the longest side ≤ 4096: PNG when it has alpha (or was PNG), else JPEG
  0.9 (HEIC → JPEG). `ImageImport` holds the limits.
- `collectGarbage() -> Int` — deletes assets referenced by no element, background, cover or operation-log entry, and
  orphan files older than a day.

## Exchange — `Exchange/LibretaArchive.swift`

- `exportNotebook(_ id:) -> Data` — canonical JSON `{format:"libreta", version:1, notebook:{id, title, cover,
  defaultPaper, createdAt, updatedAt}, pages:[{id, sortKey, paper, background, bookmarked, createdAt, updatedAt}],
  elements:[{id, pageId, kind, zKey, data, stroke?, createdAt, updatedAt}], assets:[{id, mime, data}]}`; live pages by
  sort key, elements by page then z key, assets by first use (cover, then per page: background, then elements); base64
  is standard and padded. Same library state → same bytes on every platform. When the notebook is the live target of
  a Lecturas link the root also has `link: {key, source, receivedItems:[{key, pageId}]}` (items whose page is
  exported, in page order then key); `importNotebook` / `openArchive` validate it (malformed → `invalid` «El archivo
  .libreta no es válido: link.… no es válido», nothing written) and restore the link and received keys when no live
  notebook holds the key (`ArchiveLink`; SPEC «Implementation decisions»).
- `exportNotebook(_ id:, to url:)` — the same bytes streamed to a file (temporary file in the destination's directory,
  then moved into place; assets are base64-encoded in 768 KB chunks): memory does not grow with the notebook.
  `exportNotebook(_:into: ArchiveOutput)` writes to any sink.
- `importNotebook(fileURL:, folderId:, preservingIds:)` — the streaming import: the JSON is parsed incrementally from
  the file, every asset's base64 is decoded into a temporary file under `tmp/` while its sha256 is computed, and the
  elements are spooled to a temporary JSON-lines file and read back one at a time (validated, then inserted), so a
  large archive needs little memory whatever its number of strokes (200 000 strokes: ≈ 55 MB peak RSS in the CLI,
  within a 256 MB JVM heap in Kotlin) (`importNotebook(_ data:)` runs the same parser over the bytes). Carried PDFs must
  open with at least one page; carried images must already follow the stored-image rules (PNG/JPEG, no EXIF rotation,
  ≤ 4096 px a side, ≤ 50 MB and 100 Mpx) or the import is `invalid` («Una imagen del archivo .libreta no es válida: debe
  ser PNG o JPEG sin rotación y de hasta 4096 px de lado», «… no se puede abrir», «… es demasiado grande»): archives are
  never re-encoded. All assets are checked before any is stored.
- `importNotebook(_ data:, folderId:, preservingIds: false) -> ArchiveImportResult {notebook, pageCount,
  elementCount, assetCount, idMap}` — validates everything before writing (format, version 1 or 3, caps: 1 GiB, 10 000
  pages, 1 000 000 elements, 10 000 assets, 500 MB per asset; every page/element/asset; sha256 of every asset;
  referenced assets present in the file or already in the library), then writes in one transaction: a new notebook
  (last in its folder) with new ids, keeping page and element timestamps. `preservingIds` keeps the file's ids and
  notebook timestamps (restore, conformance): ids must be well-formed and unused. Errors are Spanish, e.g.
  `El archivo no es una libreta válida (.libreta): no es JSON válido`, `El archivo .libreta es de una versión más
  nueva (2)`, `El recurso … está dañado (su sha256 no coincide)`.
- `LibretaArchive` constants: `format`, `uti` (`dev.libreta.notebook`), `mime` (`application/vnd.libreta+json`),
  `fileExtension`, caps.

### Receiving from other apps — `Exchange/LibretaArchive+Receive.swift` (docs/SPEC.md «Receiving notes from Lecturas»)

- **The `append` object** (`ArchiveAppend {notebookKey, title, source, items: [{pageId, key}]}`, parsed and validated
  in `LibretaArchive+Senders.swift`): an optional top-level key of a format-1 `.libreta`. `notebookKey` 1–200 and
  `items[].key` 1–300 characters of `A–Z a–z 0–9 . _ : @ -`, `source` 1–64 characters, one item per page of `pages` in
  the same order, keys unique. Unknown keys inside `append` are ignored; anything else malformed is `invalid`
  («El archivo .libreta no es válido: append.notebookKey no es válido», «… append.items no coincide con las páginas
  del archivo», «… append.items tiene claves repetidas», «… append.items[3].key no es válida») and nothing is written.
  `exportNotebook` never writes it; `importNotebook` ignores it.
- `openArchive(fileURL:, folderId: nil) -> ArchiveOpenResult` (and `openArchive(_ data:)`) — **the entry point for
  every `.libreta` from outside** (apps, CLI): one streamed read; `.received(ArchiveReceiveResult)` when the file has
  `append`, `.imported(ArchiveImportResult)` (= `importNotebook`) otherwise. `result.notebook`, `result.receive`.
- `receiveArchive(fileURL:, folderId: nil) -> ArchiveReceiveResult` (and `receiveArchive(_ data:)`) — validates the
  whole file exactly as `importNotebook` plus the `append` rules before writing (a file without `append` is `invalid`
  «… falta append»), then in one `BEGIN IMMEDIATE` transaction: finds the live notebook `notebook_links[notebookKey]`
  points at, or creates one (title `append.title` sanitized → `notebook.title` → «Sin título»; cover and default paper
  from the file; in `folderId`, last) when there is no link or the linked notebook is in the Papelera or gone, and
  (re)points the link; skips the items whose key `received_items` already has for that notebook; appends the rest after
  every page of the notebook (sort keys after the greatest one, Papelera included, so a restored page never collides),
  new ids, element z keys and timestamps kept, assets once per sha256, page text indexed; records one
  `received_items` row per appended page; bumps `updated_at` only when something was appended or created. When every
  item was already there nothing is written (`appendedPageIds == []`, `skippedCount == items.count`). Not an
  operation of the undo log.
- `ArchiveReceiveResult {notebook, created, appendedPageIds, skippedCount, source}`; `firstAppendedPageId` (the page
  the apps open; nil → the notebook's last live page); `message` (the confirmation the CLI and the apps show, identical
  in both cores): «Se creó «Notas — X» con 2 páginas de Lecturas», «Se agregaron 2 páginas de Lecturas a «Notas — X»»
  («Se agregó 1 página …»), «Ya estaban en «Notas — X»: 3 páginas de Lecturas»; `json` (with `message`).
- `notebookLinks() -> [NotebookLink {key, notebookId, source, createdAt, updatedAt}]` (by key) and
  `receivedItems(notebookId: nil) -> [ReceivedItem {notebookId, key, pageId?, receivedAt}]` (in the order received):
  the two tables of schema version 2 (`notebook_links`, `received_items`; a version-1 library migrates on open; foreign keys cascade with the notebook,
  `page_id` becomes null when the page is deleted for good, the record stays so a re-send does not bring it back).
  Duplicating a linked notebook does not copy the link; renaming, moving and editing it keep it.

---

## Ink, Render, Paper, Covers, Math, PDF (the other parts of the core)

Each part adds its conformance functions in its own runner file (`Tests/LibretaCoreTests/Conformance/InkConformance.swift`,
`RenderConformance.swift`, `HandwritingConformance.swift`).

### Ink — `Ink/` (implemented)

Points → (live) stabilization → smoothing → stored points (LBS1) → outline by tool → paint. Everything is
deterministic double arithmetic (IEEE + `sin/cos/atan2/sqrt/hypot`, `floor`); the doc comments in the sources are the
exact algorithm (constants and order of operations) for the Kotlin port. Pinned by `conformance/ink/` (numbers rounded
to 0.01, compared with tolerance 0.02; see conformance/README.md).

#### Outlines and paint — `InkGeometry.swift`

- `InkLayer` (highlighter, ink): highlighters draw under all other ink, multiply.
- `InkOutline {paths, paint, layer, bounds}`, `.empty`. `paths` is always ONE `VectorPath` (non-zero fill, several
  subpaths of the same orientation), so a translucent paint fills the union once. `bounds` = the nib swept along the
  samples (≤ the element's stored bounds; only the round caps' cubic control points may lie outside).
- `InkToolProfile {thinning, smoothing, streamline, taperStart, taperEnd, roundCaps, minWidthFactor, maxWidthFactor}`;
  `InkGeometry.profile(for:)`, `widthPresets(for:)` («Grosor fino / medio / grueso»), `widthSliderRange` (0.2–24).

| tool | presets (pt) | width factor (pressure p, 0.5 when absent) | taper (× width, pressure-less only, as pressure) | paint |
| --- | --- | --- | --- | --- |
| ballpoint | 0.8 · 1.4 · 2.2 | 0.85 + 0.30 p | — | opaque |
| fountain | 1.0 · 1.8 · 2.8 | 0.40 + 1.20 p | start 4, end 6 | opaque |
| pencil | 1.0 · 1.6 · 2.6 | 1 + 2 × shade(tilt) | — | opacity max over samples of (0.35 + 0.65 p)(1 − 0.4 s), grain × local factor |
| marker | 3 · 5 · 8 | 0.90 + 0.20 p | — | opaque |
| highlighter | 8 · 12 · 18 | chisel w × 0.3 w | — | stored color (alpha 0x59), multiply |

  `shade(tilt)` = smoothstep((tilt − 45°) / 30°); p̄, s̄ = means over the stroke. Grain: `GrainTexture{seed,
  scale 0.75, strength 0.4 + 0.3 s̄, pressure}`; for pencil strokes whose pressure or shade varies (review round 3),
  `pressure` is a `GrainPressure` field along the (densified) centerline of o/max(o), o = (0.35 + 0.65 p)(1 − 0.4 s),
  with the local shades when they are not uniform, and `opacity` is max(o): the grain alpha follows pressure and tilt
  along the stroke (so erasing a piece never changes how the rest looks), factors stay ≤ 1. `paint(for:points:seed:)`
  (wet layers without the field) keeps the means.
- `taperedPressures(_:style:) -> [StrokePoint]`: a pressure-less stroke of a tool with taper (fountain) as synthetic
  pressures `0.5 × ease(f)` (`ease(t) = t(2 − t)`, f = distance from that end / (taper × width), tapers scaled to fit
  short strokes): the ends thin to the tool's minimum width (0.4×) like a stylus stroke. The outline applies it first;
  the precise eraser stores it in the pieces it cuts, so erasing never re-tapers what remains. Other strokes unchanged.
- `densify(_:) -> [StrokePoint]`: sparse samples filled in with centripetal Catmull–Rom (α = 0.5) before the outline:
  segments ≥ 1 pt whose ends turn > 8° (> 2° when longer than `densifyMaxGap` = 2 pt) get `min(32, max(2, ⌈len/2⌉,
  2 | 4 | 8 by turn < 15° | < 30° | else))` pieces; neighbours beyond a turn ≥ 60° (corners stay sharp), missing or
  closer than `minStep` are mirrored; pressure, tilt, azimuth (shorter way) and time interpolate linearly. Local: a
  segment depends on 4 samples. `densify(_:roll: true)` (highlighter strokes) also splits a segment whose chisel roll
  changes by more than 8° into `⌈|change| / 8°⌉` pieces (≤ 32), so the chisel turns without stair steps.
- `outline(points:style:seed:) -> InkOutline` (never throws; no finite sample → `.empty`; one sample → a dot: a
  circle, or the chisel rectangle), `outline(of: Element) throws -> InkOutline?` (seed = `grainSeed(of:)`: the style's
  `grain`, else `seed(forElementId:)`, FNV-1a). Render budget: `outlineCost(commands, bounds)` = max(Σ|Δx|, Σ|Δy|)² /
  area of the outline's control polygon estimates CoreGraphics' fill time; over `outlineCostBudget` (200 000) the
  stroke is outlined from every k-th merged sample (plus the last), k = max(2, ⌈√(cost / budget)⌉), doubled until it
  fits (`budgetedOutline`; `conformance/ink/budget.json`). Ordinary strokes never reach it; scribbled hatching of
  thousands of points renders in under a second instead of tens. Lengths use `InkMath.length` (`sqrt(dx² + dy²)`, the
  same bits on every platform), not `hypot`.
  Algorithm (doc comment of `InkGeometry`): `taperedPressures`, then `densify`; samples closer than `minStep`
  (0.025 pt) merge (radius = max); the polyline
  splits into pieces at turns ≥ 30° and where an offset side would fold back; each piece = left offsets, end cap, right
  offsets reversed, start cap; offsets along the bisector normal (one-sided at piece ends); round tools: convex side
  rounded with quadratic curves between edge midpoints, concave side straight chords, caps = half circles (2 cubics);
  chisel: support corners of the rectangle (long axis vertical, rotated clockwise by the sample's azimuth), edges
  inserted when the corner changes, straight caps. The outline never leaves the swept nib and has no holes
  (`InkOutlineTests.test_coverage_matchesTheSweptNib`).
- **Highlighter azimuth = barrel roll.** For highlighter strokes the azimuth slot of the stroke blob holds the chisel
  rotation: apps store the Pencil Pro barrel-roll angle (`UITouch.rollAngle`, degrees) there, and 0 on devices without
  roll (iPad Pencil 1/2, S Pen, mouse). Other tools store the real azimuth.
- `storedColor(_:for:)` (highlighter colors get alpha 0x59 = 0.35), `pencilShade(tilt:)`, `reach(_:style:)` (nib radius
  or chisel half length: used by hit-testing, stroke eraser and lasso crossing), `paint(for:points:seed:)`.
- `grainAlpha(x:y:texture:) -> Double` (0…1, alpha multiplier at a page point): two octaves of bilinear value noise
  (cells `scale` and `scale/2`, weights 0.65/0.35) over splitmix64 lattice hashes, times the texture's `pressure`
  factor when there is one (clamped to 0…1; the strength is 0.4 + 0.3 × the local shade when the field has shades); renderers sample it per device pixel inside the outline (or bake a tile per
  stroke), so they get the local pressure with no change. `GrainPressure(xs:ys:factors:reach:shades:)`,
  `sample(x:y:) -> (factor, shade?)`, `factor(x:y:)`: the factor (and shade) of the nearest point of the nearest centerline segment (interpolated; lowest index wins ties) among segments
  whose box grown by `reach` holds the point, 1 elsewhere; segments are bucketed in a grid of cells of side
  `max(4, 2 × reach)` (doubled until ≤ 256 a side).
- `hitTest(_:point:tolerance:) throws -> Bool`: strokes within tolerance + reach of the centerline; text frames grown
  by the tolerance; images by their rotated frame.

#### Stabilization and smoothing — `InkSmoothing.swift`

- `InkStabilizer(tool:strength:)`: `add(_:) -> Int` (trailing points of `points` that changed; redraw from
  `points.count - changed`), `points`, `finish() -> [StrokePoint]` (appends the last raw sample when the stabilized
  position lags > 0.01 pt; store the result after `StrokeBlob.quantized`). Streamline = exponential pull per sample,
  `pull = clamp(profile.streamline × 2 × strength, 0, 0.9)`; positions only.
- `InkSmoothing.smooth(_:tool:)`: `passes(for:)` (= round(smoothing × 4): 2, highlighter 3) of `[1 2 1]/4` over x, y,
  pressure, tilt; first/last sample, azimuth and time kept. `points` of the stabilizer always equals `smooth` of the
  streamlined samples, so the committed stroke matches the wet one.
- `straightLine(_:)`: first and last sample (highlighter straight-line mode).
- The outline adds no history-dependent filtering: erasing or transforming a stroke never changes the remaining ink.

#### Eraser — `Eraser.swift`

- `EraserMode` (stroke «Trazo», precise «Preciso», highlighter-only «Solo resaltador»), `EraserSize` (s 3, m 8,
  l 18 pt radius; «Pequeña / Mediana / Grande»).
- `Eraser.erase(path:radius:mode:elements:) throws -> EraseResult {removedIds, pieces, splits: [EraseSplit {id,
  pieces}]}`; only strokes are touched (highlighter-only: highlighter strokes). Stroke modes remove strokes whose
  centerline comes within `radius + reach` of the eraser polyline. Precise mode cuts the centerline where it comes
  within `radius + extent` (round: nib radius; chisel: `|u·A| + |u·B|` along the segment) — exact line ∩ capsule
  intervals per segment, cut points interpolate every attribute (azimuth on the shorter arc), pieces < 1 pt dropped,
  `shape` dropped from pieces; pencil pieces keep the stroke's grain (`grain`). Each stroke segment is tested only
  against the eraser segments whose bounding box comes within its reach + 1 pt (`Eraser.PathSegments`: per-segment
  boxes in a 32 pt grid; exact, the full scan's result bit for bit, `EraserTests.test_culling_…`), so the live preview
  over a long scrub costs about the strokes it touches (review round 5: 600 samples over 2000 strokes went from
  15 s to 0.2 s in a debug build).
- `Eraser.apply(_:log:pageId:) -> OperationRecord?`: ONE undo step (`remove`, or `erase` replacing each split stroke
  by its pieces, which stay at that stroke's z position).
- `Eraser.split(points:style:path:radius:) -> [[StrokePoint]]` (`[]` = fully erased, `[points]` = untouched).

#### Lasso — `Lasso.swift`

- `LassoFilter` option set (strokes «Trazos», highlighter «Resaltador», text «Texto», images «Imágenes»; `.all`,
  `names`, `init(names:)`).
- `select(polygon:elements:filter:) throws -> [String]` (z order): a stroke when ≥ 50 % of its samples are inside
  (even-odd) or its ink crosses the lasso edge (a centerline segment within `reach` of an edge); a text box / image
  when its (rotated) frame's center is inside or ≥ 50 % of its area is (lasso clipped to the frame). < 3 vertices →
  nothing. The polygon is prepared once per selection (`Lasso.Prepared`, review round 6): its edges grouped in
  horizontal bands, so a sample's even-odd test visits only the edges that can span its y, and a stroke's crossing
  test only the edges whose box meets the stroke's box grown by its largest reach; both give exactly the plain scan's
  answer (`test_lassoIndexMatchesTheFullScan`, Kotlin `LassoIndexTest`).
  `rectangle(from:to:)` (rectangular lasso), `selectAll(_:filter:)` («Seleccionar todo»),
  `tapTarget(point:elements:tolerance:includeStrokes:filter:)` (topmost text box / image, optionally any element),
  `selectionBounds(_:)`.
- `gestureTransform(pivot:sx:sy:degrees:dx:dy:)`, `rotationDegrees(_:)` (atan2(b, a)), `axisScales(_:)` (sx = hypot(a,
  b), sy = |det| / sx).
- `transform(_:by:scaleWidths:) throws -> [Element]` (ids, pages, z keys kept; bounds recomputed): stroke points through
  the transform, azimuth + rotation, width × √|det| (clamped to 0.05–500) when `scaleWidths`, fitted `shape` params
  transformed; text: center transformed, frame × (sx, sy), font size and cached math metrics × √|det| (boxes stay
  upright); images: center transformed, rotation + rotation (normalized to (−180, 180]), frame scaled along the
  image's own axes (`imageScales(_:rotation:)`): × (sx, sy) at 0°/180°, × (sy, sx) at ±90°, and × the uniform
  `scaleFactor` otherwise unless the transform is uniform without shear (a rotated image never stretches along the
  wrong axis). Store with
  `OperationLog.updateElements(_:kind: .transform)` (one step).
- `recolor(_:color:)` (strokes and text; highlighters keep their alpha; invalid color → unchanged), `rewidth(_:width:)`,
  `duplicate(_:dx:dy:) throws -> [ElementContent]` (pencil copies keep the original's grain).
- Pasteboard: `pasteboardType = "dev.libreta.elements"`, `pasteboardData(_:)` = canonical JSON
  `{"format":"libreta-elements","version":1,"elements":[{kind, data, stroke?}]}` (z order, strokes as base64 LBS1,
  images by asset id), `contents(fromPasteboard:) throws` (validated like stored elements; Spanish errors «El
  portapapeles no contiene elementos de Libreta válidos: …»; caps 100 000 elements, 512 MB). Apps add a PNG flavor for
  other apps.

#### Shapes — `ShapeFitting.swift`

- `ShapeKind` (line, arrow, rectangle, ellipse, circle, triangle, polygon; Spanish `displayName`).
- `ShapeThresholds {holdMs 500, maxRelativeError 0.08, closeGap 0.15, holdRadius 3, minSize 8}`.
- `ShapeFitter.fit(_:thresholds:) -> FittedShape?` `{kind, params, points; shape}`; params: line `{x1,y1,x2,y2}`,
  arrow `{x1,y1,x2,y2,head}`, rectangle/triangle/polygon `{points:[[x,y]…]}`, ellipse/circle
  `{cx,cy,rx,ry,rotation}`. Clean points keep the drawn stroke's mean pressure and tilt, first azimuth, and times
  spread from its first to last sample. Algorithm and every threshold: doc comment of `ShapeFitter` (chord test for
  lines with 3° snapping; RDP for arrows and polygons (arrow barbs: the two simplified vertices after the tip farthest
  from it, every other one within 15 % of the shaft and 35 % of the longest barb, review round 3); PCA + extents for ellipses, 8° axis snapping, circle when the
  radii ratio ≥ 0.8; rectangles when 4 corners are within 90° ± 20°, 5° snapping; ellipse vs polygon by error, with
  corner sharpness for 5–8 corners). Rectangles drawn with rounded corners (`roundedRectangle`, review round 2):
  when the polygon has more than 4 corners or none fits, the sides' orientation from the length-weighted 4φ sums
  of the segment directions (≥ 25 % coherent), each side the mean offset of the segments within 15° of it (≥ 3,
  spanning ≥ 25 % of the side), cleaned by the rectangle rule; taken when its error ≤ e/2 and below the ellipse's.
  Squircles (radius ≈ 40 % of a square's side), stadiums, hexagons, octagons, houses and L shapes stay polygons
  (`conformance/ink/shapes_rounded.json`). A closed stroke thinner across its (unsnapped) principal axis than
  max(`thinMinimum` 5 pt, `thinRatio` 0.04 × its extent along it) is a line drawn and retraced: a line from the first
  sample to the farthest one, or nothing (review round 5, `conformance/ink/shapes_thin.json`).
- `ShapeFitter.points(for:params:)` (Formas tool; ellipses: 24–240 samples), `holdDetected(_:now:thresholds:)`
  (draw-and-hold trigger: still within `holdRadius` for `holdMs` after ≥ `minSize` of ink),
  `transformed(_:by:)` (shape params under a lasso transform; a non-uniformly scaled circle becomes an ellipse).
- Robustness: `ShapeFitterTests.test_robustness_overVariations` (96 random hand-drawn variations; 94 recognized).

#### Handwriting — `Handwriting/HandwritingLayout.swift` («Escritura a texto», review round 2)

The shared, pure geometry of handwriting → text (recognition itself is the platform's: Vision on Apple, ML Kit
Digital Ink on Android). Pinned by `conformance/handwriting/handwriting.json` (Hershey fixtures in
`conformance/handwriting/files/hershey.json`) and `conformance/scenarios/handwriting.json`.

- `HandwritingLayout.lines(_ elements) -> [Line]` `{strokeIds, words, bounds, baseline, xHeight}`: ink strokes
  (highlighter, text and images ignored) grouped into lines (vertical extents overlapping by half of the shorter one,
  merged transitively), top to bottom (baseline, then left edge, then first id); inside a line left to right (ties by
  id), words split at gaps > 0.6 × x-height. Small strokes (largest side < 0.45 × the median stroke's: accents, i
  dots, t bars) join the closest line body (horizontal distance weighted 4×) and do not count for its metrics; so do
  bars (straight flat strokes: height ≤ 0.25 × width, path ≤ 1.3 × diagonal) lying within a letter stroke's vertical
  extent (± 15 % of its height) and at most half its height away sideways — the bars of block capitals T L E F H, a
  hyphen, an equals sign (review round 5: «TL» became three lines «-», «11», «-»). The input order never changes the
  result.
- `metrics(_ points) -> (baseline, xHeight)`: the densest horizontal band of the ink (resampled every 0.5 pt of arc
  length, 0.5 pt rows smoothed over 5, rows ≥ 35 % of the peak); ink ≤ 3 pt tall: its bottom and height. Bounded:
  at most 200 000 samples and 100 000 rows (coarser beyond; never for handwriting).
- `fontSize(xHeight:)` (steps 10 12 14 17 20 24 28 34 40 48, x-height = 0.53 × size, the smaller on a tie),
  `snappedBaseline(_:paper:)` (ruled papers: the nearest rule within one spacing), `placement(_ lines, paper:)
  -> Placement?` `{x, baseline, size}` (leftmost ink, first line's snapped baseline, size of the median x-height) and
  `placement(_:paper:inkBounds:)` (without lines: the ink's bottom-left at 14 pt).
- `convertedText(_ text, placement:, paper:) -> TextData` («Texto simple», the placement's size, the paper's
  default ink) and `textFrame(_ placement, inkBounds:, paper:, textWidth:, firstBaselineOffset:, keepInk:) -> Rect`
  (the platform measures the text: x kept within 0 … width − 60; width = text + 4, ≥ the ink's and 60, ≤ the rest of
  the page − 4; y puts the first baseline on the placement's baseline, or 6 pt under the ink with `keepInk`, kept
  within 0 … height − 1.4 × size; height 1.4 × size, which the platform then fits).
- `startsNewRegion(pending:baseline:xHeight:at:)`: below baseline + 1.6 x-heights, above the ink by 2.5, or 8 to
  the side (x-height at least 2).
- Gestures: `gesture(_ points) -> Gesture?` (`.scratchOut(Rect)`: ≥ 4 swings over ≥ 60 % of the width, width ≥ 8,
  path ≥ 3.5 × width, height ≤ 0.8 × width; `.verticalBar(x:minY:maxY:)`: height ≥ 8, width ≤ 0.25 × height, path ≤
  1.3 × diagonal), `reversalSpans(_:hysteresis:)`, and over laid-out characters `CharBox {range (UTF-16), rect,
  isSpace}`: `scratchingOut(_:text:boxes:)` (words ≥ half inside, with one space), `splittingOrJoining(x:minY:maxY:
  text:boxes:)` (over a space: join; between letters: split; nil for bars > 3 lines tall).
- Writing into a box: `insertionIndex(at:boxes:)` (closest boundary on the closest line), `inserting(_ text, into:
  mode:at:)` (spaces around unless next to a gap; Markdown boxes get `escapingMarkdown`), `escapingMarkdown(_:)`
  (inline markers everywhere, block markers at line starts; UTF-16, lines split at U+000A).
- `characterAccuracy(_:expected:)` (CA7's measure: 1 − edit distance / expected length, case, accents and ASCII
  whitespace runs ignored).
- Operations (one undo step each, kind `edit-text`): `OperationLog.replaceInkWithText(_ strokeIds, text:, pageId:,
  keepInk:) -> Element` (the text takes the ink's place in the z order, on top with `keepInk`) and
  `insertHandwriting(_ strokeIds, into textElement) -> Element` (removes the ink, stores the box). `invalid`: «No hay
  escritura que convertir» (no ids), «Hay trazos repetidos», «Solo se puede convertir la escritura de esta página»
  (not a stroke of that page), «No se reconoció ningún texto» (blank text), «La escritura solo se puede añadir a un
  cuadro de texto».

#### Performance (release build, Apple M-series, `swift test -c release -Xswiftc -enable-testing --filter InkPerformanceTests`)

| operation | time |
| --- | --- |
| outline of a 2000-point stroke (any tool; budget 2 ms) | 0.07 ms (highlighter 0.08 ms) |
| lasso (200-vertex polygon) over a page of 2000 strokes × 40 points | 5.4 ms before round 6's band index (debug: 1140 → 66 ms) |
| precise eraser swipe (60 samples, radius 8) over the same page | 6.1 ms |
| precise eraser scrub (600 samples, radius 8, 779 strokes cut) over 2000 strokes × 40 points | see `test_preciseEraserScrub…` (debug 0.2 s; was 15 s) |
| transform of a 572-element selection | 1.2 ms |

### Render — `Render/` (implemented)

Everything is a display list first; CoreGraphics (macOS/iPad, PDF export, CLI) and the Android canvas draw the
same list. Coordinates are y-down points, the page's top-left at (0, 0).

- `TextBoxItem {elementId, data: TextData}`.
- `DisplayItem`: `fill(VectorPath, Paint)`, `stroke(VectorPath, LineStyle)`, `pdfPage(assetId:pageIndex:rect:)`,
  `image(assetId:frame:rotation:crop:)`, `text(TextBoxItem)`, `label(text:frame:size:color:weight:)`,
  `clipped(VectorPath, [DisplayItem])`.
- `DisplayLayer` (paper, background, highlighter, content) — drawn in that order. Highlighter outlines carry
  `PageRenderer.highlighterBlend(page:)`: normal on dark paper (`PaperPalette.isDark`) without a background, else
  multiply (review round 3); wet highlighter layers in the apps use the same.
- `DisplayList {size, background: RGBAColor, layers: [DisplayLayer: [DisplayItem]]; items}` (absent layer = empty).
- `RenderOptions {includePaper, includeBackground, excludedElementIds, visibleRect}`, `.default`.
- `PageRenderer.displayList(page:elements:options:)`, `displayList(store:pageId:options:)`: background = paper
  color; paper layer = `PaperGeometry.items`; background layer = the PDF page or the image stretched to the page;
  elements in z order (outside `visibleRect` and excluded ids skipped): strokes → `InkGeometry.outline` (highlighter
  outlines to the highlighter layer, a damaged blob is skipped), text → `.text`, images → `.image`.
  `PageRenderer.items(for: Element) -> (items, highlighter)`; `onPage(_ items, paper:highlighterBlend:)` resolves
  «automático» ink (stroke fills and text colors #1C1C1E / #F5F5F5, any alpha) to the paper's `defaultInk` and sets
  the highlighter blend — `displayList` applies it, so the same stroke reads on day and night paper.
- `DisplayListTransform.apply(_ AffineTransform, to: DisplayItem | DisplayList, size:)`: paths, frames, line widths,
  dashes, text frames and sizes (math rescaled) scaled.
- `DisplayListJSON` (conformance form): `round2` (0.01, half away from zero, of the IEEE product v·100; −0 → 0),
  `rect`, `pathData` (`M0 0L10 0C…Q…Z`, numbers by `round2` + CanonicalJSON), `item`, `items`, `list`, `sha256`.
- `CGDisplayListRenderer(assets: DisplayListAssets?, textDrawer: TextBoxDrawing?)`: `draw(_ list, in:fillBackground:)`,
  `draw(_ items)`, `draw(_ item)`; `grainResolution` (pencil grain mask px/pt); statics `cgPath`, `cgColor`, `sRGB`,
  `drawPDFPage(_:in:context:)` (crop box, `/Rotate`, aspect-fit), `drawImage(_:frame:rotation:crop:in:)`.
- `DisplayListAssets` (`pdfPage(assetId:index:)`, `image(assetId:)`); `StoreDisplayListAssets(store:)` (caches
  documents and decoded images; `ImageDecoding.cgImage` applies EXIF orientation, refuses > 100 Mpx).
- `TextBoxDrawing` (`draw(_ TextBoxItem, in:renderer:)`, `drawLabel(_:frame:size:color:weight:in:)`) and
  `TextBoxDrawers.standard` (global, nil in LibretaCore: the core has no text engine). The CLI installs a CoreText
  drawer (`Sources/libreta/Render/CoreTextBoxDrawer.swift`: Markdown, inline and display math as vectors, selectable
  text in PDFs); the apps install their own. Without a drawer text boxes and labels are skipped.

### Paper — `Paper/PaperGeometry.swift` (implemented)

- `PaperColors {paper, lines, margin, defaultInk}`; `PaperPalette.colors(for: PaperColor)` (SPEC table),
  `automaticInks`, `resolved(_ RGBAColor, on: PaperColor)` (automatic ink → the paper's default ink, alpha kept),
  `isDark(_:)` (paper luminance < 0.5).
- `PaperLineRole` (rule, margin, grid, gridMinor, staff, cornell), `PaperLine {from, to, role}`,
  `PaperDot {center, radius}`, `PaperLayout {size, lines, dots}`.
- `PaperGeometry.layout(for: PaperSpec, visibleRect: Rect? = nil)`, `items(for:visibleRect:)` (one stroke per role,
  subpaths in order of first appearance; one fill for all dots). With `visibleRect` (a tile: `PageRenderer` passes
  `RenderOptions.visibleRect`) only lines and dots that reach it are produced. Dot lattices (`dots`, `isometric`) keep
  every f-th row and column, f the smallest that leaves ≤ `maxDots` (100 000) dots on the page (standard sizes are far
  below it), so a 14 400 pt custom page builds a bounded list; `displayList(for:)`, `lineWidth(for:)`, `lineColor(for:colors:)`, `ruleSpacing(_:)`,
  `allowsMargin(_:)` (ruled papers only),
  `Metrics` (mm), `pointsPerMillimeter`, `kappa`, `circlePath`, `appendCircle`.
- Geometry in mm × 72/25.4: ruled rules at 25 mm + k·spacing (6 / 7.1 / 8.7 mm) while ≤ H − 12 mm, margin line at
  x = 25 mm; grids centered on the page (grid-10: 5 mm lines, every other one minor); dots r 0.35 pt on the centered
  5 mm lattice; Cornell header 25 mm, summary H − 50 mm, cue column 63 mm (no rules); staff 10 staves portrait /
  6 landscape (5 lines 2 mm apart, 20/15 mm top/bottom, 15 mm sides); isometric dots with rows 5·√3/2 mm apart,
  odd rows shifted half a step. Widths: rule 0.5, margin 0.75, grid 0.4, gridMinor 0.25 (lines color at alpha 128),
  staff 0.5, cornell 0.75. Pinned by `conformance/paper/` (all 512 combinations hashed: the 320 of the first ten templates in one case, the other 192 in another).
  Geometry of the second-generation papers: docs/SPEC.md «Paper».

### Covers — `Covers/CoverRenderer.swift` (implemented)

- `CoverVariant {color, name}`.
- `CoverRenderer.coverSize(for: PaperSpec, width:)` (page aspect), `variants(for:)` (classic: its color; every other
  vector design: 4 variants), `defaultColor(for:)`, `titleColor(for:)`, `displayList(cover:title:size:imageSize:)`,
  `aspectFillCrop(image:target:)`, `coverShape(_:)`, `roundedRect(_:left:right:)`.
- One `clipped` item (rounded cover shape) in the content layer: base color, pattern (seeded by FNV-1a of
  "design|color" into SplitMix64; trig values are literals so Kotlin matches), spine shading, classic elastic band,
  leather stitching, title label (cream rounded rect, 1–2 lines, ellipsized). `photo` draws the image asset
  aspect-filled; `none` is clear with only the label (callers draw the first page under it). Pinned by
  `conformance/covers/`.

### Math — `Math/` (implemented)

- `MathError {tex, message}` (Error; MathJax's message, or «Fórmula vacía» / «Fórmula demasiado larga» /
  `MathTypesetter.tooLarge` «Fórmula demasiado grande»: metrics at the text's size outside what a stored element
  accepts, `MathSVG.storable`, e.g. `\rule{100000em}{1em}`; such formulas are left out by `refresh`, also when a
  cached one only grows out of range at a larger size, so the box still saves; review round 5);
  `MathSpan {tex, display, range}` (UTF-16 offsets).
- `MathTypesetter(bundleURL:) throws` (loads `shared/mathjax/mathjax-tex-svg.js` — MathJax 3.2.2 TeX → SVG,
  `fontCache: 'none'` — into a JavaScriptCore context; lookup: `$LIBRETA_MATHJAX`, the app bundle, next to the
  executable, `../share/libreta/`, the source tree; `io` error when missing), `shared()`, `version`,
  `typeset(tex:display:fontSize:) throws -> MathCache` (thread-safe; ~1–5 ms warm, budget 50 ms; a formula
  over `formulaTimeLimit` (3 s, JavaScriptCore watchdog; the context is reloaded after) or whose SVG is over the
  `MathSVG` budget fails with `tooComplex` «Fórmula demasiado compleja»; results and errors are memoized, 2000
  entries / 32 MB), `refresh(_ TextData, timeLimit: refreshTimeLimit = 8 s) -> TextData` (past the time limit no
  new formula is typeset, cached and memoized ones still are; one entry per distinct (tex, display) in order; cached SVG reused and rescaled;
  failed formulas left out; only the first `Limits.maxFormulasPerText` distinct formulas, and entries stop before the
  SVG passes `Limits.maxMathBytesPerText`: the rest are drawn as TeX), `static formulaNotice(markdown:) -> String?`
  (`tooManyFormulas` «Este cuadro tiene más de 500 fórmulas: las demás se muestran como TeX», for the apps to show under
  such a box; conformance `math.notice`), `static refreshIfNeeded(_:)` (used by the CLI and apps when text changes),
  `static spans(in:)` (MarkdownPlain rules), `maxTeXBytes` (20 000).
- `MathSVG.metrics(svg:fontSize:)` (viewBox in 1/1000 em: width = w/1000·size, height = −y/1000·size,
  depth = (h + y)/1000·size), `rescaled(_:fontSize:)`, `items(_ MathCache, origin:color:)` (vector fills/strokes;
  `<text>` → `.label`; `currentColor` = the text color). The SVG reader (`SVGPathParser`, `SVGNumbers`, a small XML
  scanner) never throws: anything it cannot read is skipped. It is linear in the input and budgeted
  (`maxDepth` 512, `maxElements` 100 000, `maxPathCommands` 1 000 000): `withinBudget(_ svg)`; entries over budget
  are dropped by store validation and archive import (review round 3, conformance `scenarios/exchange_math`).
  Kotlin: `MathEngine.typeset(tex, display, timeoutMs)` (default ignores the timeout; the sandbox engine should stop
  the isolate), `MathTimeoutException`, `MathTypesetter.FORMULA_TIME_LIMIT_MS` / `REFRESH_TIME_LIMIT_MS`. Pinned by `conformance/math/`.

### PDF — `PDF/` (implemented)

- `PDFLimits {maxBytes = 500 MB, maxPages = 2000}`; `PDFInfo {pageCount, title, pageSizes; json}`;
  `PDFImportResult {notebook, pages, asset}`.
- `PDFImporter.open(_ Data) throws -> CGPDFDocument` (needs `%PDF-` in the first 1024 bytes; tries the empty
  password, so owner-password-only files open; with at most 2000 pages every page must be readable, else `notAPDF`:
  the malformed-file policy both cores share, pinned by `conformance/pdf/files/malformed-*.pdf`; the Kotlin reader
  follows CoreGraphics on which page-tree kids are pages, `-0` generations, damaged Flate data (kept up to the damage)
  and ill-formed `/Encrypt` entries (ignored), review round 3), `inspect(_ Data) / inspect(document:)` (page size = crop box with
  `/Rotate`, rounded to 0.01, clamped to 1…14400), `usableTitle(_:)`, `notebookTitle(info:fileName:)`,
  `thumbnail(document:pageIndex:maxPixels:)` (JPEG, only pages within `PDFBudget.canRender`). Errors are `invalid`
  with Spanish messages (`notAPDF`, `encrypted`, `tooLarge`, `tooManyPages`, `noPages`).
- `LibretaStore.importPDF(_:fileName:folderId:)` (one transaction: asset, photo cover from the first page, one page
  per PDF page with blank white paper of its size and a `pdf` background, page text indexed),
  `insertPDFPages(_:notebookId:at:)`.
- `PDFTextExtractor.pageTexts(data:)` / `pageTexts(document:deadline:)` (text per page for search: fonts' ToUnicode,
  simple encodings — windows-1252, Mac OS Roman, Adobe standard, `/Differences` glyph names —, line breaks relative to
  the font size; a text object (`BT`) that starts on the line before it continues that line after a space, so PDFs
  that write each word (Quartz) or style run (CoreGraphics, Libreta's exports) as its own object keep whole lines,
  review round 5; whether such an object, or a move inside one, starts a new word is decided by the fonts' advance
  widths when they are known — `/Widths`, Identity-H `/W` — with `Tc`, `Tw`, `Tz` and `TJ` adjustments: a gap over
  0.15 em is a space, touching runs such as Quartz's ligature objects join their word, review round 6; Form XObjects
  are read as their own blocks of lines, with their own resources or their parent's, cycles skipped, at most 8 deep,
  within the page's content budget — scanned books keep their OCR layer in them, review round 6; budgets per page and
  document), `clean(_:)`, `cp1252(_:)`. The rules are in the file's doc comment
  and pinned by `conformance/pdf/`; the Kotlin core ports them over its own parser, which follows CoreGraphics on
  damaged files (generations, cross-reference entries, the content stream's operand stack: SPEC «Implementation
  decisions», cores round 4) and is checked against CoreGraphics' verdict on a seeded mutation fuzz
  (`conformance/pdf/mutants.json`).
- `PDFBudget` (Lienzo's hostile-PDF budget): decompression worst case per filter chain (`worstCase(length:filters:)`),
  CMap byte/entry caps, resource-walk limits, `pageFits(_:)`, `canRender(_:)` (operator count ≤ 50 000 and images ≤
  64 Mpx), used before any page is drawn or scanned.
- `PageImageFormat` (png, jpeg); `PDFExporter.export(store:notebookId:pageIds:textDrawer:) throws -> Data` (vector:
  paper, ink, math as paths; PDF backgrounds drawn as vectors; text through the drawer, selectable; pages that fail
  `canRender` are left blank); `PageImageExporter.export(store:pageId:format:scale:textDrawer:)`,
  `render(_ list, assets:scale:opaque:textDrawer:) -> CGImage?` (≤ 64 Mpx), `encode(_:format:quality:)`.

### Additions for Lecturas (`@_spi(Lecturas)` and public; additive, Swift only so far)

Lecturas (`../lecturas`) reuses LibretaCore. These additions change nothing for Libreta (its defaults keep their
values) and are pinned by `LecturasAdditionsTests` and `LecturasSenderTests`:

- **A0 — SQLite SPI.** `SQLiteDatabase`, `SQLRow` (`string/int/int64/double/bool/blob/date`), `SQLValue`,
  `SQLBindable` and `SchemaMigrator.migrate(_:migrations:…)` are visible to `@_spi(Lecturas) import LibretaCore`
  (Libreta's own tests import the same way). Still internal to everybody else.
- **A1 — `PDFLimits`** (`maxBytes`, `maxPages`; `.libreta` = 500 MB / 2000 pages) and
  `PDFImporter.open(_ data:limits:)`, `open(url:limits:)` (memory-mapped), `inspect(document:limits:)`,
  `pageSize(_:)` (SPI). The existing `open(_:)`/`inspect(_:)` use `.libreta`.
- **A2 — `PDFExtractionSession`** (`PDFTextExtractor.session(document:limits:)`, `text(_ pageIndex)`,
  `lastPageTimedOut`, `cancel()`), `ExtractionLimits` (`perPageSeconds`, `perDocumentSeconds`, `perPageCharacters`,
  `perDocumentCharacters`; `.libreta` = today's budgets, `.lecturas` = 2 s per page, 600 s per document) and
  `PDFTextExtractor.pageTexts(document:limits:)` (SPI). Same extraction rules; only the budgets differ.
- **A3 — Positioned text** (`PDF/PDFPositionedText.swift`, public). `PDFTextExtractor.positionedText(document:
  pageIndex:limits:)` and `PDFExtractionSession.positioned(_ pageIndex)` → `PositionedPageText {text, quads:
  [[Double]?]}`: `text` is byte-identical to `text(_:)` (the geometry is computed beside the same operator walk and
  never changes the text) and `quads[i]` belongs to UTF-16 unit `i`: `[x1,y1,x2,y2,x3,y3,x4,y4]` = lower-left,
  lower-right, upper-right, upper-left of the glyph box in **displayed page space** (origin at the crop box's
  top-left, `/Rotate` applied, points, y down), or `null` for units the extractor inserted (line breaks, word spaces,
  the separators of a `TJ` gap). Rules (the Kotlin port must follow them literally):
  - Text rendering matrix `Trm = [Tfs·Th, 0, 0, Tfs, 0, Trise] × Tm × CTM` (row-vector convention, as
    `AffineTransform.concatenating`); `cm`, `TL`, `Ts`, `q`/`Q` (stack ≤ 1024; `Q` restores CTM, leading and rise, not
    the font, as the text walk), Form XObjects with their `/Matrix`; `Tm` only with six numbers.
  - Advance per glyph: `(w0 · Tfs + Tc + (Tw if the code is the single byte 32)) · Th`, `TJ` numbers move by
    `−n/1000 · Tfs · Th`. Widths: simple fonts `/Widths` (`FirstChar`…), else `/MissingWidth`, else the core-14 AFM
    width of the code's glyph name (`Generated/Core14Metrics.swift`, `scripts/core14-metrics.py`; a subset prefix
    `ABCDEF+` is ignored; Symbol / ZapfDingbats use their built-in encodings), else 500; Type 0 `/W` else `/DW`
    (1000); Type 3 widths × `FontMatrix[0]` × 1000.
  - Glyph box: x from 0 to the advance; y from `Descent` to `Ascent` of the `FontDescriptor` (÷ 1000) when sane
    (Ascent > Descent, both within ±2 em; Type 3: `/FontBBox` y range through `FontMatrix`), else 0.8 / −0.2 em. Vertical fonts (`WMode 1`,
    Identity-V): box x ∈ [−w0/2000, w0/2000] em, y ∈ [v − 1, v] with v = `DW2[0]/1000` (0.88), advance
    `W2`/`DW2[1]` (−1000) downwards.
  - A glyph whose text has n UTF-16 units splits its quad into n equal parts along the baseline. Text cleaning keeps
    quads aligned: a collapsed space run keeps its first quad, inserted units are `null`, a ligature U+FB00–FB06
    expanded to its letters splits its quad equally.
  - Display transform per `/Rotate` (crop box `(x0, y0, w, h)`): 0 → `(1, 0, 0, −1, −x0, y0 + h)`, 90 →
    `(0, 1, 1, 0, −y0, −x0)`, 180 → `(−1, 0, 0, 1, x0 + w, −y0)`, 270 → `(0, −1, −1, 0, y0 + h, x0 + w)`.
  - Numbers rounded to 0.01 **half away from zero**, `−0` → `0` (Kotlin: `Math.round` is half-up and
    `BigDecimal.setScale(2, HALF_UP)` on the double's decimal string is not the same thing; use
    `sign(x) · floor(abs(x) · 100 + 0.5) / 100`).
  Pinned by `LecturasReaderAdditionsTests` (Helvetica AFM widths, TrueType `/Widths` + descriptor + `Tc`/`Tw`, the
  four rotations, crop boxes, scaled forms with `Ts`/`Tz`, ligatures and astral characters through ToUnicode,
  vertical Identity-V, Type 3, inserted units) and by an oracle over every `conformance/pdf/files` page against PDFKit:
  ≥ 99 % of the glyph centres within 1 pt horizontally with PDFKit's centre inside our box vertically, ≥ 90 % of the
  edges within 1 pt (PDFKit's boxes are ink boxes for punctuation and old-style figures, ours are advance × font
  box, so an exact-edge comparison would test PDFKit, not us), and identical text for every page.
- **A4 — Outline and destinations** (`PDF/PDFNavigation.swift`, public). `PDFOutline.read(document:)` →
  `[PDFOutlineEntry {title, pageIndex?, point?, level, children}]` (≤ 10 000 entries, 16 levels, cycles cut; titles
  PDFDocEncoding / UTF-16 decoded, whitespace collapsed); `PDFOutline.topLevelCount(document:)`.
  `PDFDestinationResolver`: explicit arrays (`XYZ`, `Fit`, `FitH`, `FitV`, `FitR`, `FitB*`), names and strings through
  the catalog's `/Dests` dictionary and the `/Names /Dests` name tree (≤ 16 levels, ≤ 100 000 names), `/D` of
  dictionaries, `/Dest` or a `/GoTo` action, ≤ 4 indirections. `point` (displayed space) = (left ?? crop left,
  top ?? crop top) when the destination gives a left or a top coordinate, else nil.
- **A5 — Links** (public). `PDFLinks.read(document:pageIndex:)` → `[PDFLink {rect [x, y, w, h] displayed, target
  .page(PDFDestination) | .uri(String ≤ 2048) | .unsupported}]` (≤ 1 000 per page): `/Dest`, `GoTo`, `URI`, `Named`
  `NextPage` / `PrevPage` / `FirstPage` / `LastPage`. Libreta and Lecturas never open URIs.
- **A6 — Page labels** (public). `PDFPageLabels.read(document:)` → `[PDFPageLabelRange {startIndex, style D | R | r | A
  | a | none, prefix, first}]` (the `/PageLabels` number tree, ≤ 16 levels, ≤ 10 000 ranges, sorted, `St` ≤
  1 000 000), `label(_:pageIndex:) -> String?` (nil when no range covers the page), `roman(_:)` (≤ 4 999, else
  decimal), `letters(_:)` (A…Z, AA…ZZ, …; above 32 repeats, decimal). `json` / `init?(json:)` for storage.

- **A7 — `PDFMetadata.read(document:)`**: Info dictionary (title, author, subject, keywords, creator, producer;
  PDFDocEncoding / UTF-16 decoded) and the raw XMP packet (≤ 4 MiB) for the caller to parse.
- **A8 — `PDFPageFacts.facts(document:pageIndex:text:limits:)`**: letters on the page, image count and the largest
  image's share of the page (Lecturas' first-page-cover heuristic), within `PDFBudget`.

- **A10 — PDF object index and writer** (`PDF/PDFObjectIndex.swift`, `PDF/PDFObjects.swift`, public).
  `PDFObjectIndex.read(data:) throws -> PDFObjectIndex {trailer, size, startxref, lastSection (.table | .stream |
  .hybrid), pages [PageEntry {number, generation, dictionary, annots, mediaBox, cropBox, rotate}], verified, problems,
  hasEncryption}`: a bounded reader (last 4 KiB for `startxref`; classic tables — which win over `/XRefStm` in hybrid
  files —, `/Prev` chains of at most 64 sections, xref streams with `/W` `/Index`, Flate (zlib, ≤ 16 MiB raw and
  decoded) and PNG predictors, object streams; the page tree walked with inherited `MediaBox` / `CropBox` / `Rotate`, cycles and
  depth bounded, 10 000 pages at most; an indirect `/Annots` array read and inlined). `verified` is true only when every
  offset used pointed at `n g obj` (else `problems` says which; callers must not write an update then). Values are
  `PDFObject {null, bool, int, real (source text), string (bytes, hex flag), name, array, dict, ref}` with
  `PDFDictionary` (entries in source order; the subscript reads the first match, setting replaces it and drops
  duplicates). Hostile numbers never trap: an offset outside the file (negative `/Prev`, `/XRefStm`, table or
  object-stream offsets, overflowing sums) reads as "nothing there" and is reported; a subsection whose numbers would
  pass 2³¹ − 1 makes its section broken; a name's `#` takes exactly two hex digits. `PDFObjectWriter`: `number(_:)`
  (LibretaCore's 0.01 formatter, no exponent, `-0` → `0`, non-finite → `0`, magnitudes ≥ 10¹⁵ clamped to
  ±999999999999999),
  `serialize`, `string`, `indirectObject(number:generation:_:stream:)` (sets `/Length`); names escape `#XX` outside
  `!`…`~` and for delimiters; strings are literal with `\` escapes unless flagged hex or holding non-printable bytes.
  Pinned by `conformance/pdf/objindex.json` in both cores (`pdf.objindex` over `pdf/files/objindex-*.pdf` — table,
  xref stream with Flate + PNG predictors over an object stream with indirect `/Length`, hybrid with `/Prev`, broken
  table and object offsets, `/Prev` and page-tree cycles, a non-array `/Annots`, an unsupported xref filter, no
  `startxref`, `/Encrypt` — and over committed real-world fixtures; `pdf.objwriter`, `pdf.objnumber`,
  `pdf.objindirect`) and by `LecturasSenderTests` (including `testObjectIndexHostileNumbers`).
- **A11 — Archives for senders** (`Exchange/LibretaArchive+Senders.swift`, public).
  `exportPages(notebookId:pageIds:append:) -> Data` and `exportPages(…, to url:)` (atomic): `exportNotebook`'s format
  with only the given live pages (any other id `not_found`), in notebook order, plus the top-level `append` object
  (`ArchiveAppend {notebookKey, title, source, items [{pageId, key}]}`, validated first: keys `A–Z a–z 0–9 . _ : @ -`,
  notebook key ≤ 200, item keys ≤ 300, source ≤ 64, items exactly the exported pages in order, no repeated keys;
  messages «El archivo .libreta no es válido: append.…»). With every page and no `append` it is byte-identical to
  `exportNotebook`. `importNotebook(_ data:, folderId:, idPolicy: ArchiveIdPolicy)` with `.fresh`, `.preserve` and
  `.keepWhenFree` (every free id kept, taken ones replaced; timestamps kept; `idMap` old → new).
  `appendPages(fromArchive:into:idPolicy:) -> [String: String]`: the archive's pages after every page of the notebook
  (trashed ones included), with elements, assets and search rows, in one transaction; not an undo step.
  `createNotebook(id:title:cover:paper:firstPageId:) -> (notebook, firstPage)`: a notebook with a caller-chosen id
  (Lecturas' deterministic per-book notes notebook, D47) and first page id; `conflict` when either id is taken.
- **A12 — Permanent deletion** (public): `purgePages(_ ids:)` (refuses to remove every live page of a notebook: «Una
  libreta necesita al menos una página») and `purgeNotebook(_ id:)`: rows, search rows and operation log go at once,
  no Papelera; unreferenced assets are collected.
- **A13 — Operation-log scope** (public): `OperationLog(store:notebookId:sessionId:scope:)` with `scope: .full`
  (default, Libreta) or `.elementsOnly`: page add / delete / move / duplicate are refused with
  `OperationLog.pageOperationRefused` «Esta sesión solo cambia el contenido de las páginas»; in-place page changes
  (paper, bookmark: same page, same notebook and sort key, live before and after) and element operations are allowed.

Kotlin port status (Lecturas' Android core uses these):

- Done, A0–A13 (Libreta's conformance runners pin `pdf/positioned.json` (A3 through a session with Lecturas'
  limits), `outline.json`, `links.json`, `labels.json`, `session.json` (A2), `metadata.json` (A7), `facts.json` (A8),
  `objindex.json` (A10), `scenarios/export_pages.json`, `import_policy.json` (A11), `purge.json` (A12) and
  `log_scope.json` (A13) in both cores):
  - A1: `PdfLimits` is a class (`maxBytes`, `maxPages`; `PdfLimits.LIBRETA`), `PdfImporter.open(data | file,
    limits)`, `inspect(file, limits)`, and public page geometry `PdfImporter.pageSize / rotation / cropBox(file,
    pageIndex)`;
  - A2: `ExtractionLimits` (`LIBRETA`, `LECTURAS`), `PdfExtractionSession` (`PdfTextExtractor.session(file,
    limits)`: `text`, `positioned`, `cancel`, `lastPageTimedOut`), `pageTexts(file, limits)`;
  - A3: `PositionedPageText` with the CoreGraphics geometry rules (`PdfReading.kt`, `Core14Metrics` generated from
    the Swift table);
  - A4–A6: `PdfOutline.read / topLevelCount`, `PdfLinks.read`, `PdfPageLabels` (`PdfNavigation.kt`);
  - A7, A8: `PdfMetadata.read`, `PdfPageFacts.facts` (`PdfReading.kt`).
  - A11, in part: `LibretaStore.exportPages(notebookId, pageIds, append)` (bytes or an `OutputStream`, byte-identical
    to Swift's), `ArchiveAppend` and `createNotebook(id, title, …, firstPageId)` with caller-chosen ids
    (`Senders.kt`);
  - A12: `purgePages(ids)` and `purgeNotebook(id)` (`Senders.kt`).
  - A9: `PdfSource` (`PdfSource.bytes(array)`, `PdfSource.file(file)`: a `FileChannel` read through a 16 × 256 KiB
    LRU cache, reopened after `close()`), `PdfImporter.open(source, limits)`, `PdfFile` is `Closeable`, stream bytes
    are read when used (decrypted lazily), and `PdfComposer.compose(sources: List<PdfSource>, …)` copies pages
    without loading whole files. `LargePdfSourceTest` opens, reads text, outline and images of, indexes (A10) and
    composes from a 420 MiB PDF in a child JVM with `-Xmx256m` (`LIBRETA_SKIP_LARGE=1` skips it).
  - A10: `PdfObjectIndex.read(source: PdfSource | data: ByteArray)` (`PdfObjects.kt`): the Swift reader ported step
    for step (same bounds, same problems, same `verified`) over A9's random access, so a file larger than the heap is
    indexed without being loaded; `PdfObject` (`Null`, `Bool`, `Integer` (Long), `Real` (source text), `Str` (bytes,
    hex), `Name`, `Arr`, `Dict`, `Ref` (Long number and generation)), `PdfDictionary`, `PdfObjectWriter` (`number`,
    `serialize`, `string`, `indirectObject`) with byte-identical output; `PageEntry.number` / `generation` are `Long`.
    `PdfObjectIndex.parseObject(bytes)` (`@LibretaInternalApi`) parses one object for tests. Sources over 2 GiB are
    refused («El PDF es demasiado grande»). `PdfObjectIndexTest` mirrors the Swift unit tests.
  - The rest of A11: `importNotebook(data, folderId, idPolicy: ArchiveIdPolicy)` (`FRESH`, `PRESERVE`,
    `KEEP_WHEN_FREE`) and `appendPages(fromArchive, into, idPolicy)` (`Senders.kt`; a staging import whose pages move
    into the target; never restores a link).
  - A13: `OperationLog(store, notebookId, sessionId, scope = Scope.ELEMENTS_ONLY)`, the same refusal text.
  - The `.libreta` `link` object (`ArchiveLink.kt`; SPEC «Implementation decisions»), pinned by `scenarios/receive.json`.
  Exercised through Lecturas' Kotlin notes store (`NotesWritesTest`, Lecturas' conformance `notes/` files).
- Pending: nothing. Lecturas' own `notes/libreta/*.libreta` packages and `NotesWritesTest` (Lecturas SPEC CR11) still
  exercise A11/A12 from the consumer side.

---

## Kotlin port — `android/core` (package `dev.libreta.core`)

Same types and functions under Kotlin conventions; behavior pinned by the corpus (docs/ANDROID_NOTES.md has the file
map and the porting rules). Differences in shape, not behavior:

- Errors: `LibretaException(code: LibretaErrorCode, message, hint)` (a `RuntimeException`); `jsonObject` is the
  `{"error": …}` form. Codes have the Swift raw values (`not_found`, `invalid`, `io`, `database`, `conflict`).
- JSON: `JsonValue` (`Null`, `Bool`, `Num`, `Str`, `Arr`, `Obj`) with `stringValue`/`doubleValue`/`longValue`/…;
  `CanonicalJson.string/bytes/number`; models expose `json` and `Type.fromJson(json)` instead of `init(json:)`.
- Store operations are extension functions on `LibretaStore` (`store.createNotebook(…)`, `store.addElements(…)`,
  `store.importNotebook(…)`, `store.exportNotebook(id)`), each one transaction like in Swift. Streaming exchange:
  `store.exportNotebook(id, file: File)` / `exportNotebook(id, out: OutputStream)`, `store.importNotebook(file: File)` /
  `importNotebook(input: InputStream)` (the ByteArray forms run the same parser); `store.write { }` groups
  several. Receiving (Receive.kt): `store.openArchive(file | input | data, folderId)` → `ArchiveOpenResult.Imported` /
  `.Received` (`notebook`, `receive`), `store.receiveArchive(file | input | data, folderId)` →
  `ArchiveReceiveResult` (same fields, `firstAppendedPageId`, `message`), `store.notebookLinks()`,
  `store.receivedItems(notebookId)`. `LibretaStore(home: File, clock)` or `LibretaStore(LibraryLocation, clock)`; it is `AutoCloseable`.
  `OperationLog(store, notebookId, sessionId).perform(kind) { … }` returns `Result(value, record)`.
- `UInt64` values (grain seeds, element seeds) are `Long` (same bits); `PagePosition` is a sealed class
  (`Start`, `End`, `After(id)`, `Before(id)`); `NotebookFilter.InFolder(id)` is Swift's `.folder(id)`.
- Platform seams (installed by the app; JVM tests install their own): `ImageCodecs.codec: ImageCodec` (pixel decode /
  re-encode for image import), `MathTypesetter(engine: MathEngine)` + `MathTypesetter.shared` (MathJax in
  `androidx.javascriptengine`), `PdfImporter.thumbnailRenderer: PdfThumbnailRenderer` (photo cover of imported PDFs).
- PDF: `PdfImporter`, `PdfTextExtractor`, `PdfBudget` over `PdfDocument` (Lienzo's parser) instead of CoreGraphics;
  `store.importPdf(data | file: File, fileName, folderId)`, `store.insertPdfPages(data, notebookId, position)`.
  `PdfDocument` follows CoreGraphics on malformed files: page count = root `/Count` (integer, 1 … number of objects,
  which is the larger of the trailer's `/Size` − 1 and the highest object number of the cross-reference, free entries
  included), a cross-reference reached by `startxref` needs an integer trailer `/Size`,
  every page readable, no xref rebuild when `startxref` leads to a readable table, rebuild only from a `trailer` (or
  xref stream) naming the catalog, an exponent token (`1e5`) makes its object unreadable, a `/Contents` array with
  a non-stream part gives no text.
- `MemoryBudget` (Android heaps are small): `maxInMemoryBytes` = a third of the maximum heap; PDFs (import, PDFs
  carried by a `.libreta`, text re-indexing) larger than that are refused with `invalid` «… es demasiado grande para la
  memoria de este dispositivo» (hint «Abrilo en Libreta para Mac o iPad»), and an `OutOfMemoryError` while parsing
  one becomes that error instead of a crash.
  `PdfRenderBudget.canRender(data | file, pageIndex)` is `PDFBudget.canRender(_:)`: the app checks it before handing a
  page to `PdfRenderer` (a page that fails is drawn blank, as on Apple).
- Handwriting: `HandwritingLayout` (same functions; `metrics` returns a `Pair(baseline, xHeight)`, `CharBox(start,
  end, rect, isSpace)` with UTF-16 offsets, `Gesture.ScratchOut` / `Gesture.VerticalBar`), and the extension
  functions `OperationLog.replaceInkWithText(strokeIds, text, pageId, keepInk)` / `insertHandwriting(strokeIds,
  textElement)`.
- Not in `:core`: PDF / PNG / JPEG export and on-screen drawing (`PDFExporter`, `PageImageExporter`,
  `CGDisplayListRenderer` are CoreGraphics on Apple). The Android app draws the same display lists on a `Canvas` and
  writes PDFs with `android.graphics.pdf.PdfDocument`.
- Kotlin only: `PdfComposer.compose(sources, pages, out, title, checkCancelled)` — writes a PDF whose pages stack
  layers taken from other PDFs (`OutputPage(width, height, layers)`, `Layer(source, pageIndex)`): each layer becomes a
  Form XObject (the source page's content streams with its resources and transparency group, BBox = crop box, placed
  with the page's `/Rotate` as displayed); objects are copied once per source (cycles end, page tree links dropped, at
  most 500 000 objects); classic xref, Info with Producer «Libreta». The app uses it to export pages with a PDF
  background as vectors (paper under, the source page, ink and text over). It has no Swift counterpart and is not in
  the conformance corpus (CoreGraphics draws PDF backgrounds as vectors on Apple); `PdfComposerTest` covers it,
  including a check with Poppler's `pdftotext` when installed.

---

## CLI — `libreta`

`libreta list | show | new (notebook|folder|page|stroke|text|image) | import | export | render | search | undo-log |
undo | redo | check | version | mv | rm | restore | sync`, each with `--json` (one canonical JSON document on stdout) and `--home <dir>`
(default `$LIBRETA_HOME`, else the app's library). Notebook references: id, unique id prefix (≥ 4) or exact title;
pages: 1-based numbers. Errors: `{"error":{code,message,hint?}}` on stderr; exit 0 ok, 1 database, 2 usage, 3 not
found, 4 invalid, 5 io, 6 conflict. Writes that change pages or elements go through the operation log as session
`cli` (`new stroke --random N` is one operation; `new stroke` without `--color` uses the paper's default ink, or
#F4C842 for the highlighter, stored as the apps store it). `new text` typesets its formulas (`MathTypesetter.refreshIfNeeded`).
`mv <notebook|folder> (--folder F | --root)` moves a notebook (tried first) or a folder; `rm <notebook|folder>` moves it,
a folder with its subtree, to the Papelera (`trashNotebook`/`trashFolder`); `restore <id|title>` brings back an item
listed by `list --trash` (`restoreNotebook`/`restoreFolder`). They are library writes, not operation-log entries.
`import <file.libreta>` opens through `openArchive`: a package sent by another app (`append`) is received into its
notebook (`--json`: `{"notebook": {…}, "received": {"created", "appended", "skipped", "pages": [ids], "source"}}`; text:
`ArchiveReceiveResult.message`), any other file imports as before; `--as-new` forces a plain import; `--folder` only
places a notebook the receive creates.
`import` takes a `.libreta` or a PDF (by content or `.pdf` extension). `export` without `--pdf`/`--png`/`--jpeg`/`--format`
takes the format from `-o`'s extension (`.pdf`, `.png`, `.jpg`/`.jpeg`, `.libreta`; else `.libreta`), and refuses a
format that contradicts it (`invalid`, review round 6). `export --pdf [--page N | --pages 1-3,7]`,
`export --png|--jpeg [--page N] [--scale S]` and `render <notebook> [--page N | --cover] [-o file.png] [--json
[--items]]` draw through the CoreText text drawer (`Sources/libreta/Render/CoreTextBoxDrawer.swift`; formula
placeholders U+FFFC are never drawn as text, so exported PDFs carry the words only — the apps' copy does the same;
a formula that does not typeset is its TeX in red followed by MathJax's message, upright, as in the apps, round 6).
