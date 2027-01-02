# Lienzo — build spec (stage 1)

Source of truth for implementation. Human-facing RFC (Spanish): a private Claude artifact, not public
UI mockups: a private Claude artifact, not public

Lienzo is a native macOS app (Milanote-like) for visual maps of notes, links, images and YouTube videos,
with hierarchical boards. It is **AI native**: a CLI (`lienzo`) and an MCP server (`lienzo mcp`) let agents
read, navigate and edit the same boards the user edits, live. Storage is local SQLite. No accounts/cloud in stage 1.

UI language: Spanish (all user-visible strings). Code, identifiers, comments, CLI flags: English.
CLI human-readable messages may be English; JSON keys English.

## Decisions (defaults for open questions)
- macOS 14+, Swift 6 toolchain (language mode 5 is fine), SwiftUI + AppKit where needed.
- iPhone app: NOT in this build (keep LienzoCore free of AppKit so iOS can reuse it later).
- Dark mode: follow system appearance (use semantic colors; card tints adapt).
- Agents edit freely by default (board permission default `free`).
- "Ask Claude Code" field in the app: NOT in this build.
- App is not sandboxed (CLI and app share the same files). Ad-hoc signing for local builds.

## Repository layout (~/Projects/lienzo)
```
Package.swift                 SwiftPM: LienzoCore (library), lienzo (CLI executable), tests
Sources/LienzoCore/           shared core (no AppKit/UIKit imports; Foundation + SQLite3 only)
Sources/lienzo/               CLI + MCP server
Tests/LienzoCoreTests/        core unit tests (XCTest)
Tests/LienzoCLITests/         CLI + MCP end-to-end tests (run the built binary as a subprocess)
App/project.yml               XcodeGen spec -> App/Lienzo.xcodeproj (generated, gitignored)
App/Lienzo/                   macOS app sources (SwiftUI/AppKit)
App/LienzoUITests/            XCUITest e2e suite
skill/lienzo/SKILL.md         Claude Code skill (+ examples/)
scripts/                      e2e helpers (durability, perf, etc.)
Makefile                      build, test, e2e, install targets
docs/SPEC.md                  this file
docs/CORE_API.md              public API of LienzoCore (written by the core implementer)
```

## Storage
- Library dir: `$LIENZO_HOME` if set, else `~/Library/Application Support/Lienzo/`.
  Contains `lienzo.sqlite` (+ -wal/-shm) and `assets/<sha256>` (raw bytes, no extension; mime in DB).
- SQLite: WAL mode, `busy_timeout=5000`, every write in `BEGIN IMMEDIATE`. Schema versioned via `PRAGMA user_version` migrations.
- IDs: 10-char random from alphabet `abcdefghijkmnpqrstuvwxyz23456789`. Generated client-side.
- Every row (boards, items, connections): `created_at`, `updated_at` (unix seconds REAL), `updated_by` (actor), `version` (INTEGER, +1 per change), `deleted` (0/1 soft delete).

### Tables
| Table | Columns |
| --- | --- |
| boards | id, title, parent_id (nullable; tree, exactly one parent), permission (`free`\|`confirm`\|`readonly`), folder_id (nullable, schema v4: the folder of a top-level board, see «Folders»), created_at, updated_at, updated_by, version, deleted |
| folders | id, title, parent_id (nullable: parent folder), created_at, updated_at, updated_by, version, deleted (schema v4, see «Folders») |
| items | id, board_id, kind, x, y, w, h (nullable = auto height), z, color (nullable), parent_item_id (column membership, nullable), sort_index (order inside a column), content (JSON), created_at, updated_at, updated_by, version, deleted |
| connections | id, board_id, from_id, to_id, label, color, style, shape (nullable: `straight`\|`curved`\|`elbow`), points (nullable; JSON array of `{x,y}` bend points relative to the midpoint between both card centers), created_at, updated_at, updated_by, version, deleted |
| assets | id (sha256 hex), mime, size, original_name, width, height, created_at |
| batches | id, actor, intent, status (`applied`\|`pending`\|`undone`\|`discarded`), created_at |
| changes | seq INTEGER PK AUTOINCREMENT, batch_id, board_id (null for folders), entity (`board`\|`item`\|`connection`\|`folder`), entity_id, op (`create`\|`update`\|`delete`), actor, before (JSON row or null), after (JSON row or null), at |
| links | source_board_id, source_item_id (nullable), target_board_id, target_item_id (nullable), kind (`child`\|`ref`\|`wiki`\|`connection`) — derived index rebuilt for an item/board on every write |
| items_fts | FTS5 over item text: note text, titles, urls, summaries (+ board titles via a separate fts or LIKE) |

### Item kinds and `content` JSON
- `note`: `{text, look?, icon?, fontSize?}` markdown. `look`/`icon`: drawn as an element (sticky, free text, shape, system piece).
  `fontSize` (free text only, `look` = `text`): size of the letters in board units, 8…400, absent = 18 (see «Text sizes»). Checklists are markdown `- [ ]`. Wiki links `[[Board title]]` or `[[Board title#Card title]]`.
