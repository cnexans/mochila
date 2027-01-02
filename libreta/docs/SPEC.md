# Libreta — stage 1 spec

Status: approved scope (2026-12-08). RFC (Spanish, for the user): a private Claude artifact, not public
Mockups (5 artboards: iPad editor, new notebook, Android S Pen on black
paper, Mac library, Mac PDF with lasso). A local copy of the mockup sources is in `docs/mockups/` (HTML, open in a browser
for reference; they use a small runtime, read them as markup). Follow their layout, vocabulary and look.

Libreta is an open-source (MIT, © 2026 Carlos Nexans) GoodNotes-style notebook app for macOS 14+, iPadOS 17+ and
Android 14+ (primary devices: the user's iPad with Apple Pencil and a Samsung Galaxy S26 Ultra with S Pen). Handwriting
with pressure/tilt, typed text with Markdown and LaTeX, images, annotatable PDFs. UI language: Spanish.

Historical stage 1 baseline: local only. **No sync, no accounts, no network, no AI features** (no MCP/agents/skill, no generative features).
Version 0.2.0 adds personal-device sync over the local network, off until the user allows it; it is the only network
use of the Apple apps and is bounded by «Network policy for personal sync» at the end of this document.
The one exception, requested by the user on 2026-12-08: **"Escritura a texto"** (handwriting → typed text, like Apple Notes),
done with on-device platform recognizers only — see its section. Out of scope: iPhone, collaboration, audio recording,
hyperlinked planners, sticker store, infinite canvas, search inside handwriting that was not converted.

It reuses the ecosystem proven in the sibling app `../lienzo` (read-only reference; copy and adapt
code, never import from it or modify it): Swift package core + XcodeGen apps (macOS + iPad) + Kotlin/Compose Android with a
Kotlin port of the core, a shared conformance corpus run by both, Makefile with local e2e targets.

## Architecture

- `Package.swift` (swift-tools-version 5.10, platforms macOS 14 / iOS 17): library `LibretaCore`, executable `libreta`
  (CLI, swift-argument-parser), tests `LibretaCoreTests`, `LibretaCLITests`.
- `LibretaCore` uses only Foundation, SQLite3, CoreGraphics, ImageIO, CryptoKit, PDFKit-free CoreGraphics PDF (CGPDFDocument /
  CGContext PDF), JavaScriptCore (math typesetting). No AppKit/UIKit/SwiftUI.
- `App/project.yml` (XcodeGen): `Libreta` (macOS, SwiftUI + AppKit), `LibretaPad` (iPadOS, SwiftUI + UIKit), shared code in
  `App/Shared`, tests `LibretaTests`, `LibretaUITests`, `LibretaPadTests`, `LibretaPadUITests`. Document types: `.libreta`
  (UTI `dev.libreta.notebook`, mime `application/vnd.libreta+json`) and PDF import.
- `android/` Gradle (version catalog): `:core` (pure Kotlin/JVM port of LibretaCore + androidx.sqlite / bundled SQLite as in
  Lienzo), `:app` (Compose Material 3). Intent filters: open/share `.libreta`, PDF, images.
- `conformance/`: JSON fixtures (input → expected output) run by Swift `ConformanceTests` and Kotlin `:core:test` (+ an
  on-device run). Every behavior that both cores implement is pinned here first.
- CLI `libreta` (macOS only, not for agents): `libreta list|show|new|mv|rm|restore|import|export|render|undo-log --json`, used by tests and
  power users. Exit codes like Lienzo's (0 ok, 2 usage, 3 not found, 4 invalid input, 5 io).
- Library location: macOS/iPad `Application Support/Libreta`, Android `filesDir/libreta`; `LIBRETA_HOME` overrides (tests always
  use a temp dir). SQLite WAL, `PRAGMA foreign_keys=ON`, migrations versioned, `integrity_check` in tests.

## Data model

Coordinates: PDF points (1/72 in) of the page's paper, origin top-left, y down. A4 = 595.28 × 841.89, Letter = 612 × 792,
A5 = 419.53 × 595.28, Legal = 612 × 1008; landscape swaps. Imported PDF pages keep their MediaBox size (rotation applied).

Tables (ids: 16-char base32 random like Lienzo; timestamps ms UTC):
- `folders(id, parent_id NULL, title, sort_key, created_at, updated_at, deleted_at NULL)`
- `notebooks(id, folder_id NULL, title, cover_json, default_paper_json, favorite, sort_key, created_at, updated_at,
  opened_at, deleted_at NULL, last_page_id)`
- `pages(id, notebook_id, sort_key, paper_json, background_json, bookmarked, created_at, updated_at, deleted_at NULL)`
- `elements(id, page_id, kind, z_key, data_json, stroke_blob NULL, created_at, updated_at)` — kind ∈ stroke|text|image
- `assets(id = sha256 hex, mime, byte_size, width, height, page_count, created_at)` + files under `assets/aa/<sha256>`
- `search_fts` (FTS5: notebook titles, text element plain text, PDF page text) — external content, kept in sync by the writer
- Sort keys: fractional indexing strings (base-62, like Figma's), so reorder = one row update.
- Soft delete for notebooks/pages/folders → Papelera, purged after 30 days (on launch), restorable.

`cover_json`: `{design, color, showTitle, imageAssetId?}` — design ∈ the 16 ids below (+ `photo`, `none`).
`paper_json`: `{template, color, size, orientation, margin: bool, width, height}`.
`background_json`: `null | {kind:"pdf", assetId, pageIndex} | {kind:"image", assetId}`.

Elements:
- **stroke**: `data_json {tool, color:"#RRGGBBAA", width, shape?:{kind, params}}`; `stroke_blob` = points. Bounding box columns
  `min_x,min_y,max_x,max_y` for hit-testing and culling.
- **text**: `{frame:{x,y,w,h}, markdown, mode:"markdown"|"plain", font:"system"|"serif"|"mono"|"hand", size, color, align,
  math:[{tex, display, svg, width, height, depth}]}` — `math` caches typeset formulas (see Math).
- **image**: `{frame, rotation (deg), crop:{x,y,w,h} in image px, assetId}`.

Stroke point encoding (versioned, identical in both cores — conformance): header `LBS1`, u32 count, then per point
zig-zag varint deltas of x,y in 1/20 pt, pressure u8 (0–255), tilt u8 (0–90° → 0–255), azimuth u8 (0–360°), Δt varint ms.
Pressure absent (mouse/finger) = 128 and a flag bit.

Undo/redo: per open notebook, unlimited in session, operation-based (`OperationLog` in core: add/remove/transform/recolor/
restyle elements, page ops, paper change). Every op is persisted immediately (autosave); undo writes the inverse op. A
gesture = one undo step (a lasso drag = one step).

## Ink (in the core, identical Swift/Kotlin)

Pipeline per stroke: input points → (live) stabilization → smoothing → outline polygon by tool → render. The algorithm is a
deterministic perfect-freehand-style outline (streamline, thinning by pressure, start/end taper, rounded caps), double
precision, no platform-specific math beyond IEEE + `sin/cos/atan2/sqrt/hypot`. Conformance compares outlines rounded to
0.01 pt with tolerance 0.02 pt, over recorded strokes (real Pencil/S Pen samples captured during development + synthetic).

| Tool (`tool`) | Look | Pressure | Tilt / roll |
| --- | --- | --- | --- |
| `ballpoint` Bolígrafo | near-constant width, opaque | ±15 % width | — |
| `fountain` Pluma | variable width, tapered ends | 0.4×–1.6× width | — |
| `pencil` Lápiz | grain texture (procedural hash noise defined in core), graphite default | opacity 35–100 % | tilt widens up to 3× and lightens (shading) |
| `marker` Marcador | thick, opaque, round tip | ±10 % width | — |
| `highlighter` Resaltador | chisel tip, alpha 0.35, drawn below all ink (multiply), optional straight-line mode | — | Pencil Pro barrel roll rotates the chisel |

Widths: 3 presets per tool + slider (0.2–24 pt). Colors: 12-color palette, custom (HSB + hex), recent/favorites; "favorite
pens" = saved tool+color+width presets shown in the toolbar. Default ink is black, white on Negra paper.

Eraser: `stroke` (removes whole strokes touched), `precise` (splits strokes: the core computes the remaining sub-strokes),
`highlighter-only`; sizes S/M/L.

**Lasso (key feature, user priority):** selects ANY element of the page — strokes, highlighter, shapes, text boxes (with
their math), images — in one mixed selection. Modes: free-form lasso (default) and rectangular; tap on a text box or image
selects it directly (outside the lasso tool too); a type filter in the lasso options (Trazos, Resaltador, Texto, Imágenes;
all on by default); "Seleccionar todo" on the page. Containment: a stroke is selected when ≥ 50 % of its points are inside
or its outline crosses the lasso edge; a text box or image when its frame's center is inside or ≥ 50 % of its area is.
The selection shows a bounding box with scale handles and a rotate handle, live preview while dragging, and a menu:
Color, Grosor, Copiar, Cortar, Duplicar, Convertir a texto (when it contains handwriting), Captura (copy as PNG),
Eliminar. Move/scale/rotate keep text crisp (text boxes scale their font size; images their frame; strokes transform
points and scale width). Drag a selection onto another page (thumbnail or scroll) to move it; copy/paste works across pages
and notebooks (in-app pasteboard type with full fidelity + PNG for other apps). Every lasso gesture is one undo step.
Keyboard on Mac/iPad: ⌘A select all, arrows nudge 1 pt (⇧ 10 pt), ⌫ delete, ⌘C/⌘X/⌘V/⌘D. Shapes: draw-and-hold 0.5 s (or the Formas tool) fits line, arrow,
rectangle, ellipse/circle, triangle, polygon (deterministic geometric fitting with thresholds pinned in conformance — not ML).

Input:
- iPad: Pencil draws; fingers pan/zoom (palm rejection) once a Pencil touch was seen; setting "Dibujar con el dedo".
  Coalesced + predicted touches; double-tap / squeeze follows `UIPencilInteraction.preferredTapAction` (switch to eraser /
  previous tool); hover (UIHoverGestureRecognizer, M2+) shows a tip cursor with tool color/width; two-finger tap = undo,
  three-finger tap = redo.
- Android: `TOOL_TYPE_STYLUS` draws, `TOOL_TYPE_ERASER` and stylus with primary button held = eraser, fingers pan/zoom;
  `MotionEvent` historical points, pressure, tilt (AXIS_TILT), orientation; low-latency front-buffered rendering
  (`androidx.graphics:graphics-core` `CanvasFrontBufferedRenderer`) + `androidx.input` `MotionEventPredictor`; hover cursor.
- Mac: mouse/trackpad draw; tablet pressure/tilt from NSEvent (Wacom) when present.
- Latency: wet ink rendered on the next frame after the input event (120 Hz on ProMotion / S26 Ultra); a probe measures
  input→present on Mac and iPad simulator, Android via frame metrics (informational in `make perf-ui`).

Rendering: pages render from a display list produced by the core (`PageRenderer.displayList(page)` → paper geometry, PDF
background ref, strokes as filled paths with paint, text boxes, images, math SVG paths). Each platform draws the display
list (CoreGraphics / Android Canvas). Tile + cache rasterized pages; strokes already committed are cached per page so live
inking only draws the wet stroke.

## Escritura a texto (handwriting → typed text, added 2026-12-08, user priority)

Like Apple Notes: what you write with the Pencil / S Pen becomes editable typed text. Two ways in, one result (a normal
text element, Markdown-capable, editable with keyboard afterwards; one undo step restores the ink):
1. **Mode "Escritura a texto"** (toolbar tool, icon "A + pen"): write anywhere on the page; after a pause of 0.8 s, or when the
   pen starts a new line/region, the pending ink is recognized and replaced in place by a text box: baseline and position
   follow the handwriting, font size ≈ the handwriting's x-height mapped to the nearest size step, snapped to ruled lines
   when the paper is ruled. While recognizing, the ink stays visible with a subtle shimmer; on failure it stays as ink and a
   non-blocking message says so. Writing into an existing text box with this mode appends at that point.
   Gestures in this mode: scratch-out over typed words deletes them; a vertical line between letters splits/joins (best
   effort, documented).
2. **Lasso → "Convertir a texto"** on selected handwriting: a small sheet shows the recognized text, editable, with "Reemplazar
   tinta" (default) or "Mantener tinta y añadir texto debajo"; Aceptar inserts the text box at the selection's top-left.
Also, inside any text box being edited, the platform's native stylus handwriting works: **Scribble** on iPad (UITextView /
SwiftUI text input with `UIScribbleInteraction` enabled) and **stylus handwriting** on Android (Compose text fields with
stylus handwriting enabled, Android 14+, plus Samsung's S Pen to text through the keyboard).

Recognition engines (on-device only, never a cloud API):
- **Mac and iPad:** Vision `VNRecognizeTextRequest` (`.accurate`, `recognitionLanguages` ["es-ES", "en-US"], language
  correction on) over the selected strokes rasterized at 3× on white (ink in black, highlighter excluded), line grouping
  from the core (clusters strokes into lines/words by geometry). Works offline.
- **Android:** ML Kit **Digital Ink Recognition** (stroke-based, uses the raw points + timestamps; model "es" plus "en"),
  far better than OCR for handwriting. Its model (~20 MB) is downloaded ONCE after explicit consent: the first use shows
  "Para convertir escritura en texto, Libreta necesita descargar el modelo de escritura en español (20 MB). Después
  funciona sin conexión." [Descargar] [Ahora no]. This download requires separate consent and a dedicated network test. Without the model, the tool explains how to get it; Samsung's S Pen to text in text fields keeps working.
- The core provides the shared pieces (so behavior matches): grouping of strokes into lines, ordering, the "replace ink
  with text" operation (one OperationLog step), font-size/baseline/position mapping, scratch-out detection over typed text.
  Conformance covers grouping and placement; recognition itself is platform-specific.
- Tests: handwriting fixtures generated from a public-domain single-stroke font (Hershey script) with natural jitter and
  pressure, for Spanish phrases ("hola mundo", "ecuación de segundo grado", "mañana a las 10"); Mac/iPad tests assert Vision
  returns the phrase (case/accents insensitive ≥ 90 % character accuracy); Android instrumented tests on the emulator may
  download the ML Kit model once (allowed network exception for tests) and assert the same; offline behavior tested.

## Paper (templates and colors, geometry from the core)

16 templates × 4 colors × 4 sizes × 2 orientations; changing paper never moves content. Geometry (mm converted to pt):

| template | geometry |
| --- | --- |
| `blank` | none |
| `ruled-narrow` / `ruled-medium` / `ruled-wide` | lines every 6 / 7.1 / 8.7 mm, first line 25 mm from top, last ≥ 12 mm from bottom; optional margin line 25 mm from left |
| `grid-5` | 5 mm grid, full page, aligned to a centered origin |
| `grid-10` | 10 mm grid + faint 5 mm subdivision |
| `dots` | dots every 5 mm, radius 0.35 pt |
| `cornell` | cue column 63 mm, summary area bottom 50 mm, header 25 mm |
| `staff` | 10 five-line staves per portrait page (line gap 2 mm), evenly distributed |
| `isometric` | dots on a triangular lattice, 5 mm spacing |
| `flashcards` «Fichas» | cut lines for 2 × 4 cards (portrait) or 3 × 3 (landscape); a heading line 14 mm below each card's top, inset 6 mm |
| `columns-2` / `columns-3` | the rules of `ruled-medium`, with 1 / 2 column lines at equal widths from y = 25 mm to the foot |
| `legal-pad` «Bloc legal» | the rules of `ruled-wide`, with a double margin line at 31.75 and 33.25 mm, full height |
| `calligraphy` «Caligrafía» | groups every 28 mm from y = 20 mm: ascender, waist (+9 mm), baseline (+6), descender (+9), with 35° slant guides every 10 mm; 15 mm side margins |
| `guitar-tab` «Tablatura» | 8 six-line systems portrait, 5 landscape (line gap 3 mm), distributed like `staff` |

The pickers group them (`PaperGroup`): **Esenciales** (`blank`, `ruled-*`, `grid-*`, `dots`, `isometric`, `flashcards`),
**Escritura** (`cornell`, `columns-*`, `legal-pad`, `calligraphy`) and **Música** (`staff`, `guitar-tab`). No paper has text
yet. The optional margin line is for `ruled-*` only. Typed and converted text snaps to the rules of `ruled-*`, `columns-*`
and `legal-pad`.

**Papers and earlier versions.** The last six are second-generation (2027-01): earlier versions cannot draw them, and no
version turns an unknown template into blank paper. A `.libreta` whose default paper or a page uses one is written as
version 3 (any other, still version 1; version 2 was never released and is refused), so an earlier Libreta says «El archivo
.libreta es de una versión más nueva (3)». In sync, those notebooks and pages travel as `libreta.notebook.v2` and
`libreta.page.v2`: an earlier version refuses only that notebook, with «Actualización necesaria», and receives it after the
update. A library is not portable backwards: an older app or CLI that opens one holding such papers fails to read them.

| color | paper | lines | margin | default ink |
| --- | --- | --- | --- | --- |
| `white` | #FFFFFF | #C9D3E0 | #E8A3A0 | #1C1C1E |
| `organic` (Orgánica: natural ivory, unbleached) | #F5EFE0 | #D9CBB0 | #E3A6A0 | #1C1C1E |
| `yellow` (legal) | #FFF3C2 | #A9C1DD | #D9534F | #1C1C1E |
| `black` | #1F1F21 | #4A4A4E | #7A3B3B | #F5F5F5 |

## Covers

16 designs, vector-defined in the core (shapes + palette → display list), each with a color variant set: `classic-*`
(6 solid hardcovers with spine shading and optional elastic band: green #2F4A3A, blue #23395B, red #8E2C2C, mustard
#C99A2E, gray #4A4A4F, pink #D99AA5), `linen`, `kraft`, `leather` (stitched border), `geometric`, `waves`, `dots`,
`stripes`, `terrazzo`, `gingham`, `gradient`; plus `photo` (own image) and `none`. Title label on the cover, toggle.
Look per the NewNotebook / Library mockups. Patterns must be deterministic (seeded) so both platforms draw the same.

## Text, Markdown, Math

- Text tool: tap to create a text box, type with keyboard (hardware or on-screen). Markdown (CommonMark subset like Lienzo's
  notes: headings, bold, italic, strike, lists, task lists, quotes, inline/code blocks, tables, links) rendered when not editing;
  "Texto simple" mode. Fonts bundled (OFL): system, Source Serif 4, JetBrains Mono, Caveat ("Manuscrita"). Size, color, align.
- Math: `$…$` inline, `$$…$$` display, and a "Fórmula" button inserting a `$$ $$` box. Typeset with **MathJax 3** (Apache-2.0)
  TeX → SVG (paths, no fonts needed), vendored as one prebuilt JS bundle in `shared/mathjax/` (built once with npm from
  `mathjax-full` using the liteAdaptor; commit the bundle + its license; record the exact version). Run headless: Swift
  `JavaScriptCore`, Android `androidx.javascriptengine` (fallback: hidden WebView). The SVG is cached in the element (`math`),
  so rendering never needs the engine and looks identical everywhere; PDF export draws it as vector paths. Errors: show the
  TeX source in red with MathJax's message. Conformance: tex → svg goldens (both engines run the same bundle).
- Search indexes plain text (Markdown stripped, TeX kept).

## Images

Insert from Photos/gallery, Files, camera (iPad/Android), paste, drag & drop. Stored once per sha256, longest side ≤ 4096 px,
HEIC → JPEG 0.9, PNG keeps alpha. Move/scale/rotate/crop/delete via lasso or direct manipulation. Decode guards: refuse
> 100 Mpx, > 50 MB.

## PDF

- Import: new notebook from PDF (title = PDF title or file name; cover = first page thumbnail style `photo`) or insert pages into
  a notebook (after current / at end). Each page = a page whose background is `{pdf, assetId, pageIndex}`; size from the PDF.
  Limits: 2000 pages, 500 MB; encrypted PDFs → clear Spanish error. Mac/iPad draw backgrounds as vectors (CGPDFPage);
  Android rasterizes with `PdfRenderer` at the current zoom (tiled, cached). PDF text goes into search (Apple: CGPDF text via
  core extractor; Kotlin: port of Lienzo's PdfReader text extraction) — same text in both cores (conformance on fixtures).
- Hardening (reuse Lienzo's lessons): bounded parsing, decompression bombs, CMap caps, operator caps, deadlines.
- Export: PDF of a page / range / whole notebook with vector strokes, selectable text, vector math; PDF backgrounds embedded
  as vector on Apple, high-res raster (300 dpi) on Android. PNG/JPEG of a page. Share sheet on all platforms.

## `.libreta` exchange format

One JSON file: `{format:"libreta", version:1, notebook:{…}, pages:[…], elements:[…], assets:[{id, mime, data(base64)}]}`,
keys sorted, deterministic order (pages by sort_key, elements by z_key, assets by first use), strokes as base64 of the
point blob. Exporting the same notebook gives byte-identical files on all platforms (conformance + cross-platform tests).
Import creates a new notebook (new ids, mapping kept stable for elements referencing assets); verifies sha256 of assets;
rejects malformed input with Spanish errors; size caps like Lienzo's archive import.

## UI (per mockups)

- Library: covers grid (title, date, page count), folders (nested), Favoritas, Recientes, Papelera (restore / delete forever),
  sort (modified, created, name), search (titles, typed text, PDF text; results with page thumbnails, open at page), "+ Nueva"
  (libreta, carpeta, importar PDF, importar .libreta), context menu (renombrar, cambiar portada, duplicar, mover, exportar,
  favorita, eliminar).
- New notebook sheet: live preview (cover + first page), title, 16 covers + color + photo, template (16, in sections), paper color (4),
  size (A4, Carta, A5, Legal), orientation. Default: classic green cover, ruled-medium, organic, A4 portrait.
- Editor: top bar (volver, título, "Página n de N", deshacer, rehacer, miniaturas, buscar, añadir página, exportar, más);
  tool bar (mano, bolígrafo, pluma, lápiz, marcador, resaltador, goma, lazo, escritura a texto, formas, texto, fórmula, imagen) + contextual row
  (3 widths, favorite colors, palette); vertical continuous scroll (pages stacked, gap 16 pt), zoom 25–800 % (pinch,
  ⌘+/⌘−/⌘0, fit width/page); page add (template picker), duplicate, delete, reorder, bookmark, change paper (page / selected /
  all).
- **Mano** (hand tool, added 2026-12-11 at the user's request: "no puedes navegar un PDF con el lápiz"): first tool in
  the tool bar, icon a hand (SF Symbol `hand.raised` / Material `PanTool`), label «Mano», accessibility «Mano: desplazar y
  ampliar». While it is the tool, EVERY pointer (Apple Pencil, S Pen, finger, mouse/trackpad drag) only navigates: drag
  scrolls the continuous page stack in both axes with the platform's normal momentum and edge bounce, pinch zooms (same
  25–800 % limits), double tap does the normal zoom toggle if the platform has one. It never creates, selects, moves or
  edits anything (no ink, no lasso, no text box on tap, no hover nib; tapping an element does nothing). It has no
  contextual row. It is a normal tool for persistence (remembered per app like the others), Pencil double tap /
  squeeze "previous tool" and the S Pen button. Mac/iPad keyboard: holding Space switches to Mano temporarily and
  releasing it returns to the previous tool (no single-letter shortcut: H is the highlighter). On Mac the cursor is
  an open hand, closed while dragging.
- Thumbnails: sidebar on Mac/iPad, bottom sheet / side rail (large screens) on Android; drag reorder, multi-select.
- Mac shortcuts: B ballpoint, F fountain, P pencil, M marker, H highlighter, E eraser, L lasso, T text, ⌘Z / ⇧⌘Z, ⌘C/⌘V,
  ⌫ deletes selection, ⌘F search, ←/→ pages. iPad: same with hardware keyboard.
- Android: edge-to-edge (handle IME insets correctly — see Lienzo's consumeWindowInsets fix), foldable/large-screen adaptive,
  S Pen, share target "Libreta" (images, PDF, .libreta).
- App light/dark theme; paper colors independent of theme. Accessibility labels on all controls (Spanish), Dynamic Type for
  chrome.

## Acceptance criteria (stage 1)

1. Create a notebook with chosen cover and paper; it appears in the library with that cover (Mac, iPad, Android).
2. The 5 tools draw with pressure/tilt; after relaunch strokes are identical (point blobs byte-equal).
3. Stroke outlines, paper geometry, covers, shape fitting, `.libreta` and math SVG match between Swift and Kotlin: conformance 100 %.
4. Palm rejection: with Pencil/S Pen active, finger touches don't ink; two fingers pan and zoom.
5. Stroke eraser and precise eraser (splits strokes) work. The lasso (free-form and rectangular, plus tap-select) selects any
   mix of strokes, highlighter, text boxes, math and images, and moves, scales, rotates, recolors, copies/pastes (also to
   another page/notebook), duplicates and deletes them; each action undoes/redoes as one step.
6. Draw-and-hold converts to line, arrow, rectangle, ellipse, triangle (recorded fixtures).
7. Keyboard text with Markdown rendering; `$…$` and `$$…$$` typeset offline; a TeX error shows its message. **Escritura a
   texto:** handwriting fixtures convert to the expected Spanish text (≥ 90 % character accuracy) both in the mode and via
   lasso "Convertir a texto", placed where written, undoable to the ink; Scribble (iPad) / stylus handwriting (Android) works
   inside text boxes.
8. Images insert, move, scale, rotate, crop; persist; travel inside `.libreta`.
9. A 100-page PDF imports in < 10 s on the Mac, is annotated, and exports to PDF with vector annotations and selectable text.
10. A `.libreta` exported on one platform imports identically on the other two (assets included).
11. All 512 paper combinations render from core geometry; changing paper of a page or a whole notebook keeps content in place.
12. Performance: a page with 2000 strokes pans/zooms with p95 frame ≤ 33 ms; a 300-page notebook opens in < 1 s; wet ink on the
    next frame (informational probe in `make perf-ui`).
13. Library: folders, move, rename, duplicate, favorites, trash with restore, search over titles, text and PDF text.
14. Durability: kill -9 while inking never corrupts the DB (`integrity_check` ok) and keeps every committed stroke.
15. With radios disabled, local editing works without requests. Without sync consent the apps open no socket, listener
    or Bonjour browser and the library gets no `mochila_sync_*` tables (LibretaTests/NoNetworkTests, SyncConsentTests,
    LibretaPadTests/NoNetworkPadTests). The exceptions are listed in «Network policy for personal sync» and tested there.

## Tests and Make targets

Same shape as Lienzo: `build`, `test` (swift test), `app`, `app-test`, `ui-build`, `e2e-noui` (core + CLI + conformance +
durability + perf), `e2e-ui` (macOS XCUITest, takes the GUI), `perf-ui` (informational), `ipad`, `e2e-ipad` (simulator
`iPad Pro 11-inch (M5)`, finger-drawing mode; Pencil pressure covered by core tests with recorded samples), `android`,
`e2e-android` (unit + connectedCheck on the headless AVD `libreta_e2e`, emulator port 5584; injected stylus MotionEvents
with pressure, tilt and button), `conformance`, `install` (app to ~/Applications, CLI to ~/.local/bin), `e2e` = everything
except GUI-taking targets. Cross-platform `.libreta` round trips between the Swift CLI and the emulator, as in Lienzo.
GUI-taking test runs hold the lock `/private/tmp/lienzo-ui.lock` (shared with Lienzo: one GUI).

Licenses: MIT for Libreta; `THIRD_PARTY_NOTICES.md` lists MathJax (Apache-2.0), fonts (OFL-1.1), and anything else bundled.
README in Spanish: what it is, screenshots later, build/install per platform, license.

## Stage 2 (tentative idea — do NOT build now): Google Drive backup on Android
Decided by the user on 2026-12-10. WhatsApp-style, serverless backup: notebooks (with their pages, ink, PDFs and images) are saved as `.libreta` archives in the user's
own Google Drive, so a new phone or a reinstall can get them back. This is backup, not sync: no live merging between devices.
- **Where**: the hidden app folder of the user's Drive (Drive API v3 `appDataFolder`, scope `drive.appdata`). The user
  doesn't see or edit the files there, they don't count as normal documents, and only Libreta can read them. No server of
  ours is involved; the data never leaves the user's Google account.
- **Sign-in**: «Respaldar en Google Drive» in Settings → Google account chooser (Credential Manager +
  `AuthorizationClient`, scope `drive.appdata` only). Needs a Google Cloud project with an Android OAuth client (package
  name + signing certificate SHA-1); a public release may need Google's OAuth app verification.
- **What**: one `.libreta` per notebook (the existing deterministic export, assets included) plus `manifest.json`
  (id, title, sha256, size, updated_at, device name, app version). Only notebooks whose sha256 changed are uploaded.
  Deleted notebooks stay in the backup for 30 days (like the trash), then are removed.
- **When**: no fixed schedule. A one-time background upload is queued (WorkManager, network constraint) a few minutes
  after changes stop and when the app goes to the background; plus «Respaldar ahora». Options: «Solo con Wi-Fi» (default
  on), «Incluir PDFs e imágenes» (default on). Shows the last backup time, size and account; failures show a quiet notice,
  never a blocking dialog.
- **Restore**: offered on first launch when a backup exists for the signed-in account, and in Settings → «Restaurar
  desde Google Drive»: lists backups by device and date, restores all or chosen notebooks through the normal `.libreta`
  import (same ids → existing notebooks are replaced only after confirmation).
- **Privacy**: Drive consent authorizes backup alone. «Desactivar respaldo»
  signs out and offers to delete the Drive copy. Optional later: password-encrypted backups (as WhatsApp's).
- **Apple (Mac, iPad)**: not in this stage (user decision). iCloud needs a paid Apple Developer account; until then
  Apple devices keep using manual `.libreta` export/import.
- **Tests**: a fake Drive (in-memory implementation of the same interface) for unit and instrumented tests; no test
  ever talks to a real Google account.

## Receiving notes from Lecturas (added 2026-12-11)

Lecturas (`../lecturas`, the third Mochila app: an offline PDF/EPUB library and reader; its contract is
`../lecturas/docs/SPEC.md` «Libreta integration») sends the notes of a book to Libreta, and all of them must land in
**one notebook per book, «Notas — <Título>», created the first time and growing at the end** (Lecturas RFC, approved by
the user on 2026-12-11). Lecturas writes an ordinary `.libreta` file (format 1) with one extra top-level object,
`append`, and hands it to Libreta with the platform's mechanism. This section specifies what Libreta does with it.
It is additive: every existing `.libreta` file and every existing library keeps working exactly as before.

### The `append` object

An optional top-level key of the `.libreta` JSON, next to `format`, `version`, `notebook`, `pages`, `elements` and
`assets`. The file stays `version: 1` (readers ignore unknown top-level keys: a Libreta without this change imports
such a file as a new notebook titled with `notebook.title`, which Lecturas also sets to «Notas — <Título>», so an old
Libreta degrades gracefully). Libreta's app and CLI never write `append`: `exportNotebook` output is unchanged. The
writer that can add it, `LibretaArchive.exportPages(…, append:)` («Core additions for Lecturas», A11), is library API
for sending apps and is never called by Libreta's app or CLI.

```json
"append": {
  "notebookKey": "lecturas-book:9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08",
  "title": "Notas — Física universitaria, vol. 2",
  "source": "Lecturas",
  "items": [{"pageId": "<id of a page in pages[]>", "key": "sheet:k3x9…:5be1c0a93f2e4d71"}, …]
}
```

- `notebookKey` (required): the stable identity of the destination notebook, chosen by the sender; 1–200 characters of
  `A–Z a–z 0–9 . _ : @ -`. Lecturas uses `lecturas-book:<sha256 of the book file>`.
- `title` (required): the title for the notebook **when it has to be created** (sanitized like any notebook title:
  control and space runs collapsed, trimmed, ≤ 200 code points; empty → `notebook.title`, then «Sin título»). It
  never renames an existing notebook (the user may have renamed it).
- `source` (required): the sending app's display name, 1–64 characters, shown in messages.
- `items` (required): exactly one entry per page of `pages`, in the same order; `pageId` names that page; `key`
  identifies **that revision of that piece of content** for idempotency: 1–300 characters of the same set as
  `notebookKey`; keys unique within the file. Lecturas uses `sheet:<sheet id>:<16 hex of the sheet's content hash>`
  for notes sheets (a changed sheet has a new key, so it arrives as a new page), `page:<send id>` for «Enviar página
  actual».
- Unknown keys inside `append` are ignored (forward compatibility). Anything else malformed makes the whole import
  `invalid` with a Spanish message and writes nothing: «El archivo .libreta no es válido: append.notebookKey no es
  válido», «… append.items no coincide con las páginas del archivo», «… append.items tiene claves repetidas», «…
  append.items[3].key no es válida».

### What Libreta does (core: `LibretaStore.receiveArchive`)

`receiveArchive(fileURL:, folderId: nil) -> ArchiveReceiveResult {notebook, created: Bool, appendedPageIds: [String],
skippedCount: Int, source: String}` (Kotlin: `receiveArchive(file|input, folderId)` with the same result). It reads
and validates the file exactly as `importNotebook` does (streaming parser, every cap, every page, element and asset,
sha256 of the assets) plus the `append` rules, **before** writing anything; then, in one transaction:

1. **Find or create the notebook.** Look up `notebook_links` by `notebookKey`. If there is no link, or the linked
   notebook is in the Papelera (`deleted_at` not null), or it no longer exists, create a new notebook: title from
   `append.title`, cover and default paper from the file's `notebook`, in `folderId` (the library root by default),
   last in that folder, with a new id; and point the link at it (insert or replace). A trashed notebook is left in the
   Papelera untouched (restoring it later gives an ordinary notebook; the link stays on the new one). A notebook
   deleted forever drops its link and its received-items rows through foreign keys.
2. **Skip what already arrived.** Pages whose `items[].key` is already recorded in `received_items` for that notebook
   are skipped with their elements (idempotency: the same package delivered twice, or «send all» re-sending unchanged
   sheets, adds nothing). The record stays even if the user later deleted or trashed that page: a deliberate deletion
   is not undone by a re-send.
3. **Append, never replace.** The remaining pages are added **after the notebook's last live page**, in file order
   (sort keys `SortKey.between(last, nil)` successively), with new page and element ids, their elements' z keys and
   timestamps kept, assets stored once per sha256 (reusing assets the library already has), page text indexed for
   search. Existing pages and elements are never modified, moved or deleted; pages the user added meanwhile stay where
   they are (the new ones come after them).
4. **Record** one `received_items` row per appended page, and bump the notebook's `updated_at` (only when something
   was appended or created).

Receiving is not an operation of the undo log (like importing); the appended pages are ordinary pages afterwards
(delete, move, edit, undo of later edits). When every item was skipped nothing is written and the result has
`appendedPageIds = []`. The whole receive is one transaction: a failure leaves the library as it was. Two receives of
the same key at once are serialized by the store (`BEGIN IMMEDIATE`); the second one sees the first one's link and
records.

**Schema** (one new migration, `PRAGMA user_version` + 1; `conformance/schema.json` re-recorded and reviewed):

```sql
CREATE TABLE notebook_links (
  key TEXT PRIMARY KEY,
  notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
  source TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL);
CREATE INDEX notebook_links_notebook ON notebook_links(notebook_id);
CREATE TABLE received_items (
  notebook_id TEXT NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
  item_key TEXT NOT NULL,
  page_id TEXT NULL REFERENCES pages(id) ON DELETE SET NULL,
  received_at INTEGER NOT NULL,
  PRIMARY KEY (notebook_id, item_key));
```

Older libraries migrate on open (both tables empty). Duplicating a linked notebook does not copy its link; exporting
it writes a `.libreta` without `append` that carries the link (Implementation decisions, «The link when Libreta moves
to a new device»); importing that file elsewhere relinks the notebook when no live notebook holds the key, else it
is imported unlinked.
Renaming, moving, changing the cover or paper of a linked notebook, and editing or reordering its pages, keep the link.

**Dispatch.** A new entry point `LibretaStore.openArchive(fileURL:, folderId:)` (both cores) receives when the file has
an `append` object and imports (`importNotebook`) otherwise, returning which one it did; every place that opens a
`.libreta` from outside (the apps, the CLI) calls it instead of `importNotebook`. Restores and conformance keep
calling `importNotebook` (which ignores `append`).

### How each platform receives it

- **CLI**: `libreta import <file.libreta>` dispatches through `openArchive`. `--json` prints `{"notebook": {…},
  "received": {"created": bool, "appended": n, "skipped": m, "pages": [ids], "source": "Lecturas"}}` for a receive (the
  existing shape for a plain import); `--as-new` forces a plain import (ignores `append`). Human output: «Se creó
  «Notas — …» con n páginas de Lecturas», «Se agregaron n páginas de Lecturas a «Notas — …»», «Ya estaban en
  «Notas — …»: m páginas de Lecturas».
- **Mac**: Lecturas calls `NSWorkspace.open([file], withApplicationAt: <Libreta.app>)` (bundle id
  `dev.libreta.Libreta`); Finder «Abrir con → Libreta» and double click do the same. `AppModel.open(urls:)` calls
  `openArchive`, then opens the notebook at the **first appended page** (or at its last page when nothing was
  appended) and shows a confirmation banner with the CLI's wording. If the notebook is already open in a window, that
  window reloads its pages (it already reloads changes from other processes).
- **iPad**: Lecturas presents the open-in menu for the type `dev.libreta.notebook`; the user picks Libreta («Abrir en
  Libreta» / «Copiar en Libreta»), Files and AirDrop work the same. `onOpenURL` → `AppModel.open(urls:)` (security
  scoped access) → `openArchive`, same navigation and banner.
- **Android**: Lecturas sends an explicit `Intent(ACTION_VIEW)` with `setPackage("dev.libreta.app")`, a `content://`
  URI from its `FileProvider`, type `application/vnd.libreta+json` and `FLAG_GRANT_READ_URI_PERMISSION`. The existing
  VIEW intent filter already matches it (no manifest change); `Documents.kt` streams the URI into the core's
  `openArchive` (it no longer calls `importNotebook` directly), then the app opens the notebook at the first appended
  page with a snackbar in the same wording. SEND («Compartir → Libreta») with such a file behaves the same.
- Errors use the existing paths (Spanish message, nothing written). A newer `version` than Libreta knows is refused as
  today.

### Acceptance criteria (receiving from Lecturas)

| Id | Criterion | Tests |
| --- | --- | --- |
| LR1 | A package with key K and 2 pages, into a library without K, creates «Notas — X» (title from `append.title`) with those 2 pages, cover and paper from the file, linked to K. | `conformance/scenarios/receive.json` (both cores) + `archives/lecturas-*.libreta` (committed, written by hand-checked scripts in `conformance/`, not by Lecturas) |
| LR2 | Receiving the same file again appends nothing (`appended 0`, `skipped 2`) and writes nothing. | `receive.json`; `LibretaCLITests` |
| LR3 | A later package with 1 known key and 2 new ones appends only the 2 new pages, after every live page (including pages the user added meanwhile); no existing page or element changes (row images compared). A changed sheet (new key) arrives as a new page; the older one stays. | `receive.json` |
| LR4 | With the linked notebook in the Papelera, receiving creates a new notebook and relinks K; the trashed one is unchanged. After «Eliminar definitivamente», receiving creates a new one too. A user-deleted received page is not re-added by a re-send of the same key. | `receive.json` |
| LR5 | Backward compatibility: files without `append` import exactly as before (`archives/basic.libreta` round trip byte-identical, every existing scenario unchanged); `exportNotebook` never writes `append`; a library from before the migration opens and migrates. | existing conformance; `receive.json` export step; migration test from a committed pre-migration database |
| LR6 | Malformed `append` (bad key characters, too long, missing fields, item count or order not matching `pages`, unknown page id, repeated keys) is refused with the Spanish messages above and changes nothing. | `receive.json` (error steps) |
| LR7 | Every way in reaches `openArchive`: CLI `libreta import` (and `--as-new`), the Mac app opened with a file (logic test through `AppModel.open(urls:)` + one XCUITest opening a package with `open -a`), iPad `onOpenURL` (logic test), Android explicit VIEW intent with a `content://` URI from another package (instrumented test using a test-only provider) and SEND; each opens the notebook at the first appended page and shows the confirmation. | `LibretaCLITests`, `LibretaTests`, `LibretaUITests`, `LibretaPadTests`, Android `ReceiveTest` |
| LR8 | Swift and Kotlin receive identically (same notebook, pages, order, records), and a library written by one core is read by the other with its links. | conformance + Kotlin `CrossPlatformTest` with the Swift CLI |

Conformance additions: scenario steps `receiveArchive` (`archive` label or `file`; output: the result with ids
normalized) and `links` (lists `notebook_links` and `received_items`), documented in conformance/README.md; the
cross-app test with the real Lecturas CLI lives in Lecturas (`make e2e-libreta`). docs/CORE_API.md documents
`openArchive`, `receiveArchive`, `ArchiveReceiveResult` and the `append` object; the apps' notes (docs/APP_NOTES.md,
docs/ANDROID_NOTES.md) document the banner and navigation.

**Senders re-send everything (2026-12-11, spec review).** Lecturas puts **every non-empty sheet** of the book in each
«Enviar notas» package, each with its stable key `sheet:<id>:<hash16>`; Libreta's idempotent skipping (step 2) is what
makes only new or changed sheets arrive. So a notebook recreated after the linked one was trashed (LR4) receives all
current sheets, and a package whose import failed on the Libreta side is repaired by the next send. Nothing changes in
Libreta's behaviour; `receive.json` gets a step for it (a recreated notebook receiving 3 already-recorded keys of the
old notebook appends all 3, because `received_items` are per notebook).

## Core additions for Lecturas (added 2026-12-11)

Lecturas (`../lecturas/docs/SPEC.md` «Architecture», «Implementation decisions») reuses LibretaCore and the Kotlin
`dev.libreta.core` by path and needs the additions below. Rules for all of them: **additive** (every existing API,
output, conformance file and golden stays byte-identical unless a line below says otherwise); implemented in **both
cores with identical results**, pinned by new conformance files run by both runners (expected files recorded from the
Swift core, reviewed, never re-recorded to make Kotlin pass); documented in docs/CORE_API.md; Libreta's suites
(`make e2e-noui`, `conformance`, `android-core`) stay green. Libreta's apps and CLI do not call A0–A13 except where a
line says so. Bounds use the existing `PDFBudget` machinery and fail with Spanish errors, never crash or hang.

- **A0. Exposed for Lecturas (no behaviour change).** Swift: `@_spi(Lecturas) public` (Lecturas imports with
  `@_spi(Lecturas) import LibretaCore`) on `SQLiteDatabase`, `SQLValue`, `SQLRow` and the migration runner
  (`PRAGMA user_version` steps), `JSONReader`, `PDFImporter.open(_:limits:)`, `PDFImporter.inspect(document:)`, the
  `PDFBudget` queries and walkers, and the types A1–A13 need. Kotlin: the same set made `public` and marked with a new
  `@RequiresOptIn(level = ERROR) annotation class LibretaInternalApi`: `SqliteDatabase`, `PdfObj` (and subclasses),
  `PdfDocument` (`resolve`, `streamBytes`, the trailer and page-tree accessors), `PdfLexer`, `MemoryBudget`. Swift
  `package` access is not used (it does not cross packages); Kotlin `internal` does not cross a composite build.
- **A1. Limits as parameters.** `PDFLimits(maxBytes, maxPages)` and `ExtractionLimits(perPageSeconds,
  perDocumentSeconds, perPageCharacters, perDocumentCharacters)` accepted by `open`, `pageTexts` and A2/A3; the defaults
  are today's constants, so Libreta's outputs do not move. Lecturas passes 2 GiB / 10 000 pages / 2 s / 10 min /
  64 Ki / 32 Mi.
- **A2. Extraction session.** `PDFTextExtractor.session(document:limits:) -> PDFExtractionSession` with `pageCount`,
  `text(pageIndex) -> String`, `positioned(pageIndex) -> PositionedPageText`, `cancel()` / `isCancelled` (checked
  between operators). State is **per page**: parsed CMaps are cached per font object and the CMap byte/entry caps apply
  per font object (not per document); the character cap and the deadline apply per page, and the document budget is
  the sum the caller enforces. So a page's output depends only on the file and the page index, whatever the call order
  (tested by extracting forward, backward and in a seeded random order: identical results) and whether or not other
  pages were extracted first (resume after a relaunch, on-demand pages at reading time). `pageTexts` is unchanged.
  Invariant test: `session.text(i) == pageTexts[i]` for every page of every non-hostile PDF in Libreta's corpus; the
  hostile fixtures where the document-wide budget of `pageTexts` is exhausted are listed in `pdf/session.json` with
  both outputs.
- **A3. Positioned text** (`PositionedPageText {text, quads}`; `text == session.text(i)`; `quads[k]` is the quad of
  UTF-16 unit `k` as 8 numbers `[x1,y1,x2,y2,x3,y3,x4,y4]` = the glyph box's lower-left, lower-right, upper-right,
  upper-left corners in glyph space, mapped to displayed page space, or `null`). Geometry rules, identical in both
  cores:
  (a) glyph origin: `Trm = [Tfs·Th, 0, 0, Tfs, 0, Trise] × Tm × CTM`, with the full CTM (`cm`, the `q`/`Q` stack, Form
  XObject `/Matrix` and placement), then displayed page space: crop-box origin, `/Rotate` applied, y down, origin
  top-left (Libreta's convention).
  (b) advance width `w0` (thousandths of text space): simple fonts `/Widths[code − /FirstChar]`, else
  `/FontDescriptor /MissingWidth`; CID fonts `/W`, else `/DW` (default 1000); Type3 `/Widths` × `/FontMatrix[0]` × 1000;
  the standard 14 fonts without `/Widths` use built-in AFM widths by glyph name through the font's encoding (tables
  generated by a script from Adobe's Core14 AFM files into Swift and Kotlin source, committed; notice in
  THIRD_PARTY_NOTICES.md); anything else 500. `tx = (w0 ÷ 1000 × Tfs + Tc + Tw·[single-byte code 32]) × Th`.
  (c) box height: from `D` to `A` em, `A = /FontDescriptor /Ascent ÷ 1000`, `D = /Descent ÷ 1000` when both exist,
  `A > D` and `|A|, |D| ≤ 2`; else 0.8 and −0.2 (Type3: the `/FontBBox` through `/FontMatrix` when sane, else the
  same fallback). Vertical fonts (WMode 1): box x ∈ [−w0 ÷ 2000, w0 ÷ 2000], y ∈ [v − 1, v] with `v = DW2[0] ÷ 1000`
  (default 0.88), advance `/W2` per CID or `DW2[1]` (default −1000), downward.
  (d) a glyph whose ToUnicode (or encoding) yields n scalars has its box split along the baseline into n equal parts,
  one per scalar (ligatures: «ﬁ» → «f», «i»); both UTF-16 units of a surrogate pair carry their scalar's part.
  (e) the quads travel through `clean`: each kept unit keeps its quad; a collapsed whitespace run keeps the quad of
  its first unit; units the extractor inserts (word gaps, line breaks) are `null`; dropped units vanish with their
  quads; the per-page character cap truncates both equally.
  (f) every coordinate rounded to 0.01 (half away from zero), `-0` written as `0`.
  Tests: the invariant `positioned(i).text == text(i)` and `quads.count == text.utf16.count` over the whole corpus;
  `pdf/positioned.json` (fixtures: Helvetica without `/Widths`, TrueType with `/Widths`, CID with `/W`, Type3, a page
  rotated 90°, a cropped page, a `cm`-scaled Form XObject, `Ts` superscript, `Tz` 50 %, an `ﬁ` ligature, an astral
  character, a vertical CID font); a **geometry oracle** on the Mac: for every glyph of the horizontal fixtures the
  quad's horizontal extent is within 1 pt of PDFKit `PDFPage.characterBounds(at:)` and its vertical center within 2 pt,
  for ≥ 99 % of glyphs (the Kotlin quads equal the Swift ones byte for byte, so this covers both cores; on Android
  `PdfRenderer.Page.getTextContents()` is used as a second oracle only where SDK extension 13 is present, else skipped
  with a reason).
- **A4. `PDFOutline.read(document:)`** → `[OutlineEntry {title, pageIndex?, point?, level, children}]` from
  `/Outlines` (`/Dest` arrays, named destinations in `/Names /Dests` or `/Dests`, `/A` GoTo actions); ≤ 10 000
  entries, depth ≤ 16, cycles and repeated nodes cut, titles cleaned like page text (≤ 500 characters).
  `pdf/outline.json`.
- **A5. `PDFLinks.read(document:pageIndex:)`** → `[PDFLink {rect, target: .page(index, point?) | .uri(String) |
  .unsupported}]` from the page's `/Annots` `/Link` entries (`/Dest` or `/A` GoTo / URI / named), destination
  resolution shared with A4; ≤ 1 000 links per page, URIs ≤ 2 048 characters. Lecturas uses it on every platform (not
  PDFKit or `PdfRenderer`), so links behave the same on Android with minSdk 34. `pdf/links.json`.
- **A6. `PDFPageLabels.read(document:)`** → ranges `[{startIndex, style: D|R|r|A|a|none, prefix, first}]` from the
  catalog's `/PageLabels` number tree (≤ 10 000 ranges, depth ≤ 16, cycles cut, prefixes ≤ 32 characters cleaned
  like page text, `/St` ≥ 1) and `PDFPageLabels.label(ranges, pageIndex) -> String?` (Roman numerals up to 4 999, then
  decimal; letters A…Z, AA…ZZ, …). `pdf/labels.json`.
- **A7. `PDFMetadata.read(document:)`** → Info strings (`/Title /Author /Subject /Keywords /Creator /Producer` and the
  non-standard `/Publisher /ISBN`), catalog `/Lang`, and the catalog's `/Metadata` stream bytes (XMP, ≤ 4 MiB after
  decoding). `pdf/metadata.json`.
- **A8. `PDFPageFacts.facts(document:pageIndex:)`** → `{letters, images, largestImageCoverage}` (letters = Unicode L/N
  scalars of the page text; image XObjects through `Do` and inline `BI…EI`, also inside Form XObjects, placed by the
  CTM; area ∩ crop box ÷ crop-box area). `pdf/facts.json`.
- **A9. Kotlin random-access PDF source (prerequisite of every Lecturas Android PDF feature).** `PdfSource` with
  `PdfSource.file(path)` (a `FileChannel`, `Long` offsets, a bounded cache of 16 chunks of 256 KiB, no full read) and
  `PdfSource.bytes(array)`; `PdfLexer`, `PdfDocument` and the text extractor run on it, streams are decoded on demand
  within the existing budgets; `PdfComposer` takes sources instead of `List<ByteArray>`. Libreta's own import keeps its
  limits and results (conformance unchanged); `MemoryBudget.loadWhole` is no longer on any PDF path. Test: a synthetic
  PDF over 400 MB generated into a temp dir at test time (never committed) is opened, its outline, page 1 text and
  facts read, and one page composed, on a JVM with `-Xmx256m` (`android-core` large test, tagged so `make test` can
  skip it with `LIBRETA_SKIP_LARGE=1`).
- **A10. `PDFObjectIndex.read(source:)`** (Swift: a new, bounded reader, because CGPDF exposes neither object numbers
  nor raw bytes: classic xref tables, xref streams, object streams decoded with Flate through Compression, `/Prev`
  chains, hybrid files with `/XRefStm`; Kotlin: the existing parser through A0/A9) → trailer (`/Size /Root /Info /ID
  /Prev /Encrypt`), the last `startxref`, the kind of the last section (table, stream, hybrid), per page its object
  number, generation and decoded page dictionary (keys in source order) with its existing `/Annots`, and a `verified`
  flag: every offset used was checked to point at `n g obj`. Plus `PDFObjectWriter` (shared serializer: names, strings
  and numbers formatted exactly alike in both cores; numbers with LibretaCore's 0.01 formatter). Used by Lecturas'
  annotated-PDF writer. `pdf/objindex.json` (table, stream, hybrid, object-stream pages, broken offsets → not verified).
- **A11. Archive APIs for senders and mergers.** `LibretaArchive.exportPages(notebookId:pageIds:append:into:)`: a
  `.libreta` (format 1, canonical, same rules as `exportNotebook`) with only the given live pages and, when `append`
  is given, the top-level `append` object of «Receiving notes from Lecturas» (validated with the same rules before
  writing). `importNotebook(…, idPolicy: .fresh | .preserve | .keepWhenFree) -> ArchiveImportResult {…, idMap}`
  (`preservingIds:` stays as a synonym of `.fresh`/`.preserve`; `.keepWhenFree` keeps every id that is free and gives
  new ids to taken ones, returning the old → new map). `appendPages(fromArchive:into notebookId:idPolicy:)`: adds the
  archive's pages after the notebook's last live page (sort keys as `receiveArchive`, assets once per sha256), returns
  the id map; not an operation of the undo log. `scenarios/export_pages.json`, `scenarios/import_policy.json`.
- **A12. Permanent deletion without the Papelera.** `purgePages(ids)` and `purgeNotebook(id)`: delete at once (rows,
  search rows, unreferenced assets), with no trash step and no operation-log entry; refuse to remove a notebook's last
  live page through `purgePages` (use `purgeNotebook`). Lecturas uses them for its notes store, which has no Papelera.
  `scenarios/purge.json`.
- **A13. Operation log scope for embedded notebooks.** `OperationLog` sessions may be restricted to element operations
  (`OperationLog(session:, scope: .elementsOnly)`): page add / delete / move are then refused by the log (they are
  done directly by the embedding app), so undo can never add or remove pages behind the embedder's back. Libreta's own
  sessions keep the full scope.

Conformance additions (both runners): `pdf/session.json`, `pdf/positioned.json`, `pdf/outline.json`, `pdf/links.json`,
`pdf/labels.json`, `pdf/metadata.json`, `pdf/facts.json`, `pdf/objindex.json`, `scenarios/export_pages.json`,
`scenarios/import_policy.json`, `scenarios/purge.json`, the large-file JVM test of A9, the PDFKit geometry oracle of A3
in `LibretaCoreTests` (macOS only). Lecturas' own conformance only consumes these APIs; it never re-pins their outputs.

## Implementation decisions

Decisions taken where the sections above leave room (storage half of the core, 2026-12-08). Both cores follow them;
`conformance/` pins them. Details and exact APIs: docs/CORE_API.md.

- **Ids**: 16 characters from `abcdefghijkmnpqrstuvwxyz23456789` (32 symbols: no `0 1 l o`), random. Asset ids are
  the lowercase sha256 hex of the bytes.
- **Canonical JSON** (every `*_json` column, the operation log, `.libreta`): compact, keys sorted by UTF-16 code
  units, only `"` `\` and control characters escaped, numbers as ECMAScript `Number.prototype.toString` writes them
  (integers below 1e21 without a fraction, shortest round-tripping digits otherwise, `-0` → `0`). The reader is strict
  (no duplicate keys, no lone surrogates, no BOM, no trailing content, depth ≤ 512).
- **Stroke blob LBS1**: after `LBS1` and the u32 count (little-endian) comes one u8 **flags** byte (bit 0 = pressure
  absent; other bits must be 0). Coordinates are rounded half away from zero to the 1/20 pt grid; the first point is a
  delta from (0,0). Pressure u8 = round(p × 255) (128 when absent), tilt u8 = round(t / 90 × 255), azimuth u8 =
  round(a / 360 × 256) mod 256, Δt in whole ms (non-decreasing). Inputs are clamped; |coordinate| > 1e6 or > 100 000
  points are refused. Decoding rejects unknown flags, truncation, overlong varints and trailing bytes.
- **Element bounds** (`min_x…max_y`): strokes = point bounds grown by 1.5 × width; text = frame; image = the rotated
  frame's axis-aligned box. Bounds are stored and read back bit-identically (`Rect.extentStable`).
- **Defaults**: text color `#1C1C1EFF`, size 14, font system, align left; new notebook cover `classic-green`
  `#2F4A3A` with title; paper `ruled-medium` / `organic` / A4 portrait, margin off. Untitled names: «Sin título»,
  «Carpeta sin título»; duplicates add « (copia)». Titles: control/space runs collapse, trimmed, ≤ 200 code points.
- **Database**: WAL with `synchronous=FULL` (a committed stroke survives kill -9 and power loss), `foreign_keys=ON`,
  `BEGIN IMMEDIATE` writes. Migrations by `PRAGMA user_version`; a newer database than the code is refused.
  Search uses a `search_docs` table (kind notebook/text/pdf) as external content of FTS5 `search_fts`
  (`unicode61 remove_diacritics 2`), synced by triggers; foreign keys delete docs with their rows. Queries: every
  term a quoted prefix, all required; trashed items are never returned. Assets live in `assets/<2 hex>/<sha256>`; the
  file is written (atomically) before its row.
- **Undo log**: table `operations(seq, notebook_id, session_id, entry op|undo|redo, kind, target_seq, state
  done|undone|discarded|applied, changes_json, created_at)`; an op stores the before/after row images of every page
  and element it changed, in the same transaction as the change. Histories are per notebook and per session (a window
  of the app; the CLI writes as session `cli`), survive relaunches, and are pruned after 30 days. A new op discards the
  session's undone ops. Notebook-level actions (rename, cover, favorite, move, trash) are not in the undo log.
- **Trash**: trashing a folder stamps the folder and its live subtree with the same `deleted_at`; restoring restores
  exactly what carries that stamp; anything restored whose parent is still in the trash goes to the library root.
  A notebook always keeps at least one live page. Purge (> 30 days, at launch) deletes pages, then notebooks, then
  folders; delete-forever works only from the trash. Unreferenced assets (no element, background, cover or log entry)
  are collected at launch.
- **Paper changes** never move content; pages with a PDF or image background keep their size (template, color and
  margin still apply).
- **Name sort**: case- and accent-insensitive key (NFD, marks removed, lowercase), ties by exact title, creation time
  and id. Every listing breaks ties deterministically so both cores list the same order.
- **Images**: PNG/JPEG without EXIF rotation and with longest side ≤ 4096 px are stored byte for byte; anything else is
  re-encoded with the orientation applied, longest side ≤ 4096 px: PNG if it has alpha (or was PNG), else JPEG 0.9.
- **`.libreta`**: notebook `{id, title, cover, defaultPaper, createdAt, updatedAt}`, page `{id, sortKey, paper,
  background, bookmarked, createdAt, updatedAt}`, element `{id, pageId, kind, zKey, data, stroke?, createdAt,
  updatedAt}`, asset `{id, mime, data}` (standard padded base64). Trashed pages are not exported. Import keeps page
  and element timestamps, gives new ids (or keeps them with `preservingIds`, for restores and conformance), places the
  notebook last in its folder, and accepts assets missing from the file only if the library already has them.
  Caps: 1 GiB file, 10 000 pages, 1 000 000 elements, 10 000 assets, 500 MB per asset.
- **CLI**: besides the listed commands, `search`, `undo`, `redo`, `check` and `version`. `new stroke --random N`
  (seeded) writes N strokes as one operation, which `scripts/durability.sh` kills mid-write.

Decisions taken for the ink half of the core (2026-12-08). Exact algorithms and constants: the doc comments in
`Sources/LibretaCore/Ink/` and docs/CORE_API.md "Ink"; pinned by `conformance/ink/`.

- **Outline**: local and history-free (no streamline or smoothing inside the outline), so splitting, erasing and
  transforming a stroke never changes the remaining ink. One non-zero path per stroke (pieces split at turns ≥ 30°),
  convex side rounded, concave side straight; the outline never leaves the swept nib. Width factors: ballpoint
  0.85–1.15, fountain 0.4–1.6, marker 0.9–1.1 (pressure 0.5 when absent). Taper (fountain: 4 × width at the start,
  6 × at the end) applies only to pressure-less strokes (mouse, finger); with pressure, pressure shapes the ends.
- **Pencil**: width × (1 + 2 × shade), shade = smoothstep of tilt 45° → 75°; opacity (0.35 + 0.65 × mean pressure) ×
  (1 − 0.4 × mean shade); grain = two-octave value noise with a splitmix64 lattice, seeded by FNV-1a of the element id,
  cell 0.75 pt, strength 0.4 + 0.3 × mean shade.
- **Highlighter**: the chisel is w × 0.3 w, long axis vertical at roll 0; for highlighter strokes the azimuth slot of
  the stroke blob stores the Pencil Pro barrel roll (0 on devices without roll). Its colors are stored with alpha 0x59
  (0.35) and drawn with multiply on a layer under all other ink. Straight-line mode keeps the first and last sample.
- **Stabilization and smoothing**: streamline pull = profile × 2 × strength (≤ 0.9) while drawing, then
  round(4 × smoothing) passes of a [1 2 1]/4 filter on position, pressure and tilt (endpoints kept). The wet stroke is
  exactly what is stored.
- **Eraser**: stroke mode removes strokes within radius + nib reach; precise mode cuts at radius + the nib's extent
  along the stroke (chisel: |u·A| + |u·B|), interpolating every point attribute at the cut; pieces shorter than 1 pt
  are dropped; pieces lose a fitted `shape` and keep the original's z position. Each gesture is one undo step
  (`remove` or `erase`). Sizes S/M/L = radius 3/8/18 pt.
- **Lasso**: "≥ 50 % of its points" counts samples inside (even-odd rule); "outline crosses the edge" = a centerline
  segment within the nib reach of a lasso edge. Rotated images use their rotated frame. Transforms: stroke width ×
  √|det| (clamped to 0.05–500 pt), azimuth (and the highlighter roll) rotate with the ink; text boxes stay upright,
  their center follows the transform, frame × the axis scales and font size × √|det|; images accumulate rotation.
  Fitted shapes transform their params (a non-uniformly scaled circle becomes an ellipse). Recolor keeps a
  highlighter's alpha.
- **Pasteboard**: type `dev.libreta.elements`, canonical JSON `{"format": "libreta-elements", "version": 1,
  "elements": [{kind, data, stroke?}]}` (strokes as base64 LBS1, images by asset id; pasting into another library
  needs the asset to exist there), validated like stored elements; plus PNG for other apps.
- **Shapes**: thresholds — hold 500 ms within 3 pt after ≥ 8 pt of ink; maximum mean error 8 % of the diagonal;
  closed when the end gap ≤ 15 % of the stroke length (corrected 2026-12-09: the code always measured the gap
  against the stroke length, which is what `conformance/ink/shapes.json` pins); lines snap horizontal or vertical within 3°, ellipse axes within 8°,
  rectangles (4 corners within 90° ± 20°) within 5°; circle when the radii ratio ≥ 0.8. Ellipse vs polygon by mean
  error, polygons with 5+ corners needing sharp corners or a much lower error. Fitted strokes store clean points plus
  `shape {kind, params}`.
- **Fixtures**: until real Pencil/S Pen captures exist, `conformance/ink/` uses synthesized stylus recordings
  (`InkFixtureSynth.swift`, deterministic); captured strokes are added as new cases, never replacing these.

Decisions taken for the render half of the core (render, paper, covers, math, PDF; 2026-12-08). Exact rules: the doc
comments in `Sources/LibretaCore/{Render,Paper,Covers,Math,PDF}/` and docs/CORE_API.md; pinned by
`conformance/{paper,covers,render,math,pdf}/`.

- **Display list**: four layers drawn in order — paper, background (PDF page or image, stretched to the page),
  highlighter (multiply), content (other ink, text, images in z order). Text boxes stay a `text` item: the core has no
  text engine; each platform lays out Markdown (CoreText on Apple; the CLI ships a CoreText drawer) and draws the
  cached math SVG as vector paths. Conformance compares lists in a JSON form rounded to 0.01 pt.
- **Paper**: line widths rule 0.5 pt, margin 0.75, grid 0.4, grid-10 subdivision 0.25 at half alpha, staff 0.5,
  Cornell 0.75. Grids and dot lattices are centered on the page. Cornell has only its three dividing lines (no rules,
  as in the mockup). Staff: 10 staves portrait, 6 landscape, between 20 mm (top) and 15 mm (bottom), 15 mm side
  margins. Column, legal and card heading lines use the margin role; card cuts and the calligraphy baseline, the
  Cornell one. Isometric: dots in rows 5·√3/2 mm apart, odd rows shifted 2.5 mm.
- **Covers**: every vector design but `classic-*` has 4 color variants (the first is the default; any other color is
  accepted). Elastic band only on `classic-*`, stitching on `leather`. Titles use the cover color on classic and
  leather covers (darkened while too light to read on the cream label), #2A2A2A elsewhere. `gradient` is 64 bands at
  160°. Imported PDFs get a `photo` cover from their first page (#3A3A3C, title hidden).
- **Math**: MathJax 3.2.2 with base, ams and the common extensions (see `shared/mathjax/entry.js`; `noerrors` and
  `noundefined` left out so errors are reported), `fontCache: 'none'`; macros never leak between formulas (the
  document is reset after a definition or an error). Metrics: 1 em = the text size; height and depth from the SVG
  viewBox. A text's `math` holds one entry per distinct formula (failed ones left out); cached SVG is rescaled on size
  changes without the engine. TeX over 20 000 bytes is refused.
- **PDF import**: page size = the crop box (falling back to the media box) with `/Rotate` applied, rounded to 0.01 pt
  and clamped to 1…14 400 pt (what viewers show, instead of the raw MediaBox). Files open if they need no user
  password (owner-password-only files are accepted). Titles from `/Title` unless junk (empty, «Untitled», «Microsoft
  Word - …», file names); else the file name without extension. Text extraction: ToUnicode first; simple fonts by
  `/Encoding` (windows-1252, Mac OS Roman, Adobe standard, `/Differences` glyph names; no encoding → windows-1252 for
  TrueType, standard otherwise); a new line when the text moves vertically by more than half the font size;
  whitespace collapsed, control characters dropped, ligatures spelled out; Lienzo's budgets (decompression worst
  case, CMap caps, operator caps, 30 s per document, 64 Ki characters per page, 8 Mi per document).
- **PDF export**: one PDF page per page at its size; paper, ink and math as vector paths; PDF backgrounds drawn from
  the original page (vectors and text kept); text boxes as real (selectable) text. PDF background pages that fail the
  render budget are left blank. PNG/JPEG (0.9) of a page at a chosen scale, capped at 64 Mpx.
- **CLI**: `export --pdf [--page N | --pages 1-3,7]`, `export --png|--jpeg [--page N] [--scale S]`, `render <notebook>
  [--page N | --cover] [-o file] [--json [--items]]`; `import` takes PDFs by content or `.pdf` extension.
- **Kotlin core** (`android/core`, 2026-12-08): pure Kotlin/JVM, no Android dependency, so the whole corpus runs in
  JVM unit tests; the app supplies pixel work (image decode/re-encode), the MathJax engine (androidx.javascriptengine)
  and the PDF first-page thumbnail through small interfaces. PNG/JPEG within the import limits keep their bytes (same
  asset ids on every platform); other images are re-encoded by the platform codec (bytes not pinned). The JVM tests
  typeset with the bundle's output cached per formula (keyed by the bundle's sha256), checked against the bundle with
  Node.js when available. The Kotlin cross-checks run the Swift CLI: archives and whole libraries written by one core
  read identically in the other.
- **macOS app** (2026-12-09, docs/APP_NOTES.md): one window that shows the library or one open notebook. Not
  sandboxed and without entitlements, so the app and the `libreta` CLI share `~/Library/Application Support/Libreta`.
  Personal sync (0.2.0) adds only the local-network keys of «Network policy for personal sync», no entitlement.
  Every gesture is one operation of the undo log in session `mac` (stable across relaunches); writes are immediate
  (autosave = the database); changes from other processes are reloaded every 2 s (SQLite `data_version`). The first
  zoom fits the page width, capped at 150 %. The canvas virtualizes pages (views only near the visible area) and draws
  committed content from background renders kept until replaced (no flicker), wet ink as vector layers. New text boxes
  are 320 pt wide; new images at most half the page, centered. «Formas» draws the chosen shape by dragging (or fits
  the drawn ink when no shape is chosen). Handwriting conversion uses Vision on device; until the core provides line
  grouping, placement is the ink's top-left and the font size the nearest step to 0.62 × the ink's line height.
  Fonts: Source Serif 4, JetBrains Mono and Caveat (OFL) are bundled and registered per process.
- **Android app** (2026-12-09, docs/ANDROID_NOTES.md "App"): one activity (Compose Material 3, edge-to-edge) that
  shows the library or one open notebook; the library lives in `filesDir/libreta` (tests point it at a temporary
  directory). The handwriting feature uses INTERNET for the consented one-time download of the Spanish ML Kit Digital Ink model
  («Escritura a texto»; English is not downloaded, to keep the consent at one 20 MB model); ML Kit's usage logging
  transport is unregistered in the manifest, and tests isolate model traffic from other authorized features. The mode recognizes
  each line with its strokes in reading order (left to right), places the text with the same geometry as the Apple
  apps (`HandwritingLayout` ported to the app), and the 0.8 s pause runs between strokes, never while the pen writes.
  Every gesture is one operation of the undo log in
  a per-notebook session id kept in the app's preferences (stable across relaunches). The canvas is one custom view:
  pages stacked 16 pt apart, zoom 25–800 % of the fit-width scale, 512 px tiles rendered off the main thread at
  half-octave zoom steps (stale tiles stay until replaced); wet ink goes to a front-buffered layer
  (`CanvasFrontBufferedRenderer`) with `MotionEventPredictor` predictions and all historical samples. Input: a stylus
  draws with pressure, tilt (`AXIS_TILT`) and azimuth = (270° + `AXIS_ORIENTATION`) mod 360 (0 for highlighters);
  the side button or the eraser end erase; fingers pan/zoom once a stylus has been seen (before that, or with
  «Dibujar con el dedo», one finger draws); two-finger tap = undo, three-finger tap = redo; a short pen tap on a text
  box or image selects it; palms (`TOOL_TYPE_PALM`, canceled pointers, contacts over 20 mm, touches within 2 s of
  the pen) never open the long-press menu nor undo, and a 200 dp band around the pen is excluded from the Back edge
  gesture. Rotation keeps the content point under the upper third of the screen. Draw-and-hold is checked every 50 ms
  while the pen rests. Wet ink is outlined incrementally (settled pieces once, the live tail per sample), drawn with
  the committed ink's opacity, pencil pressure and grain; the wet highlighter is drawn by the view, multiplied. Text boxes are edited in place
  (an `EditText` over the page, stylus handwriting enabled); a TeX error shows MathJax's message under the box while
  typing. New text boxes are 280 pt wide; new images at most 60 % of the page, centered where the view is. MathJax runs
  in `androidx.javascriptengine` when the device supports evaluation without the transaction limit, else in a hidden
  WebView loading the bundle from the APK's assets (requests other than app assets answered empty). A rendered TeX
  error shows its source in red followed by MathJax's message. Page thumbnails: a bottom sheet, or a side rail from
  840 dp; pages are reordered by long-press dragging a thumbnail (or «Mover antes / después» on the selection).
  Exports run in the app's scope on their own thread with progress and «Cancelar». PDF export draws strokes, paper and
  math as vector paths, and keeps PDF backgrounds as vectors (the source page as a Form XObject between the paper and
  the ink, through the Kotlin core's `PdfComposer`; a raster page only when the source cannot be read).
- **iPad app** (2026-12-09, docs/APP_NOTES.md "iPad"): SwiftUI shell + a UIKit canvas on the shared models; the
  core's ink engine draws (no PencilKit). Pencil touches map to stroke points as pressure = `force` ÷
  `maximumPossibleForce` (clamped 0…1), tilt = 90° − `altitudeAngle`, azimuth = `azimuthAngle(in:)` in degrees 0…360;
  fingers and the trackpad store no pressure (tilt 0, azimuth 0), like the Mac's mouse. Highlighter strokes store the
  Apple Pencil Pro barrel roll (`rollAngle`, 0 on other Pencils) in the azimuth slot; the fountain pen's nib is round
  in the core, so the roll changes nothing else. Only coalesced touches are stored; predicted touches are drawn on the
  wet layer and dropped. Palm rejection is automatic: fingers draw until a Pencil touch has been seen on this iPad
  (remembered), unless the system setting «Solo dibujar con el Apple Pencil» is on; «Dibujar con el dedo» overrides it
  either way. Pencil double tap / squeeze follow the system's preferred action. Every gesture is one operation of the
  undo log in session `ipad`; the first zoom fits the page width capped at 150 % (as on the Mac). Exports use the share
  sheet; imports use the document picker, Photos and the camera. The app has no entitlements.

Decisions taken in the first review round of the cores (2026-12-09). They amend the decisions above where they say
so; both cores follow them and `conformance/` pins them.

- **Ink: sparse samples** (amends "Outline"): before the outline, samples are filled in with a centripetal
  Catmull–Rom curve where a segment of at least 1 pt turns by more than 8° (more than 2° past 2 pt); turns of 60° or
  more stay corners. The curve is local (4 samples), so erasing changes at most the segment next to a cut. Highlighter
  segments whose chisel roll changes by more than 8° are split the same way, so the chisel turns without stair steps.
- **Ink: taper** (amends "Outline"): the pressure-less taper is a synthetic pressure ramp `0.5 × ease(f)`: the ends
  thin to the tool's minimum width (fountain 0.4×, the bottom of its 0.4–1.6× range; it used to reach 0.15×). The
  precise eraser stores those pressures in the pieces it cuts, so a mouse or finger stroke no longer re-tapers at
  the cut.
- **Ink: pencil pressure** (amends "Pencil"): the grain alpha is multiplied by `(0.35 + 0.65 p) / (0.35 + 0.65 p̄)`
  with p the pressure at the nearest point of the centerline (`GrainPressure`, applied by `InkGeometry.grainAlpha`,
  which every renderer already calls); the paint opacity keeps the mean, which wet layers without grain draw.
- **Undo across sessions** (amends "Undo log"): an undo or redo first checks that every row its op touched is still as
  the op left it (or found it). When another session (window, device, CLI) changed one since, nothing is overwritten:
  `conflict` «Otro cambio impide deshacer» / «Otro cambio impide rehacer», and the op leaves the stack (`discarded`)
  so the next undo reaches the one before.
- **Formulas per text box**: at most 500 distinct formulas and 8 MB of SVG are cached in one text box
  (`Limits.maxFormulasPerText`, `maxMathBytesPerText`; stored elements over either are `invalid`); the rest are shown as
  TeX, with «Este cuadro tiene más de 500 fórmulas: las demás se muestran como TeX» (`MathTypesetter.formulaNotice`).
- **Markdown → plain text** is linear in the input: links nest at most 32 deep (deeper brackets stay literal), and
  math placeholders are restored by one scan (text that already contains the private-use markers is safe).
- **Paper display list is bounded**: `dots` and `isometric` lattices keep every f-th row and column (f the smallest
  that leaves ≤ 100 000 dots), and a tile (`RenderOptions.visibleRect`) gets only the lines and dots that reach it.
  Standard pages are far below the cap and draw as before.
- **PDF malformations** (amends "PDF import"): both cores follow CoreGraphics. The page count is the page tree's root
  `/Count` (an integer from 1 to the number of objects); a file with at most 2000 pages one of which cannot be read
  (a cycle in `Kids`, a kid that is missing or not a page, fewer leaves than `/Count`, a number written with an
  exponent such as `1e308`) is «El archivo no es un PDF que se pueda abrir»; the cross-reference that `startxref` leads
  to is trusted, and only when there is none is it rebuilt (then the file needs a `trailer` naming the catalog); a
  page whose `/Contents` array holds anything but streams has no text. `conformance/pdf/files/malformed-*.pdf`.
- **`.libreta` streaming**: import and export stream the archive (JSON parsed incrementally, base64 decoded into
  temporary files under `<library>/tmp`, hashed while decoding), so memory does not grow with the archive (≤ 64 MB of
  peak RSS for a 60 MB PDF on the CLI; the Android core fits a 256 MB heap). Carried images must already follow the
  stored-image rules (PNG/JPEG, no EXIF rotation, ≤ 4096 px a side, ≤ 50 MB and 100 Mpx): an archive is never re-encoded
  on import, and one that breaks a rule is `invalid` «Una imagen del archivo .libreta no es válida…». Android refuses a
  PDF larger than a third of its heap («… es demasiado grande para la memoria de este dispositivo»).
- **Durability of assets**: asset files are written to a temporary file, flushed (`F_FULLFSYNC` on Apple, `fsync`
  elsewhere), renamed into place and the directory flushed, before the row that names them commits; SQLite runs with
  `fullfsync` and `checkpoint_fullfsync` on Apple. Temporary files older than a day are removed by maintenance.

### Apple apps, 2026-12-09 (review round 1)

- **Escritura a texto**: grouping into lines and words, baseline / x-height estimation, the new-line trigger,
  placement and the scratch-out / split-join gestures live in the apps for now, as twins with the same thresholds
  (`App/Shared/Model/HandwritingLayout.swift`, `android/app/.../HandwritingLayout.kt`); moving them into the cores
  with a conformance corpus is pending. Recognized text is stored as a `plain` text box (what was written
  shows literally; into an existing Markdown box it is escaped). Thresholds: docs/APP_NOTES.md "Escritura a texto".
  The box's first baseline sits on the handwriting's baseline, snapped to the nearest rule on ruled paper.
- **Pen tap**: a stroke of at most 300 ms and 3 screen points of travel over a text box or image selects it instead
  of inking (any pen; not in «Escritura a texto», where it is the dot of an i).
- **Palm rejection on iPad**: finger contacts are ignored while the Pencil draws and for 300 ms after it lifts, and
  contacts with `majorRadius` ≥ 30 pt are never taps.
- **Automatic ink**: a tool color equal to a paper's default ink (`#1C1C1E`, `#F5F5F5`) means «automático» and follows
  the paper; the first color button is the paper's default ink.
- **Permanent deletion**: «Vaciar Papelera» and «Eliminar definitivamente» ask for confirmation (wording as Android's,
  with the number of items when emptying).

### Cores, 2026-12-09 (review round 2)

- **Escritura a texto in the cores**: the geometry listed as pending above now lives in both cores,
  `HandwritingLayout` (`Sources/LibretaCore/Handwriting/HandwritingLayout.swift`, `android/core/.../Handwriting.kt`),
  pinned by `conformance/handwriting/` (Hershey Script fixtures) and `conformance/scenarios/handwriting.json`, with
  the apps' thresholds unchanged; the apps' twins are to be replaced by calls to the core. Recognition stays on the
  platform (Vision, ML Kit Digital Ink). Additions decided here:
  - Small marks (accents, i dots, t bars) join the closest line by the bounds of its body strokes only, and lines
    are ordered by (baseline, left edge, first id), so the input order of the strokes never changes the result.
  - Baseline / x-height estimation is bounded (≤ 200 000 arc-length samples and 100 000 rows; coarser beyond, which
    real handwriting never reaches), so hostile ink cannot stall the pen.
  - The text box frame (`textFrame`): x within 0 … width − 60, width = measured text + 4 (at least the ink's width
    and 60, at most what is left of the page − 4), first baseline on the handwriting's (snapped) baseline, or 6 pt
    under the ink when the ink is kept; kept on the page; height 1.4 × size before the platform fits it.
  - Converting is one undo step (`OperationLog.replaceInkWithText`, kind `edit-text`): the text box takes the ink's
    place in the z order (`replaceElements`), or goes on top when the ink is kept. Writing into an existing box
    (`insertHandwriting`) removes the ink and stores the box in one step. Invalid input (no strokes, repeated ids, a
    stroke of another page or a non-stroke, blank text) changes nothing and says why in Spanish.
- **Rounded rectangles** (amends "Ink → shapes"): a closed stroke whose sides are straight but whose corners are
  rounded is recognized as a rectangle (sharp corners where the straight sides meet) when the rectangle fits within
  half the relative error limit and better than an ellipse; squircles, stadiums and other polygons are unchanged.
  Pinned by `conformance/ink/shapes_rounded.json`.
- **Text of exported PDFs (CLI)**: the CLI's CoreText drawer skips formula placeholders (U+FFFC) like the apps', so a
  box with formulas exports only its words as selectable text.
- **Malformed PDFs, page count**: CoreGraphics' "number of objects" (the cap on `/Count`) is the larger of the
  trailer's `/Size` − 1 and the highest object number of the cross-reference, free entries included; a
  cross-reference reached by `startxref` whose trailer has no integer `/Size` cannot be opened. The Kotlin core
  follows (it counted in-use objects, refusing trees that repeat one leaf and that CoreGraphics opens). Pinned with
  `pdf.canRender` (the render budget, now in the shared corpus) by `conformance/pdf/render_budget.json`.

### Apple apps, 2026-12-09 (review round 2)

- **Escritura a texto through the core**: the apps' `HandwritingLayout` twin is gone; Mac and iPad call the core's
  geometry and its one-step operations, so the converted text box takes the ink's place in the z order (it used to
  go on top). The ink bounds given to `placement` / `textFrame` are the strokes' element bounds (points grown by the
  pen), and the text is measured by CoreText (`naturalWidth`, first-baseline offset at the final width).
- **Files**: `.libreta` imports and exports are streamed (file in, file out) everywhere in the Apple apps; a file
  from outside is a PDF when its extension or its first KiB (`%PDF-`) says so, else it is read as `.libreta`. On iPad
  the share sheet gets a temporary file the core wrote.
- **Undo conflicts** are shown as a non-blocking notice with the core's wording, and the other session's change is
  reloaded at once; an empty undo / redo stack stays silent.
- **More than 500 formulas**: the core's notice shows wherever a TeX error would (under the box while typing, after
  editing, in the selection menu), before any TeX error.
