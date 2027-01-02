# Conformance corpus

The Swift core (`LibretaCore`) and the Kotlin core (`android/core`) must behave identically. Every behavior both
implement is pinned here as input → expected output, and both runners must pass the same files byte for byte:

- Swift: `Tests/LibretaCoreTests/Conformance/` (`swift test --filter ConformanceTests`, `make conformance`).
- Kotlin: `android/core` tests (`make conformance-kotlin`; runner in `android/core/src/testFixtures/…/conformance/`,
  JUnit entry point `ConformanceTest`), plus an on-device run. Same fixtures, same functions, same comparison rules;
  the Kotlin runner never records. `math.*` runs the bundle's output cached in
  `android/core/src/test/resources/mathjax-cache.json` (the JVM has no JavaScript engine; see docs/ANDROID_NOTES.md).
  `make conformance-kotlin` also builds the Swift CLI and runs `CrossPlatformTest`: `.libreta` files and whole
  libraries written by one core are read by the other with identical results.

Expected files are recorded from the Swift core (`LIBRETA_CONFORMANCE_RECORD=1 swift test --filter
ConformanceTests`) and reviewed by hand before committing. Never re-record to make a failing Kotlin run pass:
fix the port. When a behavior changes on purpose, change both cores, re-record, review the diff.

## Layout

| Path | What |
| --- | --- |
| `schema.json` | The SQLite schema after migrations: `PRAGMA user_version`, every object of `sqlite_master` (name, type, table, exact SQL; FTS5 shadow tables excluded) and `PRAGMA table_info` of each table. The Kotlin core creates the same database. |
| `pure/*.json` | Pure functions: `{"cases": [{"fn", "in"}]}` → `pure/*.expected.json` `{"results": [{"fn", "out"}]}`. |
| `scenarios/*.json` | Library scenarios: `{"steps": [{"do", …}]}` run in order on a fresh library → `scenarios/*.expected.json`. |
| `assets/` | Binary inputs (`pixel.png` 4×3, `two-pages.pdf` 300×400 pt). Generated once, then committed: never regenerate. |
| `archives/basic.libreta` | Golden `.libreta` (canonical, fixed ids): import with ids preserved, export, compare bytes. |
| `ink/` | Ink: outlines, smoothing, eraser, lasso, shapes (see "Ink"). |
| `paper/`, `covers/`, `render/`, `math/`, `pdf/` | Paper geometry, covers, page display lists, MathJax, PDF import (see "Render, paper, covers, math, PDF"); `pdf/files/` are committed inputs. |
| `handwriting/` | «Escritura a texto»: grouping, placement, gestures and text edits (see "Handwriting"); `handwriting/files/hershey.json` is the committed handwriting input. |

## Comparison rules

- JSON values compare exactly (numbers as doubles: both cores must compute the same bits; see "Numbers").
- Errors are `{"error": {"code", "message"[, "hint"]}}`: code and Spanish message must match exactly.
  Codes: `not_found`, `invalid`, `io`, `database`, `conflict`.
- Object key order does not matter in comparisons (files are written with sorted keys).

## Pure functions

| `fn` | Input | Output |
| --- | --- | --- |
| `json.canonical` | `{text}` JSON text | canonical JSON text, or the strict parser's error (NFC-equal keys are duplicates; a string's leading U+FEFF is kept) |
| `json.number` | `{text}` a JSON number | its canonical text |
| `base64.isCanonical` | `{text}` | bool: padded standard base64, no whitespace |
| `sortkey.between` | `{a?, b?}` | key strictly between (null = open end) |
| `sortkey.betweenN` | `{a?, b?, n}` | n keys, evenly spread between |
| `sortkey.valid` | `{key}` | bool |
| `id.isValid` | `{id}` | bool |
| `stroke.encode` | `{points}` | `{base64, size}` of the LBS1 blob |
| `stroke.decode` | `{base64}` | `{points, pressureAbsent}` |
| `stroke.quantize` | `{points}` | points after an encode/decode round trip |
| `stroke.bounds` | `{style, points}` | element bounds of the stroke |
| `element.validate` | `{kind, data, stroke?}` | `{data, bounds}` normalized |
| `markdown.plain` | `{text}` | plain text indexed for search (includes hostile input: 40-deep links, bracket and `$` runs, private-use placeholders) |
| `title.sanitize` | `{text}` | sanitized title or null (empty) |
| `title.collationKey` | `{text}` | name-sort key |
| `title.sortByName` | `{titles}` | titles in name order (ids `id00`, `id01`… by position, createdAt 0); final sigma, NFC vs NFD ties |
| `paper.normalize` / `cover.normalize` / `background.normalize` | the JSON | normalized JSON |
| `paper.change` | `{paper, background, change}` | the page's paper after a paper change |
| `color.parse` | `{hex}` | `#RRGGBBAA` or null |
| `search.ftsQuery` | `{text}` | the FTS5 MATCH expression or null |