- `link`: `{url, title?, summary?, imageURL?, imageAssetId?, iconAssetId?, siteName?, contentType?}`. Metadata fetched async (see "Link previews").
- `video`: `{url, videoId, title?, imageURL?, imageAssetId?, channel?}` YouTube. Detection covers youtube.com/watch?v=, youtu.be/, /shorts/, /embed/, /live/.
- `image`: `{assetId, title?}`; w/h from image aspect ratio.
- `board`: child board card `{linkedBoardId}` (the card that lives in the parent; creating a child board creates this card).
- `ref`: reference card `{linkedBoardId, linkedItemId?}` to any board or a specific card in another board. Cycles allowed.
- `column`: `{title}`; contains items via `parent_item_id` + `sort_index`.

### Link previews (added 2026-12-07)
Pasting/dropping/adding a URL must produce a card with an image and a title automatically, on every platform (macOS, iPad, Android; CLI/MCP too).
Resolution chain (core, identical in Swift and Kotlin, pinned by the conformance corpus with recorded HTTP fixtures — no live network in tests):
1. YouTube (all URL forms): oEmbed title + channel; thumbnail `maxresdefault` → `hqdefault` fallback; when oEmbed has no title (videos that cannot be embedded) or no thumbnail loads, the watch page's Open Graph title/image fill the gap.
2. HTML: follow HTTP redirects (≤ 10) and `<meta http-equiv="refresh">` (≤ 3); title from `og:title` → `twitter:title` → `<title>` → `<h1>` (never one inside `<noscript>`), and a title that only names the site ("Reddit") loses to the readable form of the URL's path; summary from `og:description`/`description`; image from `og:image`/`og:image:secure_url` → `twitter:image` → `<link rel="image_src">` → first large `<img>` in `<article>`/`<main>`, tried in that order (up to 3 candidates) until one downloads; relative URLs resolved against the final URL; HTML entities decoded; charset honored.
3. Site icon fallback when there is no preview image: `apple-touch-icon` → `<link rel="icon">` (largest) → `/favicon.ico`, stored as `iconAssetId` and shown next to the title.
4. PDFs (by Content-Type or `.pdf`): title from PDF metadata (unless it is junk such as a file name, the URL's own file name or "Microsoft Word - …") → first text line; first page rendered as the preview image. Decoding is bounded (a small PDF that inflates to gigabytes — a decompression bomb — is judged from its stream sizes before decoding: no render past the budget, the title/first line still used), and so is the work: a CMap creates at most 65 536 entries, a first page drawing more than 50 000 operators is not rendered, and reading and rendering each stop at the preview's deadline (at least 3 s). PDFs larger than 20 MB (the download cap) are not parsed: they get the file name as title and the site icon (a documented limit). arXiv `/pdf/<id>` and `/abs/<id>` use the abs page metadata (title, authors in summary).
5. Bot-blocked (captcha / Cloudflare / AWS WAF challenge pages) or failed fetches: retry once with a desktop-browser User-Agent; if still nothing, title = readable form of the URL (host + last path segment, de-slugged), siteName = host. Never leave the card showing a bare URL as title when a better title can be derived.
Images are downloaded once (size cap 5 MB, downscaled to max 1200 px) into the asset store (`imageAssetId`), so previews work offline and travel inside `.lienzo` exports; `imageURL` is kept as the source. Fetch timeout 8 s per request and 20 s per preview; pasting several URLs writes each card's preview as soon as it arrives (one undo step); a card deleted while its preview loads gets it anyway, so undoing the delete brings it back complete; a host that cannot be reached is asked only once (no retry, no favicon). `http://` URLs work in every app (App Transport Security / Android cleartext allowed). SSRF guard: unless the URL the user gave is itself on a private network (a private address or `.local` name, or a name that resolves to a private address: intranet, LAN, Tailscale), nothing a page points to (redirects, refresh, images, icons) is fetched from loopback / LAN / link-local addresses, also when a public name resolves to one; a name counts as private only when every address it resolves to is private (a public + loopback answer keeps the guard). `lienzo add image <url>` / MCP image URLs download under the same rules (5 MB cap, no compressed bodies that could inflate past it, redirects checked, recorded fixtures in tests). Images declaring more than 64 M pixels are never decoded for a preview, and an image card refuses more than 134 M pixels. A refresh whose image download fails keeps the stored image. The card is created immediately with a placeholder and updated in the same undo step when metadata arrives (agents: `--no-fetch` skips, default fetches). `lienzo refresh <card>` / MCP `refresh_link` re-fetches (a title typed by hand is kept; clear it to get the page's back); the apps offer "Actualizar vista previa" in the card menu. Pointing a card at another URL (`edit --url`, an `edit` op, MCP `update_items`, the apps' edit) clears the old page's preview, video title included, and the CLI/MCP fetch the new one in the same undo step. A removed YouTube video is titled "Video de YouTube · <id>"; a description that only repeats the title is not shown as summary.

### Text sizes (added 2026-12-30)
Free text (a note with element `text`) can be made bigger or smaller, as in Excalidraw, on Mac, iPad, Android and web.
- **Model.** `content.fontSize` on the note (board units at 100 % zoom; 8…400, one decimal; absent = 18, the size of free text
  until now). Only `text` elements store it: other cards refuse it and converting free text into another element drops it
  (converting back starts at 18). Everything in the text scales with it (letters, headings, line height, padding,
  `estimatedHeight`), so the height stays automatic (`h` nil) and follows the text; a stored `h` is still a minimum.
- **Corner handle** (bottom-right) of a selected free text: scales it, shown live. Width and size move together (the
  direction the pointer moved most, relative to the card, sets the ratio; `TextScale.scaled` keeps the larger of the two
  ratios it is given), so the text keeps its line breaks; a stored height scales too. Limits: size 8…400, width 40…4000
  (`TextScale`). One undo step («Cambiar tamaño del texto»). On iPad a second finger cancels it, as every one-finger gesture.
- **Side handle** (left edge, middle) of a selected free text: changes only the width it wraps at, keeping the right edge in
  place (x and w change, the size does not); 40…4000 wide; one undo step («Cambiar ancho del texto»). The right edge keeps
  the connect dot. Other cards and elements
  keep their single corner handle as before.
- **Columns.** A text inside a column has no handles (as every card in a column) and keeps its size, wrapping at the column width.
- **CLI / plans / MCP.** `add note --font-size n` (alone implies `--element text`; without `--w` the element width is
  scaled with the size, so 48 gives 693), `edit --font-size n|default`; plans and MCP take `fontSize` (`null`/`"default"`
  resets). A new size without `w` scales the width (and a stored height) as the corner does. `show/cat/get_item --format json`
  report it in `content.fontSize`; `cat` text says `font size N`.
- **Format and sync.** `.lienzo` archives and JSON exports carry it inside `content` (format version unchanged; an older
  version reading the file draws the text at 18). Sync sends a sized text as `lienzo.note.v3` (`fontSize` as a hex real, like
  coordinates), so a device without the feature asks to be updated («Actualización necesaria») instead of sending it back at 18.

### Templates (added 2027-01-02)
A bank of ready-made boards (retros, planning, ideas, diagrams, study) that a person puts on a board in one step
([plan](../../docs/2027/01-02-banco-de-plantillas/PLAN.md); wireframes: a private Claude artifact, not public).
- **What a template is.** Not a new kind of data: a `.lienzo` archive (format version 1, no assets) per language. Using
  one imports it, so the board gets ordinary cards, columns, connections and sub-boards that sync, export and are
  edited by agents like any other. Nothing records that a card came from a template.
- **Sources.** `templates/catalog.json` (categories, order, featured) and one `templates/src/<id>.json` per template,
  with every text in Spanish and English (`{es, en}`). `scripts/generate-templates.py` checks them (both languages,
  known elements and colors, connections between cards of the same board) and writes the generated catalogue of each
  core (`--check` tells whether it is current). Ids are derived from the template id, so the two languages of a
  template have the same ids and differ in words only. No template draws one card over another (tested).
- **Using one.** `useTemplate(id, language, target)` in one write (one batch, one undo step):
  - on a **new board**: the archive's root becomes a top-level board titled as the template (made unique by the app);
  - on a **board that exists**: the root's cards land on it, left-aligned with its content and 80 below it (at the
    origin when the board is empty), stacked above its cards; cards already there are not touched. The template's
    sub-boards become sub-boards of that board. This is `importArchive` with `into` (which creates no root board, no
    board card and no reference card). Agents need write permission on the board (`readonly` refuses).
