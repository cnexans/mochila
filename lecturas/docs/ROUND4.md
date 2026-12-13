# Lecturas review, round 4

The recovered review stopped before its verification pass. Keep individual fixes in separate commits. Run
`scripts/review-step.sh` after each one and `scripts/review-step.sh full` for the platform pass. The latter runs
Mac UI tests that use the foreground and simulator tests on the iPad Pro and Air. Logs are under
`e2e-artifacts/reviews/<commit>/`.

## Device checks for the changes in this round

- Save a position away from page one. Reopen from Focus, grid, Continue Reading and a metadata result.
  Verify the saved page, the info button, the context menu and Mac Enter and ⌘I. Check grid multiselection.
- On iPad Air in portrait, open a metadata hit with the keyboard visible. Check that the keyboard closes and
  that the first swipe turns the page. Repeat from the info sheet and in landscape.
- Search for a phrase in two EPUB chapters. Choose the second result. Verify the selected chapter and highlight.
  Open Notes several times on a book with a large outline. Confirm responsiveness and the reference label.
- Drag quickly across a long scanned PDF and release halfway through. Measure time to the first visible bitmap.
  A queue test covers stale requests. It does not measure rendering latency.
- On Android, use Back with search, index and notes open. Each press should dismiss one layer before the book closes.

## Remaining findings from the interrupted review

Reproduce these before changing behavior. Start with the large books and narrow windows that exposed the issues.

- Apple readers: verify chapter start positions from the EPUB outline, slow Mac drag gestures, a landscape cover
  in a two-page spread, and the remaining differences between PDF and EPUB page turning.
- iPad: inspect the tag picker with the keyboard up and the library in Split View. Test both orientations.
- Android: check the batch metadata editor after import, EPUB freehand marker support, compact toolbar clipping,
  and TalkBack access to sticky notes.
- Core: measure frequent-term library search on a large corpus. Check late metadata matches, symlinked PDF import,
  and parity of PDF author normalization between Swift and Kotlin.
- Repeat Libreta integration tests and the cross-platform conformance suite after any changes to shared formats.