- **Library header**: one row as in the mockup when it fits; otherwise the search field moves to a second,
  full-width row (iPad portrait with the sidebar, Split View).
- **CA12 on iPad**: `make e2e-ipad` checks the budgets on the simulator's Debug build: pan/zoom p95 frame ≤ 33 ms on
  a 2000-stroke page, every opening of a 300-page notebook < 1 s (measured in the app); wet-ink latency stays
  informative (no Pencil in the simulator).
- **GUI test runs**: `e2e-ui`, `perf-ui` and `e2e-ipad` refuse to start without developer tools access
  (`DevToolsSecurity`), and every test run has deadlines (first test within 300 s; the iPad UI phase within 40 min,
  retried once on a rebooted simulator when no test started), so a runner that never starts cannot hold the shared
  GUI lock.
- **Margin line**: the new-notebook sheet and «Cambiar papel» have «Línea de margen» (off by default, as decided
  for the storage half), enabled for the ruled templates only; choosing another template stores it off.
- **Palm size on iPad** (amends round 1's «Palm rejection on iPad»): a contact is a palm from `majorRadius` 40 pt
  (it was 30 pt, which also rejected fingertips pressed flat: the simulator's synthesized finger reports 32.7 pt,
  so CA4's two-finger undo never fired).
- **iPad library sidebar**: shown in both orientations, with a show / hide button at the start of the library header
  (the library has no navigation bar, so no system toggle; in portrait the sidebar used to collapse unreachable).

### Android app, 2026-12-09 (review round 2)

- **Escritura a texto through the core**: the app's `HandwritingLayout` copy is gone; Android calls the core's
  geometry (`dev.libreta.core.HandwritingLayout`: lines, placement, `textFrame`, `insertionIndex`, `inserting`) and its
  one-step operations (`OperationLog.replaceInkWithText`, `insertHandwriting`), as Mac and iPad do. The ink bounds
  are the strokes' element bounds; the text is measured by the app (`TextBoxPainter`).
- **Files**: a document from another app is a PDF when its first KiB holds `%PDF-`, else it is read as `.libreta`.
  A `.libreta` streams from its content URI into the core; a PDF (import or «Insertar PDF») is copied to a
  temporary file in the app's cache first, so the core can refuse one too large for the heap before reading it; the
  copy is deleted afterwards (leftovers older than a day at launch). «Guardar en Archivos» streams the export into
  the chosen document.
- **Undo conflicts** show the core's message as it is (no «Deshacer:» prefix) and reload the pages at once.
- **More than 500 formulas**: the core's notice shows under the box being edited (before any TeX error) and under the
  selection menu of a selected box; a rendered box draws the remaining formulas as TeX without an extra caption.
- **Layouts** (docs/ANDROID_NOTES.md "Layouts"): Material 3 width classes — compact < 600 dp, medium 600–839 dp
  (actions in the top bar, thumbnails rail on demand, two-pane new-notebook sheet, larger covers), expanded ≥ 840 dp
  (permanent library sidebar, rail shown); from 1100 dp the tools and their contextual row share one bar.
- **Margin line**: as on Mac and iPad, «Línea de margen» in the new-notebook sheet, «Cambiar papel» and «Añadir
  página», for ruled templates only; choosing another template stores it off.
- **CA12 on Android** is informational (`make perf-android`): frame times of pan/zoom over a 2000-stroke page and of
  wet ink, and the 300-page open, measured on the emulator's software renderer; it never fails on a budget.
- **Instrumented tests on a cold emulator**: the test AVD is prepared after boot (animations and the system's «not
  responding» dialogs off, portrait, no `wm size` override, awake, quiet), and every editor test proves that
  injected input reaches the app's window before injecting (a mouse-hover probe), recovering or failing at once with
  the window and input state; each run's results, diagnostics and device log are kept in `e2e-artifacts/android/`.

### Cores, 2026-12-09 (review round 3)

- **Math budgets** (amends "Math"): the SVG reader is linear in its input (close tags matched through per-name
  counts, entities decoded in one pass) and refuses SVGs deeper than 512, with more than 100 000 elements or more than
  1 000 000 path commands. Such math entries are dropped when a text is stored or a `.libreta` archive is imported, so
  the formula is drawn as TeX; pinned by `conformance/scenarios/exchange_math.json`. MathJax in JavaScriptCore is
  quadratic in the size of its output, so each formula has a 3 s budget (a JavaScriptCore watchdog; the context is
  reloaded afterwards) and a text refresh stops typesetting new formulas after 8 s (cached ones are still used);
  over the budget the formula fails with «Fórmula demasiado compleja» and is drawn as TeX. Results and errors are
  memoized (2000 entries, 32 MB). The Kotlin `MathEngine` gets a time limit per formula with the same message.
- **Arrow heads** (amends "Ink → shapes"): the barbs are the two simplified vertices after the tip that lie farthest
  from it; the head is accepted when every other vertex is within 15 % of the shaft and 35 % of the longest barb.
  Heads of 10–25 % of the shaft are recognized (they were not below ~15 %). Pinned by `conformance/ink/shapes_arrows.json`.
- **Pencil pressure and tilt** (amends "Pencil" and the round-1 pencil pressure decision): the grain field carries,
  per centerline sample, o = (0.35 + 0.65 p)(1 − 0.4 s) relative to the stroke's largest o, plus the local shade when
  it varies; the stored paint opacity is that largest o, and the grain strength is 0.4 + 0.3 × local shade. So a piece
  left by the eraser looks exactly as it did inside the whole stroke (`eraser.pieceAlpha`,
  `conformance/ink/eraser_shade.json`). Wet layers without the field keep the means.
- **Highlighter on dark paper** (amends "Highlighter" and "Display list"): multiply over a dark paper hides the
  highlight, so on dark paper (luminance < 0.5) without a PDF or image background the highlighter layer draws with
  normal blending; elsewhere it stays multiply (`PageRenderer.highlighterBlend`, `conformance/render/render.json`).
- **Automatic ink at render time** (amends «Automatic ink»): the display list resolves stroke and text colors equal to
  either paper's default ink (#1C1C1E / #F5F5F5, any alpha) to the page's default ink, so ink written on day paper
  stays readable when the page turns to night paper and back.
- **CLI `new stroke`**: without `--color` the stroke takes the paper's default ink (highlighter: #F4C842), and colors
  are stored as the apps store them (highlighter alpha 0x59).
- **Kotlin PDF reader follows CoreGraphics on more malformations** (probed with CoreGraphics, pinned by
  `conformance/pdf/files/malformed-{leaf,ref,flate,encrypt}-*.pdf`): a `/Type /Page` is a page only with a dictionary
  `/Parent` (its `Kids` ignored); `/Type /Pages` needs a `Kids` array; any other dictionary is a node with a `Kids`
  array, else a page with a dictionary `/Parent`. Generations may carry a sign (`8 -0 R`). Damaged Flate data keeps
  what was inflated before the damage. An `/Encrypt` that is not a well-formed standard handler (`/Filter /Standard`,
  integer V 1/2/4/5, R 2–6 and P, 32-byte O and U, 48 from R 5, plus UE) is ignored and the file opens unencrypted.
- **Repository layout**: Libreta and Lienzo are meant to live as siblings in one monorepo of the user's apps
  (`apps/libreta`, `apps/lienzo`): the sibling repo named at the top is `apps/lienzo`.
  Paths inside this repo stay relative to `libreta/`, and Lienzo is still only a read-only reference.

### Cores, 2026-12-10 (review round 4)

- **`.libreta` import memory does not grow with strokes** (amends "`.libreta` exchange format"): the streaming parser
  spools `elements` to a temporary JSON-lines file instead of holding them; import validates them reading one at a
  time and inserts them in a second pass. SQLite runs with `PRAGMA cache_spill=2000` (Apple's default lets ~20 000
  dirty pages pile up in one transaction). A 200 000-stroke archive (≈ 95 MB) imports at ≈ 55 MB peak RSS in the CLI
  and inside a 256 MB JVM heap in Kotlin (was ≈ 540 MB).
- **JSON keys and BOM** (amends the strict JSON rules): object keys that are canonically equivalent (NFC-equal) are
  duplicates, in both cores; a U+FEFF at the start of a string value is kept (only a BOM before the document is
  refused). Pinned by `conformance/pure/json.json`.
- **Undo never empties a notebook** (amends "Undo"): an undo or redo whose changes would leave a notebook with no
  live page (e.g. undoing «add page» after another session deleted the other pages) is refused as a conflict («Otro
  cambio impide deshacer/rehacer») and discarded. `conformance/scenarios/undo_sessions.json`.
- **Images scale along their own axes** (amends "Lasso"): a lasso scale of a rotated image scales its frame by (sx, sy)
  at 0°/180°, (sy, sx) at ±90°, and uniformly (√|det|) at other angles unless the transform is uniform; it never
  stretches along the wrong axis. `conformance/ink/lasso.json`.
- **Render budget per stroke** (amends "Ink"): the outline's fill cost is estimated as max(Σ|Δx|, Σ|Δy|)² / area of its
  control polygon; above 200 000 the outline is built from every k-th merged sample (k = max(2, ⌈√(cost / budget)⌉),
  doubled until it fits). Real handwriting never reaches it; adversarial scribbles that took 1–90 s to fill now take
  well under a second. `InkGeometry.budgetedOutline`, `conformance/ink/budget.json`.
- **Exact lengths in ink geometry**: densify, tapering and the outline builder use `sqrt(dx² + dy²)` instead of
  `hypot`, whose last bit differs between Darwin and the JVM (it flipped a merge in a fast highlighter stroke).
- **Pencil grain survives copies** (amends "Pencil"): a stroke's grain seed is its element id's FNV-1a unless its data
  carries `"grain"` (16 lowercase hex digits); eraser pieces, lasso duplicates, pastes, duplicated pages and imported
  notebooks give a pencil copy the original's seed, so it looks the same.
- **Name sort**: the collation key folds final sigma ς to σ; ties compare titles by UTF-16 code units (NFC and NFD
  spellings no longer compare equal in Swift only). `conformance/pure/models.json`.
- **Search hits carry ranges** (amends "Search"): a hit has `text` (the snippet without markers) and `matches`
  (UTF-16 ranges of the matched terms); `snippet` with « » stays for compatibility but is ambiguous when the text has
  guillemets, so apps draw `text` with `matches` highlighted. FTS5 marks with U+0001/U+0002, which never reach the
  index. The CLI prints the text (matches in bold on a terminal). The apps' result rows (App/…/LibraryViews,
  EditorScreen, PadEditorScreen; Android `Snippet`) still read `snippet`: they switch to `text` + `matches` in their
  next round.
- **Cover title labels** (amends "Covers"): the label's font shrinks from 13 to 10 px (0.5 px steps) until the title
  wraps at spaces into at most two lines with no word wider than a line (0.55 em per scalar); only then do platforms
  ellipsize. `conformance/covers/covers.json`.
- **CLI**: `new stroke` without `--width` takes the tool's middle preset (`InkGeometry.widthPresets(for:)[1]`: a
  highlighter is 12 pt); `new text` prints «Aviso: la fórmula $…$ no se pudo componer: <MathJax's message>» on stderr
  for each formula left as TeX and still exits 0; the CLI's CoreText drawer follows the apps' Markdown rules (nested
  weights, strike line at half the x-height, formulas sized like their run).
