# Libreta — notes on the Apple apps

How the macOS and iPad apps (and the code they share) are put together. The behavior is specified in
[SPEC.md](SPEC.md) and the mockups in `docs/mockups/`; the core API in [CORE_API.md](CORE_API.md).

## Layout

```
App/
  project.yml            XcodeGen project (generated into App/Libreta.xcodeproj by `make app`; not checked in)
  Shared/                platform-neutral app code, compiled into the macOS app, the iPad app and the logic tests
    Model/               AppModel, LibraryModel, EditorModel, ToolState, PageLayout, SelectionGeometry
    Render/              RenderService (background renders), PageScene/PageRasterizer, CoreTextBoxDrawer, FontRegistry
    Views/               SwiftUI: library sidebar/grid/search/trash, new-notebook sheet, toolbar + contextual row, icons
    Support/             AccessibilityID, Theme (light/dark), PerfLog, PlatformServices, HandwritingRecognizer, messages
  Libreta/               macOS only: app entry + menus, library screen, editor screen, AppKit canvas, file panels
  LibretaPad/            iPad only: app entry, library screen, editor screen, UIKit canvas + Pencil input, pickers, share sheet
  LibretaPadTests/       iPad logic tests (no UI): Pencil sample replay into the ink engine, palm rejection, Pencil actions,
                         shortcuts, CA10 with the Mac CLI, no-network guard; Fixtures/ (recorded Pencil streams), Scripts/
  LibretaPadUITests/     iPad XCUITest suite on the simulator (CA1, CA2, CA4, CA5, CA7, CA8, CA10, CA11)
  LibretaTests/          logic tests (no UI; models, undo, tools, layout, geometry, rendering, no-network guard)
  LibretaUITests/        XCUITest acceptance suite (CA1, CA2, CA5, CA7, CA8, CA9, CA11, CA13) + perf measurement
shared/fonts/            OFL fonts bundled by the apps (Source Serif 4, JetBrains Mono, Caveat)
shared/mathjax/          MathJax bundle (copied into the app bundle; typesetting runs in JavaScriptCore, offline)
```

The macOS app is **not sandboxed** and has **no entitlements** at all (no network client/server, no App Transport
Security keys): its library is the same `~/Library/Application Support/Libreta` the `libreta` CLI uses, and stage 1
makes no network requests (`LibretaTests/NoNetworkTests` fails on any networking API in the app sources or on network
keys in `project.yml`). `LIBRETA_HOME` overrides the library location (every test uses a temporary one).

## Models

- `AppModel` opens the store (`LibraryLocation.resolve()`), owns the `LibraryModel`, the open `EditorModel` (one
  notebook per window), the `ToolState` and two `RenderService`s (pages; thumbnails and covers at utility QoS). On
  launch it runs the core's maintenance (trash older than 30 days, undo history, orphan assets) off the main thread
  and warms MathJax.
- `EditorModel` is the whole editing vocabulary, platform-neutral: every user gesture is **one** `OperationLog`
  operation (session `mac`, stable across relaunches so ⌘Z keeps working after reopening), written immediately
  (autosave is the database). It keeps an element cache per page and tells the canvas what changed through the
  `EditorCanvas` protocol (pages changed, page content changed, selection changed, scroll to page).
  External writes (the CLI, another window) are picked up every 2 s through SQLite's `data_version`.
- `ToolState`: current tool, widths/colors per tool (color `nil` = the paper's default ink, so black paper draws
  white), favorite colors, recent colors, favorite pens, eraser/lasso/shape options, stabilization. Persisted in
  `UserDefaults` (`libreta.tools.v1`), except with `LIBRETA_UI_TESTING=1`.
