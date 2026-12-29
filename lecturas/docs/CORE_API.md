# LecturasCore — API

LecturasCore is the platform-independent core of Lecturas (Swift; the Kotlin core mirrors it, pinned by
`conformance/`). It reuses LibretaCore (`../libreta`) through `@_spi(Lecturas) import LibretaCore` for the SQLite
wrapper, migrations, canonical JSON, ids, PDF open/inspect/text/metadata/facts and reader geometry (Libreta additions A0–A8: positioned text A3, outline A4, links A5, page labels A6).
Errors are `LibretaError` (codes `not_found`, `invalid`, `io`, `database`, `conflict`; Spanish messages).

## Library (`Storage/`, `Library/`)

| API | What |
| --- | --- |
| `LecturasLocation` | `root`, `databaseURL` (`lecturas.db`), `booksURL`, `coversURL`, `notesURL`, `tmpURL`, `outboxURL`, `bookURL(fileName:)`, `bookPath(fileName:)` (NFC bytes, for `rename(2)`), `coverURL(bookId:)`; `resolve(environment:)` ($LECTURAS_HOME, else App Support/Lecturas), `resolveForCLI(home:)` (D44) |
| `Library(location:clock:maintenance:)` / `Library(home:)` | opens (creates) a library, runs `LecturasSchema.migrations`, cleans `tmp/`; `schemaVersion`, `dataVersion()`, `integrityCheck()`, `foreignKeyCheck()`, `notesStore()` (LibretaStore in `notes/`) |
| `books(filter:sort:reverse:limit:)`, `book(id:)`, `requireBook`, `book(sha256:)`, `facetCounts(filter:)` | listings (`BookFilter`: categories OR, lengths OR, tags AND; `BookSort`: titulo, autor, anio, agregado, leido, paginas) |
| `edit(_:_: BookEdit) -> BookEditResult` | ficha / `lecturas edit`: validation, ISBN warning, rename of the stored file (`renamedFrom`) |
| `apply(bookIds:category:addTags:removeTags:)` | one category and tags for many books |
| `categories()`, `createCategory`, `renameCategory`, `deleteCategory`, `findCategory`, `requireCategory` | 8 built-ins with fixed ids (L9) |
| `tags()`, `tagSuggestions`, `createTag`, `renameTag(_:to:merge:)`, `deleteTag`, `deleteUnusedTags`, `findTag`, `requireTag` | tag keys per D6 |
| `setProgress(_:locator:fraction:chapter:)`, `setFinished`, `markOpened`, `continueReading` | progress (D21) |
| `markDeleted`, `restore`, `pendingDeletions`, `purge`, `purgeDeleted`, `remove` | undoable delete (D16) |
| `coverLayout(_:variant:)`, `setCover(_:_: CoverChange)`, `setCover(_:fromPage:)`, `setCover(_:image:)` | cover overrides |
| `check(deep:repair:) -> [CheckProblem]` | D52; also `file-name-form` (stored name not NFC, repaired by renaming; R10). `CheckProblem.kindLabel(_:)` names a kind in Spanish for human output (RC10) |
| `BookRef.resolve(library, ref)` | CLI `<libro>` resolution (id, file name, title, then every word in title + author in any order, R13) |
| `bookmarks/highlights/markerStrokes/markerStrokeCount/stickyNotes/sheets(bookId:)` | read side of annotations (implemented; writes are Notes/ stubs) |

## Import (`Import/`, `Metadata/`, `EPUB/`, `Covers/`)

