# Reader/

The reader half of LecturasCore (docs/CORE_API.md «Reader», decisions R1–R16 in docs/SPEC.md «Implementation
decisions»). Everything here is plain arithmetic and text rules so the Kotlin core can give the same numbers; pinned
by `conformance/reader/*.json` over `conformance/reader/files/` (`scripts/corpus/make-reader-fixtures.py`).

- `PDFBook.swift` — an open PDF: LibretaCore session (A2), positioned text (A3), outline (A4), links (A5), labels (A6).
- `PositionedText.swift` — `PositionedText`, `TextSelection` (hit testing, D32 ranges, words, line quads).
- `HighlightAnchor.swift` — anchors (JSON), builders and re-anchoring (PDF and EPUB), EPUB selection.
- `ReaderFormat.swift` — `PageLabels`, `GoToPage`, `Format.pageLabel/pageOf/pageOfDetailed/spreadOf/chapterLabel/
  epubPosition/ellipsize`.
- `BookOutline.swift` — outline entries, `read`, current section, D27 chapter.
- `InBookSearch.swift` — `InBookSearch`, `TermMatcher`, `InBookHit`.
- `EPUBSanitizer.swift` — the D25 allowlist sanitizer, recovery pass, CSS rewriting, XHTML serializer, text map (D26),
  `SanitizedDocument`, `EPUBText.progression`.
- `EPUBBook.swift` — an open EPUB: sanitized spine items, letters, locators, nav/NCX outline, links, serving.
- `Generated/EPUBAllowlistData.swift` — from `shared/epub/allowlist.json` by `scripts/epub-allowlist.py` (`make
  make-check` verifies it is up to date; `--kotlin <file>` writes the Android twin).

Callers in the library half: `Importer` (`PageLabels.read`, `BookOutline.pdfTopLevelCount`, `EPUBText.blocks`),
`Book` / `Search` (`PageLabels.label`), the indexer (`EPUBText.blocks`).
