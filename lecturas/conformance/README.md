# conformance/

Behaviour shared by the Swift and Kotlin cores (docs/SPEC.md «Tests and Make targets»). Expected outputs are recorded
from the Swift core (`LECTURAS_RECORD=1 swift test --filter ConformanceTests`; the reader files with `--filter ReaderConformanceTests`), reviewed, and never re-recorded to
make the Kotlin core pass. `make conformance-swift` runs `ConformanceTests`, `ReaderConformanceTests`,
`NotesConformanceTests` and `LibraryScenarioTests`.

| Path | What | Runner |
| --- | --- | --- |
| `schema.json` | every object of a fresh `lecturas.db` (sqlite_master SQL, whitespace collapsed), `user_version`, built-in categories | `ConformanceTests.testSchema` |
| `pure/*.json` | pure functions: `{"groups":[{"fn","cases":[{"in","out"}]}]}`; an error is `{"error":"<code>"}` | `testPure` |
| `covers/hash.json` | `cover.colorIndex` for 200 titles | `testCovers` |
| `covers/layout.json` | `cover.layout` (`CoverLayout.json`) for both variants, and `cover.hyphenation` (a word with its Spanish syllable breaks, «Elec-troen-ce-fa-lo-gra-fis-ta»; CR3) | `testCovers` |
| `archives/basic.lecturas` | imported into an empty library (ids kept) and exported again: byte-identical | `testArchive` |
| `files/` | committed small inputs (`basic.pdf`) | |
| `reader/files/` | committed reader inputs built by `scripts/corpus/make-reader-fixtures.py` (deterministic, stdlib): `esquema.pdf` (3-level outline with explicit, named-string, name and GoTo destinations, an entry without one, page labels i ii 1 2 3 Ap-A, GoTo/URI/Named links), `columnas.pdf` (two columns), `girado.pdf` (crop box, `/Rotate` 90/180/270, text rotated 30°), `ligaduras.pdf` (fi/fl glyph names, ToUnicode ff and U+FB03), `escaneado.pdf` (image-only page), `muestra3.epub` (EPUB 3: nav, hostile markup, CSS, SVG, MathML, obfuscated font, non-linear item), `muestra2.epub` (EPUB 2: NCX, malformed XHTML, invalid UTF-8, a too-deep item → placeholder) | |
| `reader/pdf.json` | `pdf.size`, `pdf.outline` (as `OutlineEntry`, 1-based pages), `pdf.links` (as `ReaderLink`), `pdf.pageLabels` (stored JSON + labels). The raw A3–A6 outputs (positioned text, outline, links, labels) are pinned in Libreta's `conformance/pdf/{positioned,outline,links,labels}.json`, not here | `ReaderConformanceTests.testPDF` |
| `reader/selection.json` | `selection.index`, `selection.range`, `selection.word`, `selection.text`, `selection.lineQuads`, `anchor.pdf`, `anchor.reanchor`, `anchor.epub`, `anchor.epubReanchor` | `testSelection` |
| `reader/format.json` | `pageLabels.label`, `goto.page`, `goto.percent`, `format.pageOf`, `format.pageOfDetailed`, `format.spreadOf`, `format.chapterLabel`, `format.epubPosition`, `format.ellipsize` | `testFormat` |
| `reader/epub.json` | `epub.spine` (+ letters, obfuscated fonts), `epub.outline`, `epub.sections`, `epub.document` (sanitized XHTML, blocks, body text, text map, ids, heading), `epub.locator`, `epub.resolve`, `epub.serve`, `epub.selection`, `epub.progression`, `outline.current` | `testEPUB` |
| `reader/sanitize.json` | `epub.sanitize` (hostile and malformed XHTML inline, with / without a manifest), `epub.css` | `testSanitize` |
| `reader/search.json` | `search.phrase`, `search.terms`, `search.snippet`, `search.place`, `search.inBook` (indexed and on the fly, PDF and EPUB) | `testSearch` |
| `notes/pure.json` | `sticky.iconCenter`, `sticky.iconCenters`, `sticky.canvasHeight`, `notes.sheetSize`, `notes.referenceOrigin`, `notes.notebookId`, `notes.referenceText`, `notes.notebook`, `notes.sheetReference`, `pdf.userPoint`, `pdf.date` | `NotesConformanceTests.testPure` |
| `notes/scenarios/annotations.json` | D32 merge / trim and annotation undo on page 1 of `files/basic.pdf`: steps with the page's highlights after each | `testAnnotationsScenario` |
| `notes/scenarios/sheets.json` | sheets created, deleted, restored, purged, broken (missing page, orphan page, orphan notebook) and reconciled | `testSheetsScenario` |
| `notes/archives/notes.lecturas` | a book with every kind of annotation and four sheets (recorded once; ids kept on import) | |
| `notes/libreta/*.libreta` | sheet packages of that library at a fixed clock (`sheets`: «Enviar notas»; `copy`: «Enviar otra copia»), byte-identical (the SPEC's `libreta/*.libreta`) | `testLibretaPackages` |
| `notes/pdf/annotated-table.pdf` | the annotated PDF of that library with `--sheets`, byte-identical | `testAnnotatedArchivePDF` |
| `notes/pdf/annotated.json`, `annotated-<name>.pdf` | annotated PDFs of `notes/files/` (xref stream with `/ID` and `/Rotate 90`, object-stream pages with an indirect `/Annots`, hybrid with `/Rotate 180`, broken offsets → redraw) | `testAnnotatedCases` |
| `hostile/` | hostile inputs written by `scripts/corpus/make-hostile.py` (deterministic, stdlib; the list is in its docstring): zip bombs with lying sizes and a high ratio, a bad CRC, NFC and case duplicate names, path traversal, internal DTD, billion laughs, deep XHTML, the recovery stack and attribute bombs, an EPUB with every chapter damaged, DRM, an encrypted PDF, an outline cycle, a 5 MiB XMP packet, not a book, and two hostile `.lecturas` (a 71 680-character sticky note, a traversal entry). `expected.json` (`{"cases":[{"file","out":{"status","label","error"?}}]}`, one per line): each file imported into an empty library (`.lecturas` through the archive import) in ≤ 20 s, nothing written outside it | `ConformanceTests.testHostile`, Kotlin `ConformanceTest.hostile` |
| `scenarios/*.json` | library scenarios (CR6): `{"steps":[{"do":{"op",…},"out"}]}` one step per line, run on a fresh library; ops `import` (paths relative to `conformance/`), `index`, `list`, `search`, `facets`, `edit`, `apply`, `delete`, `restore`, `purge`, `tags`, `tag.*`, `categories`, `category.*`, `ref` (`BookRef.resolve`); books are named by title. Outputs normalized: ids → `@idN` (first appearance), `…At` → `@t`, paths → NFC file names, image-cover colours → `@color`. Files: `import`, `naming`, `tags`, `categories`, `filters`, `search`, `indexing` («Sin texto» books are not text hits), `cli_refs`; `search` also covers typographic quotes as phrases and EPUB hits with their chapter (RC4, RC5) | `LibraryScenarioTests` (record with `LECTURAS_RECORD=1`), Kotlin `LibraryScenarioTest` |
| `scenarios/files/` | synthetic scenario inputs written by `scripts/corpus/make-scenarios.py` (which also writes the step lists and keeps recorded outputs of unchanged steps): `sintexto.pdf`, `contexto.pdf`, `Carla Gómez - Montañas (1999).pdf`, `largo.pdf` | |
| `pdf/facts.json`, `pdf/*.pdf` | the import cover step (`pdf.coverFacts`) on six synthetic first pages written by `scripts/corpus/make-pdf-facts.py`: photo cover, title over an image, text-only title page, scanned page with an OCR layer, blank, vector-only cover. `out`: `letters`, image `coverage`, `needsInk`, the `ink` of the page drawn small (always measured by Swift) and the `cover` decision (RC3). The reader's PDF/EPUB cases are in `reader/`, the notes half's in `notes/` | `ConformanceTests.testCovers`; Kotlin `ConformanceTest.pdfCoverFacts` (computes letters, coverage and the decision with the pinned ink); Android `CoverInkTest` (the app's ink within 0.05) |

**On the device.** `make e2e-android` packages this folder as androidTest assets: the instrumented tests import its
synthetic books (`reader/files/`, `files/`), and `CrossPlatformTest` checks that a `.lecturas` made by the Swift CLI
goes through the Android app and back byte-identical (docs/ANDROID_NOTES.md «App»). `CoverWidthTest` measures every
line of `covers/layout.json` with Android's `Paint` (CA11). The CA1 corpus (`make corpus`'s 50 PDFs and 10 EPUBs) is
generated at build time into the test assets (`ca-corpus/`), not kept here.

**Kotlin runner.** It lives in `android/core/src/testFixtures/kotlin/dev/lecturas/core/conformance/`, with the tests in
`android/core/src/test/`. `make conformance-kotlin` runs it, and docs/ANDROID_NOTES.md has the details.

- It runs `schema.json`, `pure/`, `covers/`, `scenarios/`, `archives/basic.lecturas` (byte-identical), `hostile/`, `notes/pure.json` and every
  function of `reader/` (`search.inBook` imports and indexes the fixture with the Kotlin importer and indexer first).
- Cross-checks with the Swift CLI (`LECTURAS_CLI`) cover both directions on one library (lists, search, `check`, the
  `.lecturas` export bytes) and the import pipeline: every synthetic fixture imported and indexed by both cores gives
  the same statuses, labels, books and search results (ids, clock readings and image-cover colours left out).
- Notes in Kotlin (`NotesWritesTest`): `notes/scenarios/annotations.json` (D32 rules, undo / redo),
  `notes/archives/notes.lecturas` (round trip with its sheets) and the `notes/libreta/*.libreta` packages byte for
  byte, and a `.lecturas` with sheets merged into a live notebook. `AnnotatedPdfTest` runs `notes/pdf/annotated.json`
  (byte-identical `annotated-<name>.pdf`; the redraw case counts pages), `notes/pdf/annotated-table.pdf` and
  `notes/scenarios/sheets.json` (SPEC RC2). Reader functions without a Kotlin evaluator would be listed in
  `ReaderNotesConformanceTest.PENDING`, which is empty. The
  Kotlin core is never made to pass by re-recording.

Functions in `pure/`: `textkey.lower`, `textkey.coverTitleKey`, `textkey.fileNameKey`, `tag.clean`, `tag.key`,
`author.split`, `author.isJunk`, `filename.parse`, `filename.build`, `isbn.normalize`, `isbn.valid`, `isbn.twins`,
`isbn.find`, `isbn.forEdit`, `metadata.language`, `metadata.yearIn`, `length.bucket`, `cover.colorIndex`,
`cover.looksLikeCover`, `tint.background`, `format.number`, `format.batchHeader` (with `rejected`, CR2), `search.ftsQuery`
(quoted phrases, RC4), `locator.parse`, and from round 3 `metadata.pdfAuthor` (Info vs XMP authors, RC1),
`metadata.authorClean` and `epub.authorNames` (RC9, RC11), and for the Estante view `shelf.spine` (a book's generated
spine) and `shelf.rows` (a shelf section arranged in rows; `metrics` forces `regular` or `compact`, else by width). Files are written one case per line (canonical JSON) so diffs stay readable.
