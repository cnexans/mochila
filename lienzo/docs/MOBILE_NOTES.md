# Lienzo mobile — implementation notes

Companion to `docs/SPEC-MOBILE.md` (source of truth for stage 1 on iPad and Android), `docs/CORE_API.md`
(the LienzoCore contract that both platforms implement) and `conformance/README.md` (the shared corpus).

## iPad

### Build and test

```sh
make ipad        # xcodegen + build LienzoPad (+ the Share Extension) for the iPad simulator
make e2e-ipad    # logic tests, CA16 round trip with the Mac CLI, XCUITests (simulator, GUI lock)
make ipad-device IPAD_TEAM=<team id>   # your own iPad only, by hand (see "Installing on your iPad")
```

- Simulator only ("iPad Pro 11-inch (M5)", override with `IPAD_SIM=...`), derived data in
  `App/.build-pad`. Builds are signed "Sign to Run Locally" (no team). Nothing is installed on devices.
- Every test library is a fresh directory under `/private/tmp` (the simulator's processes share the
  Mac's file system), passed as `LIENZO_HOME`; tests set `LIENZO_NO_NETWORK=1` / `LIENZO_NO_OPEN=1`.
- `make e2e-ipad` takes `/private/tmp/lienzo-ui.lock` around the UI tests (they run inside the
  simulator and do not move the Mac's mouse, but share the lock with the other UI suites).

### Installing on your iPad

The project has no team (manual signing, simulator only). To put stage 1 on your own iPad (never done
by automation), either from Xcode or with make. Both use automatic signing with your team, which
registers `dev.lienzo.LienzoPad`, `dev.lienzo.LienzoPad.share`, the app group `group.dev.lienzo` and
the iPad. Device builds use the "Apple Development" identity
(`CODE_SIGN_IDENTITY[sdk=iphoneos*]` in `project.yml`; simulator and macOS builds keep "-").

From Xcode:

1. Xcode → Settings → Accounts: add your Apple ID (a free account gives a "Personal Team").
2. `make project`, then open `App/Lienzo.xcodeproj` and pick the `LienzoPad` scheme.
3. For **both** targets `LienzoPad` and `LienzoShare` (Signing & Capabilities): tick "Automatically
   manage signing" and choose your team. The extension needs it too, or the app does not install.
4. Connect the iPad by cable, trust the Mac, pick it as the run destination, turn on Developer Mode when
   iPadOS asks (Settings → Privacy & Security → Developer Mode, then restart), and Run (⌘R).
5. Free team only: the first launch is refused until the profile is trusted (Settings → General → VPN
   & Device Management → your Apple ID → Trust).

`App/Lienzo.xcodeproj` is generated: `make project` and every target that depends on it (`app`,
`app-test`, `ipad`, `e2e-ipad`, `install`…) regenerate it and drop the team chosen in Xcode; choose it
again before the next device run.

With make (does not depend on the Xcode project's state):

1. Note your team id (10 characters): the Membership page of a paid account; for a Personal Team, the
   Organizational Unit of the "Apple Development" certificate in Keychain Access.
2. `make ipad-device IPAD_TEAM=<team id>` builds LienzoPad and the Share Extension for devices
   (`DEVELOPMENT_TEAM`, `CODE_SIGN_STYLE=Automatic`, `-allowProvisioningUpdates`). Output:
   `App/.build-pad/Build/Products/Debug-iphoneos/LienzoPad.app`.
3. Install it from Xcode (Window → Devices and Simulators → +) or with
   `xcrun devicectl device install app --device <iPad name or id> App/.build-pad/Build/Products/Debug-iphoneos/LienzoPad.app`.

With a free (personal) team the provisioning profile lasts 7 days: after that the app no longer opens
until it is signed and installed again (Run from Xcode, or `make ipad-device` + install). Reinstalling
over the existing app keeps its library (same bundle id, same app group); deleting the app deletes it,
so export a `.lienzo` of important boards first. Free teams can also have only a few sideloaded apps
installed per device and register a limited number of app ids per week. If an identifier is already
taken by another team, change the bundle ids in `App/project.yml` and the app group in both
`.entitlements` files and `PadLibrary.appGroup`.

### Targets (`App/project.yml`)

| Target | What |
| --- | --- |
| `LienzoPad` | iPadOS 17+ app, `dev.lienzo.LienzoPad`, sources `App/LienzoPad` + `App/Shared`, LienzoCore unchanged. Exports UTI `dev.lienzo.board` (`.lienzo`, MIME `application/vnd.lienzo+json`, same as macOS/Android) and opens it (document type, `LSSupportsOpeningDocumentsInPlace` NO: files are copied and imported). `lienzo://` URL scheme. Entitlement: app group `group.dev.lienzo`. |
| `LienzoShare` | "Guardar en Lienzo" Share Extension (`dev.lienzo.LienzoPad.share`): web URLs (≤10), a web page, images (≤20), text. Sources `App/LienzoShare` + `PadLibrary.swift` + `ShareImporter.swift` + `LinkPreviewQueue.swift`. Same app group. |
| `LienzoPadTests` | logic tests without a test host (like `LienzoTests`): `App/LienzoPadTests` + the iPad and shared sources except `App/LienzoPadApp.swift`. |
| `LienzoPadUITests` | XCUITests; links LienzoCore to seed/verify libraries and to play the Share Extension (`ShareImporter`). |

### Structure

```
App/Shared        model, canvas layers, cards, panels (shared with macOS; see APP_NOTES "Architecture")
App/LienzoPad
  App/            LienzoPadApp (@main, PadBootstrap: opens the store, routes lienzo:// and .lienzo files),
                  PadCommands (hardware keyboard shortcuts = macOS menu commands)
  Platform/       AppModel+Pad: the platform hooks (pickers, share sheet, Quick Look, paste from
                  UIPasteboard, touch modes, keyboard ⎋ / ⌘↩, first-responder lookup)
  Model/          PadState (pickers, touch mode, share/export/Quick Look requests, held modifiers)
  Canvas/         PadCanvasView, CanvasInputView (UIKit gestures + keys), NoteTextEditor (UITextView),
                  YouTubePlayerWebView (WKWebView, youtube-nocookie, inline playback)
  Window/         PadContentView (NavigationSplitView, sheets, alerts), PadToolbar + breadcrumb, PadSidebarView
  Share/          ShareImporter (Share Extension logic, also used by tests)
  Support/        PadLibrary (library location, app group), PadAccessibilityID
App/LienzoShare   ShareViewController + ShareView (board picker, search / create board, Guardar)
```

### Library location

`PadLibrary.appLocation()`: `LIENZO_HOME` (environment), else the `-LIENZO_HOME <dir>` launch argument,
else `Library/Application Support/Lienzo` in the app group container (the app's own Application Support
if the group is unavailable). The app records the path it opened in the group defaults
(`libraryPath`); the Share Extension opens that library (`PadLibrary.extensionLocation()`), so in tests
the extension writes into the test library. The extension preselects the board it saved to last
(`lastShareBoard`), else the board open in the app (`lastBoard`, written to the group defaults on every
navigation through `AppModel.onRememberCurrentBoard`), else the first board
(`PadLibrary.preferredShareBoard`).
Device sync (0.2.0, docs/2026/12-15-sincronizacion-local) lives in the app, not the extension: «Mis dispositivos» in
`PadSidebarView` (with the synchronized «Papelera» placeholder), the shared MochilaSyncUI screens in `PadBoardDetailView`
(`AppModel.syncDestination`), the facade in `App/Shared/Sync/SyncAppHost.swift`: the real `SyncController`
(MochilaSyncNet) over the library, off until consent, active only while `scenePhase == .active`, with the P-256 identity
in the Keychain; `MOCHILA_SYNC_FAKE=<scenario>` swaps in FakeSyncService for UI tests, `LIENZO_NO_NETWORK=1` forces sync
off unless `MOCHILA_SYNC_E2E=1`, and Debug-only e2e hooks (`SyncE2EHooks.swift`, compiled out of Release by
`SyncReleaseGuard.swift`) fix the listener port, the QR endpoint and the free space for the simulator harness. Applying
received boards defers while the open board has unsaved interaction state (`SyncAppHost.probe`). The sidebar footer
names the sync state; `.lienzo` files still work.

### Input model

- **Touch.** One finger on a card: tap selects, double tap edits / opens (board, ref, link, video),
  drag moves (columns accept drops), long press opens the card's context menu (the macOS menu, plus
  "Eliminar"). On empty canvas: tap clears the selection, double tap creates a note there, one-finger
  drag pans, long press offers "Nueva nota aquí / Pegar aquí / Seleccionar todo". Pinch zooms around the
  fingers, two fingers pan; from the second finger (`CanvasTouchTracker`) until every finger is lifted,
  cards and arrows ignore their own drags, also those that begin after the pinch did (`CanvasModel.isMultiTouch`);
  a drag under way with the first finger is cancelled
  (`cancelSingleTouchGestures`).
- **Apple Pencil** acts like a finger (SPEC-MOBILE): taps, double taps, drags and long presses do the
  same as above, on cards and on empty canvas (a Pencil drag on empty canvas pans). There is no free
  drawing in stage 1. To select several cards with the Pencil, use "Seleccionar varias".
- **Trackpad / mouse** (`CanvasInputView.backgroundDrag(for:)`): an indirect-pointer drag on empty
  canvas draws a selection marquee, like a mouse drag on macOS; two-finger scroll pans (⌘ + scroll
  zooms); pointer hover works through SwiftUI.
- **Touch modes** (`PadState.TouchMode`, `AppModel.cardTapInterceptor`): "Conectar" connects the
  selection when two or more cards are selected, otherwise taps the source then the target;
  "Seleccionar varias" toggles cards with taps. A banner shows the hint and "Listo"; ⎋ leaves the mode.
- **Hardware keyboard.** `PadCommands` mirrors the macOS menu shortcuts (⌘N, ⌥⌘N, ⇧⌘N, ⇧⌘L,
  ⇧⌘I, ⇧⌘O, ⌘Z / ⇧⌘Z, ⌥⌘V, ⌘D, ⇧⌘K, ⌘F, ⌘K, ⌘O, ⌘[ ⌘] ⌘↑, ⌘+ ⌘− ⌘0 ⇧⌘0, ⌥⌘1 ⌥⌘2) plus
  ⌘↩ "Terminar edición" and ⎋ "Cancelar" (closes `[[` suggestions, then the editor, then the touch mode,
  then the selection). iPadOS builds the menu once, so items are never `.disabled`: each action checks
  its own preconditions. The canvas key view handles ↩ (edit), ⌫ / ⌦ (delete), arrows (nudge, ⇧ = 10)
  as key commands with priority over focus navigation, ⌘A, ⌘V (`paste:`), and gives the system
  Undo (⌘Z, three-finger swipe) an `UndoManager` backed by the library's undo history.
  Zoom keys: the "Acercar" / "Alejar" menu items alone never received ⌘+ / ⌘− / ⌘= (iPadOS keeps
  ⌘+ / ⌘− for its Bigger / Smaller text commands, and a menu shortcut matches one character on one
  layout), so the canvas key view and the note editor also take ⌘+, ⌘= (with or without ⇧) and ⌘−
  as key commands with priority (`CanvasInputView.zoomKeyCommands`), answer `increaseSize:` /
  `decreaseSize:`, and zoom in `pressesBegan` on ⌘ with a "+", "=" or "-" character or, by
  position, the two keys right of 0 on a US keyboard and the keypad's + / −
  (`CanvasInputView.zoomDirection(for:)`; on the Spanish layout those keys type ¡ and ', and
  XCUITest always sends US key codes). Like on the Mac, ⌘+ / ⌘− / ⌘0 zoom around the trackpad or
  mouse pointer when it is over the canvas (a hover recognizer tracks it,
  `AppModel.canvasPointerLocation`), else around the center of the view.
- **On-screen keyboard.** The canvas ignores the keyboard safe area (cards do not jump); the edited
  card is panned above the keyboard and the `[[` suggestions open above the caret when there is no room
  below (`CanvasModel.occludedBottom`). Autocorrection is off while typing a `[[` link.

### Panels, paste, drop, files

- Toolbar: back / forward / parent, breadcrumb (≤ 2 ancestors + menu), Nota, Enlace, Foto (Photos
  picker, several images in one batch), Conectar, Actividad, Más (video, column, sub-board, images from
  Files, Seleccionar varias, Buscar, Ir a tablero, Este tablero, Importar .lienzo, Exportar). The
  inspector ("Este tablero" / "Actividad") and the command palette are the shared views. Actividad shows
  the pending-batch badge and count (`ActivityToolbarLabel`, shared with the Mac) and pins pending batches at
  the top of the panel.
- Sidebar: folders and the board tree (docs/SPEC.md «Folders»; shared with the Mac: `AppModel+Folders`, `MoveToSheet`):
  «Nueva carpeta» in the sidebar toolbar (then the rename alert), long press on a folder for Nuevo tablero, Nueva
  carpeta, Renombrar, Mover a… and Eliminar carpeta…, long press on a board for «Mover a…» (sheet, medium detent), and
  drag and drop of boards and folders onto a folder, a board or the «Tableros» header. "Mapa de tableros", «Mis dispositivos» and a footer that names the sync state (stage 1 said
  "Sin sync hasta la etapa 2"; 0.2.0 replaced it, see «Device sync» above).
- Paste (⌘V, "Pegar aquí") reads `UIPasteboard` with the macOS rules (image unless there is real text,
  text / URLs / deep links, files). Drag & drop from Files, Photos and Safari (Split View, Slide Over)
  lands at the drop point; `.lienzo` files dropped or opened are imported.
- Files opened from other apps (Files "Abrir en Lienzo", AirDrop, share sheet) arrive in
  `Documents/Inbox` (`LSSupportsOpeningDocumentsInPlace` NO), which iPadOS never purges:
  `openIncomingFile` imports a temporary copy, then deletes the copy and the Inbox file (also when the
  file is invalid). Files picked in Files are copied to `tmp/picked` and deleted after the import;
  `.lienzo` files dropped on the canvas are copied to `tmp/drops/<uuid>/` while they are read and
  deleted after the insert (`AppModel.insertDropped`, `PasteboardReader.removeDropCopy`), also when the
  archive is invalid. At launch the app clears `tmp/picked`, `tmp/drops`, `tmp/exports` and
  `tmp/preview`, and deletes files left in `Documents/Inbox` by earlier runs
  (`removeStaleInboxFiles`: entries whose inode changed more than 10 minutes ago, so a file the
  system has just put there for this launch is still opened).
- "Más → Importar archivo .lienzo…" accepts `.lienzo` and `.json` exports; every picked file is decoded
  as an archive (with a board open: imported with a reference card near the center), never inserted
  as a note linking to the file.
- New cards without a point (Nota, ⌘N, Columna, Tablero, Foto, paste, images from Files, the import's
  reference card) go to free space near the center of the view, never on top of a card there
  (`AppModel.creationOrigin`, APP_NOTES "Conventions"); double tap and "Nueva nota aquí" use the point.
- Export: the board's ⋯ menu or "Más → Exportar" (asks whether to include sub-boards) writes a temporary
  file named after the board and opens the share sheet (AirDrop, Guardar en Archivos, Mail…). Titles have
  no length limit but file names do (255 bytes): `AppModel.exportFileName` cuts the name to 200 bytes
  (counted decomposed, on a character boundary) and ends it with "…". Images open in Quick Look.
- **Agent authorship on mobile.** Agents reach the iPad only through `.lienzo` files. The core stamps
  imported entities with the importing actor, so the app reads the archive's `updatedBy`
  (`ImportProvenance`, shared): cards an agent last changed get the purple highlight and the
  "Claude · importado (.lienzo)" badge for 10 s, the agent toast appears ("Deshacer todo" undoes the
  import batch), and Actividad marks the import batch "importado de Claude" (batch → agent map in
  `UserDefaults`, per library). The macOS app shows the same for imported archives.
- **Authorship survives the way back** (CA16 "and back"). `ImportProvenance.Ledger` records, per
  library, who wrote each imported board, card and connection and its version right after the import
  (`app-provenance.json` next to `lienzo.sqlite`; the shared schema is untouched). Exports
  (`.lienzo` / `.json`: the share sheet, and Exportar on macOS) set `updatedBy` back to the agent for
  entities whose version is unchanged; an entity edited, moved or deleted on the iPad becomes the
  user's. So the agent's cards of a Mac archive are still the agent's when the iPad's export reaches the
  Mac, as on Android (`Provenance.kt`). Marks that no longer hold are pruned at each import.
- **Share Extension errors.** A file shared as an image whose bytes are not an image Lienzo shows
  (Photoshop, camera RAW, ICO, EXR: their types conform to `public.image`) is listed as
  "No es una imagen: no se guardará" (`SharedContent.unsupported`) and the rest is saved without it; its
  provider's URL or text is used instead when it has one. Images are validated before any asset is
  stored (`importAsset(requireImage: true)`, no orphan assets). Failures are Spanish
  (`UserFacingError`, compiled into the extension): "No se pudo guardar en Lienzo: El tablero ya no
  existe". After a failed Guardar the sheet returns to `.ready` with the board list reloaded, so the
  person can pick another board or press Guardar again.
- **Share Extension link previews (CA19).** Guardar writes the cards at once (`ShareImporter.write`: links
  and videos as placeholders; a title Safari shared is kept as the card title, without YouTube's
  " - YouTube"), then the sheet shows "Guardado. Obteniendo la vista previa…" while
  `ShareImporter.fillPreviews` writes the previews into the share batch (one "Deshacer lote" / ⌘Z for
  cards and previews), for at most `ShareModel.previewBudget` (8 s); then it closes. The cards are put in
  `LinkPreviewQueue` (app group defaults) before the fill and taken out after it, so whatever the extension
  could not finish is completed by the app at its next start or return to the foreground
  (`AppModel.resumePendingLinkPreviews`, still in the share batch; APP_NOTES "Link previews"). In the app,
  paste, drop and "Enlace" / "Video" work as on the Mac: the card appears at once with
  "Obteniendo vista previa…" and fills itself; "Actualizar vista previa" is in the card's long-press menu
  (with the Mac's messages, including "No se pudo descargar la imagen; se mantiene la anterior" when the page's
  image could not be fetched again). A card's remote `imageURL` (no stored copy) is drawn through the shared
  `ImagePipeline`, which never fetches a private network address, caps it at 5 MB and uses the previewer's
  timeouts (APP_NOTES "Remote card images"); pasted image URLs download side by side within ONE 20 s budget
  for the whole paste, an unreachable image host is asked once (not again by the other URLs nor by the link
  cards' previews), and an image URL on the user's own network by name (intranet, Tailscale) becomes an image
  card (APP_NOTES "Several image URLs"). Behind a system proxy (ClashX, Surge, Proxyman, a corporate proxy) the
  private-address checks of `URLSessionTransport` no longer refuse every public preview: the proxy resolves the
  origin, as on Android (docs/CORE_API.md "Transports").
- **Share Extension memory.** Extensions are killed at about 120 MB on device, and up to 20 images can
  be shared at once. `ShareImporter.loadImageData` spools each image's file representation to the
  extension's `tmp/shared-images` and memory-maps it (clean pages, not the extension's dirty memory);
  the previews are 132 px ImageIO thumbnails built once in `ShareModel.load` (never `UIImage(data:)`
  in the view). The spool is deleted on Guardar / Cancelar.

### Tests

| Suite | Covers |
| --- | --- |
| `PadLibraryTests` | library location (env, launch argument, app group default), extension location, the extension's preselected board (last share, else the board open in the app) |
| `ShareImporterTests` | CA14 handler: Safari page → titled link, image over URL, YouTube text → video, text → note, one user batch on the chosen board, no overlaps, missing board; image files spooled and memory-mapped, 132 px thumbnails; a non-image "image" (PSD) shared with a URL is skipped and the link saved, non-image bytes store nothing; the sheet (`ShareModel`, compiled into the tests) lists unsupported files and recovers from a failed Guardar (Spanish error, back to ready, retry on another board); CA19: a shared link and video are written at once and their previews (recorded pages) join the share batch, the queue is emptied; the sheet closes after its preview budget when the page never answers and the app completes the preview in the share batch |
| `LinkPreviewCA19Tests` | the CA19 logic tests of the Mac (`App/LienzoTests/LinkPreviewCA19Tests.swift`, compiled into this bundle too): every recorded case of `conformance/http/` through the shared `AppModel`, placeholder at once, one undo step, refresh, `.lienzo` offline round trip, pending queue |
| `PadInteractionTests` | touch modes (connect, multi-select), two-finger cancel, paste from a named `UIPasteboard`, export to the share sheet (also of a board whose title is longer than a file name allows), import with agent provenance, exports restore agent authorship (Mac → iPad → Mac) until a card changes, imported badge text, opened files deleted from `Documents/Inbox`, dropped `.lienzo` imported and its `tmp/drops` copy deleted (valid or not), launch sweep of `tmp/drops` and stale Inbox files; a `.json` export picked with a board open is imported with a ref card (invalid file: Spanish error by name); new cards (⌘N, palette, column, sub-board, paste, images) never overlap a card at the center (`freeOrigin`) |
| `PadPencilTests` | CA13 with Apple Pencil (XCUITest cannot synthesize Pencil touches): `.pencil` touches through `CanvasInputView` (drag on empty canvas pans, tap deselects, double tap creates a note), a trackpad drag still draws a marquee, Pencil tap / drag / Conectar / double tap on cards |
| `PadFolderTests` | folders on iPad through the shared model: «Nueva carpeta», «Mover a…» rows (itself and its parent disabled), a move into a folder, drops of a board deep link and a folder token, the cycle message, delete with its summary and undo |
| `PadKeyboardTests` | ↩ / ⌘↩ / ⎋ chain, nudge undo (keys XCUITest cannot send, see below); ⌘+ / ⌘= / ⌘− key commands with priority on the canvas and the note editor, `increaseSize:` / `decreaseSize:`, zoom around the trackpad pointer |
| `CA16ArchiveTests` | CA16 both directions with the Mac CLI (`ArchiveCanonical`: id-independent comparison of boards, cards, contents, columns, connections, image bytes and agent authorship: `mac.lienzo` and the iPad's `pad.lienzo` both say the agent wrote "Resumen del agente"; the CLI's re-import stamps its own actor, so `pad-cli.lienzo` is compared without authorship) |
| `CanvasTouchKeyboardUITests` | CA13 with touch: double tap creates, drag moves, Conectar + two taps, double tap edits, long press → Eliminar, pinch zoom (launched with `launchWithHardwareKeyboard()`: the text is typed on the synthesized hardware keyboard, never mixed with the on-screen one in one run); `[[` autocomplete → link tap navigates, ref card opens, back / parent (pure touch, `typeText`; the note is seeded ending in "ver [[" and only "Deta" is typed, because the simulator often shows no on-screen keyboard and `typeText` then sends US key codes that its Spanish layout maps: `[` is a dead accent key there, which is what turned " ver [[Deta" into "Notasver [ Deta" (the editor has smart insert / delete off, so it was never smart spacing); the note must then read exactly "Notas ver [[Detalle técnico]]") (the Pencil half of CA13 is `PadPencilTests`) |
| `HardwareKeyboardUITests` | CA13 with a hardware keyboard, one short test (about 15 s, 1-minute allowance) per behavior, each on its own board: ⌘N creates exactly one note with its editor open; typing (⇧ for capitals) edits a note and is saved when the editor closes; ⇧→ nudges the selection 10 pt per press and ⌘Z undoes the last press; ⌘A selects every card and ⇧⌘K connects them; ⌘= / ⌘− zoom one step per press and ⌘0 returns to 100 % from 156 % and from 80 % (every key is pressed where it must change the zoom) |
| `AppIdleUITests` | the app goes idle: on the canvas at rest, and again once an agent's highlight (outline, badge, toolbar pill) and toast have ended (timed from the app's own `agentToast.dismissed` / `agentHighlight.ended` probe events; the app must settle within 8 s, see "Idle after an agent batch"), the `IdleProbe` sees no animation of the app's own and at most 10 main run loop wake-ups per second for 5 s (measured 1-7; a per-frame redraw such as a leftover spinner makes about 80 and fails it); a failure attaches the probe file |
| `ShareExtensionUITests` | CA14 (plus the sidebar's local-library footer): the runner acts as the extension (`ShareImporter` with the `NSExtensionItem`s Safari / Photos send) while the app is open → cards appear, "Deshacer lote" undoes a share; and the real Safari → share sheet → "Lienzo" → board → Guardar flow, the only test of the extension itself. Safari loads a page the runner serves on 127.0.0.1 (`LocalPageServer`, no internet). If Safari, the sheet or the extension cannot be reached the test fails with the reason; `LIENZO_ALLOW_SHARE_SKIP=1` (make variable, `TEST_RUNNER_` prefix for xcodebuild) turns that into a skip. `make e2e-ipad` also fails when any UI test is skipped, unless that variable is set. |
| `LinkPreviewUITests` | CA19: "Enlace" with a GitHub URL served by `LIENZO_HTTP_FIXTURES` (`conformance/http/github`, read from the repository through the shared file system) → the card shows the preview image (`card.<id>.preview`) and the page title; the board's `.lienzo` opened (as from Files) in a second, offline library shows the same stored image. With `conformance/http/crafted`: a PDF served as a download shows its rendered first page and the document title, and a page whose only image is an SVG shows its site icon (`card.<id>.siteIcon`) and no preview image (the Mac suite has the same test) |
| `FolderUITests` | folders: a board moved into a folder with long press → «Mover a…» → the folder (its board card leaves the parent), and «Nueva carpeta» with its rename alert |
| `ArchiveExchangeUITests` | CA16 in the UI: the Mac `mac.lienzo` opened like from Files (`XCUIDevice.system.open`) imports with a ref card, image drawn, agent toast, the agent's card has the purple highlight's "Claude · importado (.lienzo)" badge and the person's cards have none; export asks about sub-boards and opens the share sheet |

XCUITest notes (iOS 26 simulator): each UI test has an execution time allowance of 2 minutes, 1 minute
for the keyboard tests (`PadUITestCase.executionAllowance` / `keyboardExecutionAllowance`; `make e2e-ipad`
turns test timeouts on), so a test whose app stops reporting idle fails in a minute or two instead of
running for an hour. The whole `LienzoPadUITests` suite (13 tests: CA13, CA14, CA16, CA19 `LinkPreviewUITests`
including the PDF / site icon test, and `AppIdleUITests`) takes about 5 minutes of UI tests (about 6.5 with the build and
the logic tests): the latest runs took 297.6 s of UI tests (382 s for the whole `make e2e-ipad`), and
`e2e-artifacts/LienzoPadUITests-20261207-065916` / `-070925` 327 s and 331 s; the touch canvas test alone takes 56-58 s
(the "under 45 s" in `PadUITestCase` and the "about 4.5 minutes" in `mk/ipad.mk` predate CA19 and the slower
touch test; these figures are the current ones). Earlier, the review run of round 5 passed 12/12 in
267 s of UI tests; before CA19 was added, three consecutive `make e2e-ipad` runs passed 11/11 in 247, 244 and
248 s (4.6-4.8 min for the whole target; `e2e-artifacts/LienzoPadUITests-20261207-024203…025123.xcresult`),
each keyboard test 12-21 s.

Why the keyboard test used to take an hour. Before every action XCUITest waits until the app is idle (its
main run loop asleep and its animations finished), up to 60 s ("App animations complete notification not
received, will attempt to continue"). In the slow run (`e2e-artifacts/LienzoPadUITests-20261206-214816.xcresult`,
`test_CA13_hardwareKeyboardCreatesEditsMovesAndConnects`, 3359 s) that wait timed out for every action from
the 16th typed key on: 99 waits of 60 s. The app's `IdleProbe` (below) shows where the animations came from:

- At rest the app is idle on both platforms: on the iPad canvas 1-6 main run loop wake-ups per second and
  no animation of its own (only UIKit's iOS 26 Liquid Glass tracking animations, `match-*` keys with
  infinite duration on the glass toolbar items, which XCTest does not wait for); on the Mac 1-3 wake-ups
  and no animation at all, also while an agent's highlight is shown (once a second for 10 s).
- While XCUITest types synthesized hardware keys into a note with the on-screen keyboard up, the keyboard
  itself never settles: every key makes iPadOS swap the on-screen keyboard for the hardware-keyboard
  assistant bar and back, and its layers (`UIKeyboardItemContainerView`, `_UIRemoteKeyboardPlaceholderView`,
  `TUIInputAssistantHostView`, `_GlassGroupView`) animate without pause: 30 to 140 running animations, in a
  cycle of about 5 s, for as long as keys arrive. With `launchWithHardwareKeyboard()` (no on-screen
  keyboard) the same typing shows no keyboard animation at all. Now and then that swap never finished, and
  from then on the app never reported idle again (a spindump showed its main thread asleep: nothing of
  the app was running, XCTest kept waiting for an "animations complete" notification that never came).

So the cause is the simulator's keyboard switching, not an animation, timer or redraw of Lienzo. The app
changes that came out of the audit (also good for battery): the toolbar's agent pill ("Claude conectado")
no longer redraws every 5 s forever, only while an agent is present and once when the pill expires
(`AgentPresenceSchedule`); remote images (link previews, YouTube thumbnails) fail at once with
`LIENZO_NO_NETWORK=1` instead of reaching the network behind a spinner (`ImagePipeline`; the spinner is a
per-frame `TimelineView`). The remaining periodic work is bounded: the agent outline / badge redraw once a
second for their 10 s, the navigation flash runs 1.8 s, spinners only while something loads, and the 2 s
fallback check for external changes (SPEC "Actors, batches, notifications") runs while the app is active.

The tests avoid the keyboard swap: the hardware-keyboard tests launch with `launchWithHardwareKeyboard()`
(`LIENZO_UITEST_HARDWARE_KEYBOARD=1`): the note editor gets an empty input view
(`NoteTextEditor.hardwareKeyboardOnly`), which is what iPadOS does with a real keyboard attached (no
on-screen keyboard; capitalization and autocorrection unchanged). `typeOnHardwareKeyboard` fails at once if
the on-screen keyboard shows anyway (`assertNoSoftwareKeyboard`). The app never reads that variable
otherwise. The touch canvas test (`test_CA13_createMoveConnectAndEditWithTouch`) also launches with
`launchWithHardwareKeyboard()` and types its note on the synthesized hardware keyboard; only the `[[` test
types, with `typeText`, one short string of letters ("Deta") into a note seeded with "ver [[" (through the
on-screen keyboard, or as US key codes when the simulator shows none: the reason `[` is never typed); both
have been stable. `AppIdleUITests` keeps the app's own idleness under
test, and the 1-minute allowance of the keyboard tests caps a stalled run.

`IdleProbe` (App/Shared/Support/IdleProbe.swift): with `LIENZO_IDLE_PROBE_LOG=<file>` the app (iPad or Mac)
appends one line per second: `<unix time> wakeups=<n> animations=<n> glass=<n> tenths=<n,…,n>` (the same
wake-ups per tenth of that second) followed by every running animation other than the Liquid Glass tracking
ones (`<layer>/<delegate> <key> d=<duration> r=<repeats>`), plus one `<unix time> event=<name> <detail>` line
when the agent toast is shown or dismissed and when an agent highlight starts or ends (`IdleProbe.mark`).
`TEST_RUNNER_LIENZO_IDLE_PROBE_LOG=<dir under /private/tmp> make e2e-ipad` (or `make e2e-ui`) writes one
file per test there (`AppIdleUITests` keeps its own file there too, one per run, named with the time);
`IdleProbeSample` / `IdleProbeEvent` (IdleProbeLog.swift) read them. A failing `AppIdleUITests` attaches its
probe file (`idle-probe.log`) to the result bundle.

**Idle after an agent batch** (the one failure of `AppIdleUITests`, `e2e-artifacts/LienzoPadUITests-20261207-084441.xcresult`:
"after the agent highlight: the main run loop woke up 184 times in one second"). Reproduced by running the test in
a loop with the probe (`xcodebuild … -only-testing:LienzoPadUITests/AppIdleUITests -test-iterations 12` with
`TEST_RUNNER_LIENZO_IDLE_PROBE_LOG`; 3 failures in 12 runs, then 1 in 6, 1 in 8, 2 in 10 while trying changes): the burst always starts within 0.1-0.5 s of `event=agentToast.dismissed`
(the same burst follows `agentToast.shown`), never after `agentHighlight.ended` alone. It has two parts:
- 0.3-0.6 s at about 300 wake-ups per second: the toast's departure transition (move + opacity), drawn by SwiftUI
  frame by frame. Before this round the transition was a `.spring(duration: 0.3)` attached to the whole detail
  view (canvas included); it is now `AgentToastView.transitionAnimation` (0.2 s ease-out) scoped to the toast,
  which made the arrival burst about 0.4 s instead of 1.3 s.
- In about one run in four (more often in the first run after the simulator boots, which is where
  `AppIdleUITests` runs in `make e2e-ipad`), a tail of 1-4 s at a steady 180 per second (18 per tenth).
  `sample` of the app during the tail: the main thread asleep in `mach_msg` in 1503 of 1512 samples; the wake-ups
  are UIKit's iOS 26 update cycle (`UC::DriverCore::continueProcessing` → `schedulerModeScheduling`) and an
  accessibility callback, with SwiftUI's `ViewGraphDisplayLink` async-renderer thread exiting at the end: the
  system keeps its frame driver running for a while after the last frame, with nothing to draw. No Core Animation
  animation of the app runs (the probe sees none), and it is not the toast's material (an opaque background
  made the same tail), the card's position under the toolbar, or the spring (the ease-out has it too).

The test failed because its window started 11 s after the runner saw the badge, which is only about 1 s after the
toast left (the toast and the highlight both start when the app notices the change, a moment before the runner
sees it): a tail longer than that fell inside the window. `AppIdleUITests` now times the window from what the app
noted (both `agentToast.dismissed` and `agentHighlight.ended` in the probe file), waits for the first quiet second
(at most `maxSettleTime` = 8 s after both; longer fails, so a redraw that never stops is still caught), and then
requires 5 s of idleness (≤ 10 wake-ups per second, no animation of the app's own). Measured since (10 runs in a
row from a cold simulator, all passed): the app settled 0.7-4.3 s after both events (six runs without any busy
second, four with the tail: 39; 67; 182 99; 183 184 183 162 wake-ups per second) and then showed 1-9 wake-ups per
second. The Mac test does the same.

Keyboard specifics: without the on-screen keyboard iPadOS does not auto-capitalize, so the tests type
capitals with ⇧. XCUITest sends US key
codes: on the simulator's Spanish layout ⌘= arrives as ⌘¿ and ⌘− as ⌘' (the app zooms on those by
position), and ⇧⌘= never reaches the app (iPadOS takes it), so the UI test zooms with ⌘= / ⌘− and the
"+" character is covered by `PadKeyboardTests`. The first synthesized key event attaches the hardware keyboard and
is lost, and the next shortcuts can still be dropped while it settles. So `attachHardwareKeyboard()`
sends a lone ⇧, then proves that shortcuts arrive with ⌥⌘1 twice: the inspector must open, then close
again, and each press is resent until its effect shows (`typeShortcut(_:_:until:)`; ⇧→, ⌘Z, ⌘A, ⇧⌘K and
the zoom keys too: each resend happens only while the effect is missing, so none is doubled). ⌘N is resent only while the store has no new
note, and the test then checks that exactly one note was created; ↩, ⎋ and ⌫ / ⌦ never reach the app as
hardware keys, so UI tests open/close editors with taps and delete through the context menu, and those
keys are covered by `PadKeyboardTests`. Off-screen cards are not in the accessibility tree: frame them
first ("Encajar todo"). The app's share-sheet entry is listed under the app name ("Lienzo").
The touch test's result carries "Runtime Warning" issues: "Adding '_UIGravityWellEffectAnchorView' /
'_UIReparentingView' as a subview of UIHostingController.view is not supported", raised when a card is
pressed and dragged or long-pressed. Those views are UIKit's own (the iOS 26 press "gravity well" and
the preview of the context menu of SwiftUI's `.contextMenu` on cards), added by the system, not by
Lienzo; there are no main-thread-checker or "state modified during view update" warnings.

## Android

### Build and test

```sh
make android          # :app:assembleDebug (→ android/app/build/outputs/apk/debug/app-debug.apk) + :app:testDebugUnitTest
make android-fixture  # regenerate the CA16 Mac fixture with the macOS CLI (throwaway library)
make android-fixture-check  # fail if the committed fixture is no longer what the current CLI exports
make conformance      # Swift ConformanceTests + Kotlin :core:test (+ .lienzo cross-checks with the Swift CLI)
make e2e-android      # android-fixture-check, unit tests, :app:connectedCheck on the headless lienzo_e2e
                      # emulator, then the emulator's .lienzo exports round-trip through the Swift CLI and
                      # the Mac fixture comes back from Android unchanged, authorship included
```

- **Toolchain:**
  - JDK: Android Studio's bundled JBR 21 (`JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"`).
  - SDK: `~/Library/Android/sdk` (`ANDROID_HOME`; the make targets set both variables).
  - Build: Gradle 8.11.1 (wrapper), AGP 8.7.3, Kotlin 2.1.0, with versions kept in `android/gradle/libs.versions.toml`.
  - Without make:
    `cd android && JAVA_HOME=… ANDROID_HOME=~/Library/Android/sdk ./gradlew :core:test :app:assembleDebug`.
- **`e2e-android` emulator lifecycle:**
  - Boots AVD `lienzo_e2e` (API 35, arm64, google_apis) on port 5580 with `-no-window -no-audio -no-snapshot`.
  - Waits for `sys.boot_completed` and turns animations off.
  - Runs `connectedCheck` with `ANDROID_SERIAL=emulator-5580`, then kills the emulator, even when tests fail.
  - Refuses to start if `emulator-5580` is already running.
- **Emulators only:** tests never install on physical devices. `ANDROID_SERIAL` pins Gradle to the emulator
  the target started.
- **Temporary libraries:**
  - JVM tests set `LIENZO_HOME` to a directory under the Gradle task's temp dir, plus `LIENZO_NO_NETWORK=1`
    and `LIENZO_NO_OPEN=1`.
  - Each test opens its own temp library. Instrumented tests use the app's cache dir on the emulator.

### Modules

- **`:core`** (`android/core`, Kotlin/JVM, no Android runtime dependencies: only `src/android` is compiled against
  android.jar, see "Link previews" below) is the port of LienzoCore. Its public API mirrors `docs/CORE_API.md` with
  Kotlin naming:
  - `LienzoStore(home)` / `LienzoStore(LibraryLocation)`.
  - `store.write(actor, intent) { w -> … }`, where `Writer` extension functions such as `createBoard`,
    `addItem`, `connect`, `moveItems`, `undoBatch` and `importArchive` match the Swift ones.
    `store.write(actor, intent, continuing = batchId) { … }` adds the changes to an existing batch (`conflict` if it
    was undone meanwhile), as `write(…, continuing:)` does.
  - `store.apply(Plan.parse(json), boardRef, actor)`.
  - Reads: `resolve*`, `snapshot`, `renderMarkdown`, `search`, `tree`, `neighbors`, `backlinks`, `shortestPath`,
    `exportArchive` / `export`.
  - SQLite comes from androidx.sqlite 2.5 with the **bundled** driver, so the JVM and Android run the same
    SQLite engine with FTS5.
  - **Observation:**
    - `store.changeFlow(since, boardId, pollIntervalMs)` is a cold `Flow<List<Change>>`. It wakes on in-process
      writes (`ChangeNotifier`) and polls `MAX(seq)` every `pollIntervalMs` (default 200 ms) to pick up other
      connections.
    - `ChangeCursor` is the pull-style equivalent.
  - **Streaming `.lienzo` (Kotlin-only API, `ArchiveStream.kt`):** `LienzoArchive.decode` / `encoded()` hold
    the whole file in memory several times over (bytes, text, base64 strings), which a phone cannot afford for a
    board with photos (an 85 MB archive used to crash the app). The app uses the streaming forms:
    - `store.readArchive(input)` returns a `StagedArchive` (close it after importing). Only the metadata stays in
      memory; each asset's base64 is decoded while it is read into a file under `<library>/.staging/import-*`,
      hashed on the way (`ArchiveAsset.staged`: file, sha256, size; `data` is null). Validation and errors are
      those of `decode` (invalid base64 is reported as `asset #n`). Staging older than an hour is removed by the
      next read.
    - `Writer.importArchive` moves staged files into `assets/` (`store.importAsset(StagedAssetData, …)`; mime
      and image size come from the first 16 MB, i.e. the whole file for ordinary photos).
    - `store.writeArchive(archive, out)` writes the same bytes as `archive.encoded()`, streaming the bytes of
      assets without `data` from the asset store as base64 (pass an archive exported with
      `includeAssetData = false`).
    - `JsonParser` (over a `String` or a `Reader`) is the one JSON parser of `:core`; `Json.parse` uses it too.
  - **Link previews** (port of `docs/CORE_API.md` § 15, same chain, requests, limits and results; pinned by
    `pure/link_previews` and `s15_link_previews` with the recorded HTTP of `conformance/http/`):
    - `LinkPreviewer(transport = …)` resolves a `LinkPreview` (`preview(url)` suspends on `Dispatchers.IO`;
      `previewBlocking` for tests). `HttpTransport` is a blocking `fun interface`: `OkHttpTransport`
      (OkHttp 4.12, already in the APK through Coil; redirects followed by the previewer, not the connection; with
      `allowPrivateNetwork == false` its `Dns` hands the call only the addresses that were checked, so a
      DNS-rebinding host cannot reach a private server: `TransportRebindingTest` on the JVM, `NetworkTransportTest`
      on the emulator), `FixtureTransport` (corpus
      fixtures; also `LIENZO_HTTP_FIXTURES=<dir>`), `RecordingTransport` (`LIENZO_HTTP_RECORD=<dir>`, manual).
      `LIENZO_NO_NETWORK=1` disables the live network.
    - `store.fillLinkPreview(itemId, actor, continuing, intent, mode, previewer)` /
      `fillLinkPreviews` (≤ 4 concurrent, one write) / `writeLinkPreview` / `Writer.applyLinkPreview` store the
      preview image and site icon as assets (`ItemContent.imageAssetId` / `iconAssetId`) and the text fields
      (`contentType`, `channel`). `LinkMetadataFetcher` is a deprecated alias of `LinkPreviewer`; the Mac / iPad apps use `LinkPreviewer` + `fillLinkPreviews` directly (APP_NOTES "Link previews").
    - HTML: `HtmlMetadata` (tokenizer, entities, meta refresh, icons, citation tags) and `HtmlCharset` (BOM →
      header → `<meta>` → UTF-8; Foundation's windows-1252 decodes a body with an undefined byte 0x81/0x8D/0x8F/
      0x90/0x9D as Latin-1, lossy UTF-8 gives one U+FFFD per maximal subpart, and so does the port).
    - PDFs are read by `PdfReader.kt` (pure Kotlin: xref tables and streams, object streams, damaged-xref
      reconstruction, Flate/LZW/ASCII85/ASCIIHex/RunLength, empty-password RC4/AES): Info `Title`, the first text
      line of page 1 (as `PDFTextCollector`: `ToUnicode` CMaps, fonts of the page's own resources, windows-1252 for
      simple fonts), crop box and rotation, so titles and rendered sizes are the same on every platform.
      Arrays and dictionaries nest up to 512 levels, as in CoreGraphics (`PdfLexer.MAX_DEPTH`): an indirect object
      nested deeper is unreadable (it resolves to nothing: a page tree nested too deep leaves the PDF without page 1,
      an Info dictionary only loses its title), a too-deep content-stream operand is skipped without recursion and
      the scan goes on (as `CGPDFScanner`). `PdfInspector.read` / `PreviewImaging.pdf` never throw (null instead).
    - Nothing a single URL does fails a batch: `LinkPreviewer.previewBlocking` catches whatever a step throws (a
      bug, a decoder out of memory) and returns the URL's derived title and host, without more requests, and
      `fillLinkPreview(s)` guard each `preview` call the same way (cancellation still propagates). Before review
      round 1 of link previews a PDF nested deeper than 64 levels threw out of `preview` and left every card of the
      paste / share batch without a preview ("No se pudo guardar la vista previa"), again at each resume
      (`conformance/http/deep`, `s17_deep_pdfs`, `PdfNestingTest`).
    - Pixels come from a `PreviewImagingBackend`: `AndroidPreviewImaging` (`src/android`, compiled `compileOnly`
      against the `android.*` classes of the SDK's android.jar (`androidStubs`: its `java.*` stubs would shadow the
      JDK), created only when `android.graphics.pdf.PdfRenderer` exists: `BitmapFactory`
      with EXIF orientation, JPEG 85 / PNG with alpha, `PdfRenderer` on white). JVM tests install
      `JvmPreviewImaging` (ImageIO + PDFBox, a test dependency only, never in the APK). Without a backend, images
      over 1200 px are dropped and PDFs get no page image.
  - **`LienzoException.cause`** (Kotlin-only): `LienzoException.wrap` keeps the throwable it wrapped, so the app
    can tell its own errors and an `OutOfMemoryError` thrown inside a write from invalid input.
