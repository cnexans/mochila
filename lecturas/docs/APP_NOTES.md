# Lecturas — notes on the Apple apps

How the macOS app (and the code it shares with the iPad app) is put together. The behaviour is specified in
[SPEC.md](SPEC.md) and the mockups in `docs/mockups/`; the core API is in [CORE_API.md](CORE_API.md).

## Layout

```
App/
  project.yml            XcodeGen project (generated into App/Lecturas.xcodeproj by `make app`; not checked in)
  Shared/                platform-neutral app code: compiled into the macOS app, the iPad app and the logic tests
    Model/               AppModel, LibraryModel, ReaderModel, FichaModel, ImportBatch (+ indexing), Actions
                         (Libreta hand-offs, exports, AppFileName)
    Notes/               NotesModel (sheet as Panel or Calco), notes panel, side panel (Índice, Marcadores, Notas)
    Reader/              page view (PDFKit bitmaps + overlay), page cache, chrome (bars, tools, scrubber, search),
                         sticky card, EPUB reader (sandboxed WKWebView + paginator.js)
    Render/              CoverRenderer (draws the core's CoverLayout), FontRegistry (Inter, STIX Two Text, Caveat)
    Views/               RootView, LibraryScreen (header, chips, «Seguir leyendo»), FocusCarousel, grid + search,
                         ImportSheet, FichaView, SettingsView, components
    Support/             AccessibilityID, Theme (light/dark), PerfLog, FrameMeter, PlatformServices, AppEnvironment,
                         AppDefaults
  Lecturas/              macOS only: @main app + AppDelegate, AppHolder, menu commands, the key router, file panels,
                         MacLibretaLauncher; Resources (asset catalog with the icon, entitlements for Release)
  LecturasPad/           iPad only: App (entry, scene phases, ⌘ commands, hardware keys), Input (TouchSurface,
                         TouchRouter + PalmGuard, Pencil samples and the wet stroke, PencilActions, SpaceKey),
                         Platform (document pickers, share sheet, PadLibretaLauncher open-in), Resources (icon)
  LecturasPadTests/      iPad logic tests (touch routing, Pencil replay with Fixtures/pencil-palm.json, Pencil
                         actions, launcher) + the platform-neutral Mac logic tests run on iPadOS; Scripts/ca10-fixture.sh
  LecturasPadUITests/    iPad XCUITests on the simulator (CA3, CA4, CA5, CA7, Focus swipe)
  LecturasTests/         logic tests (no UI, no host app): library, reader, notes, Libreta hand-offs, platform checks
  LecturasUITests/       XCUITest acceptance suite (lock) + PerformanceUITests (perf-ui only)
  Scripts/               xcodebuild-watchdog.sh (deadlines for GUI runs)
shared/fonts, shared/epub/paginator.js   bundled into the apps
```

`createIntermediateGroups` is off in `project.yml`: with it on, XcodeGen turned `../` and `../../libreta` source paths
into wrong group paths (`App/lecturas/shared/…`).

## Models

- `AppModel` owns the `Library`, the `LibraryModel`, the open `ReaderModel` (one book at a time in the window), the
  `PlatformServices` (file panels) and the `LibretaLauncher`. On launch it purges pending deletions (D16) and reconciles
  the notes store (D38) off the main thread; on resign/background it saves progress, flushes logs and purges.
- `LibraryModel` keeps three connections' worth of work apart: listings and edits on the main connection, imports /
  exports / purges on a worker connection, text indexing on its own `Indexer`. It polls `data_version` so a CLI
  change shows up (CA12). Filters (categories OR, lengths OR, tags AND, combined by AND), sort and the Focus index are
  remembered per device.
- `ReaderModel` drives PDF and EPUB the same way: page/spread geometry, jumps and the back pill (D21), progress saving
  (only after sequential reading), tools, undoable annotation gestures (book-side undo, N1/D32), bookmarks, TOC and
  in-book search (on the fly while the book is still being indexed, CA21).
- `NotesModel` is the sheet: a ghost until the first stroke or text (D34), Panel or Calco (D35, calco offset snaps to
  0 within 8 pt, D36), its own undo stack. `lastInput` records whether the last input went to the book or the sheet,
  so ⌘Z goes to the right stack (D33).
- `FichaModel` edits metadata with validation, tag autocomplete by key (CA18), cover choice and the rename preview
  («Guardar como …», CA19).

## Platform seams

- `PlatformServices`: open/save panels (sheets on the window). UI tests replace them with `LECTURAS_UI_TEST_OPEN`
  (paths separated by `:`) and `LECTURAS_UI_TEST_SAVE_DIR`.
