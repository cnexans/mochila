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
  LibretaPadUITests/     iPad XCUITest suite on the simulator (CA1, CA2, CA4, CA5, CA7, CA8, CA10, CA11, CA12 budgets)
  LibretaTests/          logic tests (no UI; models, undo, tools, layout, geometry, rendering, handwriting, core
                         adoption, no-network guard)
  LibretaUITests/        XCUITest acceptance suite (CA1, CA2, CA5, CA6, CA7, CA8, CA9, CA11, CA13, Recientes and sort,
                         thumbnails multi-selection and drag reorder, Papelera) + perf measurement
  Scripts/               xcodebuild-watchdog.sh (deadlines for test runs), ipad-simulator.sh (prepare / reboot the
                         simulator)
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
- `ToolState`: current tool («Mano» first: `EditorTool.hand`, `navigatesOnly`), widths/colors per tool (color `nil` = the paper's default ink, so black paper draws
  white), favorite colors, recent colors, favorite pens, eraser/lasso/shape options, stabilization. Persisted in
  `UserDefaults` (`libreta.tools.v1`), except with `LIBRETA_UI_TESTING=1`. `snapTextToRules` («Ajustar a los
  renglones», on by default, a toggle in the text tool's options; optional in the stored JSON so older settings load):
  on ruled paper `EditorModel.beginNewText` moves a new box so its first baseline (`CoreTextBoxDrawer.
  firstBaselineOffset`) sits on the first rule at or below the tap, within one rule spacing (`EditorModel.ruledTop`).
  Only the first baseline: the line height stays the font's (a stored line pitch is open, docs/SPEC.md round 6).
  Space held on a keyboard is a temporary «Mano» (`beginTemporaryHand` / `endTemporaryHand`, `heldTool`): the
  stored tool and the previous tool stay the ones it replaced, and a tool picked while Space is down stays.
- Messages: an error the editor reports while it closes (a refused text box: its page was trashed elsewhere) is moved
  to `AppModel.message` by `closeEditor` / `openNotebook`, so it is shown over the library instead of vanishing.
- Search results (library, and the editor's search on Mac and iPad) draw the core's `text` with its `matches`
  (UTF-16 ranges) in bold on yellow (`SearchHighlight`); the user's own « » are text, and VoiceOver reads `text`.
  The `snippet` with markers is no longer read.
- Library views: covers sit at the bottom of a slot as tall as the grid's tallest cover, so titles and dates line up
  whatever the paper; search result thumbnails take their page's proportions; in the Papelera, «Vaciar Papelera» and
  every «Eliminar definitivamente» ask first (`TrashConfirmation`, Android's wording plus the number of items);
  rows say when they are purged («Se elimina en n días», `LibraryFormat.purge`) and trashed pages read «Página n de
  «…»» with the number they had (`LibraryModel.trashPageInfo`, as Android's `TrashPages.formerNumber`). The
  header (title, search, «Ordenar», «+ Nueva») is one row when it fits and two in narrow windows (iPad portrait with
  the sidebar, Split View): the search field takes the second row, the title truncates, nothing is clipped.
  On iPad the sidebar shows in both orientations (`NavigationSplitView` with `.all`, balanced style) and the header
  starts with a sidebar button («Ocultar / Mostrar barra lateral»): the library hides the navigation bar, so with the
  default `.automatic` portrait collapsed the sidebar with no way back to folders, Recientes or the Papelera. Each
  sidebar row is one accessibility element (a `Label` would give its identifier to both icon and text).
- New-notebook sheet: preview 260 pt, covers at least 360 pt, paper 390 pt (the Mac sheet is at least their sum,
  1012 pt): the four cover columns keep a gap and their names shrink instead of wrapping; «Foto propia…» has its own
  row and is never compressed (round 3: in the default window it was a 10 pt sliver). Paper swatches
  (`PaperSwatchGeometry`) are the core's geometry made legible at 50–190 pt: small swatches show the top-left third
  of the page (all of it for `wholePageTemplates`: «Lisa», «Cornell», «Fichas», columns), lines at least 0.75 pt and a pixel, dots at least 0.8 pt, in a
  slightly stronger line color, as in the mockup. On the Mac «Título» is not focused when the sheet opens
  (`NewNotebookView.focusesTitleOnAppear`): focused, macOS opened its contacts AutoFill panel under the field, an
  empty window over the cover colors and «Foto propia…»; on iPad it is focused, with the keyboard.
- Files: `LibraryModel.importFile(_:)` is the one door for files from outside (open panels, Finder / Files, «Abrir
  en…», drag & drop): a PDF (by extension or its `%PDF-` header) becomes a notebook, anything else is read as a
  streamed `.libreta` through `openArchive(fileURL:)` (`LibraryModel.importLibreta`).
- Receiving from Lecturas (docs/SPEC.md «Receiving notes from Lecturas»): a `.libreta` with an `append` object
  (Lecturas' «Enviar notas» / «Enviar página actual»; Mac: `NSWorkspace.open(_:withApplicationAt:)`, Finder «Abrir con»,
  double click; iPad: «Abrir en Libreta» / «Copiar en Libreta», Files, AirDrop → `onOpenURL`) goes into the notebook
  that book keeps («Notas — <Título>», created the first time in the selected folder). `LibraryModel` keeps the result
  in `lastReceive` and sets the notice banner to `ArchiveReceiveResult.message` («Se creó «Notas — X» con 2 páginas de
  Lecturas», «Se agregaron 2 páginas de Lecturas a «Notas — X»», «Ya estaban en «Notas — X»: 3 páginas de Lecturas»);
  `AppModel.open(urls:)` then opens the notebook at the first appended page (`pageToOpen(after:)`: its last live page
  when everything had already arrived). If that notebook is already in the editor, `openNotebook` builds a new
  `EditorModel`, and the root view keys the editor screen on that instance (`.id(ObjectIdentifier(editor))`, Mac and
  iPad), so a fresh canvas and thumbnail column open at the chosen page exactly like a cold open (review round 3: keyed
  on the notebook id, the old canvas stayed on the old page while «Página n de N» moved). The thumbnail column scrolls
  to the current page when it appears; `CanvasHostView.attach` also asks for a layout, so a reused canvas scrolls too.
  LibretaPad declares `LSSupportsOpeningDocumentsInPlace = false`, so iOS copies every file it opens into
  Documents/Inbox: `LibraryModel.importFile` deletes the copy once it is imported (`inboxDirectory`, set on iOS only)
  and `AppModel` sweeps the Inbox at launch (`LibraryModel.sweepInbox`: entries whose inode changed more than 10 minutes
  ago, so the file this launch was started to open stays). Errors use the error banner like any import. Tests:
  `ReceiveFromLecturasTests` (both logic bundles, through `AppModel.open(urls:)`; Inbox cleanup and sweep),
  `ReceiveUITests` (Mac: the app opened with a package, then a later one while it is open, then one from the library
  after a relaunch; checks that the canvas shows the received page and the thumbnail column its thumbnail, not only the
  label), `ReceivePadUITests` (iPad: `LIBRETA_UI_TEST_OPEN_URLS` hands files to `AppModel.open(urls:)` as `onOpenURL`
  does; the canvas shows the new page). `.libreta` exports are streamed into the destination file
  (`exportNotebook(_:to:)`; `PlatformServices.saveFile`, iPad `shareFile`), so a notebook with a large PDF is never
  held in memory whole.
- PDF exports (`PDFExportJob.swift`) run in the background: `AppModel.exportPDF(notebookId:pageIds:to:)` writes the
  pages one by one straight into the file (`PDFStreamExporter`: the core exporter's pages, text layer and
  `PDFBudget` rule) on a detached task while `exportActivity` drives `ExportProgressBanner` («Exportando PDF…»,
  «n de N páginas», «Cancelar»). The Mac asks for the destination first (`MacPlatform.chooseSaveURL`); the iPad
  writes a temporary file and then opens the share sheet (`PadPlatform.share(fileAt:)`). The PDF is written to a
  hidden `.partial` file beside the destination and moved into place when complete, so the file appears whole or
  not at all; cancelling or a failure removes the partial file and keeps an existing one. A second export while
  one runs gets «Ya hay una exportación en curso».
- Mac library sidebar: its note «Biblioteca local de este dispositivo · Sin sincronización» sits under the list
  (a `.sidebar` List on macOS draws no section footers; the text must not be `fixedSize`, or the sidebar's ideal
  height grows past the window and the whole window content shifts up); on iPad it stays the last section's footer.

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
| wet / wet highlighter | the stroke being drawn (`CAShapeLayer` path of `InkGeometry.outline`, updated per input event; the highlighter layer composites with `PageRenderer.highlighterBlend` — multiply, normal on «Negra» —; pencil ink is masked by the grain, in 96 pt tiles made as the stroke grows: `WetGrainMask`) |
| overlays | lasso path, selection box and handles (constant screen size), eraser cursor |

The page has a shadow and a hairline border (`PageEdge`: lighter on the dark canvas, stronger on «Negra» paper).
`InkLayers` holds the wet / pending ink code both page views share.

Dark paper: `PageScene` maps every cached item through `PageRenderer.onPage` (day ink stored on a light page shows
as its night counterpart on «Negra»; the highlighter layer's blend is `highlighterBlend(page:)`), and the wet and
pending layers resolve their paint the same way (`PageScene.paint(_:highlighter:on:)`); the text-box editor draws
its text in `PaperPalette.resolved`. Regression tests: `CoreAdoptionTests` «Negra» section.

Renders go through `RenderService`: a serial queue with per-key tokens, so a burst of requests for the same page
renders only the newest (every completion is called exactly once, `nil` when superseded). `StoreDisplayListAssets`
is only touched on that queue.

«Mano» (user request 2026-12-11, "no puedes navegar un PDF con el lápiz"; SF Symbol `hand.raised`, accessibility
«Mano: desplazar y ampliar», `tool.hand`, no contextual options): every mouse / tablet-pen drag on the canvas is the
⌥-drag pan (`beginPan`: no selection grab, no double-click editing, no ink, lasso or text box; a right click shows
no menu and selects nothing); trackpad scrolling, pinch, ⌘-scroll and the zoom commands work as with any tool. The
cursor is an open hand, closed while dragging. Holding Space picks it for a while (`keyDown`/`keyUp` with key code 49;
repeats are swallowed; it also ends when the canvas loses the keyboard or the window stops being key). Tests:
`HandToolTests` (tool state, temporary hand), `EditorUITests.test_handToolOnlyScrollsAndZooms` (real mouse drag
scrolls with no new element, a click on a text box neither selects nor types, ⌘-scroll zooms, the ballpoint draws
again, a Space press and release leaves the ballpoint on). Holding Space while dragging is not automated on the Mac:
the sandboxed XCUITest runner cannot post a held key (`CGPreflightPostEventAccess` is false; XCUITest only types
keys), so it is in "Manual checks".

Input: mouse, trackpad and tablets (pressure, tilt, rotation from `NSEvent`; mouse samples have no pressure, so the
core's taper applies). Mouse coalescing is turned off while inking. The `InkStabilizer` feeds the wet layer; on mouse up
the finished points are stored with `addStroke`. Draw-and-hold (0.5 s still) snaps to the fitted shape; the «Formas»
tool draws an explicit shape by dragging (line, arrow, rectangle, ellipse, triangle) or fits the drawn ink. Eraser:
live preview (throttled to 30 ms) of the result, one operation on mouse up. Lasso: free-form or rectangle; a click
selects what is under it; the selection can be dragged (also onto another page: near the canvas's top or bottom edge
the canvas scrolls by itself — `DragAutoScroll`, 56 pt band, up to 1100 pt/s — and the page the drag started on stays
loaded; released over a page thumbnail, highlighted «Mover aquí», it moves to that page in one undo step:
`EditorModel.selectionDropTarget(at:)` / `dropSelection(onPage:)` with the frames the thumbnails report), scaled from the corners (⇧ keeps
proportions), rotated with the top handle (⇧ snaps to 15°), nudged with the arrows, copied/cut/pasted (⌘C/⌘X/⌘V, also
between notebooks: `dev.libreta.elements` + PNG on the pasteboard). The floating selection menu has Color, Grosor,
Copiar, Cortar, Duplicar, Editar (text), Recortar / Girar (image), Convertir a texto, Captura, Eliminar; under it, the
selected box's TeX error when a formula does not typeset. In a rendered box a formula that does not typeset shows its
TeX in red followed by MathJax's message, upright, with the TeX the message quotes («(Undefined control sequence
\foo)») in the source's monospace (`CoreTextBoxDrawer.errorMessageRuns`; in italics the backslash read as «|»). A pen tap (≤ 300 ms, ≤ 3 screen points of travel) on a
text box or image selects it with any pen (`PenTap`; in «Escritura a texto» a tap stays ink: the dot of an i).

«Cambiar papel» (and the new-notebook sheet) has «Línea de margen»: a vertical line 25 mm from the left edge, on
ruled papers only (`PaperChoice`; other templates store it off). For one page or the selected pages only what
differs from the page's paper is applied; for the whole notebook every choice.

The tool options' first color is «automático»: the paper's default ink (white on «Negra»); a paper's default ink
stored as a color means automatic too, so black ink never lands on black paper. Swatches have an outline visible in
dark mode.

Text: the text tool (or a double click on a box) places an `NSTextView` over the page holding the Markdown source;
formulas are checked while typing (MathJax's message under the box, `EditorModel.editingNotes`), Esc / ⌘↩ / a click
outside commits. The box is then typeset (`MathTypesetter.refreshIfNeeded`) and sized to its text
(`CoreTextBoxDrawer.fittedHeight`); a formula that does not typeset leaves a notice «Error en la fórmula $…$: …» (and
stays in the selection menu, `selectionTextNotice`). A box with more than 500 distinct formulas says «Este cuadro
tiene más de 500 fórmulas: las demás se muestran como TeX» (`MathTypesetter.formulaNotice`) in the same three places. The editor's
background is the paper's color (`TextEditorChrome`), never a fixed white. Math runs are drawn as glyph paths and
their U+FFFC placeholders are never drawn as text, so exported PDFs have no stray characters in their text layer.
Markdown weights nest: a heading (or a quote's italic) is the block's style and `**` / `*` are flags of their own, so
`# Hola **mundo**` stays bold throughout; a formula follows its run's size (cached math rescaled with
`MathSVG.rescaled`, so `# $x^2$` is heading-sized). `~~tachado~~` is a real line through the letters at half the
x-height, the font's underline thickness, the run's color (`CoreTextBoxDrawer.strikeSegments`; CoreText has no
strikethrough attribute), the same in the canvas, thumbnails and exported PDFs, like Android's `StrikethroughSpan`.
Blocks (round 4): GFM tables become tab-stopped columns (widths measured, gap ≥ 1.2 em, `:--:` / `--:` alignments,
header bold with a rule under it); lists nest by indentation with a hang as wide as the widest number («10.»),
continuation lines keep the item's indent; links show their text in the link color, underlined; `---` / `***` /
`___` draw a full-width rule; quotes draw a bar at the left (`CoreTextBoxDrawer.Rule`, drawn per line). A formula
that does not typeset is drawn as red TeX followed by MathJax's message, also in thumbnails and PDFs (looked up
within a 0.25 s budget per box).

Thumbnails sidebar: a «Portada» tile on top (as on iPad, `ThumbnailCoverTile`); a click opens «Cambiar portada»
for the open notebook (`EditorModel.setCover(_:title:)`).

Banners: errors (triangle, stay until closed), notices (checkmark, confirmations such as «Exportado» or «Captura
copiada», 4 s) and warnings (`UserMessage.Kind.warning`: exclamation mark, amber, 4 s) for what failed without
blocking: a TeX error after editing, «No se pudo reconocer la escritura: queda como tinta», «No se reconoció texto en
la selección» and the undo conflicts.

Images: «Imagen» (file panel), paste, or drag & drop (also PDFs: their pages are inserted; `.libreta`: imported).
«Más ▸ Insertar PDF» asks where first, as Android does: «Después de esta página…» or «Al final…»
(`EditorModel.PDFInsertion`, then the file panel); a dropped PDF goes after the current page. A file that cannot be
read says «No se pudo leer «nombre.pdf»» in the error banner (`insertPDF(fileURL:atEnd:)`).
New images are centered, at most half the page, selected. Crop (per-edge sheet) and rotate are in the selection menu.

## Escritura a texto (Mac and iPad)

Shared code in `Shared/Model`: `HandwritingSession` (the mode) and `EditorModel+Handwriting` (the edits); the
geometry (grouping, placement, text frame, insertion point, gestures, character accuracy) is the core's
`HandwritingLayout` (docs/CORE_API.md "Handwriting", the same as Android's, pinned by `conformance/handwriting/`), and
each edit is one core operation (`OperationLog.replaceInkWithText`, `insertHandwriting`). Recognition by
`HandwritingRecognizer`: Vision `VNRecognizeTextRequest` (`.accurate`, es-ES + en-US, language correction) over each
line's strokes rasterized at 3×, black on white, highlighter excluded. Nothing leaves the device.

- **Lines and words**: strokes overlapping vertically form a line; small strokes (accents, dots, under 45 % of the
  median stroke) join the nearest line; words split at gaps wider than 0.6 × the x-height. Each line's baseline and
  x-height come from a histogram of its points (the dense band between baseline and x-height).
- **When**: the pending ink is recognized 0.8 s after the pen lifts from the last stroke, or at once when the pen goes
  down on another line (below the baseline + 1.6 x-heights, above the ink, or 8 x-heights to the side), on another
  page, or when the tool changes. The pause runs only between strokes (as on Android): `HandwritingSession.penDown`
  stops it, and the pen lifting starts it again (`strokeAdded`, or `penUp` for a stroke that was cancelled or taken
  as a gesture), so a long cursive word never has the words before it recognized under the pen. Draw-and-hold shape
  snapping is off in this mode (`EditorTool.snapsOnHold`): a pen resting at the end of an «l» or an «O» stays a
  letter. While recognizing, a shimmer sweeps over the ink.
- **Placement**: a plain-text box (`mode: plain`: a recognized `*` or `#` stays literal) at the left edge of the ink,
  its first baseline on the handwriting's baseline — on ruled paper on the nearest rule —, size from the x-height
  (`fontSize(xHeight:)`, snapped to 10…48 pt steps), width at least the ink's (`HandwritingLayout.textFrame` with the
  text measured by CoreText); the box takes the ink's place in the z order. One undo step restores the ink. When
  nothing is recognized the ink stays and a notice says so.
- **Into a text box**: writing that starts over a text box (its frame grown by 4 pt) is inserted there, at the
  character boundary closest to where the pen went down (`insertionIndex`; spaces added around it, escaped as
  Markdown in a Markdown box: `inserting`).
- **Gestures over typed text** (only with nothing pending, so handwriting is never taken for one): a scratch-out
  (a zigzag with at least four passes over most of its width, path ≥ 3.5 × its width) deletes the characters under
  it; a vertical bar between two letters splits the word, over a space joins the words. One undo step each.
- Lasso → «Convertir a texto» opens a sheet with the editable result and «Mantener la tinta y añadir el texto
  debajo». After converting, the new text box takes the converted strokes' place in the selection (with «Mantener»,
  it is the selection); a selection never keeps ids of elements that are gone (`EditorModel.reloadElements` prunes
  it), so no ghost box or menu stays on deleted ink.
- Block capitals: Vision's first pass reads nothing, or is unsure, on short printed words («HI», «EL»). A line
  read with less than 0.9 confidence is tried again (`HandwritingRecognizer.Pass.retries`: no language correction,
  any text height, ink at least 8–12 % of the line's height thick, the line in a white image 3–10 × as wide as tall)
  and the surest reading is kept; cursive handwriting reads at 1.0 the first time, so it costs nothing there.
  Fixtures: `PrintedCapitals` in HandwritingTests (straight finger strokes, 20 and 40 pt). Known limit, in the core:
  `HandwritingLayout.lines` puts a T's flat top bar on a line of its own, so words with a printed T («LT») still
  read wrong.
- Tests: `LibretaTests/HandwritingTests.swift` (compiled into the Mac and the iPad logic tests) uses
  `Fixtures/handwriting-hershey.json` and the shared corpus `conformance/handwriting/files/hershey.json` (what
  Android gives ML Kit): «hola mundo», «ecuación de segundo grado», «mañana a las 10» written with the Hershey Script
  single-stroke font plus jitter and pressure; Vision must read each with ≥ 90 % character accuracy (the core's
  `characterAccuracy`: case and accents ignored), the core must group each into one line, and the mode is checked
  end to end (placement, shimmer, writing into a box, gestures, one undo step).

## Keyboard (macOS)

The page takes the keyboard as soon as a notebook opens and after a tool is picked in the bar
(`CanvasDocumentView.claimKeyboardFocus`; never from a text field or text box being typed in), so the shortcuts work
without clicking the page first. B F P M H (pens), E (goma), L (lazo), T (texto), Space held («Mano» while held); ⌘Z / ⇧⌘Z (routed to the text view while typing); ⌘C ⌘X ⌘V ⌘D;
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

Deadlines and preflight (`e2e-ui`, `perf-ui`, `e2e-ipad`): the targets refuse to start when developer tools access
is disabled (`DevToolsSecurity -status`): the runner is attached to a debugger, and without that access macOS shows a
«Developer Tools Access» password dialog that blocks the run and covers the window under test (round 1 lost its UI
runs to it). Every `xcodebuild … test` runs under `App/Scripts/xcodebuild-watchdog.sh`: no «Test Case … started»
within `UI_START` (300 s) or a run longer than `UI_DEADLINE` (Mac 2700 s, iPad `IPAD_UI_DEADLINE` 2400 s) stops the
whole process group and prints a diagnosis (runner suspended — state T, waiting for a debugger —, a pending
SecurityAgent dialog, DevToolsSecurity's status). Output also goes to `e2e-artifacts/LibretaUITests.log`.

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
them; packages from Lecturas are received into their notebook, see "Models"). The camera usage string is the only privacy key.

### Editor (`LibretaPad/Editor`)

Per docs/mockups/Main: top bar (‹ Biblioteca or the folder, title + «Página n de N», deshacer, rehacer, miniaturas,
buscar, añadir página, exportar, más), tool row with 44 pt targets (the 11 tools — «Mano» first —, «Fórmula», «Imagen» = Fotos /
Archivos / Cámara) followed by the shared contextual row, the thumbnails rail (128 pt, «Portada» on top, «Seleccionar»
for several pages — a 44 pt target, an icon at accessibility text sizes —, long press for the page menu, drag to
reorder), the canvas, a hint chip (bottom left: «Solo el Pencil dibuja · doble toque: goma»; shown for 6 s when the
editor opens or the input mode changes, gone at the first stroke, never takes touches: `PadSettings.hintSeconds`,
`LIBRETA_UI_TEST_HINT_SECONDS` in UI tests) and the zoom chip (bottom right; tap = fit width). While a text box is
typed in, «Página n de N» is the box's page, even when the canvas scrolled it above the keyboard and the next page
fills the view (`EditorModel.visiblePageIndex`). «Más» has «Dibujar con el dedo»,
Pegar, Seleccionar todo, Cambiar papel, Insertar PDF, page operations, fit width / page / 100 % and Renombrar. Exports
go through the share sheet (PDF of the notebook or the page, PNG, JPEG, `.libreta`). The selection menu floats above
the selection (below when there is no room; it scrolls sideways in narrow windows). Sheets (papel, recortar,
convertir a texto) are the Mac's in navigation-bar form. In a compact width (Split View, Slide Over) the rail is
hidden and the tool row scrolls; whichever side of it hides tools shows a fade with a chevron («Más opciones»,
«Volver al principio de la barra») that scrolls there (`PadToolRow.overflow`). The selection menu keeps clear of the
rotate handle (`PadSelectionMenuPlacement`: above the box by the handle's distance + touch tolerance, else below,
always inside the canvas). The library has one sidebar toggle (the header's; the system's is removed). The «Portada»
tile opens «Cambiar portada». PDF exports show the progress banner, then the share sheet.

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
  are ignored: no tap-select, edit menu, undo / redo, scroll or zoom, and a stroke is never cancelled by them
  (`InkGestureRecognizer.arrival`: while it tracks the Pencil every other touch is ignored; a finger stroke is
  cancelled by a second finger, which pans or zooms; touches arriving with the Pencil track the Pencil);
  palm-sized contacts (`majorRadius` ≥ 40 pt) never count. In Pencil-only mode a finger tap selects a text box or image (or ends typing), a
  double tap edits a text box (or zooms), a long press opens the edit menu (Copiar, Cortar, Duplicar, Convertir a
  texto, Eliminar, Pegar, Seleccionar todo, Nuevo texto aquí).
- **Mano** (`EditorTool.hand`): the drawing recognizer, the finger tap and the long press refuse every touch, the
  scroll view's pan takes fingers, the Pencil and pointer drags with one contact (`AppliedTouchPolicy`, recomputed by
  `applyTouchPolicy` when the tool or the setting changes), so the Pencil scrolls with the normal momentum and bounce,
  pinch zooms, and a finger or Pencil double tap toggles the zoom (never edits a text box). No hover nib, no
  contextual row (`PadToolRow`). Space held on a hardware keyboard picks it until released
  (`CanvasScrollView.pressesBegan/Ended`, `PadCanvasView.spaceKey`). It is a normal tool for the Pencil's «previous
  tool» and the tool palette.
- **Apple Pencil**: double tap and squeeze (`UIPencilInteraction`) follow the system's preferred action: switch to the
  eraser and back, previous tool, color palette, width, or (squeeze) the tool palette next to the Pencil. Hover
  (`UIHoverGestureRecognizer`) shows the nib under the tip (color and width, or the eraser's circle). No text label: the mockup's
  «Pencil en hover · bolígrafo 0,5» was a design annotation, not UI (removed 2026-12-11 after the user's feedback).
- **Text boxes**: a `UITextView` over the page in the scroll view's coordinates (font scaled by the zoom, so it stays
  sharp); Scribble writes into it with the Pencil; a TeX error shows MathJax's message under the box while typing;
  «Listo» on the keyboard bar, Esc / ⌘↩ or a tap outside ends editing. The canvas runs under the keyboard
  (`ignoresSafeArea(.keyboard)`) and handles it alone: the keyboard's end frame (with the «Listo» bar) becomes the
  scroll view's bottom inset, and the whole box — its TeX error note included — is kept 16 pt above the bar, also as
  it grows while typing (`PadTextBoxEditor.onGrow`, `PadCanvasView.ensureTextEditorVisible`). The zoom and hint chips
  hide while a box is typed in.
- **Scribble (CA7)**: UITextView's own; nothing in the app adds a Scribble interaction (which could refuse it) and
  the canvas's recognizers ignore touches that start on the box (`PadPageViewTests.testTextBoxKeepsScribble`). The
  simulator has no Pencil, so Scribble itself is checked by hand: see "Manual checks".
- **Hardware keyboard** (`CanvasKey`): B F P M H E L T tools, ⌘Z / ⇧⌘Z, ⌘C ⌘X ⌘V ⌘D ⌘A, ⌫, Esc, arrows nudge 1 pt
  (⇧ 10 pt) or change page (← →) with nothing selected, ⌘↑ / ⌘↓ pages, ⌘+ ⌘− ⌘0 ⌘9 zoom, ⌘F search, ⌥⌘N add page,
  ⌥⌘T thumbnails, ⌘[ back. All of them are off while a text box is typed in.
- **Chrome and Dynamic Type**: the toolbar, library and sheets use `scaledFont` (sizes follow the text size); the
  editor's bar grows with it (title on up to two lines, capped at accessibility 2) and the input hint is a chip of
  at most 420 pt that wraps.
- **Thumbnails**: «Todas / Marcadas» above them (Mac too; on the iPad's 128 pt rail «Marcadas» is the bookmark icon,
  labeled «Marcadas», since the word was cut to «Marca…»); pages can be dropped after the last page.
- **Wording**: the hints name the iPad's input («Tocá la página para escribir», «Escribí con el Apple Pencil…»;
  the Mac says «Hacé clic…» and «el mouse, el trackpad o una tableta»: `ToolHints`). Instructions use the voseo of
  the rest of the app and of Android; accessibility hints describe what a control does in the third person («Abre la
  libreta», «Ajusta la página al ancho»), as VoiceOver's own hints do.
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
   `InputPolicyTests` (palm rejection — a finger or palm never cancels the Pencil —, settings, Pencil actions,
   shortcuts); `HandToolPadTests` («Mano» on a real `PadCanvasView`: the Pencil goes to the scroll view, never to the
   drawing input or the taps; back to a pen it draws; Space held); `SelectionMenuPlacementTests` (menu vs. rotate handle, tool-row edge hints); `HandwritingTests` (Vision on the
   simulator, the mode); `PadPageViewTests` (detail invalidation, grain, edge, shimmer); `ArchiveExchangeTests` (imports
   `mac.libreta` the way the app does, compares it id-independently with `ArchiveCanonical`, exports `pad.libreta`);
   `NoNetworkPadTests`;
3. the CLI imports `pad.libreta` into a fresh library and exports `pad-cli.libreta`, which a second logic-test phase
   compares with `pad.libreta` and `mac.libreta`;
4. **LibretaPadUITests** inside the GUI lock, landscape, «Dibujar con el dedo» on (the simulator has no Pencil):
   CA1 (new notebook with cover and paper), CA2 (the five pens, blobs equal after relaunch), CA4 (Pencil-only mode:
   a finger drag scrolls and does not ink, pinch zooms, «Dibujar con el dedo» inks, two-/three-finger taps
   undo/redo), CA5 (also the rotate handle of a mixed selection, below the menu, and a selection dropped on a page
   thumbnail), CA6 (draw-and-hold snaps to a line), «Mano» (`test_handToolOnlyScrollsAndZooms`: the drawing
   touch scrolls and creates nothing, a tap on a text box neither selects nor types, pinch zooms, the ballpoint draws
   again), CA7 (keyboard text, formula typeset on commit, TeX error shown), CA8, CA10 (the CLI's file imported
   through the library and exported from the editor, both identical), CA11, CA12 (`PerformancePadUITests`, below), the
   editor's chrome at an accessibility text size, the input hint chip (lets strokes through, goes at the first
   stroke, fades by itself) with an accessibility audit of the round-5 targets and contrasts (run in portrait: in
   landscape the simulator's audit samples a rotated screenshot), the library header in portrait, and the Papelera's
   confirmations.
   A skipped UI test fails the target.

Reliability of the UI phase: before taking the lock the target checks developer tools access (see "UI tests");
with the lock, `App/Scripts/ipad-simulator.sh prepare` boots the simulator, terminates the app and the runner of an
earlier run, and reboots the simulator when a runner process is left over (round 1 found runners left suspended in
state T, waiting for a debugger). The run goes through the watchdog (first test within 300 s, whole phase within
2400 s); when no test started, the simulator is rebooted and the phase retried once. The lock is released on every
path (trap), and the runner is terminated at the end. Each attempt's output is in
`e2e-artifacts/LibretaPadUITests-attempt<n>.log`. Rotation: the simulator was seen ignoring
`XCUIDevice.orientation` (the whole UI stuck in landscape until a reboot), so tests rotate with
`PadUITestCase.rotate(to:)` (turn the other way first, wait for the window, try twice) and fail with
`SIMULATOR-ORIENTATION-STUCK` when the window never turns; the target then reboots the simulator and, when every
failure of the run carries that marker, runs all the failed tests again on it, with one `-only-testing` per test
(round 7: the portrait accessibility audit and the portrait library header both got stuck, and the old retry only
covered a run with a single failure). `App/Scripts/orientation-stuck-tests.sh` reads the failures from the
xcresult summary and prints those arguments; it refuses (no rerun) when any failure lacks the marker or a failed test
has no failure entry (a crash), and the watchdog's 124 never leads to a rerun. The rerun has its own deadline
(300 s + 300 s per test), its own result bundle (`e2e-artifacts/LibretaPadUITests-rotation-<date>.xcresult`, checked
for skipped tests too) and log (`e2e-artifacts/LibretaPadUITests-rotation.log`). `make make-check` runs the
script's self-test (`App/Scripts/tests/orientation-stuck-tests-test.sh`).

**CA12 budgets on the iPad** (`PerformancePadUITests`, every `make e2e-ipad`, Debug build on the simulator): a page
with 2000 strokes is scrolled with one finger and pinch-zoomed (Pencil-only mode) while `PadCanvasView.noteMotion`
records the time between frames until 0.3 s after the canvas stops (`LIBRETA_PERF_LOG`); p95 must be ≤ 33 ms. A
300-page notebook is opened three times from its cover (tap → first page drawn, measured in the app,
`pageDidRender`); every opening must take < 1 s. The numbers are printed at the end of the target and kept in
`e2e-artifacts/ipad-perf.txt`. Wet-ink latency stays informative (the simulator has no Pencil).

Each UI test has its own library in `/private/tmp/libreta-pad-uitests.XXXXXX` (the simulator shares the Mac's file
system), read and seeded by the runner with LibretaCore. Besides the Mac's variables, the app reads
`LIBRETA_UI_TEST_FINGER_DRAWING=1|0` and `LIBRETA_UI_TEST_PENCIL_SEEN=1`; the share sheet saves to
`LIBRETA_UI_TEST_SAVE_DIR`. Results: `e2e-artifacts/LibretaPadUITests-<date>.xcresult` (failures attach a screenshot
and the accessibility tree). Simulator caveats: XCUITest's pinch-out barely zooms (the test pinches in), multi-finger
taps are placed on a page element, and touches must stay inside the canvas (a drag near the bottom edge opens the app
switcher), so tests fit the page first.

## Manual checks (no automation possible)

On the user's devices before a release, since neither the simulator nor CI has a Pencil:
- iPad, Apple Pencil: in a text box being typed in, write a word with the Pencil (Scribble) — it is inserted at the
  caret; scratch it out — it is deleted. The Pencil starting on the box never draws ink on the page.
- iPad, «Mano» with the Pencil: a Pencil drag on a PDF scrolls (with momentum, in both axes when zoomed) and never
  inks; a Pencil double tap on the screen toggles the zoom; the Pencil's own double tap / squeeze «herramienta
  anterior» goes back to the pen and the Pencil draws again.
- Mac: with a pen, hold Space and drag — the page scrolls under a closed hand and nothing is drawn; release Space
  and the pen draws again.
- iPad, «Escritura a texto» with the Pencil: «hola mundo» in cursive and «HOLA» in block capitals become text.
- iPad, Scribble outside text boxes: with the pen tool, writing on the page stays ink (Scribble never turns page ink
  into text); a box being typed in takes Scribble, and the Pencil on the box never inks the page beneath it.
- Galaxy S26 Ultra, S Pen (docs/ANDROID_NOTES.md): pressure and tilt change the bolígrafo's width, the side button
  switches to the eraser while held, hover shows the nib, the palm on the screen while writing never inks, pans or
  zooms, and Samsung's «S Pen a texto» writes into a text box being typed in.
- Mac with a tablet (if any): pressure changes the bolígrafo's width.

## Core APIs the apps use (adopted in review round 2)

The core changes of the review rounds (docs/SPEC.md "Implementation decisions") that needed app work, all in
`App/Shared` (so on the Mac and the iPad), with regression tests in `LibretaTests/CoreAdoptionTests.swift` (compiled
into both logic-test bundles):

- `.libreta` is streamed both ways: `openArchive(fileURL:)` (`LibraryModel.importFile`, which imports or receives) and
  `exportNotebook(_:to:)` (`LibraryModel.exportLibreta(_:to:)`, `EditorModel.exportLibreta(to:)`); the `Data`
  variants are no longer used by the apps.
- Tiles: `PageScene` passes the tile rect to `PaperGeometry.items(for:visibleRect:)`, so a detail tile at high zoom
  only gets the rules and dots that reach it.
- Undo / redo conflicts with another window, device or the CLI: «Otro cambio impide deshacer» / «Otro cambio impide
  rehacer» is shown as a notice, the other change is reloaded at once, and the next undo reaches the op before
  («No hay nada que deshacer» stays silent).
- Text boxes with more than 500 distinct formulas: `MathTypesetter.formulaNotice` under the box while typing, after
  editing and in the selection menu; TeX errors are only looked for in the first 500 formulas (the rest show as TeX).
- «Escritura a texto»: the core's `HandwritingLayout` and operations (the app's twin was removed).
- Pencil grain with local pressure (`GrainTexture.pressure`) is applied by `InkGeometry.grainAlpha`, which the
  renderers already call; wet layers without grain keep the mean opacity, as before.