- **`:core` test fixtures** (`src/testFixtures`) hold the conformance runner (`ConformanceCorpus`). They are
  shared by the JVM tests and by `:app`'s instrumented tests (`androidTestImplementation(testFixtures(project(":core")))`).
- **`:app`** (`android/app`, Compose + Material 3, minSdk 34, target 35) is the stage-1 app. See "The app" below.

### The app (`android/app`, package `dev.lienzo.app`)

- **Library:**
  - The library lives in private storage at `filesDir/library` (`LibraryConfig.location`).
  - Tests point both activities at a temp dir with `LibraryConfig.overrideRoot` and turn link previews off
    with `LibraryConfig.networkEnabled = false` (which also stops cards loading remote images,
    `LibraryConfig.remoteImages`), or replay recorded HTTP with `LibraryConfig.previewerOverride`.
  - No CLI/MCP on the device. Content arrives through "Guardar en Lienzo" and `.lienzo` import, and leaves through
    `.lienzo` export; from 0.2.0 it also syncs with paired devices on the local network after consent
    (docs/2026/12-15-sincronizacion-local; the Android `sync` package of `:app`).
- **`LibraryViewModel`:**
  - It owns the `LienzoStore`; every user action is one `store.write(Actor.USER, intent)` batch on a
    single-threaded IO dispatcher.
  - The state (`LibraryState`: the board tree, the open `BoardView` with cards sorted by z, column children,
    titles, sub-board and ref info, asset files and agent marks, activity, and a snackbar message with an
    optional undo batch) is rebuilt after each of its own writes, and by `observeChanges()` for writes made
    elsewhere (share sheet, link previews). MainActivity runs `observeChanges()` in
    `repeatOnLifecycle(STARTED)`: it refreshes once on start and then follows `changeFlow` with a 2 s fallback
    poll (every writer is in-process and posts `ChangeNotifier`), so nothing polls in the background.
  - Snackbars are keyed on `messageId` (not the text), so consuming the message does not cancel the
    snackbar on screen.
  - **Errors are Spanish** (`UserErrors.kt`). The core's messages are English (they are the CLI's), so they
    are never shown:
    - `UserErrors.describe` gives the Spanish reason for the snackbars ("No se pudo crear el tablero: el título
      de un tablero no puede contener «/»"), the import failure and the share sheet. Known core errors have
      their own sentence (title with '/', multi-line or empty title, bad URL, not a `.lienzo`, newer
      `.lienzo` version, batch already undone, not an image, empty or too large file…), the rest one per
      `LienzoErrorCode`, and anything else "error inesperado".
    - The app's own errors are `UserFacingException` (Spanish text, kept even when thrown inside a write);
      running out of memory says "no hay memoria suficiente".
    - The board title prompts (new board, sub-board, rename, the share sheet's "Nuevo tablero") reject '/' and
      line breaks before calling the core, with the reason under the field; the link dialog checks the URL.
  - **Undo:**
    - The overflow "Deshacer" undoes this session's last batch, skipping batches already undone (e.g. from
      Activity).
    - Both it and "Deshacer lote" report the changes the core skipped because they were edited later ("Deshecho
      · 1 cambio omitido (editados después)").
  - **Link previews (CA19; `LinkPreviews.kt`, the core's `LinkPreviewer`; tests inject
    `LibraryConfig.previewerOverride`):**
    - Adding a link or video (FAB "Enlace o video"), pasting URLs and changing a card's URL write the card AT ONCE
      (the core's placeholder: URL, site = host; YouTube → video card), with no network wait. The view model then
      resolves the previews off the main thread (`startLinkPreviews` → `LinkPreviewFill.fill` →
      `store.fillLinkPreviews(continuing = batch)`) and writes them into the SAME batch as the card: one
      "Deshacer" / "Deshacer lote" removes card and preview together. Several pasted links are fetched
      together (≤ 4 at a time) and written in one write.
    - While a card's preview loads, `LibraryState.loadingPreviews` holds its id and the card shows
      "Obteniendo vista previa…". Undoing the card meanwhile drops the preview (the core skips `batch_undone` /
      `deleted`), unless it is redone before the preview lands: the preview then joins the redo batch; a URL
      changed meanwhile keeps the newer URL's preview (`url_changed`).
    - `android:usesCleartextTraffic="true"` (AndroidManifest.xml): Android 9+ refuses plain `http://` otherwise,
      so http previews failed. The core's SSRF guard keeps pages from making the app fetch the LAN.
    - Images are stored as assets (`imageAssetId` / `iconAssetId`), so the cards show previews offline and after
      a `.lienzo` import. The remote `imageURL` (video: the standard YouTube thumbnail) is only a fallback, and
      only when the network may be used (`LibraryConfig.remoteImages`); tests never load remote images.
    - Blocked or unreadable pages (Amazon's bot wall, a network error) get a title derived from the URL, as the
      core decides; PDFs get their title from the document and a rendering of the first page
      (`AndroidPreviewImaging`: `PdfRenderer` / `BitmapFactory`).
    - **Pending previews** (`LinkPreviewQueue`, port of the Mac/iPad queue): before a fill the cards are recorded in
      the app preferences (`pendingLinkPreviews`: library path, item, batch, time), and removed once written. If
      Android kills the process meanwhile, or the share sheet closes first, `observeChanges()` completes them on
      the next start (`resumePendingLinkPreviews`), still in the card's batch; cards already complete
      (`LinkDisplay.hasPreview`), gone or no longer links just leave the queue. Ids being filled in this process
      are "in flight" and not resumed twice. Entries expire after 24 h; at most 200 are kept.
    - "Actualizar vista previa" (card long-press menu, link and video cards; `menu.refreshPreview`) fetches again in
      a NEW batch ("Actualizar vista previa", undoable from the snackbar) and replaces image, icon and texts:
      "Vista previa actualizada", "La vista previa ya está al día", "No se pudo obtener la vista previa del
      enlace" (the page did not answer: the card keeps what it had), "No se pudo descargar la imagen; se mantiene
      la anterior" (the page still declares an image that could not be downloaded: the core keeps the stored one;
      "…la imagen de la vista previa" when the card has none; also when the texts did change, with the undo button)
      or, without network, "Sin conexión: no se puede actualizar la vista previa". The choice is
      `LinkPreviewFill.refreshMessage` (pure, JVM-tested), the same rules as Mac/iPad's `AppModel.refreshMessage`.
    - Libraries written by older builds may hold previews in their own batch, "vista previa del enlace"
      (`ContentImport.PREVIEW_INTENT`). Undoing the batch that added the card, or changed its URL, still undoes
      those preview batches in the same write (`ContentImport.undo` / `previewFollowUps`: preview batches that
      only updated those cards, starting from the version that batch left), so the card goes away instead of
      being reported as "edited later". Any other later edit is still a conflict.
  - When the view model is cleared (activity finished), reads and writes already running on IO threads finish on
    the open store; the store closes after them (`onCleared` joins the scope's job). Closing it under them threw
    "connection is closed" inside a cancelled coroutine, which took the process down.
  - Board history backs the system back gesture. The last opened board per library is kept in
    SharedPreferences (`lastBoard:<path>`), and the share sheet preselects it.
- **Canvas (`BoardCanvas.kt`, `Viewport.kt`, `ConnectionGeometry.kt`):**
  - A screen-space background `Canvas` draws the dot grid and the connections (cubic curves between facing
    sides, with arrowheads; a connection with a shape follows its `ConnectionRoute`). It also handles tap (deselect), double-tap (a new note in edit mode; a note left
    empty is deleted) and one-finger pan.
  - Cards live in a world layer (`graphicsLayer` scale and translation) and are placed in board coordinates
    (1 unit = 1 dp).
  - Two fingers anywhere pan and zoom (0.15×–4×), consumed in the Initial pass so the cards let go. The mouse
    wheel pans, and Ctrl+wheel zooms.
  - The first open fits the content: it is centered horizontally and top-aligned when it fits vertically,
    and never zoomed in past 1×.
  - Card gestures:
    - Tap selects (the selected card shows a resize handle).
    - Double-tap opens: it edits a note, opens a link, plays a video, views an image, opens a board or follows
      a ref.
    - Drag moves; dropping on a column puts the card inside, and dragging it out of a column takes it out. A
      column clips its cards and orders them only among themselves, so while one of its cards is dragged a
      "ghost" copy (`card.<id>.ghost`) is drawn in the world layer above everything, unclipped; the card itself
      stays in place, invisible, carrying the gesture.
    - Long-press opens the card menu: open, edit, color, copy deep link (`lienzo://b/<board>#<item>`), copy
      id, duplicate, connect, remove from column (placed by the core next to the column, on free space),
      delete (with snackbar undo).
  - Connect mode starts from the menu, the new-card sheet or the overflow menu. While it is active, card taps
    register immediately (no double-tap wait). A bottom banner replaces the FAB.
  - "Pegar" (new-card sheet) follows the Mac/iPad paste rules (`PasteContent.kt`, a port of
    `InsertPayload.classify`), not the share sheet's: CRLF is normalized; when every non-empty line is a web URL
    or a `lienzo://` deep link, each line becomes a link, video or reference card (several cards are one batch,
    "pegar N enlaces/…", in rows of 4 like the Mac); any other text becomes ONE note with all of it, URLs
    included. Images copied in another app ("Copiar imagen" in Chrome, a copied screenshot: content URIs that
    `coerceToText` turns into "") become image cards through the photo picker's path (`MainActivity.readClipboard`);
    real text on the clipboard wins over an image, as on the Mac.
  - Tapping a connection's handle or label edits its label, picks its form (C, S, U, L, Z…) or deletes it. A form, or
    «Doblar a mano», shows the bend handles (`ConnectionBending.kt`): drag to bend, double tap on a point removes it,
    tap on the background or back ends it.
  - Hovering with a mouse or S Pen outlines the card and shows the URL of link and video cards.
  - The S Pen is a pointer like a finger (no code checks the pointer type): tap, drag, double-tap, long-press
    and hover all work with it (`CanvasTest` injects real stylus events).
- **Cards (`Cards.kt`, `MarkdownBlocks.kt`, `NoteEditor.kt`):**
  - Notes render the markdown subset: headings, paragraphs, tappable checklists, bullets, numbered lists,
    quotes, code, rules, and inline bold, italic, code, strike, links and `[[wiki]]`.
  - The note editor edits inline and commits on focus loss or "Listo". When the app goes to the background
    (`ON_STOP`) the text typed so far is saved (`saveNoteDraft`, blank drafts excepted) and the editor stays
    open, so a process killed in the background (Samsung) or swiped away loses nothing; the text is also
    `rememberSaveable`. `[[` opens board autocomplete (it inserts the title, or the path when the title is
    ambiguous), and "Crear sub-tablero «x»" creates a sub-board.
  - **Link cards** (`LinkCardContent`, the Android mockup's card: radius 14, image on top, then title and a muted
    site line):
    - The preview image fills the top at 1.91:1, cropped; a PDF's first page is aligned to its top and carries a
      "PDF" badge (`card.<id>.pdfBadge`). Sources come from `LinkDisplay.imageSources`: the stored asset first,
      then the remote image when allowed; a source that fails to decode falls through to the next.
    - Without an image, the stored site icon (`card.<id>.siteIcon`, 34 dp, rounded) sits next to the title.
    - Title (`card.<id>.title`, 17 sp semibold): the page title, else the URL without scheme, `www.` or trailing slash
      (`LinkDisplay.title`). Site line: "GitHub · github.com", the bare domain, or "PDF · arXiv.org"
      (`LinkDisplay.siteText`), with a globe or PDF glyph.
    - While loading: a spinner and "Obteniendo vista previa…" in the image area (`card.<id>.previewLoading`).
    - The rendered image is tagged `card.<id>.previewImage` once it has loaded.
  - **Video cards** (`VideoCardContent`) show the stored thumbnail (remote YouTube thumbnail as fallback), the
    title and "YouTube · <channel>", and play inline in an IFrame `WebView` (youtube-nocookie), or open in the
    YouTube app.
  - Cards wrap their content, so a pasted row placed with the core's height estimate can overlap once the
    previews make the cards taller (as before CA19); moving a card fixes it.
  - Image cards come from the photo picker into the asset store, with the height following the aspect ratio.
    A card without a height (an SVG: the cores know no pixel size for it) takes the picture's proportions once it
    has loaded.
  - **TIFF and SVG** (`ImageDecoders.kt`, `Tiff.kt`): the cores accept them as images and the Mac stores them as
    they are (TIFF-only pasteboards from Preview, Keynote or Pages; `.tif`/`.svg` files), but Android cannot decode
    them. `LienzoApplication` gives Coil two more decoders, chosen by content (asset files have no extension):
    - SVG through coil-svg (AndroidSVG), recognized as the cores do (`<svg` in the text), a little more leniently
      (byte order mark, whitespace, a prolog of up to 4 KB).
    - TIFF through `Tiff`, a pure-Kotlin reader of the first image (IFD0, the one whose size the cores record):
      strips and tiles, chunky and planar, none / LZW / Deflate / PackBits, horizontal predictor, bilevel, gray,
      palette, RGB and CMYK of 1–16 bits, associated or unassociated alpha, the Orientation tag. The file is
      memory-mapped and big images are subsampled to the size Coil asks for. JPEG-in-TIFF, CCITT, YCbCr, Lab,
      BigTIFF and float samples are not supported: those cards show "Imagen no disponible".
    The bytes stored are never converted, so the asset (and its sha256 id) is the same on every device.
    Each picked or shared file is copied to `<library>/.staging/share-*` and hashed on the way
    (`ContentImport.stage`), then moved into the store (`importAsset(StagedAssetData)`): one file at a time,
    never all its bytes in memory. The bytes decide whether it is an image (as on the Mac), before anything is
    stored.
  - Board cards show the child count; ref cards are dashed. Columns stack their children.
- **Panels:**
  - The board tree is in the drawer (phones), or in the rail plus drawer (≥600 dp) or rail plus a fixed 300 dp
    panel (≥840 dp).
  - "Este tablero" shows the path, id, deep link, permission (free / confirm / readonly: Editar libremente,
    Pedir confirmación por lote, Sólo lectura), children, "Enlazado desde" and "Enlaza a".
  - Search uses the core's FTS search with ⟦⟧ highlights.
  - Activity lists batches per board or for everything, with undo, accept or discard of pending batches.
- **Agent authorship (`Provenance.kt`):**
  - Importing stamps every entity with the importing actor (the core's rule), so the app keeps who really wrote
    each board, card and connection in a sidecar, `android-provenance.json` in the library root (format 2:
    `items`, `connections` and `boards`, each `id → {actor, version, batchId, importedAt}`; format 1 files,
    items only, still load).
  - A mark is active while the entity's version is unchanged. Edited entities become the user's.
  - Marked cards get the purple outline and a "Claude · importado (.lienzo)" badge. Activity offers "Quitar las
    de Claude" (one undoable batch). Boards and connections are not marked on screen.
  - On export, `updatedBy` is restored for unedited boards, cards and connections, so authorship survives
    Mac → Android → Mac (the Mac app does the same with `ImportProvenance`).
  - The marks are recorded **inside the import's write transaction** (`recordImport(…, uncommitted = true)`, versions
    read through the writer), so they are on disk before the imported rows are visible to anyone: an export or a
    refresh that sees the rows sees who wrote them, and a process killed right after the commit keeps them. Until
    the write returns (`importCommitted`), `prune` leaves those marks alone (another view model opening the
    library cannot see the uncommitted rows); a rolled-back import drops its marks (`importFailed`), and marks a
    killed process left for rows that never committed are pruned at the next start.
  - `exportArchive` runs on the view model's writes dispatcher, after every write queued before it (an import
    still running), so an export holds what the user did before asking for it.
  - One `Provenance` per library in the process (`Provenance.shared`): a `.lienzo` opened from another app's
    task (MainActivity is `singleTop`) starts a second MainActivity next to the user's, and both view models
    use the same object. Each instance also reloads the file when its stamp (modified time, length) is not the
    one it last read or wrote, before answering and before saving, so no instance writes over another's marks.
- **Share target (`ShareActivity`, `SharePayload.kt`):**
  - "Guardar en Lienzo" (`ACTION_SEND` text/image, `SEND_MULTIPLE` images) opens a bottom sheet with a board
    picker.
  - What becomes what:
    - a URL becomes a link card (the subject becomes the title);
    - a YouTube URL becomes a video card (the title is taken from `Watch "…" on YouTube`);
    - plain text becomes a note;
    - images become image cards in a row, plus a caption note.
  - Extra text next to a URL becomes a note under the card.
  - With no boards, it creates "Guardados".
  - It saves in one batch. "Guardar y abrir el tablero" also opens it.
  - Shared images are staged one at a time before the write (the URI grant belongs to the activity), so a
    gallery share of more photos than fit in the heap saves them all. A file that cannot be read, or is not an
    image, is reported in Spanish under the sheet ("No se pudo guardar: «x» no es una imagen") and nothing is
    saved.
  - Restored after process death (the user went to pick something), the sheet starts again from the intent.
  - **Link previews (CA19):** the preview of a shared URL is fetched while the user picks a board (the sheet
    shows the page title as soon as it arrives). Guardar never waits for it: the card is written at once (with
    the shared subject as title, if any), then the preview is written into the share batch (one "Deshacer lote"
    for card and preview) from a process-wide scope that outlives the sheet: the prefetched preview when it is
    for the card's URL (`writeLinkPreview`), else a new fill. The cards sit in `LinkPreviewQueue` meanwhile, so
    if the process dies first the main screen completes them on its next start, still in the share batch.
- **`.lienzo`:**
  - Import comes from the picker, from "Abrir con" (`ACTION_VIEW`) or from "Compartir" → "Importar en Lienzo"
    (`ACTION_SEND`, `MainActivity.incoming`). Android does not know the extension: Files, Downloads, Quick Share
    and mail report `application/octet-stream`, often behind a URI without the file name. So MainActivity
    accepts `ACTION_VIEW` of `application/vnd.lienzo+json` and `application/octet-stream` (content and file
    URIs), any type when the path ends in `.lienzo`, and `ACTION_SEND` of those two types; the importer
    validates the content and reports anything else ("No se pudo importar: …").
  - Import is streamed (`readArchive`) and runs as one batch, "importar «title» (.lienzo)"; the imported root
    opens. Any failure, even running out of memory, becomes a snackbar instead of a crash.
  - Export (board menu or overflow) includes the board's children and is streamed (`writeArchive`). It is
    shared through FileProvider (`cacheDir/exports`; Lienzo itself is excluded from the chooser) or saved
    with the system "create document" picker.
  - The process may die while a system picker is in front. MainActivity keeps what the picker is for, the board
    being saved and the point where picked photos go, in its saved instance state, so the result reaching a new
    activity still exports that board and places the photos at the centre that was visible. The picker has
    already created the document: when the export fails (the board was deleted meanwhile) or the board is unknown,
    the document is deleted (`DocumentsContract.deleteDocument`; emptied if the provider cannot delete) and a
    Spanish error is shown, so no 0-byte `.lienzo` is left looking like a saved board.
  - Deep links `lienzo://b/<board>[#item]` open boards from other apps.
- **UI strings** are Spanish, inline in Kotlin. Only the manifest strings live in `res/values/strings.xml`.
  Test tags (`card.<id>`, `menu.*`, `share.*`, `activity.*`…) are stable API for the instrumented tests.

### Tests

- **`:core:test` (JVM):**
  - `ConformanceTest` runs every corpus file, one JUnit case each, with `JvmPreviewImaging` (PDFBox) for the
    re-encoded preview images; `ConformanceOnDeviceTest` runs the same corpus (HTTP fixtures included) on the
    emulator with `AndroidPreviewImaging`.
  - `ArchiveStreamTest`: the streaming reader and writer agree with `decode` / `encoded()` (corpus archives,
    byte-identical export, same import result, `\/` escapes, invalid files, no staging left behind).
  - `ArchiveMemoryTest` runs alone in `:core:boundedHeapTest` (a JVM with a 96 MB heap, part of `:core:test`):
    a 128 MB archive of photos exports and imports.
  - `StoreTest` covers Kotlin-only behavior:
    - `LIENZO_HOME` resolution and reopening;
    - atomic and nested writes, undo, and permissions with pending batches;
    - `ChangeCursor`, plus `changeFlow` from in-process notifications and from polling another connection;
    - asset dedupe and `LIENZO_NO_NETWORK`.
  - `CrossPlatformTest` covers `.lienzo` interchange with the Swift CLI (see conformance/README.md). It also
    checks that `conformance/archives/kotlin-core.lienzo` still matches what the port writes.
  - `PdfNestingTest`: deeply nested PDF objects beyond the corpus (the 512-level limit for arrays, dictionaries
    and scalars inside the deepest one, 200 000 levels and unclosed brackets without a throw or a stack overflow),
    a batch of previews with a too-deep PDF in it, and a preview whose step throws (derived title, batch intact).
- **`:app:testDebugUnitTest` (JVM):** these tests cover the app's pure logic:
  - `SharePayloadTest`: what Chrome, YouTube, text and images become.
  - `PasteContentTest`: "Pegar" keeps every line (text with URLs is one note; one link, video or reference
    card per line only when every line is a link; CRLF), clipboard images unless there is real text, intents.
  - `MarkdownBlocksTest`: the note subset, checklist toggling, inline spans.
  - `WikiAutocompleteTest`: query detection, ranking, title vs. path, completion.
  - `GeometryUiTest`: viewport zoom/fit/center, connection curves.
  - `FormattingTest`: relative times, actors, Spanish change summaries, export names.
  - `ProvenanceTest`: agent marks of cards, connections and boards persist, expire on edit, are pruned, and
    are restored on export; format 1 files still load; two instances on one library keep each other's marks
    (imports, pruning, export), and the app shares one instance per library.
  - `UserErrorsTest`: core errors (real `decode` failures included) and wrapped app errors become Spanish
    text, every error code has a sentence, and board titles are checked before the core.
  - `TiffTest`: every sample in `src/test/resources/tiff` (`app/scripts/make-tiff-samples.py`: Pillow, libtiff and
    AppKit variants, including what NSImage writes) decodes to its reference pixels (`<name>.rgba`), also
    subsampled; `conformance/assets/small.tiff` decodes; unsupported, truncated and corrupted files only ever throw
    `TiffFormatException`; SVG is recognized by content.
  - `ProvenanceTest` also covers marks recorded before the import commits: on disk at once, kept by a prune that
    cannot see the rows yet, dropped when the import rolls back.
  - `LinkPreviewsTest` (CA19): the card display rules (`LinkDisplay`: title from the URL, "Site · domain",
    "PDF · …", the video channel, stored image before the remote one and none offline, `hasPreview`) and
    `LinkPreviewQueue` (per library, persisted, replaced, expired after a day, bounded, garbage ignored,
    `tracking` keeps failed fills and hides in-flight ones).
- **`:app:connectedCheck` (emulator):**
  - `ConformanceOnDeviceTest` runs the whole corpus on Android, packaged as androidTest assets from `../conformance`.
  - The UI tests use `TestLibrary`, a JUnit rule that creates a temp library, seeds it and points the app at
    it. `ArchiveNormalizer` compares archives independently of ids.
  - `CanvasTest` (CA15) covers:
    - double-tap creates and edits a note, and an empty note is discarded;
    - drag moves; pinch zooms, and two fingers pan without moving cards;
    - the long-press menu (duplicate, color, delete + snackbar undo, copy deep link);
    - connect from the menu and from the new-card sheet, plus labelling;
    - checklist toggling, `[[` autocomplete, and the link index;
    - board and ref navigation and back;
    - dropping into a column and taking the card out; resizing;
    - adding a YouTube URL becomes a video card that plays inline;
    - "Pegar": text with a URL is one note, one URL / YouTube URL / deep link per line makes a link, video and
      reference card in one batch without overlaps, and a copied image (content URI) becomes an image card;
    - undo from Activity; search; "Enlazado desde"; mouse hover;
    - the S Pen (`Stylus`: `TOOL_TYPE_STYLUS` events injected with `UiAutomation`): tap selects, drag moves,
      double-tap creates and edits a note, long-press opens the menu, hover previews a link;
    - a note being edited is saved when the app goes to the background; changes made while in the background
      show on return; a card dragged out of a column is drawn unclipped above everything; "Sacar de la
      columna" places the card on free space.
  - `ShareTest` (CA15): simulated Chrome and YouTube `ACTION_SEND` intents create a link card and a video card
    in the chosen board. Shared images become image cards with their aspect ratio, and plain text becomes a
    note. An empty library gets "Guardados". A sheet restored after process death still loads and saves.
    Sharing more 8 MB photos than fit in the app's heap saves them all (it used to fail with
    `OutOfMemoryError`), and unreadable or non-image files report a Spanish error and save nothing.
  - `LinkPreviewUndoTest`: undoing the addition of a link or video whose preview arrived later (its own batch)
    removes the card, from the overflow menu and from Activity. A preview in time is saved in the card's batch.
    A real edit after the add is still reported as skipped, "Deshacer" reports skipped changes and skips
    batches already undone, and errors are Spanish. The preview is held back by a `GatedTransport` (a slow
    network) to see the card before it; older libraries' previews in their own batch ("vista previa del
    enlace") are still undone with the card.
  - **CA19 link previews** use the recorded HTTP of `conformance/http/<case>/` (packaged as androidTest assets;
    `HttpFixtures` copies them out and answers through `FixtureTransport`, `MultiFixtureTransport` for several
    cases; `GatedTransport` holds requests until the test opens it). No test touches the network, and the cards
    never load remote images (`remoteImages` is off).
    - `LinkPreviewTest` (view model, every case): YouTube video (title, channel, stored 1200×675 thumbnail),
      a Short falling back to the hq thumbnail, an Open Graph article (GitHub image, title, site), Ink & Switch
      behind a meta refresh and redirects, an arXiv PDF (paper title and authors, first page) and a plain PDF
      (document info), Wikipedia without image (site icon), Amazon's bot wall (derived title, favicon); the
      placeholder before the preview and one undo step for both; undo while loading; several pasted links in the
      paste batch; a changed URL; "Actualizar vista previa" (replaces, undoable, up to date, offline, unreadable
      page, an image that can no longer be downloaded kept or reported missing); a pending preview completed by `observeChanges()` in its batch and the queue cleaned; the share
      sheet saving at once and the preview joining the share batch; a `.lienzo` round trip showing the stored
      previews in an offline library.
    - `LinkPreviewUiTest` (Compose, `MainActivity`): a pasted link shows the loading placeholder titled with its
      URL, then its stored image, title and "GitHub · github.com"; a video's thumbnail and "YouTube · channel";
      a PDF's first page with the badge; the site icon next to the title of a page without image; Amazon's derived
      title with its favicon; "Actualizar vista previa" from the long-press menu.
    - `LinkPreviewOfflineUiTest`: a board exported with previews from another library imports (previews off) and
      its cards draw the stored image and site icon.
  - `ArchiveIntentTest` (CA16): `.lienzo` files typed `application/octet-stream` (with or without a name),
    JSON or text with a `.lienzo` path resolve to MainActivity, other documents do not; sharing or opening a
    generically typed `.lienzo` imports it.
  - `MacFixtureImportTest` (CA16): `fixtures/mac-export.lienzo` is opened with `ACTION_VIEW`.
    - It is written by `app/scripts/make-mac-fixture.sh` with the macOS CLI and contains sub-boards, a column,
      a ref, labelled connections, an image, and a sub-board, cards and a connection by `agent:claude-code`.
    - It must import identically: the normalized re-export equals the original, including the authorship of
      boards, cards and connections, and the image bytes match.
    - The re-export, as the share sheet sends it, goes to the test's additional output as
      `android-roundtrip.lienzo`. `make e2e-android` compares it with the fixture (`compare-archives.py`,
      `updatedBy` included) and imports it with the Swift CLI (`check-android-export.py`).
    - The fixture's images are a PNG, a TIFF as the Mac stores a pasted picture (big endian, premultiplied alpha,
      LZW with predictor, written byte for byte by the script) and an SVG with only a viewBox. Every image card
      must render (`card.<id>.imageLoaded`, never `card.<id>.imageError`), and the SVG card takes its 2:1 shape.
    - The test waits for the view model's state to show the imported board, not for the rows in SQLite.
    - Claude's cards show the badge, and "Quitar las de Claude" removes exactly those cards.
  - `AndroidExportTest` (CA16, Android → Mac) builds a tree through the view model and exports it. It writes
    the archive to the test's additional output, which Gradle pulls. `make e2e-android` then runs
    `app/scripts/check-android-export.py`: it imports the archive with the Swift CLI into a temp library,
    re-exports it, and compares every board, card, connection and image through the import's id map. The Mac
    fixture gets the same check. `updatedBy` is not compared there, because the CLI's import stamps the
    importing actor by design; authorship is checked by the round-trip comparison above.
  - `MainActivityTest` covers the first launch with an empty library, and the board title prompt rejecting
    '/'. `LibraryViewModelTest` imports the Swift- and Kotlin-written archives, reports invalid files in
    Spanish, and imports then exports an 85 MB archive of 32 photos on the app's heap. It also checks that the
    agent authorship of an import is on disk the moment its batch is visible to another connection, and that an
    export made then restores it. Clearing view models while their work is still running never crashes and leaves the library
    sound.
  - `PickerProcessDeathTest`: the pickers are answered by the test (`LibraryConfig.activityResultsOverride`) after
    `ActivityScenario.recreate()` (a new activity restored from saved state, as after process death): "Guardar
    .lienzo en Archivos" writes the board, picked photos land near the visible centre, and an export whose board
    was deleted or is unknown deletes the picker's empty document and says so in Spanish.
  - `make android-fixture-check` (run by `make e2e-android`) regenerates the Mac fixture with the current CLI
    into a temp file and compares it with the committed one, ids and timestamps aside
    (`app/scripts/compare-archives.py`): a change in the Swift export fails until `make android-fixture`.
- **Compose test clock:** gesture timeouts (such as the double-tap wait) only advance while the test syncs
  with compose. `CanvasTest` therefore polls the library through `compose.waitUntil`, not with `Thread.sleep`.

### Porting rules (Swift → Kotlin parity)

The corpus pins all of these. Keep them when you extend the port.

- **Strings:**
  - Lengths and prefixes count grapheme clusters, as Swift `String.count` does (`graphemeCount` / `graphemePrefix`).
    The JDK's `BreakIterator` (and Android 14's ICU 72) implement Unicode 15.0 clusters without rule GB9c, which
    keeps Indic conjuncts together (क + ् + ष is ONE Swift character): `SwiftText.kt` merges the iterator's
    boundaries where GB9c applies (`Indic_Conjunct_Break` Consonant / Linker / Extend of Bengali, Devanagari,
    Gujarati, Malayalam, Oriya and Telugu). Newer ICU versions already join them; the merge is then a no-op.
  - Titles compare as Swift does `a.lowercased() == b.lowercased()`: `titleKey` = Swift lowercasing (per code
    point, so no context-sensitive final sigma: `ΟΔΟΣ` → `οδοσ`) then NFD, because Swift `==` compares strings by
    canonical equivalence (precomposed `ó` equals `o` + U+0301, so a title typed on one keyboard resolves a
    link typed on another). Use it for every title match: paths, board titles, card titles, wiki links, the
    rename / move link rewrite. Never compare titles with Kotlin `lowercase()` / `==`.
  - Swift `.whitespaces` and `.whitespacesAndNewlines` trimming are reproduced in `SwiftText.kt`. Foundation's
    `.whitespaces` is Unicode Zs + tab + U+200B ZERO WIDTH SPACE (enumerated with swiftc); the corpus has
    sanitizeTitle / validateTitle / firstLineTitle / strip / outline / url.normalize cases with a leading or
    trailing U+200B (common in text pasted from web pages and chat apps).
  - `"\r\n"` is one Swift Character, so LienzoCore normalizes `\r\n` and a lone `\r` to `\n` before splitting
    lines (`MarkdownText.lines` / `normalizeLineEndings`); the port's `splitLines` does the same, and a title
    or wiki link containing either `\r` or `\n` is multi-line (`containsLineBreak`).
  - Wiki-link ranges are UTF-16 offsets.