- **Kotlin PDF reader follows CoreGraphics on damaged files** (probed 2026-12-10; `conformance/pdf/files/malformed-
  {gen,xref,box,fuzz}-*.pdf`, `content-stack-*.pdf`): references must name the cross-reference entry's generation for
  objects not read yet; bad entries (not `offset gen n|f`, generation > 65535) rebuild the table, which only takes
  `n g obj` standing on its own; repeated keys keep the last; non-name keys, stray delimiters, unterminated containers
  and bad hex digits make an object unreadable; crop boxes are not clipped to the media box and malformed boxes are
  skipped for an ancestor's; content streams use CoreGraphics' operand stack (leftovers carry over, an operator inside
  an array drops it through the next `]`). A seeded mutation fuzz (`conformance/pdf/mutants.json`, 420 mutants) pins
  CoreGraphics' verdict for both cores, and the Kotlin tests run 2400 more mutants for robustness.

### Cores, 2026-12-10 (review round 5)

- **Sort keys are at most 4096 characters** (amends "Ids, sort keys"): longer keys are invalid (a `.libreta` with one is
  refused: «página n: sortKey no válida»), and an insertion whose key would pass the cap fails with `invalid` «Clave de
  orden demasiado larga (máximo 4096 caracteres)» instead of storing it; the user can still move the page or element
  to either end. The midpoint is iterative and linear (a hostile 200 KB key used to take minutes in Swift and overflow
  the stack in Kotlin). `conformance/pure/sort_keys.json`, `scenarios/exchange.json`.