- `LibretaLauncher` (D41, D42): `MacLibretaLauncher` opens packages with Libreta by bundle id `dev.libreta.Libreta`
  in the background (notes) or in front («Abrir en Libreta»). In **test mode** (under XCTest, `-LecturasTestMode
  YES`, or `LECTURAS_HOME` in a temporary directory) it never resolves Libreta by bundle id: it launches the app at
  `LECTURAS_LIBRETA_APP` as a new instance with `LIBRETA_HOME` = `LECTURAS_TEST_LIBRETA_HOME` (refused unless that is
  under the temporary directory), or, without one, records the hand-off and reports it done. `LECTURAS_TEST_NO_LIBRETA=1`
  makes it report Libreta missing (CA14's dialog).
- `AppEnvironment.location`: `LECTURAS_HOME` is honoured in Debug and in the Perf configuration only; Release (the
  installed / store build, sandboxed) always uses the default library.
- `AppDefaults.store`: the remembered settings. `LECTURAS_UI_TESTING=1` (set by every XCUITest launch) moves them to
  a separate defaults domain (`dev.lecturas.Lecturas.uitests`, cleared on each test's first launch) so test runs never
  change the user's own settings.
- `LECTURAS_UI_TEST_BOOK=<id>[@<page>]` opens the reader at launch. `-LecturasAppearance light|dark` forces the
  appearance, `-LecturasReduceMotion YES` the reduced-motion layout (screenshots, tests).

## macOS shell

- One window (1360 × 860 by default, at least 900 × 600) with a hidden title bar: the library header and the reader's
  top bar sit in the title bar row, 70 pt in from the left for the traffic lights (`Theme.titlebarLeading`).
- `MacKeyRouter` (an `NSEvent` local monitor) handles the keys SwiftUI does not route well: ←/→ in Focus, arrows by
  columns in the grid, ⌘↓ to read, Return for the ficha; in the reader Space (a tap under 300 ms turns, ⇧Space goes
  back; held longer, or dragged while down, it is Mano while held, CA20), ←/→, PgUp/PgDn, Home/End and Esc (closes, in
  order: sticky card, highlight menu, search, notes, side panel, hidden chrome). It ignores events while a text field,
  a sheet or a modal has the keyboard, except a field editor left stale under the reader: the library's search field
  (it stays in the hierarchy at zero opacity), or a field gone from the window or hidden while none of the reader's
  own text inputs is open (sticky card, highlight note, in-book search, go-to, sheet text box: SwiftUI's multi-line
  fields do not report their hosting view reliably). Such an editor is resigned and the key routed, so → and ⌘Z work
  right after opening a library search hit; with the library on screen no editor is ever treated as stale.
  `AppModel.openReader` also resigns text focus (`PlatformServices.resignTextFocus`).
- `LecturasCommands`: ⌘, Ajustes, ⌘O Cargar, ⇧⌘W back to the library, ⌘Z/⇧⌘Z (text field first, then the sheet when it
  was the last input, else the book), ⌘F search, ⌘G/⇧⌘G next/previous hit, Lector menu (⌘L go to page, ⌘D bookmark,
  ⌥⌘I Índice, ⇧⌘N Notas, ⌘1–⌘4 tools — disabled while the calco is up —, «Enviar página actual»), zoom ⌘+ ⌘− ⌘0,
  ⌥⌘1/⌥⌘2/⌥⌘3/⌥⌘4 Focus / Cuadrícula / Categorías / Estante.
- Accessibility: identifiers (`AXID`) on every control the tests use; identifiers on containers go with
  `.accessibilityElement(children: .contain)` so they do not override their children's. Spanish labels everywhere
  (voseo).
- No network: no entitlement or ATS key; EPUBs render in a non-persistent `WKWebView` with JavaScript off for content,
  a `WKContentRuleList` blocking http(s)/ftp/ws, and a `lecturas-epub:` scheme handler that serves only sanitized
  manifest items (and the bundled fonts) with a CSP; everything else is a 404 (CA9, CA15).

## Estante

- `LibraryModel` owns what stands on the shelf: `shelfSections` («Leyendo», then one per document type),
  `shelfRows(width:)` (the core's `ShelfLayout.rows` per section, cached until the books, the filters, the sort or the
  width change), `shelfCard` (the book whose card is open) and the arrow-key walk (`shelfMove`, over the rows as
  drawn last). `ViewMode.shelf` is saved in `library.viewMode` like Focus and Cuadrícula; the model's `browseMode`
  is the view restored when the topics gallery closes.
- `ShelfView` only draws: every book is placed at the `x`, `y`, `width` and `height` the core gave, in points. The
  title of an upright spine is a row laid out along the spine's height and rotated 90°. Spine text has a fixed size
  (it does not follow Dynamic Type; the card does).
- `ShelfCardOverlay` is an overlay of `LibraryScreen`, not a sheet, so the shelf stays visible under the dim. On the
  Mac the card takes no clicks for one double-click interval after it opens: the second click of a double click lands
  on the dim and resumes reading (the card may cover the book that was clicked).
- Keys: `MacKeyRouter.handleLibrary` (arrows, Space, Escape; Enter and ⌘I are the library's own) and
  `LecturasPadApp.handle` on iPad with a hardware keyboard.

## Tests

- CA23 audit (review round 2): `LibraryUITests.test_CA23_accessibilityAudit` runs the system accessibility audit
  (element descriptions) on Focus and Cuadrícula. Not yet on the Mac reader: the audit reports «Unknown role» for
  the scrubber (a custom adjustable slider) and the spread's page container.
- `make app-test` — `LecturasTests`, logic only (no host app, never shows UI), under temporary `LECTURAS_HOME` /
  `LIBRETA_HOME`. Covers: import batch (CA1, CA22 cancel), filters and chips (CA2), sort/Focus memory, search to page
  312 and the reader primed (CA3), ficha rename/validation/tag autocomplete (CA18, CA19), delete + undo + purge (CA26),
  CLI parity on one library (CA12), page turns/spreads/jumps/progress (D21), Mano creates nothing (CA4 logic),
  annotations across reopening (CA5 logic), undo/redo, sticky/marker/highlight menu, three-level TOC (CA6), search
  while indexing (CA21), sheets and references (CA7), calco, sending twice through a fake launcher and Libreta's
  receive (CA8), missing Libreta (CA14), exports (CA10/CA17 logic), cover drawing vs. the core layout within 1 pt
  (CA11), the D42 launcher, EPUB serving (CA15), the content rule list and the static no-network checks (CA9), fonts.
  `ReviewRound1Tests` (also run on iPadOS) pins the review fixes: Lazo edits and copy/paste, ghost paper, EPUB marker
  mapping and erasing, zoom tiles, EPUB opening off the main thread, tag sidebar order, the stale field editor, the
  EPUB location line and background, the side panel showing the chrome, thumbnails for every page, the ribbon on touch
  screens, per-device hints, «Seguir leyendo» card widths and the send banner's count.
- `make e2e-ui` — `LecturasUITests` (takes the mouse and keyboard; waits for and holds `/private/tmp/lienzo-ui.lock`,
  always released; refuses to start without developer tools access; runs under `xcodebuild-watchdog.sh`). Each test
  gets a fresh `/private/tmp/lecturas-uitests.XXXXXX` library seeded by the runner through LecturasCore (synthetic
  PDFs from `LecturasTests/Fixtures.swift`, `esquema.pdf` staged by `ui-cli`). Library: chips (CA2), search to page 312
  (CA3, then → turns the page), import list statuses (CA22), ficha tag autocomplete (CA18), labels on every control
  (CA23 partial; Focus / Cuadrícula keep their own names). Reader: Mano drag + keys (CA4, CA20 tap), annotations across
  a relaunch (CA5), three-level TOC (CA6), thumbnails of a 450-page PDF without an outline. Notes: sheet on page 47 and
  its chip (CA7), the calco's «Panel» button, missing Libreta (CA14), sending twice to a Debug Libreta.app staged in
  `/private/tmp/lecturas-e2e-libreta` (CA8; skipped when it is not built or Libreta is already running; the staged
  copy is stopped after the run). Every launch loads `scripts/netguard`'s dylib (`DYLD_INSERT_LIBRARIES`, staged by
  `ui-cli`) and checks its marker, so any non-`AF_UNIX` socket, connect or name lookup aborts the app (CA9). Failure
  artifacts (screenshot, accessibility tree, database) go to `e2e-artifacts/ui/`.
- `make e2e-ui UI_TESTS=LecturasUITests/ScreenshotTourUITests TOUR_HOME=/private/tmp/lecturas-seed-wst.XXXX` — a
  screenshot tour (light and dark: Focus, grid, search, ficha, Ajustes, PDF reader, Índice, notes Panel and Calco,
  EPUB) over a `make seed-wst` library, for looking at the app with real books; skipped without `TOUR_HOME`.
- `make perf-ui` — `PerformanceUITests` on the **Perf** configuration (Release optimization, no sandbox, `PERF_UI`):
  Focus frame times with 500 books (p95 ≤ 16.7 ms, ≤ 1 % over 33 ms) and «Leer» → first page of a 1000-page PDF
  (< 1 s). Budgets are enforced (exit status). The app records the samples itself (`LECTURAS_PERF_LOG`): FrameMeter
  (a display link that runs for 1 s after the last carousel motion) and `PerfMarks` (click on «Leer» → first page
  bitmap on screen). For Focus the app walks the carousel itself (`LECTURAS_PERF_SWEEP=60`: 60 animated steps forward
  and back, one every 150 ms). Driving it with XCUITest key presses measured the runner instead, because each event
  takes an accessibility snapshot on the app's main thread (p95 25.7 ms that way, 8.3 ms without). Summary in
  `/private/tmp/lecturas-perf-ui/summary.txt`. Last run (MacBook, 120 Hz display): Focus with 500 books p95 8.3 ms,
  0.05 % of frames over 33 ms; first page of the 1000-page PDF in 145–171 ms.

## Reader and notes details (review round 1)

- **Opening an EPUB** (`AppModel.openReader`): the container, package, table of contents and letter counts are read
  on a background queue; meanwhile `AppModel.opening` shows the reader's frame with a spinner and «Biblioteca»
  cancels it. PDFs open at once. The time is logged as `epubOpen` (`PerfLog`).
- **Zoom** (100–800 %): whole-page bitmaps stop at `PageImageCache.maxWholePage` (2 700 px wide); past that the
  page shows that bitmap scaled and, on top, a sharp tile of just the visible region (`renderRegion`), re-rendered
  120 ms after scrolling settles. ⌘+ / ⌘− zoom about the viewport's centre, pinch and double click about their point
  (`ReaderModel.zoomAnchor`, applied with `ScrollViewProxy.scrollTo(_:anchor:)`).
- **Índice without an outline** (PDF): a `LazyVGrid` with a thumbnail of every page (`PageThumbnail`, 76 pt wide,
  rendered by the page cache), the pages on screen marked and scrolled into view. Opening the side panel (Índice /
  Marcadores / Resaltados / Notas) shows the chrome again, so its tabs never sit under the traffic lights.
- **Marcador libre on EPUB pages**: strokes are stored relative to their block (× 1000 ÷ the block's width). The
  overlay asks the paginator for the rect of each stroke's block on the current screen page and draws it with
  LibretaCore's highlighter renderer in the multiply layer (`EPUBMarkerInk`), like PDF pages; the marker eraser
  hit-tests the strokes where they are drawn.
- **EPUB appearance**: the page background follows the system (white / «Oscuro») until a background is chosen in
  «Aa». The top bar shows «capítulo · NN %» once (the section title is left out when it is the chapter label), and the
  scrubber's knob follows the reading progression the label shows.
- **Bookmark ribbon**: on the Mac the unbookmarked ribbon appears on hover; on iPad (no hover) a faint outline
  (18 %) shows while the bars are visible.
- **Sheet tools**: Mano, Bolígrafo, Lápiz, Resaltador, Goma, **Lazo** and Texto. The Lazo uses LibretaCore's `Lasso`
  (select by polygon, transform, recolor, duplicate, pasteboard payload `dev.libreta.elements`): drawing selects the
  strokes and text boxes it surrounds; dragging inside the selection moves it, the corner handle scales it; its bar
  offers Color, Copiar, Duplicar, Eliminar (also ⌫ / ⌦), and «Pegar» on any sheet (a ghost sheet is created by the
  paste). Each edit is one undo step on the sheet's stack. A new (ghost) sheet already shows its paper.
- **Calco header**: «Calco · p. N», Opacidad, a visible «Panel» button and «Ocultar calco»; «···» keeps «Alinear con
  la página» and «Nueva hoja». Ink swatches have a hairline so black stays visible on the dark tool row. The hints
  name each device's input (Mac: mouse / trackpad; iPad: Pencil / finger).
- **Sends to Libreta**: every hand-off writes its package to a folder of its own (`tmp/outbox/<stamp>-<id>/`), so a
  quick second send never replaces a file Libreta has not read yet; the one-day sweep of `tmp/` removes them. The
  banner counts what Libreta will add («1 hoja nueva», «Libreta agrega lo que le falte» when nothing is unsent here: Libreta may recreate a trashed notebook), sits over the book area (above
  the panel footer when the notes are below), and on iPad a hand-off to an app that is not Libreta is reported as
  «Enviado a otra app» and not recorded (`SentToOtherApp`).
- **Library**: the grid sidebar lists tags by book count (selected first) with their counts and a filter field;
  «Seguir leyendo» cards keep a 300 pt slot when there are fewer books than slots; each option of a segmented control
  keeps its own accessibility label (the group is «Vista»).

## Performance

- Page bitmaps: `PageImageCache` renders with PDFKit off the main thread at the view's pixel width, keeps a small
  LRU and shows any cached size of the page while the right one renders.
- Covers: `CoverCache` prefetches ±6 around the Focus index at the carousel's pixel width; generated covers are drawn
  from the core's `CoverLayout` with CoreText (no text measurement on the main thread beyond the drawing).

## iPad

`LecturasPad` runs the shared code (library, Focus, ficha, settings, reader, notes) with an iPad shell and its own
input layer. Same bundle id as the Mac app (D44). Decisions: SPEC «Implementation decisions» → «iPad app, round 1».

### Layout on iPad

- Reader: two-page spreads in landscape (the Mac's spread rule on the view width); one page in portrait.
- Notes panel: a side panel of ~40 % in landscape (the Mac's resizer); in portrait and in compact width (Split View)
  it sits **below** the book, 50 % of the height by default, resizable 35–70 % with the capsule handle («Cambiar el
  alto de las notas», adjustable), remembered in `notes.panelBelow`. In compact width the side panel (Índice,
  Marcadores, Notas) is a sheet and the top bar keeps only icons (bookmark and «Enviar página» move into «Más»).
- Tool row (review round 3): it adapts to the width it gets, not to the size class alone (`ToolRow.Density`, a
  `ViewThatFits` with layout priority over the hint): the tools with their names and every option inline (colors,
  Marcador libre's widths and Borrador); else the names with the options behind one swatch button (the palette
  popover, `reader.tool.options`); else icons only (44 pt targets); narrower than every tool (a 320 pt window with the
  calco) the tools scroll. The hint gives way first; «Deshacer» / «Rehacer» stay (touch devices put them before the
  hint, D30; they act on the sheet when the pen last wrote there). The calco row collapses the same way (colors into
  one swatch, then «Nueva hoja en p. …», which stays in the calco chip's ··· menu); the chip itself has a third form
  without the opacity slider (its ··· menu then offers 30–90 %) and fades while the pen writes (`NotesModel.inking`),
  so it never hides the page's running head.
- Notes panel below the page (review round 3): the writing area comes first. One header row (Notas, Panel / Calco,
  «Enviar» = send the changed sheets, the sheet's ··· menu with the send caption, «Enviar notas a Libreta», «Solo esta
  hoja», paper, «Ver la hoja entera», Pegar, Borrar; ×), one tool row (tools, colors — collapsed into a swatch when
  narrow —, «+ Hoja en p. 47» or its icon, undo / redo), then the sheet; no footer. Beside the page (landscape, Mac)
  the mockup's layout stays (caption row, footer). With no sheet the caption says «Sin hojas todavía», not «Todo
  enviado».
- Focus (review round 3): the title / chips / buttons block is measured (`onGeometryChange`), so the covers take what
  is left at any text size (the block stops growing at accessibility-2); the chips wrap (`FlowLayout`) and «Leer» /
  «Ficha» stack when they do not fit; below 600 pt or at accessibility sizes the counter goes under the buttons
  instead of the corner; the ‹ › buttons are dark translucent discs with a shadow (legible over white PDF covers).
  The chip row's end fade is 44 pt (a chip under it reads as «more», not as a word cut in half).
- Narrow windows, other fixes (review round 3): the compact side panel (a sheet) has a «Listo» row; Ajustes wraps its
  section buttons instead of scrolling them past the edge, and its rows put the control under the text below 420 pt;
  the notes header drops its «Notas» title below 360 pt; the library search field picks its placeholder from its own
  width («Buscar» below 175 pt), so the text is never clipped.
- Split View and Slide Over work: every layout decision reads the view size and the horizontal size class, never the
  device. The breakpoints live in `Adaptive` (Support/Adaptive.swift): import batch side by side ≥ 900 pt (else the
  file list sits above the ficha walk, collapsible), ficha two columns ≥ 640 pt, Ajustes sidebar ≥ 620 pt, full
  library header ≥ 760 pt, one chips row ≥ 700 pt. `adaptiveSheet(width:height:)` keeps the Mac's fixed sheet sizes
  and uses page sizing on iPadOS 18+; icon buttons get `Adaptive.minHit` (44 pt on iPad). Focus sizes its covers so
  the first side cover stays whole on screen.
- Notes sheet: the panel shows the sheet at the panel's width and the paper's ratio (`NotesPanel.sheetFit`), scrolling
  vertically; «Ver la hoja entera» (sheet menu, `notes.fitWhole`) fits it whole.
- Sticky notes: on iPad the open card is an overlay of the page area (`StickyCardOverlay`, placed by
  `StickyCardPlacement` from the icon's anchor), so it never covers the bars or the scrubber; the typing state lives in
  `ReaderModel.stickyTyping` (the card may be rebuilt while the keyboard comes up). The Mac keeps the popover.
- Test hooks (Debug): `LECTURAS_UI_TEST_WIDTH=<pt>` lays the whole app out in a window that wide with a compact size
  class, standing in for Split View / Slide Over in the UI tests; the sheets (Ajustes, the import batch, the ficha,
  «Ir a la página», the compact side panel) narrow their content the same way, since a simulated narrow root still
  presents them from the full-screen scene. With `LECTURAS_UI_TEST_BOOK`, `LECTURAS_UI_TEST_TOOL` (hand | highlight
  | marker | sticky), `LECTURAS_UI_TEST_NOTES` (panel | calco) and `LECTURAS_UI_TEST_ZOOM` (1–8) set the reader's
  state at launch (`AppEnvironment.applyReaderHooks`); `LECTURAS_UI_TEST_TURN_LOG=<file>` appends the turner's drags
  («drag 1 neighbour=1») and turns («turn 1»).
- Real Split View / Slide Over: the UI tests cannot resize a simulator scene (XCUITest has no multitasking API, and
  the simulator starts in full-screen apps mode), so the narrow suites simulate the width. Manual check before a
  release: iPad Air simulator → Control Center → Windowed Apps, drag the window to ~400 and ~590 pt, walk the
  library, a PDF with each tool, the notes panel and the calco.

### Turning pages

`PageTurner` (Reader/PageTurner.swift) drives the interactive turn on both platforms (SPEC decision AR1):
`dragChanged`/`dragEnded` from the page's hand drags (the iPad `TouchSurface`, which reports the finger's
translation even while the page under it slides; the Mac's `DragGesture`, compensated for the page's own offset),
`scrollChanged`/`scrollEnded` from the trackpad, `animateTurn` from keys and edge taps. `PageTurnPhysics` holds the
decision (40 pt or 300 pt/s), the rubber band and the spring; a `CADisplayLink` / `NSScreen.displayLink` (a 120 Hz
timer without a screen) steps it. PDF: `TurnPager` keeps the previous and next spreads beside the current one only
while the page moves (at rest only the shown spread exists, for VoiceOver and the UI tests); the turn is performed
when the spring lands. EPUB: within a chapter `EPUBWebController.setTurnOffset` scrolls the web view with the drag
(the next screen page is the next CSS column). Across a chapter boundary (review round 3; before, the page only
rubber-banded and the release loaded the chapter in place) the whole page slides and the neighbouring chapter's page
slides in beside it: `EPUBNeighbourRenderer` (Reader/EPUBNeighbours.swift) keeps a second, hidden `WKWebView` with
the reader's configuration (no page JavaScript, the content rule list, the private scheme) under the page's opaque
background, and whenever the reader settles in a spine item it lays out the next item (first page) and the previous
one (last page) at the page's size and settings and keeps a snapshot of each. `hasNeighbour` is true once the
snapshot exists (until then a drag rubber-bands as before); when the turn lands the snapshot stays over the page
(`cover`) until the reader's web view has laid the chapter out, then goes after its next paint. A change of size,
columns or text settings drops the snapshots. Back-to-back turns: while a turn settles, the incoming page is a
neighbour that takes no input, so `TurnCatcher` covers the page area during the settle — a drag lands the settling
turn at once and continues from the new page, an edge tap turns again (review round 3: 6 flings 0.5 s apart turned
4 pages). «Curvar» (iPad, `CurlPager`) hosts the PDF spreads in a `UIPageViewController` with the page-curl
transition; EPUB pages always slide (Ajustes says so under «Curvar»). Settings key `reader.turnStyle`
(`slide`/`curl`) plus the existing continuous flag («Scroll»). The EPUB paginator's setup waits until the web view's
viewport has taken a new frame (`EPUBWebController.setupScript`), and a burst of resizes (a panel sliding in or out)
keeps the text that was first on the page before it (`resizeAnchor`).

### Input model

SwiftUI gestures cannot tell the Pencil from a finger, so every drawable surface (PDF page, EPUB overlay, sheet,
calco, sticky ink canvas) has a UIKit `TouchSurfaceView` inside its ZStack, above the bitmap and below buttons and
sticky icons. It turns raw touches into `SurfaceEvent`s:

- `TouchRouter` (pure, tested): each contact gets a role. `SurfacePolicy`: Pencil and pointer → the active tool unless
  Mano; finger → navigate unless «Anotar con el dedo» (D29) or a surface where the finger always draws (the sticky
  card). Mano makes everything navigate (CA4). Taps (≤ 8 pt, ≤ 0.5 s), double taps (≤ 0.3 s, 40 pt, navigation
  only), two/three-finger taps = deshacer/rehacer (D30). A Pencil touch cancels a finger gesture in progress.
- `PalmGuard` (D28): fingers are ignored while the Pencil is down and 300 ms after; contacts with `majorRadius` ≥ 40 pt
  are palms and never do anything; a Pencil stroke is never cancelled by a finger or palm.
- Ink: coalesced touches feed the wet stroke (LibretaCore `InkStabilizer` → `PageRenderer` items drawn by the surface
  with `CGDisplayListRenderer`, the same pipeline as Libreta); predicted touches are drawn but never stored. Stored
  points are page points with pressure (force ÷ max), tilt and azimuth in degrees and time in ms (`PencilMapping`).
- Enclosing scroll views: `delaysContentTouches = false`; their pan accepts the Pencil only under Mano, and needs two
  fingers when a finger annotates.
- Pinch zoom on the surface (direct touches, gated by the palm guard); double tap zooms; a single tap toggles the
  chrome after 0.3 s (so a double tap does not flash it).
- Hover (Pencil `zOffset` > 0): a preview of what will happen — color dot (pens, Marcador), ring (borrador), caret
  (texto), a sticky-note outline.
- Pencil double tap / squeeze (`UIPencilInteraction`, on the window): the system's preferred action —
  «cambiar a la anterior», «cambiar a goma» (Marcador libre's eraser, else the previous tool), «paleta» (popover);
  the target is the book, the sheet the pen last wrote on, or the calco row (D33, D35). `PencilRouter` is tested.
- Hardware keyboard: `.commands` (⌘O, ⌘F, ⌘G, ⌘Z/⇧⌘Z routed to the sheet or the book, ⌘L, ⌘D, ⇧⌘N, ⌘1–4, zoom,
  ⌘,) and `onKeyPress` for arrows, PgUp/PgDn, Esc and Space (tap turns, hold = Mano while held: `SpaceKey`, CA20).
  While a text field or view is the first responder (`TextInputFocus`) these shortcuts let every key through.

### Files and Libreta

- «Cargar»: document picker (PDF, EPUB, `.lecturas`, as copies). Drag & drop onto the library (copied into
  `tmp/drop-*` first). «Abrir con… → Lecturas» / «Compartir → Lecturas» arrive through `onOpenURL` (document types
  in Info.plist; `Documents/Inbox` is cleaned after import).
- Exports (`.lecturas`, annotated PDF, notes PDF) go to the share sheet; the `.libreta` package of CA14 goes to
  «Guardar en Archivos».
- Libreta: «Enviar notas a Libreta» and «Abrir en Libreta» present the open-in menu with UTI `dev.libreta.notebook` or
  `com.adobe.pdf`; the send is recorded (channel `share`) only when an app received the file; dismissing the menu is a
  silent cancel. Test mode (D42, M3): `LECTURAS_TEST_NO_LIBRETA=1` = no app to open it; `LECTURAS_TEST_HANDOFF_LOG`
  records `<uti>\t<name>` instead of presenting the menu.

### iPad tests

- `make ipad` builds for the simulator 'iPad Pro 11-inch (M5)' (`IPAD_SIM` to override). `make e2e-ipad-air` runs
  the whole `e2e-ipad` on 'iPad Air 11-inch (M3)' (`IPAD_SIM_EXTRA`; screenshots in `e2e-artifacts/ipad-air-shots/`),
  and `make e2e-ipad-all` runs both.
- `make e2e-ipad`: developer-tools check; logic tests `LecturasPadTests` (touch routing and palm rejection, the
  recorded Pencil + palm replay `Fixtures/pencil-palm.json` → highlight created, no turn, no zoom; pressure and tilt
  kept; Pencil double tap / squeeze per preferred action and D33 target; Space; launcher UTI, channel and CA14; CA17
  read by PDFKit; plus the Mac's library/reader/notes model tests on iPadOS); the CA10 round trip with the Mac CLI
  (`ca10-fixture.sh make` → the iPad imports mac.lecturas, adds a bookmark, exports pad.lecturas → `ca10-fixture.sh
  check`); then `LecturasPadUITests` inside the GUI lock with deadlines, one retry on a rebooted simulator when no
  test started, and a skipped test failing the target. Screenshots land in `e2e-artifacts/ipad-shots/`.
- UI tests: CA4 (Mano Pencil drag turns and creates nothing; a finger with «Resaltar texto» still turns), CA5
  (highlight, marker, sticky with text, bookmark survive a relaunch; «Anotar con el dedo» on, D53), CA7 (a sheet on
  p. 47, read on, the «p. 47» chip goes back), CA3 (a library search hit opens p. 312), Focus swipe + «Leer»,
  portrait (one page; the notes open below the book). Layout (`PadLayoutUITests`, portrait and landscape): the import
  batch, the ficha, the library chips and tag popover, the notes sheet (paper ratio, inside the panel, its foot
  reachable), sticky cards at the margin and low on the page (inside the page area, also while typing), the reader
  chrome with each of the four tools selected (bars, tool row, undo / redo, scrubber inside the window; panel tabs;
  the calco with its row and chip), the notes panel's controls (below the page: the sheet starts under two bars and
  has ≥ 70 % of the panel), the dialogs («Ir a la página», the missing-Libreta dialog, «Eliminar» and its undo
  banner), the search results and Ajustes — every control inside the window and hittable. Narrow windows
  (`LECTURAS_UI_TEST_WIDTH`): `PadNarrow400UITests` (import batch, ficha, reader chrome with every tool, notes, sticky
  cards, Ajustes, dialogs, search), `PadNarrow590UITests` (import, ficha, reader chrome, notes, Ajustes),
  `PadNarrow320UITests` (library, reader, notes) and `PadNarrowWindowUITests` (the library at 400 pt; the Focus counter
  never over «Leer» / «Ficha»). Turning (`PadTurnUITests`): a short slow drag settles back, a long drag turns, the
  first page springs back, edge taps, «Curvar», 6 rapid flings = 6 turns, an EPUB chapter boundary crossed both ways
  with the neighbour on screen mid-drag (turn log), and the PDF crisp at 200 % (`LECTURAS_UI_TEST_ZOOM`; the grey
  per dark pixel ratio of a screenshot does not grow over 100 %). `PadLibraryUITests` also reopens a book from Focus
  right after going back (three times) and checks CA25 in the app (a PDF with i–iv front matter: «p. iii» in the top
  bar and scrubber, the Índice's labels, the sheet's reference, the in-book search hits). CA9 on iPad
  (`PadNetworkUITests`): the runner listens on 127.0.0.1 (the simulator shares the host's loopback) and a hostile
  EPUB and a PDF pointing at it are opened and read; no connection may arrive. The logic bundle also runs
  `PlatformTests` on iPadOS (CA11 cover drawing, CA15 serving and a book script that must not run in the reader's
  web view, CA9 rule list and Info.plist). Each class sets
  its orientation before the app launches. Accessibility (`PadAccessibilityUITests`, CA23): the system audit on
  Focus, Cuadrícula, the reader and the notes (with the exceptions noted in the test), the carousel's label, and the
  library at the largest accessibility text size (the header turns compact). `make perf-ipad` runs
  `PadPerformanceUITests` (Perf configuration; Focus with 500 books, library opening, first page of a 1000-page PDF,
  the Mac's budgets), which `e2e-ipad` skips. A simulator that ignores a rotation fails the test with
  `SIMULATOR-ORIENTATION-STUCK` (`PadUITestCase.launch` waits for the window's orientation, nudges the simulator once,
  then fails with it); when every failure of the run carries it, `make e2e-ipad` reboots the simulator and runs those
  tests again.
  The simulator cannot synthesize an Apple Pencil: Debug builds read `LECTURAS_UI_TEST_TOUCH_KIND=pencil` (every
  finger touch on the input surfaces is a Pencil touch) and `LECTURAS_UI_TEST_FINGER_ANNOTATES=1|0`. Libraries are
  `mkdtemp` directories under /private/tmp seeded by the runner (`SharedLibrary`); settings go to the UI-test domain.
  `ipad-simulator.sh prepare` also marks the keyboard's one-time introductions as shown (their animation kept
  XCUITest waiting for the app to idle).
- `make seed-wst-ipad`: `scripts/seed-wst.sh` (wst read-only, books APFS-cloned through the CLI) builds a 60-book
  stratified library (`IPAD_SEED_COUNT`) in a temp home, which is cloned into the simulator app's data container
  (`Library/Application Support/Lecturas`) with the app not running; the app is launched and a screenshot saved to
  `e2e-artifacts/ipad-seed/library.png`. Development data only; the simulator keeps it until the app is deleted.

### CA13 manual checklist (on Carlos's iPad, only when he asks)

1. Install a Debug build from Xcode on the iPad (never from the automated targets).
2. Load a PDF and an EPUB with «Cargar» and through «Compartir → Lecturas» from Archivos.
3. Read a chapter in Mano with the Pencil: page turns by drag and swipe, no marks; pinch and double-tap zoom;
   rest the palm while turning.
4. Highlight a paragraph by dragging the Pencil over it; change its color; Marcador libre with pressure; a sticky
   note written by hand; a bookmark.
5. Double tap / squeeze the Pencil: back to the previous tool; with «cambiar a goma» in Ajustes del Pencil, the eraser.
6. Open the notes in landscape and portrait, resize; write a sheet, use the calco, «p. N · ir».
7. Send the notes to Libreta (open-in) and check the notebook; export the annotated PDF through the share sheet.
8. Split View with Archivos: drag a PDF into the library.
