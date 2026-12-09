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
| `Ink.kt`, `InkTools.kt` | `Ink/` (outlines, smoothing, stabilizer; eraser, lasso, shape fitting) |
| `Render.kt`, `Covers.kt` | `Render/`, `Paper/`, `Covers/` (display lists, paper geometry, covers) |
| `Math.kt` | `Math/` (spans, typesetter over a `MathEngine`, SVG → vector paths) |
| `PdfReader.kt`, `Pdf.kt` | `PDF/` (parser adapted from Lienzo; import, page sizes, text extraction) |

Tests: `src/testFixtures/kotlin/dev/libreta/core/conformance/` holds the corpus runner (shared with the app's
instrumented tests); `src/test/kotlin/dev/libreta/core/` the JVM tests (`ConformanceTest`, `CrossPlatformTest`,
`CoreTest`) and the JVM implementations of the platform seams (`JvmImageCodec`, `CachedMathEngine`).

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
`OutOfMemoryError` while parsing becomes the same error. The app still calls the `ByteArray` forms
(`AppViewModel`, exports); moving it to the `File`/stream forms is app work.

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
  Studio's JBR 21; `CoreTest.graphemesAreExtendedClusters` guards it), Swift's whitespace sets, UTF-8 byte order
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
  the CLI exactly as in Kotlin (re-exports compared modulo ids and timestamps);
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

### Files (`app/src/main/kotlin/dev/libreta/app/`)

| File | What |
| --- | --- |
| `LibretaApplication.kt`, `LibraryConfig.kt` | installs the core seams (image codec, PDF thumbnails, fonts, MathJax); the one store per process, its single store thread (`Libraries.dispatcher`), `LibraryConfig.overrideRoot` for tests |
| `MainActivity.kt` | edge-to-edge activity; system pickers (documents, photo picker, camera, «Guardar en Archivos»), share sheet (FileProvider), VIEW/SEND intents (`.libreta`, PDF, images) |
| `AppViewModel.kt` | library state (filters, folders, trash, search), imports/exports, the open notebook |
| `LibraryScreen.kt`, `NewNotebookSheet.kt`, `Common.kt`, `Theme.kt` | library (drawer, covers grid, folders, search, sort, «Nueva», menus, trash), new notebook / cover sheet, shared dialogs, light/dark theme |
| `EditorScreen.kt`, `EditorDialogs.kt` | top bar, tool bar + contextual row (widths, favorite colors, palette, favorite pens, eraser / lasso options), selection menu, pages sheet/rail, color picker, add page, paper, export, search, crop, text style, insert PDF |
| `EditorModel.kt` | one open notebook: element cache, undo log, selection, text session, every editing action (each one operation), the «Escritura a texto» edits (replace ink with text, insert into a box, scratch-out / split / join) |
| `NotebookView.kt` | the canvas: layout, zoom, tiles, overlays, front-buffered wet ink, pen/finger/hover/mouse input, palm rejection, gesture-navigation exclusion, in-place text editing |
| `WetInk.kt` | wet ink built incrementally (settled pieces outlined once, only the live tail per sample; dirty-rect front-buffer redraws); looks like the committed ink (opacity layer, pencil pressure + grain, highlighter multiplied in the view) |
| `HandwritingLayout.kt`, `Handwriting.kt`, `HandwritingUi.kt` | «Escritura a texto»: the port of the Apple apps' `HandwritingLayout` (lines, words, baseline/x-height, placement, new-region trigger, gestures over typed text); ML Kit Digital Ink (Spanish model, consented download) and the mode's session (0.8 s pause, shimmer); consent dialog, contextual row, lasso «Convertir a texto» sheet |
| `AppIcons.kt` | the toolbar icons of the mockups, from the same SVG paths as the Apple apps' `AppIcon` |
| `RenderService.kt`, `DisplayListPainter.kt`, `TextBoxPainter.kt`, `Fonts.kt` | tile/preview/thumbnail/cover rendering on 2 background threads (page versions are process-wide, so the caches, which outlive an editor, never hand a reopened notebook its older tiles); core display lists → `Canvas` (highlighter layer in multiply, pencil grain); Markdown + math text boxes (`StaticLayout`, rules of the Apple drawer) |
| `MathSupport.kt` | MathJax in `androidx.javascriptengine` (fallback: hidden WebView, network blocked) |
| `PdfPages.kt`, `AndroidImageCodec.kt`, `Exports.kt` | `PdfRenderer` (visible region only on screen), image codec, `.libreta`/PDF/PNG/JPEG export on their own thread (cancellable, with progress), PDF export in vectors |
| `Tools.kt`, `Formatting.kt` | tool settings (persisted; in memory under tests), palette; Spanish dates and messages |

Build: `shared/mathjax/` and `shared/fonts/` are copied into the APK's assets by the `libretaSharedAssets` task
(generated source directory), so there is a single copy of each in the repository.

### Export

Exports run in the app's scope (not the dialog's) on a single export thread, page by page, with a progress bar and
«Cancelar»; the store thread is only used to read. A PDF page is drawn by the platform `PdfDocument` (Skia: vectors,
selectable text). A page whose background is a PDF is composed by the core's `PdfComposer` (Android only; not part of
the conformance corpus): the source PDF page goes in as a Form XObject (its fonts and text kept, crop box and rotation
respected) between the paper drawn under it and the ink/text drawn over it, so a PDF of a PDF stays small and its text
stays text. A source the core cannot read falls back to a raster page.

### Input

- `TOOL_TYPE_STYLUS` draws with the current tool: pressure, `AXIS_TILT` (degrees from perpendicular), azimuth from
  `AXIS_ORIENTATION`; every historical sample is used; `requestUnbufferedDispatch` for the pen. `BUTTON_STYLUS_PRIMARY`
  held or `TOOL_TYPE_ERASER` erases with the current eraser mode/size. Hovering shows the tool's cursor.
