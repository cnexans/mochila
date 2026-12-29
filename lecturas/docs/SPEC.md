# Lecturas — stage 1 spec

Status: technical contract for stage 1 (2026-12-11), derived from the approved RFC (docs/RFC.md, Spanish, approved by
the user on 2026-12-11) and the approved mockups in `docs/mockups/*.dc.html` (open them in a browser; they use a small
runtime, read them as markup): **Main** (Focus library, iPad), **Search** (grid + search, iPad), **Ficha** (book card
after loading, iPad), **Reader** (reader + notes side panel, iPad), **ReaderCalco** (tracing sheet, sticky note, TOC,
two-page spread, iPad), **Android** (Focus library on a Galaxy S26), **Icon** (proposals; the user chose **C**,
`docs/icon.svg`). Follow their layout, vocabulary and look. Where this spec and the RFC disagree, the RFC wins and this
spec is fixed. Decisions this spec leaves open are recorded in «Implementation decisions» at the end; approved parts
are never edited, only amended there.

Lecturas is an open-source (MIT, © 2026 Carlos Nexans) **offline book library + PDF/EPUB reader** for macOS 14+,
iPadOS 17+ and Android 14+ (primary devices: the user's iPad with Apple Pencil, a Samsung Galaxy S26 Ultra with S Pen,
and a Mac), with a Mac CLI `lecturas`. It is the local version of the user's app **wst** (Wan Shi Tong): Focus cover
carousel, categories, tags, length filter, search over metadata and full text; plus a reader of its own (TOC,
bookmarks, text highlights and a free highlighter, sticky notes, in-book search), one notes notebook per book (a
simplified Libreta embedded in the reader) and delivery of notes to Libreta. UI language: Spanish (voseo, as Libreta).

Stage 1: **no AI, no network, no sync, no accounts.** Nothing in any app or the CLI opens a socket. It is the third
app of the Mochila monorepo (`apps/`, git root; siblings `libreta/` and `lienzo/`) and reuses Libreta's cores by path:
never copy Libreta code that can be called; never modify Lienzo.

Vocabulary: *book* = one PDF or EPUB in the library (UI «libro»); *library* = one `LECTURAS_HOME`; *page* = a PDF page
(1-based index) or, in an EPUB, a screen page of the paginator (ephemeral); *spine item* = one XHTML document of an
EPUB's reading order; *sheet* = one page of a book's notes notebook (UI «hoja»); *ficha* = the book card.

## Architecture

```
lecturas/
  Package.swift            LecturasCore (library), lecturas (CLI), LecturasCoreTests, LecturasCLITests
  Sources/LecturasCore/    Swift core (no AppKit/UIKit/SwiftUI)
  Sources/lecturas/        CLI (swift-argument-parser)
  App/project.yml          XcodeGen: Lecturas (macOS), LecturasPad (iPadOS), + their test targets
  android/                 Gradle: :core (Kotlin port, dev.lecturas.core), :app (Compose Material 3)
  conformance/             shared corpus run by both cores
  shared/fonts/            Inter, STIX Two Text (+ OFL licenses) and their generated metric tables
  scripts/                 corpus generators, seed-wst, durability, perf, network guard
  mk/                      apple.mk, ipad.mk, android.mk (same split as Libreta)
  docs/                    RFC, SPEC, CORE_API, APP_NOTES, ANDROID_NOTES, mockups, icon.svg
```

- **Swift package** (`Package.swift`, swift-tools-version 5.10, platforms macOS 14 / iOS 17): library `LecturasCore`,
  executable `lecturas` (swift-argument-parser ≥ 1.5), tests `LecturasCoreTests` (unit + `ConformanceTests`),
  `LecturasCLITests`. Dependency on Libreta by local path: `.package(name: "Libreta", path: "../libreta")`, product
  `LibretaCore`. `LecturasCore` may use Foundation, SQLite3 (through LibretaCore's wrapper), CoreGraphics, ImageIO,
  CryptoKit, Compression (zip inflate) and LibretaCore. No PDFKit, WebKit, AppKit, UIKit or SwiftUI in the core.
- **Reused from LibretaCore / `dev.libreta.core`, never copied:** the SQLite wrapper and migration helper, ids
  (`IDGenerator`, 16 chars of `abcdefghijkmnpqrstuvwxyz23456789`), canonical JSON and the strict parser, the error type
  and its JSON shape, sort keys, the name collation key, the FTS query builder, the stroke blob (LBS1), the ink engine
  (outlines, highlighter, eraser, lasso), the paper geometry, the page / element model, the whole notebook store
  (`LibretaStore`, `OperationLog`) used for notes, PDF opening / budgets / text extraction, Kotlin's `PdfComposer`, and
  the `.libreta` writer.
- **Additions to Libreta's cores** that Lecturas needs (made in `libreta/`, additive, with Libreta's own tests and
  conformance cases, documented in Libreta's docs/CORE_API.md; Libreta's suites stay green):
  1. `PDFTextExtractor.positionedText(document:pageIndex:)` → `PositionedPageText {text, quads}`: `text` is exactly the
     string `pageTexts` gives for that page; `quads[i]` is the glyph quad (4 points, page space: points, origin top-left,
     y down, `/Rotate` applied as displayed) of UTF-16 unit `i`, or null for units the extractor inserted (spaces
     between objects, line breaks). Search offsets and selection offsets are therefore the same numbers.
  2. `PDFOutline.read(document:)` → `[OutlineEntry {title, pageIndex?, level, children}]` from `/Outlines`
     (`/Dest` arrays, named destinations in `/Names /Dests` or `/Dests`, `/A` GoTo actions); bounded: ≤ 10 000 entries,
     depth ≤ 16, cycles and repeated nodes cut, titles cleaned like page text (≤ 500 characters).
  3. `PDFMetadata.read(document:)` → Info strings (`/Title /Author /Subject /Keywords /Creator /Producer` and the
     non-standard `/Publisher /ISBN`), catalog `/Lang`, and the catalog's `/Metadata` stream bytes (XMP, ≤ 4 MiB after
     decoding, within `PDFBudget`).
  4. `PDFPageFacts.facts(document:pageIndex:)` → `{letters, images, largestImageCoverage}`: letters = Unicode L/N
     scalars of the page text; `largestImageCoverage` = area of the largest image (image XObjects through `Do`,
     inline `BI…EI`, also inside Form XObjects, placed by the CTM) intersected with the crop box ÷ crop-box area.
  5. Limits as parameters: `PDFLimits(maxBytes:maxPages:)` and the extraction budget (time and characters per
     document) accepted by `open`, `pageTexts`, `positionedText`; Libreta's defaults stay as they are. Lecturas uses
     2 GiB / 10 000 pages / 64 Ki characters per page / 32 Mi per document / 10 min per document.
  6. Kotlin: a file-backed byte source for the PDF reader (`PdfSource.file(path)`, random access, no full read) so
     books larger than `MemoryBudget` are indexed without loading them. Until it exists, Android marks such books
     «Texto no indexado: el PDF es demasiado grande para este dispositivo» (`text_state = failed`).
  7. `PDFObjectIndex.read(data:)` (Swift: a small xref/trailer/page-tree reader; Kotlin: the existing parser): trailer
     (`/Size /Root /Info /ID /Prev /Encrypt`), last `startxref`, whether the last section is a table or a stream, and
     per page its object number and existing `/Annots`. Used by the annotated-PDF writer.
  8. `LibretaArchive.exportPages(notebookId:pageIds:append:into:)`: a `.libreta` (format version 1, canonical, same
     rules as `exportNotebook`) holding only the given live pages, optionally with the top-level `append` object
     specified in Libreta's SPEC «Receiving notes from Lecturas».
  9. Libreta's receive side (Libreta SPEC «Receiving notes from Lecturas (added 2026-12-11)»).
