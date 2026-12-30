# Lienzo macOS app — implementation notes

Companion to `docs/SPEC.md` (source of truth) and `docs/CORE_API.md` (LienzoCore contract). This file
describes how the app in `App/` is built so later work (part 2 and beyond) can extend it without
re-reading every file.

## Build & test

```sh
cd App
xcodegen generate                       # App/Lienzo.xcodeproj is generated (gitignored)
xcodebuild -project Lienzo.xcodeproj -scheme Lienzo -configuration Debug -derivedDataPath .build build
xcodebuild -project Lienzo.xcodeproj -scheme Lienzo -configuration Debug -derivedDataPath .build build-for-testing

# App logic tests: no test host, they run inside xctest and never launch the app UI.
xcodebuild -project Lienzo.xcodeproj -scheme Lienzo -derivedDataPath .build test-without-building \
  -only-testing:LienzoTests -destination 'platform=macOS' -parallel-testing-enabled NO
# Optional: PNG snapshots of the canvas for visual review
TEST_RUNNER_LIENZO_SNAPSHOT_DIR=/tmp/lienzo-snaps xcodebuild … -only-testing:LienzoTests/SnapshotTests

# UI tests take over mouse and keyboard: only run them on purpose (`make e2e-ui`), one at a time
# (other agents share the GUI lock /private/tmp/lienzo-ui.lock). One class or test:
make e2e-ui UI_TESTS=LienzoUITests/NavigationUITests/test_CA8_wikiLinkAutocompleteSuggestsBoardAndChoosingItLinksAndOpensIt
```

`make e2e-ui` builds the CLI, copies it to `/private/tmp/lienzo-e2e-cli/lienzo` (the sandboxed runner can only
read and execute under `/private/tmp`) and passes it as `TEST_RUNNER_LIENZO_CLI`; the result bundle is
written to `e2e-artifacts/LienzoUITests-<date>.xcresult`. Test timeouts are on: each test may run 2 minutes
(`LienzoUITestCase.executionAllowance`; the CA6 guard 4, the measurement 5, the Makefile caps any allowance at
5), so a hung app fails one test instead of stalling the run; `make perf-ui` passes the same `UI_TIMEOUTS`
(XCTest only applies an allowance when timeouts are on), and `make make-check` (part of `make e2e`) fails
when any UI test run of the Makefile (e2e-ui, perf-ui, e2e-ipad) lacks `-test-timeouts-enabled YES`. It skips `PerformanceMeasurementUITests`, and
naming that class in `UI_TESTS` stops with a message pointing to `make perf-ui` (it would otherwise run nothing
and pass): the CA6 measurement runs in `make perf-ui`, on a **Release** build by default
(`PERF_CONFIGURATION=Debug make perf-ui` measures Debug; users run Release). It also takes over mouse and
keyboard, about 2 minutes once the UI targets are built (a hung run stops after the 5-minute allowance); it
prints launch, first render, median / p95 / worst pan/zoom step latency, the share of steps over one 60 Hz
frame and the verdict against the CA6 budget from `/private/tmp/lienzo-perf-ui/summary.txt`, then compares the key=value
metrics the test writes (`metrics.txt`) with the checked-in `docs/perf-baseline.txt`: one line per metric,
`REGRESSION vs baseline: …` when a value exceeds baseline × tolerance (1.5); result bundle
`e2e-artifacts/LienzoPerfUITests-<date>.xcresult`; exits 0 whatever the numbers. Neither target
takes the GUI lock itself: wrap them in it when other UI runs share the Mac
(`until mkdir /private/tmp/lienzo-ui.lock 2>/dev/null; do sleep 15; done; make perf-ui; rmdir /private/tmp/lienzo-ui.lock`).

- **Re-run `xcodegen generate` after adding or removing files**: XcodeGen lists the files when it
  generates the project.
- Targets (in `App/project.yml`):
  - `Lienzo`: the macOS 14 app, bundle id `dev.lienzo.Lienzo`, not sandboxed, ad-hoc signed
    (`CODE_SIGN_IDENTITY "-"`), `lienzo://` URL scheme (Info.plist is generated from `project.yml`; do
    not edit `App/Lienzo/Info.plist` by hand). It depends on the local package `..` (product `LienzoCore`).
  - `LienzoTests`: unit tests **without a test host**. They compile the app sources directly (every file
    in `App/Lienzo` except `App/LienzoApp.swift`, the `@main` entry point, plus `App/Shared`) plus
    `App/LienzoTests`.
  - The iPad targets (`LienzoPad`, `LienzoShare`, `LienzoPadTests`, `LienzoPadUITests`) live in the same
    project; see `docs/MOBILE_NOTES.md` "iPad".
  - `LienzoUITests`: XCUITest e2e bundle (`make e2e-ui`; never run it casually: it drives the mouse and
    keyboard). Each test launches the app with `launchEnvironment["LIENZO_HOME"]` = a fresh temporary
    library under `/private/tmp` (the sandboxed runner may write there via `LienzoUITests.entitlements`).
- Swift 5 language mode, `SWIFT_STRICT_CONCURRENCY = minimal`. The app builds without compiler warnings;
  keep it that way.
- Library location: `LIENZO_HOME` from the environment, or the `-LIENZO_HOME <dir>` launch argument
  (UserDefaults argument domain), else `~/Library/Application Support/Lienzo/` (`LibraryModel.openStore()`).

## Architecture

**Shared app code.** Everything that does not touch AppKit lives in `App/Shared` (model, canvas
layers, cards, panels, support) and is compiled into both the macOS app and the iPad app. Platform
differences go through *hooks*: `AppModel` members declared once per platform with the same signature,
in `App/Lienzo/Platform/AppModel+Mac.swift` and `App/LienzoPad/Platform/AppModel+Pad.swift`
(`isTextInputFocused`, `forwardUndoToTextInput(redo:)`, `isShiftHeld`, `isCommandHeld`, `activateApp()`,
`endTextFocus()`, `chooseImages()`, `chooseArchivesToImport()`, `exportBoard(_:format:)`,
`pasteFromClipboard(splitLines:at:)`, `openImageFile(_:title:)`), plus same-name representables
(`NoteTextEditor`, `YouTubePlayerWebView`) in each app folder. `App/Shared/Support/Platform.swift`
holds the `PlatformView` / `PlatformImage` / `PlatformColor` aliases; shared files import AppKit or
UIKit only inside `#if os(...)`. After changing shared code build both (`make app app-test ipad`).

```
LienzoApp (@main, Window scene "main")
 └─ AppBootstrap.shared ── opens the LienzoStore once; queues lienzo:// URLs until started
     └─ AppModel (@Observable, @MainActor) ── composition root, every user action
         ├─ LibraryModel   store, board list, user writes + undo/redo, live reload, agent edits
         ├─ NavigationModel current board, back/forward history
         ├─ BoardDocument  snapshot of the current board + derived data + CanvasLayout
         └─ CanvasModel    viewport, selection, transient interactions (drag, marquee, connect,
                           resize, inline editing, flash)
Views read `AppModel` from the environment (`@Environment(AppModel.self)`) and call its methods.
Nothing but `AppModel` / `LibraryModel` writes to the store.
```

- **One user gesture = one LienzoCore batch.** `AppModel.perform(title) { writer in … }` runs
  `LibraryModel.perform` (`store.write(actor: Actor.user, intent: title)`), records the batch in the undo
  history, refreshes the board list and reloads the current board. Errors become a status toast.
  `title` is a Spanish intent ("Mover tarjeta") shown in the activity log.
- **Undo/redo** (`UserUndoStack`): undo = `Writer.undoBatch(batchId)` (new batch); its id goes on the redo
  stack. Redo = undo of that undo batch (the core makes this round trip exact, including connections
  and column membership; see CORE_API §9). Agent batches never enter this history. Undo conflicts (an
  agent changed the entity later) are skipped by the core and reported in a toast. ⌘Z / ⇧⌘Z are
  forwarded to the text system (`undo:` / `redo:`) while a text view has focus.
- **Local version wins**: drags persist absolute positions computed from the frames captured when the
  drag started (`CardDragState.startFrames`), and inline editors keep their own text, so a concurrent
  agent change to the same card is overwritten by the user's save (versions keep increasing).

### Live reload (`LibraryModel`)
1. A `ChangeObserver` (LienzoCore) wakes up on the in-process notification, on the
   `dev.lienzo.changed` distributed notification posted by the CLI / MCP server, and on its own 2 s
   polling timer (fallback).
2. While the app is active a second 2 s timer, plus a check on `NSApplication.didBecomeActive`, compares
   `PRAGMA data_version` (catches batch status changes such as accept, which add no change rows) and
   bumps `externalRevision`.
