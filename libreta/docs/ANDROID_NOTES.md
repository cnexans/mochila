# Android notes

Libreta on Android is two Gradle modules in `android/`:

- `:core` — the Kotlin/JVM port of `LibretaCore` (docs/CORE_API.md). Pure Kotlin, no Android dependency: it runs in
  plain JVM unit tests and inside the app. Behavior is pinned by the shared corpus in `conformance/`.
- `:app` — the Compose app (notes in the "App" section below).

This document covers how the core is built, tested and kept identical to the Swift core, and the app.

## Building and testing

Tools: Android Studio's JDK (`/Applications/Android Studio.app/Contents/jbr/Contents/Home`) and the SDK in
`~/Library/Android/sdk`; Gradle comes from the wrapper (`android/gradlew`, Gradle 8.11.1, Kotlin 2.1.0, JVM 17).

| Command | What |
| --- | --- |
| `make android-core` | `:core:build` + `:core:test` (corpus, core tests; the Swift CLI cross-checks are skipped) |
| `make conformance-kotlin` | builds the Swift CLI, then `:core:test` with `LIBRETA_CLI` set (corpus + cross-checks) |
| `make conformance` | the Swift runner, then `conformance-kotlin` |
| `cd android && ./gradlew :core:test` | the same tests by hand (set `JAVA_HOME`; `LIBRETA_CLI=…/libreta` for the cross-checks) |

Every test library is a fresh temporary directory, and the test JVM gets `LIBRETA_HOME` pointing at a throwaway
directory under `build/` (`core/build.gradle.kts`), so nothing can reach a real library. The core itself never
guesses a location: `LibraryLocation.resolve` takes `$LIBRETA_HOME` or the directory the app passes
(`filesDir/libreta`), and fails otherwise.

## Layout of `:core`

`android/core/src/main/kotlin/dev/libreta/core/`, one file per area of `Sources/LibretaCore/`:

| Kotlin | Swift |
| --- | --- |
| `Errors.kt`, `Json.kt`, `Identifiers.kt` | `Core/` (errors, JSON + canonical JSON, ids, clock, sort keys, versions) |
| `Geometry.kt`, `Models.kt`, `StrokeBlob.kt`, `Text.kt` | `Geometry/`, `Model/`, `Text/` |
| `Database.kt`, `Schema.kt`, `Store.kt` | `Storage/` (SQLite connection, migrations — identical SQL —, `LibretaStore`) |
| `Library.kt`, `Pages.kt`, `OperationLog.kt` | `Library/` (folders, notebooks, pages, elements, search, trash, undo/redo) |
| `Assets.kt` | `Assets/` (sniffing, sha256 ids, image import, garbage collection) |
| `Exchange.kt` | `Exchange/LibretaArchive.swift` (`.libreta`, byte-identical export) |
| `Senders.kt` | `Exchange/LibretaArchive+Senders.swift`, the parts Lecturas uses (additive): `exportPages` (a `.libreta` of some pages, byte-identical with Swift), `createNotebook`, `idIsTaken`, `purgePages`, `purgeNotebook`, `importNotebook(idPolicy)` and `appendPages` |
| `Receive.kt` | `Exchange/LibretaArchive+Receive.swift` (`openArchive`, `receiveArchive`, `notebook_links`, `received_items`; JVM `ReceiveTest` mirrors the Swift `ReceiveTests`) |
| `Ink.kt`, `InkTools.kt` | `Ink/` (outlines, smoothing, stabilizer; eraser, lasso, shape fitting) |
| `Handwriting.kt` | `Handwriting/HandwritingLayout.swift` («Escritura a texto» geometry, `replaceInkWithText`, `insertHandwriting`) |
| `Render.kt`, `Covers.kt` | `Render/`, `Paper/`, `Covers/` (display lists, paper geometry, covers) |
| `Math.kt` | `Math/` (spans, typesetter over a `MathEngine`, SVG → vector paths) |
| `PdfReader.kt`, `Pdf.kt` | `PDF/` (parser adapted from Lienzo; import, page sizes, text extraction) |
| `PdfObjects.kt` | `PDF/PDFObjects.swift`, `PDF/PDFObjectIndex.swift` (A10: `PdfObject`, `PdfDictionary`, `PdfObjectWriter`, `PdfObjectIndex` over a `PdfSource`; ported step for step, numbers as `Long`; JVM `PdfObjectIndexTest`) |

Tests: `src/testFixtures/kotlin/dev/libreta/core/conformance/` holds the corpus runner (shared with the app's
instrumented tests); `src/test/kotlin/dev/libreta/core/` the JVM tests (`ConformanceTest`, `CrossPlatformTest`,
`CoreTest`, `ArchiveStreamTest` — with `largeArchiveFitsA256MbHeap` and `strokeHeavyArchiveFitsA256MbHeap`, a 60 MB PDF
and 200 000 strokes imported and exported in a `-Xmx256m` child JVM —, `HostileInputTest` with a seeded PDF mutation
fuzz) and the JVM implementations of the platform seams (`JvmImageCodec`, `CachedMathEngine`).

## Platform seams

The core does everything that must be identical on both platforms; work that needs a platform library goes through
small interfaces the app (or the tests) install:

- **`ImageCodec`** (`ImageCodecs.codec`): pixel decoding/encoding for image import. Headers (size, EXIF orientation,
  alpha) are parsed by the core in pure Kotlin, so validation, limits and messages match Swift. PNG/JPEG within the
  limits are stored byte for byte (same sha256 ids as on Apple); anything else is re-encoded by the codec — the app's
  over `BitmapFactory`/`Bitmap.compress`, the JVM tests' over `javax.imageio` (`JvmImageCodec`). Re-encoded bytes
  are platform output and are not pinned by the corpus.
