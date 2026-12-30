# Conformance corpus

Shared behavior fixtures for the two implementations of Lienzo's core:

- **LienzoCore** (Swift, `Sources/LienzoCore`), runner `Tests/LienzoCoreTests/ConformanceTests.swift`;
- **`:core`** (Kotlin port for Android, `android/core`). Its runner is `android/core/src/testFixtures/.../ConformanceRunner.kt`.
  It runs on the JVM (`ConformanceTest`, `./gradlew :core:test`) and on an Android emulator
  (`ConformanceOnDeviceTest` in `:app`, `make e2e-android`).

Both runners do the same thing step for step and compare their output with the same goldens. The goldens are
recorded from the Swift core, so Swift is the reference. A behavior change updates the corpus first; then
both implementations must pass it (docs/SPEC-MOBILE.md).

```
make conformance          # Swift ConformanceTests + Kotlin :core:test (+ .lienzo cross-checks with the Swift CLI)
make e2e-android          # also runs the corpus on the lienzo_e2e emulator
```

## Layout

| path | contents |
| --- | --- |
| `pure/*.json` | pure-function cases: `{"description", "cases": [{"fn", "in"}]}` |
| `scenarios/*.json` | library scenarios: `{"description", "seed"?, "steps": [{"do", …}]}` |
| `*/*.expected.json` | recorded outputs (`{"results": [{"fn","out"}]}` / `{"steps": [{"step","do","out"}]}`) |
| `schema.json` | expected schema of a fresh library: `user_version`, migration text, `sqlite_master`, column info, WAL |
| `archives/` | `.lienzo` inputs: `crafted.lienzo` (hand-made edge cases: cycles, missing targets/assets, out-of-range geometry), `structure.lienzo` (crafted card structure: self / cyclic / cross-board column membership, notes inside notes, cross-board and self connections, board cards pointing up or duplicated), `swift-cli.lienzo` (written by `lienzo export`), `previews.lienzo` (link/video preview asset ids: one carried, one missing, one whose id is not the sha256 of its data), `kotlin-core.lienzo` (written by the Kotlin port), `decode/` (one file per decoding edge case: text encodings, escapes, numbers, 64-bit integers, repeated keys, base64 padding; s14 decodes or imports each) |
| `http/<case>/` | recorded HTTP exchanges for link previews (below) |
| `assets/` | files for `importAsset`, plan `path` and `asset.*`: PNG, EXIF-rotated JPEG, GIF, HEIC grid image (`grid.heic`, 1300×900 in 512 px tiles), WebP lossy / lossless / alpha (VP8X), TIFF, BMP, and `not-image.txt` |

## Pure functions