- **Regex:**
  - The Swift core uses ICU (NSRegularExpression), where `\w`, `\s`, `\d` and `\b` are Unicode-aware.
  - On the JVM, the same semantics need `Pattern.UNICODE_CHARACTER_CLASS`.
  - Android's ICU-based `java.util.regex` may reject that flag, so patterns use `UNICODE_REGEX`: the flag
    where accepted, 0 otherwise. Never pass `UNICODE_CHARACTER_CLASS` directly: the class initializer then
    fails on Android.
- **SQLite errors:** `androidx.sqlite.SQLiteException` is a class on the JVM, but on Android it is a
  typealias of `android.database.SQLException`. `:core` is compiled once for both, so code catches
  `RuntimeException` and tests `isSqliteError()`. Never name `SQLiteException` in `catch`, `is` or `as`: on
  the device that fails with `NoClassDefFoundError`.
- **Numbers:**
  - Messages format doubles as Swift does (`swiftDouble`: `20000000.0`, `1e+20`).
  - Layout rounding is `swiftRound`, which rounds halves away from zero.
  - JSON writes integral doubles as integers.
- **JSON shapes:**
  - JSON uses sorted keys, and nil values are omitted (as Swift `Codable` does).
  - Entities (`Board`, `Item`, `ItemContent`, `Connection`, `ArchiveAsset`, the archive header) decode like
    `JSONDecoder`: a field of the wrong JSON type (`"h":"auto"`, `"x":"5"`, a number for a string, `"z":1.5`)
    is `invalid` (`typedStr` / `typedDbl` / `strictInt`), not converted; a leading UTF-8 BOM (U+FEFF) is skipped,
    also by the streaming reader. Plans stay lenient (their own parser, as in Swift).
  - JSON bytes (`Json.parse(ByteArray)`, `LienzoArchive.decode`, the streaming reader) are decoded like
    `JSONDecoder` (`JsonText`): the encoding comes from a byte order mark (UTF-8, UTF-32BE, UTF-16LE/BE; a UTF-32LE
    mark reads as UTF-16LE and fails, as on Swift) or the null bytes of the first four bytes (UTF-16/32 without a
    mark), decoding is strict (invalid UTF-8 / lone surrogates are `invalid`, never U+FFFD) and an incomplete last
    UTF-16/32 unit is dropped. The parser rejects unpaired `\uD800`/`\uDC00` escapes, numbers outside the RFC 8259
    grammar (`01`, `1.`, `.5`, `+1`), overflow (`1e400`) and underflow to zero (`1e-400`); a repeated key keeps its
    first value (also for top-level keys and asset fields in the streaming reader). `JsonValue.Number.fitsInt64`
    records whether an integer literal fits 64 bits, so `strictInt` accepts `9223372036854775807` and rejects
    `9223372036854775808` like Swift's `Int`. Asset base64 must be canonical (`Base64Text`, the same rule as Swift).
    The corpus pins every case (`conformance/archives/decode/`, s14); `ReviewRound4Test` checks that the streaming
    reader agrees with `decode` on all of them. One Foundation quirk is not reproduced: `JSONDecoder` rejects some
    zero numbers written with an exponent (`0e1`, `0.00e2`, but not `0e22` or `0.0e1`), which Kotlin accepts; no
    exporter writes them.
  - Dictionaries that Swift iterates in insertion order are `LinkedHashMap`.
  - Swift double optionals (`String??`) become `Some<T>?`. For example, `ItemPatch.h = Some(null)` clears the height.
