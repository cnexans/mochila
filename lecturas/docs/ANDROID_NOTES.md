# Android notes

The Android half of Lecturas lives in `android/`, a Gradle build. Its settings are in `settings.gradle.kts` and the
version catalog in `gradle/libs.versions.toml`. Libreta's Gradle build (`../../libreta/android`) is included as a
composite build, and its `:core` stands in for `dev.libreta:core`. LibretaCore's Kotlin port is used by path and never
copied. Lecturas opts in to Libreta's internal APIs with `@OptIn(LibretaInternalApi::class)`.

| Module | What | State |
| --- | --- | --- |
| `:core` | Kotlin/JVM port of LecturasCore, package `dev.lecturas.core` | partial (see «Port status») |
| `:app` | Compose UI (`dev.lecturas.app`), minSdk 34, no `INTERNET` permission | round 1 (see «App») |

Environment: `JAVA_HOME` is Android Studio's JBR (`/Applications/Android Studio.app/Contents/jbr/Contents/Home`) and
`ANDROID_HOME` is `~/Library/Android/sdk`. The make targets set both when they are unset.

## Make targets

- `make android` builds the debug APK and runs the JVM tests of `:core` and `:app`, plus the emulator-lock self-test.
- `make e2e-android` creates the AVD `lecturas_e2e` if it is missing (`app/scripts/create-avd.sh`, from
  `libreta_e2e`'s system image), makes the Swift-CLI fixture (`app/scripts/make-cli-fixture.sh` →
  `app/build/cli-fixture/fixtures/cli.lecturas`, an androidTest asset), runs the unit tests, then the instrumented
  tests through `app/scripts/with-emulator.sh` (headless, cold, port 5586, inside `/private/tmp/lecturas-android.lock`,
  killed afterwards; evidence in `e2e-artifacts/android/<time>/`). Last, the round trip: the export that
  `CrossPlatformTest` leaves in the test output must equal the CLI fixture byte for byte, and the CLI's own import and
  re-export of it must too.
- `make e2e-android-only ANDROID_TEST_CLASS=dev.lecturas.app.ManoTest` runs some instrumented tests alone.
- `make seed-wst-android` builds a stratified `SEED_COUNT` (default 40) subset of `~/wst-mirror/library` with
  `scripts/seed-wst.sh` (read-only; a temporary `SEED_HOME`), boots the emulator, copies that library into the app's
  `files/lecturas` (`app/scripts/seed-emulator.sh`) and saves screenshots to `e2e-artifacts/android-seed/`. The
  emulator's data partition is temporary, so the seed lasts one boot; the temporary library is removed.
- `make perf-android` runs `PerfTest` on the emulator and prints `android-perf.json` (import, launch → Focus,
  opening a book, turns). It is informational: there are no budgets, because an emulator is not a device.
- `make android-core` compiles and tests `:core` on the JVM. The cross-checks with the Swift CLI are skipped.
- `make conformance-kotlin` builds the Swift CLI (`swift build --product lecturas`) and runs `:core:test` with
  `LECTURAS_CLI` pointing at it. It fails if any test was skipped. `make conformance` runs it after the Swift runner.

Every run goes through `scripts/with-temp-homes.sh`, which sets `LECTURAS_HOME` and `LIBRETA_HOME` to fresh temporary
directories and removes them afterwards. The tests also make their own library roots under Gradle's `temporaryDir`.
Tests never open the user's libraries or wst.

## Tests (`android/core/src/test`)

- `ConformanceTest`:
  - `pure`: every file in `conformance/pure/`.
  - `covers`: `covers/hash.json` and `covers/layout.json`.
  - `schema`: a fresh `lecturas.db` compared with `schema.json`.
  - `archive`: `archives/basic.lecturas` is imported and then exported byte-identical.
  - `hostile`: every file of `conformance/hostile/` imported into an empty library within 20 s with the status and
    label of `hostile/expected.json`; nothing written outside the library (SPEC R4).
- `HardeningTest` (review round 1): the search recency path (order and snippets with more than 5 000 matching units,
  R3) and a PDF larger than the old heap limit read at random (index, in-book hits with quads, positioned text; CR8).
- `LibraryScenarioTest` (review round 2): every file of `conformance/scenarios/` (import, naming, tags, categories,
  filters, search, indexing, cli_refs) on a fresh library, compared with the Swift recording after normalization
  (CR6).
- `ReaderNotesConformanceTest`:
  - `reader`: every file of `reader/*.json` over the committed fixtures in `reader/files/` (PDF positioned text, size,
    outline, links, page labels; selection, anchors and re-anchoring; outline.current; EPUB spine, outline, sections,
    documents, locators, links, serving, selection; the sanitizer and CSS rewriting; in-book search, which imports and
    indexes the fixture into a temporary library first).
  - `notesPure`: `notes/pure.json`, complete.
  - `coverage`: checks that the set of reader functions without a Kotlin evaluator equals `PENDING` (now empty). A
    function that loses its evaluator fails here.