- **Catalogue.** `Templates`: `categories()` (only those with templates), `all()`, `featured()`, `inCategory(id)`,
  `named(id)`, `search(query)` (every word, in either language, case and accents ignored, over title, summary, keywords,
  id and category) and `preview(id)` (the cards of the template's own board as rectangles in the unit square, for a
  small picture drawn by each app).
- **Apps.** «Plantillas» opens the gallery: categories («Sugeridas» first, with their counts), search, the language
  of the words (Español / English, remembered; English at first only on a device or browser in English), a picture of
  every template, and «Usar en este tablero» / «Crear un tablero nuevo» (titled as the template, with a number when a
  top-level board already has that title). An empty board offers the featured templates: one tap fills it. After using
  one the view shows what was added and a message says «Plantilla «X» añadida»; one undo removes it.
  - **Web:** toolbar and quick palette; the featured ones sit under the hint of the empty board. Enter and a double
    click use the chosen template on this board.
  - **Mac and iPad:** toolbar (a popover), the «Archivo» menu (⇧⌘P) and the quick palette; the featured ones are a row
    near the bottom of the empty canvas, apart from the hint, so a double click in the middle still makes a note.
  - **Android:** «Plantillas» in «Nueva tarjeta» (a sheet); the featured ones are in the middle of the empty board.
  Ids for tests, the same on every platform: `toolbar.templates`, `templates.panel` (Android: `templates`),
  `templates.search` (Android: `templates.query`), `templates.language` (Android: `templates.language.<es|en>`),
  `templates.category.<id>`, `template.<id>`, `templates.useHere`, `templates.useNew`, `canvas.templates`,
  `canvas.template.<id>`, `canvas.templates.all`.
- **Not yet.** The CLI and MCP (`docs/PARITY.md`); the templates that need zones (matrices and canvases), «Guardar
  como plantilla» and the conformance corpus for `useTemplate` (plan stages L1 to L5).

Colors (named, map to tints in UI): `white yellow green blue red purple` (+ null = default). Agent convention: yellow idea, green decision, red risk, purple question.