3. Changes whose batch was produced by this app (`ownBatchIds`) are ignored. The rest refresh the board
   list, record purple "agent edit" highlights (`agentEdits`, 10 s) and call
   `AppModel.handleExternalChange`, which reloads the current board when it is affected: a change on the
   board, on any board (board/ref card titles depend on other boards), on a board shown by a board/ref
   card (`BoardDocument.linkedBoardIds`, previews) or on a card targeted by an item ref
   (`refTargetItemIds`). If the current board was deleted, the canvas falls back to the closest live
   ancestor.
4. Every reload prunes interaction state that points at vanished cards (`pruneInteractions`: drag,
   resize, marquee, connect, nudge, label editing). If the card being edited inline was deleted by an
   agent, the edit is not lost: a non-empty note text is offered back ("Recuperar nota" re-creates the
   note) or copied to the pasteboard; a connection label is copied to the pasteboard.
5. The user's own writes go through `AppModel.perform`, which flushes pending nudges first and then
   calls `afterOwnWrite()` (prunes navigation history of deleted boards + reloads).

### Canvas
- Coordinates: LienzoCore board coordinates are "world" points (top-left origin). `Viewport`
  (`screen = world * scale + offset`) converts; zoom keeps the point under the cursor fixed; scale
  0.1–4. Per-board viewports are remembered in `CanvasModel.savedViewports`; a board opened for the
  first time is fitted (`Viewport.fitting`).
- `CanvasLayout` computes the world frame of every card: top-level cards from `x/y/w` and height
  (`h`, fixed kind heights from `CardMetrics.fixedHeight`, or the height measured by the rendered card,
  else `Item.estimatedHeight`). Columns stack their children with the core constants
  (`Geometry.columnHeader/Spacing/Inset`) and the same height formula as `Geometry.columnHeight`.
- Measured heights: auto-height cards (notes, links, refs) report their rendered height through
  `onGeometryChange` → `BoardDocument.reportMeasuredHeight`, coalesced into one relayout per run-loop turn.
- Rendering (`CanvasView`), back to front: `DotGridBackground` (Canvas), `CanvasBackgroundHitArea`
  (click = deselect / select connection under the pointer, double-click = new note, drag = marquee),
  `ConnectionsLayer` (Canvas: arrows + dashed connect preview), cards, `ConnectionLabelsLayer` (clickable
  label chips / invisible hit targets), `MarqueeOverlay`, `InlineEditorsLayer`, `EmptyBoardHint`,
  `ZoomControl`.
- **Culling**: only cards whose frame intersects the culling rectangle are rendered
  (`CanvasLayout.visibleIds`); children follow their column; dragged cards always render on top. The
  rectangle (`CardCulling.rect`) is the visible world rect grown by half the 240 pt screen margin and
  snapped outward to a power-of-two world grid of about that size, so pan steps that do not cross a grid
  line keep exactly the same rectangle (`LienzoTests/CardCullingTests`).
  Zooming only scales: cards, connection labels and arrows look the same at any zoom (no simplified far view).
  Below 40 % cards just lose their handles, which keep their on-screen size (`CardRenderState.isFar`).
- Cards live in one world-space layer (`CanvasCardsLayer`): each card (`CanvasCardView`) is laid out at its
  world size and offset to its world origin, and the canvas applies `scaleEffect(scale, anchor: .topLeading)`
  plus the viewport offset to the layer as a whole. The layer is `Equatable` on (culling rect, scale) and
  does not read the viewport, so a pan step only moves one container; cards are `Equatable` too (the model
  reference is ignored) and used with `.equatable()`, so card bodies are not re-evaluated by panning. Chrome that must keep a constant on-screen
  size (selection outline, handles, agent badge) divides by `scale` (`px(_:)`).
- Gestures report locations in the named coordinate space `CanvasSpace.name` (canvas screen points).
  Drag, resize and marquee keep their anchor in **world** space (`CardDragState.startPointer`,
  `ResizeState.startPointerX`, `MarqueeState.startWorld`) and compute deltas from the current pointer
  converted with the *current* viewport, so zooming or scrolling during a gesture keeps the card under the
  pointer. A drag of a card that is not the stale drag's card resets it. ⎋ cancels an active drag or resize
  (`cancelledGestureId` swallows the rest of that gesture); a drop into a column re-checks that the
  column and the dragged cards still exist.
- Arrow-key nudges accumulate in `CanvasModel.nudge` (shown immediately through `displayFrame`) and are
  saved as ONE batch "Mover tarjetas" 0.4 s after the last key (`nudgeSelection` / `flushNudge`), or before
  any other write, undo/redo, board change or app termination.
- Focus: `CanvasEventMonitor` registers itself as `AppModel.canvasKeyView` (accepts first responder and
  swallows plain keys, so no beep); ending a text edit (`endTextFocus`) makes it first responder, also
  when the focus was in a table (sidebar). Keys are ignored while a `WKWebView` (video player) has focus.
  Space-pan state is reset when the window / app resigns key, and space is re-checked with
  `CGEventSource` on mouse down so a missed key-up cannot leave the canvas in pan mode.
- `CanvasEventMonitor`: an invisible AppKit view behind the canvas (`hitTest` returns nil) with a local
  NSEvent monitor for: two-finger scroll / wheel → pan, ⌘+wheel and pinch → zoom around the cursor,
  space+drag and middle-button drag → pan, and canvas keys when no text input has focus
  (⌫/⌦ delete, ↩ edit, ⎋ commit/deselect, arrows nudge 1 pt / ⇧ 10 pt, ⌘A select all, ⌘= zoom in).
  ⌘+ / ⌘− / ⌘0 (keys and Ver menu) zoom around the pointer when it is over the canvas
  (`AppModel.canvasPointerLocation`, `zoomIn(around:)`), else around the canvas center (toolbar / zoom control).
  ⎋ and ⌘↩ commit the inline editors even while the text view has focus. Keys are ignored while a
  sheet is attached or the sidebar outline has focus.
- Inline editors are drawn in **screen space** above the cards (AppKit text views do not behave inside a
  scaled SwiftUI hierarchy): `NoteTextEditor` (NSTextView, grows with the text, smart quotes off) for
  notes, a `TextField` for column/board/link/video/image titles, a `TextField` for connection labels.
  They commit on ⎋, ⌘↩ (note), ↩ (titles), click on the canvas or another card, navigation, and app
  termination. An empty note abandoned right after its creation is deleted and its creation is removed
  from the undo history.

### Interactions (all in `AppModel+Interactions.swift` / `AppModel+Cards.swift`)
| Gesture | Result |
| --- | --- |
| click card / ⇧- or ⌘-click | select / toggle in selection |
| drag card(s) | moves the selection (column children excluded when their column moves); drop on a column inserts at the pointer (`moveItems(.intoColumn)`), drop elsewhere persists absolute positions (takes cards out of columns) |
| drag background | marquee selection (⇧ extends) |
| click background | deselect, or select the connection within 6 pt |
| double-click background | new note at the point, editing |
| double-click card / ↩ | note: edit; column, board, link, video, image: title editing on ↩, open on double-click; board: enter; ref: navigate (item refs center + flash the target); link/video: browser; image: Preview |
| drag right-edge dot onto a card | `connect(from:to:)` (dashed highlight on the target) |
| drag bottom-right handle | width (images keep aspect ratio) |
| ⎋ during a drag / resize | cancels it (cards go back) |
| arrows / ⇧ arrows | nudge 1 / 10 pt, saved as one batch when the keys rest |
| ⌫, ⌘D, context menu | delete, duplicate (+30,+30), color, copy deep link, copy id, open, edit |
| connection label: click / double-click / menu | select / edit label / edit, «Forma», «Ordenar flechas del tablero», delete |
| selected connection | shows its handles and the form bar (recta, curva, con vértices: `ConnectionPreset.choices`; the core keeps the other presets). Dragging a small dot bends that stretch, a ring moves its bend point (saved once, on release; ⎋ cancels); double-click on a ring removes the point. Elbow corners align with their neighbours within 8 pt |
| «Ordenar flechas» (toolbar, ⌥⌘L, ⌘K; iPad: «Más» menu) | `ConnectionRouter.tidy` bends the arrows that pass behind a card or cross another one, and the automatic ones leaving the same card. Cards do not move; one undo step. It runs when asked, not when a card moves. Mac and iPad only: Android and the web draw the result |
| sidebar row dragged onto the canvas | `ref` card to that board (drop of `lienzo://` strings); a dragged folder (`lienzo-folder:<id>`) is ignored |
| sidebar board or folder dragged onto a folder row, a board row or the «Tableros» header / bottom bar | moves it there (`AppModel.handleSidebarDrop`: into a folder, a board becomes a sub-board, the root; a folder only goes into a folder or the root). Into itself → toast «No se puede mover «X» dentro de sí mismo» |
| checklist box in a rendered note | toggles `- [ ]` / `- [x]` on that line |
| `[[Board]]`, `[[Board#Card]]`, `lienzo://…` in a note | the card's own click opens it (`NoteLinkHits`: link blocks are drawn by `NoteLinkRenderer`, which records the frame of every link run; the card's `SpatialTapGesture` maps the click to the link — the card gestures take clicks before the `Text`'s link handling on macOS; ⇧/⌘-click only selects) and navigates (`LienzoStore.resolveWikiTarget`: a title shared by several boards opens the one nearest the current board — itself, child, sibling, ancestor — like the links index; still ambiguous → toast asking for a path); `http(s)`, `mailto` and `file` links open in their app, any other scheme is refused (`ExternalOpener`) |
| unlabeled connection midpoint | not hit-testable (clicks reach the card below; the background hit test selects connections within 6 pt) |
| drag on the minimap | the minimap mapping is frozen for the whole drag |