- `CrossPlatformTest` needs `LECTURAS_CLI`. Both directions run on the same library root at a fixed clock.
  - Swift writes and Kotlin reads. The CLI imports, creates a category, edits tags, category and year, and indexes.
    Kotlin must then match the CLI's `list --sort titulo`, `search libro`, `search Fí`, and the `.lecturas` export
    bytes.
  - Kotlin writes and Swift reads. Kotlin imports, creates a category, edits tags and year, sets progress, opens the
    book and sets the cover. Then the CLI's `list --sort leido` must agree, the export bytes must be identical,
    `lecturas check` must be clean, and the CLI must import the Kotlin export into a fresh library.
  - Import and index. Every synthetic fixture (`files/`, `reader/files/`, `notes/files/`), a duplicate and a file that
    is neither PDF nor EPUB go through `lecturas add` and through Kotlin's `Importer.run` + `Indexer.runAll` in
    separate libraries. Statuses, labels and errors per file, the whole `list --sort titulo` and five searches must
    agree. Ids, clock readings and the mean colour of image covers (CoreGraphics vs `FakeImages`, D7) are left out of
    the comparison.

The runner (`android/core/src/testFixtures/.../conformance/LecturasConformance.kt`) reads the shared corpus in place
(system property `lecturas.conformance.dir`). It never records: outputs are recorded by the Swift core only.

## Port status

Ported, and pinned by the tests above:

- **Storage:**
  - the v1 schema and migrations (`Schema.kt`, the Swift SQL verbatim);
  - `Library` (open, maintenance, write/read transactions, integrity and foreign-key checks);
  - categories with built-ins, and tags (normalization, merge on rename, suggestions).
- **Books:**
  - `Book` with its JSON, filters, `BookSort` (all six orders), facet counts;
  - edit/apply with file renames, progress, finished, opened, continue reading;
  - soft delete, restore and purge.
- **Pure rules:** text keys, authors, file names, ISBN, language/year, length buckets, cover colour index and
  "looks like a cover", tint, number and batch formats, FTS query, locators (`MetadataRules.kt`, `Core.kt`).
- **Covers:**
  - the generated cover layout (`Covers.kt`, all 28 layouts);
  - `setCover`, page and image covers through two interfaces, `PageRasterizer` and `ImageDecoder` (D7). The JVM tests
    use `FakeImages`: a fixed JPEG and mean colour `#808080`. Android implements both with `PdfRenderer` / `Bitmap`.
- **Search:** `SearchQueryBuilder`, `Search.run` (metadata, text and note hits, the same SQL and ranking as Swift),
  `SearchPreview`.
- **Interchange:**
  - deterministic ZIP writer and bounded reader (`Zip.kt`);
  - `.lecturas` export and import (`Archive.kt`): manifest, validation, merge, annotations, byte-identical export.
- **Reader formats:** `ReaderFormat` (page labels, «Ir a página», page/spread/chapter/EPUB-position labels,
  ellipsize), `GoToPage`, the `BookOutline` model and `PageLabels` (`ReaderFormat.kt`, `Library.kt`).
- **Notes:**
  - the annotation model and reads: bookmarks, highlights with anchors and re-anchoring, marker strokes, sticky notes,
    sheets (`Annotations.kt`);
  - `StickyLayout`, `NotesNotebook`'s pure parts (notebook id, title, cover, sheet size), `SheetReference`,
    `LibretaPackage.referenceText` / `referenceOrigin` (`NotesPure.kt`); `AnnotatedPdf.PageSpace` / `date` (`AnnotatedPdf.kt`).
- **LibretaCore (Kotlin), page labels:** `PdfPageLabelRange` / `PdfPageLabels` (A6): JSON, `label`, `roman`,
  `letters` and `read`, in `libreta/android/core/.../PdfNavigation.kt`. Libreta's `pdf/labels.json` passes in Kotlin.

- **Import (`Import.kt`, `Epub.kt`, `XmlReader.kt`):**
  - `XmlReader`: the bounded XML reader, with the same errors, byte positions and HTML5 entities as Swift, and
    Swift-compatible UTF-8 decoding (`Utf8.decode`: one U+FFFD per maximal ill-formed subpart);
  - `BookMetadata` (completed / normalized), `XmpMetadata`, `PdfBookMetadata` (Info + XMP through LibretaCore's
    `PdfMetadata`, the ISBN of pages 1–6), `EpubPackage` (container, OPF, manifest, spine, refines, DRM, cover rules,
    toc count);
  - `Importer` (collect, detect, duplicates, per-file deadline, PDF/EPUB preparation, cover heuristic through
    `PdfPageFacts` and `PageRasterizer` / `ImageDecoder`, verified copy, the same commit SQL), `ImportResult` labels and
    JSON, `ImportSummary`;
  - `Indexer` (claims, stale claims, 25-unit batches, resumable, `done` / `none`).