- **Undo never duplicates a sort key** (amends "Undo"): an undo or redo that would give a page a key another live page
  of its notebook holds now, or an element a z key another element of its page holds (e.g. another session moved a
  page into the gap this page's move left), is refused as a conflict («Otro cambio impide deshacer/rehacer») and
  discarded, so order never becomes ambiguous. `scenarios/undo_sessions.json`.
- **Formulas too large to store are left out** (amends "Math"): a formula whose width, height or depth at the text's
  size is outside what a stored element accepts (e.g. `\rule{100000em}{1em}`) fails with «Fórmula demasiado grande»
  and is drawn as TeX, like any failed formula; the text box saves. A cached formula that only grows out of range when
  the text size grows is dropped the same way. `conformance/math/math.json`.
- **U+200B is whitespace in both cores**: Kotlin's whitespace set is Foundation's (`CharacterSet.whitespaces` includes
  ZERO WIDTH SPACE); titles, Markdown plain text, math spans and the blank check of handwriting conversion agree.
- **Search quotes are removed by Unicode scalar**: a `"` followed by a combining mark (one Character) no longer
  reaches FTS5 as a syntax error; the term is searched without it.
- **Eraser cost follows the strokes it touches**: each stroke segment is tested only against the eraser segments
  near it (bounding boxes in a 32 pt grid); exact (same result as the full scan). A 600-sample scrub over 2000 strokes
  went from 15 s to 0.2 s per preview in a debug build. The apps' preview may still be made incremental (app side).
- **PDF text objects continue lines** (amends "PDF · text extraction"): a `BT … ET` object placed on the line the
  previous one ended on continues that line after one space; PDFs that write one object per word (Quartz) or per style
  run (CoreGraphics, Libreta's own exports) no longer index one word per line, so phrase searches across styles hit.
  `conformance/pdf/files/text-objects-*.pdf`, `libreta-export-gauss.pdf`. Some malformed-file goldens changed from
  "a\nb" to "a b" accordingly.
- **Retraced lines are lines** (amends "Shapes"): a closed stroke thinner across its principal axis than max(5 pt,
  4 % of its length) is a line from its first sample to the farthest one (it was a 2 pt-tall ellipse or a sliver
  polygon). Thin real ellipses (100 × 10) and rectangles (200 × 10) keep their kind. `conformance/ink/shapes_thin.json`.
- **Bars of block capitals stay in their line** (amends "Handwriting to text"): a straight flat stroke (height ≤ 25 %
  of width, path ≤ 1.3 × its diagonal) lying within a letter stroke's vertical extent and close to it is a mark of
  that letter, like an accent: it joins the line and does not count for its metrics. «TL» is one line (it was three).
- **CLI undo/redo print Spanish names**: «Deshecho: añadir página (#n)» instead of the raw kind `page.add`.

### Cores, 2026-12-10 (review round 6)

- **PDF text inside Form XObjects** (amends "PDF import · Text extraction"; found by the user with a scanned book whose
  Acrobat Paper Capture OCR layer is invisible Identity-H text two forms deep, so search found nothing): `Do` of a
  Form XObject reads its content with the same rules, as its own block of lines, with the form's `/Resources` (else
  those of the content that draws it; CoreGraphics itself looks nothing up in the parent). Other XObjects are skipped,
  and so are forms already being read (cycles), nesting past 8 (`PDFBudget.maxResourceDepth`) and forms whose
  worst-case size does not fit what is left of the page's 256 MiB content budget (each drawing counts). Font, `Tc`,
  `Tw`, `Tz` and position are restored after a form. Text is read whatever its rendering mode. The 446-page book
  imports in ≈ 1.9 s (CLI, debug) / 1.5 s (Kotlin, JVM) and both cores give identical text for all its pages.
  `conformance/pdf/files/forms-*.pdf`.
- **Word gaps by advance widths** (amends round 5's «PDF text objects continue lines»): whether a text object that
  continues the line, or a `Td`/`TD`/`Tm` move along the line inside one, starts a new word is decided when its text is
  shown. When the horizontal position is known — unrotated text matrix (b = 0) and a font whose widths are read:
  simple fonts' `/Widths` from `/FirstChar` (`/MissingWidth` else), Type 0 Identity-H `/W` and `/DW`; advances
  follow `Tc`, `Tw` (one-byte code 32), `Tz` (saved by `q`, restored by `Q`) and `TJ` adjustments — a gap over
  0.15 em or under −0.5 em (em = font size × the matrix's a) is a space, anything closer joins the word. Unknown
  (no widths, Type 3, other CMaps, rotated text, after `T*`/`'`/`"`): a new object is a space and a move nothing, as
  before. Quartz's ligature objects («ﬂ», «ﬃ», «ﬁ» drawn apart at absolute positions) no longer split «flujo» into «fl
  ujo». The content-stream operators now pop all their operands (`Td` tx, `Tm` a b, `"` aw ac; `Tc`, `Tw`, `Tz` one
  number) in both cores. `conformance/pdf/files/text-gaps-*.pdf`.
- **Search hits are one line** (amends round 4's «Search hits carry ranges»): a hit's `text` has every run of line
  breaks (U+000A–U+000D, U+0085, U+2028, U+2029) as one space (none after a space or at the start), offsets of
  `matches` in that text; a result row that showed the snippet's first line hid matches on later lines (PDF text is
  one line per text line). `conformance/scenarios/trash_search.json`.
- **Lasso over busy pages**: the polygon's edges are grouped in horizontal bands and a stroke's crossing test only
  visits the edges near the stroke's box; the selection is exactly the plain scan's (tests compare both on random
  self-intersecting polygons). Over 2000 strokes × 40 points the lasso went from ≈ 1140 ms to ≈ 66 ms in a debug
  build (Kotlin ≈ 5 ms on the JVM).
- **CLI**: `export` without `--pdf`/`--png`/`--jpeg`/`--format` takes the format from `-o`'s extension (`.pdf`,
  `.png`, `.jpg`/`.jpeg`, `.libreta`, any case; another or none → `.libreta`), and a format that contradicts the
  extension is `invalid` («El formato png no coincide con la extensión de x.pdf») and writes nothing. The CLI's
  CoreText drawer shows a TeX error as the apps do: the source in red followed by MathJax's message, upright, the TeX
  it quotes in monospace.

### Cores, 2026-12-11 (Lecturas reader additions A3–A6)

- **A3 geometry oracle, as implemented.** PDFKit's `characterBounds(at:)` are ink-like boxes for punctuation, some
  capitals and old-style figures (Georgia), and its character indexes drift by one after each line break relative to
  its own `string`; the oracle therefore aligns each of our glyphs with `page.characterIndex(at:)` of the glyph's
  centre and requires, over the horizontal fixtures: ≥ 99 % of PDFKit centres within 1 pt of ours horizontally and
  inside our box vertically, and ≥ 90 % of both horizontal edges within 1 pt (the SPEC's «extent within 1 pt for
  ≥ 99 %» would test PDFKit's ink boxes, not our advance boxes). Text equality is still exact.
- **A3–A6 conformance inputs** are `pdf/files/reader-*.pdf`, built from the same builders as
  `LecturasReaderAdditionsTests` (`LecturasReaderConformance`), so the Kotlin runner reads committed files.

### Android app, 2026-12-10 (review round 3)

- **Palms never navigate**: besides never opening the long-press menu or undoing, palm contacts (`TOOL_TYPE_PALM`,
  `FLAG_CANCELED`, contacts over 20 mm) never pan, zoom or fling; a contact the system cancels as a palm restores the
  viewport the gesture started from.
- **Live inking draws only the wet stroke**: while a front-buffered stroke is written the canvas view is not redrawn
  (it was redrawn per pen sample); the page preview is drawn only under missing tiles.
- **Phones (compact width, checked at 360 dp)**: «Insertar» is pinned at the end of the tool row (the tools scroll,
  with an edge fade); the pens' contextual row shows as many favorite colors as leave the palette, the three widths
  and ☆ in view (2 to 7); the selection menu stays inside the canvas and wraps; the paper dialogs wrap their choices
  (paper colors as named circular swatches); the pages sheet opens fully expanded. Template previews on black paper
  are drawn on white. Low-contrast color swatches get a 1 dp onSurfaceVariant ring.
- **Library and editor parity with Mac/iPad**: folder chips count notebooks plus subfolders («elementos»); notebook
  cards end in « · PDF» when the first page is a PDF page, and the editor's page label when any page is; the pages
  panel has «Todas / Marcadas»; the ⋯ menu has «Renombrar libreta…» (not in the undo log, a notebook-level action).
- **Markdown emphasis** adds to the paragraph's style instead of toggling it (`**b**` in a heading stays bold), as in
  CommonMark; the Apple and CLI drawers are to follow (docs/ANDROID_NOTES.md "Not yet").
- **CA12 on Android** (amends round 2's «measured on the emulator's software renderer»): `make perf-android` boots the
  test AVD with the Mac's GPU (`-gpu host`); there pan/zoom over 2000 strokes measure p95 ≈ 17.5 ms and the 300-page
  open ≈ 0.46 s, within budget. It stays informational (never fails), and a physical S26 Ultra has not been measured.

### Android app, 2026-12-10 (review round 4)

- **Highlighter blend on screen** (follows the cores' round-3 «Highlighter on dark paper»): the painter composites
  the highlighter layer with its fills' blend (`PageRenderer.highlighterBlend`: normal on dark paper without a
  background, multiply elsewhere) in tiles, previews, thumbnails, PNG and PDF export, and the wet highlighter uses the
  same blend; it used to multiply the layer always, so highlights on «Negra» were a dark olive band.
- **Pen orientation**: the activity reads `AXIS_ORIENTATION` of stylus pointers as the window receives it and hands
  it to the canvas for that event only (`PenOrientation`); on Android 15 the event that reaches a view inside Compose's
  `AndroidView` reads 0, so every stroke stored azimuth 270°. The formula is unchanged.
- **Ink starts on the paper**: a pen (or drawing finger) that lands outside every page, more than 12 dp from the
  paper, stores nothing (a finger pans instead); a stroke that starts on the page and leaves it is kept. Palms
  (`TOOL_TYPE_PALM`, canceled, over 20 mm) never draw, also with «Dibujar con el dedo».
- **Typed text is saved when the app stops** (`ON_STOP`: Home, Recents, another app on top), as the iPad does when its
  scene stops being active; `fontScale` is a handled configuration change (no recreation with a box open).
- **Back in the library** closes, in this order, the drawer, the search (cleared), the current folder (to its parent;
  a top folder, Favoritas, Recientes and Papelera to «Todas»); only then does it leave the app. Opening the search
  focuses its field and shows the keyboard.
- **System bars follow a theme change** made while the app runs (`uiMode` is handled without recreating the activity).
- **Paper swatches** (amends round 3's Android previews): every template preview follows the Apple apps' rule
  («Paper swatches»: the top-left third of the page except «Lisa», «Cornell», «Fichas» and the columns, lines ≥ 0.75 dp, dots ≥ 0.8 dp,
  lines a quarter further from the paper's color); the new-notebook sheet's large preview keeps the whole page with
  the same minimums. Previews on black paper are still drawn on white.
- **Handwriting model offline**: after «Descargar», without internet nothing is requested; the row says «Sin conexión:
  el modelo se descargará cuando haya internet.» with «Reintentar» and «Cancelar», and the download starts by itself
  when a network with internet appears (unless cancelled). A download that has not finished after 2 minutes, or
  fails, says «No se pudo descargar el modelo de escritura…» with the same two buttons; ink stays ink meanwhile.
- **Small fixes**: thumbnails reserve their page's shape before they are drawn (the pages sheet of a 1–3 page
  notebook opened at the empty thumbnails' height); the rail's «Todas / Marcadas» chips wrap as whole chips; radio
  choices («Aplicar a», «Después de esta página / Al final») are one selectable row with their label.

### Android app, 2026-12-10 (review round 5)

- **Heavy pages** (CA12): a page's outlines are shared by all its drawing versions (`PageInk`): a new stroke outlines
  only itself, one display list per page is built at a time, jobs for superseded versions are dropped and their builds
  stop, and render threads no longer swallow errors (`OutOfMemoryError` surfaces). Off-clip items are skipped and the
  pencil grain is computed only where the stroke covers. A page with nothing rendered yet shows its paper (from the core's
  geometry) at once, with a thin loading bar while its ink renders. docs/ANDROID_NOTES.md "Rendering a heavy page".
- **The selection, eraser preview and pending strokes** are drawn as the tiles draw them: automatic ink resolved for
  the page's paper and the highlighter layer with `PageRenderer.highlighterBlend` (a selected highlight vanished on
  «Negra»).
- **Text starts on the paper**: with «Texto» a tap off the paper starts no box (a finger pans); new boxes are clamped
  into the page vertically too. While a box is edited, it and its TeX note stay 16 dp above the keyboard's text bar
  (the canvas may scroll past the last page for that, as on iPad).
- **A formula takes its run's size** (the cached SVG rescaled), so a formula in a heading is heading-sized, as in the
  Apple drawer.
- **Papelera** (follows «Permanent deletion»): every «Eliminar» there asks first, with the Apple apps' wording
  («¿Eliminar «Noche» definitivamente?» …; «Vaciar Papelera» with «(n elementos)»), the button in the error color.
  Rows are in sections (Libretas, Carpetas, Páginas) with the notebook's cover or the page's thumbnail, «Página n de
  «…»» (its former position: live and trashed pages of the notebook sorted before it, plus one) and «Se elimina en n
  días». Mac and iPad still lack the page number (open, App side).
- **Library search** is shown while it holds a query: coming back from a hit shows the field with the query (Back or ×
  clears it). Folder labels say «1 elemento» (Mac/iPad still say «1 elementos»: open, App side).

### Android app, 2026-12-10 (review round 6)

- **Typed text on ruled paper** (the user's finding «text boxes on ruled paper don't snap their baselines to the
  ruled lines»; follows «The box's first baseline sits on the handwriting's baseline, snapped to the nearest rule»):
  a box started with «Texto», «Nuevo texto aquí» or «Fórmula» on a ruled template puts its first baseline on the rule
  of the line it was started in — the first rule at or below the point, when it is at most one rule spacing away;
  above the first line's band (the header) and below the last rule the box starts 10 pt above the point, as on other
  papers. «Ajustar a los renglones» in the text tool's row (on by default, kept with the tool settings) turns it off,
  as on Mac and iPad. A box whose first baseline sits on a rule (±0.5 pt) keeps it there when its size, font or mode
  changes.
  Later lines keep the font's line height (forcing them onto the rules would need the paper in the text layout and
  would differ from the Apple drawer); lasso moves do not snap. The text field used for editing lays out its lines
  as the painter does (no font padding), so the text sits on the rule while typing. Same rule as the Apple apps'
  round 6 (which also snap pasted text; Android pastes only elements, which keep their place).
- **Search rows read `text` + `matches`** (follows the Apple apps' round 5): the library's results and the editor's
  search draw `text` with the matched UTF-16 ranges bold on a soft yellow (`SearchHighlight`, the same run rules:
  ranges out of bounds, empty, overlapping or cutting a surrogate pair are skipped); TalkBack reads the result's place
  and then its `text`. The legacy « » `snippet` is no longer read by any app.
- **TeX error message upright** (follows the Apple drawers' round 5): after the red source, MathJax's message is red,
  upright, at the run's size (it was italic at 0.8×), and the TeX it quotes («\foo») is in the source's monospace.
- **One emulator run at a time**: every Android instrumented run (`e2e-android`, `e2e-android-only`,
  `android-real-pdf`, `perf-android`) holds `/private/tmp/libreta-android.lock` from boot to shutdown; others wait,
  and a lock whose holder process is gone is taken over (docs/ANDROID_NOTES.md "Tests").
- **The scanned book on the device**: `make android-real-pdf` imports a real PDF through the app on the test AVD
  and searches it (opt-in; the file never enters the repository). With the cores' Form XObject fix, the user's
  446-page, 54 MB book imports through the app on the emulator (ART, software renderer) in ≈ 10.2 s, and
  «Cauchy-Riemann» (31 hits) and «analítica» (50) are found.

### Apple apps, 2026-12-09 (review round 3)

- **Selection after «Convertir a texto»**: the new text box takes the converted strokes' place in the selection
  (with «Mantener tinta» it is the selection); a selection never keeps ids of elements that no longer exist (pruned
  whenever a page's elements are reloaded), so its box and menu never act on deleted ink.
- **Markdown weights nest**: a heading's bold and a quote's italic belong to the block; `**` and `*` are flags of
  their own (`# a **b**` is bold throughout, as CommonMark renders it). A formula takes its run's size (the cached
  SVG rescaled, so a formula in a heading is heading-sized). `~~strike~~` is drawn as a line through the letters
  (half the x-height above the baseline, the font's underline thickness, the run's color), as Android's
  `StrikethroughSpan`; it used to be an underline. The CLI's copy of the drawer (`Sources/libreta/Render/`) still
  has to follow (open: outside the apps).
- **Banners**: besides errors and confirmations, a *warning* (exclamation mark, goes away like a notice) for what
  failed without blocking: TeX errors after editing, handwriting not recognized, undo conflicts.
- **«Insertar PDF»** asks «Después de esta página…» / «Al final…» first (as Android); an unreadable file is reported.
- **Vision retries** (amends "Recognition engines" for Mac and iPad, still on device): a line read with less than
  0.9 confidence (or not at all) is read again without language correction, with thicker ink and more white around
  it, and the surest reading wins; short words in block capitals were left as ink.
- **Euro in exported PDFs** (CA9, open: CoreGraphics): when an imported PDF uses a non-embedded standard font
  (Helvetica with WinAnsiEncoding), CoreGraphics re-embeds it with MacRomanEncoding and puts € at 0xDB, which the
  PDF standard (and pdftotext) reads as ¤: the exported text layer says «5 ¤» where the page shows «5 €». Every other
  character survives (accents, ‰, dashes, curly quotes; `RenderingTests.testExportedPDFBackgroundKeepsItsText`). An
  invisible text layer from the core's extractor would duplicate every word for selection and search, so it is not
  added; revisit if Apple fixes the mapping or if PDF backgrounds are ever written by the core (`PdfComposer`).
- **iPad keyboard**: the canvas runs under the on-screen keyboard and keeps the text box being typed, with its TeX
  error note, 16 pt above the keyboard's «Listo» bar; the zoom and hint chips hide while typing.
- **Paper swatches** (template pickers, previews) are the core's geometry drawn legibly: small ones show the top-left
  third of the page (whole page for «Lisa», «Cornell», «Fichas» and the columns), with lines ≥ 0.75 pt and dots ≥ 0.8 pt on screen.
- **Wording**: hints are worded per platform (Mac «Hacé clic…», iPad «Tocá…», «Escribí con el Apple Pencil…»);
  instructions use voseo, as Android; accessibility hints describe the result in the third person («Abre la
  libreta»), VoiceOver's convention.

### Apple apps, 2026-12-10 (review round 4)

- **«Negra» paper on screen** (follows the cores' «Highlighter on dark paper» and day-ink resolution): the apps'
  page scene maps every cached item through `PageRenderer.onPage` (day ink on black paper shows as its night
  counterpart, the highlighter layer composites with `PageRenderer.highlighterBlend`), and so do the wet and pending
  ink layers and the text-box editor's text color; they used to multiply the highlighter always and draw dark ink
  as stored, so highlights and default ink were invisible on «Negra».
- **Selection menu (iPad)** clears the rotate handle: it sits above the selection by at least the handle's distance
  plus its touch tolerance (`PadSelectionMenuPlacement`), else below the box, and stays inside the canvas.
- **Pencil strokes are never cancelled by a finger or palm** (amends round 2's palm rejection on iPad): while the
  ink recognizer tracks the Pencil, other touches are ignored; a finger stroke is still cancelled by a second
  finger (pan / zoom). A touch set that arrives together with the Pencil tracks the Pencil.
- **Selection to another page**: while a selection is dragged the canvas auto-scrolls near its top or bottom edge
  (56 pt band, up to 1100 pt/s, quadratic), keeping the source page loaded; a selection released over a page
  thumbnail («Mover aquí») moves to that page in one undo step, in the same place, shifted only as much as needed to
  stay on a smaller page, and the canvas goes there.
- **Markdown blocks** (amends the round-3 Markdown rules for the Apple drawer): tables are laid out in columns with
  a gap (≥ 1.2 em) and the separator's alignments, header bold with a rule under it; lists nest by indentation
  (CommonMark-like content indent), numbers of any width hang («10.» aligns with «9.»); continuation lines keep the
  item's indent; links show their text in the link color, underlined (no URL); `---` / `***` / `___` draw a
  horizontal rule; quotes draw a bar at the left. A formula that does not typeset shows its TeX in red followed by
  MathJax's message («(Undefined control sequence \foo)»), on screen, in thumbnails and in exported PDFs. The CLI's
  drawer and Android's `TextBoxPainter` are to follow (open: outside the Apple apps).
- **PDF export runs in the background** (amends "PDF · Export" for the apps): the PDF is written page by page into
  the chosen file (Mac) or a temporary file then shared (iPad), off the main thread, with a progress banner
  («Exportando PDF…», «n de N páginas», «Cancelar»); the file appears only when complete (written beside it and
  moved into place), a cancelled or failed export leaves no file and keeps an existing one; one export at a time. Output is the core exporter's (same pages, text layer and budget rules; `PDFStreamExporter`).
- **Chrome**: iPad: one sidebar toggle in the library (the system's is removed), the zoom chip at the bottom right,
  the tool row shows a fade and a chevron («Más opciones» / «Volver al principio de la barra») on the side that hides
  tools. Mac: the library sidebar's note «Biblioteca local de este dispositivo · Sin sincronización» is drawn under
  the list (macOS `.sidebar` lists draw no section footers). Both: a «Portada» tile tops the page thumbnails; clicking
  or tapping it opens «Cambiar portada» for the open notebook.
- **Still open**: € exported as ¤ with re-embedded standard fonts (round 3, CoreGraphics) is unchanged.

### Apple apps, 2026-12-10 (review round 5)

- **«Escritura a texto» pause** (amends round 1's «When», now as Android's decision): the 0.8 s pause runs only between
  strokes. Pen down stops it; the pen lifting (a stored stroke, a cancelled one, a gesture or a pen tap) starts it
  again. A cursive word written in one long stroke no longer has the words before it recognized under the pen.
- **No draw-and-hold in «Escritura a texto»**: shape snapping applies to the pens and to «Formas» without a chosen
  shape, never to handwriting (a pen resting at the end of an «l» or an «O» stays a letter).
- **Search rows read `text` + `matches`** (follows the cores' round-4 «Search hits carry ranges»): the library's
  results and the editors' search on Mac and iPad draw `text` with the matched UTF-16 ranges in bold on yellow, and
  VoiceOver reads `text`; the user's own « » are shown as typed. Android's `Snippet` is to follow (outside the Apple
  apps).
- **TeX error message upright** (amends round 4's rendered TeX errors for the Apple drawer): MathJax's message after
  the red source is upright, and the TeX it quotes («\foo») is in the source's monospace; in italic sans the backslash
  read as a bar («|foo»). Android's `TextBoxPainter` still draws the message in italics (open: outside the Apple apps).
- **iPad input hint chip**: shown for 6 s when the editor opens or the input mode changes, gone at the first stroke,
  and never takes touches (a stroke started on it reaches the canvas). The rail's «Seleccionar» and the width button
  are 44 pt targets («Seleccionar» becomes a labeled icon at accessibility text sizes); the hint and the rail's page
  numbers use the primary text color.
- **Current page while typing**: «Página n de N» is the page of the text box being typed in, also when the iPad canvas
  scrolls the box above the keyboard and the next page fills the view.
- **Mac new-notebook sheet**: «Título» is not focused when the sheet opens; focused, macOS opened its contacts AutoFill
  panel under it, over the cover colors and «Foto propia…» (AppKit has no content type that opts out).
- **iPad UI tests and rotation**: a simulator that ignores rotation fails the portrait test with
  `SIMULATOR-ORIENTATION-STUCK`; `make e2e-ipad` then reboots it and, when that was the only failure, runs that test
  again.

### Apple apps, 2026-12-10 (review round 6)

- **Typed text on ruled paper** (finding: text boxes did not sit on the ruling): a new text box (tap or click with
  «Texto», «Fórmula», pasted text) on a `ruled-*` page puts its first baseline on the rule under the tap — the first
  rule of the paper's layout (`PaperGeometry.layout`, the rules that are drawn and that converted handwriting snaps
  to) at or below the tap, at most one rule spacing below it; above the first rule, below the last one, or when the
  box would leave the page, the box starts where tapped. «Ajustar a los renglones» in the text tool's options (on by
  default, kept with the tool settings) turns it off. Only the first baseline is aligned: the following lines keep
  the font's line height. **Open:** aligning the line height to the rule spacing needs a line pitch stored in the
  text element (a new optional `TextData` field drawn by every drawer: the apps', the CLI's and Android's
  `TextBoxPainter`, pinned in conformance), a data-model change for the cores; Android's twin of the baseline rule
  is outside the Apple apps.
- **Papelera rows** (follows Android's round 5): pages read «Página n de «…»» (n = 1 + the notebook's live and
  trashed pages whose sort key comes first, `LibraryFormat.formerPageNumber`), and every row says «Se elimina en n
  días» / «mañana» / «hoy» (the whole days left of the 30, rounded up, as Android's `Formatting.purge`).
- **Plurals**: «1 elemento» (folder chips' VoiceOver label, «Vaciar Papelera»), `LibraryFormat.items`.
- **Store refusals of typed text**: a text box the store refuses (its page was trashed by another window or the
  CLI meanwhile, a sort key past the cap…) says «No se pudo guardar el texto: <the core's message>» in the editor;
  when the refusal happens as the editor closes (back to the library, opening another notebook), the message moves
  to the app's banner instead of leaving with the editor.
- **Scanned PDFs** (the user's book, OCR inside Form XObjects): the apps import through the core, so its words are
  found by the library and editor searches; `Round6Tests.testOCRTextInsideFormXObjectsIsSearchable` imports
  `conformance/pdf/files/forms-ocr.pdf` through `LibraryModel.importFile`.

### Receiving notes from Lecturas, 2026-12-11

Decisions taken where «Receiving notes from Lecturas» leaves room. Both cores follow them; `scenarios/receive.json`
pins them.

- **Schema**: the two tables are schema version 2 (the first migration after v1); `received_items` also gets an
  index on `page_id` (the `ON DELETE SET NULL` of a page deleted for good would otherwise scan the table).
- **Where appended pages go**: after the greatest sort key of the notebook's pages, Papelera included (as
  `addPage(at: .end)` does), not only the live ones: visibly after the last live page, and a trashed page restored
  later never shares a sort key with a received one.
- **How**: the file is imported by the ordinary streaming import into a staged notebook inside the same transaction;
  the `append` rules are checked once the whole file is valid and before any asset is stored; when every item had
  already arrived the receive stops there (no asset stored, no transaction, nothing written). Otherwise the staged
  pages that were already received are deleted, the others are moved into the target notebook (or the staged notebook
  becomes the new one), and the staged notebook row is removed. The link's `source` and `updated_at` follow the last
  receive.
- **`receiveArchive` without `append`** is `invalid` «El archivo .libreta no es válido: falta append»; `openArchive`
  imports such a file. `append: null` counts as absent.
- **Message wording** (CLI human output, Mac/iPad notice banner, Android snackbar; `ArchiveReceiveResult.message`):
  singular «1 página», «Se agregó 1 página de … a «…»»; `source` sanitized like a title (empty → «otra app»).
- **Navigation**: the apps open the received notebook at its first appended page, at its last live page when nothing
  was new; an editor already showing that notebook reloads its pages first.
- **CLI `--folder`** only places a notebook the receive creates (an existing linked notebook is never moved).
- **Android LR7 test**: the «other package» is the instrumentation's test APK (`dev.libreta.app.test`), whose
  `LecturasTestProvider` (src/androidTest only) serves the conformance archives; the app's manifest is unchanged.
- **Fixtures**: Libreta's corpus is written by `conformance/scenarios/make-receive.py` from this SPEC; the packages
  Lecturas' writer produced (`../lecturas/conformance/notes/libreta/sheets.libreta`, `copy.libreta`) are received by
  `ReceiveTests` in both cores when that checkout exists (skipped otherwise).

### Receiving notes from Lecturas, 2026-12-11 (Lecturas core review, round 1)

- **Assets of skipped items**: the streaming import stores a file's assets before its transaction, so a receive that
  drops staged pages whose items had already arrived (or that loses a race and finds nothing new) could leave those
  assets unreferenced until the next Papelera purge. Both cores now run `collectGarbage()` right after such a receive
  (only then: a receive that stops at `inspect` stores nothing). Pinned by `ReceiveTests.test_skippedItemsLeaveNoOrphanAssets`
  and Kotlin `ReceiveTest.skippedItemsLeaveNoOrphanAssets`.
- **The link when Libreta moves to a new device (implemented 2026-12-12, both cores)**: a plain `.libreta` export does not
  carry `notebook_links` / `received_items`, so after moving a received notebook by export and import the next send
  from Lecturas creates a second «Notas — …» with every sheet. Decision: `exportNotebook` of a notebook that is the
  live target of a link writes an optional top-level `link` object `{key, source, receivedItems: [{key, pageId}]}`
  (page ids the file's own, only items whose page is exported); `importNotebook` / `openArchive` restore the link and
  the received keys when no live notebook holds that key (otherwise the notebook is imported unlinked, as today). It
  is additive like `append`; that older readers ignore it is to be checked in both cores when it is implemented. Falling back on title matching was rejected: titles change and repeat.
  This must land in both cores, with `scenarios/receive.json` cases, before Lecturas ships any backup or restore of
  notes (docs/RFC.md of Lecturas, «Propuesta: respaldo de libros»).
  Implemented as decided (`ArchiveLink`, `LibretaArchive+Link.swift`, Kotlin `ArchiveLink.kt`): the link is written
  for a whole live notebook (not for page exports or `append` packages); its source is the newest link row of the
  key; items are listed in page order. On import it is validated strictly (a malformed `link` refuses the file with
  `invalid`, «link.… no es válido», nothing written); extra keys inside it are ignored. It is restored only when no
  live notebook holds the key; a trashed holder does not count. `appendPages` (A11) never restores a link. Older
  readers ignore the unknown root key (both cores parse root objects field by field). Pinned by the last 27 steps of
  `scenarios/receive.json` (both runners).

### Core additions for Lecturas, 2026-12-12 (Libreta review, round 2: Kotlin A10 and the A10–A13 corpus)

- **Kotlin A10** (`PdfObjects.kt`) is a step-for-step port of the Swift reader, not Lienzo's `PdfDocument` (whose
  recovery rules differ), so both cores report the same `problems` and `verified`; it reads through A9's `PdfSource`, so
  a file larger than the heap is indexed without being loaded (`LargePdfSourceTest` indexes the 420 MiB fixture under
  `-Xmx256m`). Integers, object numbers and generations are `Long` in Kotlin (Swift `Int` on 64-bit). Sources over
  2 GiB are refused there («El PDF es demasiado grande»).
- **Hostile numbers in the object index** (both cores; they trapped in Swift): an offset outside the file (negative or
  past the end `/Prev`, `/XRefStm`, table entry or object-stream offset, or a sum that overflows) reads as "nothing
  there" and is reported like any wrong offset; an xref subsection or `/Index` range whose object numbers would pass
  2³¹ − 1 makes its section broken; a stream `/Length` beyond the file falls back to `endstream`; xref and object
  streams over 16 MiB raw are refused like those over 16 MiB decoded; a name's `#` takes exactly two hex digits (a
  sign is no hex digit); `PDFObjectWriter.number` writes non-finite values as `0` and clamps magnitudes ≥ 10¹⁵ to
  ±999999999999999. Valid files read exactly as before.
- **Corpus**: `pdf/objindex.json` (A10), `scenarios/export_pages.json`, `import_policy.json` (A11), `purge.json`
  (A12) and, beyond the list above, `log_scope.json` (A13), run by both runners. Scenario steps report `idMap` as
  `[[old, new], …]` in archive order, since an object keyed by generated ids is named in a run-dependent order.
- **Undo after `purgePages`**: an operation of a session whose page was purged is refused on undo with `conflict`
  «Otro cambio impide deshacer» (the operation log keeps it; `purgeNotebook` removes the notebook's log). Pinned by
  `purge.json`.

## Network policy for personal sync (0.2.0)

This policy amends CA15 and supersedes the earlier network exclusivity. Offline editing remains the default. Allowed
network uses, each with its own consent: the individually authorized handwriting model download (Android), Drive backup
where enabled (Android, stage 2) and foreground personal sync on local interfaces
([PRD](../../docs/2026/12-15-sincronizacion-local/PRD.md), [RFC](../../docs/2026/12-15-sincronizacion-local/RFC.md)).
No authorization implies another. No sync analytics, no external endpoints, no internet relay, no background discovery,
no App Transport Security exception and no network entitlement.

What personal sync may do (Libreta and LibretaPad on Apple; the Android app likewise; never Lecturas, which links only
`LibretaCore`):

- **Consent first.** Nothing runs until the user taps «Activar sincronización local» in «Mis dispositivos».
  Before that the app creates no identity, adds no `mochila_sync_*` table to the library, and opens no listener,
  connection or Bonjour browser. Consent is stored in the library and can be withdrawn («Desactivar sincronización»).
- **Foreground only.** Browsing, advertising, listening and rounds run only while the app is active (macOS
  `applicationDidBecomeActive` / `applicationWillResignActive`, iPad `scenePhase == .active`) and all stop together on
  resign-active or background, on pause and when the OS denies local-network access.
- **Pause.** While paused nothing runs; «Sincronizar ahora» runs exactly one foreground encounter with the named device
  and pause stays on.
- **Protocol surface.** Bonjour `_mochila._tcp` with a rotating random alias and TXT `v` and `app` only; a TLS 1.3
  listener on local interfaces with mutual authentication and pinned P-256 keys (SPKI SHA-256); unknown keys reach it
  only during the two-minute pairing window opened by «Mostrar código QR» or «Comparar código de verificación». Code
  (SAS) pairing is on since 2026-12-17, released without active-interception tests (accepted risk, REVIEW.md «Code
  pairing gate»): both screens open a code window, the lower key fingerprint dials and both users confirm the code.
- **Identity.** A per-app P-256 key created at first consent in the Keychain, this device only, never synchronized
  (in memory under `LIBRETA_UI_TESTING=1`).
- **Declared keys.** Info.plist carries only `NSLocalNetworkUsageDescription` («Libreta usa la red local para encontrar
  tus dispositivos vinculados y sincronizar las libretas que elijas. Nada sale de tu red.») and `NSBonjourServices`
  equal to exactly `[_mochila._tcp]`; the iPad camera text also names QR pairing.
- **Where the code lives.** Network APIs (`MochilaSyncNet`, Network.framework, interface addresses) appear only in
  `App/Shared/Sync`; no app source uses `URLSession`, web views or URL opening.
- **Test-environment substitutes.** Debug builds under `MOCHILA_SYNC_E2E=1` accept a typed QR payload instead of the
  camera, expose the displayed QR as an accessibility value, and take `MOCHILA_SYNC_ENDPOINT`,
  `MOCHILA_SYNC_PORT`, `MOCHILA_SYNC_FREE_MB` and `MOCHILA_SYNC_DIAGNOSTICS` for the simulator harness (`sync/e2e`;
  the older `MOCHILA_SYNC_E2E_*` spellings are accepted as aliases). Under `MOCHILA_SYNC_E2E=1` the Debug identity
  lives in the throwaway library (`sync-e2e-identity/<app>.p256`) instead of the login keychain, or in
  `MOCHILA_SYNC_KEY_DIR` when set (kept across the harness' restarts). Android debuggable builds read the same hooks as
  the system properties `mochila.sync.e2e`, `.port`, `.endpoint`, `.freeMB` and `.diagnostics`, set by the step test. They are compiled out of Release (`App/Shared/Sync/SyncReleaseGuard.swift` fails the Release build if
  they leak) and are never product behavior.

Tests: LibretaTests/NoNetworkTests and LibretaPadTests/NoNetworkPadTests (APIs only in `Shared/Sync`, exact Info.plist
keys, no entitlements, Lecturas declares none, e2e hooks Debug-only); LibretaTests/SyncConsentTests (no listener or
browser before consent, everything stops on resign-active, one manual encounter while paused);
sync/Tests/MochilaSyncNetTests/SyncControllerTests (pairing, selection, a round, pause and forget over localhost TLS).
On devices (Carlos, manual): zero sync packets and listeners before opt-in, after denial, in background and during
pause, with backup and handwriting enabled to check separate consent and traffic attribution.

## Personal sync: what 0.2.0 delivers (status 2026-12-17)

The rules above bound the network. This section records what the sync code does today, so tests and manual checks
target real behavior ([CHANGES](../../docs/2026/12-15-sincronizacion-local/CHANGES.md),
[WIRE](../../docs/2026/12-15-sincronizacion-local/WIRE.md) «Libreta documents»,
[manual device guide](../../docs/2026/12-15-sincronizacion-local/MANUAL-DEVICE-TESTS.md)).

- **Documents.** Each folder and each notebook is one sync document. A notebook carries its pages, elements, PDF
  backgrounds and assets. A page removed on another device goes to the Papelera here.
- **Placement.** A folder shared with its subtree arrives with its subfolders and notebooks in place. A parent
  outside every grant travels as null and keeps the receiver's placement. In a library grant, a move to the root
  propagates. A notebook whose folder has not arrived waits where it is, with no placeholder folder, and moves under
  the folder when it arrives. A received document whose folder is in this device's Papelera goes to the root, like a
  local restore, and waits for that folder (the Papelera's purge never deletes it). A folder deleted on another device goes to the Papelera alone. Its notebooks and
  subfolders follow only through their own deletions, so one with local edits is kept for review.
- **Received placements stay inside the pair.** A received `parentId` or `folderId` that names a folder outside the
  sender's pair scope (the documents of its active grants here) is ignored like a redacted parent: the local
  placement stays, so a peer can never move a shared document into a folder it was not given.
- **Scope exits.** A folder or notebook that leaves every active grant while still live here (moved out of a shared
  folder, a deselected root) is recorded in `libreta_sync_exits` and exports as an `exit` (no records, no
  destination) until it is back in scope. The receiver never trashes on `exit`: when the document's parent is still
  shared with the sender it is detached to the library root and «salió de la selección» says so; otherwise it keeps
  its place. Edits made after the exit on either side stay local: since review fix 3 they are recorded as a local
  content revision (`libreta_sync_detached`), so a peer that moves the document back into the selection never
  fast-forwards over them. A side with no detached edits is placed back by the peer's update; a side with detached
  edits keeps its copy until it is moved back there too, and then «Revisar versiones» opens. One revision serves
  every peer, so a document that leaves the scope of one pair but stays in another pair's scope sends no exit to the
  first peer (known limit, WIRE «Libreta documents»).
- **Lecturas handoffs.** A receive from Lecturas is one write, so sync sees the whole «Notas — <Título>» notebook or
  nothing. The link from the book to that notebook (`notebook_links`, `received_items`) stays on the device that
  received it. A later Lecturas send for the same book on another device creates its own «Notas — <Título>» there,
  and both notebooks sync as separate documents.
- **Adapter.** `LibretaSyncAdapter` (SwiftPM target `LibretaSync`, Gradle `dev.libreta:sync`) is the same in both
  languages. The apps (macOS, iPad, Android) and the `libreta sync` CLI use it. It creates `libreta_sync_objects`,
  `libreta_sync_approvals`, `libreta_sync_scope`, `libreta_sync_exits`, `libreta_sync_detached`,
  `libreta_sync_reviews`, `libreta_sync_review_objects` and `libreta_sync_pins` (assets a review keeps) on enable
  (`libreta_sync_pending_parents` also on first apply), never in a migration, so Lecturas stores never get them.
- **Reviews, trash and duplicates.** Divergent edits can be kept as a review input. They resolve as keep local,
  keep remote or keep both. Keep both is refused when the received side is a deletion. Deletions restore from the
  synchronized Papelera and are purged after the retention. The Papelera lists each synchronized deletion once, in
  its sync section (the local row is hidden), and «Vaciar Papelera» keeps it until that retention ends; a restore of a
  document already gone here drops its row and says so. «Revisar versiones» cards read «N páginas, M elementos ·
  «excerpt of the latest edited text»». A suspected duplicate can be relinked to the remote
  document. Since fix-2 a divergence or an unknown base found in a round opens «Revisar versiones» in that same
  round (review plans with a `base`, stored through the review ledger), as do the ledger APIs and the CLI.
- **Pages.** Received page sort keys may tie (a key freed by a purge on one device is reused while another still
  has the page in its Papelera): ties are accepted and ordered by page id, and restoring a page whose key a live page
  now holds re-keys it right after that page.
- **Known limits.** `libreta_sync_objects` is collected on enable and after each purge (fix-2): payloads no
  current head, plan or open review references are deleted. A receiver holds only manifests in memory: the engine hashes
  staged assets in 1 MiB chunks, the apply checks each asset through a memory map (no heap copy) and links it into
  the library (the peak for a 200 MB PDF is to be measured on devices,
  MANUAL-DEVICE-TESTS §11). Code (SAS) pairing has only in-process tests; comparing codes between two physical devices
  is a manual check.
- **CLI.** `libreta sync enable|identity|pair|grant|approve|serve|connect|status|revoke|forget`. The CLI keeps its own
  key in a 0600 file. `make sync-test`, `make sync-interop` (Swift CLI with Kotlin over 127.0.0.1 TLS) and the opt-in
  `make sync-perf` cover it. `make sync-e2e` runs the same-network simulator harness by hand.