- Library views: covers sit at the bottom of a slot as tall as the grid's tallest cover, so titles and dates line up
  whatever the paper; search result thumbnails take their page's proportions; in the Papelera, «Vaciar Papelera» and
  every «Eliminar definitivamente» ask first (`TrashConfirmation`, Android's wording plus the number of items).

## Canvas (macOS)

`CanvasHostView` → `CanvasScrollView` (NSScrollView: magnification 25–800 %, trackpad pinch, ⌘-scroll, centering clip
view) → `CanvasDocumentView` (flipped; pages stacked with `PageLayout`: gap 16 pt, margin 24 pt) → one `PageView` per
page **near the visible area only** (a 300-page notebook opens with two or three views; views far away are dropped).

Each `PageView` is layer-backed, bounds = the page in points, y down; layers bottom to top:

| layer | content |
| --- | --- |
| base | the committed page (paper, PDF/background, every element) rendered off the main thread at the zoom's resolution (capped at 24 Mpx/2) — kept until a newer render replaces it, so nothing flickers |
| detail | at high zoom, the visible part re-rendered at full screen resolution (120 ms after scrolling/zooming stops); dropped and redone at once when what is drawn changes (elements left out while dragged or typed in, the eraser's preview), so it never shows a stale state |
| pending | strokes just committed, as vector paths, until the base render that contains them arrives; pencil ink carries the render's grain (`GrainMask`, seeded with the stored element's id) |
| shimmer | a light sweep over ink being recognized («Escritura a texto», `ShimmerLayer`) |
| preview | the lasso selection while it is dragged: rendered once, moved with a layer transform (no re-render per event) |
| wet / wet highlighter | the stroke being drawn (`CAShapeLayer` path of `InkGeometry.outline`, updated per input event; the highlighter layer multiplies; pencil ink is masked by the grain, in 96 pt tiles made as the stroke grows: `WetGrainMask`) |
| overlays | lasso path, selection box and handles (constant screen size), eraser cursor |

The page has a shadow and a hairline border (`PageEdge`: lighter on the dark canvas, stronger on «Negra» paper).
`InkLayers` holds the wet / pending ink code both page views share.

Renders go through `RenderService`: a serial queue with per-key tokens, so a burst of requests for the same page
renders only the newest (every completion is called exactly once, `nil` when superseded). `StoreDisplayListAssets`
is only touched on that queue.

Input: mouse, trackpad and tablets (pressure, tilt, rotation from `NSEvent`; mouse samples have no pressure, so the
core's taper applies). Mouse coalescing is turned off while inking. The `InkStabilizer` feeds the wet layer; on mouse up
the finished points are stored with `addStroke`. Draw-and-hold (0.5 s still) snaps to the fitted shape; the «Formas»
tool draws an explicit shape by dragging (line, arrow, rectangle, ellipse, triangle) or fits the drawn ink. Eraser:
live preview (throttled to 30 ms) of the result, one operation on mouse up. Lasso: free-form or rectangle; a click
selects what is under it; the selection can be dragged (also onto another page), scaled from the corners (⇧ keeps
proportions), rotated with the top handle (⇧ snaps to 15°), nudged with the arrows, copied/cut/pasted (⌘C/⌘X/⌘V, also
between notebooks: `dev.libreta.elements` + PNG on the pasteboard). The floating selection menu has Color, Grosor,
Copiar, Cortar, Duplicar, Editar (text), Recortar / Girar (image), Convertir a texto, Captura, Eliminar; under it, the
selected box's TeX error when a formula does not typeset. A pen tap (≤ 300 ms, ≤ 3 screen points of travel) on a
text box or image selects it with any pen (`PenTap`; in «Escritura a texto» a tap stays ink: the dot of an i).

The tool options' first color is «automático»: the paper's default ink (white on «Negra»); a paper's default ink
stored as a color means automatic too, so black ink never lands on black paper. Swatches have an outline visible in
dark mode.

Text: the text tool (or a double click on a box) places an `NSTextView` over the page holding the Markdown source;
formulas are checked while typing (MathJax's message under the box), Esc / ⌘↩ / a click outside commits. The box is
then typeset (`MathTypesetter.refreshIfNeeded`) and sized to its text (`CoreTextBoxDrawer.fittedHeight`); a formula
that does not typeset leaves a notice «Error en la fórmula $…$: …» (and stays in the selection menu). The editor's
background is the paper's color (`TextEditorChrome`), never a fixed white. Math runs are drawn as glyph paths and
their U+FFFC placeholders are never drawn as text, so exported PDFs have no stray characters in their text layer.

Images: «Imagen» (file panel), paste, or drag & drop (also PDFs: their pages are inserted; `.libreta`: imported).
New images are centered, at most half the page, selected. Crop (per-edge sheet) and rotate are in the selection menu.

## Escritura a texto (Mac and iPad)

Shared code in `Shared/Model`: `HandwritingSession` (the mode), `HandwritingLayout` (grouping, placement, gestures),
`EditorModel+Handwriting` (the edits); recognition by `HandwritingRecognizer`: Vision `VNRecognizeTextRequest`
(`.accurate`, es-ES + en-US, language correction) over each line's strokes rasterized at 3×, black on white,
highlighter excluded. Nothing leaves the device.

- **Lines and words**: strokes overlapping vertically form a line; small strokes (accents, dots, under 45 % of the
  median stroke) join the nearest line; words split at gaps wider than 0.6 × the x-height. Each line's baseline and
  x-height come from a histogram of its points (the dense band between baseline and x-height).
- **When**: the pending ink is recognized 0.8 s after the last stroke, or at once when the pen goes down on another
  line (below the baseline + 1.6 x-heights, above the ink, or 8 x-heights to the side), on another page, or when the
  tool changes. While recognizing, a shimmer sweeps over the ink.
- **Placement**: a plain-text box (`mode: plain`: a recognized `*` or `#` stays literal) at the left edge of the ink,
  its first baseline on the handwriting's baseline — on ruled paper on the nearest rule —, size from the x-height
  (`fontSize(xHeight:)`, snapped to 10…48 pt steps), width at least the ink's. One undo step restores the ink. When
  nothing is recognized the ink stays and a notice says so.
- **Into a text box**: writing that starts over a text box is inserted there, at the nearest character boundary
  (spaces added around it; escaped as Markdown in a Markdown box).
- **Gestures over typed text** (only with nothing pending, so handwriting is never taken for one): a scratch-out
  (a zigzag with at least four passes over most of its width, path ≥ 3.5 × its width) deletes the characters under
  it; a vertical bar between two letters splits the word, over a space joins the words. One undo step each.
- Lasso → «Convertir a texto» opens a sheet with the editable result and «Mantener la tinta y añadir el texto
  debajo».
- Tests: `LibretaTests/HandwritingTests.swift` (compiled into the Mac and the iPad logic tests) uses
  `Fixtures/handwriting-hershey.json`: «hola mundo», «ecuación de segundo grado», «mañana a las 10» written with the
  Hershey Script single-stroke font plus jitter and pressure (`Scripts/make-handwriting-fixture.py`); Vision must
  read each with ≥ 90 % character accuracy (case and accents ignored), and the mode is checked end to end.

## Keyboard (macOS)

B F P M H (pens), E (goma), L (lazo), T (texto); ⌘Z / ⇧⌘Z (routed to the text view while typing); ⌘C ⌘X ⌘V ⌘D;
⌫ deletes the selection; Esc deselects; arrows nudge the selection (⇧: 10 pt) or, with nothing selected, ←/→ change
page; ⌘↑/⌘↓ pages; ⌘+ ⌘− ⌘0 (100 %) ⌘9 (fit width); ⌘F search in the notebook; ⌘N new notebook; ⇧⌘N folder; ⌘O
import; ⌥⌘N add page; ⌥⌘T thumbnails; ⇧⌘E export PDF; ⌘[ back to the library.

## UI tests

`make e2e-ui` (inside the GUI lock `/private/tmp/lienzo-ui.lock`): the runner is sandboxed (LibretaUITests.entitlements
allows `/private/tmp`), so each test's library lives in `/private/tmp/libreta-uitests.XXXXXX/library` and the CLI is
copied to `/private/tmp/libreta-e2e-cli/`. The app is driven with environment variables (no system panels):

| variable | effect |
| --- | --- |
| `LIBRETA_HOME` | library directory |
| `LIBRETA_UI_TESTING=1` | tool preferences are not persisted; enables the hooks below |
| `LIBRETA_UI_TEST_NOTEBOOK=<id>` | start inside that notebook |
| `LIBRETA_UI_TEST_OPEN=<path>[:<path>…]` | «open» panels return these files (filtered by type) |
| `LIBRETA_UI_TEST_SAVE_DIR=<dir>` | «save» panels write `<dir>/<suggested name>` |
| `LIBRETA_PERF_LOG=<dir>` | perf probes write samples there (`frames.txt`, `ink-latency.txt`, `open.txt`) |
| `LIBRETA_DEBUG_SNAPSHOT=<file.png>` | writes a picture of the window after 4 s (layout review without screen recording) |

Results: the database is checked through the runner's own `LibretaStore`, and CA2 compares the stroke blobs printed
by the CLI (`libreta show --json`) before and after a relaunch. Failures leave a screenshot, the accessibility tree and
a database copy in `e2e-artifacts/ui/`.

## Performance

`make perf-ui` (Release build, informative, inside the GUI lock): 2000-stroke page pan/zoom (time between display-link
frames while the view moves; budget p95 ≤ 33 ms), 300-page notebook open (click → first page drawn, measured in the
app; budget < 1 s) and wet-ink latency (input event → the frame that shows it). The summary is printed and written to
`/private/tmp/libreta-perf-ui/summary.txt`.

## iPad

`make ipad` builds `LibretaPad` (iPadOS 17+, SwiftUI + UIKit) for the simulator `iPad Pro 11-inch (M5)`; `make e2e-ipad`
runs its logic tests and its UI tests (below). Same models as the Mac (`AppModel`, `LibraryModel`, `EditorModel`,
`ToolState`, `RenderService`), same library screen and new-notebook screen (full screen on iPad; its columns scroll
sideways when the window is narrow), same undo log (session `ipad`). Like the Mac, the app has **no entitlements** and
no App Transport Security keys; its Info.plist declares the `.libreta` type (`dev.libreta.notebook`) and opens
`.libreta` and PDF files (Files, AirDrop, «Abrir en…» → `onOpenURL` → `AppModel.open(urls:)`, which imports and opens
them). The camera usage string is the only privacy key.

### Editor (`LibretaPad/Editor`)

Per docs/mockups/Main: top bar (‹ Biblioteca or the folder, title + «Página n de N», deshacer, rehacer, miniaturas,
buscar, añadir página, exportar, más), tool row with 44 pt targets (the 10 tools, «Fórmula», «Imagen» = Fotos /
Archivos / Cámara) followed by the shared contextual row, the thumbnails rail (128 pt, «Portada» on top, «Seleccionar»
for several pages, long press for the page menu, drag to reorder), the canvas, a hint chip (bottom left: «Solo el
Pencil dibuja · doble toque: goma») and the zoom chip (bottom right; tap = fit width). «Más» has «Dibujar con el dedo»,
Pegar, Seleccionar todo, Cambiar papel, Insertar PDF, page operations, fit width / page / 100 % and Renombrar. Exports
go through the share sheet (PDF of the notebook or the page, PNG, JPEG, `.libreta`). The selection menu floats above
the selection (below when there is no room; it scrolls sideways in narrow windows). Sheets (papel, recortar,
convertir a texto) are the Mac's in navigation-bar form. In a compact width (Split View, Slide Over) the rail is
hidden and the tool row scrolls.

### Canvas (`LibretaPad/Canvas`)

`PadCanvasView` (UIKit, implements `EditorCanvas`) hosts a `UIScrollView` (zoom 25–800 %, `viewForZooming` = a
document view sized like `PageLayout`; pages narrower than the view stay centered) and one `PadPageView` per page near
the visible area (same layers as the Mac's page view: background render, detail render of the visible part at high
zoom, pending vector strokes, shimmer, wet ink, eraser preview, lasso, selection; the same detail invalidation, pencil
grain, page edge and «Escritura a texto» session). The first zoom fits the width, capped at
150 %. Ink never goes through PencilKit:

- **Input**: one `InkGestureRecognizer` (begins on touch down, cancels itself when a second touch arrives) reads
  `UIEvent.coalescedTouches` and `predictedTouches`; each touch becomes a `PencilSample` (page coordinates, force,
  altitude, azimuth, Pencil Pro roll) and `PencilMapping` turns it into the core's `StrokePoint` (pressure =
  force ÷ maximum force, tilt = 90° − altitude, azimuth in degrees; the highlighter stores the barrel roll instead:
  docs/SPEC.md "Implementation decisions"). `WetStroke` feeds the coalesced samples to the core's `InkStabilizer` (what
  is stored) and shows the predicted ones on the wet layer only. While a stroke is drawn a `CADisplayLink` asks for
  120 Hz (ProMotion) and, with `LIBRETA_PERF_LOG`, records input → frame latency.
- **Palm rejection** (`TouchPolicy`, `PadSettings`): the Pencil always draws, a trackpad/mouse draws like the Mac's
  mouse. Fingers draw until a Pencil touch has been seen (remembered), unless the system's «Solo dibujar con el Apple
  Pencil» is on; afterwards one finger scrolls and two pinch-zoom, and a finger still grabs the selection. «Dibujar
  con el dedo» (Más) overrides the automatic choice; while fingers draw, two fingers pan and zoom. Two-finger tap =
  undo, three-finger tap = redo. While the Pencil draws and for 300 ms after it lifts (`PalmGuard`), finger contacts
  are ignored: no tap-select, edit menu, undo / redo, scroll or zoom, and a stroke is never cancelled by them;
  palm-sized contacts (`majorRadius` ≥ 30 pt) never count. In Pencil-only mode a finger tap selects a text box or image (or ends typing), a
  double tap edits a text box (or zooms), a long press opens the edit menu (Copiar, Cortar, Duplicar, Convertir a
  texto, Eliminar, Pegar, Seleccionar todo, Nuevo texto aquí).
- **Apple Pencil**: double tap and squeeze (`UIPencilInteraction`) follow the system's preferred action: switch to the
  eraser and back, previous tool, color palette, width, or (squeeze) the tool palette next to the Pencil. Hover
  (`UIHoverGestureRecognizer`) shows the nib under the tip (color and width, or the eraser's circle) and the chip
  «Pencil en hover · bolígrafo 1,4».
- **Text boxes**: a `UITextView` over the page in the scroll view's coordinates (font scaled by the zoom, so it stays
  sharp); Scribble writes into it with the Pencil; a TeX error shows MathJax's message under the box while typing;
  «Listo» on the keyboard bar, Esc / ⌘↩ or a tap outside ends editing. The view scrolls to keep the box above the
  on-screen keyboard.
- **Hardware keyboard** (`CanvasKey`): B F P M H E L T tools, ⌘Z / ⇧⌘Z, ⌘C ⌘X ⌘V ⌘D ⌘A, ⌫, Esc, arrows nudge 1 pt
  (⇧ 10 pt) or change page (← →) with nothing selected, ⌘↑ / ⌘↓ pages, ⌘+ ⌘− ⌘0 ⌘9 zoom, ⌘F search, ⌥⌘N add page,
  ⌥⌘T thumbnails, ⌘[ back. All of them are off while a text box is typed in.
- **Chrome and Dynamic Type**: the toolbar, library and sheets use `scaledFont` (sizes follow the text size); the
  editor's bar grows with it (title on up to two lines, capped at accessibility 2) and the input hint is a chip of
  at most 420 pt that wraps.
- **Thumbnails**: «Todas / Marcadas» above them (Mac too); pages can be dropped after the last page.
- **Drag & drop and paste**: images (inserted where dropped), PDFs (inserted after the current page), `.libreta`
  files (imported) and Libreta elements (`dev.libreta.elements`); the pasteboard carries elements + PNG.

### iPad tests

`make e2e-ipad` (about 5 minutes with an up-to-date build):

1. the Mac CLI builds a notebook (strokes with pressure, highlighter, Markdown + math, an image, a second page with
   another paper) and exports `mac.libreta` (`LibretaPadTests/Scripts/ca10-fixture.sh`);
2. **LibretaPadTests** (hostless logic tests on the simulator): `PencilReplayTests` replays
   `Fixtures/pencil-strokes.json` — Apple Pencil touch streams in UIKit units (force, altitude, azimuth, barrel roll,
   events of 1–4 coalesced touches each followed by 2 predicted ones), generated from the stylus recordings of
   `conformance/ink/outlines.json` by `Scripts/make-pencil-fixture.py` — through `PencilMapping` / `WetStroke` and
   checks the stored points, byte-equal blobs and outlines (± 0.02 pt) against the conformance corpus;
   `InputPolicyTests` (palm rejection, settings, Pencil actions, shortcuts); `HandwritingTests` (Vision on the
   simulator, the mode); `PadPageViewTests` (detail invalidation, grain, edge, shimmer); `ArchiveExchangeTests` (imports
   `mac.libreta` the way the app does, compares it id-independently with `ArchiveCanonical`, exports `pad.libreta`);
   `NoNetworkPadTests`;
3. the CLI imports `pad.libreta` into a fresh library and exports `pad-cli.libreta`, which a second logic-test phase
   compares with `pad.libreta` and `mac.libreta`;
4. **LibretaPadUITests** inside the GUI lock, landscape, «Dibujar con el dedo» on (the simulator has no Pencil):
   CA1 (new notebook with cover and paper), CA2 (the five pens, blobs equal after relaunch), CA4 (Pencil-only mode:
   a finger drag scrolls and does not ink, pinch zooms, «Dibujar con el dedo» inks, two-/three-finger taps
   undo/redo), CA5, CA7 (keyboard text, formula typeset on commit, TeX error shown), CA8, CA10 (the CLI's file imported
   through the library and exported from the editor, both identical), CA11, the editor's chrome at an accessibility
   text size, and the Papelera's confirmations. A skipped UI test fails the target.

Each UI test has its own library in `/private/tmp/libreta-pad-uitests.XXXXXX` (the simulator shares the Mac's file
system), read and seeded by the runner with LibretaCore. Besides the Mac's variables, the app reads
`LIBRETA_UI_TEST_FINGER_DRAWING=1|0` and `LIBRETA_UI_TEST_PENCIL_SEEN=1`; the share sheet saves to
`LIBRETA_UI_TEST_SAVE_DIR`. Results: `e2e-artifacts/LibretaPadUITests-<date>.xcresult` (failures attach a screenshot
and the accessibility tree). Simulator caveats: XCUITest's pinch-out barely zooms (the test pinches in), multi-finger
taps are placed on a page element, and touches must stay inside the canvas (a drag near the bottom edge opens the app
switcher), so tests fit the page first.

## Core changes of 2026-12-09 the apps should adopt

The cores changed in the first review round (docs/SPEC.md, last block of "Implementation decisions"); these need app
work (out of the core's scope):

- `.libreta`: `LibraryModel` / `EditorModel` still read and write archives as `Data`. Use
  `importNotebook(fileURL:)` and `exportNotebook(_:to:)`, which stream (constant memory for large PDFs).
- Tiles: `PageScene` calls `PaperGeometry.items(for:)` without `visibleRect`; pass the tile rect
  (`RenderOptions.visibleRect` already does it inside `PageRenderer`) so a tile only gets its lines and dots.
- Undo/redo can now throw `conflict` «Otro cambio impide deshacer» / «Otro cambio impide rehacer» when another
  window, device or the CLI changed the same rows; show the message (the op is dropped from the stack).
- Text boxes with more than 500 distinct formulas: show `MathTypesetter.formulaNotice(markdown:)` under the box; the
  extra formulas are drawn as TeX.
- Pencil: the grain now carries the local pressure (`GrainTexture.pressure`, applied by `InkGeometry.grainAlpha`); wet
  layers that draw `paint.opacity` without grain keep the mean, as before.