`fn` names one function (dispatch in `PureFunctions.run` of both runners): `id.*`, `actor.*`, `version.schema`,
`kind.*`, `color.*`, `permission.strictness`, `error.*`, `url.*`, `youtube.*`, `deeplink.*`, `markdown.*`,
`item.intrinsicTitle`, `board.validateTitle` / `sanitizeTitle`, `search.ftsQuery`, `archive.remapDeepLinks`,
`geometry.*`, `connection.route` / `preset` / `drag` / `removeVertex`, `rect.ops`, `layout.grid` / `tree` / `cluster`, `outline.*`, `asset.mimeType` / `asset.imageSize`
(input `{"file": "assets/…"}`, `{"base64": …}` or `{"text": …}`, optional `name`), `metadata.parse` (`{"html", "baseURL"?}`),
`metadata.decodeEntities`, and for link previews (`pure/link_previews.json`): `html.metadata` (`{"html", "baseURL"?}` →
every `HTMLMetadata` field), `html.collapse`, `html.clean` (`{"text", "max"}`), `html.charsetParameter`, `html.canonicalCharset`,
`html.detectCharset` / `html.decode` (bytes as for `asset.*`, `headerCharset`? / `charset`?), `url.resolve` (`{"ref", "base"}`),
`url.origin`, `url.host`, `url.readableTitle`, `url.fileTitle`, `url.isPrivateHost` / `url.isPrivateURL` (the SSRF guard),
`pdf.usableTitle` (document-info titles that are junk), `pdf.usableTitleForURL` (`{"title", "url"}`: also not just the URL's
file name), `pdf.worstCase` (`{"length", "filters"}` → the decoding budget's worst case, null when unknown), `pdf.text`
(`{"file"}` → title, first line, renderable, rendered size), `youtube.previewURLs`, `arxiv.paperId`, `arxiv.isPDF`, `arxiv.authorsSummary`,
`preview.fittedSize` (`{"width", "height"}`), `preview.constants` (user agents with `<version>`, Accept headers, limits, bot-wall
markers, `pdf.max*` decoding budget with CMap entries and render operators, `maxSourcePixels`, `asset.maxImagePixels`,
`minPDFTime`, `youtube.derivedTitle`).
Item inputs are partial Item JSON objects. Missing fields take the model defaults; the defaults are id
`item222222`, board `board22222`, kind `note`, position 0,0 and z 0. A thrown `LienzoError` is recorded as
`{"error": {"code", "message", "hint"?, "candidates"?}}`.

## Scenarios

Each scenario starts from a fresh library in a temporary directory.

- **`seed`** (optional): `boards`, `items` and `connections` with fixed ids, committed in one batch (named
  `@seed`) by `seed.actor` (default `user`).
  - Seed ids must be valid ids: 10 characters from the alphabet `abcdefghijkmnpqrstuvwxyz23456789`, so no
    `l`, `o`, `0` or `1`.
  - Seeded ids are kept verbatim in outputs.
- **`steps`**: each step has `do` (the operation) plus its arguments.
  - `actor` defaults to `user`. `intent` is optional.
  - `as` labels the entity a step creates. `nameBatch` names the batch the step creates.

Write steps: `apply` (`plan`, `board`), `createBoard` (`folder`?), `renameBoard`, `setPermission`, `deleteBoard`,
`moveBoard` (`parent`, or `folder` / `root: true` for `moveBoard(_:to:)`), `createFolder` (`title`, `parent`?, `as`),
`renameFolder`, `moveFolder` (`folder`, `parent`?), `deleteFolder`, `restoreTrash` (`entity`: the restorable trash entry of
that board / card / folder), `edit` (`item`, `patch`), `move` (`ids`, `target`: `to` / `by` / `near`+`dir` / `column`+`index` /
`out` / `board`), `duplicate`, `delete`, `connect`, `updateConnection`, `disconnect`, `layout`, `undo`, `accept`,
`discard`, `importMarkdown`, `importAsset` (`file` under this directory, `requireImage`), `exportArchive` (`as` keeps the archive
after an encode/decode round trip), `importArchive` (`archive` label or `file`), `decodeArchive` (`file` or `text`).

Link preview steps (HTTP from `http/<case>/` through `FixtureTransport`, never the network):
- `addLink` (`board`, `url`, `title`?, `x`+`y`? / `near`+`dir`?, `as`, `http`?): writes the placeholder card (`placeholder`), then,
  with `http`, `fillLinkPreview(…, continuing: <its batch>)`; `sameBatch` tells whether the fill joined the creation batch.
- `fillLink` / `refreshLink` (`item`, `http`, `continuing`? batch): `fillLinkPreview` in mode `fill` / `refresh`.
  Both output `{item, changes, skipped, batchId, batchStatus, source, finalURL, assets: {image?, icon?}, requests}`.
- `fillLinks` / `refreshLinks` (`items` — ids are taken verbatim, so deleted cards can be named; other references resolved —,
  `http`, `continuing`?): `fillLinkPreviews` with `maxConcurrent: 1` (writes in a fixed order) → `{outcomes: [{item, changes,
  skipped, batchId, batchStatus, source}], requests}`.
- `previewLink` (`url`, `http`): `LinkPreviewer.preview` alone → `{preview, requests}` (`image`/`icon` with mime, size, source URL,
  and `sha256` + `bytes` unless re-encoded).
- `assets`: every asset row. `exportArchive` takes `dataSummary: true` to replace asset `data` by `hasData`.
- `requests` lists `GET <url>` (+ ` (browser)` for the browser user agent) in order: the request sequence is part of the contract.
- Re-encoded preview images (downscaled past 1200 px, rendered PDF pages) differ by platform: their sha256 is named `@R1`, `@R2`… in
  order of appearance and their `size` / `bytes` are left out; mime and pixel size are pinned. Images kept as downloaded keep their
  sha256 (= asset id) and size. Who makes those bytes: LienzoCore with CoreGraphics / ImageIO; the Kotlin core with
  `BitmapFactory` + `PdfRenderer` on Android (`AndroidPreviewImaging`) and ImageIO + PDFBox in the JVM tests
  (`JvmPreviewImaging`, test-only). Everything else (fitted size, PDF title, first text line, crop box and rotation) is
  computed by each core itself and must agree. The renderer must really draw the page: `titled.pdf` and `untitled.pdf`
  are both 927×1200, so a blank render would give them one sha256 (one asset) and fail s15.

Read steps: `resolve`, `resolveBoard`, `resolveParent`, `resolveItem`, `findCard`, `displayTitle`, `snapshot`
(every table, timestamps dropped), `boardSnapshot`, `markdown`, `search`, `tree`, `boardList`, `list`, `detail`,
`neighbors`, `backlinks`, `path`, `boardInfo`, `batches`, `activity`, `changes`, `resolveWikiTarget` (`target`, `from`?),
`wikiLinkIssues` (`item` or `board`), `previewItems` (`board`, `limit`), `children` (`board`), `rootBoards`,
`folderList`, `resolveFolder` (`ref`), `trashList` (restorable entries without their random `id` and timestamps, plus
`restored`). `snapshot` also has `folders` (rows by rowid) when the library ever had a folder; older goldens have no
such key.

A failing step is not a test failure: its error JSON is the recorded output, so error cases are fixtures too.

### Names and normalization

Ids are random and clocks differ, so outputs are normalized before they are compared:

- **Timestamps are dropped:** the keys `createdAt`, `updatedAt`, `at` and `exportedAt`.
- **Generated ids become stable names.** Names are assigned after every step:
  1. Step labels come first, in sorted order. They come from `as`, `as_card` (a new board's card) and plan
     refs (with `.` turned into `_`, so `$x.card` becomes `@x_card`).
  2. Every other new entity is named by its first appearance in the change log: `@B1…` for boards, `@I1…` for
     items, `@C1…` for connections, `@F1…` for folders.
  3. Batches are named in creation order: `@W1…`, or the step's `nameBatch`.
  - Any 10-character token of the id alphabet in an output, including object keys, is replaced by its name.
- **Labels in inputs:** `@label` in step inputs is replaced by the id behind it before the step runs.
  Example: `"item": "@a"` or `"lienzo://b/bbsrc22222#@deep"`.
- **Sorting:**
  - `snapshot` index tables (`links`, `itemsFts`, `boardsFts`) are sorted.
  - `boardIds` arrays are compared sorted, because they are sets.
  - `search` hits drop `rank`. The bm25 value is not pinned; the order of the hits is.
- **`importArchive` id maps:** a value whose entity never reached the library (skipped by the import) is
  shown as `"(unused)"`.
- **Numbers** compare with a relative tolerance of 1e-6. All other values compare exactly.
- **`decodeArchive` errors:** an archive that is not JSON of the right shape fails with `invalid` "not a valid
  .lienzo file: <detail>"; the detail is the JSON library's wording (JSONDecoder / the Kotlin parser), so both
  runners record only "not a valid .lienzo file". Validation errors of the core itself (format, version, root)
  keep their message.

Nondeterminism found in the core is kept out of the corpus (see "Known core issues" in docs/MOBILE_NOTES.md).
Imports used to give every entity the same `createdAt`; they now follow the archive order, so archives in
scenarios may carry several connections and child boards (`s11_review_fixes`).

## Link previews: `http/`

Each `http/<case>/` holds `exchanges.json` (`{"description", "hosts"?, "exchanges": [{"url", "ua"?, "status"?, "headers"?,
"body"?, "error"?, "errorKind"?}]}`, see docs/CORE_API.md § 15 "Transports"; `errorKind` = `unreachable` / `timeout` /
`blocked`, default `other`; `hosts` = `{"name": ["address", …]}`, what `resolveHost` answers) and the body files it names. A request uses the first exchange with
its URL and, when `ua` is given (`default` / `browser`), its user agent.

| case | what it pins |
| --- | --- |
| `youtube` | oEmbed + thumbnails of `watch?v=dQw4w9WgXcQ` (maxresdefault exists), a Short and a `youtu.be` link (maxresdefault 404 → hqdefault) |
| `github` | og:title / description / site_name, og:image PNG 1200×600 |
| `wikipedia` | og:image URL with `&amp;`; an article with no og:image → apple-touch-icon |
| `arxiv` | abs page (citation_title, citation_author) + the paper PDF (page 1 rendered) for `/abs/` and `/pdf/` |
| `inkandswitch` | 301 → 301 (relative Location) → meta refresh → 301 → page with a relative og:image |
| `amazon` | bot wall: default agent times out, browser agent gets a captcha page → derived title + `favicon.ico` (ICO) |
| `elmundo` | ISO-8859-15 by Content-Type, og:image with a newline inside the attribute |
| `itmedia` | Shift_JIS declared only by `<meta http-equiv>`, GIF og:image |
| `w3pdf` | a real PDF with an Info Title |
| `round5`, `round5-later` | hand-made (`round5/generate.py`, hosts `r5.test` and others), used by `s16_review_round5`: image candidates tried in order (404, SVG, then a good one; at most 3), an og:image / redirect / meta refresh / icon on private addresses never requested, a user URL on the LAN (`192.168.1.20`) previewed normally, an unreachable host asked once (`errorKind: unreachable`), junk PDF Info titles (`rfeet.qrk`, `Microsoft Word - …`), a CMap `bfrange` ending at `<FFFFFFFF>`, an image file name read as words, YouTube without oEmbed (401 → watch page Open Graph, consent redirect ignored), and pages whose image fails later (`round5-later`: refresh keeps the stored image) or disappears (refresh clears it) |
| `deep` | hand-made (`generate.py`, host `deep.test`), used by `s17_deep_pdfs`: PDFs with objects nested 100, 511 and 512 levels deep (arrays and dictionaries; CoreGraphics reads 512 levels, not 513), an Info dictionary and a content-stream operand nested 600 levels |
| `budget` | hand-made (`budget/generate.py`, host `budget.test`), used by `s18_review_round6` and `pdf.text`: PDF decompression bombs — a ToUnicode CMap that inflates to 1 GB, a content stream past 256 MB, a font bomb inside a Form XObject, a 20000×20000 image — read fast without a render (Info title / first line kept), CMaps within the budget (one with an indirect `/Length`) still rendered, an Info Title equal to the file name (`sample.pdf`) losing to the first line |
| `round6` | hand-made (`round6/generate.py`, `.test` / `example.com` hosts), used by `s18_review_round6`: AWS WAF challenges (202 + `x-amzn-waf-action`, 202 without title, `awswaf`/`challenge.js` markers) → derived, `<h1>` inside `<noscript>` ignored, site-name titles (`Reddit`, og:title = og:site_name) losing to the path, a Cloudflare 403 on a numeric-id URL, and `hosts`: an intranet name and a Tailscale name resolving to private addresses (private images allowed), a public name (its private og:image never requested), a name with a public and a private address (since round 7 a mixed answer keeps the guard: its 10.0.0.5 image is not requested) |
| `round7` | hand-made (`round7/generate.py`, hosts `r7.test`, `evil.test`, `tienda.test` and made-up YouTube replies), used by `s19_review_round7`, the round-7 unit tests (Swift and Kotlin), the CLI tests and `pdf.text` / `asset.imageSize`: a 17 KB PNG declaring 12000×12000 pixels (never decoded; `add image` refuses it), an Adobe one-byte Type 1 font with a `<0000> <FFFF>` codespace (first line read), a CMap whose 2000 ranges would create 131 M entries (cut at the budget: first line read, no render), 20000 strokes and a form drawn 10 times (past 50 000 operators: no render) next to a drawing under the cap (rendered), a removed YouTube video (derived title), a summary equal to the title (dropped), a name resolving to a public and a loopback address (loopback never asked), two articles for re-pointing a card, and a redirect to 127.0.0.1 (refused for `add image`) |
| `crafted` | hand-made (`generate.py`, host `crafted.test`): untitled PDF (first text line), octet-stream PDF, redirect loop, refresh chain over the limit, SVG og:image + icons by size with a 404, 403 then browser, `<h1>` / `<main><img>` fallbacks with downscale, windows-1252 by `<meta>`, a direct image, a zip, an unreachable host, `image_src` |

Recording a real site (manual, needs the network; never in tests):

```
LIENZO_HOME=$(mktemp -d) LIENZO_HTTP_RECORD=conformance/http/<case> lienzo add link <board> <url>
python3 -I conformance/http/trim_html.py conformance/http/<case>    # keep only what the previewer reads
LIENZO_HOME=$(mktemp -d) LIENZO_NO_NETWORK=1 LIENZO_HTTP_FIXTURES=conformance/http/<case> lienzo add link <board> <url>
```

The replay must give the same card as the live run. Keep bodies small (trim HTML; prefer small images).

## Recording

```
LIENZO_CONFORMANCE_RECORD=1 swift test --filter ConformanceTests      # rewrites every *.expected.json from Swift
cd android && LIENZO_CONFORMANCE_RECORD=1 ./gradlew :core:test        # rewrites archives/kotlin-core.lienzo
```

Before you commit new goldens:

- Review their diff. A recorded error must be intended.
- Run the recording twice: goldens must be deterministic.
- After re-recording `kotlin-core.lienzo`, re-record the Swift goldens, because scenario s09 imports it.

## Cross-checks with the Swift CLI

`android/core/src/test/.../CrossPlatformTest.kt` checks `.lienzo` interchange both ways, comparing archives
modulo ids:

- **Swift to Kotlin:** a library built with `lienzo apply` and exported with `lienzo export` must import in
  Kotlin exactly as `lienzo import` imports it.
- **Kotlin to Swift:** a Kotlin export must import with `lienzo import` exactly as Kotlin imports it.

These cases need `LIENZO_CLI` pointing at a built `lienzo` binary (`make conformance` sets it) and are skipped
without it. Every library they touch lives in a temporary directory.