- **Reader (`Reader.kt`, `EpubBook.kt`, `Epub.kt`):** `PdfBook` (one parsed document and one extraction session with
  Lecturas' limits), `PositionedText`, `TextSelection` (hit testing, words, line quads, EPUB ranges),
  `HighlightAnchors` (PDF and EPUB anchors from a selection, EPUB re-anchoring), `ReaderLink`, `PageLabels.read`,
  `TermMatcher`, `InBookSearch`, `EpubBook` (spine, letters, locators, links, nav/NCX outline, sections, serving),
  `EpubSanitizer` (D25 allowlist, URL / srcset / CSS rewriting, text map, recovery pass, SVG).
- **LibretaCore (Kotlin), additive (A1–A8 on the JVM):** `PdfLimits` became a class (Libreta's and Lecturas' limits),
  `PdfImporter.open(file, limits)`, public page geometry (`pageSize`, `rotation`, `cropBox`), `ExtractionLimits`,
  `PdfExtractionSession` (`text`, `positioned`, cancel), positioned text with A3 geometry, `PdfMetadata`,
  `PdfPageFacts`, `PdfOutline`, `PdfLinks`, `PdfPageLabels.read(file)`. Libreta's own Kotlin conformance
  (`pdf/positioned.json`, `outline.json`, `links.json`) passes with them.

- **Notes writes (`AnnotationWrites.kt`, `NotesStore.kt`):** `Annotations` (highlights, recolor and notes, marker
  strokes, sticky notes with text and ink, bookmarks, the D32 overlap rules), `AnnotationSession` (undo / redo with row
  images), `NotesSheets` (create, current sheet, papers, references, discard-if-empty, delete / restore, send state),
  `LibretaPackages` (`.libreta` packages for every scope, send records, outbox) and `.lecturas` with sheets
  (`NotesExport`). They use LibretaCore Kotlin's additive `Senders.kt` (`exportPages`, `createNotebook`, `idIsTaken`,
  `purgePages`, `purgeNotebook`) and `PdfComposer` layer frames. Pinned by `NotesWritesTest`.

- **LibretaCore (Kotlin), review round 2:** A9 (`PdfSource`: a random-access file source with a 16 × 256 KiB cache
  and lazy stream bytes; `PdfFile` is `Closeable`), A11's `ArchiveIdPolicy` and `appendPages`, A13's
  `OperationLog.Scope.ELEMENTS_ONLY`, and the `.libreta` `link` object. Libreta's `LargePdfSourceTest` reads a 420 MiB
  PDF in a 256 MiB JVM.

- **Notes, round 3 (CR11 done; docs/SPEC.md «Core review fixes, round 3» RC2):** `AnnotatedPdf` (`AnnotatedPdf.kt`)
  writes Swift's incremental update on LibretaCore Kotlin's A10 (`PdfObjectIndex`, `PdfObjectWriter`) — the same
  Highlight / Square / Ink / Text / Stamp / FreeText objects and byte-identical files (`notes/pdf/annotated.json`,
  `annotated-*.pdf`, `annotated-table.pdf` with sheets: `AnnotatedPdfTest`); files A10 does not verify (and encrypted
  ones) are redrawn: every page kept by `PdfComposer` under a vector overlay page drawing the same annotations (not
  byte-pinned, like Swift's CoreGraphics redraw). `Library.check(deep, repair)`, `CheckProblem` (with Spanish
  `kindLabel`) and `NotesReconcile.reconcile` (`Maintenance.kt`) follow Swift; `notes/scenarios/sheets.json` runs in
  Kotlin. The notes PDF stays the app's painter (`PageCapture.kt`, D37/N4: drawn by each platform's renderer, not
  byte-pinned).

Not ported yet:

- **App paths that still read a PDF whole:** the core reads PDFs at random (A9, CR8), but the app's `PageCapture`
  keeps its `heapLimitBytes` check for the whole-file reads it does itself. Books an older build marked `failed`
  with «demasiado grande» stay so until «Reintentar».
- **`perf-android` budgets:** the target only reports timings (round 3); CA2/CA16's budgets are enforced on Mac and
  iPad only.

## App (`android/app`, round 1)

Files are in `app/src/main/kotlin/dev/lecturas/app/`. One activity (`MainActivity`, edge-to-edge, `singleTop`) holds
the library and the reader. Shared books arrive through `ACTION_VIEW` / `SEND` / `SEND_MULTIPLE`, and so do `.lecturas`
files.

- **Library** (`LibraryScreen.kt`, `FocusCarousel.kt`, `FichaSheet.kt`, `LibraryModel.kt`):
  - top bar with the count, search and Focus/grid switch; «Continuar leyendo» row; chips (Todos, categories, Guías,
    length, Etiquetas ▾, sort with reverse);
  - the Focus carousel (3D side covers, tint from `FocusTint` cross-faded in 250 ms, Reduce Motion, accessibility
    actions), filling the screen height on phones;
  - the grid; search results (metadata, text hits with «p. N», note hits); the import sheet with per-file status and
    cancel; the `.lecturas` merge dialog; delete with «Deshacer»;
  - the ficha: data, category, tags with suggestions, cover (generated palette, «Mostrar autor», «Usar una página…»,
    «Elegir imagen…»), exports and delete.
  - Covers are drawn from the core's `CoverLayout` with the bundled STIX Two Text and Inter (`Rendering.kt`).