Points are `[x, y, pressure|null, tilt, azimuth, time]` (missing trailing values: pressure null, others 0).

Parts of the core other than storage add their functions in their own runner files
(`InkConformance.swift`, `RenderConformance.swift` on Swift; the Kotlin runner mirrors them) with prefixes
`ink.*`, `eraser.*`, `lasso.*`, `shape.*`, `paper.*` (but `paper.normalize`/`paper.change`), `cover.*` (but
`cover.normalize`), `render.*`, `math.*`, `pdf.*`.
Geometry outputs are rounded to 0.01 pt by the function itself, so the two cores can use their platform math.

## Scenarios

Each scenario starts from an empty library with a manual clock at 2026-11-30T00:00:00Z (1795996800000 ms); every
reading of the clock advances it 1 ms, and it advances 1 s before every step (`advanceDays` jumps whole days).
Timestamps are normalized away (below), so only orderings and the 30-day limits depend on it. Every step's output is recorded, errors included (a failing step
changes nothing and the scenario goes on).

References in steps: `"@label"` is the id stored by a step's `"as"`; `"@label/N"` is the Nth live page (1-based)
of notebook `label`; anything else is taken verbatim. Steps with `"session"` run through the operation log of that
session (`OperationLog.perform`) and output the operation record.

Before comparing, outputs are normalized: timestamps (`createdAt`, `updatedAt`, `openedAt`, `deletedAt`) become
`"@t"` (null stays null); every 16-character id becomes its label (`@label`) or `@id1`, `@id2`… by first appearance
in a walk of the output with keys in canonical order. Asset ids (sha256) are kept: they are content hashes.

Steps (`do`): `createFolder`, `renameFolder`, `moveFolder`, `trashFolder`, `restoreFolder`, `deleteFolderForever`,
`folders`, `createNotebook`, `renameNotebook`, `moveNotebook`, `setFavorite`, `setCover`, `setDefaultPaper`,
`duplicateNotebook`, `trashNotebook`, `restoreNotebook`, `deleteNotebookForever`, `markOpened`, `notebooks`
(`filter`: all, folder, favorites, recent, trash; `sort`: modified, created, name, manual), `notebook`, `addPage`,
`insertPages`, `duplicatePage`, `deletePages`, `restorePages`, `deletePagesForever`, `movePages`, `setBookmarked`,
`setPaper`, `setPaperAll`, `setPageText`, `pages`, `addElements`, `updateElement`, `removeElements`,
`replaceElements`, `bringToFront`, `elements` (with `bounds`), `elementsIn`, `undo`, `redo`, `undoLog`,
`importImage`, `storeFile`, `assets`, `search`, `trash`, `advanceDays`, `maintenance`, `exportNotebook` (asset
bytes summarized as `"<N bytes>"`), `exportBytes` (byte comparison with a file), `importArchive` (`archive` label,
`file`, `text` or `json`; `preservingIds`), `replaceInkWithText`, `insertHandwriting` (see "Handwriting"). The Swift implementation (`ScenarioRun.swift`) is the reference for the
exact parameters.

Scenarios added in the first review round (2026-12-09): `undo_sessions.json` (undo/redo across sessions: an op whose
rows another session changed since is refused with «Otro cambio impide deshacer» / «… rehacer» and discarded;
independent changes undo normally) and `exchange_assets.json` (`.libreta` imports streamed from bytes: carried images
that break the stored-image rules, unusual JSON escapes and key orders, damaged or truncated assets).

Fourth review round (2026-12-10): `undo_sessions.json` also covers undo/redo that would leave a notebook without live
pages (refused as a conflict); `trash_search.json` covers hits with the user's own « » and control characters: hits
carry `text`, `matches` (UTF-16 ranges) and the legacy `snippet`.

Fifth review round (2026-12-10): `undo_sessions.json` also covers undo/redo that would give a page or element a sort
key another live page of the notebook or element of the page holds now (refused as a conflict); `exchange.json`
imports sort keys over 4096 characters (refused) and adds pages beside a 4096-character key («Clave de orden demasiado
larga»); `trash_search.json` searches for a quote followed by a combining mark; `handwriting.json` (scenario) converts
to a text of zero-width spaces (blank, refused).

