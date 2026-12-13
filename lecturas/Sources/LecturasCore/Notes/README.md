# Notes/

The notes half of LecturasCore (docs/CORE_API.md «Notes», docs/SPEC.md «Tools», «Notes», «Libreta integration»,
«Annotated PDF export», D30–D43).

| File | What |
| --- | --- |
| `Annotations.swift` | Types (`Bookmark`, `Highlight`, `MarkerStroke`, `StickyNote`, `Sheet`…) and the read side. Their JSON keys are pinned by `.lecturas` archives. |
| `AnnotationWrites.swift` | `Annotations.*` writes: bookmarks, highlights with the D32 merge / trim rules, marker strokes and eraser, sticky notes and ink. |
| `AnnotationLog.swift` | `AnnotationSession`: undo / redo of one reader session (row images, conflict check). |
| `StickyLayout.swift` | Icon placement and stacking, the ink canvas height (D31). |
| `NotesNotebook.swift` | Sheets on LibretaCore pages (D34–D39), reconciliation, `NotesHooks` for `.lecturas` and purge. |
| `LibretaPackage.swift` | `.libreta` packages for Libreta (D40, D41) and send tracking. |
| `AnnotatedPDF.swift` | The annotated PDF: incremental update (A10) or the CoreGraphics redraw (D43). |
| `NotesPDF.swift` | «Notas como PDF» (D37) and the plain-text CoreText drawer. |

Rules that keep both stores consistent (D38): write the Libreta page first, then the `sheets` row; delete by
`deleted_at` then purge; `NotesNotebook.reconcile` repairs the rest. Sheet add / delete / reorder never go through the
notes undo log (`OperationLog` scope `.elementsOnly`).

Tests: `Tests/LecturasCoreTests/NotesTests.swift`, `Conformance/NotesConformanceTests.swift` (`conformance/notes/`),
`Tests/LecturasCLITests/CLITests.swift` `testNotesCommands`.