- **Reader** (`ReaderScreen.kt`, `ReaderModel.kt`, `PdfReaderView.kt`, `EpubReaderView.kt`):
  - top bar (back, title and «p. N de M · section», índice, search in the book, bookmark, send, notes, more), tool row
    (Mano, Resaltar, Marcador, Nota, colors, widths, Borrador, undo / redo, a hint), scrubber with a page thumbnail;
    a side panel with Índice / Marcadores / Resaltados / Notas;
  - PDF: `PdfRenderer` pages, paged with a slide or continuous, pinch zoom 1–8× with a sharp re-render, tap zones;
  - the finger always navigates. Under Mano the S Pen navigates too; under a tool the pen (or a mouse) uses it. The
    eraser end or the side button erases marker strokes; a side-button click while hovering goes back to the previous
    tool;
  - marker ink is front-buffered (`CanvasFrontBufferedRenderer` + `MotionEventPredictor`, `InkCapture.kt`) and drawn
    with LibretaCore's `InkGeometry`;
  - EPUB: a `WebView` with the core's sanitized XHTML from `https://lecturas-epub.invalid/` through
    `shouldInterceptRequest` (everything else is an empty 404), a per-document CSP nonce for the bundled paginator
    (`shared/epub/paginator.js`), `blockNetworkLoads`, no file or content access. Text settings (size, serif/sans,
    white/sepia/dark) are kept per device.
- **Notes sheet** (`Notes.kt`): the sheet over the bottom half on phones (beside the book on wide screens), its
  reference chip «p. N · ir», papers, Bolígrafo / Lápiz / Resaltador / Goma / Texto on LibretaCore's `OperationLog`,
  calco, the sheet list, «Enviar notas».
- **Libreta** (`Libreta.kt`): explicit `ACTION_VIEW` to `dev.libreta.app` with a `FileProvider` URI and a read grant;
  without Libreta a dialog offers «Guardar paquete .libreta…», «Exportar PDF…» and «Cancelar».
- **Exports** (`Exports.kt`): `.lecturas`, the original, and «PDF con anotaciones» (AN1 below), shared from
  `cache/share` through the `FileProvider`.
- **Look:** ground `#E9E6E0`, bars `#FBFAF7`, accent `#2B59C3`, light and dark palettes, Spanish text and accessibility
  labels. Fonts are bundled from `shared/fonts` (Inter, STIX Two Text) and `../libreta/shared/fonts` (Caveat) with
  their OFL texts, by the `lecturasSharedAssets` task.

Decisions specific to Android (docs/SPEC.md «Implementation decisions», «Android app, round 1»):

- **AN1 (amended, round 3).** «PDF con anotaciones» is the core's `AnnotatedPdf.write`: Swift's incremental update
  with real annotation objects, byte-identical to the Apple apps' file for the same library (conformance/notes/pdf);
  files A10 does not verify are redrawn by the core (original pages under a vector overlay, `PdfComposer`).
- **AN13 (round 3).** The cover ink probe (R7) is `AndroidImages.inkCoverage`: page 1 drawn by `PdfRenderer` 64 px
  tall on white, scaled to 48 × 64 with filtering, the share of pixels with a channel below 232 (rounded to 0.0001),
  as Swift's `CoverRules.inkCoverage`. `CoverInkTest` (instrumented) checks it against `conformance/pdf/facts.json`
  within 0.05 and that the cover decision matches; the JVM runner checks letters, image coverage and the decision
  with the pinned ink.
- **AN2.** Marker ink is shown with normal alpha while wet and with the multiply blend once committed.
- **AN3.** Marker strokes on EPUB pages say «todavía no disponible»; highlights, sticky notes and bookmarks work.
- **AN4.** The sheet tools have no Lazo yet.
- **AN5.** EPUB pagination setup is polled through `window.__lp` (no JavaScript interface is exposed to the page).
- **AN6.** Sticky-note icons are 22 page points.
- **AN7 (amended), AN9–AN12** (docs/SPEC.md «Android review fixes, round 1»): opening at a place follows D21; the
  in-book search reuses the reader's PDF (index only while it is not open); Ajustes; the calco follows the page; the
  Focus camera distance.

### Review fixes, round 1 (2026-12-12)

- **Reader:** opens in Mano (the pen button brings back the last tool); closing lets the PDF go (also when it was
  still opening); errors loading a page's text (R15, out of memory) are shown, not swallowed; links (internal jump with
  «‹ Volver a …», external URL with «Copiar enlace», never opened), «Ir a la página…», the D21 pill and the
  30 s / sequential-turn save; «Marcar como terminado»; compact top bar on phones (Buscar, Marcar, Enviar página in
  «⋯»); the page area is clipped; system bars respected with the chrome hidden.
