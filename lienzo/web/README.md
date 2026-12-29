# Lienzo web

Lienzo en el navegador, sin servidor: la app es un sitio estático y la biblioteca (SQLite compilado a
WebAssembly) vive en el almacenamiento del propio navegador. Como en las apps nativas, los tableros viajan
entre dispositivos como archivos `.lienzo`:

- **Abrir**: "Abrir" en la barra de herramientas, soltar el archivo sobre la ventana, o (con la app instalada
  como PWA en Chrome / Edge) abrir el `.lienzo` desde el sistema.
- **Descargar**: "Descargar" exporta el tablero abierto como `.lienzo` (con sus imágenes), Markdown o JSON,
  con o sin sub-tableros. El `.lienzo` se importa tal cual en las apps de macOS, iPad y Android.

La interfaz está en español; el código y esta documentación técnica, en inglés a partir de aquí.

## Layout

| Path | Contents |
| --- | --- |
| `src/core/` | TypeScript port of LienzoCore (third implementation after Swift and Kotlin), 1:1 with the Kotlin core: models, SQLite store, writer operations, batches / undo / review, trash, graph, plans, wiki links, `.lienzo` exchange. Synchronous, over the official SQLite WASM build (FTS5 included). |
| `src/app/` | The app: `model.ts` (state and commands, twin of the native `AppModel`), `canvas/` (cards, pointer input, connections, minimap, editors), `ui/` (toolbar, sidebar, inspector, activity, palette, board map, dialogs), `insert.ts` (paste, drop, import, export), `previews.ts` (link previews), `persist.ts` (IndexedDB). |
| `tests/conformance/` | Runner of the shared corpus in `../conformance` (the same cases the Swift and Kotlin cores reproduce). |
| `tests/core/`, `tests/app/` | Store API smoke tests, `.lienzo` round trips over the corpus archives, app logic. |
| `e2e/` | Browser tests (Playwright + Chromium) against the dev server. |

## Commands

```sh
npm install
npm run dev        # http://localhost:5173
npm run build      # type-check + static bundle in dist/ (serve it from any path; works offline once loaded)
npm test           # unit + conformance tests (vitest, Node)
npm run e2e        # browser tests (needs Chromium: `npx playwright install chromium`)
```

## Deployment

<https://lienzo.mochila.page> is the Vercel project `lienzo-web` (root directory `lienzo/web`, settings in `vercel.json`).
It builds and publishes every push to `main`. The library belongs to the address it was made in: moving to another one
means downloading the boards as `.lienzo` and opening them there.

## How it stores data

- The whole library is one SQLite database kept in memory and written to IndexedDB (database `lienzo`) after
  every committed change; image bytes are stored next to it, one record per asset.
- One tab owns the library at a time (Web Locks). A second tab offers to take over; the first one then stops
  saving and says so.
- Nothing leaves the browser except what a card asks for: link previews fetch the page (only when the site
  allows cross-origin reads), YouTube titles come from YouTube's oEmbed endpoint, and videos play in a
  `youtube-nocookie.com` frame.
- Browser storage can be cleared by the browser or the user: `.lienzo` exports are the backup.
- A library that fails to open is never replaced silently: the start screen offers to retry, download the raw
  SQLite file, or start a new library.
- Opening an imported board may load preview images of its link cards from their sites (as the native apps do).

## Differences from the native apps

A browser tab cannot do everything a native app does. These parts are not in the web version:

- **CLI, MCP server and live agent edits.** Agents work on the Mac library. Boards an agent wrote still
  arrive through `.lienzo` files: their cards are highlighted on import, the activity panel lists the
  batches, and agent authorship is kept when the board is exported again untouched.
- **Device sync over the local network** (stage 2 of the native apps): browsers cannot open the TLS / Bonjour
  connections it uses.
- **Full link previews.** Most sites do not allow cross-origin reads, so a link card may show only its
  address; preview images are shown from their URL when they cannot be stored. PDF previews are not rendered.
- **System integrations**: share sheets, "Mostrar en Finder" (replaced by "Descargar imagen"), menu bar.
- Shortcuts a browser reserves (⌘N, ⌘T, ⌘W…) have plain-key alternates: press `?` in the app for the list.

## Conformance

`npm test` runs the shared corpus: every pure case except the PDF / preview-imaging functions, and scenarios
`s01`–`s14` step by step against the same goldens as Swift and Kotlin. Scenarios `s15`–`s19` exercise the
native link-preview stack (HTTP fixtures, image re-encoding, PDF parsing), which the web core does not port;
they run up to their first preview step and report where they stopped.