Sixth review round (2026-12-10): `trash_search.json` searches PDF text with one word per line and a text box with
`\r\n` / U+2028: a hit's `text` has no line breaks (one space per run), so the match is on the snippet's only line.
`pdf/pdf.json` adds `forms-*.pdf` (text inside Form XObjects: an OCR layer two forms deep with an Identity-H font and
invisible text, own vs inherited resources, cycles, nesting, the content budget) and `text-gaps-*.pdf` (runs on one
line joined or separated by the fonts' advance widths), written by `pdf/make-forms-text-pdfs.py`.

Third review round (2026-12-09): `exchange_math.json` (written by `make-exchange-math.py`, committed): math SVGs
over the reader's budget (600 levels deep, 100 001 elements) are dropped on `.libreta` import and on `addElements`;
5000 unmatched close tags are read in linear time and kept.

## Receiving (`scenarios/receive.json`, `archives/lecturas-*.libreta`)

docs/SPEC.md «Receiving notes from Lecturas» (LR1–LR8). Steps: `receiveArchive` and `openArchive` (`archive` label,
`file`, `text` or `json`; `folder`; `as` labels the notebook) output `ArchiveReceiveResult.json` (`notebook`, `created`,
`appendedPageIds`, `skippedCount`, `source`, `message`) or, for `openArchive`, `{"imported": …}` / `{"received": …}`;
`links` lists `notebook_links` (by key) and `received_items` (`notebookId`, `key`, `pageId`, in the order received;
`receivedAt` left out). The Swift steps live in `Tests/LibretaCoreTests/Conformance/ReceiveConformance.swift`, the
Kotlin ones in `android/core/src/testFixtures/…/conformance/ReceiveConformance.kt`.

The archives are written by `scenarios/make-receive.py` (by hand from the SPEC, so the corpus does not depend on
Lecturas; committed and reviewed, never regenerated to make a runner pass): `lecturas-a` (key K, 2 sheets with text,
ink and an image), `lecturas-b` (K, 3 sheets: one already received, one changed = new key, one new), `lecturas-page`
(K, «Enviar página actual» over page 2 of `pdf/files/latin.pdf`), `lecturas-other` (another key, empty
`append.title`). The script also writes `receive.json`: creation, re-send (nothing written), growth after pages the
user added, a changed sheet arriving as a new page, a user-deleted page not re-added, the linked notebook trashed
(a new one is created and relinked; the trashed one unchanged) and deleted forever, a recreated notebook receiving
keys the old one had, `folder`, duplicate/rename/move keeping the link, export without `append`, `openArchive`
dispatch, and every malformed `append` (error steps, nothing written). The last 27 steps pin the `link` object of
plain exports: an export of the linked notebook carries it, an unlinked copy and page exports do not, importing it
after the linked notebook is gone restores the link (a later send goes to the restored notebook), importing while a
live notebook holds the key imports it unlinked, and eleven malformed links are refused. `archives/library-v1.sqlite` is a library from
before schema version 2 (migration test in both cores). The packages Lecturas' own writer produces
(`../lecturas/conformance/notes/libreta/*.libreta`) are received by `ReceiveTests` (Swift and Kotlin) when that
checkout is present; the end-to-end test with the real Lecturas CLI lives in Lecturas (`make e2e-libreta`).

## Senders (`scenarios/export_pages.json`, `import_policy.json`, `purge.json`, `log_scope.json`)

docs/SPEC.md «Core additions for Lecturas», A11–A13. Steps (Swift `Conformance/SendersConformance.swift`, Kotlin
`conformance/SendersConformance.kt`): `exportPages` (`notebook`, `pages`, optional `append {notebookKey, title,
source, items [{page, key}]}`; `as` keeps the bytes as an archive label) → `{archive, canonical, sameAsExportNotebook}`
(the archive summarized like `exportNotebook`'s, whether its bytes are canonical JSON, whether they equal
`exportNotebook`'s); `importNotebook` (`archive` label, `file`, `text` or `json`; `folder`; `idPolicy` fresh |
preserve | keepWhenFree; `as`) → the import result plus `idMap`; `appendPages` (same sources, `into`, `idPolicy`) →
`{idMap}`; `idMap` is `[[old, new], …]` in archive order (notebook, pages, elements), because an object keyed by
generated ids would name them in an order that changes between runs; `purgePages {pages}`, `purgeNotebook {notebook}`
→ null; `createNotebookWithId {id, title, cover?, paper?, firstPageId?, as}` → `{notebook, firstPage}`; `openLog
{notebook, session, scope full | elementsOnly}` → `{scope}` starts the session that later steps naming it use.

- `export_pages.json`: pages out of order come back in notebook order with `append`; every page without `append` is
  `exportNotebook` byte for byte; one page; every `append` refusal (key syntax, source, item count, item order, item
  key, repeated keys); unknown, trashed and no pages; an old-style import ignores `append` and `receiveArchive` uses it.
- `import_policy.json`: `keepWhenFree` into a library without the ids (all kept), again (all new), `preserve` refused,
  `fresh`; partial keep after `purgePages` (the purged page and its element keep their ids, the rest are new) and full
  keep after `purgeNotebook`; `appendPages` after every page of the target (a trashed one included), its search rows
  moving along, and its refusals; `createNotebook` with chosen ids (custom paper), and its conflicts and invalid ids.
- `purge.json`: the last live page refused (with the hint), search rows and the Papelera untouched, undo of an
  operation whose page was purged refused («Otro cambio impide deshacer»), assets collected at once, trashed pages and
  notebooks purged, the operation log going with its notebook, unknown ids `not_found`.
- `log_scope.json`: an `elementsOnly` session records elements, paper and bookmark (and undoes / redoes them) and
  refuses add / delete / move / duplicate page with «Esta sesión solo cambia el contenido de las páginas»; a `full`
  session in the same notebook still adds pages.

Error messages that name an id use fixed ids (`createNotebookWithId`, `zzzzzzzzzzzzzzzz`), since generated ids inside
messages are not normalized.

## Numbers

Canonical JSON numbers (exports, `json.number`, error messages that quote a number): integral values with
magnitude below 1e21 print as integers (`-0` prints `0`); otherwise the shortest decimal that parses back to the
same double, laid out like ECMAScript `Number.prototype.toString` (`1e-7`, `0.000001`, `1e+21`). Kotlin: build
the digits from the shortest round-tripping representation (`Double.toString` gives it on the JVM) and re-layout.

## Ink (`ink/`)

`ink/*.json` (`{"cases": [{"name", "fn", "in"}]}`) → `ink/*.expected.json` (`{"results": [{"name", "fn", "out"}]}`),
run by `testInkCorpus` (`Tests/LibretaCoreTests/Conformance/InkConformance.swift`). Inputs are realistic synthesized
stylus recordings (240 Hz, minimum-jerk speed, hand jitter, pressure ramps, tilt and azimuth wobble, draw-and-hold
clusters; quantized like stored strokes), generated deterministically by `InkFixtureSynth.swift` when a file is
missing: handwriting (`l`, `e`, `a`, «hola»), a signature, pencil shading and writing, highlighter lines (horizontal,
vertical, with barrel roll), a marker curve, a fountain swash, a mouse (pressure-less) stroke, and hand-drawn shapes.

| File | Functions |
| --- | --- |
| `outlines.json` | `ink.outline` (every stroke × tool, dots, zero pressure, degenerate input; sparse circles, corners, S curves, a highlighter roll; a pencil pressure ramp with `probes: [[x, y]]` → `alpha` = `grainAlpha` there with the outline's grain, local pressure included), `ink.profile`, `ink.storedColor`, `ink.grain`, `ink.hitTest`, `ink.seed`; `highlighter-fast-roll` (a fast highlighter with roll whose merge distances once differed in the last bit between `hypot` implementations) |
| `budget.json` | `ink.budget {tool, points}` → `{step, wholeCommands, commands, cost, budgetedCost, outlineCommands}`: the render budget (`outlineCostBudget`) on scribbles, hatching and waves of thousands of points (written by `make-budget.py`, committed); `step` 1 = untouched |
| `smoothing.json` | `ink.smooth`, `ink.straightLine`, `ink.stabilize` (per-sample `changed`/`counts`, wet points, `finish()`) |
| `eraser.json` | `eraser.erase` (stroke / precise / highlighter-only over a page; `pieceGrains`: the pieces' pencil grain seeds), `eraser.split` (cuts, chisel extent, azimuth wrap, dropped tiny pieces, dots; pressure-less fountain strokes whose pieces keep the taper as pressure) |
| `lasso.json` | `lasso.select` (containment rules, filters, free-form and self-intersecting polygons), `lasso.tap`, `lasso.selectionBounds`, `lasso.transform` (matrix or `gesture`), `lasso.recolor`, `lasso.rewidth`, `lasso.duplicate`, `lasso.pasteboard` (round trip and errors; pencil copies carry `grain`), `ink.grainSeed {element}` (the style's `grain`, else the id's seed; invalid `grain` values); `lasso.transform` of images rotated by 90°/45° under non-uniform scales (scaled along the image's own axes) |
| `shapes.json` | `shape.fit` (each kind plus rejected scribbles; `in.expect` documents the intended kind), `shape.points`, `shape.hold`, `shape.transform` |
| `shapes_arrows.json` | `shape.fit` of arrows whose heads are 10–25 % of the shaft (jitter, diagonal, a 7 cm arrow with a 1 cm head) → `arrow`; a 5 % head → `line`; an 80 % one is no arrow (review round 3; barbs = the two vertices after the tip farthest from it; written by `make-shapes-arrows.py`, committed) |
| `eraser_shade.json` | `eraser.pieceAlpha {style, points, path, radius, probes}` (precise erasing along `path`) → for each probe, `whole` (`grainAlpha` in the whole pencil stroke's outline), `piece` (index of the piece that keeps it) and `pieceAlpha` (in that piece's outline): `whole` = `pieceAlpha`, so erasing never changes how pencil pressure and tilt look (review round 3; written by `make-eraser-shade.py`, committed) |
| `shapes_rounded.json` | `shape.fit` of rectangles drawn with rounded corners (squares and wide ones, rotated, counter-clockwise) → `rectangle`; a squircle, a stadium, a hexagon, an octagon, a house and an L shape stay polygons (review round 2; written by `make-shapes-rounded.py`, committed) |
| `shapes_thin.json` | `shape.fit` of lines drawn and retraced (closed but thinner than max(5 pt, 4 % of their length)) → `line` from the first sample to the farthest; a zigzag; thin ellipses and a 200 × 10 rectangle keep their kind (review round 5; written by `make-shapes-thin.py`, committed) |

Comparison differs from the other files: every number may differ by **0.02** (strings, booleans, nulls, keys and
array lengths must match exactly), because outlines go through `sin/cos/atan2/sqrt` that the JVM and Darwin may round
differently in the last bit. Outputs are rounded by the runner: geometry (points, path commands, bounds, params) to
0.01 pt (`round2`: half away from zero), pressure, opacity, grain scale/strength and grain samples to 0.0001. Paths are
`{"fill", "cmds": [["M", x, y], ["L", x, y], ["Q", cx, cy, x, y], ["C", c1x, c1y, c2x, c2y, x, y], ["Z"]]}`; outline
paint is `{color "#RRGGBBAA", opacity, blend, grain?: {seed, scale, strength, pressureSamples?}}` (`pressureSamples`:
the number of samples of the pencil's local-pressure field, when there is one). 64-bit seeds are 16-digit lowercase
hex strings. A tolerance is not a license: a structural difference (another command count, another selection, another
shape kind) is a bug in the port.

## Render, paper, covers, math, PDF (`paper/`, `covers/`, `render/`, `math/`, `pdf/`)

Same format as `pure/` (`{"description", "cases": [{"fn", "in"}]}` → `*.expected.json` `{"results": [{"fn", "out"}]}`),
run by `testRenderParts` (`Tests/LibretaCoreTests/Conformance/RenderConformance.swift`). Outputs compare **exactly**:
the functions round every coordinate themselves with `round2`.

**Display list JSON** (`DisplayListJSON`): `round2(v)` = `v·100` (one IEEE multiplication) rounded half away from
zero, divided by 100; non-finite → 0, −0 → 0 (Kotlin: not `Math.round`/`kotlin.math.round`, which round half up /
half even). Paths are strings `M0 70.87L595.28 70.87C…Q…Z` (no separator between a command and its first number,
one space between numbers, numbers printed as canonical JSON numbers). Items:
`{"fill": {d, rule, color, opacity, blend, grain?}}`, `{"stroke": {d, color, width, dash}}`,
`{"pdfPage": {assetId, pageIndex, rect}}`, `{"image": {assetId, frame, rotation, crop?}}`,
`{"text": {elementId, data}}` (the element's TextData JSON, unrounded), `{"label": {text, frame, size, color, weight}}`,
`{"clip": {d, rule, items}}`; a list is `{size, background, layers: {paper, background, highlighter, content}}`.
Large outputs are compared through `sha256` of their canonical JSON (lowercase hex; 16-digit prefixes per combination).

| File | Functions |
| --- | --- |
| `paper/paper.json` | `paper.colors {color}`; `paper.layout {paper, visibleRect?}` → `{size, lines: [[x1, y1, x2, y2, role]], dotCount, dots (first and last 6 as [x, y, r]), dotsSha256}`; `paper.items {paper, visibleRect?}` (14 400 pt dot and isometric pages: at most 100 000 dots; tiles get only what reaches them); `paper.itemsHash {templates?}` → the items of all combinations of the templates (default, the first 10: 320 combinations, 10 templates × 4 colors × 4 sizes × 2 orientations, no margin): per combination `"<lines>/<dots>/<sha256 prefix>"`, and the sha256 of the array of all of them (in template, color, size, orientation enum order). |
| `covers/covers.json` | `cover.variants {}`; `cover.size {paper, width}`; `cover.aspectFillCrop {image, target}`; `cover.render {cover (color defaults to the design's default), title, size, imageSize?}` → display list; `cover.renderHash {}` → every vector design × variant × title shown/hidden («Física II», 190 pt wide A4); long titles whose label font shrinks (13 → 10 px) so words are not broken. |
| `render/render.json` | `render.page {page: {paper, background}, elements: [{id, kind, data, points?}], options?: {includePaper, includeBackground, exclude, visibleRect}}` — stroke outlines are replaced by a rectangle over the element's bounds painted with the style's color (highlighters in the highlighter layer, with the blend `PageRenderer.highlighterBlend` gives: normal on dark paper without a background, else multiply), automatic ink resolved to the paper's default ink as the display list does: outlines themselves are pinned by `ink/`; the black, white, organic and yellow paper cases and the black paper with a PDF background pin both (review round 3); `render.transform {transform: [a, b, c, d, tx, ty], size, page}`; `render.round2 {values}`. |
| `math/math.json` | `math.spans {text}` → `[{tex, display, range: [from, to]}]` (UTF-16); `math.typeset {tex, display, size}` → MathCache JSON or `{"error": message}` (20 formulas, macros, mhchem, errors, empty, too long); `math.items {tex, display, size, origin, color}`; `math.svgItems {svg, width, height, depth}` (hand-written SVG: shapes, transforms, colors, arcs, garbage); `math.metrics {svg, size}`; `math.path {d}`; `math.transform {transform}` (6 numbers at 0.0001); `math.color {value}` (current color #010203); `math.refresh {text}`; `math.notice {text}` → the notice of a box with more than 500 distinct formulas, or null. |
| `pdf/render_budget.json` | `pdf.canRender {file, page}` (operator budget, forms counted per use, form cycles, inline images and free operators; false when the importer refuses the file or the page does not exist) and `pdf.inspect` of page trees that repeat one leaf up to `/Count`, and of trailers with a missing, real or small `/Size` (files written by `make-render-budget-pdfs.py`, committed). |
| `pdf/mutants.json` | `pdf.mutant {file, seed}` → `{inspect, pageTexts}` (each the value or `"error: <message>"`): a seeded mutation fuzz — both runners derive the same mutant from the seed (`PDFMutator` / `PdfMutator`: SplitMix64, 1–3 edits of replaced bytes, deleted or copied spans, cut tails) and must give CoreGraphics' verdict. 70 seeds × 6 fixtures. |
| `pdf/positioned.json` | `pdf.positioned {file, page}` → `{text, quads}` (A3 positioned text, `quads[i]` the 8 numbers of UTF-16 unit `i` or null) over `pdf/files/reader-*.pdf`: Helvetica without `/Widths`, TrueType with `/Widths` + descriptor + `Tc`/`Tw`, CID `/W` with a two-scalar glyph, U+FB01 and an astral character, Type3, `/Rotate` 90/180/270, a crop box, a scaled Form XObject with `Ts` and `Tz`, Identity-V, inserted units. |
| `pdf/metadata.json`, `pdf/facts.json`, `pdf/session.json` | `pdf.metadata {file}` (A7, `PDFMetadata.json` with `xmpBytes`), `pdf.facts {file, page}` (A8, `{letters, images, largestImageCoverage}`), `pdf.session {file, limits: "lecturas" \| "libreta"}` (A2, `{pageCount, pages}`: every page's `text` through one session, budget fixtures included) over committed `pdf/files/`. |
| `pdf/objindex.json` | A10: `pdf.objindex {file}` → `{trailer, size, startxref, lastSection, verified, problems, hasEncryption, pages [{number, generation, dictionary, annots, mediaBox, cropBox, rotate}]}` (`PDFObjectIndex.read`; `trailer`, `dictionary` and `annots` as `PDFObjectWriter` text) over `pdf/files/objindex-*.pdf` (written by `pdf/make-objindex-pdfs.py`, committed: classic table with inherited boxes and rotation, an indirect `/Annots` and stream `/Length`, reals, `#` names, hex strings and a duplicate key; xref stream with Flate + PNG Up predictor over a Flate object stream holding the pages and an `/Annots` array; hybrid update with `/XRefStm` and `/Prev`; broken table offsets; broken object offsets; a `/Prev` cycle; a page tree containing itself; a numeric `/Annots`; an ASCIIHex xref stream; no `startxref`; `/Encrypt`) and over committed real-world files, plus a file that is not a PDF; `pdf.objwriter {pdf}` (one object parsed by the index's lexer, written back, or the error), `pdf.objnumber {n}` (`PDFObjectWriter.number`), `pdf.objindirect {number, generation, pdf, stream?}`. The Kotlin runner reads the files through `PdfSource.file` (A9). |
| `pdf/outline.json`, `pdf/links.json`, `pdf/labels.json` | `pdf.outline {file}` (A4), `pdf.links {file, page}` (A5), `pdf.labels {file}` → `{ranges, labels}` (A6), `pdf.roman {n}`, `pdf.letters {n}` over `reader-navigation.pdf`. The `reader-*.pdf` inputs are written by `LecturasReaderConformance` (Swift tests) when recording and missing, then committed. |
| `pdf/pdf.json` | `pdf.inspect {file}`; `pdf.pageTexts {file}`; `pdf.usableTitle {title}`; `pdf.notebookTitle {title, fileName}`; `pdf.clean {text}`; `pdf.glyphText {name}`; `pdf.decodeSimple {encoding, bytes}`; `pdf.parseCMap {cmap, composite, maxEntries?, decode}` → `{entries, codeBytes, cut, text}`; `pdf.worstCase {length, filters}`. |

**Math.** Both cores run the same bundle, `shared/mathjax/mathjax-tex-svg.js` (MathJax 3.2.2, built by
`shared/mathjax/build.sh`; its sha256 is in `shared/mathjax/VERSION`), and call `LibretaMath.typeset(tex, display)`,
which returns `{"svg"}` or `{"error"}`. The SVG strings must be byte-identical; metrics come from the root viewBox
(1/1000 em: width = w/1000·size, height = −y/1000·size, depth = (h + y)/1000·size, each `round2`-ed). Error messages
are MathJax's, plus «Fórmula vacía» (blank TeX) and «Fórmula demasiado larga» (more than 20 000 UTF-8 bytes).

**Covers.** Patterns are seeded with SplitMix64 (state = FNV-1a 64 of the UTF-8 of `"<design>|<#RRGGBB>"`; `next()` =
the top 53 bits × 2⁻⁵³). Trigonometry uses the literal constants in `CoverRenderer.swift` (16-entry unit-circle table,
√2, 160° gradient direction), never `sin`/`cos`, so the lists match exactly. The title label's height (one or two
lines) comes from an estimate of 0.55 em per Unicode scalar (no font metrics); platforms wrap and ellipsize the text
inside the label frame.

**PDF.** `pdf/files/` holds the inputs, generated once by `PDFFixtures` (`Tests/LibretaCoreTests/RenderTestSupport.swift`,
a small hand-written PDF writer, plus CoreGraphics for the encrypted ones) and committed: never regenerate them (the
Kotlin core reads the same bytes). They cover Td/TD/T*/'/"/Tm/TJ line and word breaking, windows-1252, Mac OS Roman,
Adobe standard and `/Differences` encodings, the defaults of fonts without `/Encoding` (TrueType → windows-1252,
others → standard), Type0 fonts with and without ToUnicode (bfchar, bfrange with increments and arrays, Flate), the
CMap entry budget, inherited resources, a missing font, page boxes with `/Rotate` (90, 180, −90, 45 = ignored), an
inherited media box, degenerate boxes, a decompression bomb page, user-password and owner-password-only encryption,
2001 pages and a file that is not a PDF. `malformed-*.pdf` (written by `scripts/make-malformed-pdfs.py` on 2026-12-09, committed) pin
the malformed-file policy both cores share, which is CoreGraphics': a bad or negative `startxref` is rebuilt from a
`trailer`, a file without one (or with a readable xref whose offsets are wrong, or truncated) cannot be opened; page
count = the root `/Count` (missing, 0, negative, real or above the object count → cannot be opened; below the leaves →
the first pages; the object count is the larger of the trailer's `/Size` − 1 and the highest object number of the
cross-reference, free entries included, so a tree repeating one leaf opens up to that many pages); a cross-reference
reached by `startxref` whose trailer has no integer `/Size` → cannot be opened (a rebuilt one needs none); a `Kids` cycle, a missing or non-page kid among the counted pages, or an exponent token (`1e5`,
`9e1`) in a page dictionary → cannot be opened; huge plain numbers clamp to 14 400 pt; `/Rotate 45` = 0; a `/Contents`
array with anything but streams → the page has no text. Review round 3 (`conformance/pdf/make-malformed-leaf-pdfs.py`,
committed): a kid is a page when it is `/Type /Page` with a dictionary `/Parent` (its `Kids` ignored), or has no `Kids`
array, is not `/Type /Pages` and has a dictionary `/Parent` (`/Type /Font` or `/XObject` included); a `/Type /Page`
without one, or with `/Parent` null, an integer, an array or a dangling reference → cannot be opened; `8 -0 R` and `8 +0
R` resolve; damaged or truncated Flate content keeps the text inflated before the damage; an `/Encrypt` that is not a
well-formed standard handler (dangling, null, an integer, an unknown filter) is ignored. Review round 4
(`conformance/pdf/make-malformed-round4-pdfs.py`, committed; `malformed-fuzz-m*.pdf` are the review's fuzz mutants that
differed): a reference finds an object not read yet only with its cross-reference entry's generation (the header's
generation and number are not checked; an object already read is found by number); an entry that is not `offset gen
n|f` with generation 0…65535 makes the table unreadable (rebuilt); a rebuilt table only takes `n g obj` standing on its
own; a repeated key → the last one; a non-name key, a stray delimiter or brace, an unterminated dictionary, array or
hex string, or a bad hex digit makes an object unreadable; the crop box is not clipped to the media box and a box that
is not four numbers is skipped for the nearest ancestor's; content streams keep CoreGraphics' operand stack
(`content-stack-*.pdf`: leftovers carry over, failed number pops keep the operand, failed string/array pops take it, an
operator inside an array drops it through the next `]`, a hex string ends at its first bad digit). The extraction rules (decoding, line breaks relative to the font size,
cleaning, budgets) are the doc comment of `PDFTextExtractor.swift`; the size and title rules are in
`PDFImporter.swift`. The Kotlin core implements them over its own parser (Lienzo's `PdfReader`). Review round 5
(`conformance/pdf/make-text-objects-pdfs.py`, committed; `libreta-export-gauss.pdf` is a page exported by Libreta's own
PDF exporter): a text object (`BT`) placed on the line the previous one ended on continues that line after one space
(Quartz writes one object per word, CoreGraphics one per style run); a new line only when its baseline moves by more
than the line-break tolerance.

## Handwriting (`handwriting/`)

`handwriting/handwriting.json` (`{"cases": [{"name", "fn", "in"}]}`, written by `handwriting/make-cases.py`) →
`handwriting.expected.json`, run by `testHandwritingCorpus` (`Tests/LibretaCoreTests/Conformance/HandwritingConformance.swift`;
Kotlin `HandwritingConformance`), compared like `ink/` (numbers within 0.02, everything else exactly; geometry
rounded to 0.01 pt). The handwriting is `handwriting/files/hershey.json`: «hola mundo», «ecuación de segundo grado» and
«mañana a las 10» written with the public-domain Hershey Script single-stroke font plus seeded jitter and pressure (the
same file as the apps' Vision / ML Kit fixtures; notice inside). Block capitals (review round 5: «T», «L», «TL», «HI»,
«EF», «1 = 1», «10 - 11», with and without ruled paper) are drawn by `caps()` in `make-cases.py`: their bars stay in
the letter's line and out of its metrics.

Stroke inputs: `phrases: [{phrase, dx?, dy?, prefix?, tool?}]` (one stroke per fixture stroke, ids `<prefix><NN>`,
default prefix `p<phrase>s`, ballpoint) and/or `elements` (as in `ink/`). Character boxes: `boxes: [[start, end, x, y,
w, h, isSpace]]` (UTF-16 offsets) or `grid: {advance, height, x?, y?}` (one box per UTF-16 unit of `text`; a line break
starts the next row and has no box).

| `fn` | Input | Output |
| --- | --- | --- |
| `handwriting.lines` | strokes | `[{strokeIds, words, bounds, baseline, xHeight}]` |
| `handwriting.metrics` | `{points}` | `{baseline, xHeight}` |
| `handwriting.placement` | strokes, `paper`, `inkBounds?` | `{x, baseline, size}` or null |
| `handwriting.fontSize` / `handwriting.snappedBaseline` | `{xHeights}` / `{paper, baselines}` | arrays |
| `handwriting.convertedText` | `{text, placement, paper}` | TextData JSON |
| `handwriting.textFrame` | `{placement, inkBounds, paper, textWidth, firstBaselineOffset, keepInk}` | rect |
| `handwriting.startsNewRegion` | `{pending, baseline, xHeight, points}` | bools |
| `handwriting.writePhrase` | strokes | per stroke after the first: does it start a new region given the pending ink before it |
| `handwriting.gesture` | `{points}` or strokes | `{kind: scratchOut, rect}` / `{kind: verticalBar, x, minY, maxY}` / null (per stroke for strokes) |
| `handwriting.reversalSpans` | `{values, hysteresis}` | spans |
| `handwriting.scratchingOut` / `handwriting.splittingOrJoining` | `{text, boxes or grid, scratch}` / `{text, boxes or grid, x, minY, maxY}` | new text or null |
| `handwriting.insertionIndex` | `{text, boxes or grid, points}` | UTF-16 offsets (null without boxes) |
| `handwriting.inserting` | `{text, source, mode, index?}` | new text |
| `handwriting.escapingMarkdown` / `handwriting.characterAccuracy` | `{text}` / `{recognized, expected}` | string / number |

`scenarios/handwriting.json` pins the two operations (steps `replaceInkWithText {notebook, session, page, strokes,
data, keepInk?, as?}` and `insertHandwriting {notebook, session, element, strokes, text, index?}`, which inserts `text`
with `handwriting.inserting` first): one `edit-text` step each, the text takes the ink's z position (on top when the
ink is kept), undo restores the ink exactly, and invalid inputs (no strokes, repeated ones, a text box or a stroke of
another page, blank text, a target that is not a text box) change nothing.