- **URLs:** `URL` and `URLComponents` behavior is reproduced by a lenient `ParsedUrl`; `java.net.URI` is
  stricter and must not be used. Relative link-preview images (`LinkMetadata.parse`) go through `FoundationURL`,
  which mirrors `URL(string:)` on macOS 14+ (per-component percent-encoding of invalid components, `%`
  included; IDNA hosts; rejected strings → no image) and `URL(string:relativeTo:)` (RFC 3986 §5.2: `?query`
  keeps the base path; a `//host/a/../b` reference keeps its dot segments, as Foundation does). The corpus
  `metadata.parse` cases pin 40 such inputs. `URLTools.resolve` (redirect `Location`, meta refresh, og:image)
  percent-encodes per grapheme like Foundation, IDNA-encodes hosts and falls back to the base when the reference
  does not parse; `url.resolve` / `url.host` / `url.origin` cases in `pure/link_previews` pin it.
- **Clock:** `LienzoClock.now()` is strictly increasing, so `updatedAt` ordering matches Swift's.
- **Schema:**
  - `Schema.migrations` is the Swift DDL text, character for character (`schema.json` pins it).
  - The driver runs one statement per call, so each migration is split on `;`.

### Adding behavior

1. Change LienzoCore (Swift) and `docs/CORE_API.md`.
2. Add or extend a corpus fixture, then record it: `LIENZO_CONFORMANCE_RECORD=1 swift test --filter ConformanceTests`.
3. Port the change to `:core` until `./gradlew :core:test` is green, then run `make e2e-android` for the
   on-device run.
4. If the archive format or the import behavior changed:
   1. Re-record `kotlin-core.lienzo` with `LIENZO_CONFORMANCE_RECORD=1 ./gradlew :core:test`.
   2. Re-record the Swift goldens again.

### Known core issues found while porting (Swift and Kotlin behave alike)

These are nondeterministic orders, which the corpus avoids:

- ~~**`importArchive` timestamps**~~ (fixed in both cores): imported entities now get creation times in archive
  order (`IMPORT_TIME_STEP` = 10 µs apart), so orders by `created_at, id` follow the original after an import;
  `s11_review_fixes` imports an archive with five connections and two child boards.
- **`Geometry.findSlot` near-scan:** it walks frames in dictionary order.
- **`moveItems(.board)`:** it iterates a `Set` of ids. (Since review round 2 each card is placed with the cards
  moved before it as obstacles, so they never share a slot; the order in which they take the slots still
  follows the input order of `items`.)
