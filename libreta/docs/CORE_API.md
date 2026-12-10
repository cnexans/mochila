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
- `LibretaVersion.current` ("0.1.0"), `.schema` (migrations count), `.exchange` (`.libreta` version, 1).

## Geometry and graphics — `Geometry/`

`Point`, `Size`, `Rect {x, y, w, h; minX…maxY; json; bounding(_:); union; intersects; contains; insetBy; outsetBy;
extentStable}`, `AffineTransform {identity, translation, scale, rotation, concatenating, apply, scaleFactor}`,
`RGBAColor (init?(hex: "#RRGGBB" | "#RRGGBBAA"); hex → "#RRGGBBAA" uppercase; hexRGB)`, `PathCommand`, `FillRule`,
`VectorPath (polygon(_:), controlBounds)`, `BlendMode (normal, multiply)`, `GrainTexture {seed, scale, strength}`,
`Paint {color, opacity, blend, grain}`, `LineStyle {color, width, dash}`. These are the vocabulary of display lists.

## Model — `Model/`

- `PaperSpec {template, color, size, orientation, margin, width, height}` — `PaperTemplate` (blank, ruled-narrow,
  ruled-medium, ruled-wide, grid-5, grid-10, dots, cornell, staff, isometric), `PaperColor` (white, organic, yellow,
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
  is standard and padded. Same library state → same bytes on every platform.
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
  elementCount, assetCount, idMap}` — validates everything before writing (format, version ≤ 1, caps: 1 GiB, 10 000
  pages, 1 000 000 elements, 10 000 assets, 500 MB per asset; every page/element/asset; sha256 of every asset;
  referenced assets present in the file or already in the library), then writes in one transaction: a new notebook
  (last in its folder) with new ids, keeping page and element timestamps. `preservingIds` keeps the file's ids and
  notebook timestamps (restore, conformance): ids must be well-formed and unused. Errors are Spanish, e.g.
  `El archivo no es una libreta válida (.libreta): no es JSON válido`, `El archivo .libreta es de una versión más
  nueva (2)`, `El recurso … está dañado (su sha256 no coincide)`.
- `LibretaArchive` constants: `format`, `uti` (`dev.libreta.notebook`), `mime` (`application/vnd.libreta+json`),
  `fileExtension`, caps.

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
  `Metrics` (mm), `pointsPerMillimeter`, `kappa`, `circlePath`, `appendCircle`.
- Geometry in mm × 72/25.4: ruled rules at 25 mm + k·spacing (6 / 7.1 / 8.7 mm) while ≤ H − 12 mm, margin line at
  x = 25 mm; grids centered on the page (grid-10: 5 mm lines, every other one minor); dots r 0.35 pt on the centered
  5 mm lattice; Cornell header 25 mm, summary H − 50 mm, cue column 63 mm (no rules); staff 10 staves portrait /
  6 landscape (5 lines 2 mm apart, 20/15 mm top/bottom, 15 mm sides); isometric dots with rows 5·√3/2 mm apart,
  odd rows shifted half a step. Widths: rule 0.5, margin 0.75, grid 0.4, gridMinor 0.25 (lines color at alpha 128),
  staff 0.5, cornell 0.75. Pinned by `conformance/paper/` (all 320 combinations hashed).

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
  several. `LibretaStore(home: File, clock)` or `LibretaStore(LibraryLocation, clock)`; it is `AutoCloseable`.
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
undo | redo | check | version`, each with `--json` (one canonical JSON document on stdout) and `--home <dir>`
(default `$LIBRETA_HOME`, else the app's library). Notebook references: id, unique id prefix (≥ 4) or exact title;
pages: 1-based numbers. Errors: `{"error":{code,message,hint?}}` on stderr; exit 0 ok, 1 database, 2 usage, 3 not
found, 4 invalid, 5 io, 6 conflict. Writes that change pages or elements go through the operation log as session
`cli` (`new stroke --random N` is one operation; `new stroke` without `--color` uses the paper's default ink, or
#F4C842 for the highlighter, stored as the apps store it). `new text` typesets its formulas (`MathTypesetter.refreshIfNeeded`).
`import` takes a `.libreta` or a PDF (by content or `.pdf` extension). `export` without `--pdf`/`--png`/`--jpeg`/`--format`
takes the format from `-o`'s extension (`.pdf`, `.png`, `.jpg`/`.jpeg`, `.libreta`; else `.libreta`), and refuses a
format that contradicts it (`invalid`, review round 6). `export --pdf [--page N | --pages 1-3,7]`,
`export --png|--jpeg [--page N] [--scale S]` and `render <notebook> [--page N | --cover] [-o file.png] [--json
[--items]]` draw through the CoreText text drawer (`Sources/libreta/Render/CoreTextBoxDrawer.swift`; formula
placeholders U+FFFC are never drawn as text, so exported PDFs carry the words only — the apps' copy does the same;
a formula that does not typeset is its TeX in red followed by MathJax's message, upright, as in the apps, round 6).