- Fingers: once a stylus has been seen, one finger pans (with fling), two fingers pan and pinch-zoom (25–800 %), a
  finger tap selects a text box or image (double tap edits text; with «Texto» a finger tap writes a box), a long press
  opens «Pegar / Seleccionar todo / Nuevo texto aquí» (a non-modal menu: the pen keeps drawing while it is open), a
  two-finger tap undoes and a three-finger tap redoes. Before any stylus (or with «Dibujar con el dedo») one finger
  draws; a second finger turns that touch into navigation. A pen landing while a palm already touches takes over (the
  palm is ignored), and the stroke ends when the pen lifts even if the palm stays.
- Palm rejection: contacts reported as palms (`TOOL_TYPE_PALM`, `FLAG_CANCELED`, or a contact over 20 mm) and touches
  within 2 s of pen use never open the long-press menu and never undo/redo; two/three-finger taps right after the pen
  are ignored too.
- Gesture navigation: a 200 dp band (the system maximum) around where the pen hovers or writes is excluded from the
  Back edge swipe on both sides, and a Back that the system still sends during or just after a pen stroke is ignored.
- Rotation and resizing keep the content point under the upper third of the screen where it was (same page, same
  place).
- Wet ink: see `WetInk.kt` above; a highlighter's wet stroke is drawn by the view (multiplied like the committed one),
  the other pens go through the front buffer.
- Mouse/trackpad: wheel scrolls, Ctrl + wheel zooms.

### Tests

JVM (`app/src/test`): `FormattingTest`, `ToolSettingsTest`, `HandwritingLayoutTest` (the Apple tests' Hershey
fixtures: lines, words, baseline/x-height, placement, ruled snapping, gestures, escaping, accuracy), `NetworkSourceTest`
(no network API outside the model download), `WordingTest` (Apple glossary, vos).

Instrumented (`app/src/androidTest`, on `libreta_e2e`), each against a throwaway library (`TestLibrary`): the pen is
real injected `MotionEvent`s (`Stylus.kt`: `UiAutomation.injectInputEvent`, stylus source, pressure, tilt,
orientation, side button, eraser tool type, hover; fingers and two-finger pinches).

| Test | Covers |
| --- | --- |
| `LibraryTest` | CA1 (new notebook with cover + paper through the sheet, shown in the library), CA13 (folders, rename, move, duplicate, favorites, trash + restore, search over titles and typed text) |
| `InkTest` | CA2 (5 pens with pressure/tilt; blobs byte-equal after relaunch through a fresh connection), CA4 (fingers do not ink once a pen is seen; a pen writing with a resting palm; pinch zoom and two-finger pan; zoom limits), side button / eraser end, hover, CA6 (the recorded `conformance/ink/shapes.json` strokes replayed with the pen and held: line, arrow, rectangle, ellipse, triangle) |
| `EditTest` | CA5 (precise and stroke erasers; free-form lasso over stroke + highlighter + text with math + image; move, scale, rotate, recolor, width, copy/paste to another page, duplicate, delete — each undone in one step; rectangular lasso; tap select), CA8 (image insert, move, scale, rotate, crop, persistence, `.libreta` with its asset) |
| `TextTest` | CA7 (Markdown + inline/display math typeset on the device; TeX error message under the box while typing and after the source once rendered), the keyboard insets (canvas ends at the text bar, the bar at the keyboard, the box stays visible) |
| `HandwritingTest` | CA7 «Escritura a texto»: the mode with the pen (text on the ink's baseline, size from the x-height, one undo restores the ink), the consent dialog and «Ahora no», ML Kit reading the three Hershey phrases (≥ 90 %, no traffic while recognizing; the model is downloaded once — skipped without network), lasso «Convertir a texto» |
| `ReviewFixesTest` | review round 1: reopened notebooks show current tiles, exports from dialogs (share, cancel), the side rail on large screens, palm/long-press/next stroke, palm taps never undo, a finger tap with «Texto», edge strokes vs Back, rotation keeps the page, a low text box keeps the keyboard, vector PDF of a PDF, incremental wet ink that matches the committed ink, «Formas» shapes, drag-to-reorder thumbnails, whole cover captions |
| `PaperTest` | CA11 (the 320 paper combinations render from core geometry; paper change of a page / the notebook keeps content in place) |
| `CrossPlatformTest` | CA10 (the CLI's `.libreta` opened as a `content://` document imports identically and is exported back; a notebook made on the device is exported through the share sheet), PDF and PNG export |
| `NoNetworkTest` | CA15 (INTERNET only for the model download; no transport backend for ML Kit's logging; a whole session — ink, text with math, exports, PDF import, the handwriting tool without consent — makes zero bytes of traffic) |
| `ConformanceOnDeviceTest` | CA3 on the device: the whole corpus with Android's ICU/SQLite/codecs and MathJax in the device's JavaScript engine (byte-equal SVG) |

`make e2e-android` then imports `android-export.libreta` and `android-roundtrip.libreta` (pulled from the additional
test output) with the Swift CLI into a temporary library and re-exports them: they must be unchanged, and the round
trip must equal the CLI's original (`app/scripts/check-libreta-roundtrip.py`, ids and timestamps aside).

### Not yet

- «Escritura a texto» recognizes Spanish only (the SPEC also names English; one model keeps the consented download at
  20 MB).
- Core changes of 2026-12-09 the app does not use yet: the streaming `.libreta` import (exports already stream),
  `MathTypesetter.formulaNotice` under text boxes with more than 500 formulas, and showing the undo `conflict` message
  («Otro cambio impide deshacer») when another device or window changed the same ink.