- **Input:** palm rejection (D28: 20 mm contacts, fingers ignored while the pen is near and 300 ms after);
  side-button logic in `PenInput.kt` (JVM-tested); «Anotar con el dedo» (D29: one finger uses the tool, a second
  finger turns it into navigation); under Mano the pen never creates or moves anything; the eraser end only erases
  marker strokes.
- **D24 «Página oscura»** for PDFs in dark mode (Ajustes or «Más opciones»).
- **EPUB:** «Enviar página actual» sends the screen page as an image (D41); jumps land on whole columns (F20); the
  WebView is reachable by TalkBack; pen hover and side button.
- **Notes:** drag handle 35–70 %; «Otras hojas de este libro»; the calco draws only the tint, is «Liso», follows the
  page's zoom and slide, and passes the fingers to the page (AN11).
- **Sticky notes:** a 226 dp card with pen ink (handwriting-to-text off) and «Escribir con teclado».
- **Library:** search results by section (titles, «Dentro de los libros» with «n páginas más en este libro» / «Ver
  las n páginas restantes», «En tus notas», EPUB chapter names); «Ningún libro coincide con estos filtros» with
  «Quitar filtros»; filters kept between launches; the tag filter sheet (search, chosen first, «Quitar (n)»);
  «Leído 0 %» for an opened book without a position.
- **Ficha:** view mode with «Editar» from the library (directly editable after loading a book); facts («6 páginas ·
  Índice: … · Texto: listo») and counts («n hojas · n resaltados · n notas adhesivas · n marcadores»); «Abrir en
  Libreta» (PDF; «Libreta abre PDF, no EPUB»); «Exportar ▾» (.lecturas, PDF con anotaciones, Notas .libreta, Archivo
  original); the SPEC delete text.
- **Ajustes** (AN10), with export of the whole library to a folder.