- **CLI** `lecturas` (macOS only; not for agents: no MCP, no network): see «CLI».
- **Apps** (`App/project.yml`, XcodeGen, `bundleIdPrefix: dev.lecturas`): `Lecturas` (macOS 14, SwiftUI + AppKit,
  bundle id `dev.lecturas.Lecturas`), `LecturasPad` (iPadOS 17, SwiftUI + UIKit, `dev.lecturas.LecturasPad`),
  shared code in `App/Shared`, tests `LecturasTests`, `LecturasUITests`, `LecturasPadTests`, `LecturasPadUITests`.
  PDF drawn by PDFKit (`PDFView` is not used for interaction: Lecturas' own page views host `PDFPage` drawing; text
  selection comes from the core's positioned text). EPUB in `WKWebView` with the paginator (see «EPUB»). Document
  types: `.lecturas` (exported UTI `dev.lecturas.book`, conforms to `public.zip-archive`, mime
  `application/vnd.lecturas+zip`, rank Owner), PDF (`com.adobe.pdf`, Alternate) and EPUB (`org.idpf.epub-container`,
  Alternate); imported type `dev.libreta.notebook` (`.libreta`, `application/vnd.libreta+json`) so packages for
  Libreta carry the right type. The Mac app is **not sandboxed and has no entitlements** (it shares
  `~/Library/Application Support/Lecturas` with the CLI, like Libreta); neither app has network entitlements or App
  Transport Security keys.
- **Android** (`android/`, Gradle with a version catalog): `settings.gradle.kts` includes Libreta's build as a composite
  build, `includeBuild("../../libreta/android") { dependencySubstitution { substitute(module("dev.libreta:core"))
  .using(project(":core")) } }`; modules `:core` (pure Kotlin/JVM, package `dev.lecturas.core`, depends on
  `dev.libreta:core`; no Android dependency, so the whole corpus runs in JVM tests) and `:app` (applicationId and
  namespace `dev.lecturas.app`, Compose Material 3, `minSdk` 34, `targetSdk` 35, `largeHeap="true"`). The manifest
  declares **no INTERNET permission**, `<queries><package android:name="dev.libreta.app"/></queries>` (to find
  Libreta), a `FileProvider` (`dev.lecturas.app.files`, paths `cache/outbox/`, `cache/share/`), and intent filters:
  VIEW and SEND/SEND_MULTIPLE for `application/pdf`, `application/epub+zip`, `application/vnd.lecturas+zip` and
  `application/octet-stream` (plus `.pdf/.epub/.lecturas` path suffixes for VIEW). PDF pages are drawn with
  `PdfRenderer`; EPUB in `WebView` with the same paginator.
- **Library location** (`LECTURAS_HOME` overrides everywhere; tests always use `mktemp -d`):
  macOS/iPad `~/Library/Application Support/Lecturas` (iPad: the app container's), Android `filesDir/lecturas`.
  Layout:

  | Path | What |
  | --- | --- |
  | `lecturas.db` | SQLite (WAL, `synchronous=FULL`, `foreign_keys=ON`, `fullfsync` on Apple, `BEGIN IMMEDIATE` writes; migrations by `PRAGMA user_version`; a newer database than the code is refused), schema below |
  | `books/` | the library's own copies, named «Autor - Título (Año).ext» |
  | `covers/` | `<bookId>.jpg`: the book's own cover image (EPUB cover, PDF first page, or an image the user chose), longest side ≤ 1200 px, JPEG 0.85 |
  | `notes/` | a LibretaCore library (`LibretaStore(home: notes/)`): one notebook per book that has sheets; its pages are the sheets |
  | `tmp/` | in-progress copies and exports (`tmp/outbox/` for packages handed to Libreta); entries older than a day are removed at launch |

- Fonts (`shared/fonts/`, OFL-1.1, licenses next to them): **Inter** (variable, UI; static `Inter-SemiBold.ttf` for
  covers), **STIX Two Text** (variable + italic, titles and serif reading; static `STIXTwoText-Medium.ttf` for covers);
  **Caveat** is taken from `../libreta/shared/fonts` (one copy in the monorepo). `shared/fonts/metrics/*.json` are
  generated from the static files by `scripts/font-metrics.py` (stdlib only: `cmap` + `hmtx` + `head`/`hhea`/`OS/2`)
  and committed; both cores read them (see «Generated covers»). Apps register the fonts per process (Apple) or load
  them from assets (Android, copied by a Gradle task like Libreta's `libretaSharedAssets`).
- Look (light / dark): ground `#E9E6E0` / `#1C1B19`; bars `#FBFAF7` / `#262523`; secondary surface `#F4F1EB` /
  `#2C2B28`; chips and fields `#ECE8E0` / `#34322F`; borders `#DDD8CF` / `#3A3835`; text `#1D1D1F` / `#F2EFE9`;
  secondary text `#5F5C58` / `#A8A39A`; accent `#2B59C3` / `#6E93E6`, accent text `#1E428F` / `#A9C1F2`, accent soft
  `#E3EAF8` / `#2A3450`. UI text Inter; titles and book text STIX Two Text. App icon: `docs/icon.svg` (C), also as the
  header logo (26 pt, corner radius 7).

## Data model (`lecturas.db`)

Ids: 16 characters of LibretaCore's alphabet, random (`IDGenerator`). Timestamps: Int64 ms UTC. JSON columns: canonical
JSON (LibretaCore). Coordinates on PDF pages: PDF points of the page as displayed (crop box, `/Rotate` applied), origin
top-left, y down — the convention of Libreta and of `positionedText`.

```sql
files(sha256 TEXT PRIMARY KEY,               -- lowercase hex of the stored bytes (= the original's bytes)
      format TEXT NOT NULL CHECK(format IN ('pdf','epub')),
      file_name TEXT NOT NULL UNIQUE,         -- name inside books/
      byte_size INTEGER NOT NULL, added_at INTEGER NOT NULL)

books(id TEXT PRIMARY KEY,
      file_sha256 TEXT NOT NULL UNIQUE REFERENCES files(sha256),
      original_name TEXT NOT NULL,            -- file name it was loaded from (no directory)
      title TEXT NOT NULL, author TEXT NOT NULL DEFAULT '', year INTEGER NULL,
      publisher TEXT NOT NULL DEFAULT '', isbn TEXT NOT NULL DEFAULT '', language TEXT NOT NULL DEFAULT '',
      category_id TEXT NOT NULL REFERENCES categories(id),
      page_count INTEGER NOT NULL,            -- PDF pages; EPUB: estimated pages (see «Length»)
      chapter_count INTEGER NULL,             -- EPUB only
      toc_count INTEGER NOT NULL DEFAULT 0,   -- top-level TOC entries (0 = no TOC)
      cover_json TEXT NOT NULL,               -- see below
      cover_color TEXT NOT NULL,              -- '#RRGGBB' of the cover shown (Focus tint)
      text_state TEXT NOT NULL CHECK(text_state IN ('pending','indexing','done','none','failed')),
      text_units_done INTEGER NOT NULL DEFAULT 0, text_error TEXT NULL,
      title_key TEXT NOT NULL, author_key TEXT NOT NULL,   -- collation keys for sorting
      added_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, opened_at INTEGER NULL)

categories(id TEXT PRIMARY KEY, name TEXT NOT NULL, name_key TEXT NOT NULL UNIQUE,
           builtin TEXT NULL UNIQUE,          -- slug of a default category, NULL for the user's own
           sort_key TEXT NOT NULL, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)

tags(id TEXT PRIMARY KEY, name TEXT NOT NULL, name_key TEXT NOT NULL UNIQUE,
     created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)
book_tags(book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
          tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
          position INTEGER NOT NULL, PRIMARY KEY(book_id, tag_id))

progress(book_id TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
         locator_json TEXT NOT NULL, fraction REAL NOT NULL,   -- 0…1
         page INTEGER NULL, chapter TEXT NULL, updated_at INTEGER NOT NULL)

bookmarks(id TEXT PRIMARY KEY, book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
          locator_json TEXT NOT NULL, position REAL NOT NULL,  -- page, or EPUB progression × 1e6 (ordering)
          name TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)

highlights(id TEXT PRIMARY KEY, book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
           anchor_json TEXT NOT NULL, position REAL NOT NULL,
           color TEXT NOT NULL CHECK(color IN ('yellow','green','blue','pink')),
           text TEXT NOT NULL,                -- the highlighted text (≤ 4000 characters; '' for rectangles)
           note TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)

marker_strokes(id TEXT PRIMARY KEY, book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
               anchor_json TEXT NOT NULL, position REAL NOT NULL,
               data_json TEXT NOT NULL,       -- LibretaCore StrokeStyle, tool 'highlighter'
               stroke_blob BLOB NOT NULL,     -- LBS1
               min_x REAL, min_y REAL, max_x REAL, max_y REAL, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)

sticky_notes(id TEXT PRIMARY KEY, book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
             anchor_json TEXT NOT NULL, position REAL NOT NULL,
             color TEXT NOT NULL CHECK(color IN ('yellow','green','blue','pink')),
             text TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)
sticky_strokes(id TEXT PRIMARY KEY, note_id TEXT NOT NULL REFERENCES sticky_notes(id) ON DELETE CASCADE,
               z INTEGER NOT NULL, data_json TEXT NOT NULL, stroke_blob BLOB NOT NULL)  -- in the note's 240×180 pt canvas

book_notebooks(book_id TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
               notebook_id TEXT NOT NULL UNIQUE)               -- notebook in notes/ (LibretaStore)
sheets(page_id TEXT PRIMARY KEY,                               -- the sheet's page id in notes/
       book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
       ref_json TEXT NULL,                    -- locator where it was created; NULL = no reference
       ref_label TEXT NOT NULL DEFAULT '',    -- «p. 47», an EPUB chapter title, or ''
       position REAL NOT NULL, created_at INTEGER NOT NULL)

sends(id TEXT PRIMARY KEY, book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
      kind TEXT NOT NULL CHECK(kind IN ('sheets','page','book')),
      channel TEXT NOT NULL CHECK(channel IN ('open-with','share','intent','file','cli')),
      notebook_key TEXT NOT NULL, package_sha256 TEXT NULL, item_count INTEGER NOT NULL, created_at INTEGER NOT NULL)
sheet_sends(sheet_id TEXT NOT NULL REFERENCES sheets(page_id) ON DELETE CASCADE,
            send_id TEXT NOT NULL REFERENCES sends(id) ON DELETE CASCADE,
            content_hash TEXT NOT NULL, item_key TEXT NOT NULL, PRIMARY KEY(sheet_id, send_id))

page_text(rowid INTEGER PRIMARY KEY, book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
          unit INTEGER NOT NULL,              -- PDF page (1-based) or EPUB spine index (0-based)
          text TEXT NOT NULL, UNIQUE(book_id, unit))
text_fts   USING fts5(text, content='page_text', content_rowid='rowid', tokenize='unicode61 remove_diacritics 2')
meta_fts   USING fts5(book_id UNINDEXED, title, author, tags, publisher, isbn, tokenize='unicode61 remove_diacritics 2')
```

Indexes on every `book_id` and on `(book_id, position)`. `text_fts` is kept in sync with `page_text` by triggers;
`meta_fts` is rewritten by the core whenever a book's metadata, tags or a tag name changes (one row per book; `isbn`
holds the ISBN as typed plus its digits-only form). Every write that changes what a listing shows bumps
`books.updated_at`. Integrity: `PRAGMA integrity_check` and `foreign_key_check` in tests and `lecturas check`.

**`cover_json`** `{mode: "book"|"generated", source: "epub"|"pdf-page"|"image"|null, page: n?, color: "<palette
id>"|null, showAuthor: bool}`: `mode` = what is shown; `source` = where `covers/<id>.jpg` came from (null when the
book has no cover image, then `mode` is always `generated`); `page` for `pdf-page` (1-based); `color` null = automatic
(from the title, see «Generated covers»); `showAuthor` default true.

**Categories.** Eight built-ins are created by the first migration, in this order (sort keys `a0`…), with slugs:
`libros` «Libros», `novelas` «Novelas», `libros-de-texto` «Libros de texto», `papers` «Papers», `apuntes`
«Apuntes», `ejercicios` «Ejercicios», `guias-teoricas` «Guías teóricas», `guias-practicas` «Guías prácticas».
Built-ins cannot be renamed or deleted (RFC: the user creates, renames and deletes *their own*). User categories:
name sanitized like a tag (below, 1–40 characters), unique by key among all categories, placed after the built-ins
in creation order. Deleting one moves its books to «Libros» (one transaction; UI confirmation «¿Borrar «X»? Sus n
libros pasan a Libros.»). Every book has exactly one category; the default is «Libros». The two guide categories form
the chip group «Guías» in the library's chip row (see «Library UI»).

**Tags** (RFC rule). A tag is stored **as typed**: NFC, runs of whitespace and control characters collapsed to one
space, trimmed, leading `#` characters removed, 1–64 Unicode scalars; spaces, accents and capitals kept («Juegos de
rol», «Física II»). Two tags are the same tag when their **keys** are equal: key = NFD → remove combining marks
(General Category Mn) **except U+0303 after `n`/`N`** (ñ is a letter, not an accent) → NFC → lowercase with Unicode
default case mapping (locale-independent; final sigma ς → σ). So «Juegos de Rol», «juegos de rol» and «Juegos de rol»
are one tag; «Año» and «Ano» are two. Adding a tag whose key exists attaches the existing tag (its display name is
kept); renaming a tag to its own key changes the display name; renaming to another tag's key **merges** them (books
keep one copy; UI asks «Ya existe «X». ¿Unir las dos etiquetas?»; CLI `tag rename --merge`). Tags may exist without
books (created in the CLI or left after edits); `lecturas tag list` and the UI show the count. Pinned:
`pure/tags.json` (`tag.sanitize`, `tag.key`).

**Locators** (`locator_json`, `ref_json`):
- PDF: `{"kind":"pdf","page":132}` (+ `"y":0…1` top of the viewport within the page in continuous mode).
- EPUB: `{"kind":"epub","spine":4,"path":[1,0,3],"offset":15,"progression":0.4132}` — `spine` 0-based index in the
  spine (linear items only); `path` = 0-based indexes of **element** children from `<body>` down to the element whose
  `textContent` contains the position; `offset` = UTF-16 offset into that element's `textContent`; `progression` =
  global position 0…1 (characters before ÷ total characters, see «EPUB»). This is the "CFI-like" locator; it is
  resolved against the sanitized document (identical in the core and the web view, served as
  `application/xhtml+xml` so the browser builds the same tree).

**Text highlights** (`anchor_json`), robust by design (offsets + quote + geometry):
- PDF text: `{"kind":"pdf","page":132,"start":1043,"end":1121,"exact":"…","prefix":"…","suffix":"…",
  "quads":[[x1,y1,…,x4,y4],…]}` — `start`/`end` UTF-16 offsets in the page's positioned text; `exact` the text there;
  `prefix`/`suffix` up to 32 characters around it; `quads` one per line (union of the glyph quads of that line, rounded
  to 0.01 pt). Re-anchoring on load: offsets whose text equals `exact` win; else the unique occurrence of `exact` in
  the page text whose prefix/suffix match best (most characters) is used and the row is updated; else the stored quads
  are drawn as they are (the highlight never disappears).
- PDF rectangle (pages without text): `{"kind":"pdf-rect","page":n,"rect":[x,y,w,h]}`, `text` ''.
- EPUB: `{"kind":"epub","spine":4,"start":{"path":[…],"offset":n},"end":{…},"exact","prefix","suffix"}`;
  re-anchored by quote within the spine item when the path no longer resolves.
- `position` (every annotation table and `sheets`; ordering inside one book, for «orden de página» listings) = PDF:
  page + start ÷ 1e6 (highlights) or the page (others); EPUB: progression × 1e6.

**Free highlighter strokes** («Marcador libre»): LibretaCore stroke elements without a page: `data_json` is a
`StrokeStyle` with tool `highlighter`, color `#RRGGBB59` (Libreta's highlighter alpha), width 12/18/24 pt; points in
LBS1. PDF: `{"kind":"pdf","page":n}`, points in page space. EPUB: `{"kind":"epub","spine":s,"block":[path of the
nearest block element],"width":w}` with points relative to that block's top-left in CSS px × (1000 ÷ w) at drawing
time, so the strokes follow and scale with their paragraph when the text reflows (documented limitation: after a
font-size change the line breaks move under the stroke).

**Sticky notes**: `anchor_json` PDF `{"kind":"pdf","page":n,"x":…,"y":…,"pinned":bool}` (the tapped point, or where it
was dragged: `pinned` true); EPUB `{"kind":"epub","spine":s,"path":[…],"offset":n}`. Text (keyboard, ≤ 64 KiB) and/or
ink (`sticky_strokes`: ballpoint `#1C1C1EFF` width 1.6 or pencil, in a 240 × 180 pt canvas). Colors: yellow (note
`#FCE38A`, icon `#F5C451`), blue (`#CFE0FA`, `#8DB8F2`), green (`#D4EDC9`, `#8BD17C`), pink (`#F9D3E3`, `#F29BC1`).
Icon placement (core: `StickyLayout.iconCenter(anchor, pageSize)`): a 22 pt rounded square (radius 4) centered on the
point when it is within 40 pt of the page's left or right edge, or `pinned`; otherwise at the same y, 16 pt inside the
nearest side edge (the margin), clamped to the page. EPUB icons sit in the right margin of the screen page at the
line of their position.

**Notes sheets**: each book with at least one sheet has one notebook in `notes/` (`book_notebooks`), titled «Notas —
<Título>», created with the first sheet; deleting the last sheet deletes the notebook (Libreta notebooks always keep
one page). A sheet **is** a Libreta page of that notebook: paper (`PaperSpec`), elements (strokes, plain text boxes),
undo log (sessions `lecturas-mac`, `lecturas-ipad`, `lecturas-android`, `cli`). The notebook's page order is kept
equal to `sheets.position` order (a new sheet is inserted at the sort key between its neighbours by position, ties by
creation). Paper: template `ruled-medium` («Rayado», default), `grid-5` («Cuadriculado») or `blank` («Liso»), color
`white`; size = the current PDF page's size (custom size, clamped to 200…2000 pt a side) so a «Calco» sheet overlays
the page 1:1; A5 portrait (419.53 × 595.28) for EPUB. `ref_json` = the locator of the current page at creation;
`ref_label` = «p. 47» (PDF) or the title of the EPUB TOC entry containing the locator (≤ 80 characters, ellipsized),
or '' and `ref_json` NULL when the EPUB has no such entry (RFC). `position` = page (PDF) or progression × 1e6 (EPUB).
**Content hash** of a sheet = lowercase sha256 of the canonical JSON `{paper, background, elements:[{kind, data,
stroke?}] in z order}` (no ids, no timestamps): two sheets with the same content have the same hash.

**Sends** record every delivery to Libreta (see «Libreta integration»); a sheet is *new or changed* when it has no
`sheet_sends` row, or its current content hash differs from the hash of its most recent send. Empty sheets (no
elements) are never sent.

**Length** (filter and «412 p. · Largo»): PDF uses `page_count`. EPUB `page_count` is the estimate ⌈letters ÷ 1800⌉
(letters = Unicode L/N scalars of all linear spine text, minimum 1); the ficha shows «Capítulos: n» and «≈ 230 p.».
Buckets: **Corto** < 100, **Medio** 100–300 (inclusive), **Largo** > 300. Pinned: `pure/length.json`.

## Import pipeline

`Importer` in the core, identical in Swift and Kotlin, used by the apps and `lecturas add`. A batch is a list of
files and folders; folders are walked recursively (hidden entries and dot-folders like `.covers` skipped, directory
symlinks not followed), keeping files whose extension is `.pdf` or `.epub` (any case), in code-unit order of their
relative paths. Each file goes through these steps (RFC «Cargar libros»), and its status is reported as it changes.

1. **Choose / detect.** A file is a PDF when `%PDF-` appears in its first 1024 bytes; an EPUB when it is a zip whose
   `META-INF/container.xml` names an OPF rootfile (a first `mimetype` entry is not required). Anything else is
   «Rechazado · no es PDF ni EPUB». Encrypted EPUBs (`META-INF/encryption.xml` with encrypted content, or `rights.xml`)
   are «Rechazado · EPUB protegido (DRM)»; PDFs that need a user password «Rechazado · PDF protegido con contraseña».
   The original is opened read-only, never moved, renamed, modified or deleted.
2. **Duplicates.** SHA-256 of the file (streamed). If `files` has it: «Omitido · ya está: <título>» (no change).
   Duplicates inside the same batch are omitted the same way.
3. **Local metadata.** Embedded first, then the file name for what is still missing:
   - PDF: Info `/Title` (unless junk by Libreta's `PDFImporter.usableTitle`), `/Author` (unless junk: empty,
     «Unknown», «Administrator», «Admin», «user», «owner», «Autor», containing `@`, or equal to `/Creator`); XMP
     (`dc:title`, `dc:creator` sequence, `dc:publisher`, `dc:language`, `dc:date` / `prism:publicationDate` /
     `prism:coverDate` → year, `prism:isbn`, `dc:identifier` with `isbn`/`urn:isbn:`); XMP wins over Info when both
     are usable; publisher also from Info `/Publisher`, ISBN from Info `/ISBN`; language from XMP, else catalog
     `/Lang`. Info `/CreationDate` is **not** a year (it is the file's date). If no ISBN was found, the first valid
     ISBN-13 (978/979, checksum) or ISBN-10 (checksum) following the word «ISBN» in the text of pages 1–6 is used.
   - EPUB (OPF): the first `dc:title` (EPUB 3: the one refined `title-type main` if any); `dc:creator`s with role
     `aut` or no role, in order, joined «, »; year = first four digits 1000–2999 of `dc:date`; `dc:publisher`; first
     `dc:language`; ISBN from `dc:identifier` (`opf:scheme="ISBN"`, `urn:isbn:` or a value that validates).
   - File name fallback, on the stem (extension removed, NFC, `_` → space): `^(?<author>.+?) [-–] (?<title>.+?)(?:
     \((?<year>\d{4})\))?$`; without « - »: title = the stem without a trailing «(YYYY)» or «_YYYY», year from it.
   - Normalization: control characters removed, whitespace collapsed, trimmed; title ≤ 300, author ≤ 300, publisher
     ≤ 200 scalars; year 1000–2999 or null; language lowercased BCP 47 (`es`, `es-ar`), primary subtag ≤ 3 letters, else
     ''; ISBN digits and X only (hyphens dropped) when valid, else ''. A book always has a title: else «Sin título».
   Pinned: `pure/metadata.json` (`filename.parse`, `isbn.find`, `isbn.normalize`, `author.isJunk`), `scenarios/
   import.json` over committed corpus files.
4. **Pages / chapters / TOC.** PDF: page count (≤ 10 000, else «Falló · demasiadas páginas (n)»), outline entry count.
   EPUB: chapters = top-level entries of the nav document's `toc` nav (EPUB 3) or NCX `navMap` (EPUB 2); without either,
   the number of linear spine items; `page_count` estimated (see «Length») from the sanitized spine text read here, `toc_count` = top-level
   entries.
5. **Cover** (exact rules):
   - EPUB: the manifest item with `properties="cover-image"`; else the item named by `<meta name="cover"
     content="id">`; else the first `<img>`/`<image>` of the document referenced by the guide's `type="cover"` or the
     first spine item when its body holds exactly one image and < 100 letters; else none. Must be JPEG/PNG/GIF/WebP
     within the image limits.
   - PDF: page 1 **looks like a cover** when `facts.letters ≤ 400` **and** `facts.largestImageCoverage ≥ 0.5`
     (`PDFPageFacts`, core: `cover.looksLikeCover`, pinned by `pure/cover.json` and `pdf/facts.json` over committed
     PDFs: photo cover, cover with title text over a full-bleed image, text-only title page, scanned text page (image
     ≥ 0.5 but > 400 letters of OCR), blank page, vector-only cover). Then the page is rendered by the platform (Apple
     CoreGraphics, Android `PdfRenderer`) to 1200 px tall on white.
   - None: `cover_json.mode = generated`, `source = null`. With a cover: `mode = book`.
   - `cover_color`: the book cover's mean color over a 16 × 24 downsample (platform decoder, sRGB), or the generated
     cover's palette color. Stored; the Focus tint derives from it (core `FocusTint.background`).
6. **Copy and name.** Name = `FileNaming.name(author, title, year, ext)`:
   - Author part: authors split by `AuthorList.split` (on `;`, « & », « y », « and »; on «, » only when every part
     has at least two words, so «Churchill, Ruel V.» stays one author). One author → the name as written; two or
     three → their surnames (last word of each) joined «, »; four or more → first surname + « et al.».
   - «<autor> - <título> (<año>).<ext>»; no author → «<título> (<año>).<ext>»; no year → without « (<año>)».
   - Sanitized: `:` → « -», `/` and `\` → `-`, `* ? " < > |` and control characters removed, leading dots removed,
     whitespace collapsed, NFC; the stem is cut at a cluster boundary (a scalar plus its combining marks) so the whole
     name, with a possible « (99)», fits 240 UTF-8 bytes, ending in «…» when cut.
   - Collision: when another file has the same name compared case- and normalization-insensitively, « (1)», « (2)», …
     go before the extension.
   - The bytes are copied to `tmp/` (Apple: `copyfile` with `COPYFILE_CLONE`, an APFS clone when on the same volume),
     the sha256 verified, flushed (`F_FULLFSYNC` / `fsync`), renamed into `books/`, the directory flushed, then the
     rows committed (`files`, `books`, `book_tags`, `meta_fts`) in one transaction. A crash leaves at most a file in
     `tmp/` (removed at launch) or a file in `books/` without a row (removed by maintenance).
   - **Renaming on edit:** when title, author or year change, the name is recomputed; if it differs, a free name is
     found (ignoring the book itself), the file is renamed and the row updated in one transaction (renamed back if the
     commit fails). Pinned: `pure/naming.json` (`author.split`, `filename.build`), `scenarios/naming.json` (collisions,
     « (1)», rename on edit, case-only renames on case-insensitive volumes).
7. **Text for search** (background). `text_state = pending` at insert; the indexer takes books FIFO by `added_at`
   (Mac/iPad: 2 at a time; Android: 1; the CLI: inline unless `--index later`) and writes `page_text` in transactions of
   25 units, updating `text_units_done` (resumes after a relaunch). PDF units are pages (`pageTexts` with Lecturas'
   limits); EPUB units are linear spine items (the sanitized document's `textContent` per block, blocks separated by
   `\n`). A book can be opened while it indexes. **«Sin texto»**: when indexing ends and ≥ 90 % of the pages have fewer
   than 20 letters, `text_state = none` (rows kept for the few pages that have text); the ficha and the load list say
   «Sin texto (escaneado)» and only metadata search finds it (OCR is out of scope). Budget exceeded or a parse error:
   `failed` with `text_error` (Spanish), shown in the ficha with «Reintentar».
8. **Ficha.** After a batch, the ficha dialog (mockup Ficha) walks the newly loaded books («Ficha · 1 de 2»): category
   (default «Libros», or the batch's `--category`), tags, corrections. «Guardar y siguiente», «Saltar el resto».

**Batch UI and status.** A batch shows a list with one row per file: «Cargando…», «Cargado», «Cargado · sin texto
(escaneado)» (once known), «Omitido · ya está: <título>», «Rechazado · <motivo>», «Falló · <motivo>», «Cancelado»;
header «n archivos · c cargados · o omitidos · f fallaron». «Cancelar» stops the batch: the file in progress finishes
or rolls back its current step atomically (never a half-copied book), files not started become «Cancelado». The core
API is `Importer.run(paths, options, progress:, isCancelled:) -> [ImportResult]` (Kotlin: a `Flow` of statuses).
Entry points: «Cargar» (system file picker, files or a folder, multiple), drag and drop on the library (Mac, iPad),
«Compartir → Lecturas» / «Abrir en Lecturas» (iPad document types; Android SEND/VIEW), `lecturas add`.

## Generated covers

Deterministic and computed **entirely in the core** as a `CoverLayout`; platforms only draw it. Same input → identical
layout JSON in Swift and Kotlin (pinned by `conformance/covers/`).

**Palette** (id, Spanish name, background, ink):

| # | id | «Nombre» | background | ink (title; author at 85 %) |
| --- | --- | --- | --- | --- |
| 0 | `verde` | Verde | `#2F5D50` | `#FFFFFF` |
| 1 | `terracota` | Terracota | `#B5532F` | `#FFFFFF` |
| 2 | `azul` | Azul | `#3D5A80` | `#FFFFFF` |
| 3 | `marino` | Marino | `#1F3B66` | `#FFFFFF` |
| 4 | `ciruela` | Ciruela | `#6B4C8A` | `#FFFFFF` |
| 5 | `ocre` | Ocre | `#D9B44A` | `#2A2418` |
| 6 | `oliva` | Oliva | `#8C8A3E` | `#FFFFFF` |
| 7 | `topo` | Topo | `#7A6C5D` | `#FFFFFF` |
| 8 | `grafito` | Grafito | `#3A3A3C` | `#FFFFFF` |
| 9 | `granate` | Granate | `#8E2C3E` | `#FFFFFF` |

**Automatic color**: title key = NFKD → remove Mn → lowercase (Unicode default) → whitespace runs to one space →
trimmed («sin titulo» if empty); index = FNV-1a 32-bit over its UTF-8 bytes, mod 10. `cover_json.color` overrides it.

**Layout** in cover units: width 1000, height 1500 (aspect 2:3); platforms scale uniformly; all numbers rounded to
0.01. Fonts: title `STIXTwoText-Medium`, author `Inter-SemiBold`, measured with `shared/fonts/metrics/*.json`
(advance widths per code point, `unitsPerEm`, ascender, descender); widths are the sum of advances (no kerning, no
ligatures; platforms draw with kerning and ligatures **off** so their widths equal the core's). A code point missing
from the table measures as «o». Clusters = a scalar plus following combining marks (M*), variation selectors and
ZWJ-joined scalars (no platform segmentation).
- Background: the palette color, full bleed. Spine: rect x 0…28 black at 12 % alpha; line x 28…30 white at 10 %.
  Corner radii for platforms to clip: left 8, right 16.
- Margins: left/right 80, top 110, bottom 90; text width 840.
- **Author block** (when `showAuthor` and the author is not empty): names from `AuthorList.split`, each uppercased
  (Unicode full mapping, locale-independent: ß → SS), joined « · »; size 34, tracking 0.08 em after every cluster but
  the last, line height 44.2; wrapped greedily at « · » boundaries into at most 2 lines, each line ellipsized («…») by
  dropping trailing clusters while too wide; the last baseline at y 1410; color = ink at 85 %.
- **Title block**: sizes tried in order **104, 92, 80, 70, 62, 54**; line height lh = 1.12 × size; baseline of line
  k (0-based) = 110 + A × size + k × lh, with A = ascender ÷ unitsPerEm and D = |descender| ÷ unitsPerEm of the title
  font. Bottom limit = (first author baseline − A_Inter × 34) − 60 (A_Inter = Inter's ascender ÷ unitsPerEm) when there is an author block (first author baseline
  = 1410 − (n − 1) × 44.2 for n author lines), else 1410. Max lines at a size = min(5, the largest m ≥ 1 with 110 +
  A × size + (m − 1) × lh + D × size ≤ bottom limit). Greedy wrap at break opportunities: after spaces (the space is dropped at the break), and after
  `-` `–` `—` `/` inside words. The first size at which every line fits the width and the line count fits is chosen.
  If none fits: size 54; a word wider than the line is broken at the last cluster where prefix + «-» fits (at least 3
  clusters before the break); if the lines still exceed the maximum, the last kept line is ellipsized: trailing clusters
  (and then trailing spaces and punctuation `,.;:`) are dropped until line + «…» fits.
- Output `CoverLayout {width, height, background, ink, corners {left, right}, spine {width, shade, line},
  title {font, size, lineHeight, lines:[{text, x, baseline, width}]}, author? {font, size, tracking, alpha, lines:[…]}}`,
  `x` always 80 (left aligned, as in the mockups). `CoverLayout.json` is the conformance form.
- Pinned by `covers/layout.json`: short and long titles, a 40-character word, hyphenated and slash-joined titles,
  accents, ñ, ß, Greek, emoji, empty title, 1/2/3/5 authors, `showAuthor` false, every palette color, explicit vs
  automatic color; `covers/hash.json` the automatic index for 200 real-looking titles.
- **Focus tint** (`FocusTint.background(rgb)`, pinned by `pure/tint.json`): to HSL; s' = min(s, 0.45); l' = clamp(0.72 ×
  l, 0.14, 0.30); back to sRGB rounded to integers. Example: `#2F5D50` → a dark green close to the mockup's
  `#2E4A41`.
- **Overrides** in the ficha (mockup Ficha) and `lecturas cover`: «Del libro» / «Generada» (segmented; «Del libro»
  disabled with «El PDF no trae portada» / «El EPUB no trae portada» when there is no cover image), the 10 color
  swatches (accessibility: their Spanish names), «Mostrar autor», and in a «⋯» menu «Usar la página…» (PDF) and
  «Elegir imagen…». Switching to «Generada» and back to «Del libro» restores the same image (the file stays).

## Library UI

Per mockups Main, Search, Android. Header (56 pt bar): logo + «Lecturas» + «n libros»; segmented «Focus» /
«Cuadrícula» / «Estante» (remembered); search field «Buscar títulos, autores y dentro de los libros» with «⌘F» hint
(Android: a search icon); «+ Cargar» (accent); «Ajustes». Android compact: title + search + view toggle + «⋯»,
«Cargar» as a 58 dp FAB (mockup Android).

- **«Seguir leyendo»** row (hidden when empty): books opened in the last 60 days and not finished (fraction < 0.98),
  newest `opened_at` first; as many cards as fit (iPad landscape 3, Mac by width, Android compact 1): cover (40 × 56),
  title, «p. 132 de 412 · hace 2 h» or «Cap. 7 · 41 % · el lunes», progress bar (accent). A tap opens the reader at the
  stored locator. Relative times (core `Format.relativeTime`, pinned): «ahora» (< 1 min), «hace n min», «hace n h»
  (same day), «ayer», «el lunes»…«el domingo» (< 7 days), else «12 dic.» («12 dic. 2025» another year).
- **Filter chips** (52 pt row): «Todos» (clears categories), one chip per category with books («Libros 42»), the two
  guide categories as one chip «Guías n» that toggles both (the grid's filter sidebar lists them separately), «+»
  (new category), a divider, «Corto», «Medio», «Largo» (selected: «Largo · 300+ p.», «Corto · <100 p.», «Medio ·
  100–300 p.»), «Etiquetas ▾» (popover: searchable tag list with counts, multi-select), and the sort chip at the end.
  Semantics: categories OR, lengths OR, tags AND (a book must carry every selected tag), groups combined with AND.
  A tap toggles a chip; selected chips use accent soft with accent border. Pinned: `scenarios/filters.json`.
- **Sort**: «Título», «Autor», «Año» (newest first), «Recién agregados», «Recién leídos» (default; never-opened books
  after, by `added_at` desc), «Páginas» (fewest first); «Invertir orden». Ties by `title_key`, then `id` (same order in
  both cores). Remembered per device.
- **Focus carousel** (default view): the focused cover large in the center (iPad 254 × 364 pt, Android 220 × 316 dp,
  Mac scaled to the window's height: 48 % of the carousel area), with a 3 pt white outline 6 pt outside; neighbours
  rotated in 3D around the vertical axis (first ±44° at 71 % size, second ±52° at 59 % and 70 % opacity; perspective
  1300 pt), 2 per side on iPad landscape, up to 3 on wide Macs, 1 on Android compact (mockups). The area behind is
  tinted with `FocusTint.background(cover_color)` of the focused book, cross-fading in 250 ms. Below the covers: title
  (STIX Two Text 22, white), «Autor · Año», chips (category, «412 p. · Largo», the first tag, and «Leído 32 %» /
  «Sin abrir» / «Terminado»), buttons «Seguir en p. 132» (or «Leer» / «Seguir en el cap. 7») and «Ficha»; corner text
  «7 de 15 · ←/→ o desliza». Navigation: ←/→ keys, swipe or drag with the finger, the pencil or the mouse, two-finger
  horizontal trackpad scroll, the ‹ › buttons; momentum snaps to one item; tapping a side cover focuses it. Enter or a
  tap on the focused cover resumes the **reader** at the saved position (decision, 2026-12-12). Use the info
  button, long press, right click or ⌘I on Mac for the ficha. The focused book is remembered.
  Performance: covers are pre-decoded thumbnails at the displayed size × scale (generated covers drawn once into
  the same cache), only the visible ±4 items are live views/layers; Reduce Motion: no rotation, neighbours flat and
  dimmed, cross-fade instead of slide.
- **Cuadrícula**: covers 104 pt wide (2:3), title (2 lines, semibold 12.5), meta line («Física · 1 012 p.»); arrow
  keys move the selection, a tap, Enter or ⌘↓ resumes reading, long press or right click offers Ficha; same chips, plus (windows ≥ 1000 pt)
  the filter sidebar of the Search mockup (Categoría with counts, Largo, Etiquetas).
- **Estante** (decision, 2026-12-26; mockups Estante, EstanteTarjeta, EstanteAndroid, EstanteLomos): the library as a
  bookcase. A PDF or an EPUB has no spine, so the core generates one and arranges every shelf (`ShelfLayout`, pinned by
  `pure/shelf.json`); platforms only draw it, in whole points (dp on Android).
  - **Sections**: «Leyendo» first (the «Seguir leyendo» books that pass the filters; the «Seguir leyendo» row is
    hidden in this view), then one section per document type with books, in the order of the type chips, each with the
    books that pass the filters, in the current sort, minus those already in «Leyendo». A section fills as many rows as
    it needs; under each row a board carries the section's name and count («LIBROS · 26») on the section's first row.
  - **Spine** (`ShelfLayout.spine`): background `cover_color` (not a color → Topo `#7A6C5D`); ink `#2A2418` when the
    integer luma (299 R + 587 G + 114 B) ÷ 1000 is ≥ 150, else white; thickness = clamp(16 + 0.045 × pages, 22, 60);
    with h = FNV-1a of the cover title key (the hash of the automatic cover color): height = 160 + 12 × ((h >> 8) mod 3)
    and band = (h >> 12) mod 3 (0 none, 1 a light band at both ends, 2 a dark band at the top). The title runs down the
    spine (STIX Two Text 13, 11.5 under 28 pt), one line, cut with «…»; from 30 pt of thickness the first author's
    surname goes at the foot (Inter 8.5, upper case).
  - **Row** (`ShelfLayout.rows(books, width, metrics, featured)`): metrics regular (scale 1, face-out covers 122 wide)
    from 600 pt of width, else compact (scale 0.86, covers 104 wide; every size above × scale, rounded half up);
    padding 16 × scale at both ends. In order, a row takes: its **face-out covers** (the first books left; 3 when the
    room between the paddings is ≥ 900, 2 from 520, 1 from 300, else none; one more in «Leyendo» while they take at
    most 66 % of the room), right-aligned 12 apart; a **pile** of three lying flat (rows with ≥ 700 of room and nine or
    more books left, when the hash of the next title is even; widths 176, 162 and 148 × scale, heights clamp(14 +
    0.022 × pages, 22, 34) × scale); then the **upright spines** that fit, 2 apart, the last one leaning 7° when the row
    has four or more. Every book appears exactly once. Face-out covers draw the book's cover (its image or the generated
    one); in «Leyendo» with a 4 pt progress bar along the foot.
  - **Card**: a tap or click on a book (Space on Mac) opens its card over the dimmed shelf (iPad and Mac: centred,
    620 pt wide at most; Android and windows under 600 pt: a bottom sheet): the cover, title, author, «Libro · Leído
    32 %» (the type as the ficha names it), the progress bar with «p. 132 de 412 · hace 2 h», and the buttons «Seguir en p. 132» (the Focus button's
    texts), «Ficha» and «⋯» (Eliminar…). Escape, the ✕, Back on Android or a tap outside closes it. Enter or a double
    click on a book resumes reading without the card; ⌘I opens the ficha; ←/→ move the selection along the shelf in
    reading order and ↑/↓ by row (with the card open, the card follows). A long press or a right click on Mac and
    iPad opens the book's menu (Leer, Ficha, Eliminar…); a long press on Android opens the ficha, as in Cuadrícula.
  - Choosing the view: the header's view button goes Focus → Cuadrícula → Categorías → Estante → Focus (the view
    menu on Mac: «Estante», ⌥⌘4); Android has a fourth view button in the top bar.
  - Accessibility: every book is a button named like a grid item; the boards and the wood are decoration; Reduce
    Motion: the card appears without the scale animation. The view is remembered like Focus and Cuadrícula.
- **Search** (⌘F or the magnifier; mockup Search): one field searching at the same time **metadata** (title, author,
  tags, publisher, ISBN) and **full text**. Results replace the carousel/grid while the field holds text: section «Por
  título, autor y etiquetas · n libros» (covers with the matching field shown and the match marked), then «Dentro de
  los libros · p páginas en b libros»: rows with the cover, title, «p. 847» (EPUB: the chapter) and the snippet with
  the matches marked (yellow at 60 %); the first 4 text hits, then «Ver las n páginas restantes». A tap on a metadata hit resumes
  reading; on a text hit opens the reader at that page with the phrase highlighted (and the in-book search primed
  with the query). The filters apply to both sections. Core `Search.run(query, filters, limit)`:
  - Query parsing = LibretaCore's FTS query builder (every term a quoted prefix, all required); quotes typed by the user
    make a phrase.
  - Metadata hits ranked by bm25 (weights title 10, author 6, tags 5, publisher 2, isbn 2) with books whose title starts
    with the query first.
  - Text hits: first the pages where the terms appear **as a phrase** (FTS5 phrase query, last term as prefix), then
    pages matching all terms, each group by bm25; at most `limit` (default 200) pages. A hit has `bookId`, `unit`,
    `text` (snippet without markers, one line: line-break runs → one space, ~32 tokens) and `matches` (UTF-16 ranges),
    like Libreta's hits. Pinned: `scenarios/search.json`.
- **Ficha** (from the library: a sheet/panel with the same layout as the mockup Ficha, in view mode with «Editar»;
  after loading: directly editable): cover with overrides; Título, Autor, Año, Editorial, ISBN, Idioma; Páginas (or
  Capítulos and «≈ n p.») read-only; Categoría (pills, «+ Nueva categoría»); Etiquetas (token field with autocomplete
  of existing tags by key prefix, with counts, «Crear «Parc»» when nothing matches; ⏎ or «,» commits a tag);
  «Cargado el 11 dic. 2026»; «Archivo original: fisica_sears_vol2.pdf» (read-only); the preview «Se guardará como
  <name>» while editing; facts «864 páginas · Índice: 18 capítulos · Texto: indexando… 41 %» (or «Sin texto
  (escaneado)», «sin índice»); counts «6 hojas · 12 resaltados · 3 notas adhesivas · 4 marcadores». Actions: «Leer»,
  «Abrir en Libreta» (PDF only; EPUB shows it disabled with «Libreta abre PDF, no EPUB»), «Editar», «Exportar»
  (.lecturas, PDF con anotaciones, notas .libreta) and «Eliminar» (confirmation «¿Eliminar «Título»? Se borran el
  libro, sus anotaciones y sus notas. El archivo original no se toca.»). Validation messages in Spanish (year
  1000–2999, language code, ISBN checksum as a warning «El ISBN no parece válido» that still saves).

## Reader

Opens at the stored progress locator (first page for a new book) in **page-by-page** mode with **Mano** active.
Chrome (mockups Reader / ReaderCalco): top bar 56 pt («‹ Biblioteca», title + «4.3 Integrales de contorno · p. 132 de
412», buttons Índice, Buscar en el libro, Marcar página, Enviar página actual a Libreta, Notas, Más opciones), tool row
52 pt (the 4 tools, the color swatches of the active tool, a one-line hint at the right), page area, bottom scrubber
48 pt. A tap in the central third of the page toggles the chrome (bars slide away; the page grows).

- **Turning pages**: horizontal swipe (≥ 40 pt or a fling > 300 pt/s) with the finger always, and with pencil or mouse
  under Mano; a tap in the left/right 18 % of the page; ←/→, PgUp/PgDn; Space / ⇧Space (a Space press released within
  300 ms without a drag; held longer it is the temporary Mano, see «Tools»). Page curl is not used: a 200 ms slide.
  Neighbouring pages (±2) are pre-rendered.
- **Two pages**: on Mac and iPad when the reader area is landscape (width ≥ 1.2 × height and ≥ 900 pt), PDF pages show
  as spreads: page 1 alone on the right, then 2–3, 4–5… (as the mockup's 846–847); the label reads «p. 846–847 de
  1 012». EPUBs show two columns. Setting «Dos páginas en horizontal» (default on).
- **Continuous scroll** (setting «Scroll continuo», per device): a vertical strip of pages 16 pt apart, fit width,
  like Libreta; progress = the page at the viewport's top third.
- **Zoom**: pinch in both modes, ⌘+ / ⌘− / ⌘0 on Mac and iPad keyboards, double tap toggles 100 % ↔ 200 % at the
  point; 100 % = fit page (spread) in page mode, fit width in continuous mode; range 100–800 %. While zoomed in, drags
  pan; a swipe turns the page only at the pan edge.
- **Progress**: PDF fraction = last visible page ÷ pages; «Terminado» at the last page. EPUB: progression (see «EPUB»)
  and the current chapter. Saved on every page change (debounced 500 ms) and when the app goes to the background;
  `books.opened_at` is set on open.
- **Bottom scrubber**: «p. 1» at the left, a slider, «p. 132 de 412» at the right (EPUB: «Cap. 7 · 41 %»). Dragging
  shows a bubble with the page's thumbnail (120 pt tall, low resolution, cached; EPUB: the chapter title and %) and
  the target label; release jumps. Numbers of four or more digits group thousands with a no-break space («1 012»,
  core `Format.number`).
- **Índice panel** (side panel, left, 300 pt; mockup ReaderCalco): tabs «Índice», «Marcadores», «Resaltados»,
  «Notas · n». Índice: the PDF outline (`PDFOutline.read`) or the EPUB nav/NCX, nested by level with disclosure
  triangles; top-level entries are always shown, the branch containing the current section is expanded, the current
  section is marked (accent soft background, `aria-current`), page numbers at the right (EPUB: none); a tap jumps
  (entries without a resolvable target are dimmed and say «Sin destino»). Top-level entries that have two or more
  levels below them are drawn as small uppercase section headers (mockup «PARTE 3 · ELECTROMAGNETISMO»). Footer «Del
  esquema del PDF · toca para saltar». Current section = the last entry in document order whose target is at or before
  the current position (deepest such entry). No TOC: «Este libro no trae índice» and a grid of page thumbnails
  (EPUB: the spine items with their first heading).
- **Bookmarks**: the ribbon in the page's top-right corner (44 × 44 pt hit area) and «Marcar página» (⌘D) toggle a
  bookmark on the current page (spreads: the focused page, see «Notes»); a bookmarked page shows the ribbon filled
  (accent). Optional name: long-press the ribbon or edit in the Marcadores tab. EPUB: a bookmark stores the locator
  of the first visible character; the ribbon is filled when a bookmark falls inside the current screen page.
  Marcadores / Resaltados / Notas tabs list entries in page order with their page («p. 47», EPUB the chapter), text
  excerpt or name, color; a tap jumps; swipe / context menu to delete or rename / recolor.
- **Search in the book** (⌘F in the reader): a field in a popover (Android: a top sheet) with the list of hits, each
  with its snippet and page; ↑/↓ (⌘G / ⇧⌘G) go from one to the next; hits are drawn on the page (yellow-orange
  outline + 25 % fill) and the current one is centered. Uses `text_fts` for the book (phrase-first like the library)
  and the positioned text (PDF) / the EPUB text map to get the geometry; before indexing finishes, the pages not yet
  indexed are searched by extracting on the fly («Buscando… p. 300 de 1 012»).
- **PDF links** inside the book (internal GoTo) work under Mano; external URI links show the URL with «Copiar
  enlace» and never open (no network).

### EPUB

- Container read through the core's bounded zip reader; the OPF, nav/NCX and every XHTML/SVG document go through
  `EPUBSanitizer` (core, pinned by `epub/sanitize.json`): parsed with the bounded XML reader (HTML5 named entities from a
  built-in table, no DTD processing), `<script>`, `<iframe>`, `<object>`, `<embed>`, `<form>` elements and their content,
  `on*` attributes, `javascript:`/`data:text/html` URLs and `<meta http-equiv>` removed; `<link rel=stylesheet>` kept
  only for manifest items; remote URLs (`http:`, `https:`, `//…`, `ftp:`) in `src`/`href`/`xlink:href`/CSS `url()` and
  `@import` replaced by `about:blank`; the result serialized as XHTML. The sanitized document, the text map (element
  path → text offsets) and the spine text all come from the same tree.
- Rendering: a web view per screen (Apple `WKWebView`; Android `WebView`) loading the spine item from a private
  scheme (Apple: `WKURLSchemeHandler` for `lecturas-epub://book/<path>`; Android: `shouldInterceptRequest` for
  `https://lecturas-epub.invalid/<path>`) that serves only manifest items of that book, sanitized, as
  `application/xhtml+xml` (documents) or their media type; anything else gets an empty 404. Apple: page content
  JavaScript off (`WKWebpagePreferences.allowsContentJavaScript = false`), the paginator runs in its own content world,
  a `WKContentRuleList` blocks every `http(s)` load. Android: `blockNetworkLoads = true`, `allowFileAccess = false`,
  `allowContentAccess = false`, JavaScript enabled only for the paginator with a CSP `script-src 'nonce-<random>'`
  header on every served document (book scripts are already stripped and lack the nonce), no JavaScript interfaces
  except the paginator's message channel (`WebMessagePort`). No cookies, no storage, no service workers.
- Paginator (one bundled script, `shared/epub/paginator.js`, same on both platforms): CSS multi-column layout sized to
  the viewport (column width = viewport − 2 × margin; margins 48 pt on iPad/Mac, 24 dp on phones), pages by
  translation; reports pages per spine item, the visible range as (path, offset), hit-testing for selection, rects
  for ranges (highlights, search hits, sticky icons) and block boxes (marker strokes). Settings («Aa» in «Más
  opciones»): font size 7 steps (14, 16, 18 default, 20, 22, 26, 30 px), «Serif» (STIX Two Text) / «Sans» (Inter),
  background «Blanco» (`#FFFFFF` / text `#1D1D1F`), «Sepia» (`#F4ECD8` / `#3B2F1E`), «Oscuro» (`#1E1E20` / `#E6E3DD`);
  line height 1.5, justified with `hyphens: auto` in the book's language; the user stylesheet overrides the book's
  fonts and colors (`!important`) but keeps its structure (headings, emphasis, tables); images max 100 % of the column
  width and height. Fixed-layout EPUBs (`rendition:layout pre-paginated`) show one spine item per page scaled to fit;
  the text settings do not apply.
- **Progression** = (letters of the linear spine items before the current one + letters of the current one before
  the first visible character) ÷ total letters (core `EPUBText.progression`, from the spine text). Chapter = current
  TOC entry (see Índice). Label «Cap. 7 · 41 %» (the entry's own number if its title starts with one, else its
  position among top-level entries; core `Format.chapterLabel`).

### Tools

Four tools in the tool row (mockup Reader): **Mano** (default), **Resaltar texto**, **Marcador libre**, **Nota
adhesiva**. The **finger always navigates** (turn, scroll, zoom, open what it taps); the **Apple Pencil, S Pen and
mouse/trackpad clicks** do what the active tool says. The active tool is remembered per device (not per book).
Highlight colors for both highlighters: **amarillo** `#F5D547`, **verde** `#8BD17C`, **azul** `#8DB8F2`, **rosa**
`#F29BC1` (swatches with Spanish labels), drawn at 45 % with multiply on white/sepia pages and normal blending at 35 %
on the dark EPUB background.

| Tool | Exact interactions |
| --- | --- |
| **Mano** | Pencil, finger and mouse only turn pages, scroll, pan and zoom. Tapping a highlight opens its menu; tapping a sticky icon opens the note; tapping a marker stroke does nothing. Never creates or changes anything. Mac cursor: open hand (closed while dragging). Hint: «Mano: el Pencil pasa páginas y abre notas, nunca raya». |
| **Resaltar texto** | Pencil/mouse press-drag over text selects from the character under the start point to the one under the current point in reading order (core `TextSelection.range(from:to:)` over the positioned text / EPUB text map), extended to whole words at both ends; the live preview is drawn in the chosen color; release creates the highlight (one row). On a page with no text the drag draws a rectangle → rectangle highlight. A tap on an existing highlight (any tool but Marcador libre's eraser) opens its menu: the 4 colors, «Nota» (text field; a highlight with a note shows a small dot at its end), «Copiar», «Borrar». |
| **Marcador libre** | Freehand translucent strokes with LibretaCore's highlighter ink (chisel, alpha 0x59, under the page's other annotations), widths 12 / 18 / 24 pt, same 4 colors. Option «Borrador»: the stroke eraser removes whole marker strokes the pen touches (radius 8 pt). S Pen with the button held and the Apple Pencil's «cambiar a goma» double-tap action erase while Marcador libre is active. |
| **Nota adhesiva** | A pencil tap or a click on the page creates a note at that point (current sticky color, default amarillo) and opens it: a 226 pt wide card («Nota · p. 846», buttons «Escribir con teclado» and «Cerrar nota», «⋯» = Color, Borrar) where the pencil writes ink and the keyboard types text (both can coexist; ink below, text above). Closed, it is the 22 pt colored square (see `StickyLayout`) with accessibility label «Nota adhesiva: <first words>» / «Nota adhesiva manuscrita». A tap (any tool, the finger too) opens it; dragging the icon (pencil/mouse, or finger after a 0.4 s long press) moves it (`pinned` true). An empty note closed without content is deleted. |

- **Previous tool**: Apple Pencil double tap / squeeze follow `UIPencilInteraction.preferredTapAction` /
  `preferredSqueezeAction` (`switchPrevious` → previous tool; `switchEraser` → Marcador libre's eraser while in
  Marcador libre, else previous tool; `showColorPalette` → the swatches popover; `ignore` → nothing). S Pen: a press
  and release of the side button without touching the screen → previous tool; held while touching in Marcador libre →
  erase. As in Libreta.
- **Space held** (Mac, iPad hardware keyboard): while Space is held longer than 300 ms or a drag starts during the
  press, the tool is Mano; releasing returns to the previous tool. ⌘1–⌘4 choose the tools; ⌘Z / ⇧⌘Z undo / redo
  annotation actions of this reader session (create, delete, recolor, move, note text); deleting from a menu also shows
  a banner «Resaltado borrado · Deshacer».
- Everything is saved immediately (one transaction per gesture) in `lecturas.db`; **nothing is written into the PDF
  or the EPUB**. Rendering order on a page: page → highlights and marker strokes (multiply layer) → search hits →
  sticky icons → selection preview. All overlays are drawn from the core's geometry (quads, outlines) so the three
  platforms place them identically.

## Notes

One notebook per book (see «Data model»), opened inside the reader; the book and the sheet are used at the same time:
the reader keeps its own page and tool, the sheet its own tool.

- **Open / close**: the «Notas» bar button or ⌘⇧N toggles the sheet. If the book has no sheet yet, the first one is
  created at the current page.
- **Two presentations**, chosen in the sheet's header («Panel» / «Calco»), remembered per device:
  - **Panel**: slides in from the right, 40 % of the reader's width on Mac and landscape iPad (min 320 pt, max 60 %),
    the book beside it; in portrait iPad and on Android compact/medium widths it takes the bottom half (35–70 %). The
    border is dragged to resize (remembered). Contents (mockup Reader): the side-panel tabs (the «Notas · n» tab
    active), the sheet's tool row, «+ Hoja en p. 132», «Hoja actual» with the sheet fit to the panel's width (scrolls
    vertically, pinch zoom 50–400 %), «Otras hojas de este libro» (the 3 nearest sheets by position, thumbnails with
    their label; a tap makes one current), footer «Enviar notas a Libreta» + «Solo esta hoja» and the caption «Van al
    cuaderno «Notas — <Título>» en Libreta · n nuevas desde el último envío» (or «Todo enviado»).
  - **Calco**: the sheet lies over the page (the focused page of a spread), scaled like the page (same size in points,
    so it matches 1:1 for PDF), with the paper drawn at an adjustable opacity («Opacidad» 10–90 %, default 62 %; ink is
    always opaque), a dashed accent border and a header chip «Calco · p. 847» with the opacity slider, «Panel» and
    «Ocultar calco». While the calco is visible the book does not move under the pencil: Mano (and the finger) move and
    zoom the sheet over the page; the pencil writes with the sheet's tool; ←/→ and the scrubber still turn pages (the
    sheet stays, its reference does not change).
- **Sheet tools** (LibretaCore ink, Libreta's look): Bolígrafo (ballpoint), Lápiz (pencil), Resaltador (highlighter),
  Goma (stroke and precise), Lazo (strokes and text boxes: move, scale, Color, Copiar, Duplicar, Eliminar), Texto
  (plain text boxes, fonts Sistema / Serif / Manuscrita (Caveat), no formulas: `$` is literal). Colors: Libreta's
  palette. Papers: «Rayado», «Cuadriculado», «Liso» (per sheet, from the «⋯» menu; changing paper never moves
  content). No PDFs, images, formulas, shapes or handwriting-to-text. Undo/redo through LibretaCore's operation log.
  Pencil/S Pen behaviour as in Libreta (palm rejection, double tap / squeeze, S Pen button erase).
- **Reference**: «Nueva hoja» (and «+ Hoja en p. 132») always uses the **current page**: in a spread, the page the
  user last touched or drew on (default the left one); EPUB: the current chapter. The chip «p. 132 · ir» at the
  sheet's top-left (EPUB «Cap. 7 · ir», none without reference) jumps the reader to `ref_json`.
- **All notes**: the «Notas» tab lists the book's sheets in page order (`position`) with thumbnail, label, date and a
  «Enviada» / «Cambiada desde el envío» badge; per sheet: abrir, «Enviar a Libreta», «Borrar» (confirmation, undo
  banner).
- The ficha shows the counts (sheets, highlights, sticky notes, bookmarks).

## Libreta integration

Three actions (RFC table). All of them build a file with the core and hand it to Libreta with the platform's
mechanism; no shared folders, no network.

| Action | Where | What reaches Libreta |
| --- | --- | --- |
| «Abrir en Libreta» | Ficha (PDF only) | The whole PDF, as Libreta imports any PDF: a new notebook. Lecturas hands a clone/copy named «<Título>.pdf» from `tmp/outbox/` (Libreta names it by its PDF rules: the PDF's `/Title` unless junk, else the file name). Not linked to the notes notebook. Books over Libreta's PDF limits (2000 pages, 500 MB) show «Libreta abre PDFs de hasta 2000 páginas y 500 MB» instead. |
| «Enviar página actual» | Reader top bar | A `.libreta` with one page: PDF → a one-page PDF of the current page (Apple: drawn into a CoreGraphics PDF context, vector; Android: LibretaCore Kotlin `PdfComposer` layer) as a `pdf` background on a white page of the same size; EPUB → a PNG of the visible screen page (2×, longest side ≤ 4096 px) as an `image` background on a page of the view's size in points. Item key `page:<send id>` (every send adds a page). |
| «Enviar notas» | Notas tab, panel footer, each sheet's menu | A `.libreta` with the chosen sheets (or, for «Enviar notas a Libreta», the new or changed ones; nothing new → «No hay hojas nuevas desde el último envío» with «Enviar todas de nuevo»), in page order, as editable Libreta pages (ink and text), each with its reference. Item key `sheet:<sheet id>:<first 16 hex of the content hash>`; a forced re-send of an unchanged sheet appends `:<send id>`. |

- **Package** (`LibretaPackage` in the core, written through LibretaCore's `exportPages`, canonical, byte-identical in
  Swift and Kotlin for the same library state; pinned by `conformance/libreta/*.libreta`): `format "libreta"`,
  version 1; `notebook {id: deterministic from the book (Libreta id alphabet over sha256("lecturas-notebook:" +
  book sha256)), title "Notas — <Título>" (sanitized like Libreta titles, ≤ 200 scalars), cover classic (the palette
  color mapped: verde/oliva → classic-green, azul/marino → classic-blue, terracota/granate → classic-red, ocre →
  classic-mustard, grafito/topo → classic-gray, ciruela → classic-pink), defaultPaper = the first page's paper}`;
  pages and elements with their notes-store ids and timestamps; plus the top-level **`append`** object of Libreta's
  SPEC: `notebookKey "lecturas-book:<book sha256>"` (stable for the book's file on every device and across re-imports),
  `title`, `source "Lecturas"`, `items [{pageId, key}]` in page order. Every page carries its **reference** as a plain
  text element at (12, 6), 300 × 16 pt, size 9, color `#6B6863FF`: «<Título> · p. 47» (EPUB «<Título> · <capítulo>»;
  without reference only the title). Only sheets travel: highlights, marker strokes, sticky notes and bookmarks never
  do (RFC).
- **Delivery**:
  - **Mac**: the package goes to `tmp/outbox/«Notas — <Título>».libreta` and is opened with Libreta:
    `NSWorkspace.urlForApplication(withBundleIdentifier: "dev.libreta.Libreta")` then `open([file],
    withApplicationAt:)` (channel `open-with`).
  - **iPad**: `UIDocumentInteractionController` with UTI `dev.libreta.notebook`, `presentOpenInMenu` (only apps that
    open the type; the user picks Libreta) — channel `share`; `false` (no app can open it) → the missing-Libreta sheet.
  - **Android**: explicit `Intent(ACTION_VIEW)` with `setPackage("dev.libreta.app")`, data = a `FileProvider` URI of
    `cache/outbox/…libreta`, type `application/vnd.libreta+json`, `FLAG_GRANT_READ_URI_PERMISSION` (channel `intent`);
    `resolveActivity` null → the missing-Libreta dialog.
  - A send is recorded (`sends`, `sheet_sends`) when the hand-off succeeds (Mac: `open` returned without error; iPad:
    `didEndSendingToApplication`; Android: `startActivity` did not throw). Re-deliveries are harmless: Libreta skips
    item keys it already has.
- **Libreta missing** (or a version without the receive change, which then imports the package as a new notebook
  «Notas — <Título>»): the send buttons stay enabled; using them shows «Para enviar a Libreta necesitás tener Libreta
  instalada.» with «Guardar paquete .libreta…» (save panel / document picker / «Guardar en Archivos»; recorded as
  channel `file`), «Exportar PDF…» (the sheets drawn as PDF by LibretaCore's exporter on Apple, the Android painter on
  Android; for «Enviar página actual», the single page) and «Cancelar».
- What Libreta does with the package: Libreta SPEC «Receiving notes from Lecturas (added 2026-12-11)»: find or create
  the notebook by `notebookKey` (recreate if trashed or deleted), append the pages at the end, never replace, skip
  item keys already received.

## Annotated PDF export

«Exportar → PDF con anotaciones» (PDF books; `lecturas export --annotated`): a copy of the book with the annotations
embedded as **standard PDF annotations in an incremental update** (core `AnnotatedPDF.write`, both cores, byte-identical
output pinned by `conformance/pdf/annotated-*.pdf`): the original bytes unchanged, followed by new objects, the pages'
new `/Annots` arrays and a cross-reference section of the same kind as the file's last one (table, or an uncompressed
xref stream) with `/Prev`. Mapping: text highlights → `/Highlight` (`/QuadPoints` from the anchor's quads converted back to PDF user
space, `/C` the color, `/CA 0.45`, `/Contents` the note, `/T (Lecturas)`); rectangle highlights → `/Square` with fill;
marker strokes → `/Ink` (`/InkList` = the stroke's points, `/BS` width) with an appearance stream drawn from
LibretaCore's outline (so it looks as in Lecturas); sticky notes → `/Text` (`/Name /Comment`, `/C` the icon color,
`/Contents` the text, «(nota manuscrita)» when it only has ink) at the icon's place, plus, for ink notes, a `/Stamp`
whose appearance is the ink; bookmarks → an outline is **not** modified. PDFs with `/Encrypt` cannot take an
unencrypted incremental update: the copy is drawn page by page instead (Apple: CoreGraphics PDF context, page as
vectors + annotations as vectors; Android: `PdfComposer` + an overlay layer), not byte-pinned. File name «<nombre del
libro> (anotado).pdf». The original in `books/` is never modified.

## `.lecturas` interchange

A zip (classic, no zip64; every entry **stored**, no compression; DOS time 1980-01-01 00:00; no extra fields; UTF-8
names flag set), entries in this order:

| Entry | Content |
| --- | --- |
| `mimetype` | `application/vnd.lecturas+zip` |
| `lecturas.json` | manifest, canonical JSON (below) |
| `book/<file name>` | the book's bytes |
| `cover.jpg` | only when `cover_json.source` is not null: `covers/<id>.jpg` |
| `notes.libreta` | only when the book has sheets: its notebook as `.libreta` (LibretaCore `exportNotebook`, no `append`) |

`lecturas.json`: `{"format":"lecturas","version":1,"book":{id, sha256, format, fileName, originalName, title, author,
year, publisher, isbn, language, category:{name, builtin}, tags:[names in book order], pageCount, chapterCount,
tocCount, cover:{mode, source, page, color, showAuthor}, coverColor, coverSha256?, addedAt, updatedAt, openedAt},
"progress":{locator, fraction, page, chapter, updatedAt}|null, "bookmarks":[{id, locator, position, name, createdAt,
updatedAt}], "highlights":[{id, anchor, position, color, text, note, createdAt, updatedAt}], "markerStrokes":[{id,
anchor, position, style, stroke (base64 LBS1), createdAt, updatedAt}], "stickyNotes":[{id, anchor, position, color,
text, strokes:[{z, style, stroke}], createdAt, updatedAt}], "sheets":[{pageId, ref, refLabel, position, createdAt}],
"notesSha256":hex|null}` — arrays sorted by (position, createdAt, id). Text index rows and sends are not exported
(rebuilt / per device).

- **Determinism**: the same library state exports byte-identical files on Mac, iPad and Android (conformance:
  `archives/basic.lecturas` imported with ids preserved and exported again, both cores).
- **Import** (`lecturas import`, the apps' document opening): the whole archive is validated first (zip rules of
  «Security», strict JSON, version ≤ 1, sha256 of the book, the cover and `notes.libreta`, every annotation and stroke
  validated like stored rows, caps: 100 000 annotations, 200 000 strokes, 2 GiB book), then written in one transaction
  (+ the files): new book (its id kept unless taken), category by builtin slug, else by name key (created when missing),
  tags by key (created when missing), file named by the naming rules, notes through LibretaCore's import (ids kept
  when free). Text indexing is queued. If a book with the same sha256 exists: `conflict` «Ya está: <título>» with hint
  «Usá --merge para sumar sus anotaciones y notas» (app: «Ya tenés este libro. ¿Sumar sus anotaciones y notas?»);
  `--merge` adds the annotations and sheets whose ids the library does not have, leaving metadata untouched.

## CLI

`lecturas` (macOS only, swift-argument-parser), on the app's library (`--home <dir>`, else `$LECTURAS_HOME`, else
`~/Library/Application Support/Lecturas`). Every command accepts `--json`: one canonical JSON document on stdout;
errors `{"error":{code, message, hint?}}` on stderr. Exit statuses (Libreta's): 0 ok, 1 database, 2 usage, 3 not
found, 4 invalid, 5 io, 6 conflict; plus **7 partial** (`add`/`import` of several files where at least one failed or
was rejected); 130 on SIGINT (the batch is cancelled cleanly). No network, no MCP, no AI.

**`<libro>`** resolution (core `BookRef.resolve`, pinned by `scenarios/cli_refs.json`): an exact id; else a unique id
prefix of ≥ 4 characters; else text matched with the tag key rules against titles: exact title key equal → that book
if unique; else titles containing the text; else «title + author» containing it. Zero → `not_found` «No hay ningún
libro que coincida con «x»»; several → `invalid` ««x» coincide con n libros» with up to 5 «id · título» in the hint.

| Command | Flags | `--json` output |
| --- | --- | --- |
| `add <archivos o carpetas>…` | `--category <nombre>`, `--tag <t>` (repeatable), `--index now\|later` (default now: text indexed before exiting) | `{"results":[{"path","status":"added\|skipped\|rejected\|failed","book"?:Book,"duplicateOf"?:{"id","title"},"error"?:{code,message}}],"added","skipped","rejected","failed"}` |
| `list` | `--category` (repeatable), `--tag` (repeatable, AND), `--length corto\|medio\|largo` (repeatable), `--sort titulo\|autor\|anio\|agregado\|leido\|paginas`, `--reverse`, `--limit N` | `{"books":[Book]}` |
| `show <libro>` | | `{"book":Book,"progress","bookmarks":[…],"highlights":[…],"markerStrokes":n,"stickyNotes":[…],"sheets":[{"pageId","ref","refLabel","position","elements","sent":"never\|sent\|changed"}],"toc":n}` |
| `search <texto>` | `--limit N` (text hits, default 200), `--book <libro>`, filters as `list` | `{"metadata":[{"book":Book,"fields":["title",…]}],"text":[{"bookId","title","unit","page"?,"chapter"?,"text","matches":[[from,to]]}],"textPages":n,"textBooks":n}` |
| `edit <libro>` | `--title`, `--author`, `--year` (number or `""`), `--publisher`, `--isbn`, `--language`, `--category`, `--add-tag` / `--remove-tag` (repeatable) | `{"book":Book,"renamedFrom"?:name}` |
| `cover <libro>` | `--generated [--color <id>] [--author\|--no-author]`, `--book`, `--from-page N`, `--image <archivo>`, `--layout` (print the generated layout), `--png <out> [--width px]` | `{"book":Book,"layout"?:CoverLayout}` |
| `category list\|create <n>\|rename <n> <nuevo>\|delete <n>` | `delete --yes` | `{"categories":[{"id","name","builtin","books"}]}` / the changed one |
| `tag list\|create <t>\|rename <t> <nuevo>\|delete <t>` | `rename --merge`, `delete --yes` | `{"tags":[{"id","name","books"}]}` / the changed one |
| `export <libro>` | `-o <archivo>`; default `.lecturas`; `--annotated` (PDF); `--notes [--all] [--no-record]` (`.libreta`, new or changed sheets unless `--all`; records a send, channel `cli`, unless `--no-record`); `--page N` (one-page `.libreta`, like «Enviar página actual») | `{"path","format","bytes","sha256","items"?:n}` |
| `import <archivo.lecturas>…` | `--merge` | `{"results":[{"path","status":"imported\|merged\|conflict\|failed","book"?:Book}]}` |
| `remove <libro>` | `--yes` (without it: a TTY asks «¿Eliminar «Título» y sus anotaciones? [s/N]»; no TTY → usage error) | `{"removed":{"id","title"}}` |
| `check` | `--deep` (re-hash every file) | `{"ok":bool,"problems":[{"kind","message","bookId"?}]}` (exit 1 when not ok) |
| `version` | | `{"version":"0.1.0","schema":n,"exchange":1,"libretaCore":"<LibretaVersion.current>"}` |

`Book` = `{"id","title","author","year","publisher","isbn","language","format","category":{"id","name","builtin"},
"tags":[…],"pages","chapters","length":"corto|medio|largo","fileName","originalName","sha256","bytes","addedAt",
"updatedAt","openedAt","progress":{"fraction","page","chapter"}|null,"cover":{…},"coverColor","text":"pending|indexing|
done|none|failed"}`. Keys sorted, timestamps in ms. Human output (without `--json`): aligned Spanish text.

Additions for tests and scripts (like Libreta's `new`): `lecturas annotate <libro> highlight --page N (--text
"frase" | --rect x,y,w,h) [--color]`, `bookmark --page N [--name]`, `sticky --page N --at x,y [--text] [--color]`,
`marker --page N --random N [--seed]`, `sheet --page N [--paper rayado|cuadriculado|liso] [--text "…"] [--random N]`,
`progress --page N | --locator <json>`; and `lecturas index <libro>` (run pending indexing). Each prints the created
row(s) with `--json`. EPUB variants take `--spine S --offset N` instead of `--page`.

## seed-wst (development data)

The user's wst mirror (`~/wst-mirror/library`, 291 documents, 2 EPUB, 7.9 GB, `wst.db` table `documents`) is used to
look at the UI and measure at real size. It is **read-only**: nothing ever writes, renames, moves or deletes there,
and nothing from it enters the repository or an app bundle.

- `make seed-wst [WST_LIBRARY=~/wst-mirror/library] [SEED_HOME=<dir>] [SEED_COUNT=<n>]` runs `scripts/seed-wst.py`
  (stdlib only): creates `SEED_HOME` (default `mktemp -d /private/tmp/lecturas-seed-wst.XXXXXX`; refused if it is
  inside `~/wst*`, inside `WST_LIBRARY` or is the real Application Support folder), opens `wst.db` with
  `file:…?mode=ro&immutable=1` (or copies it into `SEED_HOME` first), and for each document in id order runs the CLI
  with `--home SEED_HOME --json`: `lecturas add <WST_LIBRARY>/<file_path> --category <mapped> --tag …` (the CLI only
  reads the source; on APFS `copyfile(COPYFILE_CLONE)` makes the copy a clone: no extra space), then `lecturas edit`
  with title, author, year, publisher, ISBN and language exactly as in wst, then, when
  `<WST_LIBRARY>/.covers/<id>.jpg` exists, `lecturas cover <id> --image <that file>` (the wst cover replaces the first
  page's). It prints the library path and how to open it (`open -n --env LECTURAS_HOME=<dir> <Lecturas.app>`).
- Mapping: `doc_type` book → «Libros», paper → «Papers», guide-theory → «Guías teóricas», guide-practice → «Guías
  prácticas»; tags = `topics` (JSON array), then `subject`, then `tags` (JSON array), deduplicated by tag key (first
  spelling wins); title, author, year, publisher, isbn, language as stored.
- Safety check: before and after, the script records (relative path, size, mtime) of every file under `WST_LIBRARY`
  and fails loudly if anything changed. The script's own test (`scripts/tests/seed-wst-test.sh`, part of `make-check`)
  runs it against a synthetic fake wst library built in a temp dir, never the real one.
- `make seed-wst-ipad` / `make seed-wst-android` build a subset library on the Mac the same way (`SEED_COUNT`, default
  60: stratified by `doc_type` in id order — every category, at least 3 each when available — plus both EPUBs) and load
  it into the test app: iPad = the simulator 'iPad Pro 11-inch (M5)' (`xcrun simctl get_app_container … data`, the app
  installed and not running, the library copied into its Application Support/Lecturas); Android = the AVD
  `lecturas_e2e` on port 5586 inside the emulator lock (`adb push` to `/data/local/tmp`, then `run-as dev.lecturas.app`
  copies into `filesDir/lecturas`; debug build). Never on physical devices (the user's iPad and S26 only when he asks).

## Security

Every parser is bounded; hostile input fails with a Spanish error, never a crash, hang or write outside
`LECTURAS_HOME`. Pinned by a hostile corpus (`conformance/hostile/`, generated by `scripts/corpus/make-hostile.py`,
committed) run by both cores.

- **Files**: PDF ≤ 2 GiB and ≤ 10 000 pages; EPUB ≤ 1 GiB; `.lecturas` ≤ 4 GiB − 1; cover images ≤ 50 MB and ≤ 100
  Mpx (decoded downsampled); a book whose copy would leave < 1 GiB free is refused («No hay espacio suficiente»).
- **PDF**: LibretaCore's hostile-PDF budget (decompression worst case, CMap caps, operator caps, render budget,
  malformed-file policy) with Lecturas' limits; outline ≤ 10 000 entries / depth 16 / cycles cut; XMP ≤ 4 MiB; per-page
  extraction 2 s, per document 10 min (background, cancellable).
- **Zip** (EPUB, `.lecturas`): ≤ 10 000 entries; central directory ≤ 16 MiB; entry uncompressed ≤ 256 MiB (the
  `.lecturas` book entry: ≤ 2 GiB, stored); total uncompressed ≤ 2 GiB; deflate ratio ≤ 100:1 per entry (counted while
  inflating, so lying headers are caught); only stored and deflate; encrypted entries, multi-disk archives and
  duplicate names (NFC, case-insensitive) refused; CRC-32 checked; names: UTF-8, no NUL, no absolute paths, no drive
  letters, no `\`, no `..` segment after normalization, ≤ 1024 bytes. Names inside archives are never used as file
  system paths: Lecturas names every file it writes.
- **XML** (container, OPF, nav, NCX, XHTML, SVG, XMP): no DTD processing (a DOCTYPE is skipped; an internal subset is
  refused), only the 5 XML entities, numeric references and the HTML5 named entity table, no external entities, depth ≤
  256, ≤ 256 attributes per element, ≤ 16 MiB per document, ≤ 2 000 000 nodes per document, linear-time parsing.
- **EPUB sandbox**: see «EPUB» (no scripts from the book, no network loads, private scheme, sanitized documents).
- **`.lecturas`**: strict JSON (LibretaCore parser), caps above, every hash verified before anything is written.
- **Deadlines**: per-file import (metadata, cover) 120 s; a stuck step fails that file («Falló · el archivo tardó
  demasiado») and the batch goes on.

## Performance budgets

Measured by `make e2e-perf` (core + CLI, synthetic library: 500 books, 20–1400 pages, one 1000-page PDF, 2 EPUBs),
`make perf-ui` (macOS, Release), `make e2e-ipad` (simulator, Debug, budgets checked) and `make perf-android`
(informational, host GPU).

| What | Budget |
| --- | --- |
| Focus carousel with 500 books, continuous navigation | 60 fps: p95 frame ≤ 16.7 ms, ≤ 1 % frames > 33 ms (Mac, iPad); Android smooth: p95 ≤ 25 ms on the host-GPU emulator (informational) |
| Library open (500 books) to the first frame of Focus | < 700 ms (Mac, iPad) |
| Filter / sort change (500 books) | < 50 ms (core), next frame in the UI |
| Search, metadata + first 50 text hits with snippets, 500 books (~150 000 indexed pages) | < 200 ms (core, Mac Release); < 400 ms Android JVM |
| First page of a 1000-page PDF drawn after tapping «Leer» | < 1 s (Mac, iPad simulator; Android informational) |
| Page turn to a pre-rendered page | next frame; to any page via the scrubber < 300 ms |
| Import: copy + metadata + cover (excluding text indexing), 5 MB PDFs | ≥ 10 files/s (Mac Release CLI) |
| Text indexing | ≥ 150 pages/s (Mac Release), ≥ 30 pages/s (Android emulator, informational) |
| Creating a highlight / stroke / note (commit) | < 50 ms |

## Accessibility

Spanish labels on every control (icons included) and hints in the third person («Abre la ficha»); VoiceOver /
TalkBack: the carousel is one adjustable element (swipe up/down or ↑/↓ changes the focused book) whose label is
«Título, de Autor, Libro de texto, 412 páginas, leído 32 %»; covers have their title as label; chips announce selected
state; the reader page exposes «Página 132 de 412» and its text (PDF: the core's page text; EPUB: the web view's own
accessibility tree); highlights, sticky icons and bookmarks are focusable elements with their text. Dynamic Type /
font scale for all chrome (book text follows the reader's own size setting); Reduce Motion (no 3D, cross-fades);
Increase Contrast (borders darkened, chip text at full contrast); 44 pt (Apple) / 48 dp (Android) targets; full keyboard
navigation on Mac and iPad keyboards (Tab through bars, arrows in carousel/grid/lists, Esc closes panels); colors are
never the only cue (highlight colors and sticky colors also have names). Tests audit that every interactive element has
a non-empty Spanish label (Apple: `XCUIApplication` accessibility audit; Android: an Espresso/Compose semantics
walker).

## Acceptance criteria

Every criterion has automated tests on the platforms listed (RFC: all three unless it says otherwise); tests use a
temporary `LECTURAS_HOME` (and `LIBRETA_HOME`), the synthetic corpus and the public-domain books generated by
`scripts/corpus/` (never wst files). «Core» = both cores via the conformance corpus or their unit tests.

| CA | Criterion | How it is tested | Platforms |
| --- | --- | --- | --- |
| CA1 | Loading 50 synthetic PDFs and 10 EPUBs: originals intact (same sha256 and mtime), duplicates omitted («Ya está: …»), every book has title, author, pages/chapters and cover taken from the file (Info/XMP/OPF or the file name), named «Autor - Título (Año).ext». | `scenarios/import.json` (core); `LecturasCLITests.testCA1Load`; app logic tests importing the same corpus through the app's importer; Android instrumented `ImportTest` (corpus as androidTest assets) | Core, Mac, iPad, Android |
| CA2 | Focus keeps 60 fps with 500 books; filters by category, tag and length give the expected books. | `scenarios/filters.json` (core); `perf-ui` FocusPerf (Mac, budget enforced), `e2e-ipad` FocusPerf (budget enforced); UI tests tapping chips and checking the shown titles; Android `FilterTest` + `perf-android` (informational) | Core, Mac, iPad, Android |
| CA3 | Searching a phrase that only appears on page 312 of one book returns that book with page 312 first among text hits, and tapping it opens the reader on page 312 with the phrase highlighted. | `scenarios/search.json`; CLI test; UI tests (Mac, iPad) and Android instrumented test with the 400-page corpus book | Core, Mac, iPad, Android |
| CA4 | With Mano, a pencil, finger or mouse drag turns the page and creates nothing. | UI tests (Mac mouse drag; iPad finger + synthesized pencil-type touches via the app's test hook); Android injected `TOOL_TYPE_STYLUS`, `FINGER`, `MOUSE` drags; row counts unchanged | Mac, iPad, Android |
| CA5 | Highlight text, draw with the marker, add a sticky note (text and ink) and a bookmark; quit and relaunch: everything is where it was. | UI tests with relaunch (rows and drawn positions compared through the core's geometry); Android instrumented test with activity recreation and process restart | Mac, iPad, Android |
| CA6 | The TOC of a PDF with a three-level outline is shown complete and each entry jumps to its page; the current section is marked. | `pdf/outline.json` (core); UI tests on the corpus «Física de prueba» (3 levels, 40 entries) | Core, Mac, iPad, Android |
| CA7 | A sheet created on page 47 carries «p. 47» and its chip returns to page 47; in an EPUB it carries the chapter; an EPUB without TOC gives no reference. | `scenarios/sheets.json`; UI tests (Mac, iPad); Android instrumented | Core, Mac, iPad, Android |
| CA8 | Sending notes to Libreta twice creates one notebook and then only adds the new sheets. | `scenarios/sends.json` + `conformance/libreta/*.libreta` bytes (core); `make e2e-libreta`: Lecturas CLI `export --notes` twice → Libreta CLI `import` (temporary `LIBRETA_HOME`) → one notebook, pages added only the second time for the new sheet; Mac logic test with a fake launcher + one UI test with a Debug Libreta.app launched as a new instance with a temporary `LIBRETA_HOME` (skipped with a reason if Libreta is already running); Android on `lecturas_e2e` with Libreta's debug APK installed (explicit intent) | Core, Mac, iPad (logic), Android |
| CA9 | Offline flows open no network connection. Provisioned Apple Debug and Android beta builds may contact api.mochila.page for explicitly confirmed semantic analysis or synthetic integration tests. | Apple: CLI, app logic tests and UI runs with `scripts/netguard` (a dylib interposing `socket`/`connect`/`getaddrinfo`, aborting on any non-`AF_UNIX` use) + a canary TCP listener on 127.0.0.1 referenced by hostile fixtures (remote images, CSS `@import`, fonts, iframes, links, XMP URLs) that must receive zero connections; static checks: no network entitlements / ATS keys. Android: `aapt dump permissions` has no INTERNET; `NoNetworkTest` opens the hostile EPUB and PDF with the canary listener on the host (10.0.2.2) | Mac, iPad, Android |
| CA10 | A `.lecturas` exported on Mac imports on Android with the book, its highlights and notes (and back). | `archives/basic.lecturas` byte round trip in both cores; Kotlin `CrossPlatformTest` with the Swift CLI; `make e2e-android`: CLI fixture → instrumented import → export → CLI compares | Core, Mac, Android (+ iPad logic round trip) |
| CA11 | A notes PDF without cover shows the generated cover with the same color and text layout on Mac, iPad and Android; switching to «Del libro» (a book with a cover) and back works. | `covers/*.json` (core layout identical); screenshot tests of the drawn cover compared to the core's layout (title line boxes within 1 pt at 400 px wide) on each platform; UI tests for the override | Core, Mac, iPad, Android |
| CA12 | Each CLI command does what its app action does, on the same library, and its `--json` output is stable. | `LecturasCLITests` golden JSON per command (ids/timestamps normalized as in conformance); parity tests: an app logic test performs an action, the CLI reads it, and vice versa | Mac |
| CA13 | Manual on Carlos's iPad and S26: read a chapter with the Pencil and the S Pen using Mano, highlight and take a note. | Manual checklist in docs/APP_NOTES.md / ANDROID_NOTES.md, done only when he asks | iPad, Android (manual) |
| CA14 | «Abrir en Libreta», «Enviar página actual» and «Enviar notas» deliver the specified package to Libreta; without Libreta they explain it and offer «Guardar paquete .libreta…» and «Exportar PDF…». | Logic tests with fake launchers (Mac, iPad); Android instrumented with and without Libreta's APK on the emulator; `e2e-libreta` for the page package | Mac, iPad, Android |
| CA15 | Hostile files (zip bombs, traversal names, XXE / billion laughs, deep XML, malformed and huge PDFs, giant XMP, script-laden EPUBs) are refused or neutralized within their budgets, with no crash and no file written outside `LECTURAS_HOME`. | `conformance/hostile/` (core, both); app tests opening the script EPUB (no script runs: a canary element stays unchanged) | Core, Mac, iPad, Android |
| CA16 | Budgets: first page of a 1000-page PDF < 1 s; search < 200 ms on 500 books; import ≥ 10 files/s. | `make e2e-perf` (core/CLI, enforced); `perf-ui` and `e2e-ipad` for first page (enforced); Android informational | Mac, iPad, Android (info) |
| CA17 | «PDF con anotaciones» keeps the original bytes as a prefix and adds Highlight / Ink / Text annotations at the right places; PDFKit and Poppler read it and its text is unchanged. | `pdf/annotated.json` (core bytes); CLI test with `pdftotext` when installed; PDFKit reading in Mac tests | Core, Mac, Android |
| CA18 | Tags are stored as typed and matched case- and accent-insensitively («Juegos de rol» = «juegos de ROL» = «Juegos de Rol»; «Año» ≠ «Ano»); merge on rename. | `pure/tags.json`, `scenarios/tags.json`; ficha UI test (autocomplete reuses the existing tag) | Core, Mac, iPad, Android |
| CA19 | Editing title/author/year renames the stored file by the rule, with « (1)» on collisions; the original is untouched. | `scenarios/naming.json`; CLI test | Core, Mac |
| CA20 | Pencil double tap / squeeze and the S Pen button return to the previous tool; holding Space gives Mano while held (Mac, iPad keyboards). | iPad logic tests (`UIPencilInteraction` delegate driven with each preferred action); Mac/iPad UI key events; Android injected stylus button events | Mac, iPad, Android |
| CA21 | A book can be opened while its text is being indexed; a scanned PDF is marked «Sin texto» and found only by metadata. | `scenarios/indexing.json`; app tests opening during indexing | Core, Mac, iPad, Android |
| CA22 | A batch of many files shows each file's status (cargado, omitido, rechazado, falló) and can be cancelled without leaving half-copied books. | Core cancellation tests (cancel at every step), UI test of the list, `scripts/durability.sh` (kill -9 during `lecturas add` and annotation writes: `integrity_check` ok, no listed book without its file, no file without its row after maintenance) | Core, Mac, iPad, Android |
| CA23 | Accessibility: every control has a Spanish label; carousel adjustable; Reduce Motion and large text layouts work. | Accessibility audits (Apple), semantics walker (Android), UI tests at the largest text size | Mac, iPad, Android |
| CA24 | `make seed-wst` builds a library from a wst-shaped folder through the CLI with the mapping above and changes nothing in the source. | `scripts/tests/seed-wst-test.sh` on a synthetic fake wst (never the real one) | Mac |

## Tests and Make targets

Same names and shape as Libreta (`Makefile` + `mk/apple.mk`, `mk/ipad.mk`, `mk/android.mk`; `make help` prints the
documented lines). Every target uses temporary libraries (`LECTURAS_HOME=$(mktemp -d)`, `LIBRETA_HOME=$(mktemp -d)`);
the user's libraries are never opened.

| Target | What |
| --- | --- |
| `build` | `swift build` (core + CLI; builds LibretaCore from `../libreta`) |
| `test` | `swift test` (core unit tests, CLI tests, Swift conformance runner) |
| `conformance` | `conformance-swift` then `conformance-kotlin` (Kotlin runner + cross-checks with the Swift CLI via `LECTURAS_CLI`) |
| `corpus` | generate the synthetic test corpus (`scripts/corpus/`: 50 PDFs, 10 EPUBs, public-domain books, the 1000-page PDF, the hostile set) into `.build/corpus` (deterministic) |
| `e2e-durability` | `scripts/durability.sh`: kill -9 during `add` and annotation writes |
| `e2e-perf` | `scripts/perf.sh`: the 500-book library, budgets of «Performance» enforced for the core/CLI |
| `e2e-libreta` | cross-app: Lecturas CLI packages → Libreta CLI (`../libreta`, built) import; CA8, CA14 |
| `e2e-noui` | `test` + `conformance` + `e2e-durability` + `e2e-perf` + `e2e-libreta` + the network guard run (safe while you work) |
| `e2e` | `make-check` + `e2e-noui` + `app-test` + `e2e-ipad` + `e2e-android` (everything but the macOS GUI-taking targets) |
| `make-check` | self-check of the Makefiles and scripts (help, every target dry-runs, scripts executable and `bash -n`, script self-tests including `seed-wst-test.sh` and the emulator-lock test); builds nothing |
| `install` | `lecturas` CLI to `~/.local/bin`, Lecturas.app (Release) to `~/Applications` |
| `app` / `app-test` / `ui-build` | macOS app build / logic tests (`LecturasTests`, no UI) / build-for-testing of the XCUITests |
| `e2e-ui` | macOS XCUITests (takes the mouse and keyboard; GUI lock; developer tools check; watchdog deadlines; at most 3 full runs per agent) |
| `perf-ui` | Release build: Focus frame times, first-page open, page turns (budgets enforced for Focus and first page; GUI lock) |
| `ipad` / `e2e-ipad` | build LecturasPad for the simulator 'iPad Pro 11-inch (M5)' / logic tests then UI tests (UI phase in the GUI lock, deadlines as Libreta's) with the CA10 round trip through the Mac CLI |
| `android` / `e2e-android` | debug APK + JVM tests / instrumented tests on the headless AVD `lecturas_e2e` (port 5586, `adb -s emulator-5586`) inside `/private/tmp/lecturas-android.lock` (copies of Libreta's `emulator-lock.sh` + `with-emulator.sh`), CLI fixture and `.lecturas` round trip; the emulator is shut down on exit |
| `android-core`, `conformance-kotlin`, `e2e-android-only`, `perf-android` | as Libreta's |
| `seed-wst`, `seed-wst-ipad`, `seed-wst-android` | development data (see «seed-wst»); never part of `e2e` |
| `clean` | build products and `e2e-artifacts/` |

- GUI-taking runs (`e2e-ui`, `perf-ui`, the iPad UI phase) wait for and hold `/private/tmp/lienzo-ui.lock` (`until mkdir
  …; do sleep 15; done`, always released via `trap`), refuse to start when `DevToolsSecurity -status` is disabled, and
  run under `xcodebuild-watchdog.sh` deadlines (copied from Libreta). The AVD `lecturas_e2e` is created by
  `android/app/scripts/create-avd.sh` with `avdmanager` from the same system image as `libreta_e2e` when missing.
- Conformance layout (`conformance/README.md`): `schema.json`; `pure/*.json` (`tag.*`, `author.*`, `filename.*`,
  `isbn.*`, `length.bucket`, `cover.colorIndex`, `cover.looksLikeCover`, `tint.background`, `format.*`,
  `locator.*`, `sticky.iconCenter`, `search.ftsQuery`); `scenarios/*.json` (import, naming, tags, categories, filters,
  search, indexing, annotations, sheets, sends, exchange, cli_refs; manual clock as Libreta's); `covers/`; `pdf/`
  (facts, outline, positioned text use, annotated); `epub/` (container/OPF/nav parsing, sanitize, text map,
  progression); `hostile/`; `archives/*.lecturas`; `libreta/*.libreta`; `files/` (committed small inputs). Expected
  files are recorded from the Swift core and reviewed; never re-recorded to make Kotlin pass.
- Licenses: MIT (Lecturas); `THIRD_PARTY_NOTICES.md` lists Inter, STIX Two Text, Caveat (OFL-1.1), swift-argument-parser
  (Apache-2.0), AndroidX/Compose (Apache-2.0), LibretaCore (MIT, same author), and the public-domain texts used in the
  corpus. README in Spanish (what it is, build/install per platform, CLI, license).

## Out of scope (stage 1)

AI of any kind (generated metadata, summaries, detected topics, semantic search, web enrichment); network (Open
Library / Google Books covers, server mode, cloud backup, update checks); sync between devices (only `.lecturas`
export/import); OCR; DjVu, MOBI, CBZ, DRM-protected EPUBs; importing from wst (only the development `seed-wst`); PDF
page labels (page numbers are the physical 1-based index); editing or saving into the original PDF/EPUB (the annotated
export is a copy); PDF form filling; printing; text-to-speech; audio/video in EPUBs (shown inert); iPhone and Android
phones as primary targets (the apps run; layouts are verified on iPad, Mac and a large phone / tablet); a CLI on iPad
or Android; sending highlights, marker strokes, sticky notes or bookmarks to Libreta; Libreta → Lecturas.

## Implementation decisions

Decisions taken where the sections above leave room are added here by the implementers, dated, with the reason, and
pinned in `conformance/` when both cores implement them. Approved parts above are amended only here.

### Spec review round 1 (2026-12-11)

Taken by the spec reviewers before any code, with the RFC and the approved mockups as authority. **Where a decision
below disagrees with a section above, the decision wins**; the sections above are kept as approved. Index of what is
amended:

| Section | Amended by |
| --- | --- |
| Architecture (Libreta additions, Mac sandbox, bundle ids, targetSdk) | D1–D3, D44–D46 |
| Data model | D4 (summary of every schema change), D5, D6 |
| Import pipeline | D7–D9 |
| Generated covers | D10, D11 |
| Library UI | D12–D18 |
| Reader | D19–D24a |
| EPUB | D25–D27 |
| Tools | D28–D33 |
| Notes (sheets, calco) | D34–D39 |
| Libreta integration | D40–D42 |
| Annotated PDF export | D43 |
| `.lecturas`, CLI, seed-wst | D5, D47, D48 |
| Security, performance, tests, acceptance criteria | D49–D53 |
| Out of scope | D20 (page labels are now in scope) |

#### Architecture

- **D1. Libreta additions are specified in Libreta's SPEC.** The list «Additions to Libreta's cores» above is replaced
  by Libreta SPEC «Core additions for Lecturas (added 2026-12-11)», A0–A13: A0 exposes the reused internals
  (`@_spi(Lecturas)` in Swift, `@LibretaInternalApi` opt-in in Kotlin: SQLite wrapper and migration runner, JSON
  reader, PDF open/inspect/budgets, Kotlin `PdfDocument`/`PdfObj`/`PdfLexer`/`MemoryBudget`); A1 limits; A2 the
  per-page extraction session; A3 positioned text with exact geometry rules; A4 outline; A5 links; A6 page labels; A7
  metadata; A8 page facts; A9 the Kotlin random-access `PdfSource`; A10 the object index + shared object writer; A11
  `exportPages(append:)`, `importNotebook(idPolicy: .keepWhenFree)` with id map, `appendPages(fromArchive:)`; A12
  permanent `purgePages` / `purgeNotebook`; A13 element-only operation-log sessions. Lecturas never copies Libreta code
  and never widens Libreta's API outside that list (a new need is added there first).
- **D2. Indexing and reading use the extraction session (A2).** `page_text` rows, positioned text at reading time,
  on-the-fly in-book search before indexing finishes and the ISBN scan all call `session.text(i)` /
  `session.positioned(i)`, so a page's text is the same whether indexed in one run, resumed after a relaunch, or
  extracted alone; FTS offsets and positioned-text offsets are the same numbers. Hits are still mapped to geometry
  defensively: the hit's text is matched in the positioned text at the stored offsets first, then by the nearest
  occurrence of the matched text on that page, then the page is shown without a hit box. Batching (25 units per
  transaction), resume and cancel work page by page through the session.
- **D3. Android PDF paths require A9.** Every Android PDF feature (import facts and outline count of large files,
  indexing, positioned text, outline, links, page labels, ISBN scan, «Enviar página actual», annotated export) runs
  on `PdfSource.file`; A9 lands before the Android reader, indexer and exporters, and none of them is done without it.
  The fallback «Texto no indexado: el PDF es demasiado grande para este dispositivo» is dropped (files over 2 GiB are
  refused at import anyway). Offsets are `Long` everywhere in Lecturas' Kotlin core.

#### Data model

- **D4. Schema changes** (all in the first migration; nothing has shipped):
  `files.name_key TEXT NOT NULL UNIQUE` (= `TextKey.lower(NFC(file_name))`, so names that differ only in case or
  normalization collide, as on APFS; D48); `books.page_labels_json TEXT NULL` (A6 ranges, canonical JSON; D20),
  `books.deleted_at INTEGER NULL` (D16), `books.text_owner TEXT NULL`, `books.text_heartbeat INTEGER NULL` (D9);
  `progress.finished_at INTEGER NULL` (D21); `sheets.calco_dx REAL NOT NULL DEFAULT 0`, `sheets.calco_dy REAL NOT NULL
  DEFAULT 0` (D36), `sheets.deleted_at INTEGER NULL` (D38); `text_fts` and `meta_fts` gain `prefix='2 3'` (D15); new
  `notes_fts USING fts5(book_id UNINDEXED, kind UNINDEXED, ref_id UNINDEXED, text, prefix='2 3', tokenize='unicode61
  remove_diacritics 2')` kept by the core for sticky-note text, highlight notes and sheet text boxes (D15). Every
  listing, count, search and export ignores rows with `deleted_at` set. The sticky ink canvas is 226 pt wide (D31).
- **D5. `.lecturas` manifest** (still `version` 1, nothing has shipped): `book.pageLabels` (ranges or null),
  `progress.finishedAt`, `sheets[].calcoOffset` (`[dx, dy]`); rows with `deleted_at` are never exported. Import of
  the notes uses A11 `importNotebook(idPolicy: .keepWhenFree)` and maps sheet `pageId`s through the returned id map;
  `--merge` uses A11 `appendPages(fromArchive:)` for sheets the library does not have, then inserts their `sheets` rows
  (protocol of D38). Caps: the 4 GiB − 1 total applies to `.lecturas` only; EPUBs keep total uncompressed ≤ 2 GiB.
- **D6. One text-folding function.** `TextKey.lower(s)` = Unicode default full lowercase mapping without context or
  locale, then U+03C2 ς → U+03C3 σ. It is used by tag keys, category keys, `BookRef`, file-name keys and the cover
  title key (which becomes: NFKD → remove Mn → `TextKey.lower` → whitespace runs to one space → trim). Swift's
  `lowercased()` and Kotlin's `lowercase(Locale.ROOT)` differ only on final sigma, which this fixes. Pinned:
  `pure/textkey.json` and new `covers/hash.json` cases «ΟΔΟΣ», «Σοφία ΚΑΙ ΟΔΟΣ», «İSTANBUL» (U+0130).

#### Import

- **D7. Platform work behind interfaces.** The `Importer` takes a `PageRasterizer` (`render(file, pageIndex,
  heightPx) -> JPEG bytes`) and an `ImageDecoder` (`meanColor(jpeg, 16, 24) -> sRGB`, `validate(bytes) -> size`);
  Apple uses CoreGraphics/ImageIO, Android `PdfRenderer`/`BitmapFactory`, the JVM conformance runner a deterministic
  fake (a fixed 8 × 12 image, mean color `#808080`). Conformance compares `cover_json` and `cover_color` only for
  generated covers; for book covers it checks that the cover was produced and its source, never image bytes.
- **D8. ISBN normalized the same way everywhere.** On import, edit, CLI and seed: spaces and hyphens removed, `x` →
  `X`; anything else left (letters, other punctuation) → validation error «El ISBN solo puede tener números, guiones
  y X»; a wrong checksum keeps the warning «El ISBN no parece válido» and still saves. `meta_fts.isbn` holds the
  stored form plus the hyphenated form when it is a valid ISBN-13/10 (so «968-24-5203-1» and «9682452031» both match).
- **D9. Indexing claims.** A book is claimed by `UPDATE … SET text_state='indexing', text_owner=?, text_heartbeat=now
  WHERE id=? AND (text_state='pending' OR (text_state='indexing' AND text_heartbeat < now − 60 s))` under `BEGIN
  IMMEDIATE`; the owner (`app:<launch id>` / `cli:<pid>:<start>`) refreshes the heartbeat every 10 s and on each
  25-unit commit, and checks it still owns the row before each commit. At launch (app) and at the start of `lecturas
  index` / `add`, stale claims go back to `pending`. So the app and the CLI never index the same book at once, and a
  crash never leaves a book stuck in `indexing`. Pinned: `scenarios/indexing.json` (claim, stale claim, two owners).

#### Generated covers

- **D10. Layout re-derived from the mockups.** The Ficha mockup's generated cover (170 × 240 px; padding 16 px; title
  STIX Two Text 600 19 px / 1.15; authors Inter 500 9.5 px, tracking 0.4 px, opacity .85, one name per line), the
  Focus covers (title ≈ 110–114 units, two authors one per line, four authors as «CORMEN · LEISERSON» / «RIVEST ·
  STEIN») and the Search grid covers (100 × 150 px: title 12.5 px, author 8.5 px, surnames «SEARS · ZEMANSKY») give two
  variants of `CoverLayout`, both computed in the core and pinned:
  - **`full`** (covers drawn ≥ 140 pt wide: Focus, ficha, large grid on Mac): fonts `STIXTwoText-SemiBold` (title) and
    `Inter-Medium` (author) (static files replace `STIXTwoText-Medium.ttf` / `Inter-SemiBold.ttf` in `shared/fonts/`);
    margins 100 on every side (the spine, x 0…30, lies inside the left margin), text width 800, `x` = 100. Title sizes
    tried **120, 104, 92, 80, 70, 62, 54**, line height 1.15 × size, ≤ 5 lines, first baseline 100 + A × size. Author
    block: size **58**, tracking 0.04 em after every cluster but the last, line height 72.5, alpha 0.85, ≤ 2 lines, last
    baseline at 1400 − D_Inter × 58: **one author** → the name, wrapped at spaces into ≤ 2 lines; **two** → one name
    per line; **three or more** → surnames (`AuthorList` surname rule: last word) joined « · », wrapped greedily at
    « · » boundaries (the separator is dropped at the break: «CORMEN · LEISERSON» / «RIVEST · STEIN»); lines too wide
    are ellipsized by dropping trailing clusters; when names remain after the second line it ends in « · et al.»
    (names dropped until it fits). Bottom limit of the title = first author baseline − A_Inter × 58 − 60, else 1400.
  - **`compact`** (drawn < 140 pt wide: Cuadrícula 104 pt, «Seguir leyendo» 40 pt, search rows, Android grid): same
    fonts, margins 100, title sizes **130, 115, 100, 88, 76, 66**, ≤ 4 lines; one author line, size **85**, tracking
    0.035 em: one author → surname; two or three → surnames joined « · »; four or more → first surname + « et al.»;
    ellipsized.
  - The rest of «Generated covers» stands (palette, wrapping, breaking, ellipsis, clusters). Text is **NFC-normalized
    before measuring**; clusters also join a regional-indicator pair into one cluster and an emoji with a following
    skin-tone modifier (U+1F3FB…1F3FF). Font metrics: ascender and descender from `hhea`. `covers/layout.json` pins
    both variants; `CoverLayout.json` gains `variant` and, per line, `clusters: [{text, x}]` (x of every cluster
    including tracking), so platforms draw clusters one by one at the core's positions (no platform letter-spacing).
- **D11. Ficha cover column.** The 10 swatches are laid out as 2 rows of 5 (24 pt, Spanish names as labels) under the
  «Del libro» / «Generada» segmented control, as wide as the 170 pt column.

#### Library UI

- **D12. Category display names.** Built-ins have a singular form used wherever one book's category is shown (Focus
  chip, ficha view mode, search rows «Guía práctica · 6 p.», accessibility «Título, de Autor, Libro de texto, …»):
  Libro, Novela, Libro de texto, Paper, Apunte, Ejercicio, Guía teórica, Guía práctica. Chips, filters and pickers
  keep the plural names. User categories show their name as is. Pinned in `pure/format.json`.
- **D13. Empty and no-result states.** Empty library (first launch): the app icon (96 pt), «Tu biblioteca está
  vacía», «Cargá PDFs y EPUBs: Lecturas guarda su propia copia y el original queda donde está.», the «Cargar libros»
  button and the drop hint «o arrastralos a esta ventana» (Mac/iPad); «Seguir leyendo» and the chip row hidden. Filters
  with no book: «Ningún libro coincide con estos filtros» + «Quitar filtros». Search without hits: «Sin resultados
  para «x»» and the Search mockup caption «Busca en título, autor, etiquetas, editorial, ISBN y en el texto de cada
  página. Todo en este dispositivo.» (also shown under an empty field). In-book search without hits: «No aparece en
  este libro». Grid with a filter and no tags: the «Etiquetas ▾» popover says «Todavía no hay etiquetas».
- **D14. Spanish register.** Voseo everywhere, also where the mockups used tú: «7 de 15 · ←/→ o deslizá», Android
  «deslizá para ver más · 1 de 15», «Del esquema del PDF · tocá para saltar», ficha header «Datos leídos del PDF;
  corregí lo que haga falta». Accessibility hints stay in the third person («Abre la ficha»).
- **D15. Search.**
  - Indexes: `text_fts` and `meta_fts` use `prefix='2 3'`. Query building: LibretaCore's builder, except that terms of
    1–2 characters are exact tokens (never prefixes). The full-text part runs only when the query has a term of ≥ 3
    characters; otherwise only metadata is searched and the text section says «Escribí al menos 3 letras para buscar
    dentro de los libros».
  - Each pass counts its matches with a `LIMIT 1001` subquery; above 1 000 the header says «más de 1 000 páginas en b
    libros». A pass that matches more than 5 000 pages is ordered by (book `opened_at` desc, `added_at` desc, unit)
    instead of bm25, so short or common queries stay within budget.
  - ñ: `remove_diacritics 2` folds ñ into n, so when a query term contains ñ/Ñ, hits are post-filtered: the text at
    each match range, folded with the tag-key rule (which keeps ñ), must start with the folded term; hits without a
    surviving range are dropped (also for metadata hits). «año» no longer finds «ano».
  - Text hits shown before «Ver las n páginas restantes»: at most 4 rows, at most 2 per book, taken round-robin over
    the books in order of their best hit (core `SearchPreview.rows(hits, rows: 4, perBook: 2)`); a book with more hits
    shows «n páginas más en este libro» under its rows (a tap opens the reader's in-book search primed with the
    query). The full list keeps the ranked order, grouped by book.
  - «En tus notas»: a third section (library) and a second list (in-book search) over `notes_fts`: sticky-note text,
    highlight notes and sheet text boxes, each row with its page or chapter; a tap opens the reader there and opens the
    note, the highlight's menu or the sheet.
  - Pinned: `scenarios/search.json` (short terms, caps, the 5 000 ordering, ñ filter, preview rows, notes).
- **D16. Deleting is undoable; whole-library export.** «Eliminar» (ficha, grid selection) sets `books.deleted_at`
  and hides the book at once; a banner «Libro eliminado · Deshacer» (Android snackbar; n books: «n libros eliminados ·
  Deshacer») stays 10 s; the purge (rows, `books/` file, cover, notes notebook through A12) runs when the banner
  closes, when the app goes to the background, and at the next launch for any row with `deleted_at`. Loading a file
  whose sha256 belongs to a pending deletion purges that book first. The CLI `remove` purges at once after its
  confirmation. **Exportar toda la biblioteca**: Ajustes → Datos → «Exportar toda la biblioteca…» (Mac folder panel,
  iPad folder picker, Android `OpenDocumentTree`) writes one `.lecturas` per book named «<file stem>.lecturas» (collision
  rule « (1)»), with progress and «Cancelar»; `lecturas export --all -o <dir>` does the same. Import accepts several
  `.lecturas` files and folders at once (app pickers and drag and drop; `lecturas import` already takes several).
  This is export/import, not sync.
- **D17. Ajustes and management.** «Ajustes» (library header; Android: «⋯» → Ajustes) opens a sheet with:
  **Lectura** — «Scroll continuo» (off), «Dos páginas en horizontal» (on), «Anotar con el dedo» (iPad, Android; off;
  D29), «Páginas PDF oscuras en modo oscuro» (off; D24), «Notas: abrir como Panel / Calco» (Panel);
  **Categorías** — every category with its book count; built-ins read-only («Las categorías de fábrica no se cambian»);
  user categories with «Renombrar» and «Borrar» (confirmation of «Data model»); «Nueva categoría»;
  **Etiquetas** — searchable list with counts; «Renombrar» (merge prompt when the key exists), «Borrar» («¿Borrar «X»?
  Se quita de n libros.»), «Borrar las etiquetas sin libros (n)»;
  **Datos** — «Exportar toda la biblioteca…», «Importar .lecturas…», «Revisar biblioteca» (the `check` of D52, with
  «Reparar» when it finds something), space used by books, covers and notes;
  **Acerca de** — version, LibretaCore version, «Lecturas no se conecta a internet», licenses (MIT + the third-party
  notices, shown in the app).
  Category chips of user categories have a context menu (long press / right click): «Renombrar», «Borrar».
  **Más opciones** in the reader (the «⋯» of the top bar): «Aa» (EPUB only), «Ir a la página…», «Scroll continuo»,
  «Dos páginas», «Página oscura» (PDF), «Marcar como terminado» / «Marcar como no terminado», «Exportar…» (the ficha's
  export choices), «Ficha del libro».
- **D18. Bulk organisation.** The post-load ficha walk has «Aplicar a los n libros…» in its header: one category and
  tags applied to every book of the batch (tags added, category set; one transaction), then the walk continues or
  «Listo» ends it. Cuadrícula has a selection mode («Seleccionar», ⌘-click / ⇧-click on Mac, long press on
  iPad/Android) with a bar «n seleccionados · Categoría · Etiquetas · Exportar · Eliminar» (Etiquetas adds or removes
  on all). Core `Library.apply(bookIds, category?, addTags, removeTags)`; CLI `edit` accepts several `<libro>`
  arguments. Pinned in `scenarios/categories.json` / `tags.json`.

#### Reader

- **D19. Opening tool.** Every opening of the reader starts in **Mano** (RFC). Remembered per device: the last
  non-Mano book tool (so the first Pencil double tap or S Pen click goes to it), each tool's color and width, the
  sticky color, and separately the last sheet tool.
- **D20. PDF page labels are in scope** (the «Out of scope» line is withdrawn; the RFC does not exclude them, and the
  mockups show the printed number equal to the UI's). Import stores A6 ranges in `books.page_labels_json`; every
  displayed page number uses the label when the book has labels (`Format.pageLabel`): «p. xii», «p. 47», sheet
  `ref_label`, search hits, TOC page column, bookmarks, scrubber, «Seguir en p. 47», the Libreta reference and
  the CLI's human output. Totals stay physical: «p. 47 de 1 012» when label = index, else «p. 47 (59 de
  1 012)» in the scrubber bubble and the «Ir a la página» field. Locators, anchors, `page_text.unit`, positions and
  the JSON outputs keep the physical 1-based index; CLI JSON adds `pageLabel` next to every `page`. Pinned:
  `pure/format.json` (`format.pageLabel`), `scenarios/import.json` (a PDF with roman front matter).
- **D21. Go to page, back after jumps, finished.** «Ir a la página…» opens from a tap on «p. 132 de 412» (top bar
  or scrubber), ⌘L, or Más opciones: a field that accepts a label («xii», «47»; the first page with that label), else a
  number 1…n (physical), «#59» forces the physical index; EPUB accepts a percentage («41 %»). After any non-sequential
  jump (TOC, bookmark, search hit, link, a sheet's «ir», «Ir a la página», a scrubber jump of more than 2 pages) a pill
  «‹ Volver a p. 132» appears above the scrubber; it stays until tapped, until the next jump (which replaces its
  target with the newest origin), or until 5 sequential page turns away from the destination. Progress after a jump
  is saved only after a sequential page turn from the destination or 30 s there; «Volver» returns to the origin
  without saving the destination. **Terminado** is `progress.finished_at`: set when the last page (the spread with it;
  EPUB the last screen page of the last linear item) is reached by a sequential turn and stays visible ≥ 3 s, or by
  «Marcar como terminado»; cleared by «Marcar como no terminado». «Seguir leyendo» lists books opened in the last 60
  days with `finished_at` null (the 0.98 rule is dropped); the Focus chip «Terminado» and CLI `progress.finished`
  follow `finished_at`; `lecturas annotate … progress --finished true|false`.
- **D22. Two-page threshold.** Spreads (and EPUB two columns) when the reader area is ≥ 860 pt wide and its width ≥
  1.2 × its height (the ReaderCalco mockup's 846–847 spread beside the 300 pt Índice panel on a 1194 pt iPad: ~894 pt
  × ~670 pt qualifies). Never on compact widths.
- **D23. Compact-width reader** (Android phones such as the S26 Ultra, iPad Slide Over or narrow Split View: width <
  600 dp/pt), pinned in docs/ANDROID_NOTES.md and docs/APP_NOTES.md:
  - Top bar 56: «‹» (Biblioteca, icon only), title (one line, ellipsized) over «p. 132 de 412» (tappable: D21), then
    Índice, Notas and «⋯» (Buscar en el libro, Marcar página, Enviar página actual a Libreta, Aa, Ir a la página…, and
    Más opciones' entries). The bookmark ribbon on the page stays.
  - Tool bar at the bottom (56, above a 44 scrubber «p. 132/412»): the 4 tools as icons only (48 dp targets, Spanish
    labels and long-press tooltips), one swatch button showing the active tool's color (a popover with colors, widths
    and «Borrador»), undo/redo at the right; the hint text is hidden (shown once as a toast the first time each tool
    is chosen).
  - Índice / Marcadores / Resaltados / Notas: a full-height modal sheet with the same tabs; Search in the book: the top
    sheet (as specified); notes Panel: the bottom half (as specified); the sticky card: centred, 226 pt, with a scrim;
    the calco chip collapses to «Calco · p. 847» + «⋯» (Opacidad, Panel, Alinear con la página, Nueva hoja, Ocultar
    calco); the calco tool row (D35) as icons in the same bottom bar.
- **D24. Dark pages (optional).** «Página oscura» (Más opciones; default from the Ajustes switch, off): PDF pages are
  drawn inverted with hue rotated 180° (Apple: Core Image `CIColorInvert` + `CIHueAdjust` π on the rendered tiles;
  Android: a `ColorMatrix` on the page bitmap), so text is light on dark while hues stay recognizable; highlights then
  use the dark-background blending of «Tools» (normal, 35 %). Images invert too (documented). Off by default.

- **D24a. Sticky notes and highlight notes in the side panel** (RFC: «cada entrada con su página»). The «Resaltados»
  tab keeps its name and gets a segmented filter «Todo · Resaltados · Notas adhesivas»: text highlights with their
  excerpt and, under it, their note (first two lines); sticky notes with their first words (or a small ink thumbnail
  for handwritten ones), their color and page; rectangle highlights as «Zona marcada». In page order. A tap jumps to
  the page and opens the note or the highlight's menu; swipe / context menu: Color, Borrar. The tab's count includes
  both.

#### EPUB

- **D25. Sanitizer is an allowlist** (replaces the blocklist above; pinned by `epub/sanitize.json` and `hostile/`):
  - Elements and attributes allowed are listed in `shared/epub/allowlist.json` (committed, reviewed; compiled into
    both cores as generated source): HTML text, grouping, sectioning, table, ruby, figure, list, edit and embedded
    elements (`img`, `picture`, `source`; `audio`/`video` kept inert without `autoplay`); static SVG (shapes, `text`,
    `tspan`, `g`, `defs`, `use`, `symbol`, `image`, gradients, `clipPath`, `mask`, `pattern`, `marker`, filter
    primitives); MathML Core. Global attributes: `id`, `class`, `lang`, `xml:lang`, `dir`, `title`, `style`,
    `epub:type`, `role`, `aria-*`; per-element attributes as listed. Anything else is dropped with its attributes
    (unknown elements keep their children; `script`, `style` with `@import` of non-manifest URLs, `iframe`, `object`,
    `embed`, `form` controls, `base`, `meta http-equiv` and every SVG animation element (`animate`, `set`,
    `animateMotion`, `animateTransform`) are dropped with their content). Every processing instruction (including
    `<?xml-stylesheet?>`) is dropped. The root is forced to `<html xmlns="http://www.w3.org/1999/xhtml">`.
  - URL-bearing attributes (`href`, `src`, each `srcset` candidate, `poster`, SVG `href`/`xlink:href`, CSS `url()` and
    `@import` in `style` elements, `style` attributes and manifest stylesheets) are resolved against the document; a
    target that is a manifest item of the book stays (served by the private scheme); `#fragment` links stay;
    `data:image/(png|jpeg|gif|webp)` stays within the image limits; everything else becomes `about:blank`, with the
    original kept in `data-lecturas-href` (links: a tap shows the URL with «Copiar enlace», never opens it). `ping`,
    `background`, `cite`, `data`, `formaction`, `srcdoc` are dropped.
  - Encryption: `META-INF/encryption.xml` whose every entry uses only the font obfuscation algorithms
    (`http://www.idpf.org/2008/embedding`, `http://ns.adobe.com/pdf/enc#RC`) is **not** DRM: the book loads and the
    obfuscated fonts are dropped (the reader's own fonts are used anyway). Any other algorithm, or `rights.xml`, is
    «EPUB protegido (DRM)».
  - Malformed XHTML: a strict parse first; on failure one recovery pass identical in both cores: unknown entities via
    the HTML5 table, a bare `&` → `&amp;`, void elements (`area base br col embed hr img input link meta source track
    wbr`) self-closed, attributes without value → `a="a"`, unquoted values quoted, duplicate attributes: the first
    wins, an end tag that matches an open element closes the ones inside it, an unmatched end tag is dropped, open
    elements are closed at the end. If that still fails (or a limit is hit), the spine item becomes a placeholder
    page «Este capítulo no se puede mostrar» and contributes no text.
- **D26. Locator and text-map equivalence.** A locator's `path` ends at the **deepest** element containing the
  position; `offset` counts every text node in document order, CDATA sections included, whitespace-only text nodes
  included, comments and processing instructions excluded (as `textContent`). The paginator never changes `<body>`:
  it only adds a `<style>` to `<head>` (Apple: in its own content world), and highlights, search hits, sticky icons and
  marker strokes are drawn by the app in a native layer above the web view from the rects the paginator reports
  (`Range.getClientRects`). EPUB re-anchoring checks `exact` at the resolved range like PDF (offsets whose text equals
  `exact` win; else the quote search in the spine item; else the stored path range as is). App tests on Mac, iPad and
  Android: for every spine item of every corpus EPUB, the paginator dumps `(path, textContent length)` for all
  elements and it must equal the core's text map.
- **D27. EPUB references.** A sheet's chapter is the deepest TOC entry **within the first two levels** whose target is
  at or before the locator (parts at level 1 → chapters at level 2). `Format.chapterLabel(entry)`: when the title
  starts with a number (or «Capítulo/Cap./Chapter N»), «Cap. N · <rest of the title>»; else the title alone;
  ellipsized to 80 characters. `ref_label` stores this full form and it is used in the Notas list and the Libreta
  reference («<Título> · Cap. 7 · La peste del insomnio»); the sheet chip and progress labels use its short form (the
  part before « · », or the title cut to 24 characters): «Cap. 7 · ir», «Cap. 7 · 41 %». Pinned in `pure/format.json`.

#### Tools

- **D28. Palm rejection on the book page, as in Libreta.** iPad: finger contacts are ignored while the Pencil touches
  the page and for 300 ms after it lifts; a contact with `majorRadius` ≥ 40 pt is a palm and never navigates, taps,
  undoes or opens anything; a Pencil stroke is never cancelled by a finger or palm. Android: `TOOL_TYPE_PALM`,
  `FLAG_CANCELED` pointers and contacts over 20 mm never pan, zoom, fling, turn or tap, and while the S Pen touches
  (and 300 ms after) fingers are ignored. Applies to highlighting, Marcador libre, sticky notes, the calco and the
  sheet panel. Tests in CA4/CA5: iPad logic tests driving the touch policy with recorded pencil + palm sequences (no
  page turn, no zoom, the highlight created); Android instrumented tests injecting `TOOL_TYPE_STYLUS` with a
  concurrent `TOOL_TYPE_PALM` / large `FINGER` pointer.
- **D29. «Anotar con el dedo»** (Ajustes → Lectura, iPad and Android, **off by default and never switched on
  automatically**: the RFC's «el dedo siempre navega» stays the default): when on, one finger does what the active
  tool says (Mano still navigates with one finger) and two fingers navigate (pan, pinch, two-finger swipe turns the
  page). It is how the iPad simulator UI tests and stylus-less devices highlight and place notes.
- **D30. Undo on touch devices.** On the book page and the sheets: two-finger tap = deshacer, three-finger tap =
  rehacer (taps: ≤ 300 ms, ≤ 10 pt of travel; palms never count), plus «Deshacer» / «Rehacer» buttons at the right of
  the tool row on iPad and Android (before the hint on iPad). Mac: ⌘Z / ⇧⌘Z and the Edición menu. A banner with
  «Deshacer» appears only after deletions («Resaltado borrado · Deshacer», «Nota borrada · Deshacer», «Hoja borrada ·
  Deshacer»).
- **D31. Sticky-note details.** The ink canvas is as wide as the card, **226 pt**, and starts **170 pt** tall; when ink
  comes within 24 pt of its bottom it grows by 120 pt (height = max(170, 170 + 120 × ⌈(maxY + 24 − 170) ÷ 120⌉), at
  most 1 010; derived from the strokes, not stored: core `StickyLayout.canvasHeight`); the card scrolls when taller
  than 60 % of the view. Margin icons on the same page and side that would overlap are stacked: sorted by y, each
  placed at max(its y, previous y + 26) (icon 22 + 4 pt), clamped to the page; `pinned` icons are not moved. Pinned:
  `pure/*.json` `sticky.canvasHeight`, `sticky.iconCenters` (replaces `sticky.iconCenter` for a page).
- **D32. Selection rules.** A highlight never crosses a page: the selection is clamped to the page (PDF) or spine item
  (EPUB) where the drag started, and to 4 000 characters (the preview stops growing; hint «Máximo 4000 caracteres por
  resaltado»). Highlights never overlap: a new highlight over highlights of the **same color** merges with them into
  one row (union range; notes joined with a line break, oldest first); over highlights of **another color** it takes
  over the overlapped text: older highlights inside it are removed, partly overlapped ones are trimmed (a highlight
  split in the middle keeps its row and note for the left part and gets a new row for the right part). One gesture =
  one undo step. **Copy without highlighting:** under Mano a long press (finger or pencil, 0.5 s) selects the word
  with handles and a menu «Copiar · Resaltar · Buscar en el libro»; on Mac ⌥-drag selects text with any tool and ⌘C
  copies. Pinned in `scenarios/annotations.json`.
- **D33. Which tool set the Pencil acts on.** With the notes panel open, Pencil double tap / squeeze and the S Pen
  button act on the tool set the pen last touched (book page or sheet; default the book), the same rule as a spread's
  focused page. With the calco visible, they act on the calco row (D35).

#### Notes

- **D34. Lazy sheets; which sheet is current.** «Notas», «+ Hoja en p. 132» and «Nueva hoja» show a **ghost sheet**
  (paper and reference of the current page, no row anywhere) that becomes a real sheet on its first stroke or text box
  (protocol of D38); a ghost is not listed or counted. A real sheet that has no elements when it is left (another sheet
  made current, notes hidden, calco page turned, reader closed) is discarded. When the panel opens, the current sheet
  is the most recently edited live sheet whose reference is the current page (EPUB: the current chapter), else the
  most recently edited sheet of the book, else a ghost at the current page. In the Panel, turning the book's pages does
  not change the current sheet.
- **D35. The calco** (amends «Calco»; the RFC rule «mientras está visible, el libro no se mueve; Mano se usa para mover
  la hoja» holds):
  - **Tool row.** While the calco is visible the tool row becomes the calco row: **Mano** stays first (as in the
    ReaderCalco mockup), then the 6 sheet tools (Bolígrafo, Lápiz, Resaltador, Goma, Lazo, Texto), the active sheet
    tool's Libreta colors and widths, «Nueva hoja en p. 847» and, when the page has more than one sheet, a switcher
    «Hoja 1 de 2 ‹ ›». The book tools (Resaltar texto, Marcador libre, Nota adhesiva) return when the calco is hidden.
    Hints: Mano «Mano: el Pencil mueve la hoja y abre notas, nunca raya · el dedo pasa páginas»; sheet tools «Calco:
    el Pencil escribe en la hoja · el dedo pasa páginas». (The mockup's Mano hint is the reader's hint without the
    calco.) Pencil double tap / squeeze and the S Pen button switch within this row.
  - **Input.** The pencil (and mouse) writes with the sheet tool, or under Mano drags the sheet (D36) and taps open
    sticky notes and highlight menus through the sheet. The finger turns pages (swipe, edge taps), pinch zooms page and
    sheet **together**, two fingers pan them together while zoomed; with «Anotar con el dedo», one finger writes.
  - **Follows the page.** The calco belongs to the page shown under it: turning the page (finger, ←/→, scrubber, jumps)
    shows that page's most recently edited sheet, or a ghost calco for that page (D34). In a spread the calco covers
    the focused page; a tap on the other page moves it there; after a turn the same side stays focused. EPUB: the
    calco shows the current chapter's most recent sheet (none: a ghost with that chapter), fitted to the screen page;
    without a chapter, the most recent unreferenced sheet.
  - **Paper.** The calco draws only the paper's tint at the chosen opacity (the mockup's plain sheet), never template
    lines; sheets created from the calco default to «Liso» (from the panel, «Rayado»). Ink is always opaque.
  - **Continuous scroll** is suspended while the calco is visible (the reader shows page by page at the same page and
    returns to continuous scroll when the calco is hidden; the setting is not changed).
  - **Size.** A sheet created on a PDF page has that page's size; when the page was clamped to 200…2000 pt, the sheet
    is the page scaled uniformly by the clamp factor and the calco draws it scaled back, so it still overlays 1:1 (its
    «⋯» says «Hoja escalada para Libreta (×0,5)»). A sheet whose size differs from the page under it (another page
    size, an EPUB A5 sheet) is fitted to the page width.
- **D36. Moving the sheet keeps registration.** A Mano drag on the calco moves the sheet relative to the page; the
  offset (page points) is stored per sheet (`sheets.calco_dx/dy`), snaps to 0 within 8 pt, and the chip's «⋯» has
  «Alinear con la página» (offset back to 0). Zoom and pan always apply to page and sheet together, so ink stays where
  it was written at any zoom, after page turns and after reopening.
- **D37. «Las hojas elegidas».** The Notas tab has «Seleccionar»: checkboxes on the sheets and a bar «Enviar n hojas a
  Libreta», «Exportar PDF», «Borrar». The tab also offers «Notas como PDF» (all sheets, in page order, drawn by
  LibretaCore's exporter on Apple and the Android painter, each with its reference), also offered in the ficha's
  «Exportar» and `lecturas export --notes-pdf`.
- **D38. Two stores, one protocol.** `lecturas.db` (`sheets`, `book_notebooks`) and `notes/` (LibretaStore) cannot
  share a transaction, so:
  1. **Create** a sheet: write the Libreta page (and the notebook when it is the first) first, then the `sheets` (and
     `book_notebooks`) rows. **Delete**: set `sheets.deleted_at` (hidden at once; the «Hoja borrada · Deshacer»
     banner can clear it); the purge — `sheets` row first, then `purgePages` / `purgeNotebook` (A12) — runs when the
     banner closes, when the app goes to the background, or at launch.
  2. Sheet add, delete and reorder are **never** operations of the notes undo log: Lecturas opens LibretaStore sessions
     with `scope: .elementsOnly` (A13); the log covers element edits inside one page.
  3. Notebooks in `notes/` are removed permanently (A12), never through a Papelera; Libreta's `runMaintenance` is not
     needed for them.
  4. **Reconcile** at app launch, at the start of every CLI write command and in `lecturas check` (which reports; with
     `--repair` it fixes): `sheets` rows whose page is missing are deleted; live pages without a row are adopted (ref
     NULL, `ref_label` '', position after the last sheet); notebooks without a `book_notebooks` row are purged; rows
     with `deleted_at` are purged; the notebook's page order is re-aligned to `position`.
  5. Tests: `scripts/durability.sh` adds a kill -9 between the two writes of sheet creation and of sheet deletion
     (then reconciliation leaves both stores consistent); `scenarios/sheets.json` has reconciliation steps (missing
     page, orphan page, orphan notebook).
- **D39. Sheet text in search.** Sheet text boxes are mirrored into `notes_fts` (kind `sheet`) whenever a sheet
  changes (after the Libreta write, as part of the `sheets` update), and re-mirrored by reconciliation.

#### Libreta integration

- **D40. «Enviar notas» sends every non-empty sheet.** Each package «Enviar notas a Libreta» carries every non-empty
  sheet of the book in page order with its stable key `sheet:<id>:<hash16>`; Libreta skips the keys it has (Libreta
  SPEC «Senders re-send everything»), so only new or changed sheets are added (RFC), a notebook recreated in Libreta
  gets every sheet, and a failed import is repaired by the next send. The local «No hay hojas nuevas…» stop and
  «Enviar todas de nuevo» are dropped: the button always sends; the caption keeps «n nuevas desde el último envío» /
  «Todo enviado» from `sheet_sends`, which now only drives that caption and the «Enviada» / «Cambiada» badges. Per
  sheet: «Enviar a Libreta» (its stable key) and, for a sheet already sent, «Enviar otra copia» (key + `:<send id>`,
  arrives as a new page). Selected sheets (D37) send with their stable keys.
- **D41. Delivery details.**
  - **Mac**: `NSWorkspace.open([file], withApplicationAt:, configuration:)` with `activates = false`: Libreta receives
    in the background and Lecturas shows its own banner «Enviado a «Notas — X» · n hojas · Abrir en Libreta» (the
    button activates Libreta). **iPad** and **Android** necessarily switch to Libreta (open-in / explicit intent);
    this is documented in the apps' notes.
  - **«Abrir en Libreta»** (whole PDF): Mac `open([pdf], withApplicationAt: <Libreta.app>)` (activates: the user asked
    to open it there); iPad `UIDocumentInteractionController.presentOpenInMenu` with `com.adobe.pdf` (the menu lists
    every PDF app; the user picks Libreta — documented); Android explicit `ACTION_VIEW`, type `application/pdf`,
    `setPackage("dev.libreta.app")`, a `FileProvider` URI and `FLAG_GRANT_READ_URI_PERMISSION` (Libreta's manifest
    already accepts it); missing Libreta → the missing-Libreta dialog.
  - **Reference element.** On sheets the 300 × 16 pt reference goes to the first corner whose rect intersects no
    element's bounds (core bounds), in the order top-left (12, 6), bottom-left (12, H − 22), top-right (W − 312, 6),
    bottom-right (W − 312, H − 22); none free → top-left. For «Enviar página actual» the composed one-page PDF (and the
    EPUB PNG) is 18 pt taller than the page, with a white band on top holding the reference at (12, 4); the book page
    is drawn below the band, untouched. Pinned by `conformance/libreta/*.libreta`.
- **D42. Test seam for the Mac launcher (CA8, CA14).** The launcher is in **test mode** when the app runs under
  XCTest, when launched with `-LecturasTestMode YES`, or when `LECTURAS_HOME` is under the temporary directory. In test
  mode it never resolves Libreta by bundle id: with `LECTURAS_LIBRETA_APP=<path to a Debug Libreta.app>` and
  `LECTURAS_TEST_LIBRETA_HOME=<a directory under the temporary directory>` it opens the package with
  `NSWorkspace.OpenConfiguration {createsNewApplicationInstance = true, activates = false, environment =
  ["LIBRETA_HOME": that directory]}` (any other `LIBRETA_HOME` is refused); without them it only writes the package
  and reports the hand-off as done (logic tests read the package). The CA8 UI test sets both variables, checks the
  received notebook with the Libreta CLI on that home, and terminates the Libreta instance it launched (by pid). An
  installed or running Libreta is never touched. Documented in docs/APP_NOTES.md.

#### Annotated PDF export

- **D43. Serialization and sheets.** (Byte-pinned path, both cores, through A10.)
  - Each annotated page's dictionary is re-written as a new revision of the same object number and generation: the
    decoded dictionary (A10) serialized by the shared writer, keys in source order, `/Annots` written as a **direct**
    array concatenating the existing references (an indirect `/Annots` array is read and inlined) and the new ones.
  - Trailer `/ID` = `[original first element (or the new value when there was no /ID), the first 16 bytes of
    sha256(original bytes ‖ canonical JSON of the exported annotations)]`; `/M` and `/CreationDate` from the
    annotation's `updatedAt` / `createdAt` in UTC as `D:YYYYMMDDHHmmSSZ`; `/NM` = the annotation id; `/T (Lecturas)`.
  - `/QuadPoints` in Acrobat order per quad (upper-left, upper-right, lower-left, lower-right) in PDF user space;
    appearance-stream numbers with LibretaCore's 0.01 formatter.
  - The update's cross-reference section: a classic table after a table or a hybrid file (its trailer has `/Prev` to
    the last section and no `/XRefStm`), an uncompressed xref stream after a stream.
  - When A10 reports the file as not `verified` (offsets that do not point at `n g obj`, files CoreGraphics or the
    Kotlin parser had to repair), or the file has `/Encrypt`, the page-by-page redraw is used instead (not
    byte-pinned).
  - Option «Incluir hojas de notas sobre su página» (remembered; `--sheets` in the CLI): sheets whose `ref` is a PDF
    page of this book and whose size equals that page's (within 0.5 pt, or scaled per D35) are added to that page:
    their strokes as one `/Ink` annotation per sheet (`/InkList` the stroke centre lines, an appearance stream filling
    LibretaCore's outlines with each stroke's color and alpha, `/Subj (Hoja de notas)`), offset by the sheet's calco
    offset; their text boxes as `/FreeText` (`/Contents` the text, `/DA (/Helv <size> Tf <r g b> rg)`, no appearance
    stream: viewers draw the text with their own font — documented).
  - Pinned by `pdf/annotated.json` (table, stream, hybrid, object-stream page dicts, indirect `/Annots`, sheets, a
    non-verified file falling back); CA17 runs on Core, Mac, **iPad** (logic: export then PDFKit reads the
    annotations) and Android.

#### Distribution and platform

- **D44. Mac distribution: Mac App Store, Universal Purchase with iPad.** Both Apple apps use the bundle id
  `dev.lecturas.Lecturas` (one App Store record for Mac + iPad; the iPad target's `dev.lecturas.LecturasPad` above is
  replaced; test bundles `dev.lecturas.LecturasTests`, `…UITests`, `…PadTests`, `…PadUITests`). **Release** builds of
  the Mac app enable App Sandbox with only `com.apple.security.files.user-selected.read-write` (loading, export, save
  panels) — no network entitlement; the library is then the container's `Library/Application Support/Lecturas`, and
  `LECTURAS_HOME` is honoured only by Debug builds. The CLI resolves `--home`, then `$LECTURAS_HOME`, then
  `~/Library/Containers/dev.lecturas.Lecturas/Data/Library/Application Support/Lecturas` when it exists, then
  `~/Library/Application Support/Lecturas` (the Debug app's); macOS may ask once to let the terminal access another
  app's data (documented in the README). Delivery to Libreta from the sandboxed build uses Launch Services, which
  grants Libreta access to the file it opens; `make e2e-libreta-mas` (manual, Release build) checks it before
  submission. **Debug and test builds are neither sandboxed nor hardened** (D51). Every Apple target has
  `PrivacyInfo.xcprivacy` (no tracking, no collected data; required-reason APIs declared: file timestamps,
  UserDefaults) and `ITSAppUsesNonExemptEncryption = NO`.
- **D45. Android SDK levels.** `compileSdk` and `targetSdk` **36** (Google Play requires API 36 for new apps since
  31 Aug 2026), `minSdk` 34. Edge-to-edge is drawn with insets everywhere; back handling only through
  `OnBackPressedDispatcher` / Compose `BackHandler` with predictive back enabled
  (`android:enableOnBackInvokedCallback="true"`). The `lecturas_e2e` AVD stays on the API 35 image of `libreta_e2e`;
  a run on an API 36 emulator is a release task in docs/ANDROID_NOTES.md (its system image needs downloading, which
  only the user does).
- **D46. Generated sources for shared data.** `scripts/font-metrics.py` emits the metric tables as Swift
  (`Sources/LecturasCore/Generated/FontMetrics.swift`) and Kotlin (`android/core/src/main/kotlin/dev/lecturas/core/
  generated/FontMetrics.kt`) source, committed with the JSON it was generated from; the same for
  `shared/epub/allowlist.json` and the HTML5 entity table. So the installed CLI and the JVM core need no resource
  files; `make-check` verifies the generated files are up to date.

#### `.lecturas`, CLI and seed-wst

- **D47. Deterministic ids and CLI details.** The Libreta notebook id of a book = the first 10 bytes of
  sha256("lecturas-notebook:" + book sha256) read as 80 bits, most significant bit first, 5 bits per character into
  LibretaCore's 32-letter alphabet (16 characters). `Format.relativeTime(now, then, timeZone)` takes the time zone
  explicitly; conformance fixes it to `America/Argentina/Buenos_Aires` (no DST) and a second case in `Europe/Madrid`
  across a DST change. CLI additions: `export --all -o <dir>`, `export --annotated --sheets`, `export --notes-pdf`,
  `index --all`, `check --repair`, `edit <libro>…`, `annotate … progress --finished`.
- **D48. File names and seed-wst.** Collisions use `files.name_key` (D4) under its UNIQUE constraint, so a race cannot
  create two names that collide on APFS. seed-wst: for each `documents` row (rows, not files: a file on disk without
  a row is ignored; the mirror has 291 rows = 289 PDF + 2 EPUB, and 290 PDFs on disk) it runs `lecturas add … --index
  later --json`, then `lecturas edit <bookId> …`, then `lecturas cover <bookId> --image <WST_LIBRARY>/.covers/<wst
  id>.jpg` with the **Lecturas** book id returned by `add`; after the last row one `lecturas index --all` pass. The
  ISBN is normalized by D8. `SEED_HOME` must be on the same volume as `WST_LIBRARY` (checked with `stat -f %d`), else
  the script refuses unless `SEED_ALLOW_COPY=1` and the free space exceeds the library size + 2 GiB.

#### Security, performance and tests

- **D49. Hostile corpus additions.** `hostile/` adds: XSLT `<?xml-stylesheet?>`, `<base href>`, `srcset`/`poster`/SVG
  `href`/`<a ping>` remote URLs, SVG `<animate attributeName="href" to="javascript:…">`, `<set>`, HTML entities and
  unclosed tags in XHTML (recovered), an unrecoverable document (placeholder), font-obfuscation `encryption.xml`
  (loads), real encryption (refused); PDFs with broken xref offsets (annotated export falls back), a hybrid file, page
  dicts in object streams, a `/PageLabels` cycle and a 400 MB+ synthetic PDF on the JVM (A9).
- **D50. Search performance is measured at the worst case.** `make e2e-perf` runs, on the 500-book library, the 20
  most frequent tokens of the corpus, 1-, 2- and 3-character inputs and 3-character prefixes, besides selective
  queries: metadata + first 50 text hits + capped counts < 200 ms (Mac Release core), < 400 ms (JVM).
- **D51. Network guard that cannot silently not load.** Debug and test builds of the apps have hardened runtime off
  (`ENABLE_HARDENED_RUNTIME = NO`), so `DYLD_INSERT_LIBRARIES` works in the app processes and the CLI. `netguard`
  writes a marker file (`$NETGUARD_MARKER`) from its constructor; every guarded run fails when the marker is missing.
  Self-test in `make-check`: a tiny program under netguard calling `connect()` to 127.0.0.1 must abort. `swift test`
  runs under Apple's `xctest` (where `DYLD_*` is stripped) and is not guarded; its network coverage is the CLI and app
  runs. WebKit loads happen in WebKit's networking process, which the dylib cannot see: EPUB coverage is the canary
  listener (zero connections) plus assertions that the `WKContentRuleList` is installed, the scheme handler answers
  only manifest items, and Android's `blockNetworkLoads` is set.
- **D52. `lecturas check`** reports database integrity, foreign keys, files without rows and rows without files,
  stale indexing claims, pending deletions and the D38 reconciliation findings; `--repair` fixes what reconciliation
  and maintenance can fix.
- **D53. Acceptance criteria updates.** CA4/CA5 include the palm-rejection tests of D28 and, on the iPad simulator,
  run with «Anotar con el dedo» on for finger-driven annotation; CA8 uses the D42 seam; CA9 includes the netguard
  marker and self-test (D51); CA11 compares, per platform, the measured width of every title and author line (Core
  Text `CTLine` and Android `Paint.measureText`, kerning and ligatures off, no letter-spacing) with the core's line
  widths within 1 pt, and checks the drawn cluster positions equal the core's (titles with fallback glyphs such as
  emoji are excluded from the measurement); CA2/CA16 enforce the iPad Focus frame budget on a **Release** build in the
  simulator (one automatic re-run before failing; a real-iPad check is manual); CA17 adds iPad; new criterion **CA25**:
  page labels show in the scrubber, TOC, sheets and search for a PDF with roman front matter (Core, Mac, iPad,
  Android); **CA26**: «Eliminar» then «Deshacer» restores the book with everything; after the banner the book, its file
  and its notes notebook are gone (Core, Mac, iPad, Android).

### Core library half, round 1 (2026-12-11)

Taken while writing LecturasCore's library half, the CLI and conformance; pinned where noted.

- **L1. PDF units are 1-based pages, EPUB units 0-based linear spine indexes.** `page_text.unit` and search hits use
  the page number for PDF (so `unit == page`) and the index into the linear spine for EPUB (non-linear items are
  not indexed; a book whose spine is all non-linear indexes every item).
- **L2. Query terms.** Terms are the maximal runs of letters, digits and marks of the NFC query (at most 16), quoted
  (`"…"`, so `OR`/`NOT`/`*` typed by the user are literal). A term of ≥ 3 scalars is a prefix (`"term"*`), shorter
  ones exact tokens (D15). The phrase pass is `"t1 t2 …"` (a prefix on the last term when it has ≥ 3 scalars), only
  for 2+ terms; then the all-terms pass (`AND`). The count pass reads up to 5 001 rows (to know «more than 5 000»);
  the reported count is capped at 1 000 (`textCapped`). Pinned: `pure/search.json`.
- **L3. Cover measuring fallbacks.** A code point missing from the font table measures as «o», except East Asian wide
  scalars (CJK ideographs, kana, Hangul, fullwidth forms) and emoji ranges, which measure 1 em. Within a cluster only
  the first scalar falls back; other missing scalars add 0. Wide scalars are break opportunities before and after
  (no hyphen inserted). Author lines are uppercased, so the overflow suffix is « · ET AL.» (full) / « ET AL.»
  (compact). Pinned: `covers/layout.json`.
- **L4. Reverse sort reverses the whole list** (ties included), so `--reverse` is exactly the mirror of the default.
- **L5. ISBN twins on the query side.** Instead of hyphenation tables (D8's «hyphenated form»), `meta_fts.isbn` holds
  the stored ISBN plus its ISBN-10/13 twin, and the tokenizer already drops hyphens from queries: «968-24-5203-1»,
  «9682452031» and «9789682452037» all find the book. Pinned: `pure/metadata.json` `isbn.twins`.
- **L6. Zip inflate ratio** is checked per entry while inflating: output may exceed 100 × the compressed size only
  below a 1 MiB floor (tiny, highly compressible XHTML is normal). CRC-32 uses the system zlib (Kotlin:
  `java.util.zip.CRC32`); both are the IEEE polynomial.
- **L7. Spanish month abbreviations** in `Format.date`: «ene., feb., mar., abr., may., jun., jul., ago., sept., oct.,
  nov., dic.» (RAE).
- **L8. Extraction budgets in Lecturas.** The session's CMap budgets are per font object; its per-page deadline
  (2 s) is enforced by the session and the per-document budget by the caller (import reads at most pages 1–6 with a
  60 s document budget; the indexer uses 10 min).
- **L9. Built-in category ids are fixed**: the first 80 bits of sha256("lecturas-category:" + slug) in LibretaCore's
  id alphabet (as D47 derives notebook ids), created by the first migration with sort keys `a0`…`a7`. Pinned:
  `schema.json`.
- **L10. Import details.** A file passed explicitly is detected by content whatever its extension (folders keep only
  `.pdf`/`.epub`). A file that starts with `%PDF-` but CoreGraphics cannot open (or a page of it is unreadable) is
  «Falló · el archivo no es un PDF que se pueda abrir» (LibretaCore's malformed-file policy), not «Rechazado». An EPUB
  whose zip breaks the zip rules is «Rechazado · no es PDF ni EPUB»; one with a broken container/OPF «Falló · …». The
  per-file deadline is checked between steps and inside hashing and extraction (no thread is killed). Font
  obfuscation (`http://www.idpf.org/2008/embedding`, Adobe's) in `encryption.xml` is not DRM. Pinned (Swift):
  `LibraryTests`, hostile files in `scripts/corpus/make-corpus.py --hostile`.
- **L11. `lecturas tag create` of an existing key returns the existing tag** (idempotent, exit 0); `category create`
  of an existing key is `conflict` (categories are few and named on purpose).
- **L12. CLI clock and partial batches.** `LECTURAS_CLOCK=<ms>[:<step>]` fixes the CLI clock (scenarios, archives).
  `add`/`import` of one file that fails exit with that error's code (JSON results still on stdout with `--json`);
  of several files with any failure or rejection, 7.
- **L13. `.lecturas` import keeps `updatedAt`** of the archive (a new book imported and exported again is
  byte-identical); `--merge` bumps the existing book's `updated_at`.

### Reader half, round 1 (2026-12-11)

Taken while writing LecturasCore's `Reader/` (and LibretaCore A3–A6); pinned by `conformance/reader/*.json` over the
fixtures of `scripts/corpus/make-reader-fixtures.py` (the SPEC's `pdf/` and `epub/sanitize.json` live there).

- **R1. Positioned text is LibretaCore A3 through the session** (`session.positioned(i)`): its `text` is byte-identical
  to `session.text(i)` (the geometry is computed beside the text, never changing it), so `page_text.text`, search
  offsets and selection offsets are the same numbers. Quads are in displayed page space (crop box origin, `/Rotate`
  applied, points, y down); units the extractor inserted (line breaks, word spaces) have no quad.
- **R2. Hit testing.** The unit under a point is the one whose quad's bounding box contains it (smallest box, then
  lowest index); when none does, the nearest box (smallest vertical distance, then horizontal, then lowest index).
  Long-press word selection uses only containing boxes.
- **R3. Selection** works in text order (= the extraction's reading order): word characters are letters, numbers and
  marks; both ends extend to whole words, Unicode White_Space is trimmed, and the 4 000-scalar clamp keeps the side
  where the drag started. The same rules run on EPUB body text (`TextSelection.range(in: String…)`), fed with the
  paginator's hit-tested points.
- **R4. Line quads.** Glyph quads of a range are grouped into visual lines: a line break of the text starts a new
  line, and so does a glyph whose centre is more than 0.6 × the line's first glyph height away from that glyph's
  centre across the baseline, or that starts more than one such height behind the previous glyph along it. Each
  line's quad is the union of its glyph quads in the frame of its first glyph (baseline direction = lower-left →
  lower-right), rounded to 0.01.
- **R5. Re-anchoring score.** Among occurrences of `exact`, the score is the number of UTF-16 units the text before it
  shares with the end of `prefix` plus those the text after it shares with the start of `suffix`; only a unique best
  occurrence moves the anchor (ties keep the stored one). PDF re-anchoring with the positioned text recomputes the
  quads; EPUB re-anchoring runs on the item's body text and rewrites the points.
- **R6. Page labels and «Ir a la página».** `page_labels_json` is stored only when some label differs from its
  number. A page no range covers, or with an empty label, shows its number. Go-to precedence: «#n» (physical), the
  first page whose label equals the input, then equal under `TextKey.lower`, then a number 1…n. EPUB percentages
  accept «41 %», «41%», «41», «12,5 %» (0…100).
- **R7. Outlines.** PDF: A4 (`PDFOutline.read`, ≤ 10 000 entries, 16 levels); a destination with a left or top
  coordinate becomes the point (left ?? crop left, top ?? crop top) in displayed space; `books.toc_count` now counts
  A4's top-level entries. EPUB: the nav (`nav` whose `epub:type` has `toc`, else the first `nav`; each `li`'s first
  `a`/`span` and nested `ol`), else the NCX `navMap`; titles whitespace-collapsed, at most 500 scalars, «Sin título»
  when empty; targets that are not in the indexed spine (non-linear items, remote links, missing files) are nil
  («Sin destino»).
- **R8. EPUB link and TOC targets.** `file#id` resolves to the start of that element's text (the locator path is the
  deepest element containing that offset, D26); no fragment or an unknown id → the start of the item.
- **R9. Current section** = the last entry in depth-first order (parents before children) whose target is at or before
  the position: PDF by page only (a point inside the page does not count), EPUB by (spine, progression). D27's
  chapter is the same rule limited to levels 1–2. Progression in locators is rounded to 6 decimals.
- **R10. EPUB text.** A block's text is its `textContent` with whitespace runs (`TextKey.isSpaceOrControl`) collapsed
  and trimmed but **not** NFC-normalized, so every unit of the indexed text maps to one unit of the body text
  (`SanitizedDocument.unitOffsets`; a «\n» between blocks maps to the next block's first unit). Blocks are the
  allowlist's `blocks` elements. `EPUBText.blocks(of:)` (import letter counts and indexing) now uses the sanitized
  tree; books indexed before keep their rows until re-indexed (hits are mapped defensively, D2).
- **R11. Sanitizer details** beyond D25 (`shared/epub/allowlist.json`): unknown HTML elements and elements of foreign
  namespaces keep their children; `noscript`, `template`, `canvas`, `dialog`, form parts (`label`, `fieldset`,
  `legend`, `meter`, `progress`, …), `map`/`area`, `portal`, `slot`, SVG `foreignObject`/`metadata`/animation and
  MathML `annotation-xml` go with their content; `epub:switch` keeps its `epub:default` content, other `epub:`
  elements are unwrapped. Every `<style>` (SVG ones too) moves to `<head>` as an HTML style, so CSS never counts as
  text (D26); a `<style>` that `@import`s a non-manifest URL is dropped. HTML element and attribute names are
  lowercased; any `on*` attribute (any case) is dropped. `about:blank` is kept as is and an existing
  `data-lecturas-href` survives when no new one is written, so sanitizing a sanitized document changes nothing. CSS
  (`<style>`, `style=""`, manifest stylesheets): `url()` and `@import` targets rewritten, `image-set(` /
  `-webkit-image-set(` become `none-set(` (the declaration is ignored), comments and strings copied. C0 controls
  (but tab, LF, CR) and U+FFFE/U+FFFF are removed from text and attributes. Output: XHTML whose root declares
  `xmlns`, `xmlns:epub` and `xmlns:xlink`; SVG and MathML subtrees redeclare their namespace; empty elements are
  self-closed. The placeholder has no text: `<body class="lecturas-placeholder">` and a `::before` rule with «Este
  capítulo no se puede mostrar».
- **R12. Recovery pass details.** A start tag is `<` + a name (ASCII letter, `_`, `:` or a non-ASCII byte, then those,
  digits, `-`, `.`) followed by whitespace, `>` or `/`; anything else is text (`&lt;`). `script`/`style` content is
  raw text up to its end tag. Comments, doctypes and processing instructions are dropped, CDATA kept, content outside
  the first root element dropped, attributes with invalid names dropped; an end tag matches exactly, else ignoring
  ASCII case. Bytes that are not UTF-8 decode as U+FFFD (maximal subparts) — the Kotlin decoder must do the same.
- **R13. `Format.chapterLabel` details.** Chapter words: «capítulo», «capitulo», «chapter», «cap.», «chap.», «cap»,
  «chap» (any case); after a word the number may be digits (with «.digits» groups) or a roman numeral; without a
  word only digits count, and a first group of four or more digits («1984», «2001: odisea») is not a chapter number.
  The number must not be followed by a letter or digit («3D…»). Separators after it: `:` `.` `-` `–` `—` `)` `·` and
  spaces.
- **R14. In-book search.** Queries without a term of ≥ 3 scalars give no hits. FTS (`text_fts`, phrase query then
  all-terms query) only preselects indexed units; units without a `page_text` row are extracted on the fly. The
  matcher (`TermMatcher`): tokens are runs of letters, digits and marks; a token matches a term when its fold starts
  with the term's fold (≥ 3 scalars) or equals it; fold = NFD, nonspacing marks removed, `TextKey.lower` (with
  `TextKey.key` on both sides for ñ terms, D15). Hits: every phrase occurrence of every unit first (units in order),
  then every term occurrence of the units without a phrase occurrence, in order, up to the limit (default 500).
  Snippet: up to 60 UTF-16 units before and 100 after, cuts inside a token moved inward, whitespace runs as one
  space, «…» where cut. Label: «p. <label>» (PDF), the D27 chapter's short form (EPUB).
- **R15. EPUB serving.** Only manifest items; XHTML through the sanitizer, CSS through `sanitizeCSS`, SVG through the
  SVG allowlist; fonts listed in `encryption.xml` (obfuscated) are never served (the reader's own fonts are used).
  Non-linear items are served (so links to them can open) but have no locator (L1).
- **R16. Reader budgets** (1 000-page synthetic PDF, release build, Apple M-series; `LECTURAS_BENCH=1 swift test -c
  release --filter testBenchmarkThousandPagePDF`): open 56 ms; outline < 1 ms; positioned text 2.2 ms per page;
  selection + line quads 0.8 ms; in-book search for a common word (500 hits, no geometry) 470 ms before indexing
  (extracting all 1 000 pages on the fly) and 180 ms indexed; first 50 hits with geometry 140 ms.

### Notes half, round 1 (2026-12-11)

Decisions of the notes half of the core (`Sources/LecturasCore/Notes/`); prefix **N**. Pinned in `conformance/notes/`.

- **N1. Annotation undo is in memory, per reader session.** `AnnotationSession` keeps, per gesture, the before / after
  row images of every annotation row it touched (a sticky note with its strokes); undo / redo first check that each
  row is still as the step left it, else `conflict` «Otro cambio impide deshacer» / «… rehacer» and the step is dropped
  (LibretaCore's rule). The history is not persisted: «⌘Z undoes annotation actions of this reader session».
- **N2. Notes notebook creation.** The first sheet creates the notebook with its D47 id through LibretaCore
  `createNotebook(id:title:cover:paper:firstPageId:)` (an additive A11 API). If a stale notebook with that id exists
  (trashed, or left by a crash) it is purged first. Later sheets are inserted before the first live sheet with a
  greater `position` (so equal positions keep creation order).
- **N3. Sends.** «Enviar notas a Libreta» (`Scope.changed`) sends every non-empty sheet with its stable key (D40);
  `Scope.all` (CLI `--all` / `--copy`) and `Scope.copies` send copies (key + `:<send id>`). The send id is derived (the
  D47 encoding of sha256("lecturas-notebook:derived:send:<book sha256>:<time>:<number of earlier sends>")), and so
  are the reference elements' ids (seed `ref:<page id>:<send id>`) and the page package's page id, so a package is byte-identical in both
  cores for the same library state and clock. Reference elements get `zKey` after the page's top element and the send
  time as timestamps. Item order is page order; Libreta's `items` keys are those of `ArchiveAppend` (no index field).
- **N4. Page packages are not byte-pinned.** «Enviar página actual» composes the page with CoreGraphics (Apple) or
  `PdfComposer` (Android), whose PDF bytes differ; its JSON shape is tested, not pinned. Pages taller than 2000 pt
  with the band are scaled down uniformly (D35's clamp). The EPUB variant takes the app's composed PNG (band included)
  and its size in points.
- **N5. Reference corners** use the elements' stored bounds and touch counts as an intersection (closed rects).
- **N6. Sticky icon margin.** «16 pt inside the nearest side edge» is the icon's outer edge: the centre is 27 pt from
  that edge. Icons stack per side only among margin icons (D31).
- **N7. `.elementsOnly` allows in-place page changes.** Paper and bookmark changes of an existing live page (same
  notebook and sort key) are allowed in an `.elementsOnly` session; adding, deleting, moving or duplicating pages is
  refused with «Esta sesión solo cambia el contenido de las páginas».
- **N8. Annotated PDF details.** Highlights without quads (no positioned text) are left out; marker strokes and sheet
  strokes draw their outline in an appearance stream in user space (`/BBox` = `/Rect`, ExtGState per alpha, multiply
  for the marker); ink notes add a `/Stamp` with the ink at half size beside the icon, towards the page's centre,
  kept on the page; `/FreeText` has `/BS << /W 0 >>`. The redraw fallback is also used when A10's page count differs
  from the book's. Nothing to export → «El libro no tiene anotaciones para exportar».
- **N9. Conformance paths.** The notes pins live under `conformance/notes/` (`pure.json`, `scenarios/annotations.json`,
  `scenarios/sheets.json`, `libreta/*.libreta`, `pdf/annotated*.{json,pdf}`, `files/`, `archives/notes.lecturas`); the
  SPEC's `libreta/` and `pdf/annotated-*` names refer to these.
- **N10. Reconciliation reports** kinds `sheet-deleted`, `sheet-missing-page`, `sheet-orphan-page`, `orphan-notebook`,
  `sheet-missing-notebook`, `sheet-order` through `lecturas check`; every CLI write command reconciles first with
  repair. Pages of soft-deleted sheets are not orphans.
- **N11. CLI.** `annotate delete <id>` (any annotation or sheet; sheets are purged at once), `annotate sheet
  --no-reference --seed`, `export --notes --sheet <id>… --copy`, `export --notes-pdf --sheet <id>…`; file names
  «<stem> (anotado).pdf», «<stem> (notas).pdf», «<stem>.libreta».

### Kotlin core, round 1 (2026-12-11)

- **K1. Sheets wait for LibretaCore A10–A13 in Kotlin.** The Android core cannot yet write `.libreta` packages,
  annotated PDFs or notes PDFs, nor import a notebook with its ids kept, because those need LibretaCore's object index
  (A10), `exportPages` (A11), id-keeping import (A12) and `purgeNotebook` (A13) in Kotlin. Until they exist, importing a
  `.lecturas` with sheets and exporting a book that has sheets both fail with `invalid` «Las hojas de notas todavía no
  se pueden exportar ni importar en Android». Nothing is silently dropped. The rest of the archive format is
  byte-identical to Swift.
- **K2. `Format` reader helpers.** Swift extends `Format` in the reader. Kotlin keeps them in a separate
  `ReaderFormat` object, and `chapterLabel` returns a `Pair(full, short)`. The same rules apply and are pinned by
  `reader/format.json`.
- **K3. Kotlin names.** Kotlin names avoid clashes with the supertype's members. `Locator.page` → `pdfPage`, and the
  same for `HighlightAnchor`. Swift's `AnnotatedPDF` is `AnnotatedPdf`. The JSON keys are unchanged.
- **K4. Platform images (D7).** Page rasterising and image decoding sit behind `PageRasterizer` / `ImageDecoder`. The
  JVM tests use `FakeImages`, a fixed JPEG with mean colour `#808080`, so cover JSON is deterministic. Image pixels are
  not part of conformance.
- **K5. Explicit gap.** `ReaderNotesConformanceTest.coverage` asserts the exact list of reader fixture functions that
  Kotlin does not evaluate yet. `make conformance-kotlin` fails if any test was skipped, so the Swift CLI cross-checks
  always run there.

### Kotlin core, round 2 (2026-12-11)

- **K6. Reader and import ported.** The importer, indexer, XML reader, EPUB package, sanitizer and book, PDF book,
  selection, anchors and in-book search now run in Kotlin, and every `reader/*.json` function passes there (the
  `coverage` list of K5 is empty). Kotlin names: `PdfBook`, `EpubBook`, `EpubPackage`, `EpubSanitizer`,
  `HighlightAnchors` (the selection builders and EPUB re-anchoring that Swift puts on `HighlightAnchor`); ranges are
  `IntRange` in Kotlin, `[from, to)` pairs in function arguments.
- **K7. Import cross-check.** Kotlin's import of the synthetic fixtures is compared with `lecturas add` on the same
  files (statuses, labels, errors, books, searches). Ids and clock readings are random or process-dependent, and the
  mean colour of an image cover comes from the platform decoder (K4), so those fields are left out of the comparison.
- **K8. Large PDFs on Android.** LibretaCore's Kotlin reader has no random-access source yet (A9), so the Android core
  reads a PDF whole before parsing it. The 2 GiB / 10 000-page limits are the same as Swift's, but a PDF must also fit
  the heap. This lasts until A9 exists in Kotlin.

### macOS app, round 1 (2026-12-11)

- **M1. Perf configuration.** `make perf-ui` builds a third configuration, `Perf`: Release optimization, no sandbox,
  `PERF_UI` defined so `LECTURAS_HOME` is honoured as in Debug. `Release` (`make install-app`, the store build) stays
  sandboxed and always uses the default library. This way the perf budgets are measured on optimized code without
  giving the installed build a library override.
- **M2. UI-test settings domain.** Every XCUITest launch sets `LECTURAS_UI_TESTING=1`, and the remembered per-device
  settings then live in the `dev.lecturas.Lecturas.uitests` defaults domain. `LECTURAS_UI_TEST_FRESH=1` clears that
  domain on a test's first launch. The Debug app shares its bundle id with the installed app, so without this a test
  run would change the user's own settings.
- **M3. D42 additions.** In test mode, `LECTURAS_TEST_NO_LIBRETA=1` makes the launcher report Libreta missing, which
  is how CA14's dialog is tested. With neither that variable nor `LECTURAS_LIBRETA_APP` set, the hand-off is recorded
  and reported as done. `LECTURAS_TEST_LIBRETA_HOME` is refused unless it is under the temporary directory.
- **M4. App-side file names.** `FileNaming.fit` is internal to the core. The app builds its export names with its
  own `AppFileName.make(stem, ext:)`, which uses the same 200-byte cap and `FileNaming.sanitize`. No core API was
  added.
- **M5. Keys outside SwiftUI.** The library and reader keys (Focus arrows, grid columns, Space tap vs. hold, PgUp/PgDn,
  Home/End, the Esc order) go through an `NSEvent` local monitor (`MacKeyRouter`). The monitor stands aside while a
  text field, a sheet or a modal has the keyboard. Menu shortcuts stay in `LecturasCommands`.
- **M6. «Leer» → first page.** The open budget (CA16) is measured from the click on «Leer» to the first page
  bitmap on screen, not to the reader model being ready.
- **M7. Tag «Crear».** The ficha offers «Crear «X»» only when no existing tag has that key or starts with it. When
  one does, the existing spelling is offered instead (CA18).

### Kotlin core, round 3 (2026-12-11)

- **K9. Notes writes in Kotlin.** Annotation writes with undo, the notes notebook (sheets, papers, references, sends)
  and `.libreta` packages now run in Kotlin, on additive LibretaCore Kotlin APIs (`Senders.kt`: `exportPages`,
  `createNotebook`, `idIsTaken`, `purgePages`, `purgeNotebook`; a frame on `PdfComposer` layers). This replaces K1's
  refusals, except one: merging a `.lecturas` with sheets into a book that already has a live notes notebook needs
  A11's `appendPages`, which Kotlin lacks, so it is still refused with `invalid` rather than losing notes. Importing
  such an archive as a new book keeps its sheets.

### Android app, round 1 (2026-12-11)

- **AN1. Annotated PDF on Android.** «PDF con anotaciones» is each original page with a vector overlay (highlights,
  marker strokes, sticky-note icons and texts) drawn with `android.graphics.pdf.PdfDocument` and stacked by
  LibretaCore's `PdfComposer`. It is a new file, not the original bytes plus annotation objects, until LibretaCore A10
  exists in Kotlin; CA17 is therefore met on Mac and in the core only.
- **AN2. Wet marker ink.** While a marker stroke is drawn it shows with normal alpha on the front buffer; once
  committed it is drawn with the multiply blend like every stored stroke.
- **AN3. No marker on EPUB yet.** On EPUB pages the marker says «todavía no disponible»; highlights, sticky notes and
  bookmarks work.
- **AN4. No Lazo in sheets yet.** The sheet tools are Bolígrafo, Lápiz, Resaltador, Goma and Texto.
- **AN5. Paginator handshake.** The EPUB paginator's setup is a promise; the app polls its result through
  `window.__lp` with `evaluateJavascript` instead of exposing a JavaScript interface to book pages.
- **AN6. Sticky-note icons** are 22 page points (PDF) / 22 CSS px (EPUB).
- **AN7. Opening at a place is reading there.** Opening the reader at a search hit or a reference saves that page as
  the reading position, like turning to it.
- **AN8. Test libraries on the device.** Instrumented tests point the app at a throwaway library under its cache
  (`LecturasApp.useHome`); the app's real `files/lecturas` is never touched by tests. `make seed-wst-android` copies a
  seed library into `files/lecturas` on the emulator only.

### iPad app, round 1 (2026-12-11)

- **P1. One input layer for every drawable surface.** SwiftUI gestures cannot tell the Pencil from a finger, so the
  page, the EPUB overlay, the sheet, the calco and the sticky ink canvas each host a UIKit touch surface that applies
  the touch policy (Pencil = tool unless Mano; finger = navigate unless «Anotar con el dedo», D29), palm rejection
  (D28: 300 ms, 40 pt) and the multi-finger taps (D30) before the shared handlers see the gesture. A tap is ≤ 8 pt and
  ≤ 0.5 s; a double tap (zoom) is ≤ 0.3 s apart within 40 pt and only for navigating contacts.
- **P2. The chrome toggle waits.** On iPad a single tap toggles the bars after 0.3 s, cancelled by a second tap, so a
  double-tap zoom never flashes the chrome. Mac unchanged.
- **P3. Notes below the book in portrait.** The bottom panel starts at 50 % of the height, resizable 35–70 %
  (remembered per device); in compact width (Split View) the side panel is a sheet and the top bar keeps only icons.
- **P4. «Cambiar a goma»** (Pencil preferred action) toggles Marcador libre's eraser while Marcador libre is the tool;
  with any other book tool it switches to the previous tool (the book has no general eraser). On a sheet it toggles the
  sheet eraser.
- **P5. Exports on iPad.** `.lecturas`, the annotated PDF and the notes PDF go to the share sheet (which includes
  «Guardar en Archivos»); the `.libreta` package of CA14 opens «Guardar en Archivos» directly.
- **P6. Open-in semantics.** The send to Libreta is recorded (channel `share`) only when another app received the
  file; dismissing the open-in menu is a silent cancel (no dialog, nothing recorded). When no app can open it, CA14's
  dialog appears.
- **P7. Pencil in the simulator.** The simulator cannot synthesize Apple Pencil touches: Debug builds honour
  `LECTURAS_UI_TEST_TOUCH_KIND=pencil` (finger touches on the input surfaces become Pencil touches) and
  `LECTURAS_UI_TEST_FINGER_ANNOTATES`. Release builds ignore both. CA4 and CA7 run with Pencil touches, CA5 with
  «Anotar con el dedo» (D53); D28 is covered by the recorded Pencil + palm replay in the logic tests.


### Core review fixes, round 1 (2026-12-11)

Both cores unless marked; pinned in `conformance/` where both implement them.

- **R1. Linear recovery pass.** EPUB XHTML recovery keeps per-name counts of open elements, so an end tag that matches
  nothing is dropped without scanning the stack, and attributes are de-duplicated with a set. When the output would
  exceed the strict parser's limits (`XMLReader.maxAttributes` 256 on one element, `maxDepth`), the chapter becomes the
  placeholder at once. `hostile/pila.epub`, `pila-profunda.epub`, `atributos.epub`.
- **R2. CSS escapes.** Before the CSS allow-list runs, escapes that stand for ASCII letters (`\75 rl`, `u\72l`,
  `@\69mport`, `\i`) are decoded outside comments and strings, so they cannot spell a blocked function or at-rule.
  Other escapes (`.\31 0`, `.a\:b`) are kept. `reader/sanitize.json`.
- **R3. Search: recency path.** With more than 5 000 matching units (D15's recency order) the core reads the matching
  rowids once, walks the books in recency order (opened desc, never-opened last, added desc, id) through the
  `(book_id, unit)` index until it has enough units, and makes snippets only for those, by rowid ranges (a
  `rowid IN (…)` list re-runs FTS5's prefix setup per value). Order and results are those of D15; 500 books: worst
  median 49 ms (was ~500 ms). `make e2e-perf` now defaults to the SPEC's 500 books.
- **R4. Hostile corpus.** `conformance/hostile/` (written by `scripts/corpus/make-hostile.py`, deterministic) is
  imported by both runners, each file into an empty library within 20 s, with the recorded status and label
  (`hostile/expected.json`); nothing is written outside the library.
- **R5. Weak embedded titles and junk authors.** An embedded title that is one word of capitals («SCAN», «DOC») is
  replaced by the file-name title when the file name parses with an author. «Desconocido», «Autor desconocido»,
  «Unknown author», «Sin autor», «Anonymous» are junk authors; «Anónimo» is kept (a real attribution in Spanish
  letters). `pure/metadata.json`, `pure/naming.json`.
- **R6. Surnames.** File names use the surname with its particles (`de`, `van`, `von`, `da`, `al`, …); corporate
  authors («… Press», «… Team», «Universidad …») keep the whole name; three words without an initial take the last
  two (Spanish double surname: «Gabriel García Márquez» → «García Márquez»).
- **R7. Cover heuristic.** A first page is the cover when it has ≤ 400 letters and an image covering ≥ 50 % or ink
  covering ≥ 40 % (vector covers: the page rasterized at 48 × 64 on white, pixels with a channel < 232), or ≤ 1 200
  letters and an image covering ≥ 95 % (full-page scans with a text layer). Android's `PageRasterizer.inkCoverage`
  defaults to null (no ink probe) until the app's rasterizer implements it.
- **R8. Generated cover titles.** A title layout whose lines leave an orphan (a line of ≤ 3 clusters without a space)
  takes the largest size without one; a title that only fits by breaking words tries every size before the smallest
  size with an ellipsis. A single compact author keeps the full name when it fits. `covers/layout.json`.
- **R9. Selection stays in its column.** A point between lines picks the line whose vertical extent contains it; on
  a two-column page a line of the other column at the same height does not win over the nearest line above or below
  in the point's own column (lines of another column with `dx == 0` within 1.5 line heights). `reader/selection.json`.
- **R10. File names in NFC.** Book files are created and renamed through `rename(2)` with NFC bytes (Foundation's
  URL APIs decomposed them on APFS). `check` reports «El nombre guardado de «…» no es el de la base (NFC)» (kind
  `file-name-form`) and `--repair` renames. Swift only: on Android `java.io.File` writes the built name's bytes as
  they are (already NFC, `filename.build`).
- **R11. Damaged EPUBs.** An EPUB whose every linear spine item is unreadable (bad data or placeholder) fails with
  «El EPUB está dañado». An EPUB without text is «Cargado · sin texto» (never «escaneado», which is for PDFs).
- **R12. References fit one line.** A sheet's reference is cut to the 276 pt it may use at Inter Medium 9: the title
  gets «…» and keeps « · p. 47» / « · <capítulo>»; if even that does not fit, the whole text is cut. `notes/pure.json`.
- **R13. CLI.** Human errors read «Error: <mensaje>» with the hint indented below (JSON unchanged); `import` and `add`
  of a single file keep the `{"results": […]}` shape in JSON and exit with the error's code; sizes are human («812 KB»,
  «37,3 MB»); `list --sort` takes accents and case («año», «AÑO», «ano»); a book reference may give its words in any
  order across title and author («agua paz»). `annotate highlight --text` matches whole words. `.lecturas` rows are
  validated like the write paths (highlight text ≤ 4 000, note and sticky text limits). `cover --png <out>
  [--width px]` draws the cover as the apps do (fonts from `LECTURAS_FONTS`, `<prefix>/share/lecturas/fonts` that
  `make install` fills, or the source tree).
- **R14. Annotated export of restricted PDFs.** Encrypted PDFs are exported by redrawing every page, which drops
  their encryption and permissions; when the PDF does not allow printing the export is refused with «Este PDF no
  permite imprimirse, así que no se exporta con anotaciones» (the `.lecturas` package and the notes still export).
  Swift only (Kotlin does not export annotated PDFs yet).
- **R15. Android: PDFs larger than the heap.** LibretaCore's Kotlin reader holds a whole PDF in memory (A9), so the
  Android core refuses a PDF larger than a third of the heap with «El PDF es demasiado grande para este dispositivo»
  (import, indexing, reader and page packages) instead of failing with OutOfMemoryError.
- **R16. Backup.** The user asked (2026-12-11) for a backup-only service so books can be recovered on a new device.
  It is a proposal in docs/RFC.md («Propuesta: respaldo de libros», pending approval); nothing in v1 changes and the
  zero-network rule stands until it is approved. It depends on Libreta's decision about carrying a notebook's link in
  `.libreta` exports (Libreta SPEC, «Implementation decisions»).

### Android review fixes, round 1 (2026-12-12)

- **AN7 (amended). Opening at a place follows D21.** Opening the reader at a search hit or a reference is a jump: when
  the book has a stored position elsewhere, «‹ Volver a …» offers it and the new place is saved only after a
  sequential turn or 30 s there. A book with no stored position saves the place it opened at (as on Mac). The jump
  rule is D21's: every jump (link, hit, reference, TOC, bookmark, «Ir a la página») shows the pill, whatever its
  distance; only the scrubber's moves of 1–2 pages are not jumps.
- **AN9. In-book search without a second copy.** The search in the book uses the reader's open PDF. While the reader
  has not opened it (or could not: R15), a PDF that is already indexed is searched in the index only — hits carry
  their page label, and their rectangles come when the page is shown — instead of opening a second copy of the file.
- **AN10. Reading settings on Android.** Ajustes (from «⋯» in the library) holds «Scroll continuo», «Anotar con el
  dedo» (D29), «Páginas PDF oscuras en modo oscuro» (D24, also in the reader's «Más opciones» as «Página oscura»),
  Notas Panel/Calco; categories and tags (rename, merge, delete, «Borrar las etiquetas sin libros»); Datos
  («Exportar toda la biblioteca…» writes one `<archivo>.lecturas` per book into a folder chosen with the system
  picker, with progress and «Cancelar»; «Importar .lecturas…», «Importar una carpeta…», «Revisar biblioteca», space
  used); Acerca de with the licences. D24 on Android is a colour matrix (invert, then hue rotated 180°) on the page
  bitmaps; highlights are drawn normal at 35 % on dark pages.
- **AN11. Calco on Android.** The calco sheet is registered with the PDF page under it at any zoom, pan or slide.
  Fingers on the calco drive the page (turn, pinch, pan) and the sheet follows; the pen writes, or under Mano drags
  the sheet (D36).
- **AN12. Focus covers on Android.** The 3D side covers use a camera distance of 900 CSS px (Compose's
  `cameraDistance` is in 72-dpi units of raw pixels: `900 × density / 72`), and the cover shrinks so «Leer» and
  «Ficha» stay above the fold on short screens.

### Core review fixes, round 2 (2026-12-12)

Both cores unless marked; pinned in `conformance/` (both runners) where noted.

- **CR1. «Sin texto» books are not text hits.** The text pass of `Search.run` (and its recency path, R3) skips books
  with `text_state = none`; their rows stay (step 7 of «Import») and they are found by metadata only.
  `scenarios/indexing.json`, `LecturasCLITests.testReviewRound2`.
- **CR2. Rejected files have their own count.** The batch header adds « · r rechazado(s)» when some file was rejected
  (not a PDF or EPUB, protected PDF, DRM EPUB); rejected files no longer count as «falló»:
  «3 archivos · 2 cargados · 0 omitidos · 0 fallaron · 1 rechazado». `pure/format.json` (`format.batchHeader` takes
  `rejected`). System errors (Foundation's `CocoaError`, POSIX `errno`) are written in Spanish everywhere a message
  quotes them («No se puede leer x.lecturas: el archivo no existe»; `SystemErrorText` in Swift).
- **CR3. Cover hyphenation and short titles.** (Amends R8 and «Layout» of «Generated covers».) A word wider than the
  line is broken only after every size failed without breaking, at the last **Spanish syllable boundary** that fits
  (`SpanishHyphenation`: vowel groups never split; one consonant goes with the next syllable; of two, an inseparable
  pair — `pl pr bl br cl cr dr fl fr gl gr kl kr tr ch ll rr` — goes together, otherwise they split; of three or more,
  the last two go together when inseparable, else the last one; `tl` splits, as in Spain; ≥ 3 clusters before a break
  and ≥ 2 after; words with letters outside a–z/ñ, or digits, have no syllable breaks). The sizes are tried twice:
  first breaking only at syllables, then, if no size works, also at the last cluster that fits (the old rule), and
  last the ellipsis. A title of one or two segments of ≤ 8 clusters each tries two larger sizes first: 150 and 135
  (full) or 165 and 148 (compact). `covers/layout.json` (`cover.hyphenation`, and new layouts).
- **CR4. `add` lists each file once.** Without a terminal (pipes, tests) `lecturas add` prints only the final table;
  on a terminal it shows one progress line on stderr, rewritten in place and cleared before the table.
- **CR5. `annotate` in both orders.** The SPEC's `lecturas annotate <libro> highlight …` (book first) and the parser's
  `annotate highlight <libro> …` are both accepted: a book given before a kind is moved after it.
- **CR6. Library scenarios.** `conformance/scenarios/` holds the SPEC's library scenarios as JSON steps over a fresh
  library (synthetic inputs in `scenarios/files/`, written with the step lists by `scripts/corpus/make-scenarios.py`):
  `import`, `naming`, `tags`, `categories`, `filters`, `search`, `indexing` and `cli_refs` (`BookRef.resolve`). Outputs
  are recorded from Swift (`LibraryScenarioTests`) and run by Kotlin's `LibraryScenarioTest`, normalized: ids →
  `@idN` in order of first appearance, `…At` times → `@t`, paths → NFC file names, image-cover colours → `@color`.
  The SPEC's other scenario names are pinned where their data lives: `annotations` and `sheets` in
  `notes/scenarios/`, `sends` in `notes/libreta/*.libreta` (byte-identical packages), `exchange` in
  `archives/basic.lecturas` and `notes/archives/notes.lecturas` (round trips) and the Swift CLI cross-checks.
- **CR7. CLI golden JSON (CA12).** `LecturasCLITests.CLIGoldenTests` runs a fixed session of every command with
  `--json` (`LECTURAS_CLOCK` fixed) and compares exit code, stdout and stderr with `Tests/LecturasCLITests/Golden/
  commands.json`, normalized as in CR6 (plus `@sha256` for exported archives, whose ids are random).
- **CR8. Android: PDFs of any size (amends R15).** LibretaCore Kotlin now reads PDFs at random (A9: a file source with
  a 16 × 256 KiB cache, lazy stream bytes), so the Android core opens, indexes, searches and highlights PDFs larger
  than the heap; the «demasiado grande para este dispositivo» refusal is gone from the core. Books an older build
  marked `failed` for that reason stay so until «Reintentar».
- **CR9. Android: sheets merge into a live notebook (amends K9).** Importing a `.lecturas` with sheets into a book
  whose notes notebook is live appends the archive's pages with `appendPages` (A11, ids kept when free), adds the
  sheet rows and realigns the notebook to the sheet order, as Swift does. The notes `OperationLog` uses A13's
  `elementsOnly` scope.
- **CR10. `.libreta` link.** Lecturas' `.libreta` exports carry Libreta's `link` object (Libreta SPEC «Implementation
  decisions», implemented in both LibretaCore ports), so a notebook exported and imported elsewhere keeps receiving
  sends from Lecturas (R16's dependency is met; the backup proposal itself is unchanged).
- **CR11. Deferred on Android: annotated PDFs, notes PDF and `check()`.** They need LibretaCore A10 (the object index
  and incremental writer) in Kotlin, whose Libreta-side conformance (`pdf/objindex.json`) does not exist in either
  runner yet; with them, the Kotlin runner would add `notes/pdf/*` and `notes/scenarios/sheets.json`. Until then the
  app exports «PDF con anotaciones» its own way (docs/ANDROID_NOTES.md «App»). Libreta's `scenarios/export_pages.json`, `import_policy.json` and `purge.json` are also deferred:
  those A11/A12 paths are pinned through Lecturas' byte-identical `notes/libreta/*.libreta` packages and
  `NotesWritesTest` (both cores).

### Apple apps review fixes, round 2 (2026-12-12)

macOS and iPadOS (the Android reader follows its own notes). Taken after the user's iPad Air 11" feedback.

- **AR1. Interactive page turns (amends «Page curl is not used: a 200 ms slide»).** In page-by-page mode the page
  follows the finger, the Pencil under Mano, the mouse and the trackpad's two-finger swipe, with the neighbouring
  page beside it; on release it turns when the drag passed 40 pt or was flung faster than 300 pt/s towards a
  neighbour, and settles back otherwise (a fling against the drag cancels it). The settle is a damped spring (response
  0.38 s, damping 0.88) that starts at the gesture's velocity; beyond the first and last page the page rubber-bands
  (coefficient 0.55). Keys and edge taps slide the same way; a second turn while one slides
  finishes the first at once. EPUB: within a chapter the web view scrolls with the drag (the next screen page is the
  next CSS column); towards another chapter the page rubber-bands and the release loads it. Reduce Motion turns
  without movement. **«Pasar página»** in Ajustes → Lectura: «Deslizar» (default), «Curvar» (iPad only: the system
  page curl, `UIPageViewController`, PDF at 100 %) and «Scroll» (the continuous mode). Zoomed in, drags pan as before.
- **AR2. Width-driven layouts.** Every sheet and bar reads the width it gets, never the device: the import batch puts
  its file list beside the ficha from 900 pt and above it (collapsible, «Ver archivos») below; the ficha has two
  columns from 640 pt; Ajustes keeps its sidebar from 620 pt (section chips below); the library header is full from
  760 pt (compact: logo, search, view toggle, «+», gear); the chips row is one row from 700 pt (else the tag controls
  get their own row). On iPadOS 18+ sheets use page sizing. Icon buttons have 44 pt targets on iPad.
- **AR3. Notes sheet fit.** The sheet in the notes panel takes the panel's width at the paper's ratio and scrolls
  vertically; «Ver la hoja entera» (the sheet's menu, remembered) fits the whole sheet in the panel instead.
- **AR4. Sticky card on iPad.** The open note is a card over the page area (never over the bars or the scrubber),
  beside its icon (right, else left), vertically centred on it and clamped with a 12 pt margin; it scrolls when
  taller than the area. Typing a note without ink hides the empty ink area.
- **AR5. EPUB layout fixes (Apple apps).** An image-only chapter (a cover) drops its wrappers' margins and fits one
  page (no blank first page), an SVG cover keeps its ratio, a chapter's trailing margin opens no empty page, and the
  scrollable width is a whole number of pages (WebKit left the body's right padding out, so a chapter's last page
  showed shifted one margin sideways). After a size change (rotation, Split View, notes panel) the reader returns to
  the text at the top of the page, not to the same page number.
- **AR6. Small wording.** iPad tool hints say «Tocá…» (Mac: «Hacé clic…»), with a short form when the row is narrow;
  the Libreta banner says «Libreta agrega lo que le falte» when nothing is new (Libreta may have to recreate the
  notebook).

### Core review fixes, round 3 (2026-12-12)

Both cores and the CLI unless marked; pinned in `conformance/` (both runners) where noted.

- **RC1. Junk XMP authors.** A PDF's author is chosen from Info `/Author` and XMP `dc:creator` after dropping junk
  names from both (`AuthorList.isJunk`, which already knew the creator tool and «Administrator», «Desconocido»…): XMP
  names win, joined «, », except that a single one-word XMP name («Addison») loses to an Info author of two or more
  words («Hwei P. Hsu»); with no usable XMP name, the Info author. `pure/metadata.json` (`metadata.pdfAuthor`).
- **RC2. Kotlin: annotated PDFs, `check()` and reconciliation (amends CR11 and AN1).** LibretaCore Kotlin's A10
  (`PdfObjectIndex`, `PdfObjectWriter`) carries Swift's D43 incremental update: `AnnotatedPdf` writes the same objects
  byte for byte (`notes/pdf/annotated.json`, `annotated-*.pdf`, `annotated-table.pdf` with sheets). Files A10 does not
  verify, and encrypted ones, are redrawn: Swift with CoreGraphics, Kotlin with every original page kept by
  `PdfComposer` under an overlay page that draws the same annotations as vectors (neither is byte-pinned; printing
  forbidden → `invalid`, R14). `Library.check(deep, repair)`, `CheckProblem` and `NotesNotebook.reconcile`
  (`NotesReconcile` in Kotlin) are ported; `notes/scenarios/sheets.json` runs in both runners. The Android app's
  «PDF con anotaciones» is the core's file. The notes PDF stays each platform's painter (D37/N4).
- **RC3. Ink on Android and the cover facts.** The app measures the R7 ink probe with `PdfRenderer` (AN13).
  `conformance/pdf/facts.json` pins the cover step on six synthetic first pages (photo cover, title over an image,
  text-only title page, scanned page with an OCR layer, blank, vector-only cover; `scripts/corpus/make-pdf-facts.py`):
  letters, image coverage, whether ink is needed, Swift's ink and the decision. The JVM runner checks everything but
  the ink, which it takes from the case; the instrumented `CoverInkTest` checks the app's ink within 0.05 and the
  decision. The empty `conformance/epub/` and `conformance/libreta/` folders are gone.
- **RC4. Quoted phrases.** Balanced quotes typed by the user — `"…"`, «…», “…”, „…“ — make exact FTS phrases
  (`"t1 t2"`), ANDed with the loose terms; with a phrase there is no all-terms fallback pass (an unbalanced quote is
  ignored, as before). Metadata and notes searches use the same query. `pure/search.json` (`search.ftsQuery`),
  `scenarios/search.json`.
- **RC5. EPUB text hits carry their chapter.** `TextHit.chapter` (JSON `chapter`) is the first outline entry of the
  first two levels whose target is in the hit's spine item, else the chapter at the item's start (a target with a
  fragment starts after offset 0, so the start alone named the previous chapter). Human `search` prints it with
  `Format.chapterLabel` («Cap. 2 · La travesía»), «sección N» without an outline (it printed «cap. unit+1»).
  `scenarios/search.json`, `LecturasCLITests`.
- **RC6. CLI on EPUBs.** `annotate highlight <epub> --spine S --text T [--offset N]` highlights the first `T` at or
  after body offset `N` of spine item `S` (the D32 rules apply; not found → `not-found`); `sticky`, `bookmark` and
  `sheet` take `--spine`/`--offset`; `annotate progress --spine S [--offset N]` stores the locator with its progression
  and chapter. `export <epub> --page` is refused with a hint: an EPUB's current page is a screen image, exported with
  `export <libro> --image <png> [--size ancho,alto]` (LibretaPackage's `.image` scope; default size = PNG pixels / 2).
- **RC7. Compact cover authors (amends the compact author block of «Generated covers»).** One author: the full name
  if it fits, else the surname, a corporate name whole, else the last word; several: surnames joined « · » (from four
  on, the first and « ET AL.»), else their short forms, else fewer names and « ET AL.»; whatever is still too wide
  drops trailing whole words (and a dangling «·», OF, THE, FOR, DE, DEL, LA, LAS, LOS, Y, &, AND) and ends in «…»,
  never mid-word unless a single word does not fit. A title line never starts with a lone dash: « — » is kept with
  the word before it. `covers/layout.json`.
- **RC8. Corporate names.** A name is corporate when it has a corporate word (now also media, books, comics,
  entertainment, software, labs) or three or more words with «of», «the» or «for» after the first («Wizards of the
  Coast»); such names are never cut to a surname. `pure/naming.json`.
- **RC9. Author separators.** Author fields are cleaned of leading and trailing «;», «,», «/» and spaces
  (`MetadataRules.cleanAuthor`, `metadata.authorClean`); splitting a list on «;», « & », « y », « and » and «, »
  keeps bracketed groups whole («Pérez (ed.; trad.)»). `pure/naming.json`, `pure/metadata.json`.
- **RC10. CLI polish.** With `--json` the process's file descriptor 2 goes to /dev/null and our lines go to a
  duplicate of it, so stderr holds only the JSON error line (CoreGraphics' «PDF has logged an error» is gone). Human
  `check` names kinds in Spanish (`CheckProblem.kindLabel`: «Archivo de más», «Falta el archivo», «Hoja sin página»…;
  `--json` keeps the kinds). `annotate help [<kind>]` is ArgumentParser's help (CR5's reordering no longer swallows
  it). `import` indexes the books it adds, like `add --index now` (`--index later` skips it; a failed index leaves the
  import standing).
- **RC11. EPUB authors.** The OPF's authors are the `dc:creator`s with role `aut` or none; an unrefined
  `<meta property="dcterms:creator">` list wins when present (Building Microservices: `Newman, Sam;` → «Sam Newman»).
  Each is split on «;» outside brackets, cleaned (RC9), and «Last, First» is inverted to «First Last» when there is
  exactly one comma, each side has 1–3 words with one of them a single word, the part after the comma is not a suffix
  (Jr., Sr., II, III, IV, PhD, MD, hijo) and there are no brackets. `pure/metadata.json` (`epub.authorNames`).
- **RC12. Damaged PDFs.** A file that starts with `%PDF-` but cannot be opened (CoreGraphics; LibretaCore Kotlin's
  reader) fails with «El PDF está dañado» and the hint «Volvé a descargarlo, o guardalo de nuevo como PDF desde el
  programa que lo creó» (amends L10's wording; still «Falló», not «Rechazado»). No repair is attempted: rebuilding a
  cross-reference table would have to guess the catalog of files like the user's Halliday (a 40 MB PDF whose last
  `/Root` is not a catalog and whose page tree no reader finds; qpdf: «unable to find page tree»).
- **RC13. Tests and targets (amends the «Tests and Make targets» table, CA2 and CA16).** The iPad budgets of CA2 and
  CA16 are enforced by `make perf-ipad` (Release-optimized simulator build, GUI lock, `PadPerformanceUITests`); `make
  e2e-ipad` runs the logic and UI tests without them, and `e2e-ipad-air` / `e2e-ipad-all` repeat it on the iPad Air
  11" size. The «Performance budgets» line «`make e2e-ipad` (simulator, Debug, budgets checked)» reads `make perf-ipad`.

### Android review fixes, round 3 (2026-12-12)

- **AR1. EPUB viewport.** Every spine item gets `<meta name="viewport" content="width=device-width, initial-scale=1,
  minimum-scale=1, maximum-scale=1, user-scalable=no">`. It is injected last in `<head>`, so it wins over the book's
  own. Without it Android's WebView widened the layout viewport to several screens, and the page drawn was not the
  page the paginator measured (misplaced highlights, cut pages, a drifting position).
- **AR2. One EPUB locator.** The reading place is one anchor, the first visible character after a move the reader
  made. A re-layout puts back the page that holds the anchor and never moves the anchor. Re-layouts are: window
  size, chrome, rotation, density, «Aa» settings, and late reflows (images, fonts). Such a re-layout is not a
  sequential move (D21), so it saves no new place. A highlight is saved only when the shown page, the measured page
  and the scroll agree; otherwise the reader asks to mark it again.
- **AR3. Reader bars in compact height (amends «A tap in the central third toggles the chrome (bars slide away; the
  page grows)» for windows under 480 dp tall).** In phone landscape and split screen the bars float over the page
  and slide away with the chrome, and the page keeps the window's height. In regular heights the page still grows
  (the anchor keeps the place). The EPUB shows two columns under D22's rule (≥ 860 dp and ≥ 1.2× the height).
- **AR4. The notes panel leaves the book visible.** The notes panel below the page takes at most the window minus
  max(⅓ of it, 220 dp), whatever fraction was saved on a larger window.
- **AR5. EPUB sheet references follow the TOC.** A sheet's EPUB reference is the chapter of the book's own TOC. A
  book without one gives no reference (CA7), even though the Android reader lists spine sections in its outline.
- **AR6. Acceptance on Android.**
  - CA1 imports the `make corpus` files, generated at build time into the instrumented tests' assets.
  - CA9's canary listens on the host's loopback (the emulator's 10.0.2.2) during `make e2e-android`.
  - CA11 measures with `Paint` at 16× size (`measureText` returns whole pixels).
  - CA26's «after the banner» step commits as the banner's timeout does: with an accessibility client connected,
    Material keeps an actionable snackbar until it is answered.
  - `make perf-android` reports timings and enforces no budgets.
  - CA8/CA14 against an installed Libreta APK remain manual on Android.