## Actors, batches, notifications
- Actor string: `user` for the app; `agent:<name>` for CLI/MCP (`--actor`, `LIENZO_ACTOR`, default `agent:cli`; MCP uses `agent:<clientInfo.name>`).
- Every mutation belongs to a batch. CLI: one batch per invocation (`--intent` sets its text). `apply`: one batch. MCP: one batch per tool call (intent param optional).
- After commit, post `DistributedNotificationCenter` notification `dev.lienzo.changed` (macOS only; guard with `#if os(macOS)`), object = library path. App listens, reads `changes` since its last seq, reloads affected boards. Fallback: check `PRAGMA data_version` / max(seq) when app becomes active and on a 2 s timer while active.
- Permissions per board: `free` (apply), `confirm` (agent batch stored with status `pending`: changes are written with `deleted`/staged semantics? -> SIMPLE RULE: in `confirm` mode the CLI writes the changes normally but marks the batch `pending`; the app shows Aceptar/Descartar; Descartar = undo batch), `readonly` (agent writes rejected with error code `readonly`). User writes are never blocked.
- Undo batch: apply `before` snapshots in reverse seq order as a new batch (actor = whoever undoes). If an entity's current version is higher than the batch's `after` version (someone edited later), skip it and report it as a conflict.

## Addressing (all CLI commands & MCP tools accept)
- Board path: `/Investigación/Lanzamiento Q1` (titles along parent chain; case-insensitive, accent-sensitive match; `/` alone = list roots).
- Board or item ID, or unique ID prefix (>= 4 chars). Ambiguous -> error `ambiguous` listing candidates.
- Board title alone if unique.
- Card by title inside a board: `<board-ref>#<card title or id>` (card title = note first line stripped of markdown, link/video title, column title, board/ref target title).
- Deep link: `lienzo://b/<boardId>` and `lienzo://b/<boardId>#<itemId>` (also the app's URL scheme).

## Graph / navigation semantics
- Nodes: boards and items. Edges: `child` (board -> child board, via the board card), `ref` (item -> target board/item), `wiki` (note -> target board/item), `connection` (item -> item, labeled), plus containment (item in board, item in column).
- `tree`: board hierarchy from a root path with item counts; reference cards shown as `↗` leaves.
- `ls <board>`: items with id, kind, title, out/in connection counts, column membership.
- `cat <item>`: full content, board path, direct neighbors.
- `neighbors <item|board> --depth N --dir in|out|both`: BFS over all edge kinds, crossing boards (entering a child/ref board yields its items as next hop).
- `backlinks <board|item>`: all `ref`/`wiki`/`child` (+ connections for items) pointing at target.
- `path <from> <to>`: shortest path (BFS, undirected by default) across all edge kinds; returns node list with edge kinds.
- `mv <board> --parent <p>`: reparent; reject cycles (error `cycle`); moving to root with `--parent /`; `mv <board> --folder <f>` puts it in a folder (see «Folders»).

## Folders (added 2026-12-30, schema v4)
Carlos asked to organize the sidebar: folders, and moving boards into other boards, into folders or back to the root from
the apps (until now only the CLI could reparent).

**What a folder is.** A new entity (table `folders`), an organization-only container with **no canvas**: no cards, no
connections, no permission, no board card, not a target of `ref` cards, wiki links or `lienzo://` deep links, not in search.
A folder holds boards and other folders. It lives at the library root or inside another folder, never inside a board.

**Where a board lives.** Exactly one of: the root; a folder; a board.
- A board **in a board** is a sub-board as before: it has `parent_id`, its board card sits on the parent's canvas, it is
  part of the parent's path. It never has a folder (`folder_id` is cleared whenever a board gets a parent).
- A board **in a folder** is a top-level board (`parent_id` null) with `folder_id` set. It has **no board card anywhere**,
  like a root board. Its sub-boards stay inside it (they move with it).
- A `folder_id` naming a missing or deleted folder means the root.

**Paths and links.** Folders are not part of board paths: `/Lecturas` stays `/Lecturas` whether the board is at the root
or in `/Investigación/Papers`. Moving a board between the root and folders changes nothing but `folder_id` (no wiki link
is rewritten, no card moves). Moving a board from a board to a folder is the same as moving it to the root today (its
board card leaves the old parent, path links are rewritten in the same batch); from a folder into a board is a normal
reparent (a board card is created on the new parent at auto placement). Folders have their own paths
(`/Investigación/Papers`, folder titles), used only to address folders.

**Rules.**
- Titles: as boards (trimmed, non-empty, single line, no `/`; error `invalid`). Duplicates are allowed (addressing reports
  `ambiguous`).
- Cycles: a folder cannot go into itself or a folder inside it; a board cannot go into itself or one of its sub-boards.
  Both are rejected with error `cycle` (exit 6) and a clear message; the apps show «No se puede mover «X» dentro de sí
  mismo» and change nothing. A board into a folder can never make a cycle.
- Order: in every container the folders come first, then the boards, each by title (case-insensitive), then creation.
- Delete: deleting a folder soft-deletes the folder, every folder inside it and every board in them (each exactly as
  `board rm`: sub-boards, cards, connections), in one batch. The apps ask first («Se eliminarán 2 carpetas, 3 tableros y
  12 tarjetas»). One undo (⌘Z, «Deshacer lote», `lienzo undo`) brings everything back; so does the Papelera, where the
  folder is one entry. Restoring a folder whose parent folder is gone puts it at the root; restoring a board whose folder
  is gone puts it at the root; an undo that would remove a folder that later got boards or folders keeps it (conflict).
- Agents: folders carry no permission, so any actor may create, rename, move and delete them; the boards inside keep
  their own permission (an agent deleting a folder that holds a `readonly` board fails with `readonly` and nothing is
  deleted; on a `confirm` board the batch is pending).
- Changes: folder rows are recorded in `changes` as entity `folder` with a null `board_id`; the activity panel and
  `lienzo activity` list them like other changes.

**Sync (Personal sync, 0.2.0).** Folders are local organization in this version: they are not part of board documents,
creating / renaming / moving folders and moving a board between folders marks nothing dirty, and a board received from a
peer keeps the folder it has on this device (a new one lands at the root). Deleting a folder deletes its boards, and those
deletions sync as board deletions. Syncing folders needs a new wire record and protocol review (open decision).

**`.lienzo` files.** Unchanged (format version 1). Archives never carry folders or `folderId`: exporting a board strips
it, importing ignores one written by hand, and an imported board lands where it did before (root or under a board).
Exporting a whole folder is not offered (open decision).

**Apps (Mac, iPad, Android, web).** The board tree in the sidebar shows folders (folder icon, disclosure, contents
indented) with boards. Actions:
- «Nueva carpeta» (sidebar button/menu, and inside a folder's menu), «Nuevo tablero» inside a folder's menu (the board
  is created in that folder), «Renombrar», «Eliminar carpeta…» (confirmation with counts), «Mover a…».
- «Mover a…» on every board and folder (context menu on Mac and web, context menu / long press on iPad, long-press
  menu on Android): a picker listing «Biblioteca (raíz)», the folders and the boards as a tree; the item itself and
  what is inside it are disabled, and so are boards for a folder. Choosing one moves it in one undoable step.
- Drag and drop in the sidebar tree: drop a board or folder on a folder row to put it inside, a board on a board row to
  make it a sub-board, and on the root area («Biblioteca») to take it to the root. Invalid drops are refused with the
  cycle message. Dragging a board onto the canvas still creates a `ref` card.
Accessibility / test ids: `sidebar.folder.<id>`, `sidebar.newFolder`, `sidebar.menu.moveTo`, `moveTo.sheet`,
`moveTo.destination.root`, `moveTo.destination.<id>` (Android keeps its `boardTree.*` naming for tree rows:
`boardTree.folder.<id>`, `tree.newFolder`, `boardMenu.moveTo`, `folderMenu.*`; the `moveTo.*` ids are the same).

**CLI / MCP.** `lienzo folders` (tree-ordered list with paths and counts), `folder new "T" [--parent <folder>]`,
`folder rename <folder> "T"`, `folder mv <folder> --parent <folder|/>`, `folder rm <folder>`; `board new … --folder <f>`;
`mv <board> --folder <f>` (and `--parent /` for the root, outside any folder); `tree` and `boards` show folders.
Folder references: id, unique id prefix, folder path `/A/B`, or unique title. MCP: `list_folders`, `create_folder`,
`rename_folder`, `move_folder`, `delete_folder`; `create_board` and `move_board` accept `folder`.

## Auto placement
If x/y not given: `--near <item> --dir right|below` places next to item with 60 px gap avoiding overlap (scan downward/rightward). Otherwise find first free slot scanning a grid from the board's content bounding box (row-major, cell = item size + 40 px gap, row width up to max(1400, bbox width)); empty board -> (0,0). Use `estimatedHeight` for auto-height items. Never overlap existing items (30 px padding).
`layout --mode grid|tree|cluster`: grid = rows; tree = layered layout following connections from roots (left-to-right); cluster = group by color then grid per group. Only moves the given items (default: all agent-created? no: all items of the board when `--items` omitted).

## `.lienzo` file format
A directory-free single file: ZIP is not available in Foundation without deps, so use a JSON file with embedded base64 assets:
`{"format":"lienzo","version":1,"exportedAt":..., "boards":[Board...], "items":[...], "connections":[...], "assets":[{"id","mime","originalName","data":"<base64>"}], "root":"<boardId>"}`.
Import: assigns NEW ids (remap all references), creates boards under a given parent (or root), copies assets (dedupe by sha256), and optionally creates a `ref` card on a target board pointing to the imported root. JSON export (`--format json`) = same structure without asset data.

## CLI `lienzo`
Built with swift-argument-parser. Output: JSON when stdout is not a TTY or `--format json`; `md`/`text` human formats otherwise. Errors: JSON `{"error":{"code","message","hint"}}` on stderr with non-zero exit (code 2 usage, 3 not found, 4 ambiguous, 5 readonly, 6 cycle, 1 other).
Global options: `--format json|md|text`, `--actor <name>`, `--intent "<text>"`, `--home <dir>`.

Commands:
- `boards` — list boards (tree-ordered) with item counts (each board carries its `folderId`; `folders` lists the folders).
- `folders`, `folder new "Title" [--parent <folder>]`, `folder rename <folder> "Title"`, `folder mv <folder> --parent <folder|/>`, `folder rm <folder>` (see «Folders»).
- `board new "Title" [--parent <board> | --folder <folder>]` (creates child board card in parent at auto position), `board rename <board> "Title"`, `board rm <board>` (soft delete board + its items), `board permission <board> free|confirm|readonly`.
- `show <board> [--format md|json] [--depth N]` — full board read; md = readable outline grouped by columns/connections with ids; depth includes child/ref board summaries.
- `add note <board> "text" [--at x,y | --near <item> --dir right|below] [--in <column>] [--color c] [--element e] [--font-size n] [--w n]`
- `add link <board> <url> [--title t] [--no-fetch]` (YouTube URL -> video card), `add image <board> <path|url>`, `add board <board> "Title"` (child board), `add column <board> "Title"`.
- `edit <item> [--text --title --url --element --font-size n|default --color --w --h]`, `move <items...> (--to x,y | --by dx,dy | --near <item> [--dir] | --in <column> | --out)`.
- `connect <from> <to> [--label l] [--color c] [--shape straight|curved|elbow]`, `disconnect <connectionId | from to>`, `rm <ids...>` (items/connections; deleting an item also soft-deletes its connections; deleting a `board` card does NOT delete the child board unless `--with-board`).
- `link <board> --to <target>[#item]` (creates `ref` card; position options as add), `mv <board> (--parent <board|/> | --folder <folder>)`.
- Navigation: `tree [path] [--depth N]`, `ls <board>`, `cat <item>`, `neighbors <ref> [--depth N] [--dir in|out|both]`, `backlinks <ref>`, `path <from> <to>`.
- `layout <board> --mode grid|tree|cluster [--items ids...]`.
- `apply <board> -f plan.json|-` — ops array executed in ONE transaction & batch. Ops: `add` (kind + fields + placement, `$ref` name), `edit`, `move`, `connect`, `disconnect`, `rm`, `link`, `board_new`. Values `"$name"` resolve to ids created earlier in the plan. Output: `{"batch":..., "refs":{"name":"id"}, "created":[...]}`. Any failure -> rollback, nothing written.
- `import <file.md> [--board <b>] --as mindmap|notes` — markdown headings/bullets -> mindmap (each heading/bullet a note, parent->child connections, tree layout) or notes grid. `import <file.lienzo> [--parent <b>] [--link-from <b>]`.
- `export <board> --format md|json|lienzo [--with-children] [-o file]`.
- `search "text" [--board b] [--kind k]` — FTS5.
- `activity [--board b] [--since seq] [--limit n]`, `undo <batchId>`, `batches [--status pending]`, `accept <batchId>` / `discard <batchId>`.
- `watch [<board>] [--since seq]` — polls changes (200 ms) or listens to the distributed notification; prints one JSON line per change; runs until killed.
- `open <board|item>` — `open lienzo://b/...` (launches app).
- `mcp` — MCP stdio server. `skill install [--dir ~/.claude/skills]` — copies the bundled SKILL.md (embed the skill text in the binary as a string resource so install works without the repo).
- `version`.

## MCP server (`lienzo mcp`)
JSON-RPC 2.0 over stdio, newline-delimited. Implement: `initialize` (echo client protocolVersion if supported, else `2025-06-18`; serverInfo `{name:"lienzo",version}`; capabilities tools+resources), `notifications/initialized`, `ping`, `tools/list`, `tools/call`, `resources/list` (one per board, uri `lienzo://board/<id>`, mimeType text/markdown), `resources/read`. Tool errors -> result with `isError:true` and the JSON error text.
Tools (inputSchema JSON Schema each; descriptions written for agents):
`list_boards, read_board{board, format md|json, depth}, create_board{title,parent,folder}, list_folders, create_folder{title,parent}, rename_folder{folder,title}, move_folder{folder,parent}, delete_folder{folder}, add_items{board, items:[{kind,text,element,fontSize,url,path,title,color,x,y,near,dir,in}], intent}, update_items{items:[{id,text,element,fontSize,title,url,color,x,y,w,h,column}], intent}, connect{from,to,label}, disconnect{id|from,to}, delete{ids}, apply_plan{board, plan}, auto_layout{board,mode,items}, search{query,board,kind}, recent_activity{board,since,limit}, undo_batch{batch}, get_tree{path,depth}, list_items{board}, get_item{item}, neighbors{ref,depth,dir}, backlinks{ref}, find_path{from,to}, link_board{board,to}, move_board{board,parent|folder}`.

## Skill (`skill/lienzo/SKILL.md`)
Frontmatter `name: lienzo`, description triggering on boards/mind maps/"organiza estas ideas"/lienzo:// links (Spanish + English). Body: workflow rules (read before write with `show --format md`; always `--intent`; place near related cards, never move user cards unless asked; use `apply` for >3 ops; use `tree`/`neighbors`/`backlinks` to navigate; split big boards into child boards and use `ref` instead of duplicating; color conventions; short titles), command cheat sheet, and three recipes: brainstorm -> map, paper/video -> reference sheet, weekly board retro. `examples/` with sample plan.json files.

## macOS app
- XcodeGen `App/project.yml`: target `Lienzo` (macOS 14, bundle id `dev.lienzo.Lienzo`, non-sandboxed, ad-hoc signing, URL scheme `lienzo`, depends on local package product LienzoCore at path `..`), target `LienzoUITests` (UI testing bundle). Respect `LIENZO_HOME` env var (UI tests pass a temp dir via launchEnvironment).
- Window: unified toolbar (create buttons: Nota, Enlace, Imagen, Video, Columna, Tablero, Conectar), breadcrumb with back/forward (⌘[ ⌘]) and ⌘↑ parent, agent indicator pill ("Claude conectado" when an agent batch occurred in the last 60 s; show actor name), search ⌘F, activity toggle.
- Sidebar: board tree (parent hierarchy) with disclosure, new board, rename (double-click), delete, drag a board onto canvas -> creates `ref` card; small "mapa de tableros" graph at bottom (child edges solid, ref edges dashed).
- Canvas: infinite, dotted background, pan (two-finger scroll, space+drag, background drag), zoom (pinch, ⌘+/⌘−/⌘0) around cursor, minimap bottom-right, zoom control bottom-left. Cards: note (rendered markdown, inline edit on double-click/Enter, `[[` autocomplete popover listing boards with path + "Crear sub-tablero"), link (og image, title, domain; double-click opens browser), video (YouTube thumbnail + play -> inline WKWebView embed via youtube-nocookie; fallback "Abrir en YouTube"), image (from asset), board card (preview grid + "Sub-tablero · N tarjetas"; double-click enters), ref card (dashed blue border, "↗ REFERENCIA", target path; double-click navigates and, for item refs, centers + flashes target card), column (stack of child cards, drag in/out).
- Interactions: select (click, shift-click, marquee on background drag with shift? -> use: background drag = marquee select, space+drag/two-finger = pan), move (drag; multi), resize (bottom-right handle), connect (drag from right-edge dot to another card; dashed target highlight), delete (⌫), duplicate ⌘D, colors via context menu, context menu (Abrir enlace, Color, Copiar enlace a tarjeta = lienzo:// deep link, Copiar ID para agente, Duplicar, Eliminar), double-click empty = new note at point, ⌘V paste (URL -> link/video, image -> image, text -> note; ⌥⌘V one note per line), drop files/URLs/images/.lienzo files, ⌘Z/⇧⌘Z user undo (local undo stack of user operations), ⌘K quick palette (go to board, create card), ⌘O go to board.
- AI native: cards changed by an agent within last 10 s get a purple (#6E4BD8) outline + "Claude · hace N s" label (actor display name); dashed ghost while an agent batch is streaming is optional. Toast "Claude añadió N tarjetas y M conexiones · Ver cambios · Deshacer todo" after an agent batch. Activity panel (right): batches grouped with intent, actor, change list, "Deshacer lote", and for pending batches "Aceptar"/"Descartar"; board permission picker (Editar libremente / Pedir confirmación por lote / Sólo lectura).
- Board info panel "Este tablero": path, id, Hijos, Enlazado desde (backlinks with snippet), Enlaza a.
- Live reload: when the user is dragging/editing a card that an agent changed, keep the local version; user's save bumps version.
- Accessibility identifiers on all key elements for XCUITest (e.g. `canvas`, `card.<id>`, `card.note.editor`, `toolbar.newNote`, `sidebar.board.<id>`, `activity.undoBatch.<batchId>`, `breadcrumb`, `wikiAutocomplete`).
- Visual style: per mockups — light warm gray canvas #F5F4F1 with dot grid, white cards radius 10 + soft shadow, selection blue #0A66D9, agent purple #6E4BD8, system font. Dark mode via semantic colors.

## Acceptance criteria (each backed by an automated test; `make e2e` runs all locally)
1. With the app open, `lienzo add note` appears on the canvas in < 1 s, purple-highlighted.
2. Pasting a YouTube URL creates a video card that plays inline.
3. Dropping 5 images from Finder creates 5 non-overlapping image cards.
4. A 20-change agent batch is undone with one click.
5. An agent with the skill converts a document into a connected map (covered by `import --as mindmap` + `apply` tests).
6. 500 cards pan/zoom smoothly (perf test: load + render a 500-card board; measure). The measurement runs in `make perf-ui` (non-blocking): it reports the pan/zoom step latency (event → committed frame; budget p95 ≤ 33 ms, i.e. at most two frames at 60 Hz — a latency budget, not a frame rate) and the share of steps longer than one 60 Hz frame (16.7 ms); the blocking suites only guard against regressions/hangs.
7. Force-quitting during writes loses no committed data (`PRAGMA integrity_check` ok).
8. `[[Roadmap` in a note suggests the board; choosing it links and opens it.
9. A ref card to a card in another board opens that board centered on it and highlights it.
10. `tree/ls/neighbors/backlinks/path` output matches what the app shows (same core queries).
11. Reparenting that would create a cycle is rejected with a clear error.
12. Exporting a board to `.lienzo` and dropping it on another map imports it with images and leaves a ref card.
19. Pasting a link shows image + title automatically on macOS, iPad and Android: YouTube, a normal article (og tags), a page behind a meta refresh, a PDF (arXiv), a page with no og:image (site icon), and a bot-blocked page (derived title). Previews survive offline and `.lienzo` round trips. (CA13–17 are in SPEC-MOBILE; CA18 was removed.)

### Test suites
| Suite | Tool | Command |
| --- | --- | --- |
| Core | XCTest | `swift test --filter LienzoCoreTests` |
| CLI | XCTest running built `lienzo` binary with temp LIENZO_HOME | `swift test --filter LienzoCLITests` |
| MCP | XCTest speaking JSON-RPC to `lienzo mcp` subprocess | part of LienzoCLITests |
| App UI | XCUITest | `xcodebuild test -project App/Lienzo.xcodeproj -scheme Lienzo -destination 'platform=macOS' -only-testing:LienzoUITests` |
| App + agent | XCUITest that runs the CLI while the app is open | same |
| Durability | `scripts/durability.sh` (kill -9 during CLI write loop, then integrity_check + count) | `make e2e-durability` |
| Performance | XCTest measure (core load of 500 items) | in suites above (`make e2e-perf`) |
| Performance (UI) | XCUITest: launch, first render, pan/zoom step latency (p95 ≤ 33 ms) and share of steps over one 60 Hz frame on 500 cards (reports, non-blocking) | `make perf-ui` |

Makefile targets: `build`, `test` (core+CLI+MCP), `app` (xcodegen + xcodebuild build), `e2e-noui` (test + durability + perf), `e2e-ui` (XCUITest; takes control of mouse/keyboard), `perf-ui` (CA6 measurements; takes control of mouse/keyboard, never fails on the numbers), `e2e` (all), `install` (copies `lienzo` to `~/.local/bin` and the app to `~/Applications`). UI test failures save screenshots + DB copy to `e2e-artifacts/`.

## Personal sync moves (0.2.0, without move groups)

Apply the [visibility and atomicity rules](../../docs/2026/12-15-sincronizacion-local/RFC.md#lienzo-moves-across-grants) to synchronized ownership changes. Maintain the single-parent tree and rebuild derived links atomically. Test interrupted moves in all four visibility combinations. Preserve local reference removal, manual import ID remapping and agent permissions.

Status 2026-12-17: a move travels as separate revisions of the child, the old parent and the new parent with `group`
null, so its parts commit in separate transactions. This is an accepted exception pending Carlos's sign-off
(REVIEW.md «Lienzo board moves without move groups»). A child that leaves every grant («Source only») is sent as an
`exit` manifest without destination metadata, so the peer keeps it detached with a notice. Every delivery order, in
one round or interrupted at every point, converges to the same tree with single ownership and no hidden destination
(`MovePermutationTests` / `MovePermutationTest`, rows «Both», «Source only» and «Destination only»). The fourth row,
«Neither», sends nothing.

## Personal sync: what 0.2.0 delivers (status 2026-12-17)

Serverless sync between the user's own devices on the local network, off until consent
([PRD](../../docs/2026/12-15-sincronizacion-local/PRD.md), [RFC](../../docs/2026/12-15-sincronizacion-local/RFC.md),
[CHANGES](../../docs/2026/12-15-sincronizacion-local/CHANGES.md),
[manual device guide](../../docs/2026/12-15-sincronizacion-local/MANUAL-DEVICE-TESTS.md)). Mobile network rules are
in [SPEC-MOBILE](SPEC-MOBILE.md) «Device sync».

- **Documents.** A board document holds `lienzo.root.v1`, its cards and its connections. Derived columns (x/y),
  links and FTS stay local. Targets outside the selection are redacted (WIRE.md «Lienzo boards»).
- **Engine and adapter.** `LienzoSyncAdapter` and `LienzoSyncService` (`LienzoSync` / `dev.lienzo:sync`) are the same
  in Swift and Kotlin. Writer schema v2 keeps the generation and the dirty log. `applySynced` writes as
  `sync:<peer>`. The adapter tables `lienzo_sync_ids`, `lienzo_sync_objects`, `lienzo_sync_parents`,
  `lienzo_sync_reviews` and `lienzo_sync_pins` are created on enable. `lienzo_sync_scope` (the grant scope the change
  feed last saw) and `lienzo_sync_exits` (boards that left it while still held here) are created on the first feed
  read. None of them is created by a migration.
- **Apps.** macOS, iPad and Android run the real SyncController behind consent («Mis dispositivos» / «Dispositivos»).
  They use a P-256 identity in the Keychain or AndroidKeyStore, Bonjour or NSD `_mochila._tcp`, and TLS 1.3 with
  pinned keys. Exchange happens only in the foreground. LienzoShare links no sync code.
- **Reviews and trash.** Divergent board edits can be stored, previewed and resolved. In keep both, child-board
  cards in a fork become reference cards. Synchronized deletions are recoverable from the Papelera. The session
  engine stores a divergent branch as a review on both sides (review-mode plans, STORED); the user resolves it in
  «Revisar versiones».
- **Known limits.** There is no per-peer projection: export visibility is the union of the documents in this
  device's **active** grants with any peer (proposed or locally approved grants disclose nothing). A peer can
  therefore learn the logical ID (never the title or content) of a board selected only for another peer (REVIEW.md
  «Cross-peer logical IDs in shared revisions»). When that union changes, the next capture exports every board in
  the old or new union again (`lienzo_sync_scope`). Moves have no move group (section above). A sync update that
  drops an ownership card detaches the child to the root. A child moved out of the selection on the sending device
  arrives as an `exit`: the peer keeps it detached at its root with «… salió de la selección», and later edits on
  either side stay local (WIRE.md «Lienzo records»). Code (SAS) pairing is on in every controller since 2026-12-17
  (REVIEW.md «Code pairing gate»).
- **CLI.** `lienzo sync enable|export-doc|apply-doc|identity|trust|propose|revoke|status|serve|connect` and the review
  tools `receive|commit|store-review|reviews|resolve|roots|duplicates|link`. `trust --pin` replaces QR pairing in
  tests. `make sync-interop` runs the Swift CLI against the Kotlin `:sync` tests over TLS. `make sync-e2e` runs the
  simulator harness by hand.