Known gaps:
- «Dos páginas» spreads (D22) are not on Android.
- PDFs are still held whole in memory (A9 is LibretaCore's; R15 limits it).
- No Lazo (AN4) and no marker on EPUB (AN3).
- `perf-android` reports timings without budgets (round 3).
- No Android UI test yet for CA20 (injected S Pen button: `InputPolicyTest` covers the logic). CA22 has one since
  round 3 (`CorpusImportTest`).
- CA8/CA14 with Libreta's debug APK installed on `lecturas_e2e` are not automated. The hand-off is covered through
  `LibretaSend.starter` (the package and the wording), and the Libreta side by `make e2e-libreta`.

### Review fixes, round 2 (2026-12-12)

- **Page turns that follow the finger (user feedback «like Apple Books»).** No page curl (SPEC: «Page curl is not
  used»). Both readers slide instead: the page moves with the finger or the pen while dragging, and on release it
  finishes with a damped spring that starts at the release speed (`PageTurn.kt`).
  - The completed turn uses k = 320, ζ = 1, so it never overshoots. A cancelled turn uses k = 420, ζ = 0.78, so it
    bounces a little.
  - Each frame takes an exact analytic step, driven by `Choreographer`. With animations off (the test emulator) the
    page lands at once.
  - Release rule (SPEC «≥ 40 pt or a fling > 300 pt/s»): a flick turns the page in the drag's direction, and a flick
    the other way cancels.
  - The book's ends rubber-band (iOS formula, c = 0.55).
  - The release speed comes from our own estimator (`FlingVelocity`, 80 ms window). The platform `VelocityTracker`
    gave 0 for short injected flicks.
  - A finger that lands while a page is still settling commits that turn and keeps dragging from there, so quick
    swipes are never lost.
- **EPUB slide.** Within a spine item the CSS columns scroll with the finger (`WebView.scrollTo`). Across items:
  1. A `PixelCopy` snapshot of the page slides away while the neighbour loads beside it, kept hidden until it is laid
     out.
  2. A cancelled crossing reloads the original item under the snapshot.
  3. The column count also counts text and image rects. The scroll width is padded to a whole number of columns, and
     a jump checks `scrollX` and retries once. This fixes a copyright page cut after its first screen.
- **EPUB speed.** `EpubBook` no longer holds its instance lock while counting letters or building the outline (a
  concurrent cache plus their own locks). The first page of a large EPUB showed after ~10 s; it now shows in under 2 s.
  The reported position is computed off the main thread.
- **PDF page sizes** are measured on their own thread with their own `PdfRenderer` (current page ±2 first), never on
  the main thread. Before, API 35's global PdfRenderer lock stalled turns while pages were rendering.
- **Pen latency:** `requestUnbufferedDispatch` for pen strokes on the page and on the notes sheet.
- **EPUB theme «Automático»** (the default) follows the system's dark mode. Blanco, Sepia and Oscuro stay available.
- **System bars:** the activity handles `uiMode` itself, so `LecturasTheme` sets the status and navigation bar icon
  colors on every theme change.
- **Focus:** the covers' perspective matches the mockup's (`perspective: 900px` = camera distance 900/72). Nearer
  covers are drawn above farther ones. The read button names a chapter only when it is a numbered one («Seguir en el
  cap. 3», otherwise «Seguir leyendo»), and keeps to one line.
- **Layouts that fit (user feedback: portrait and tablets, nothing clipped):**
  - Phone in landscape (< 480 dp tall):
    - The library folds «Seguir leyendo» into the chip row as small chips. The Focus carousel puts the details beside
      the covers, so the cover, the title and the buttons are all visible together.
    - Opening the notes panel hides the reader's bars, and the panel goes dense: one row holds the title and the
      tools, and one row holds the reference, «+ Hoja», the caption and «Enviar a Libreta». The sheet keeps at least
      60 % of the height.
  - The reader's tool row and the sheet tool rows scroll sideways when they do not fit, but undo, redo and the
    trailing action stay pinned. In calco the last action becomes «+ Hoja» on narrow screens; TalkBack still reads
    the full label.
  - The send caption always gets two lines. The import list's status column takes up to 60 % of the row and two
    lines. The «Cargar» button hides while a sheet is up.
  - The sticky card's buttons are «Teclado» (with an icon) and «Cerrar nota», each on one line.
- **Smaller fixes:**
  - The ficha's edit mode has «Idioma».
  - Typing a new tag offers «Crear «…»».
  - The scrubber's first label is «Cover» rather than «p. Cover»; its labels are capped in width.
  - «Abrir con» accepts only `content://` URIs: a `file://` one cannot be read under scoped storage. Platform errors
    (EACCES, ENOENT, ENOSPC) are shown in Spanish.
  - The reader panel's scrim has a label.

### Review fixes, round 3 (2026-12-12)

- **EPUB: what is drawn is what is measured.**
  - The root cause of the misplaced highlights, the cut pages and the drifting position: without a
    `<meta name="viewport">`, Chrome made the layout viewport 4× the view, and the visual viewport drifted inside it.
    The native `scrollX` was then one page ahead of the paginator's `window.scrollX`.
  - `EpubReaderView.inject` now adds `width=device-width, initial-scale=1`, fixed scale, before `</head>`, so it wins
    over the book's own meta. Since then `innerWidth` equals the column stride, `visualViewport.offsetLeft` is 0, and
    the native and JS scrolls agree.
- **One locator is the truth (the anchor).**
  - The first visible character is saved after every turn the reader makes.
  - Re-layouts never move the anchor; they put back the page that holds it. Re-layouts are size changes (chrome,
    rotation, split screen, `wm size`/`wm density`), «Aa» settings, and late reflows (an image, a font, the body
    resized). A late reflow is reported by an injected watcher through `console.log` with a per-view random token
    (the book's scripts are stripped and blocked by the CSP).
  - Re-layouts are debounced (80 ms) and wait for a gesture or a slide to end. They report the position without
    making it a «sequential move» (D21).
  - The two-column layout (D22: ≥ 860 dp and ≥ 1.2× the height) is part of the layout key.
- **Live density.** The activity handles `density` itself, so the views read `resources.displayMetrics.density` on
  every use instead of caching it. Before, pages were counted with the old density after `wm density`.
- **Highlights only on agreeing pages.** A stylus selection is saved only when all of these hold:
  - the paginator's page, the window's column and the native scroll all agree;
  - no re-layout happened since pen-down.

  Otherwise the reader says «La página se reacomodó mientras marcabas: volvé a marcar el texto» and re-places the
  page.
- **Scrubber bubble.**
  - The bubble is drawn as a sibling layer above the bottom bar, so the Surface does not clip it.
  - It is centred on the thumb and clamped on screen.
  - PDF shows the page thumbnail and its label; EPUB shows the chapter and «Cap. n · %».
  - The scrubber's own label shows the target while dragging.
- **Layouts:**
  - The notes panel never takes more than the window minus max(⅓, 220 dp) of the page. Before, after a tablet→phone
    resize the page could be left 0 px tall.
  - In compact height (< 480 dp: phone landscape, split screen) the reader's bars float over a fixed page box (and
    slide away with the chrome) instead of shrinking it. In regular height they stay stacked, and the anchor brings
    the same page back.
  - The landscape-tablet Focus cover reaches the SPEC's 254 × 364 dp: the details go beside the covers when that
    gives a bigger cover.
- **System Back vs. the pen (`EdgeGuard`, Libreta's pattern).** Each surface excludes a 48 dp band 200 dp tall on
  both edges around the pen's y position from the Back gesture, while a creating tool is on or a pen hovers. The
  surfaces are the PDF page, the EPUB overlay, the notes sheet and the calco. Under Mano the edges go back to the
  system.
- **Mouse hover:** only `TOOL_TYPE_STYLUS` / `ERASER` hover counts as «pen in range» (`PalmPolicy.hoverIsPen`). A
  resting mouse no longer blocks fingers on the EPUB page or on the sheet.
- **«Ir a la página»:**
  - The field takes the focus once the dialog's window is up.
  - The keyboard is numeric when every label is a plain number.
  - The keyboard's Go submits.
- **Other fixes:**
  - The tag suggestions are brought into view above the keyboard.
  - The bottom sheets stay below the status bar.
- **Libreta hand-offs:**
  - The banner says what Libreta adds (the Mac's `sentWhat`): «1 hoja nueva», «n hojas nuevas», or «Libreta agrega
    lo que le falte».
  - Every hand-off writes into its own `cache/outbox/<stamp>-<uuid8>/`, swept after a day, so a second send never
    overwrites a package Libreta is still reading.
- **Notes:**
  - An EPUB sheet's reference is the chapter of the book's own TOC. A book without a TOC gives no reference (CA7,
    as Apple), even though the reader shows spine sections in its outline.
  - Reloads of the notes panel are «latest wins» and keep a pending selection. Before, an older reload finishing
    late could leave the new sheet unselected.

### Estante (2026-12-26)

- `ShelfLayout.kt` (core) is the port of the Swift layout; `pure/shelf.json` pins it. `Shelf.kt` (app, plain Kotlin,
  JVM-tested in `ShelfTest`) decides the sections and pairs the placed items with their books; `ShelfView.kt` draws
  them in dp inside a `LazyColumn` (one item per row, so long libraries stay cheap) and `ShelfCardSheet` is the card,
  a `ModalBottomSheet` at every width.
- `LibraryView.SHELF` is saved in the device prefs as `view = "shelf"` (`LibraryView.restored`).
- Spine text is sized in dp (it does not follow the font scale; the card does). A tap opens the card, a long press the
  ficha. There are no arrow-key shortcuts on Android.
- The top bar's «n libros» now takes the width the buttons leave (four view buttons fill a phone's bar).
- `ShelfTests` (instrumented) covers the remembered view, the card, Back and reading from the card.

### Tests (`android/app/src/test`, `android/app/src/androidTest`)

- JVM: `BookTextTest` (Spanish labels on real libraries made from the corpus, `.lecturas` sniffing). It uses the
  desktop build of the bundled SQLite.
- Instrumented, each on its own throwaway library under the app's cache (`LecturasTestBase`, prefs cleared), with books
  from the synthetic corpus (the `conformance/` folder is an androidTest asset folder), pen and finger input injected
  through `UiAutomation` (`Stylus.kt`, `DeviceState.kt`, copied from Libreta):
  - `NoNetworkTest`: no `INTERNET` among the requested permissions, the permission denied, and a socket refused;
  - `ImportTest`: `SEND_MULTIPLE` with a PDF, an EPUB and a broken file (summary and «Rechazado»), and `VIEW` opening
    the ficha;
  - `ManoTest`: a pen swipe under Mano turns the page, a pen tap and drag create nothing (row counts), the finger turns
    back; with the tools the pen creates a highlight (its text checked), a marker stroke and a sticky note with text;
  - `PersistenceTest`: highlight, sticky note (pen ink and typed text) and bookmark survive activity recreation and a
    reopened library;
  - `SheetsTest`: a sheet made on page 4 carries «p. 2» (page labels) and its chip brings the reader back there with
    «Volver a p. 1»; the position is saved after the next sequential turn (D21);
  - `SearchTest`: a library text hit opens the reader on its page; with no stored position that becomes the reading
    position (AN7);
  - `CrossPlatformTest`: the Swift CLI's `.lecturas` imports through `VIEW` and exports back byte-identical;
  - `ReviewFixesTest`: the reader reopens in Mano; closing releases the PDF; a pen drag on a sticky under Mano changes
    nothing; an internal link jumps with «Volver a p. 1» and the position waits (D21), the external link shows
    «Copiar enlace»; EPUB «Enviar página actual» hands Libreta an image package (`LibretaSend.starter`); «Abrir en
    Libreta» with and without Libreta, off for EPUB; the ficha's view mode and counts; EPUB pages on whole columns
    after turns and a jump; «Anotar con el dedo»; the D24 filter; a pinch and a swipe on the calco move the page;
    Ajustes;
  - `EpubCoverPageTest`: a publisher-style cover page (`display:table` body, `img{height:90vh}`) decodes its image.
- JVM: `InputPolicyTest` (pen side button and palm rules); `BookTextTest` also covers «Leído 0 %».
- Round 2:
  - JVM:
    - `PageTurnTest` covers the release rule, the rubber band, and the springs (a faster finish after a fling, no
      overshoot on a turn, a bounce on a cancel, the same result at any frame rate).
    - `FlingVelocityTest`.
    - `ErrorTextTest` and `ScrubberLabelTest`.
    - `BookTextTest` covers the EPUB read button.
  - Instrumented:
    - `PageTurnTest` (event times are synthetic):
      - an EPUB page follows the finger before release;
      - a 30 dp quick flick turns the page;
      - a drag across chapters shows the next one beside;
      - a page with a table reaches its end;
      - a PDF page follows the finger, and a quick flick turns it.
    - `LayoutTest` (2992 × 1344 landscape, 1600 × 2560 at 320 dpi; key controls inside the window):
      - in landscape the Focus details sit beside a real-size cover;
      - the landscape notes sheet is ≥ 60 % of its panel;
      - undo and redo stay on screen with Marcador on a phone;
      - the calco row fits on an 800 dp tablet;
      - the side cover's two edges differ in height (perspective).
    - `AcceptanceTest`:
      - CA2: chips filter the shown books;
      - CA6: the three levels of `esquema.pdf`'s outline are shown, «Apéndice A» jumps to p. 6 and becomes the
        current entry;
      - CA21: a book opens while it is being indexed;
      - CA23: a semantics walker checks that every clickable node on the library, the reader and the panel has a
        label.
- Round 3:
  - JVM: `RoundThreeUnitTest`:
    - mouse hover is not a pen;
    - `sentWhat`'s wording;
    - the numeric keyboard only for numeric labels.
  - Instrumented (`RoundThreeTests.kt`; synthetic books: `TestEpubs.figureChapter`, a figure-heavy chapter, and
    `TestPdfs`, made with `PdfDocument`):
    - `EpubPlaceTest`. After every step, `innerWidth` = the stride, the visual viewport is at 0, the window and the
      native scroll are at the page's column, and the anchor's page is shown. The steps:
      - turns and a reopen (the same first characters; «next» goes forward);
      - a stylus highlight over a phrase saves exactly that phrase and is drawn on the paginator's rects;
      - the chrome toggled six times;
      - two rotations;
      - 2560 × 1600 at 320 dpi and back;
      - a late 900 px image.
    - `ScrubberBubbleTest` (PDF and EPUB): the bubble is shown above the slider with the target's label.
    - `EdgeGestureTest`: strokes from the left edge on the PDF, the EPUB and the notes sheet keep the reader; Mano
      clears the band.
    - `MouseHoverTest`, `PolishTest`, `LibretaSendRoundThreeTest`.
    - `LayoutRoundThreeTest`: the Focus cover is ≥ 240 dp at 1280 × 800 dp; the book keeps ≥ 20 % after shrinking
      with the notes open; a split-screen-sized window; phone landscape with floating bars and two EPUB columns.
  - Acceptance (`AcceptanceRoundThreeTests.kt`):
    - CA1: the `make corpus` 50 PDFs + 10 EPUBs, generated at build time by `lecturasCaCorpus` into the test assets,
      plus a renamed copy, through `SEND_MULTIPLE`: originals' sha256 and mtime unchanged, 60 loaded and 1 omitted,
      metadata and «Autor - Título (Año)» names;
    - CA7: EPUB chapter, no reference without a TOC;
    - CA9: the hostile EPUB's remote image, CSS, `@import`, font, iframe and object reach nothing. `make
      e2e-android` runs `app/scripts/canary-listener.py` on the host (the emulator's 10.0.2.2), passes its port as
      `lecturasCanaryPort`, and fails on any connection; a shell `nc` from the emulator is its positive control;
    - CA11: every core cover line measured with `Paint` (kerning and ligatures off) within 1 pt at 400 px, cluster
      by cluster;
    - CA15: the script EPUB's canary stays «intacto»;
    - CA18 (in `PolishTest`);
    - CA22: «Cancelar» mid-batch, every book has its file and vice versa;
    - CA23: font scale 2.0;
    - CA25: roman labels in the scrubber, the sheets and the reader;
    - CA26: delete, «Deshacer», delete again: book, file and notebook gone. With UiAutomation connected, Material
      keeps an actionable snackbar until answered, so the test commits as the snackbar's timeout does.
  - `PerfTest` (`make perf-android`, informational): times import, launch → Focus, opening the Focus book and its
    turns into `android-perf.json`. It is skipped without `-e lecturasPerf 1`.
  - Test harness:
    - `waitUntil` syncs with Compose on every poll. Under the Compose test rule the app's recompositions and
      animations run on the test's clock, so a condition on views alone (`view("sheet-canvas")`) could wait forever
      behind a pending recomposition.
    - `CrossPlatformTest` waits for the import's summary, not just the book row.
  - `EpubProbeTest` (review aid, skipped without `-e lecturasProbeEpub <file on the device>`) compares the DOM's
    text map with the core's and logs the placement state across turns, chrome toggles and a reopen.

## Emulator rules

- Use only the AVD `lecturas_e2e`, headless, on port 5586, inside `/private/tmp/lecturas-android.lock`. Shut it down
  afterwards.
- Never use physical devices.
- Libreta's Android runs use `libreta_e2e` on 5584 with their own lock.