### Window
`ContentView` = `NavigationSplitView` (sidebar + `BoardDetailView`) with the unified toolbar
(`MainToolbar`: breadcrumb on the leading side; Nota, Enlace, Imagen, Video, Columna, Tablero, Conectar).
`BreadcrumbView`: back (⌘[), forward (⌘]), parent (⌘↑), ancestors (collapsed to "…" beyond 3) and the
current board. `SidebarView`: board tree with disclosure (ancestors of the current board auto-expand),
selection = current board (a single click opens the row's board: rows are draggable, which keeps the
`List` selection from following clicks on macOS 26), rename on double-click / context menu, new root board, new sub-board, copy
link, delete with confirmation, «Mover a…» (`MoveToSheet`). Folders (docs/SPEC.md «Folders») come first in each container:
a click opens or closes them, double-click renames, the bottom bar has «Nueva carpeta», and their context menu has Nuevo
tablero, Nueva carpeta, Renombrar, Mover a… and Eliminar carpeta… (confirmation with the counts). Menus live in `LienzoCommands` (Archivo: new note/board/column/link/video/
images; Edición: undo/redo, duplicate, delete, connect; Ver: zoom; Ir: back/forward/parent).
"Enlace"/"Video" open `URLPromptSheet` (prefilled from the clipboard); "Añadir" writes the card at once and
closes the sheet, and its preview loads on the canvas (see "Link previews" below). "Imagen" opens an `NSOpenPanel`,
imports the files as assets (off the main thread) and adds them side by side in one batch.
Back/forward (⌘[ / ⌘]) commit inline editors and skip boards deleted since they were visited.

### Link previews (CA19, docs/SPEC.md "Link previews")
- **At once, then filled in the same batch.** Paste, drop, the "Enlace" / "Video" sheet, the ⌘K palette and
  the iPad's Share Extension write the card immediately (`Writer.addLink`: URL, site = host; YouTube → video
  card with the standard thumbnail), then `AppModel.startLinkPreviews` calls
  `LienzoStore.fillLinkPreviews(itemIds:actor:continuing: <creation batch>…)` off the main thread
  (LienzoCore's `LinkPreviewer`: YouTube oEmbed, HTML / Open Graph with redirects and meta refresh, site
  icon, PDF first page, arXiv, bot-wall retry, derived title). The batch is already one of the app's own
  (`LibraryModel.adoptOwnBatch`), so live reload ignores it; `finishLinkPreviews` reloads the board and the
  panels. One ⌘Z removes card and preview; ⌘Z before the preview lands removes the card and the late
  preview is dropped by the core (`batch_undone`).
- **Loading state.** `CanvasModel.loadingPreviews` (card ids) → `CanvasCardView.isLoadingPreview`: a link
  without an image shows an image-shaped area with a spinner and "Obteniendo vista previa…" (same shape as
  the image, and the placement reserves the image height: `AppModel.linkCreationHeight`), a card with an
  image or a video shows a small spinner next to the site / "YouTube".
- **Display.** `BoardDocument.linkPreviews[itemId]` (`LinkPreviewInfo`: file URLs of `imageAssetId` /
  `iconAssetId` when the asset exists in this library) → `CardDetail.link`. `LinkCardView` draws the stored
  image first (offline, after a `.lienzo` import), else the remote `imageURL` (fetched by `ImagePipeline`
  under the previewer's rules and never from a private network address, see below), else the site icon (34 pt,
  next to site and title), else the globe line; the title is 16 pt semibold (`LinkCardView.titleSize`); PDFs (`LinkDisplay.isPDF`: `contentType`, `.pdf`, arXiv
  `/pdf/`) show the top of the rendered first page with a "PDF" badge. `VideoCardView` draws the stored
  thumbnail, else `imageURL` / `hqdefault`, and "YouTube · <channel>".
- **"Actualizar vista previa"** (card menu; on every selected link / video card when the card is selected):
  `refreshLinkPreview` → `fillLinkPreviews(mode: .refresh)` in a NEW batch (id made by the app, recorded in
  the undo history as "Actualizar vista previa"). Offline it says "Sin conexión: no se puede actualizar la
  vista previa"; a page that cannot be read changes nothing ("No se pudo obtener la vista previa del
  enlace"); a page that still declares an image which could not be downloaded (the core keeps the stored
  one) → "No se pudo descargar la imagen; se mantiene la anterior" ("…de la vista previa" when the card had
  none), also when the texts changed; no change → "La vista previa ya está al día"
  (`AppModel.refreshMessage`).