- **`MathEngine`**: one call of the shared MathJax bundle (`LibretaMath.typeset(tex, display)` → its JSON text). The
  app runs `shared/mathjax/mathjax-tex-svg.js` in `androidx.javascriptengine`; `MathTypesetter.shared` is installed
  once the engine is ready (until then formulas keep their cached SVG). The JVM has no JavaScript engine: the tests
  use `CachedMathEngine`, the bundle's output for every formula the corpus typesets, stored in
  `core/src/test/resources/mathjax-cache.json` and keyed by the bundle's sha256 (`shared/mathjax/VERSION`). With
  Node.js installed, `mathCacheMatchesBundle` re-typesets every entry and fails if the cache is stale;
  `LIBRETA_MATHJAX_RECORD=1 ./gradlew :core:test` (Node on the PATH or `LIBRETA_NODE`) refreshes it.
- **`PdfThumbnailRenderer`** (`PdfImporter.thumbnailRenderer`): the first-page JPEG for the `photo` cover of an
  imported PDF (`android.graphics.pdf.PdfRenderer` in the app). Without one, PDFs import without a cover image.
- **PDF pages**: the app draws PDF backgrounds with `android.graphics.pdf.PdfRenderer`, only for pages that pass
  `PdfRenderBudget.canRender` (decoding budget and at most 50 000 drawing operators, forms counted each time they
  are drawn); others stay blank, as on Apple.
- **Drawing**: the core produces display lists (`PageRenderer`, `PaperGeometry`, `CoverRenderer`, `MathSvg`); the app
  draws them on a `Canvas`. Text boxes stay `text` items laid out by the app. The pencil's local pressure rides in
  `GrainTexture.pressure` and is applied by `InkGeometry.grainAlpha`, which `DisplayListPainter` already samples.

## Memory (`MemoryBudget`, streaming exchange)

Android heaps are small (often 256 MB without `largeHeap`). `.libreta` import and export stream: `importNotebook(file)`
/ `importNotebook(input)` parse the JSON incrementally (`ArchiveStream.kt`) and decode each asset's base64 into a file
under `<library>/tmp` while hashing it; `exportNotebook(id, file)` / `exportNotebook(id, out)` write without building
the archive in memory. `ArchiveStreamTest.largeArchiveFitsA256MbHeap` round-trips a 60 MB PDF in a child JVM with
`-Xmx256m`. PDFs are still parsed whole (`PdfDocument` needs random access): one larger than a third of the heap
(`MemoryBudget.maxInMemoryBytes`) is refused with a Spanish `invalid` instead of running out of memory, and an
`OutOfMemoryError` while parsing becomes the same error. The app uses the stream forms (review round 2, `Documents.kt`):
a `.libreta` from another app streams from its content URI into `importNotebook(input)`, a PDF is copied to a
temporary file and imported with `importPdf(file)` (or inserted through `MemoryBudget.loadWhole`), and «Guardar en
Archivos» streams `exportNotebook(id, out)` into the chosen document.

## Keeping the cores identical

The corpus pins behavior; these are the rules the port follows so the same inputs give the same bits:

- **Numbers**: `Double` everywhere Swift uses `Double`; Swift `min`/`max` semantics (`swiftMin`/`swiftMax`: the
  argument order decides ties and NaN), `truncatingRemainder` = `%`, `rounded()` = half away from zero
  (`DisplayListJson.roundHalfAway`, never `Math.round`), `rounded(.down)` = `floor`. Trigonometry uses `kotlin.math`
  (the same libm results on the JVM and Android for the inputs used; covers use literal tables).
- **UInt64** (seeds, hashes, SplitMix64, FNV-1a) is held in `Long` with `ushr` and two's-complement constants
  (`0xcbf29ce484222325` = `-0x340d631b7bdddcdbL`); printed with `java.lang.Long.toUnsignedString`/`toHexString`.