- `Importer.run(library, paths:, options: ImportOptions, progress:, isCancelled:) -> [ImportResult]` — the whole
  pipeline of SPEC «Import pipeline» (walk, detect, dedupe by sha256, metadata, pages/TOC, cover, clone + verify +
  fsync + rename, one transaction). `ImportResult.status` (`added`, `skipped`, `rejected`, `failed`, `cancelled`,
  `loading`), `.label` (Spanish row text), `.json`; `ImportSummary.header` (`Format.batchHeader(files:added:skipped:
  failed:rejected:)`, «· r rechazados» on its own, CR2). `SystemErrorText.spanish(error)` turns Foundation / POSIX
  errors into Spanish text (CR2; Kotlin: the JVM's file exceptions). `ImportOptions` carries the
  `PageRasterizer` and `ImageDecoder` (Apple: `CGPageRasterizer`, `CGImageDecoder`; D7).
- `BookMetadata` (normalized), `XMPMetadata.parse`, `PDFBookMetadata.read(document:text:)`, `EPUBPackage` (container,
  OPF, manifest, spine, guide, cover rules, DRM check, `tocTopLevelCount()`), `EPUBText.blocks(of:)`,
  `EPUBText.estimatedPages(letters:)`.
- Rules: `MetadataRules`, `ISBN` (normalize, isValid, find, forImport, forEdit, twins), `AuthorList` (split, surname,
  isJunk), `FilenameParser.parse`, `FileNaming` (name, sanitize, numbered, `move` and `rawNames` for NFC names, R10),
  `CoverRules.looksLikeCover(letters:largestImageCoverage:ink:)`, `needsInk`, `inkCoverage(_ CGImage)` (R7),
  `BookMetadata.completed` (weak embedded titles, R5).
- Covers: `CoverPalette` (entries, `automaticIndex`, `color(title:colorId:)`), `FocusTint.background`, `FontMetrics`
  (generated tables), `CoverClusters`, `CoverLayout.make(title:author:showAuthor:colorId:variant:)` + `.json`
  (variants `full` / `compact`, D10, L3; long words break at `SpanishHyphenation.breaks(_ clusters:)`, short titles
  try 150/135 or 165/148 first, CR3), `CoverImages.jpeg/meanColor`.
- Estante: `ShelfLayout.spine(title:pageCount:coverColor:scale:)` (thickness, height, band, background, ink,
  `showsAuthor`), `ShelfLayout.Metrics` (`.regular`, `.compact`, `.forWidth`, `padding`, `faceHeight`, `rowHeight`) and
  `ShelfLayout.rows(_:width:metrics:featured:)` → rows of `Item` (`placement` standing / leaning / stacked / faceOut,
  `x`, `y`, `width`, `height`, colors), each with `.json`; `background(_:)`, `ink(on:)`, `leanDegrees`
  (Kotlin: `ShelfLayout` with the same members).

## Text and search (`Search/`)

- `Indexer(library:owner:)`: `releaseStaleClaims()`, `claim(_:)`, `claimNext()`, `index(_:progress:isCancelled:)`,
  `runAll(progress:isCancelled:)`, `requeue(_:)`. Claims per D9; 25 units per transaction; `none` when ≥ 90 % of the
  units have < 20 letters (such books are never text hits of `Search.run`, CR1).
- `Search.run(library, query:filter:bookId:limit:) -> SearchResults` (`metadata`, `text`, `textPages`, `textBooks`,
  `textCapped`, `shortQuery`, `notes`, `textHeader`); the recency path makes snippets only for the returned units
  (`Search.recencyRows`, R3); `SearchQueryBuilder` (terms, allTerms, phrase, `parse` → `Parsed` {terms, phrases,
  loose}: balanced `"…"`, «…», “…”, „…“ make exact phrases (RC4), `quoted`, searchesText); EPUB text hits carry
  `chapter` (the first outline entry of the first two levels in that spine item, else the chapter at its start; RC5);
  `SearchPreview.rows(_:rows:perBook:)`; `Search.parseSnippet`.

## Interchange (`Exchange/`)

- `LecturasArchive.export(library, bookId:to:)` (deterministic bytes), `manifest(library, bookId:)`,
  `importArchive(library, from:merge:)` → `(.imported | .merged, Book)`; validation of every rule before writing.
- `ZipWriter` (stored, deterministic), `ZipReader(url:limits:what:)` (bounded; `read`, `stream`, `entry`),
  `ZipLimits.epub` / `.lecturas`, `CRC32`. `XMLReader.parse` (bounded, no DTDs, HTML5 entities).

## Reader (`Sources/LecturasCore/Reader/`)

Everything the reader needs that must behave the same on Apple and Android: geometry, selection, anchors, labels,
outline, in-book search and the EPUB sanitizer / text map / locators. Pinned by `conformance/reader/*.json` over the
fixtures in `conformance/reader/files/` (built by `scripts/corpus/make-reader-fixtures.py`). Decisions R1–R16 in
docs/SPEC.md «Implementation decisions (reader half)».

**Open books** (not thread-safe; one instance per reader, used from one queue)

| API | What |
| --- | --- |
| `PDFBook(url:)`, `PDFBook(library:bookId:)`, `PDFBook(document:)` | a PDF through LibretaCore's `PDFExtractionSession` (A2) with `Importer.pdfLimits`; `pageCount`, `positionedText(page:)` (1-based, LRU of 12 pages), `text(page:)`, `pageSize(page:)` (displayed size: crop box, `/Rotate`), `outline()` (A4), `links(page:)` → `[ReaderLink]` (A5: `rect` [x,y,w,h] in displayed space, target `.page(n, x:, y:)` / `.uri` / `.unsupported`), `pageLabelRanges()` (A6), `cancel()` |
| `EPUBBook(url:)`, `EPUBBook(library:bookId:)`, `EPUBBook(package:)` | `spine` (linear items, L1), `obfuscated` (font paths of `encryption.xml`), `document(_ index) -> SanitizedDocument` (LRU of 8; the placeholder when unreadable), `letterCounts()`, `locator(spine:bodyOffset:) -> Locator`, `bodyOffset(_ locator) -> Int?`, `spineIndex(path:)`, `resolve(href:base:) -> Locator?` (links and TOC targets: `#id` → that element's first text position), `outline()` (nav, else NCX), `spineSections()` (no-TOC fallback: first heading or «Sección n»), `serve(path:) -> (Data, mediaType)?` (the private scheme: sanitized XHTML / CSS / SVG, other manifest items as stored, nil = empty 404 for non-manifest paths and obfuscated fonts) |

**PDF text, selection, anchors**

| API | What |
| --- | --- |
| `PositionedText` | `text` (= `page_text.text`) and `quads: [[Double]?]`, one per UTF-16 unit, `[x1,y1,…,x4,y4]` = lower-left, lower-right, upper-right, upper-left of the glyph box in displayed page space (points, origin top-left, y down; nil for units the extractor inserted). `isEmpty` (no geometry: scanned page → `pdf-rect`), `json` |
| `TextSelection.positionedText(library:bookId:page:)` | opens the book for one page (readers keep a `PDFBook`) |
| `TextSelection.index(in:at:nearest:)` | the unit under a point: smallest containing box, lowest index; else (with `nearest`) the box at the smallest vertical, then horizontal distance |
| `TextSelection.range(in: PositionedText, from:to:)` | D32: units under the drag ends in text order, extended to whole words (letters, numbers, marks), whitespace trimmed, clamped to 4 000 scalars keeping the drag-start side |
| `TextSelection.range(in: String, from:to:)` | the same rules on any text (EPUB body text, tests) |
| `TextSelection.word(in:at:)` | long-press word (nil on spaces / punctuation) |
| `TextSelection.lineQuads(in:range:)` | one quad per visual line (R4), rounded to 0.01 |
| `TextSelection.epubRange(in:from:to:)` | EPUB selection: paginator points → text-map offsets → the D32 rules → points |
| `HighlightAnchor.pdf(page:text:range:)` | a `pdf` anchor (quote, ≤ 32-scalar prefix/suffix, line quads) |
| `HighlightAnchor.epub(spine:document:range:)` | an `epub` anchor from a body range (D26 points) |
| `anchor.reanchored(pageText:)`, `reanchored(in: PositionedText)`, `reanchored(in: SanitizedDocument)` | re-anchoring on load (offsets whose text equals `exact` win; else the unique best prefix/suffix occurrence, `changed`; else unchanged); the positioned form recomputes quads |
| `anchor.bodyRange(in:)` | an EPUB anchor's body range |

**Labels, formats, outline**

| API | What |
| --- | --- |
| `PageLabels.read(document:) -> JSONValue?` | `books.page_labels_json`: A6 ranges, nil when none or every label equals its number |
| `PageLabels.label(_ ranges:page:)`, `PageLabels.ranges(_:)`, `PageLabels.page(forLabel:ranges:pageCount:)` | label of a physical page (the number when uncovered or empty); first page with a label (exact, then `TextKey.lower`) |
| `GoToPage.resolve(_:ranges:pageCount:)`, `GoToPage.percent(_:)` | «Ir a la página…» (D21): «#59» physical, a label, a number; EPUB «41 %» → 0.41 |
| `Format.pageLabel`, `pageOf`, `pageOfDetailed`, `spreadOf`, `chapterLabel`, `epubPosition`, `ellipsize` | «p. xii», «p. 132 de 412», «p. xii (12 de 1 012)», «p. 846–847 de 1 012», `(full, short)` per D27/R12, «Cap. 7 · 41 %» |
| `BookOutline.read(library:bookId:)` | the whole outline (PDF A4 / EPUB nav-NCX), ≤ 10 000 entries, 16 levels |
| `BookOutline.pdfTopLevelCount(document:)` | `books.toc_count` (A4, same count in both cores) |
| `BookOutline.current(_:at:maxLevel:)`, `chapter(_:at:)`, `entry(_:at:)`, `flatten(_:)` | current section = last entry in depth-first order whose target is at or before the position (R9); D27 chapter = same within the first two levels |
| `OutlineEntry` / `OutlineTarget` | `title`, `target` (`.pdf(page:x:y:)` / `.epub(Locator)` / nil = «Sin destino»), `level` (1 = top), `children`, `json` |

**In-book search**

| API | What |
| --- | --- |
| `InBookSearch.run(library:bookId:query:limit:geometry:progress:isCancelled:) -> [InBookHit]` | R13: FTS preselects indexed units, unindexed ones are extracted on the fly (`progress(done, total)`), `TermMatcher` finds each occurrence (phrase hits first, then term hits), geometry mapped defensively (D2) |
| `InBookHit` | `unit`, `text` (snippet), `matches`, `range` (unit text, nil when not placed), `quads` (PDF), `start`/`end` (EPUB points), `label` («p. xii» / chapter short form), `phrase`, `json` |
| `TermMatcher.tokens`, `fold`, `phraseRanges(_:terms:)`, `allTermRanges(_:terms:)`, `snippet(_:_:)` | the matcher (fold = NFD − nonspacing marks + `TextKey.lower`; ñ terms fold with `TextKey.key`) |
| `InBookSearch.place(_:at:in:)` | D2 mapping: same offsets, else nearest occurrence, else nil |

**EPUB**

| API | What |
| --- | --- |
| `EPUBSanitizer.sanitize(_:href:package:)`, `sanitize(_:href:manifest:)` | D25 allowlist (`shared/epub/allowlist.json` → generated `EPUBAllowlistData`, `scripts/epub-allowlist.py`): strict parse → recovery pass → placeholder; returns `SanitizedDocument` |
| `EPUBSanitizer.sanitizeCSS(_:baseDir:manifest:dropOnForeignImport:)`, `sanitizeSVG(_:href:package:)`, `recover(_:)`, `placeholder()` | CSS `url()` / `@import` rewriting and `image-set` neutralizing; standalone SVG; the recovery pass |
| `SanitizedDocument` | `xhtml` (served as `application/xhtml+xml`), `textMap`, `blocks`, `unitText` (= indexed text), `unitOffsets`, `bodyRange(ofUnitRange:)`, `letters(before:)`, `ids`, `firstHeading`, `placeholder` |
| `EPUBTextMap` | `entries` (path, start, length per element under `<body>`), `text` (body `textContent`), `point(atOffset:end:)`, `offset(of:)` (D26) |
| `EPUBText.blocks(of:)` | the sanitized tree's blocks (import letter counts and the indexer) |
| `EPUBText.progression(letterCounts:spine:lettersBefore:)` | «EPUB» Progression |

**Kotlin parity notes (reader).** Offsets are UTF-16 code units everywhere (Kotlin `String` indexes are the same
units). Word / token characters use Unicode general categories (L*, N*, M*; tokens: `isAlphabetic`, numeric type,
marks) — use ICU4J-free JDK `Character.getType` / `isAlphabetic` and keep the JDK's Unicode version in mind when a
conformance case involves recent scalars. Folding: `java.text.Normalizer` NFD, drop `Character.NON_SPACING_MARK`,
then `TextKey.lower`; ñ terms use `TextKey.key`. Rounding: quads and outline points 0.01 half away from zero (`-0` →
`0`), progression `(p × 10⁶).rounded() ÷ 10⁶` with half away from zero (p ≥ 0, so `Math.floor(p * 1e6 + 0.5)`).
The allowlist is the same generated JSON (`scripts/epub-allowlist.py --kotlin <file>`); the recovery pass works on
bytes exactly as written in `EPUBSanitizer.recover`, and the XML reader must decode invalid UTF-8 to U+FFFD per
maximal subpart (R12). Serialization escapes `& < >` in text, also `"`, tab and LF in attributes, and CR everywhere.

## Notes (`Sources/LecturasCore/Notes/`)

Everything a reader writes besides progress: bookmarks, highlights, free highlighter strokes, sticky notes (all in
`lecturas.db`), the per-book notes notebook (sheets: LibretaCore pages in `notes/`), `.libreta` packages for Libreta,
the annotated PDF and the notes PDF. Every write is one transaction, keeps `notes_fts` in step (highlight notes, sticky
text, sheet text boxes) and bumps `books.updated_at`. Nothing is ever written into the book file.

### Annotations (`Annotations.swift`, `AnnotationWrites.swift`)

| API | What |
| --- | --- |
| `Annotations.addBookmark(_:bookId:locator:name:)`, `renameBookmark`, `deleteBookmark`, `toggleBookmark(_:bookId:page:)` | Bookmarks (name ≤ 200 scalars, collapsed); the ribbon toggles a PDF page's bookmarks. |
| `Annotations.addHighlight(_:bookId:page:range:color:note:positioned:)` | A text highlight from a UTF-16 range of the page's positioned text (`TextSelection`), clamped to the page and to 4 000 scalars (never splitting a surrogate pair). **D32**: same-color overlaps merge into the oldest row (union range; notes joined with «\n», oldest first); other colors give way (inside → deleted, partly → trimmed, split → the row keeps the left part and its note, a new row the right). Quads from `TextSelection.lineQuads`; `position` = page + start ÷ 1e6. |
| `Annotations.addHighlight(_:bookId:page:text:color:note:)` | The first literal occurrence of `text` on the page (`not_found` otherwise). |
| `Annotations.addHighlight(_:bookId:anchor:text:color:note:progression:textMap:)` | From an anchor: `pdf-rect` (pages without text), `pdf` (→ the range form), `epub` (D32 rules when the spine item's `EPUBTextMap` is given; `position` = progression × 1e6). |
| `Annotations.updateHighlight(_:id:color:note:)`, `deleteHighlight`, `requireHighlight` | Recolor / note (≤ 4 000 scalars, NFC) / delete. |
| `Annotations.markerStyle(color:width:)` | LibretaCore highlighter style, color alpha `59`, width 12 / 18 / 24 (`invalid` otherwise). |
| `Annotations.addMarkerStroke(_:bookId:page:points:color:width:)`, EPUB `addMarkerStroke(_:bookId:spine:block:blockWidth:progression:points:…)` | One free-highlighter stroke (PDF: displayed page space; EPUB: block-relative, × 1000 ÷ block width). |
| `Annotations.addMarkerStrokes(_:bookId:page:randomCount:seed:)` | Seeded strokes (SplitMix64; the same seed gives the same strokes in both cores). |
| `Annotations.eraseMarkerStrokes(_:bookId:page:path:radius: 8)` → removed ids, `deleteMarkerStrokes(_:ids:)`, `markerStrokes(_:bookId:page:)` | «Borrador»: LibretaCore's stroke eraser over the page's marker strokes. |
| `Annotations.addStickyNote(_:bookId:page:at:text:color:)`, EPUB `addStickyNote(_:bookId:at: Locator, …)` | A note at a point (text ≤ 64 KiB). |
| `Annotations.updateStickyNote(_:id:text:color:)`, `moveStickyNote(_:id:to:)` (→ `pinned`), `addStickyInk(_:id:strokes:style:)`, `removeStickyInk(_:id:strokeIds:)`, `closeStickyNote` (deletes an empty note), `deleteStickyNote` | Note edits; ink is ballpoint `#1C1C1EFF` 1.6 pt (or pencil) in the 226 pt canvas. |
| `AnnotationColor.highlightHex` / `stickyNoteHex` / `stickyIconHex` / `displayName` | The palette (SPEC «Tools», «Data model»). |
| `Library.bookmarks/highlights/markerStrokes/markerStrokeCount/stickyNotes/sheets(bookId:)` | Read side, in (position, createdAt, id) order. |

### Undo (`AnnotationLog.swift`)

`AnnotationSession(library:bookId:)`: the reader's ⌘Z / ⇧⌘Z for annotations (D30, D32). `perform(_ op:
AnnotationOperation, body)` runs the `Annotations.*` calls of one gesture as one transaction and one step (row images
before / after of every row touched, sticky strokes included; changes to another book roll back; an empty gesture
records nothing). `undo()` / `redo()` return the operation; `canUndo`, `canRedo`, `undoOperation`, `redoOperation`
(`displayName`: «Deshacer resaltar»…). When a row changed since (another window, device, the CLI) they throw
`conflict` «Otro cambio impide deshacer» / «… rehacer», drop the step and change nothing. In memory, per session.

### Sticky layout (`StickyLayout.swift`)

`StickyLayout.iconCenter(anchor:pageWidth:pageHeight:)` (on the point when pinned or within 40 pt of a side edge, else
its outer edge 16 pt inside the nearest side edge — centre 27 pt — at the same y; clamped), `iconCenters(_:pageWidth:
pageHeight:)` (D31 stacking: margin icons on one side sorted by y and placed at max(y, previous + 26)),
`canvasHeight(maxY:)` / `canvasHeight(_ note)` (D31), `accessibilityLabel(_:)`; constants `iconSize` 22, `iconRadius` 4.

### Sheets (`NotesNotebook.swift`)

| API | What |
| --- | --- |
| `SheetReference.pdf(page:pageLabels:)`, `.epub(spine:chapter:progression:)`, `.epub(_:bookId:locator:)` | `json`, `label` («p. 47» / «p. xii» via `Format.pageLabel`; EPUB `Format.chapterLabel(...).full`), `position`. The locator form returns nil outside every TOC entry. |
| `NotesNotebook.notebookId(bookSHA256:)`, `title(_:)` / `title(bookTitle:)`, `cover(_:)` / `cover(bookTitle:colorId:)` | D47 id; «Notas — <Título>»; the classic cover of the palette color. |
| `NotesNotebook.sheetSize(pageWidth:pageHeight:)`, `paperSpec(_:book:reference:paper:)` | D35 clamp to 200…2000 pt (uniform scale); white paper, template «Rayado» `ruled-medium` / «Cuadriculado» `grid-5` / «Liso» `blank`; EPUB A5. |
| `NotesNotebook.createSheet(_:bookId:reference:paper:text:randomStrokes:seed:)` | D38 create: Libreta page first (the notebook with the deterministic id for the first sheet, `createNotebook(id:)`), inserted before the next sheet by position, then the `sheets` / `book_notebooks` rows. |
| `deleteSheet`, `restoreSheet`, `purgeDeleted(_:bookId:)`, `discardIfEmpty` | Soft delete (banner), undo, purge (row first, then `purgePages` / `purgeNotebook` for the last sheet), D34 discard. |
| `elements`, `elementCount`, `contentHash(_:pageId:)`, `sendState` (`never` / `sent` / `changed`), `unsentCount`, `sendCaption` | Content and send state (caption «Van al cuaderno «Notas — X» en Libreta · n nuevas desde el último envío» / «Todo enviado»). |
| `operationLog(_:bookId:sessionId:)` | LibretaCore `OperationLog` with `scope: .elementsOnly` (sessions `lecturas-mac`, `lecturas-ipad`, `lecturas-android`, `cli`). |
| `sheetDidChange(_:pageId:)` | After element edits: re-mirrors text boxes into `notes_fts` (D39), bumps the book. |
| `setPaper`, `setCalcoOffset(_:pageId:dx:dy:)` (snap 8 pt, D36), `currentSheet(_:bookId:reference:)` (D34), `sheets(_:bookId:page:)`, `lastEdited` | Panel / calco helpers. |
| `reconcile(_:repair:) -> [CheckProblem]` | D38.4: `sheet-deleted`, `sheet-missing-page`, `sheet-orphan-page`, `orphan-notebook`, `sheet-missing-notebook`, `sheet-order`; re-mirrors text. Run by `Library.check` and every CLI write command. |
| `NotesHooks.purgeNotebook` / `exportNotebook` / `importNotebook(_:bookId:data:sheets:merge:)` | `.lecturas` and book purge: `exportPages` of the live sheets; import with `keepWhenFree` (merge: only pages the library lacks, appended, then order re-aligned). |

### Libreta packages (`LibretaPackage.swift`)

`LibretaPackage.export(_:bookId:scope:to:record:channel:) -> ExportedPackage {url, bytes, sha256, items, sendId,
kind, notebookKey, createdAt, sheetItems [{sheetId, contentHash, key}]}`. Scopes: `.changed` (every non-empty sheet,
stable keys `sheet:<id>:<hash16>`, D40), `.all` (every non-empty sheet as copies, key + `:<send id>`), `.sheets(ids)`,
`.copies(ids)` («Enviar otra copia»), `.page(n)` (a one-page package: the PDF page as a vector one-page PDF 18 pt
taller, white band on top, reference at (12, 4); key `page:<send id>`), `.image(png:width:height:)` (EPUB: the app's
composed PNG). Sheet packages are `exportPages` output patched with the deterministic notebook id, title, classic
cover and first page's paper, plus a reference text element per page (300 × 16 pt, size 9, `#6B6863FF`, D41 corner
rule `referenceOrigin`) whose id derives from the page and send; canonical and byte-identical for the same state and
clock. The send id derives from the book, the clock and the number of earlier sends. `record` (CLI) writes `sends` /
`sheet_sends`; apps call `recordSend` after the hand-off (idempotent). `sends(_:bookId:)`, `notebookKey`,
`referenceText`, `outboxURL(_:book:)` (`tmp/outbox/«Notas — X».libreta`). No sheet with content → `invalid` «No hay
hojas con contenido para enviar».

### Annotated PDF (`AnnotatedPDF.swift`) and notes PDF (`NotesPDF.swift`)

`AnnotatedPDF.write(_:bookId:to:includeSheets:) -> ExportedPackage` (`incremental` true on the byte-pinned path):
D43 incremental update through A10 — highlights `/Highlight` (`/QuadPoints` UL, UR, LL, LR in user space, `/CA 0.45`),
rectangles `/Square` with fill, marker strokes `/Ink` with an appearance stream filled from LibretaCore's outline
(multiply, alpha 0.35), sticky notes `/Text /Comment` at `StickyLayout`'s icon (`(nota manuscrita)` for ink-only) plus a
`/Stamp` with the ink at half size, sheets (`includeSheets`) `/Ink` + `/FreeText` (`/Subj (Hoja de notas)`); `/NM` id,
`/T (Lecturas)`, `/M` `/CreationDate` `D:YYYYMMDDHHmmSSZ`; page revisions with a direct `/Annots`; classic table after a
table or hybrid file, uncompressed xref stream after a stream; `/ID` per D43. Encrypted or not-verified files are
redrawn page by page with CoreGraphics; encrypted PDFs that forbid printing are refused with `invalid`
`AnnotatedPDF.noPrintingMessage` (R14). No annotation → `invalid` «El libro no tiene anotaciones para exportar».
`AnnotatedPDF.PageSpace(cropBox:rotate:).user(dx, dy)` maps displayed to user space.

`NotesPDF.write(_:bookId:sheets:to:textDrawer:)`: the sheet package imported into a scratch store under `tmp/`, drawn by
LibretaCore's `PDFExporter` (each page with its reference); `PlainTextBoxDrawer` is the CoreText drawer used when the
process installed none.

## CLI

`lecturas` (Sources/lecturas): `add`, `list`, `show`, `search`, `edit`, `cover`, `category`, `tag`, `export`
(`.lecturas`, `--all`, `--annotated`, `--notes`, `--page` (PDF), `--image <png> [--size w,h]` (EPUB screen page, RC6),
`--notes-pdf`), `import` (`--merge`, `--index now|later`: new books are indexed like `add`, RC10), `remove`, `check`
(`--deep`, `--repair`), `index` (`--all`), `annotate` (`highlight`, `bookmark`, `sticky`, `marker`, `sheet`,
`progress`), `version`. Every command takes `--home` and `--json`; exit codes 0/1/2/3/4/5/6, 7 partial, 130 SIGINT.
`show <libro> --toc` adds the whole outline (`outline`: nested `OutlineEntry.json`; text: indented «Título · p. 12»). `search <texto> --book <libro> --hits` runs the in-book search (`InBookSearch.run`: `hits` with snippet, range, quads or EPUB points, label).
`annotate` creates PDF annotations (`--page`); on an EPUB `highlight --spine S --text T [--offset N]` highlights the first
`T` at or after body offset `N` of spine item `S`, `sticky`, `bookmark` and `sheet` take `--spine`/`--offset`, and
`progress --spine S [--offset N]` stores that position with its chapter (RC6); `annotate help [<kind>]` is the help;
`annotate highlight --text` uses `Annotations.wholeWordRange(of:in:)`. `cover <libro> --png <out> [--width px]` draws the
cover (CLI `CoverPNG`; fonts from `LECTURAS_FONTS`, `<prefix>/share/lecturas/fonts` or the source tree). Human errors:
«Error: <mensaje>» plus the indented hint (R13). `annotate` takes the book before or after the kind (CR5); `add` prints
progress only on a terminal (CR4). With `--json` stderr carries only the JSON error line (system diagnostics such as
CoreGraphics' are silenced, RC10); human `search` shows EPUB hits by chapter («Cap. 2 · La travesía», else «sección N»). The `--json` output of every command is pinned by `Tests/LecturasCLITests/Golden/
commands.json` (CR7).

## Kotlin core (`android/core`, package `dev.lecturas.core`)

The Kotlin core uses the same names under Kotlin conventions and has the same behaviour, pinned by `conformance/`.
LibretaCore comes from `dev.libreta.core` (composite build, `@OptIn(LibretaInternalApi::class)`). What is ported and
what is pending is listed in docs/ANDROID_NOTES.md «Port status». Kotlin differences (docs/SPEC.md K1–K4):

- `Library(home: File, clock: LibretaClock, maintenance: Boolean)` is `AutoCloseable`. Books, categories, tags,
  search, covers and progress are extension functions on `Library` (`Books.kt`, `Library.kt`, `Search.kt`,
  `CoverPipeline.kt`).
- `PdfBook.openFile(file)` reads PDFs of any size at random through LibretaCore's A9 `PdfSource` (CR8; R15's
  refusal is gone, `TOO_BIG_FOR_DEVICE` and `heapLimitBytes()` remain for the app's whole-file paths);
  `PageRasterizer.inkCoverage(file, pageIndex)` defaults to null (the app's `AndroidImages` measures it, AN13).
- `LecturasArchive.export(library, bookId, file, isCancelled)` returns `(sha256, bytes)`.
  `importArchive(library, file, merge, isCancelled)` returns `ImportResult(outcome, book)`.
- Sheets: `.lecturas` archives with sheets import into a new book and merge into a book with a live notes notebook
  (`appendPages`, CR9). `AnnotatedPdf.write(library, bookId, file, includeSheets) -> AnnotatedExport` is Swift's
  incremental update, byte for byte (redraw fallback: `PdfComposer` + a vector overlay); `Library.check(deep, repair)`,
  `CheckProblem` and `NotesReconcile.reconcile(library, repair)` are Swift's (`Maintenance.kt`; RC2). The notes PDF is
  the app's painter (D37/N4).
- `ReaderFormat` holds Swift's reader `Format` extension (K2). `Locator.pdfPage` and `HighlightAnchor.pdfPage` are
  Swift's `page` (K3). Swift's `AnnotatedPDF` is `AnnotatedPdf`.
- `setCover(bookId, change, decoder: ImageDecoder)` and `setCoverFromPage(…, rasterizer: PageRasterizer, …)` take the
  platform image code as parameters (K4).
- `ZipWriter` / `ZipReader` are the deterministic ZIP pair used by `.lecturas` (stored entries, bounded inflation,
  strict names).