- **Pending previews.** Every started preview is recorded in `LinkPreviewQueue` (`AppModel.previewQueue`:
  `UserDefaults.standard` on the Mac, the app group's defaults on the iPad) with its library and batch, and
  removed once written. `AppModel.start()` and every return to the foreground call
  `resumePendingLinkPreviews()`, which completes what the app (quit) or the Share Extension (closed after
  its 8 s budget) left, still in the creation batch. Entries expire after a day.
- **Plain http.** The Mac app, the iPad app and the Share Extension set `NSAppTransportSecurity` /
  `NSAllowsArbitraryLoads` (in `App/project.yml`; guarded by `ReviewRound5CoreTests.testAppsMayLoadPlainHTTP`):
  without it every `http://` preview failed under ATS. The core's SSRF guard (docs/CORE_API.md § 15) keeps
  pages from making the app fetch the LAN or the Mac itself.
- **Undo / redo while a preview loads.** The core handles both: a fill whose creation batch was undone writes
  nothing (`batch_undone`), unless the card came back by ⇧⌘Z, then the preview joins that redo batch; a move made
  while the preview loaded undoes without a conflict and keeps the preview. A card deleted while its preview
  loads still gets it (inside the creation batch), so undoing the delete brings it back complete; the outcome
  says `deleted` with `changeCount > 0`. A refresh whose image download fails keeps the card's image.
- **Several URLs at once.** `fillLinkPreviews` writes each card as soon as its preview resolves (one batch);
  `onWrite(index, outcome)` is called after each write, so the app can stop that card's spinner and reload
  it right away instead of waiting for the slowest host (the app's own batches do not trigger live reload).
- **Network switches.** `LIENZO_NO_NETWORK=1` disables previews (cards stay placeholders);
  `LIENZO_HTTP_FIXTURES=<dir>` replays a recorded case (UI tests:
  `LinkPreviewUITests` points it at `conformance/http/github`).

## File map (`App/Lienzo` = macOS only, `App/Shared` = shared with iPad)

Since the iPad app was added, `Model/*`, `Canvas/*` (except `CanvasView.swift` and the AppKit
`NoteTextEditor` / `YouTubePlayerWebView`), `Cards/*`, `Support/*` and the panels in `Window/`
(`AgentViews`, `CommandPaletteView`, `InspectorView`, `BoardMapView`, `URLPromptSheet`,
`CommonViews` = `EmptyLibraryView` + `StatusToast`) live under `App/Shared/`; the paths below are
relative to whichever of the two folders holds the file. macOS-only: `App/*`, `Platform/*`
(`AppModel+Mac`, `PasteboardReader+Mac`), `Canvas/CanvasView.swift`, the AppKit representables and the
window views (`ContentView`, `MainToolbar`, `BreadcrumbView`, `SidebarView`).

| Path | Contents |
| --- | --- |
| `App/LienzoApp.swift` | `@main`, `AppBootstrap` (opens the store once), `AppDelegate` (URL scheme, terminate), `LibraryErrorView` |
| `App/LienzoCommands.swift` | menu bar commands |
| `Model/AppModel.swift` | composition root, `perform`, reload, undo/redo, status toast |
| `Model/AppModel+Navigation.swift` | open/navigate/back/forward/parent, initial viewport, focus + flash, deep links, `[[wiki]]` links (`WikiLinkURL`) |
| `Model/AppModel+Cards.swift` | creation (note, column, child board, link/video, images), delete, duplicate, color, copy link/id, checklist toggle, open, inline editing, connection labels |
| `Model/AppModel+Interactions.swift` | `displayFrame`, clicks, drag-move, column drop, marquee, connect drag, resize, drops, zoom/pan, keyboard actions |
| `Model/AppModel+Boards.swift` | sidebar board actions (create, rename, delete, copy link) |
| `Model/AppModel+Folders.swift`, `Model/LibraryTree.swift` | folders and moves (Mac and iPad): `libraryTree` (folders + boards), create / rename / delete folder (+ summary), «Mover a…» rows (`moveDestinations`), `move(_:to:)` with the cycle message, sidebar drops (`SidebarItem` drag text) |
| `Model/AppModel+Insert.swift` | ⌘V / ⌥⌘V paste, drops (files, images, URLs, `.lienzo`), `.lienzo` import; one batch per gesture, pending ghost cards while image URLs download; video play/close, open externally, reveal image |
| `Model/AppModel+LinkPreviews.swift` | link previews (CA19): `startLinkPreviews` (fill created link / video cards in their creation batch), `refreshLinkPreview` ("Actualizar vista previa"), `resumePendingLinkPreviews` (`LinkPreviewQueue`) |
| `Model/AppModel+WikiAutocomplete.swift` | `[[` popover logic: query detection, ranking, "Crear sub-tablero", insertion via `NoteEditorBridge` |
| `Model/AppModel+Agents.swift` | `AgentToastState` (merged per actor, 10 s / pending 30 s), `AgentPresence` (60 s), toast actions, activity actions (undo batch, accept/discard, permission) |
| `Model/AppModel+Palette.swift` | ⌘F search, ⌘K quick palette, ⌘O go-to-board: modes, results, commands; `SnippetFormatter` (bolds the `⟦match⟧` markers of `SearchHit.snippet`; `[[wiki]]` brackets stay text) |
| `Model/AppModel+Exchange.swift` | export (md / json / .lienzo, NSSavePanel + "Incluir sub-tableros"); `exportFileName`: the board title without invalid characters, cut to 200 bytes (decomposed, whole characters, "…") so long titles still make a valid file name |
| `Model/ActivityDescriber.swift` | Spanish lines/summaries for activity batches ("Añadió nota «…»", "+3 tarjetas · +2 conexiones") |
| `Model/ImportProvenance.swift` | agent authorship of imported `.lienzo` archives: purple highlight + "Claude · importado (.lienzo)" badge + agent toast for cards an agent last changed, "importado de Claude" on the import batch in Actividad (batch → agent map in `UserDefaults`). `ImportProvenance.Ledger` keeps who wrote each imported board, card and connection (`app-provenance.json` in the library directory: id → actor, version, batch); `.json` / `.lienzo` exports (`exportData`, `writeExport`, the iPad share sheet) restore `updatedBy` for entities whose version is unchanged since the import, so agent authorship survives Mac → iPad → Mac |
| `Model/BoardGraph.swift` | board map graph: tidy-tree layout of the board hierarchy + ref / wiki edges |
| `Model/LibraryModel.swift` | store wrapper, board list, writes + undo history, live reload, agent edits |
| `Model/BoardDocument.swift` | current board snapshot, `BoardCardInfo` / `RefCardInfo` / `ImageCardInfo`, measured heights, layout |
| `Model/NavigationModel.swift`, `Model/UserUndoStack.swift` | history stacks |
| `Canvas/Viewport.swift`, `Canvas/CanvasLayout.swift` | coordinate transform; frames, draw order, culling, tiles (`CardTile`), hit testing, `CardMetrics` |
| `Canvas/CanvasModel.swift` | viewport (offset and zoom observed apart), rendered set (`CardRenderState`), hovered card, selection, interaction state structs |
| `Canvas/CanvasLayers.swift` | `WorldContent` (cards + labels in world coordinates), `ConnectionsOverlay`, `CanvasContentLayers` (iPad / snapshots: SwiftUI transform), `WorldLayout` |
| `Canvas/CanvasView.swift` (macOS) | canvas composition, background gestures, marquee, empty hint, zoom control |
| `Canvas/WorldHostView.swift` (macOS) | the cards hosted in AppKit with the viewport in the container's bounds, raster scale, hover tracking (CA6) |
| `Support/RenderLatencyProbe.swift`, `Support/PerfAutopilot.swift` | pan / zoom frame timing and the self-driving CA6 sequence (`LIENZO_EXPOSE_TIMINGS` only) |
| `Canvas/CanvasCardView.swift` | card chrome, gestures, connect dot, resize handle, agent badge, flash, context menu |
| `Canvas/ConnectionsLayer.swift`, `Canvas/ConnectionGeometry.swift` | arrows, labels, geometry |
| `Canvas/ConnectionEditing.swift` | bending arrows: drag state, handles, form bar |
| `Canvas/CanvasEventMonitor.swift` | NSEvent monitor (scroll, pinch, space-pan, keys) |
| `Canvas/InlineEditors.swift`, `Canvas/NoteTextEditor.swift` | screen-space editors |
| `Canvas/DotGridBackground.swift` | dotted background |
| `Canvas/VideoPlayerLayer.swift` | screen-space inline YouTube player (`WKWebView`, IFrame API on youtube-nocookie, baseURL `https://dev.lienzo.app/`, non-persistent data store, error → "Abrir en YouTube" fallback) |
| `Canvas/MinimapView.swift` | minimap (`MinimapGeometry`, click/drag recenters), `PendingCardsLayer` |
| `Cards/NoteCardView.swift`, `Cards/MarkdownParser.swift` | markdown blocks (headings, lists, checklists, quotes, code, rules) + inline markdown, wiki links, bare URLs; render cache |
| `Cards/BoardCardView.swift` | child board card (preview grid, "Sub-tablero · N tarjetas"), `CardIcon` |
| `Cards/RefCardView.swift` | reference card ("↗ REFERENCIA", target, path) |
| `Cards/ColumnCardView.swift` | column background/header, drop insertion line |
| `Cards/MediaCardViews.swift` | rich link card (stored preview image / remote fallback, site icon + title without image, PDF first page with a "PDF" badge, loading state, site · domain, title, summary), video card (stored thumbnail, play, "YouTube · channel", "Abrir en YouTube"), image card |
| `Window/*` | `ContentView` (+ `.inspector`, palette overlay), `BoardDetailView` (+ agent toast), `EmptyLibraryView`, `StatusToast`, `MainToolbar` (+ agent pill, search, info, activity), `BreadcrumbView`, `SidebarView` (+ `LibraryTreeNode` folders and boards, export submenu), `MoveToSheet`, `URLPromptSheet`, `InspectorView` (`BoardInfoPanel`, `ActivityPanel`), `AgentViews` (pill, toast), `CommandPaletteView`, `BoardMapView` |
| `Support/ImagePipeline.swift` | off-main ImageIO downsampling in size buckets, NSCache, remote images through `RemoteFetch` (no private addresses, 5 MB cap), `PipelineImage`, pure-SwiftUI `Spinner` |
| `Support/RemoteFetch.swift` | GET under the link previewer's transport rules (redirects by hand, private-address guard, per-request timeout within a total budget, size cap; unreachable origins reported), `UnreachableOriginsTransport`, `LinkPreviewer.treatingAsUnreachable` |
| `Support/InsertPayload.swift` | pasteboard / `NSItemProvider` → `InsertPayload` (file, image data, URL, text) |
| `Support/LinkPreviewQueue.swift` | previews started but not written yet (`UserDefaults`; the iPad app group's, shared with the Share Extension), completed at the next start / activation |
| `Support/Theme.swift` | colors (canvas #F5F4F1, selection #0A66D9, agent #6E4BD8, card tints; all adapt to dark mode), sizes |
| `Support/AccessibilityID.swift` | every accessibility identifier |
| `Support/UserFacingError.swift` | Spanish error messages (core codes / known messages → Spanish), app errors |
| `Support/ExternalOpener.swift` | the only place that opens URLs / files in other apps (scheme allowlist, `LIENZO_NO_OPEN`) |
| `Resources/Assets.xcassets` | accent color |

Tests (`App/LienzoTests`): `AppModelTests` (create/edit/abandon notes, drag + undo/redo, column in/out,
connect, marquee/duplicate/color/delete, resize, child board title + navigation, ref focus + flash, deep
and wiki links, sidebar actions, board-ref drop, live reload from a second store with agent highlight,
undo conflicts, connection labels), `FolderSidebarTests` (folders and moves: create / rename / delete with its
summary and undo, `libraryTree` order, «Mover a…» rows, moves into folders, boards and the root, cycle messages,
sidebar drops, external folder changes), `GeometryTests` (viewport, connection geometry, layout, culling,
navigation, undo stack, 500-card layout perf), `MarkdownParserTests`, `SnapshotTests` (offscreen
rendering of the canvas layers incl. a 500-card board; `ImageRenderer` cannot draw AppKit-backed
controls in the test runner, so snapshots compose only pure-SwiftUI layers — this is also why cards use
`Spinner` instead of `ProgressView`).
Part 2: `InsertTests` (classification, pasteboard reader, 5 dropped images non-overlapping in one batch,
YouTube paste + inline play, ⌥⌘V lines, mixed paste, `.lienzo` drop / open, link display, YouTube embed,
image pipeline), `WikiAutocompleteTests` (query, ranking, choose → link + backlink + navigation, create
sub-board, duplicate titles by path, escape), `AgentActivityTests` (agent batch from a second store →
toast, presence, Ver cambios, Deshacer todo; merged toasts; 20-change batch undone from the activity
panel; pending accept/discard; read-only; describer verbs), `PaletteAndPanelsTests` (⌘F across boards +
scope + jump/flash, ⌘O, ⌘K dynamic rows, snippets, board info, board graph, minimap geometry, export),
`RichCardSnapshotTests` (link/video/image/pending cards and minimap in light and dark).
Review round 1: `ReviewRegressionTests` (grouped "Deshacer todo" = one ⌘Z, back/forward skip deleted
boards, undo peek/pop, coalesced nudges saved once and before leaving the board, link scheme allowlist,
column image heights, browser image + URL paste).
`LIENZO_SNAPSHOT_DIR` (`TEST_RUNNER_LIENZO_SNAPSHOT_DIR=… xcodebuild test-without-building`) writes PNGs.
CA19: `LinkPreviewCA19Tests` (compiled into both `LienzoTests` and `LienzoPadTests`) drives `AppModel` with
the recorded pages of `conformance/http/` (`FixtureTransport`, several cases through `MultiFixtureTransport`,
`GatedTransport` to hold a preview while the card is inspected): YouTube watch + Shorts (title, channel,
stored thumbnail, hqdefault fallback), GitHub (Open Graph image + title + site), Ink & Switch (redirects +
meta refresh), arXiv PDF (paper title, authors, first page), W3C PDF (document title), Wikipedia without
og:image (site icon), Amazon bot wall (derived title + favicon); the card is on the canvas before any byte
arrives and card + preview are one batch / one ⌘Z (redo restores both), ⌘Z while loading drops the late
preview, three pasted URLs fill in the gesture batch, "Actualizar vista previa" (one undoable batch; offline
message; an image that times out keeps the stored one and says so, `refreshMessage` cases), an unreachable
image URL becomes a link titled from the URL with one request in all, the image URL download keeps to the
preview budget, `RemoteCardImageTests` (a card's remote `imageURL`: private addresses never requested, a
redirect to one stops, 5 MB cap, network off), a `.lienzo` round trip into an offline library shows the stored image, the pending queue
(resumed in the creation batch, per library, expiry) and the card states render. UI:
`LienzoUITests/LinkPreviewUITests` (⌘V of a GitHub URL served by `LIENZO_HTTP_FIXTURES` → image + title on
the card; the board's archive imported into a second library and shown with `LIENZO_NO_NETWORK=1`; with
`conformance/http/crafted`, a PDF download shows its first page and title and an SVG-only page its site icon).
`LienzoUITests/CanvasGesturesUITests` drives the mouse gestures on a zoomed canvas (move, connect from the
hover dot, resize, marquee, Delete, ⌘Z) and checks the world amounts, which covers the hosted-content
coordinate conversion (see "CA6 rendering").
`LienzoUITests/FolderUITests` moves a board into a folder from its context menu («Mover a…» sheet) and by dragging
its row onto a folder row.

## Conventions

### Adding a card kind (or replacing a renderer)
1. Content view in `Cards/` taking plain values (no model access in the body), sized to fill the frame it
   is given (`maxWidth/maxHeight .infinity`) or to report a natural height (auto-height kinds).
2. Height rule in `CardMetrics.fixedHeight(of:width:)` (return nil for auto height; then the card is
   measured after rendering).
3. If it needs data beyond `Item` (other boards, assets…), compute it in `BoardDocument.load` (inside the
   single `store.read`) into a dictionary keyed by item id, add a `CardDetail` case and fill it in
   `CanvasContentLayers.detail(for:)`.
4. Add the `switch` case in `CanvasCardView.content`, the double-click behavior in `AppModel.openItem`,
   title editing in `AppModel.startEditing` (if any), context-menu entries in `CardContextMenu` and an icon in `CardIcon`.
5. AppKit-backed content (WKWebView, text views, `ProgressView`) must not live inside the scaled card:
   render a placeholder in the card and put the live view in a screen-space overlay like
   `InlineEditorsLayer` / `VideoPlayerLayer` (one player, for `canvas.playingVideoId` only).

### Accessibility identifiers (`Support/AccessibilityID.swift`)
Add new identifiers to `AccessibilityID`, never inline. Cards are accessibility containers labeled with
their title, value = kind, `isSelected` trait when selected.

| Area | Identifiers |
| --- | --- |
| Canvas | `canvas`, `canvas.marquee`, `canvas.emptyHint`, `canvas.zoom`, `canvas.zoomIn`, `canvas.zoomOut`, `canvas.zoomFit`, `canvas.minimap`, `canvas.renderLatency` (UI tests only, see below) |
| Cards | `card.<id>`, `card.<id>.connectHandle`, `card.<id>.resizeHandle`, `card.<id>.agentBadge` ("Claude · hace N s", with the purple outline), `card.<id>.agentShownAt` (UI tests only, see below), `card.<id>.flash` (navigation highlight), `card.<id>.task.<line>`, `card.<id>.play` (video), `card.<id>.openExternal` (video "Abrir en YouTube"), `card.<id>.image`, `card.<id>.preview` (link / video preview image, only once drawn), `card.<id>.siteIcon`, `card.<id>.title` (link / video title text), `card.<id>.previewLoading` (preview being fetched), `card.pending` (ghost while a pasted image URL downloads) |
| Editors | `card.note.editor` (NSTextView), `card.title.editor`, `connection.<id>`, `connection.label.editor` |
| Video player | `video.player.<itemId>`, `video.player.web` (WKWebView), `video.player.close`, `video.player.openYouTube`, `video.player.fallback` ("no se puede reproducir aquí" view), `video.player.state` (UI tests only, see below) |
| `[[` autocomplete | `wikiAutocomplete`, `wikiAutocomplete.board.<boardId>`, `wikiAutocomplete.create` |
| Toolbar | `toolbar.newNote`, `toolbar.newLink`, `toolbar.newImage`, `toolbar.newVideo`, `toolbar.newColumn`, `toolbar.newBoard`, `toolbar.connect`, `toolbar.agentIndicator` ("Claude conectado" pill, only while an agent wrote in the last 60 s), `toolbar.search`, `toolbar.boardInfo`, `toolbar.activity` (title "Actividad (N)" and value "N pendiente(s)" while agent batches wait for confirmation) |
| Agent toast | `agentToast`, `agentToast.showChanges`, `agentToast.undoAll`, `agentToast.accept`, `agentToast.discard` (pending batches), `agentToast.close` |
| Inspector | `inspector`, `inspector.tabs` (segmented: "Este tablero" / "Actividad") |
| Este tablero | `boardInfo`, `boardInfo.path`, `boardInfo.id`, `boardInfo.copyId`, `boardInfo.child.<boardId>`, `boardInfo.backlink.<index>`, `boardInfo.linksTo.<boardId>` |
| Actividad | `activity`, `activity.scope` (segmented: "Este tablero" / "Toda la biblioteca"), `activity.permission` (picker), `activity.pendingHeader` ("N lotes esperan tu confirmación"), `activity.batch.<batchId>`, `activity.changes.<batchId>` (disclosure), `activity.undoBatch.<batchId>`, `activity.accept.<batchId>`, `activity.discard.<batchId>`, `activity.importedFrom.<batchId>` |
| Palette (⌘F/⌘K/⌘O) | `palette`, `palette.field`, `palette.scope` (search only), `palette.result.<index>` |
| Sidebar | `sidebar`, `sidebar.board.<id>`, `sidebar.newBoard`, `sidebar.renameField`, `sidebar.boardMap`, `sidebar.boardMap.toggle`, `sidebar.boardMap.node.<boardId>`, `sidebar.folder.<id>`, `sidebar.newFolder`, `sidebar.folderRenameField`, `sidebar.root`, `sidebar.menu.moveTo` |
| «Mover a…» | `moveTo.sheet`, `moveTo.destination.root`, `moveTo.destination.<folderOrBoardId>`, `moveTo.cancel` |
| Breadcrumb | `breadcrumb`, `breadcrumb.back`, `breadcrumb.forward`, `breadcrumb.parent`, `breadcrumb.segment.<boardId>` |
| Other | `sheet.url.field`, `sheet.url.confirm`, `sheet.url.cancel`, `emptyLibrary.createBoard`, `statusMessage`, `export.includeChildren` (checkbox in the export save panel) |

`card.<id>.agentShownAt` (`AgentShownAtProbe`) exists only when the app runs with `LIENZO_EXPOSE_TIMINGS=1`
(`LienzoUITestCase.configure` sets it): an invisible 1 pt text drawn with the agent highlight whose text is the
moment the agent's change appeared on the canvas (unix seconds, ms). The CA1 test compares it with the batch's
`createdAt`; users never get it (VoiceOver would read the number).

Other `LIENZO_EXPOSE_TIMINGS=1` hooks (UI tests only):
- `canvas.renderLatency` (`RenderLatencyProbe`): `AppModel.pan` / `zoom` start a sample and a main run loop
  observer after Core Animation's commit ends it; the text is `"<total> <ms> <ms> …"` (last 256 samples).
  CA6 reads the samples of its pan/zoom sequences: `PerformanceUITests` (blocking, `make e2e-ui`) guards
  against regressions (3 sequences, at least 30 timed steps, p95 < 45 ms, about 1.6 × the worst recent Debug
  p95 of 27.7 ms; it does not check the 33 ms CA6 budget, which only a hand-run `make perf-ui` judges);
  `PerformanceMeasurementUITests` (`make perf-ui`) measures (see "CA6 rendering" below). Each sample is also an
  OSSignposter interval "Pan/zoom frame" (subsystem `dev.lienzo.Lienzo`, Points of Interest), so Instruments
  shows which work falls inside a frame.
- `LIENZO_PERF_AUTOPILOT=<file>` (`PerfAutopilot`, with `LIENZO_EXPOSE_TIMINGS=1`; `LIENZO_PERF_AUTOPILOT_RUNS`,
  default 4): once the board is on screen the app zooms in 4 steps and plays the CA6 pan / zoom sequence by
  itself (`AppModel.pan` / `zoomIn` / `zoomOut`, 350 ms apart, no synthesized events, the mouse stays free),
  writes the probe samples to `<file>` one per line and quits. For Instruments (`xctrace record --template
  'Time Profiler' --attach <pid>`) and quick before/after comparisons of builds; the CA6 number is still
  `make perf-ui`.

`LIENZO_IDLE_PROBE_LOG=<file>` (`IdleProbe`, Shared/Support/IdleProbe.swift; macOS and iPad): once a second the
app appends its main run loop wake-ups (also per tenth of a second) and its running Core Animation animations to
the file, plus the moments the agent toast and highlights start and end (format and the iPad findings in
docs/MOBILE_NOTES.md, "XCUITest notes" and "Idle after an agent batch"). `AppIdleUITests` (both platforms)
launches with it and asserts that the app is idle on the canvas at rest and again after an agent's highlight and
toast end (timed from those events, settled within 8 s): no animation of its own and at most 10 wake-ups per
second (measured on the Mac: 1-3); a failure attaches the probe file. The toast's arrival and departure are a
0.2 s ease-out scoped to the toast (`AgentToastView.transitionAnimation`; it was a spring on the whole detail
view, canvas included). `TEST_RUNNER_LIENZO_IDLE_PROBE_LOG=<dir
under /private/tmp>` makes every UI test write one file there. Audit result (December 2026): at rest the
app does nothing; the bounded redraws are the agent outline / badge (once a second for 10 s), the navigation
flash (1.8 s) and spinners while something loads, plus the 2 s fallback check for external changes while
active. The toolbar's agent pill redraws every 5 s only while an agent is present and once when it expires
(`AgentPresenceSchedule`; it used to redraw every 5 s forever), and `ImagePipeline` fails remote images at once
under `LIENZO_NO_NETWORK=1` (tests never reach the network or sit on a spinner).
- `video.player.state` (`PlayerStateProbe` in `VideoPlayerLayer.swift`): the inline YouTube player's state as
  reported by the IFrame API page: `loading`, `ready`, `playing` (`onStateChange` with `PLAYING`), or
  `error:<code>` (the player error that switches to the fallback). The page posts `{event, videoId}`; the
  coordinator turns `ready` / `playing` into `YouTubeEmbed.stateDidChange` notifications and errors into
  `onFailure`. CA2 (`PasteAndDropUITests`) waits up to 30 s for `playing` and fails on an error or the
  fallback, so it proves playback rather than only the web view being present
  (`LienzoTests/ReviewRound4Tests` drives the coordinator with fake script messages).
- `LIENZO_FLASH_DURATION` (seconds, ≤ 60): length of the navigation highlight (`card.<id>.flash`), so CA9
  can see the flash appear, stay on the card and fade while it polls; ignored without
  `LIENZO_EXPOSE_TIMINGS=1`.

Keyboard shortcuts for e2e: ⌘V paste (canvas, not while editing text), ⌥⌘V one note per line, ⌘F
search, ⌘K quick palette, ⌘O go to board, ⇧⌘O import `.lienzo`, ⌥⌘1 "Este tablero", ⌥⌘2 "Actividad",
in the note editor `[[` opens suggestions (↑/↓, ⏎ or ⇥ accepts, ⎋ dismisses).

### Other rules
- User-visible strings in Spanish; code, comments and identifiers in English.
- Views never call the store; they call `AppModel` methods. Network (metadata, downloads) happens before
  `perform`, never inside a write.
- Link and video cards are written at once (placeholder) and their preview is written later into the SAME
  batch (`startLinkPreviews`, "Link previews" below), so ⌘Z undoes card + preview. Only image URLs are
  downloaded before their write (`PendingCard` ghost), through the previewer's transport like preview images
  (`AppModel.fetchImage` / `downloadImage` over `RemoteFetch`: ephemeral session, at most
  `LinkPreviewer.maxImageBytes` = 5 MB, redirects followed, 8 s per request; a larger or failed image becomes a
  link card). Private addresses are refused unless the URL is itself on the user's network, decided as the
  previewer decides (`LinkPreviewer.isOnPrivateNetwork`, public: a private literal, or a name whose every address
  is private, e.g. an intranet `wiki.empresa.com` → 10.x or a Tailscale `nas.tailnet.ts.net` → 100.64/10), so
  such an image URL becomes an image card like a public one (it used to be refused by its host text alone and
  become a link card showing the same image as its preview). **Several image URLs** (a multi-line paste is one
  `.url` payload per line) are prepared side by side, at most `maxConcurrentPrepares` = 4 at a time
  (`prepareAll`, results in paste order), under ONE 20 s budget for the whole gesture (`ImageURLDownloads`), so
  the ghost never stays longer however many URLs there are (they used to download one after another, 20 s
  each). `ImageURLDownloads` also asks each origin once first: the other URLs of that origin wait for its
  answer, then download, or give up at once when it is unreachable (a dead host costs one 8 s connect timeout
  per paste, not one per URL). The unreachable origins go to the link cards' previews
  (`startLinkPreviews(…, unreachableOrigins:)`, `LinkPreviewer.treatingAsUnreachable`): their titles come from
  the URL at once instead of after another 8 s. Tests: `ImageURLPasteTests`.
- **Remote card images** (`ImagePipeline`): a card's `imageURL` is drawn only when no stored copy exists
  (legacy cards, `--no-fetch` agent cards, plans, imports). Whoever wrote the card chose that URL (a
  `.lienzo` file from someone else, an agent's plan), so the pipeline fetches it through `RemoteFetch` with
  `allowPrivateNetwork: false` always: no loopback / LAN / link-local address, also not behind a public name
  or a redirect (the transport resolves and re-checks), at most 5 MB (the body is cut, never read whole),
  8 s per request within 20 s, no cookies or cache (ephemeral `URLSessionTransport`); failures are remembered
  for the session. Opening an imported board therefore never sends requests to the user's router or NAS
  (a tracking pixel / CSRF). Intranet previews are unaffected: the user's own preview stored their image as
  an asset, which is drawn instead. Under `LIENZO_NO_NETWORK=1` remote images fail at once. Tests replace `AppModel.linkPreviewer`:
  `LinkPreviewer(isEnabled: false)` (no previews) or `LinkPreviewer(transport: FixtureTransport(…))`
  (recorded pages from `conformance/http/`).
- Optional-chained mutations that read the same property (`x?.a = f(x?.a)`) trip Swift exclusivity
  checks on `@Observable` state: compute into a local first.
- Reading `NSApp` must be nil-safe (`NSApp?`): the logic tests run without an `NSApplication`.
- New interaction state goes in `CanvasModel` as an `Equatable` struct; anything that affects frames
  must be applied in `AppModel.displayFrame` so cards, connections and editors stay in sync. It must
  also be cleared in `CanvasModel.resetInteractions` and pruned in `AppModel.pruneInteractions`.
- Errors shown to the user go through `UserFacingError.message(for:)`, which maps core error codes and
  known English messages to Spanish; app-originated errors are created with `UserFacingError.app(_:)`.
- Everything that hands a URL or file to another app goes through `ExternalOpener` (scheme allowlist
  `http`, `https`, `mailto`, `file`; `LIENZO_NO_OPEN=1` disables launching and records `lastRequest`).
  The video player only navigates inside the web view for YouTube hosts and the exact player origin
  host; new windows open in the browser only for `http(s)`.
- Slow work stays off the main thread: asset import (`AppModel.background`, the store is thread-safe),
  `.lienzo` decoding, exports, and the sidebar board graph (also debounced 300 ms). Board-card previews
  read only the first cards (`LienzoStore.previewItems(in:limit:)`) plus a count.
- ⌘Z / ⇧⌘Z peek the undo stack and pop only after the write succeeds; a `database` error (busy library)
  keeps the entry so the user can retry.
- Images inside columns keep their aspect ratio at the column's inner width (`CardMetrics.fixedHeight`,
  same rule as `Geometry.childHeight` in the core).
- ⌘V with image data plus a lone URL (browser "Copiar imagen") pastes the image; real text wins.
- Pasted text that is a bare file name ("informe.pdf", "foto.jpeg", "notas.md") stays a note: `looksLikeURL`
  (core) only turns scheme-less text into a link when the host starts with `www.`, ends in a common TLD, or
  has a path / query, and never when the "TLD" is a known file extension (docs/CORE_API.md).
- New cards without a point (toolbar, ⌘N, ⌘K palette, paste / pickers / import ref card) go to free
  space near the center of the view (`AppModel.creationOrigin` → `freeOrigin`): centered when that spot
  keeps 30 pt from every displayed card and loading placeholder, else the nearest free spot on a 20 pt
  grid in rings around it (up to 2400 pt), else below the content. Inserts compute it after the payloads
  are read, with the real size (image aspect ratio). Only double-click / "Nueva nota aquí" and drops place
  a card at an explicit point (SPEC "never overlap existing items").
- "Importar .lienzo" (⇧⌘O, the iPad's Files picker) accepts `.lienzo` and `.json` exports and decodes
  every chosen file as an archive whatever its extension (`InsertPayload.archive`); a file that is not an
  archive is reported by name ("No se pudo importar «x.json»: No es un archivo .lienzo válido").

## Status

### Done (part 1)
- XcodeGen project (app, host-less logic tests, UI test placeholder), local package dependency,
  non-sandboxed, ad-hoc signing, `lienzo://` URL scheme, `LIENZO_HOME`.
- Store layer with live reload (notification + polling + data_version), actor `user`, local undo/redo,
  navigation history, selection, agent-edit tracking (purple outline + "Claude · hace N s" badge, 10 s).
- Window: unified toolbar with creation buttons, breadcrumb with back/forward/parent, sidebar board tree
  (create, rename, delete, disclosure, drag onto canvas → ref card), status toasts, empty states.
- Canvas: infinite dotted background, pan (scroll, space+drag, middle button), zoom (pinch, ⌘+wheel,
  ⌘+/⌘−/⌘0, fit ⇧⌘0, zoom control) around the cursor, marquee, multi-select, multi-move persisted on drop,
  resize, connections with arrows/labels/styles/colors, connect by dragging the dot, delete, duplicate,
  nudge, context menu (open, color, copy deep link, copy id, duplicate, delete), double-click → note.
- Cards: markdown notes with clickable checklists and wiki/deep links, inline editing; board cards with
  preview; ref cards with navigation + center + flash; columns with drag in/out and insertion line;
  simple link/video/image cards; viewport culling (500 cards).

### Done (part 2)
- Rich cards: link (og:image hidden on failure, site · domain, title, summary; double-click opens the
  browser; "Actualizar vista previa"; since CA19 the card is written at once and its preview fills it in the
  same batch, see "Link previews"), YouTube
  video (thumbnail, play → inline `WKWebView` player on youtube-nocookie with a proper origin/referrer,
  embed errors 101/150/152/153 fall back to "Abrir en YouTube"; double-click plays), image (asset store,
  aspect ratio kept, downsampled off the main thread, "Mostrar en Finder").
- Paste & drop: ⌘V (URL → link/video, image data → image, files, deep links → ref card, text → note),
  ⌥⌘V one note per line, drop of files/images/URLs/`.lienzo` at the drop point (several → a grid of
  non-overlapping cards via `.near`), sidebar board drag → ref card, drop highlight. Each gesture is one
  batch ("Pegar 3 notas", "Soltar 5 imágenes"). `.lienzo` files opened from Finder (exported UTI
  `dev.lienzo.board`, MIME `application/vnd.lienzo+json`, same as iPad and Android) or via ⇧⌘O are imported as new root boards with a ref card on the current board.
- Wiki links: `[[…]]` clickable (board → navigate, item → center + flash), `[[` autocomplete popover with
  board paths, ranking (accent/case-insensitive), "Crear sub-tablero «…»" (creates the child board next to
  the note), duplicate titles inserted by path.
- Panels: inspector with "Este tablero" (path, id + copy, Hijos, Enlazado desde with snippets, Enlaza a)
  and "Actividad" (batches with intent, actor, relative time, expandable change lines, "Deshacer lote",
  Aceptar/Descartar for pending, board permission picker, board/library scope). Sidebar "Mapa de
  tableros" graph (hierarchy + dashed ref/wiki edges, click to open). Minimap (toggle in Ver) and zoom
  control.
- AI native: purple outline + "Claude · hace N s" (10 s), toast after agent batches (merged per agent within
  15 s; "Ver cambios" selects + frames + opens Actividad; "Deshacer todo"; Aceptar/Descartar when pending),
  "Claude conectado" pill in the toolbar (60 s).
- Search ⌘F (FTS across boards, scope, snippets, jump + flash), quick palette ⌘K (boards, commands,
  "Nueva nota «…»", "Nuevo sub-tablero «…»", "Añadir enlace «…»", "Buscar «…»"), go to board ⌘O; export
  menu (Archivo ▸ Exportar tablero and sidebar context menu: Markdown, JSON, .lienzo, optionally with
  sub-boards); import `.lienzo`.
- Dark mode via semantic colors (verified with light/dark offscreen renders). Culling unchanged; the
  minimap draws all cards with one `Canvas`; images decode off the main thread in size buckets.

### Left / known limitations
- XCUITest e2e suite: `App/LienzoUITests` (acceptance criteria 1–4, 6, 8–10, 12; `make e2e-ui`). It
  compiles `Support/AccessibilityID.swift` too, links LienzoCore, and shares temporary libraries with the
  app under `/private/tmp` (runner entitlement). Finder drops are exercised through ⌘V with file URLs on
  the pasteboard (same `AppModel.insert` pipeline); see `PasteAndDropUITests`. All 12 tests pass
  (`e2e-artifacts/LienzoUITests-20261206-203117.xcresult`; CA1: the app shows the agent's note 23 ms / 10 ms
  after the commit, seen by the runner 87 ms / 78 ms after `lienzo add note` returned). Agent writes go through the real CLI
  (`AgentSimulator`; it fails with a hint when the CLI is missing; `LIENZO_E2E_AGENT=core` deliberately uses
  the core in-process). macOS 26 accessibility quirks the helpers in `LienzoUITestCase` work around: a
  container's `accessibilityValue` is not exposed (`assertCardShowsKind` checks what the card draws), a
  `Text` with an accessibility label exposes its text as the value (`axText`), and the canvas element
  extends under the floating sidebar / toolbar (`visibleCanvasFrame`).
  CA1 timing: `waitForExistence(timeout:)` cannot prove "< 1 s" (XCUITest first checks it about 1.0 s after
  the wait starts and once more after the timeout). `AgentLiveReloadUITests.assertAppearsWithinBudget`
  asserts two latencies under 1 s: the app's own (`card.<id>.agentShownAt` minus the batch `createdAt`) and
  the observed one (`card.exists` polled every 20 ms on a monotonic clock from the moment the CLI returned).
  Drops: the drop entry point (`handleDrop(providers:at:)` with Finder's `public.file-url` providers) is
  covered by `LienzoTests/ReviewRound2Tests` (5 images, `.lienzo` file).
  `SharedLibrary.remove()` closes the runner's `LienzoStore` before deleting the library, so SQLite no
  longer logs "vnode unlinked while in use" on teardown.
  System notification banners (Calendar, Messages, a finished download…) appear over the top-right corner
  of the screen, where the toolbar and the inspector of a full-width window are, and swallow clicks there
  for a few seconds. UI tests therefore open Actividad with ⌥⌘2 (`LienzoUITestCase.openActivityPanel`) and
  click inspector buttons through `clickWhenHittable`, which waits until the element is hittable (the
  banner gone). With these, the whole suite (13 tests, CA4 included) passed in one run:
  `e2e-artifacts/LienzoUITests-20261207-005749.xcresult`. For long unattended runs, turn on Do Not Disturb (Focus) to keep banners away.
  XCUITest needs macOS Automation Mode. On a Mac where it "requires user authentication"
  (`automationmodetool` prints it) macOS shows an administrator password prompt when the runner starts;
  if nobody answers within 60 s the run fails with "Timed out while enabling automation mode" before any
  test runs (`make e2e-ui` prints a notice). Unattended runs need a one-time
  `sudo automationmodetool enable-automationmode-without-authentication`.
- **CA6 rendering (within the latency budget on the Mac in Release: latest p95 28.1 ms ≤ 33 ms; not 60 fps).** The
  budget is the p95 of the pan / zoom step latency (`RenderLatencyProbe`: main-thread time from the event to
  the Core Animation commit of the frame that shows it) ≤ 33 ms, i.e. at most **two frames at 60 Hz**. It is a
  latency budget, not a frame rate: a sample is not a frame interval, so 1000 / ms is not fps (a 7 ms step does
  not mean 140 fps on a 60 Hz display), and perf-ui no longer prints fps. What maps to frames is the share of
  steps longer than one 60 Hz frame (16.7 ms), which miss at least one frame: perf-ui now reports it
  (`pan_zoom_over_frame_pct`). Measured: `make perf-ui` (Release build, M-series Mac
  shared with other builds and an Android emulator, `e2e-artifacts/LienzoPerfUITests-20261207-063422.xcresult`):
  launch until idle 2.3 s, first render 4.0 s, 53 pan / zoom steps, median 8.5 ms, p95 23.6 ms, worst 27.7 ms:
  within the 33 ms budget, but at least 5 % of the steps take longer than 16.7 ms, so pan / zoom does NOT
  hold 60 fps at p95 (SPEC CA6 makes the frame rate informational); a second run (`…-20261207-065726.xcresult`): 63
  steps, median 6.8 ms, p95 15.1 ms, worst 26.5 ms. With the share of slow steps reported
  (`…-20261207-084103.xcresult`, run with test timeouts on): 55 steps, median 7.0 ms, p95 23.9 ms, worst
  28.6 ms, **10 steps (18 %) over one 60 Hz frame**: within the 33 ms budget, about one step in five drops a
  frame. Latest (`…-20261207-091602.xcresult`, 2026-12-07 09:16): launch until idle 2.2 s, first render 3.8 s,
  55 steps, median 7.8 ms, p95 28.1 ms, worst 32.4 ms, 8 steps (15 %) over one 60 Hz frame: still within the
  budget, with less margin than the earlier runs (the Mac was busier). `docs/perf-baseline.txt` keeps the
  063422 run (launch, first render, median, p95) plus `pan_zoom_over_frame_pct=18.2` from the 084103 run; each
  line names its run. The blocking guard in `make e2e-ui` (Debug) measured median
  8.4 ms, p95 17.7 ms over 46 steps (063551); later runs 19.9, 27.7, 25.1, 25.7 (091006) and 27.4 ms (111630). Its bound is
  p95 < 45 ms (was 60 ms), about 1.6 × the worst of those: it catches a return to per-step re-rendering, not a
  breach of the 33 ms budget. **No blocking suite checks the CA6 budget**: a p95 between 33 and 45 ms passes
  `make e2e-ui` and `make e2e`; only `make perf-ui`, run by hand, reports it (REGRESSION lines vs
  docs/perf-baseline.txt; it never fails). The previous round measured median 59 ms, p95 116 ms (Debug). What
  changed (profiled with `PerfAutopilot` + Time Profiler; each step cost grew with the number of cards on
  screen):
  - **The Mac hosts the cards in AppKit** (`WorldHostView` / `WorldContainerView`, App/Lienzo/Canvas): the
    background hit area, cards and connection labels (`WorldContent`, world coordinates) live in their own
    `NSHostingView`, inside a container whose `bounds` carry the viewport. A pan only changes those bounds,
    and Core Animation moves the rendered layers: no SwiftUI work. With a SwiftUI `scaleEffect` / `offset` on
    the cards' container, SwiftUI revisited every rendered card on every step (geometry, hit-testing,
    `placeSubviews`), even inside a `geometryGroup`. The hosting view has no safe area (`safeAreaRegions = []`;
    otherwise each zoom step re-laid out every card) and claims every point it covers, so SwiftUI decides
    between a card and the background. Gesture locations come in the hosted space and go through the
    `canvasPoint` environment value (`CanvasPointConverter`) back to canvas points.
  - **Raster scale.** SwiftUI draws the hosted content at a raster scale (`HostOrigin.scale`), and the
    container's bounds add the ratio between the zoom and it: zoom steps cost no SwiftUI work; 0.3 s after
    the zoom stops the raster scale is set to the zoom (one SwiftUI pass), so text is sharp again and the
    accessibility frames SwiftUI reports, which ignore an AppKit bounds scale, are exact (XCUITest waits for
    them: `CanvasGesturesUITests`).
  - **What is rendered changes rarely** (`CanvasModel.cardRender`, `CardRenderState`): the cull rectangle has
    a 480-pt margin and is only replaced when the visible area (plus a 32-pt guard band) leaves it, or, once
    the viewport has been still for 0.25 s, to re-center it or shrink it after zooming in. Most steps of the
    CA6 sequence render exactly the same cards.
  - **One hover tracker** instead of an `onHover` per card: SwiftUI re-hit-tested every hover region on every
    step. The card under the pointer (`CanvasModel.hoveredCardId`, whose connect dot shows) comes from an
    AppKit tracking area and the model's geometry (`AppModel.canvasHovered`), and is recomputed after each
    viewport change; on the iPad from one `onContinuousHover` on the canvas content.
  - Cards are grouped into tiles (`CardTile`: 512-pt grid, overlapping cards and columns with their cards in
    the same tile, so tiles draw in any order and keep the z-order) laid out by `WorldLayout`; card chrome that
    keeps a constant on-screen size reads the zoom alone (`ZoomReader`), media cards only its power-of-two
    bucket (`CardScale.media`); the minimap's blocks are an `Equatable` layer redrawn only when the layout
    changes; `Theme` colors are cached.
  The iPad keeps the SwiftUI transform (`CanvasContentLayers`); CA6 is a macOS criterion.
  Remaining cost: the steps where the rendered rectangle is replaced (cards enter) and zoom-in steps (Core
  Animation re-rasterizes the layers at the larger scale) are the slow ones, 20-45 ms in the denser
  `PerfAutopilot` sequence.
- Pending agent batches are pinned at the top of Actividad ("N lotes esperan tu confirmación", library-wide,
  up to 500) above the recent batches, and counted on the toolbar button (`ActivityToolbarLabel`, macOS and
  iPad), so a pending batch stays reachable after the 30 s toast and after 50+ newer batches
  (`ActivityDescriber.panelActivities`, `LibraryModel.pendingBatchCount`).
- `make e2e-ui` clears `e2e-artifacts/ui` first, and `LienzoUITestCase` captures failure artifacts (screenshot,
  library copy) also for tests that failed by an unexpected exception, so the folder only describes the
  latest run's failures.
- "Deshacer todo" over several merged agent batches discards the pending ones and undoes the applied
  ones newest first in ONE user batch (a single ⌘Z restores them all); entities touched by a later batch
  (another agent or the user) are skipped by the core's conflict rule and reported in a toast. Changes of
  later batches that were undone first do not count (the core compares the current row with the state the
  batch left), so batch 1 creating a card and batch 2 editing it are both undone; the same holds for ⌘Z ⌘Z
  on one card and for "Deshacer lote" newest-then-older (`LienzoTests/ReviewRound2Tests`). Undo
  reports `cascaded` connections removed together with an undone card.
- The inline player needs network access to YouTube; offline it shows the fallback with
  "Abrir en YouTube".