- **Strings**: grapheme clusters where Swift iterates `Character`s (`Unicode.graphemes`, over `BreakIterator`:
  extended clusters on Android's ICU and on JDK 20+, so the JVM tests need a JDK 20+ runtime such as Android
  Studio's JBR 21; `CoreTest.graphemesAreExtendedClusters` guards it), Swift's whitespace sets (Foundation's
  `CharacterSet.whitespaces` is tab + Zs **+ U+200B ZERO WIDTH SPACE**, listed explicitly in `Unicode.isSpaceOrTab`;
  never Kotlin's `isBlank`/`trim`, whose sets differ — review round 5), UTF-8 byte order
  where Swift compares bytes (`utf8Compare`), UTF-16 offsets where the API exposes ranges.
- **Android API level**: the core uses `java.util.Base64` and `Long.parseUnsignedLong`/`toUnsignedString` (API 26+);
  the app's `minSdk` must be at least 26.
- **Canonical JSON**: keys sorted by UTF-16 code units; numbers in ECMAScript layout from the shortest round-trip
  digits. JDK 19+ `Double.toString` gives those digits except where it insists on two (`4.9E-324`); then, and on
  older runtimes or Android, the digits are searched exactly with `BigDecimal`.
- **SQLite**: the bundled SQLite of `androidx.sqlite` (FTS5 included), the same migration SQL as Swift
  (`schema.json` pins it), one connection guarded by a reentrant lock; clock readings happen in the same order as in
  Swift so scenario timestamps match.
- **Errors**: `LibretaException(code, message, hint)` with the Swift codes and the same Spanish messages.

## Cross-checks with the Swift CLI

`CrossPlatformTest` (run by `make conformance-kotlin`, which builds the CLI and passes it as `LIBRETA_CLI`):

- `.libreta` files exported by the Swift CLI import in Kotlin exactly as in Swift, and Kotlin exports import with
  the CLI exactly as in Kotlin (re-exports compared modulo ids and timestamps; a pencil stroke's implicit grain — its
  id's seed — is made explicit before comparing, since an imported copy carries it as `grain`);
- `archives/basic.libreta` imported with its ids round-trips byte for byte;
- a library written by Kotlin opens with the CLI (`libreta check`, same export bytes, same search hits), and a library
  written by the CLI opens in Kotlin (integrity, same export bytes, same search hits).

## App

`android/app` (package `dev.libreta.app`, `minSdk` 34, `targetSdk` 35): Jetpack Compose + Material 3 for the screens,
one custom `View` for the pages. Spanish UI (vos, the Mac/iPad wording: `WordingTest`); every control has an
accessibility label. INTERNET is held for one thing only: the consented one-time download of the handwriting model
(«Escritura a texto»); nothing else uses the network (`NoNetworkTest`, `NetworkSourceTest`), and ML Kit's usage
logging is cut off (its CCT transport backend is unregistered in the manifest, so events are dropped on the device).

| Command | What |
| --- | --- |
| `make android` | `:app:assembleDebug` + `:app:testDebugUnitTest` (APK in `android/app/build/outputs/apk/debug/`) |
| `make e2e-android` | CLI fixture, JVM tests, then the instrumented tests on the headless AVD `libreta_e2e` (emulator-5584), then the `.libreta` round trip with the Swift CLI |
| `make e2e-android-only ANDROID_TEST_CLASS=dev.libreta.app.TextTest` | some instrumented tests alone (a class, `Class#method` or a comma-separated list) on the same AVD, lock and evidence; no CLI fixture or round trip |
| `make android-real-pdf REAL_PDF=/path/book.pdf REAL_PDF_WORDS="Cauchy-Riemann,analítica"` | opt-in: a real PDF (never in the repository) pushed to the AVD, imported through the app (`RealPdfOnDeviceTest`), its words searched and the import timed (`REAL_PDF_BUDGET`, 60 s), then removed from the device |
| `make perf-android` | CA12 on the same AVD booted with the Mac's GPU (`-gpu host`; `ANDROID_PERF_GPU=swiftshader_indirect` for the software renderer), informational: `PerfTest` alone (frame times of pan/zoom over 2000 strokes and of wet ink, 300-page open); prints `perf-android.json` |

### Files (`app/src/main/kotlin/dev/libreta/app/`)

| File | What |
| --- | --- |
| `LibretaApplication.kt`, `LibraryConfig.kt` | installs the core seams (image codec, PDF thumbnails, fonts, MathJax); the one store per process, its single store thread (`Libraries.dispatcher`), `LibraryConfig.overrideRoot` for tests |
| `MainActivity.kt` | edge-to-edge activity (system bar icons set again on a theme change); the pen's orientation read before the view tree (`PenOrientation`); system pickers (documents, photo picker, camera, «Guardar en Archivos»), share sheet (FileProvider), VIEW/SEND intents (`.libreta`, PDF, images) |
| `AppViewModel.kt` | library state (filters, folders, trash, search), imports/exports, the open notebook |
| `LibraryScreen.kt`, `NewNotebookSheet.kt`, `Common.kt`, `Theme.kt` | library (drawer, covers grid, folders, search — open while it holds a query, also after coming back from a hit; result rows draw the hit's `text` with its `matches` bold on yellow, `SearchHighlight`, as the Apple apps —, sort, «Nueva», menus; the Papelera in sections with covers, page thumbnails, former page numbers and «Se elimina en n días», every permanent deletion confirmed with the Apple apps' wording; Back closes the drawer, the search, then goes up a folder), new notebook / cover sheet («Línea de margen» on ruled paper; `PaperSwatch`, the legible template previews), shared dialogs, light/dark theme |
| `EditorScreen.kt`, `EditorDialogs.kt` | top bar (page label with « · PDF» for notebooks with PDF pages, «Renombrar libreta…» in ⋯), tool bar + contextual row (widths, favorite colors, palette, favorite pens, eraser / lasso options), selection menu (kept inside the canvas, wrapping), pages sheet/rail («Todas / Marcadas»), color picker, add page, paper, export, search, crop, text style, insert PDF |
| `EditorModel.kt` | one open notebook: element cache, undo log, selection, text session, every editing action (each one operation), the «Escritura a texto» edits (replace ink with text, insert into a box, scratch-out / split / join); an undo / redo refused because another session changed the same rows shows the core's message as it is («Otro cambio impide deshacer») and reloads the pages |
| `NotebookView.kt` | the canvas: layout, zoom, tiles, overlays, front-buffered wet ink, pen/finger/hover/mouse input, palm rejection, gesture-navigation exclusion, in-place text editing (TeX errors and the core's formula-limit notice under the box; the notice also under the selection menu of a selected box) |
| `WetInk.kt` | wet ink built incrementally (settled pieces outlined once, only the live tail per sample; dirty-rect front-buffer redraws); looks like the committed ink (opacity layer, pencil pressure + grain, highlighter drawn in the view with the page's highlighter blend) |
| `Handwriting.kt`, `HandwritingUi.kt` | «Escritura a texto»: ML Kit Digital Ink (Spanish model, consented download) and the mode's session (0.8 s pause, shimmer); consent dialog, contextual row, lasso «Convertir a texto» sheet. The geometry (lines, words, baseline/x-height, placement and frame, new-region trigger, insertion point, gestures over typed text) and the one-step edits are the core's since review round 2: `dev.libreta.core.HandwritingLayout` and `OperationLog.replaceInkWithText` / `insertHandwriting` (`core/.../Handwriting.kt`, pinned by `conformance/handwriting/`); the app only measures the text (`TextBoxPainter`) and recognizes |
| `Documents.kt` | documents from other apps read without holding them in memory: PDF or `.libreta` told by content, `.libreta` streamed into the core's `openArchive` (a package from Lecturas is received into its notebook, see "Receiving from Lecturas"), PDFs through a temporary file in the cache (removed after the import; leftovers older than a day at launch) |
| `Adaptive.kt` | window width classes (compact < 600 dp, medium < 840 dp, expanded) and what each gets (see "Layouts" below) |
| `AppIcons.kt` | the toolbar icons of the mockups, from the same SVG paths as the Apple apps' `AppIcon` |
| `RenderService.kt`, `DisplayListPainter.kt`, `TextBoxPainter.kt`, `Fonts.kt` | tile/preview/thumbnail/cover rendering on 2 background threads (page versions are process-wide, so the caches, which outlive an editor, never hand a reopened notebook its older tiles); one `PageInk` per page shares outlines and Android paths between its versions (see "Rendering a heavy page"); core display lists → `Canvas` (items outside the clip skipped; highlighter layer with its fills' blend: multiply, normal on dark paper; pencil grain computed only where the stroke covers); Markdown + math text boxes (`StaticLayout`, rules of the Apple drawer; a formula takes its run's size) |
| `MathSupport.kt` | MathJax in `androidx.javascriptengine` (fallback: hidden WebView, network blocked) |
| `PdfPages.kt`, `AndroidImageCodec.kt`, `Exports.kt` | `PdfRenderer` (visible region only on screen), image codec, `.libreta`/PDF/PNG/JPEG export on their own thread (cancellable, with progress), PDF export in vectors |
| `RuledText.kt` | typed text on ruled paper (review round 6): a new box's first baseline on the rule of the line it was started in, kept on its rule when the box is restyled |
| `Tools.kt`, `Formatting.kt` | tool settings (persisted; in memory under tests), palette; Spanish dates and messages |

Build: `shared/mathjax/` and `shared/fonts/` are copied into the APK's assets by the `libretaSharedAssets` task
(generated source directory), so there is a single copy of each in the repository.

### Layouts

Three widths (`Adaptive.kt`, Material 3 window size classes; tested by `RoundTwoTest` with `wm size`):

| Width | Library | Editor | New notebook |
| --- | --- | --- | --- |
| compact (< 600 dp, phones) | modal drawer, covers ≥ 150 dp | search / add page / export in «Más opciones»; thumbnails in a bottom sheet (opened fully expanded); tools (40 dp buttons) above their contextual row | one scrolling column |
| medium (600–839 dp: unfolded foldables, tablets in portrait) | modal drawer, covers ≥ 172 dp, more spacing | those actions in the top bar; the thumbnails button shows a side rail | two panes: preview, title and title toggle on the left, choices on the right |
| expanded (≥ 840 dp, tablets) | permanent sidebar, covers ≥ 196 dp | the rail shown by default; from 1100 dp the tools and their contextual row share one bar | two wider panes |

Rows that may not fit (review round 3; checked at 360 dp, the narrowest phone width considered, by `RoundThreeTest`):

- The tools scroll with a fade at the edge that hides some; «Insertar» (Fórmula, Imagen, Cámara, Páginas de un PDF)
  stays pinned at the end of the row, outside the scrolling part, as in the mockup.
- The pens' contextual row shows as many favorite colors as leave room for the palette button, the three widths and ☆
  «Guardar como pluma favorita» (`ContextRowFit`: 3 at 360 dp, 5 at 448 dp, at most 7; the rest are in «Más colores»);
  what still does not fit (shape chips, «Línea recta», favorite pens) scrolls, with the same fade.
- «Escritura a texto» without the model: the hint wraps (up to three lines) beside «Descargar modelo», which never
  scrolls away.
- The lasso selection's menu is measured and kept 8 dp inside the canvas (moved left at the right edge, below the
  selection when there is no room above, clamped at the bottom); its actions wrap to a second row when the canvas is
  narrower than the menu (`SelectionMenuPlacement`).
- «Añadir página» / «Cambiar papel»: paper colors are the new-notebook sheet's circular swatches with names, sizes and
  orientations are chips, all wrapping; template names take two lines (hyphenated in Spanish) under 68 dp cells.
  Template previews on black paper are drawn on white (thin dark rules vanish at thumbnail size and the ten looked
  alike), in both places.
- Template previews (review round 4) follow the Apple apps' swatch rule (`PaperSwatch`, SPEC «Paper swatches»): the
  top-left third of the page (whole for `PaperSwatch.WHOLE_PAGE_TEMPLATES`: «Lisa», «Cornell», «Fichas», columns; and for the new-notebook sheet's large preview), lines
  ≥ 0.75 dp, dots ≥ 0.8 dp, line colors a quarter further from the paper: «Punteada», «Isométrica» and the grids no
  longer look like «Lisa».
- Page thumbnails reserve their page's shape before the bitmap arrives (review round 4), so the pages sheet measures
  its final height when it opens (with 1–3 pages it used to open at the empty thumbnails' height). The rail's «Todas /
  Marcadas» chips wrap as whole chips (a word is never split).
- Color swatches get a 1 dp ring in onSurfaceVariant when their contrast with the toolbar is under 1.6 (`SwatchRing`:
  black and ink blue on the dark toolbar, white on the light one). The rail's four page actions are equal 38 dp
  buttons (48 dp ones did not fit its 168 dp and the last was squeezed).

### Export

Exports run in the app's scope (not the dialog's) on a single export thread, page by page, with a progress bar and
«Cancelar»; the store thread is only used to read. A PDF page is drawn by the platform `PdfDocument` (Skia: vectors,
selectable text). A page whose background is a PDF is composed by the core's `PdfComposer` (Android only; not part of
the conformance corpus): the source PDF page goes in as a Form XObject (its fonts and text kept, crop box and rotation
respected) between the paper drawn under it and the ink/text drawn over it, so a PDF of a PDF stays small and its text
stays text. A source the core cannot read falls back to a raster page. A layer may carry a `frame` (x, y, w, h in output
points; additive, used by Lecturas to stack an annotation overlay or to place one page): the source page is drawn
inside it instead of over the whole output page.

### Input

- `TOOL_TYPE_STYLUS` draws with the current tool: pressure, `AXIS_TILT` (degrees from perpendicular), azimuth from
  `AXIS_ORIENTATION`; every historical sample is used. The orientation is read by the activity (`PenOrientation`,
  review round 4): on Android 15 the event that reaches the canvas inside Compose's `AndroidView` is the same object
  but its orientation reads 0 (the raw value is lost on the way down the view tree; reading it in
  `Activity.dispatchTouchEvent` works, also for injected events), and every stroke stored azimuth 270°. Ink starts
  only on the paper (12 dp of slack): a pen landing in the gray around the pages stores nothing; `requestUnbufferedDispatch` for the pen. `BUTTON_STYLUS_PRIMARY`
  held or `TOOL_TYPE_ERASER` erases with the current eraser mode/size. Hovering shows the tool's cursor.
- «Mano» (`EditorTool.HAND`, added 2026-12-11: «no puedes navegar un PDF con el lápiz»; docs/SPEC.md "UI", **Mano**):
  first in the tool bar (Material `PanTool`, TalkBack «Mano: desplazar y ampliar», test tag `tool.hand` like the Apple
  apps' identifier; the other tools keep `tool:<raw>`), no contextual row. While it is the tool, every pointer — S Pen,
  finger (also with «Dibujar con el dedo»), mouse / trackpad click-drag — starts a `Gesture.Navigate(hand = true)` in
  `NotebookView.onTouchEvent`: drag scrolls in both axes with the same fling and clamping as a finger, a second pointer
  (finger or pen) joins the pinch (25–800 %), palms are left out as usual. A hand gesture never selects, never opens a
  text box, never opens the long-press menu, and its taps (one, two or three fingers) do nothing (no select, no
  undo / redo: «Mano» edits nothing); hovering shows no nib. Android has no double-tap zoom toggle, so there is none
  here either. The S Pen's side button held and the eraser end still erase (the S Pen button is Android's deliberate
  temporary switch to the eraser, as with every tool; the Pencil's double tap is the Apple equivalent). It is a normal
  tool otherwise: persisted in the preferences JSON (`"tool": "hand"`), and it becomes `previousTool` when another tool
  is chosen. Covered by `HandToolTest` and `ToolSettingsTest.handIsAToolThatIsRemembered`.
- Fingers: once a stylus has been seen, one finger pans (with fling), two fingers pan and pinch-zoom (25–800 %), a
  finger tap selects a text box or image (double tap edits text; with «Texto» a finger tap writes a box), a long press
  opens «Pegar / Seleccionar todo / Nuevo texto aquí» (a non-modal menu: the pen keeps drawing while it is open), a
  two-finger tap undoes and a three-finger tap redoes. Before any stylus (or with «Dibujar con el dedo») one finger
  draws; a second finger turns that touch into navigation. A pen landing while a palm already touches takes over (the
  palm is ignored), and the stroke ends when the pen lifts even if the palm stays.
- Palm rejection: contacts reported as palms (`TOOL_TYPE_PALM`, `FLAG_CANCELED`, or a contact over 20 mm) never draw,
  also with «Dibujar con el dedo» (review round 4); they and touches
  within 2 s of pen use never open the long-press menu and never undo/redo; two/three-finger taps right after the pen
  are ignored too. Palms never pan, zoom or fling either (review round 3): a pointer once seen as a palm is left out of
  the gesture's focus and span (with only palms down nothing moves; when the set of counted pointers changes the
  focus starts again, so nothing jumps), a gesture a palm took part in does not fling, and a contact the system
  cancels as a palm (`ACTION_CANCEL` with `FLAG_CANCELED`) puts the page back where the gesture found it.
- Gesture navigation: a 200 dp band (the system maximum) around where the pen hovers or writes is excluded from the
  Back edge swipe on both sides, and a Back that the system still sends during or just after a pen stroke is ignored.
- Rotation and resizing keep the content point under the upper third of the screen where it was (same page, same
  place).
- Wet ink: see `WetInk.kt` above; a highlighter's wet stroke is drawn by the view (blended like the committed one:
  multiplied, normal on dark paper),
  the other pens go through the front buffer. While a front-buffered stroke is written the view itself is not
  invalidated (review round 3: it used to redraw the pages, tiles and overlays on every pen sample, ~40 draws per
  stroke on the emulator, competing with input on the main thread); it draws again when the stroke ends, snaps to a
  shape or something else changes.
- Drawing: the page preview is drawn under a page only where its tiles are missing; once the visible tiles (current
  or stale) cover it, nothing is drawn twice (no full-screen overdraw on every pan or zoom frame). With neither tiles
  nor a preview yet (a cold open), the paper itself (color, rules, grid, dots from the core's geometry) is drawn at
  once, with a thin indeterminate bar along the top of the page while its ink renders.
- What the view draws over the tiles — the selection (also while dragged), the eraser's preview pieces and strokes
  committed but not in the tiles yet — is drawn as the tiles draw it (review round 5): `PageRenderer.onPage` resolves
  automatic ink for the page's paper, and highlighter fills go into a layer with the page's blend.
- Text (review round 5): with «Texto», a tap off the paper (the gray around and below the pages, beyond the 12 dp
  slack) starts no box — a finger pans instead, a pen does nothing; a box asked for near an edge starts on the page
  (x and y clamped). While a box is edited it stays, with its TeX note, 16 dp above the canvas's bottom (the keyboard's
  text bar): near the end of the last page the canvas may scroll past it by what that needs, and goes back when the
  editing ends.
- Text on ruled paper (review round 6, `RuledText`): a box started with «Texto», «Nuevo texto aquí» or «Fórmula» on a
  ruled template puts its first baseline on the rule of the line it was started in (the first rule at or below the
  point, when at most one spacing away; above the first line's band and below the last rule it starts 10 pt above
  the point, as on other papers; «Ajustar a los renglones» in the text tool's row, on by default, turns it off); a box
  whose first baseline sits on a rule (±0.5 pt) keeps it there when its size,
  font or mode changes («Estilo del texto»). The `EditText` lays its lines out as the painter does (no font padding,
  no fallback line spacing), so the text sits on the rule while typing and does not move when the editing ends.
  Later lines keep the font's own line height.
- Mouse/trackpad: wheel scrolls, Ctrl + wheel zooms.

### Receiving from Lecturas

docs/SPEC.md «Receiving notes from Lecturas». Lecturas sends an explicit `Intent(ACTION_VIEW)` with
`setPackage("dev.libreta.app")`, a `content://` URI of its `FileProvider`, type `application/vnd.libreta+json` and
`FLAG_GRANT_READ_URI_PERMISSION`; the user may also share the file to Libreta (`ACTION_SEND`). The existing VIEW and
SEND intent filters already match both (no manifest change, no new exported component: the activity only reads the
URI it was granted). `AppViewModel.importDocument` streams it into `store.openArchive(input, folder)`: a package with
`append` lands in «Notas — <Título>» (created the first time, in the folder the library shows), the snackbar shows
`ArchiveReceiveResult.message` (the Apple wording) and the editor opens at the first appended page (its last page when
everything had already arrived). An editor already showing that notebook gets a new `EditorModel`; `MainActivity`
composes `EditorScreen` inside `key(model)` (and the canvas `AndroidView` is keyed on its `NotebookView`), so a fresh
canvas opens at that page like a cold open (review round 3: the `AndroidView` kept the first canvas, so the received
page was announced but page 1 stayed on screen); the pages grid scrolls to the current page when it appears.
`ReceiveTest` (instrumented) sends both intents from another package: the test APK's `LecturasTestProvider`
(src/androidTest only, never in the app) serves the conformance archives `archives/lecturas-*.libreta`; it checks
that the canvas on screen belongs to the new editor and has the expected page in the middle of the view.

### Tests

JVM (`app/src/test`): `FormattingTest`, `ToolSettingsTest`, `DocumentsTest` (PDF sniffing, bounded streaming copy),
`AdaptiveTest` (width classes), `HandwritingLayoutTest` (through the core's `HandwritingLayout`: the Apple tests' Hershey
fixtures: lines, words, baseline/x-height, placement, ruled snapping, gestures, escaping, accuracy), `NetworkSourceTest`
(no network API outside the model download), `WordingTest` (Apple glossary, vos), `RoundThreeLayoutTest` (swatch rings,
how many colors the pens' row shows, the selection menu's placement, folder counts and « · PDF», template previews on
black paper), `RoundFourLayoutTest` (where Back goes from a folder, the paper swatch geometry and colors),
`RoundSixLayoutTest` (`RuledText` on every template, `SearchHighlight` runs over UTF-16 ranges, TeX error message runs),
`RoundFiveLayoutTest` (`PageInk`: a new version outlines only new or changed strokes and equals the core's display
list, erased strokes are let go, a superseded build stops; «1 elemento»; «Se elimina en n días»; former page numbers;
the Papelera's confirmation wording).

Instrumented (`app/src/androidTest`, on `libreta_e2e`), each against a throwaway library (`TestLibrary`): the pen is
real injected `MotionEvent`s (`Stylus.kt`: `UiAutomation.injectInputEvent`, stylus source, pressure, tilt,
orientation, side button, eraser tool type, hover; fingers and two-finger pinches; mouse drags).

| Test | Covers |
| --- | --- |
| `LibraryTest` | CA1 (new notebook with cover + paper through the sheet, shown in the library), CA13 (folders, rename, move, duplicate, favorites, trash + restore, search over titles and typed text), Back through drawer → search → subfolder → folder → «Todas», the search field focused when it opens |
| `InkTest` | CA2 (5 pens with pressure/tilt; blobs byte-equal after relaunch through a fresh connection), CA4 (fingers do not ink once a pen is seen; a pen writing with a resting palm; pinch zoom and two-finger pan; zoom limits), side button / eraser end, hover, the pen's orientation stored as azimuth (±90°, 45°, 180°), CA6 (the recorded `conformance/ink/shapes.json` strokes replayed with the pen and held: line, arrow, rectangle, ellipse, triangle) |
| `HandToolTest` | «Mano» through the real tool bar: first tool, its TalkBack label, no contextual row; pen / finger taps select nothing and draw nothing; an S Pen drag, a finger drag, a mouse drag and a finger with «Dibujar con el dedo» each scroll the pages (the on-screen y of a page point moves > 100 px) with the element count unchanged; pinch in and out zoom; choosing «Bolígrafo» again draws (and «Mano» is the previous tool); the side button and eraser end still erase |
| `EditTest` | CA5 (precise and stroke erasers; free-form lasso over stroke + highlighter + text with math + image; move, scale, rotate, recolor, width, copy/paste to another page, duplicate, delete — each undone in one step; rectangular lasso; tap select), CA8 (image insert, move, scale, rotate, crop, persistence, `.libreta` with its asset) |
| `TextTest` | CA7 (Markdown + inline/display math typeset on the device; TeX error message under the box while typing and after the source once rendered), the keyboard insets (canvas ends at the text bar, the bar at the keyboard, the box stays visible) |
| `HandwritingTest` | CA7 «Escritura a texto»: the mode with the pen (text on the ink's baseline, size from the x-height, one undo restores the ink), the consent dialog and «Ahora no», «Descargar» offline («Sin conexión…», «Reintentar», «Cancelar», no traffic), ML Kit reading the three Hershey phrases (≥ 90 %, no traffic while recognizing; the model is downloaded once — skipped without network), lasso «Convertir a texto» |
| `ReviewFixesTest` | review round 1: reopened notebooks show current tiles, exports from dialogs (share, cancel), the side rail on large screens, palm/long-press/next stroke, palm taps never undo, a finger tap with «Texto», edge strokes vs Back, rotation keeps the page, a low text box keeps the keyboard, vector PDF of a PDF, incremental wet ink that matches the committed ink, «Formas» shapes, drag-to-reorder thumbnails, whole cover captions |
| `PaperTest` | CA11 (the 512 paper combinations render from core geometry; paper change of a page / the notebook keeps content in place) |
| `CrossPlatformTest` | CA10 (the CLI's `.libreta` opened as a `content://` document imports identically and is exported back; a notebook made on the device is exported through the share sheet), PDF and PNG export |
| `NoNetworkTest` | CA15 (INTERNET only for the model download; no transport backend for ML Kit's logging; a whole session — ink, text with math, exports, PDF import, the handwriting tool without consent — makes zero bytes of traffic) |
| `ConformanceOnDeviceTest` | CA3 on the device: the whole corpus (every directory of `conformance/`, handwriting included; a build-time list makes a new directory fail until it runs here) with Android's ICU/SQLite/codecs and MathJax in the device's JavaScript engine (byte-equal SVG) |
| `RoundTwoTest` | review round 2: a 24 MB `.libreta` from another app imports as a stream (heap growth well under the file size), PDFs through temporary files (import and «Insertar PDF»), undo over another session's change says «Otro cambio impide deshacer», the formula-limit notice (selected and while editing), tablet-landscape and foldable layouts |
| `RoundThreeTest` | review round 3: the selection menu at the right edge stays in the canvas and «Eliminar» works; every paper color whole (and «Negra» chosen) in «Cambiar papel» and «Añadir página» at 360 dp, «Pentagrama» not cut; «Insertar», the three widths, ☆ and «Descargar modelo» in view at 360 dp, the selection menu wrapping there; the pages sheet showing whole thumbnails; «Marcadas»; «Renombrar libreta…»; palms (`TOOL_TYPE_PALM`, 40 mm, canceled) never scroll while a finger does; a front-buffered stroke draws the view at most 3 times; `**bold**` inside a heading stays bold |
| `RoundFourTest` | review round 4: a highlight on «Negra» reads yellow in tiles and thumbnails (and the wet highlighter's blend); the pages sheet of 1-, 2- and 3-page notebooks on a 448 dp phone with thumbnails held back; the pen-orientation recorder; system bar icons after `cmd uimode night yes/no`; dots / isometric / grid previews differ from «Lisa»; the rail's chips on one line; strokes starting off the paper store nothing; palms never draw with «Dibujar con el dedo»; labeled radio rows; a typed box stored on `ON_STOP` |
| `RoundFiveTest` | review round 5: ten quick strokes on a 2000-stroke page (1000 ballpoint, 800 pencil, 200 highlighter) keep the Java heap under 70 % of the limit and outline only the new strokes, also while the page is still rendering for the first time; a cold open draws the paper's rules in its first frame (bar while the ink renders); «Texto» taps under the last page start nothing; the Papelera asks before deleting forever and shows covers, thumbnails, page numbers and days left; the search field keeps its query after opening a hit; «1 elemento». `RoundFourTest` also checks a selected (and dragged) highlight and day ink on «Negra»; `TextTest` a TeX note under a box at the bottom of the last page and a heading-sized formula |
| `RoundSixTest` | review round 6: a «Texto» box on ruled paper writes on the rule of the line tapped while typing and once stored, and keeps it when restyled (a blank page unchanged); search rows show `text` with the matches bold (the user's « » as typed); a TeX error's message upright at the run's size, the TeX it quotes in monospace |
| `ReceiveTest` | LR7: an explicit VIEW intent and a SEND from another package (`content://` of the test APK's `LecturasTestProvider`) resolve to `MainActivity` and go through `openArchive`: «Notas — …» created and opened at page 1, a later package appends 2 pages and opens at the first of them, a re-send opens the last page (each time the canvas on screen shows that page, not only `currentIndex`); snackbars with the core's wording |
| `RealPdfOnDeviceTest` | opt-in (`make android-real-pdf`, skipped otherwise): a real PDF imported through the app, timed and searched (2026-12-10: the user's 446-page scanned book, OCR text in Form XObjects, 10.2 s on the emulator; «Cauchy-Riemann» 31 hits, «analítica» 50) |
| `PerfTest` | CA12, informational, only with `make perf-android` (skipped otherwise): frame times panning and zooming a 2000-stroke page and while the pen writes, opening a 300-page notebook |

**A cold emulator** (review round 2: 21 of 45 injected-input tests once timed out on a first cold run, then passed):
the run is made deterministic at three levels. `app/scripts/prepare-emulator.sh` (run by `make e2e-android` after
boot) waits for the boot animation and the package manager, turns animations and the system's «not responding»
dialogs off (`hide_error_dialogs`), resets rotation and any `wm size`/`density` override left by an interrupted run,
keeps the screen awake and unlocked, closes the shade and system dialogs, and waits (≤ 120 s) for a focused window
and a 1-minute load under the core count. Every editor test then proves that injected events reach the app's window
before injecting anything (`DeviceState.ensureInputReaches`: a mouse hover, which neither inks nor counts as pen or
palm, seen by the window's callback); when they do not, it saves the evidence, clears the usual culprits (system
dialogs, shade, keyguard, a foreign focused window gets Back) and probes again, and fails at once with the window
and input state otherwise. A failing test leaves a screenshot and `dumpsys window/input/activity` in the additional
test output (`DiagnosticsOnFailure`), and `app/scripts/save-test-artifacts.sh` keeps each run's JUnit results,
additional output and device log in `e2e-artifacts/android/<UTC time>/` (last 5 runs), pass or fail. Booting,
preparing, keeping the evidence and shutting down live in `app/scripts/with-emulator.sh` (also used by
`make e2e-android-only`, `make android-real-pdf` and `make perf-android`).

**One emulator run at a time** (review round 6): several agents or terminals may want `emulator-5584`, so
`with-emulator.sh` holds the lock directory `/private/tmp/libreta-android.lock` (`app/scripts/emulator-lock.sh`) from
before the boot until after the shutdown. Its `owner` file is the holder's pid and start time; another run waits
(printing who holds it, up to `LIBRETA_ANDROID_LOCK_WAIT` seconds, 90 minutes by default), a lock whose holder is gone
— a dead pid, or a pid that now belongs to a process started at another time — is taken over, and one without an
owner file is stale after 30 s. `make e2e-android` no longer refuses up front when the port is taken: it waits for
the lock, then refuses only if an emulator not started by a run holds the port. `app/scripts/test-emulator-lock.sh`
(run by `make android`) tests waiting, takeover, giving up and release with a throwaway lock. Anything that talks to
the AVD by hand should go through these targets (or `with-emulator.sh`) rather than booting it directly.

`make e2e-android` then imports `android-export.libreta` and `android-roundtrip.libreta` (pulled from the additional
test output) with the Swift CLI into a temporary library and re-exports them: they must be unchanged, and the round
trip must equal the CLI's original (`app/scripts/check-libreta-roundtrip.py`, ids and timestamps aside; a pencil stroke's implicit grain, its id's
seed, is made explicit first, since an imported copy carries it as `grain`).

### Rendering a heavy page

Review round 5 (a 2000-stroke page ran out of the 192 MB heap after a few strokes): every page has one `PageInk`
(RenderService.kt), shared by all its `PageScene`s — one per drawing version — and by thumbnails of the open page.
It keeps each stroke's outline by element id while the element's content is unchanged, and the Android path built
from each outline path (by identity), so a new version outlines and builds only what is new or changed; erased strokes
are let go when the next list is built. One display list of a page is built at a time (the page's lock); a cold build
outlines the missing strokes on up to four cores first. Asking for a newer version of a page drops the queued tile and
preview jobs of older ones, and a build for an old version stops at its next stroke (what it outlined stays). Render
jobs log exceptions; errors such as `OutOfMemoryError` are not caught. The editor keeps scenes only for the visible
pages and their neighbours. Drawing skips items outside the canvas's clip (a tile draws only its strokes), and the
pencil grain is computed only over the pixels the stroke covers. On the CPU-rendered test emulator the cold open of
that page went from 26 s to 8.4 s until every visible tile was drawn (rules from the first frame); ten strokes peak at
≈ 80 MB of heap.

### Not yet

- «Escritura a texto» recognizes Spanish only (the SPEC also names English; one model keeps the consented download at
  20 MB).
- Thumbnails do not scroll the list by themselves while a page is dragged near its edge (drop it on a visible
  thumbnail, or use «Mover antes / después»).
- No physical S Pen device has been measured (the agents may not touch the user's devices). On the emulator with the
  Mac's GPU (`make perf-android`, 2026-12-10, review round 3) CA12 holds: pan over a 2000-stroke page p50 17.0 ms /
  p95 17.5 ms, zoom p50 16.9 / p95 17.3 ms (budget p95 ≤ 33 ms; frames are capped by the emulator's 60 Hz display),
  300-page open 459 ms (< 1 s); window frames while the pen writes p95 17.4 ms (the wet ink itself goes through the
  front buffer, outside these frames: input → ink latency is not measured on Android yet). On the software renderer
  (`ANDROID_PERF_GPU=swiftshader_indirect`, what e2e-android runs on) pan p95 is 173 ms and zoom 186 ms (250 / 201 ms
  before the preview overdraw was removed): SwiftShader fills every pixel on the CPU, which says little about a phone.
  To check on the S26 Ultra by hand: install the debug APK, open a 2000-stroke page (`PerfTest` builds one) and read
  `adb shell dumpsys gfxinfo dev.libreta.app` after panning and zooming.
- The Apple and CLI text drawers (`App/Shared/Render/CoreTextBoxDrawer.swift`, `Sources/libreta/Render/
  CoreTextBoxDrawer.swift`) still toggle bold and italic (`**b**` inside a heading turns bold off there); Android
  fixed it in review round 3 (emphasis adds to the paragraph's style), the Apple side is the App agent's.
