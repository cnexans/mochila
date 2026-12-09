# Lienzo — mobile spec (stage 1, iPad + Android)

Status: approved scope, built AFTER the macOS build run finishes. Not part of the current macOS build/review.
Devices: the user's iPad (iPadOS) and Samsung Galaxy S26 Ultra (Android).
Base spec: docs/SPEC.md (data model, kinds, addressing, `.lienzo` format, acceptance criteria). This file only adds what differs.

## Shared rules
- Same data model and schema as macOS (boards, items, connections, assets, batches, changes, links, FTS), same IDs, versions,
  soft delete, actors, `.lienzo` format and addressing. A `.lienzo` file exported on any platform imports on all others.
- No CLI/MCP on mobile. Agents work through the Mac; their changes reach mobile only through `.lienzo` files (export/import) in stage 1.
  Mobile UI still shows agent authorship (purple highlight, Activity panel, undo batch) for changes that arrive with agent actors.
- UI language Spanish. Visual style per mockups, adapted to each platform (iPadOS conventions; Material 3 on Android).

## iPad app (iPadOS 17+)
- New target in App/project.yml: `LienzoPad` (iPadOS, SwiftUI + UIKit where needed), reusing the LienzoCore package unchanged.
- Library in the app's container (`Application Support/Lienzo`), `LIENZO_HOME` respected for tests.
- Canvas: pinch zoom, two-finger pan, drag cards, long-press context menu, Apple Pencil: tap/drag like a finger (free drawing is NOT in stage 1),
  hardware keyboard shortcuts identical to macOS, trackpad pointer hover states.
- Create: toolbar + double-tap empty space = note; paste; drag & drop from Files/Safari/Photos (Split View, Slide Over); Share Extension
  "Guardar en Lienzo" (URLs, images, text → chosen board).
- Navigation: sidebar (NavigationSplitView) board tree, breadcrumb, back, `[[` autocomplete, ref cards, "Este tablero" panel, Activity panel.
- Export/import `.lienzo` via share sheet and Files (document type + UTI `dev.lienzo.board`).
- Tests: XCUITest on iPad simulator (`-destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)'`) — runs headless in the
  simulator, does not take over the Mac. Core logic already covered by LienzoCore tests.

## Android app (Android 14+, target the S26 Ultra; works on any phone/tablet)
- Kotlin + Jetpack Compose, Material 3, in `android/` (Gradle, version catalog). Modules: `:core` (pure Kotlin/JVM + androidx.sqlite),
  `:app` (Compose UI), `:share` handled by intent filters in `:app`.
- `:core` is a Kotlin port of LienzoCore's storage + behavior: identical SQLite schema/migrations, id alphabet, versions, batches,
  changes, links index, wiki links, addressing, placement, `.lienzo` import/export, markdown outline. Kotlin chosen over Swift-for-Android
  for first-class Compose/Android tooling.
- Parity guarantee: a shared conformance corpus `conformance/` (JSON fixtures: initial state + ops/plan → expected snapshot, addressing
  cases, placement cases, `.lienzo` samples) run by BOTH Swift tests (LienzoCoreTests) and Kotlin tests (`:core:test`). Any behavior change
  updates the corpus first.
- Canvas (Compose): pinch zoom, two-finger pan, drag cards, long-press menu, double-tap = note; S Pen works as pointer (hover preview
  where supported). Edge-to-edge, large-screen/foldable friendly layouts (adaptive navigation: rail/drawer for board tree).
- Create: FAB + toolbar, paste, Android share target "Guardar en Lienzo" (text, URLs incl. YouTube, images), photo picker, open `.lienzo`
  files (intent filter, mime `application/vnd.lienzo+json`).
- Rich cards: link previews (OkHttp/Jsoup or simple OG parser), YouTube thumbnail + open in YouTube app / inline player (IFrame in WebView),
  images (Coil). Wiki links, refs, Activity panel, "Este tablero", search.
- Tests: JVM unit tests for `:core` (+ conformance corpus), Compose UI tests + instrumented e2e on an emulator (Pixel/Galaxy-like AVD,
  API 35+) via `./gradlew connectedCheck`; headless emulator in `make e2e-android`.

## No device sync in stage 1 (decided)
There is NO sync between devices in stage 1: each device has its own independent local library. Content moves between Mac, iPad and
Android only by exporting/importing `.lienzo` files (share sheet, Files, AirDrop, Quick Share). Device sync arrives in stage 2 with the
backup server (Supabase), using the per-element version model already in the schema. Do not build any sync endpoint, pairing or
networking for sync in stage 1.

## Mobile acceptance criteria (added to stage 1)
13. iPad: create, move, connect and edit cards with touch, Pencil and hardware keyboard; `[[` links and ref navigation work.
14. iPad: "Guardar en Lienzo" from Safari creates a link card in the chosen board.
15. Android (S26 Ultra): same canvas operations with touch and S Pen; share from Chrome/YouTube creates a link/video card.
16. A `.lienzo` exported on Mac imports identically on iPad and Android (and back), images included.
17. Conformance corpus passes 100% on Swift and Kotlin.

## Make targets (added)
`ipad` (build), `e2e-ipad` (XCUITest on simulator), `android` (assembleDebug), `e2e-android` (unit + connectedCheck on headless emulator),
`conformance` (both platforms). `e2e` runs everything except `e2e-ui` (macOS UI tests take over the mouse).
