# Personal device sync history

## 2026-12-15 · Design proposal

- Established the dated [initiative index](../../README.md), [PRD](PRD.md) and [RFC](RFC.md).
- Scoped v1 to personal devices on LAN or hotspot. Agreed on bidirectional automatic sync with manual fallback, three selection levels per device, incremental transfer, recoverable deletion and conflict review.
- Conditional features include safe merging and shared device recognition. Platform prototypes and authentication review remain pending.
- Reviewed existing Lienzo and Libreta specifications. No runtime, permissions, database or backup changes shipped. App suites and physical device checks are outside this documentation change.

Record delivery commits, affected platforms and verification outcomes here as implementation proceeds.

The [implementation estimate](ESTIMATE.md) uses remote main at 1a4fcfd and the proposal at 3d50eda.

Added exhaustive Swift and Kotlin type mappings and shared allowlist tests. Payload codecs, negotiation and document rejection remain implementation requirements.

Added offline [Libreta](ui/Libreta.html) and [Lienzo](ui/Lienzo.html) interaction prototypes and a [manual regression checklist](ui/README.md). These simulations use sample data only.

## 2026-12-16 · Independent review

The [readiness review](REVIEW.md) records four prerequisites and two follow-up questions. All remain open.

## 2026-12-16 · Review decisions

Accepted all six comments. Updated the PRD, RFC and app specifications and added the [wire contract](WIRE.md). The [review matrix](REVIEW.md) separates documented decisions from outstanding implementation tests.

Updated both [prototypes](ui/README.md) with bilateral approval, revocation and a low-space scenario.

## 2026-12-16 · Shared module, frames and message codecs (M01)

Added the shared engine at [sync/](../../../sync/README.md). The Swift package `MochilaSync` provides the `MochilaSyncCore` library. Its Kotlin/JVM twin is the Gradle build `mochila-sync`, module `:core` (`dev.mochila:sync-core`). Both implementations contain a strict JSON reader and compact writer, the frame codec, the wire value rules and the 21 v1 control messages as an exhaustive enum or sealed interface. Libreta, Lienzo and Lecturas are not wired to the engine yet. No app, schema, permission or network behavior changed.

The two implementations run one corpus in `sync/conformance`:

- `frames.json` copies the four WIRE vectors verbatim and adds the 64 KiB and 262144-byte boundaries and malformed headers.
- `json/strict.json` covers JSON acceptance and the exact bytes the writer must produce.
- `messages/` holds 41 valid and 86 invalid message bodies with their expected type or rejection code.

The [wire contract](WIRE.md#message-fields-and-encoding) now records the field tables, value rules, pagination, decoder check order and the added PROTOCOL error code.

Commits: `fd6db72` package and strict JSON, `23983a2` frames, `2c77083` messages and corpus, `bff99cd` wire contract.

Platforms: macOS host (Swift 6.2.3, tools 5.10) and JVM 17 (Android Studio JBR, Kotlin 2.1.0, Gradle 8.11.1).

Verification, all passing:

- `make -C sync test`: 17 Swift tests and 17 Kotlin tests.
- `swift test` and `./gradlew :core:test --rerun` run separately.
- `make -C sync conformance` and `make -C sync make-check`.
- Mutation checks: altering one expected rejection code or the exact-encoding flag made both suites fail, which confirms that the fixture loops assert.
- `xcodebuild -scheme MochilaSync -destination 'generic/platform=iOS Simulator' build` succeeded. The tests themselves ran only on the macOS host.

Failed: none.

Blocked: none. This milestone has no device-dependent checks.

Skipped:

- Libreta, Lienzo and Lecturas suites. None of their files changed and nothing links the new package yet.

## 2026-12-16 · Canonical JSON, manifests, type admission and revision graph (M02)

`MochilaSyncCore` and `:core` now provide the following:

- Canonical JSON and SHA-256 digests over exact bytes (`CanonicalJSON`/`CanonicalJson`, `SHA256Hex.digest`).
- The revision manifest and record descriptor codec and validator (`SyncManifestCodec`).
- Per-plan type admission (`SyncTypeAdmission`).
- The bounded classification of two document heads (`SyncRevisionGraph`).

Nothing calls these yet. Libreta, Lienzo and Lecturas are unchanged, and no app, schema, permission or network behavior changed.

The [wire contract](WIRE.md#canonical-json) now records four sets of rules:

- Canonical encoding: members sorted by UTF-8 key bytes and no normalization.
- Manifest validation: the check order and the error codes `missing_ref`, `inconsistent_size` and `not_canonical`. Delete and exit carry no records and a non-empty `affected`. Move requires a group.
- Type admission: `cross_app`, `unadvertised`, `unsupported`, `undeclared` and `overdeclared`. All are reported as UNSUPPORTED_TYPE, and a cross-app HELLO is INCOMPATIBLE.
- The revision graph procedure: alternating searches, a shared bound of 4096 revisions, cycle and digest aborts, and merge bases.

The shared corpus in `sync/conformance` grew by four parts:

- `canonical/vectors.json`: 15 vectors with exact bytes and SHA-256, 7 inputs without a canonical form and 11 non-canonical spellings.
- `manifests/`: 12 valid and 60 invalid manifests with their code and path.
- `admission/cases.json`: 5 sessions and 23 plans.
- `graph/scenarios.json`: 34 scenarios.

The graph scenarios include the RFC example (r1, r2 and r3 merged into r4, and C receiving r4 through B), linear advance, disjoint and criss-cross histories, 4096- and 4097-revision chains in both directions, fast-forwards over a 10000-revision history, cycles and digest mismatches.

Commits: `128fe9e` canonical JSON and digests, `f7f1714` manifests, `e3c60be` type admission, `c4cab27` revision graph, `e143cbe` wire contract.

Platforms: macOS host (Swift 6.2.3, tools 5.10) and JVM 17 (Android Studio JBR, Kotlin 2.1.0, Gradle 8.11.1).

Verification, all passing:

- `make -C sync test`: 34 Swift tests and 34 Kotlin tests.
- `make -C sync conformance` and `make -C sync make-check`.
- Mutation checks: changing one graph expectation, one admission reason and one manifest error path made the matching test fail in both languages. The fixtures were then restored.
- `xcodebuild -scheme MochilaSync -destination 'generic/platform=iOS Simulator' build` succeeded. The tests themselves ran only on the macOS host.

Failed: none.

Blocked: none. This milestone has no device-dependent checks.

Skipped:

- Libreta, Lienzo and Lecturas suites. None of their files changed and nothing links the package yet. The admission tests do read `libreta/conformance/sync-types.txt` and `lienzo/conformance/sync-types.txt`.

## 2026-12-16 · Wave 1 integration (M03–M28 tracks)

Merged the eight wave-1 track branches into `feat/sincronizacion-local-0.2.0` with `git merge --no-ff`, in this order:

- `9f27e57` engine (`sync/w1-engine`): `mochila_sync_*` store (`SQLSyncStore`/`SqlSyncStore`), session engine and its 12 replayed transcripts, fault transport, file staging and fake adapter. Divergence is report-only (CONFLICT); review mode, move groups, scope exits and trash restore/purge are not in the engine yet.
- `e1b63d3` transport (`sync/w1-transport`): P-256 identity and hand-written DER certificate, TLS 1.3 transport with SPKI pinning (NWConnection and JSSE), QR URI, PAIR_* messages, SAS code pairing and the `make -C sync interop` peers. The peers still use a small fake exchange rather than the session engine. The 120 s idle timeout is not implemented.
- `40d3182` lifecycle (`sync/w1-lifecycle`): lifecycle engine, scheduling and backoff, diagnostics, capacity estimator and free-space providers, Bonjour discovery and the `:android` module (NSD, AndroidKeyStore, StatFs, process lifecycle).
- `be2c91f` reconcile (`sync/w1-reconcile`): reconciler, subtree and receipt checks, review and trash ledgers. The session does not call them yet.
- `6487cad` Libreta adapter (`sync/w1-libreta`): schema v3 with `sync_tracking`, `sync_generation`, `sync_dirty` and their triggers; `LibretaSync` and `dev.libreta:sync`. Binaries older than v3 refuse libraries migrated to v3.
- `14f350d` Lienzo adapter (`sync/w1-lienzo`): schema v2 with generation, dirty log and trash tables; `applySynced`; `LienzoSync` and `dev.lienzo:sync`; `lienzo sync enable|export-doc|apply-doc`, `lienzo trash list|restore` and `make -C lienzo sync-interop`.
- `7a3b4ac` Apple UI (`sync/w1-apple-ui`): `MochilaSyncUI` and the «Mis dispositivos» screens on a fake service, linked only by Libreta, LibretaPad, Lienzo and LienzoPad.
- `0a921fb` Android UI (`sync/w1-android-ui`): Compose sync screens on `FakeSyncService`. The branch must not ship before the real controller is installed through `SyncServices.install`.

Integration fixes, folded into the merge commits so every commit builds:

- Docs, `sync/CONTRACTS.md` and `sync/Makefile`: both sides kept. The conformance filter and the make-check file list now hold every track's suites and files.
- The engine and the lifecycle track both declared `SyncClock` and `SyncManualClock` with different meanings. The session keeps `SyncClock`; the lifecycle's monotonic scheduler is now `SyncScheduler`, `SyncManualScheduler` and `SyncDispatchScheduler` (Kotlin `SyncSystemScheduler`).
- Both tracks declared `SyncDefaultCapacityEstimator`. The capacity track's version stays (5 MB safety reserve, every journal growth summed, conformance vectors). The engine's copy was removed, and its store and session tests now pass `safetyReserveBytes: 0` explicitly. WIRE «Session engine» rule 7 now points at «Capacity estimate».
- `SyncBonjourDiscovery` and the transport stubs were removed from `SyncNet.swift` by both tracks; the file keeps only a pointer comment.
- `libreta/android` and `lienzo/android` settings now hold a single `includeBuild("../../sync/android")` block named `mochila-sync` that substitutes both `sync-core` and `sync-net`, together with `include(":sync")`.

Verification on the macOS host (Swift 6.2.3; JVM 17 from the Android Studio JBR), all passing:

- `make -C sync test`: 158 Swift tests and the Kotlin `:core`, `:net` and `:peer` builds. Together with `:android:assembleDebug :android:testDebugUnitTest`, the Kotlin sync suites ran 149 tests.
- `make -C sync conformance`, `make -C sync make-check` and `make -C sync interop` (32 checks across both directions).
- `xcodebuild` for the iOS Simulator succeeded for the `MochilaSyncNet` and `MochilaSyncUI` schemes. The old `MochilaSync` scheme is now `MochilaSync-Package`, because the package has three library products.
- Libreta: `swift test` ran 259 tests with 2 skipped. On Android, `:core:test :sync:test :app:testDebugUnitTest` ran 165 tests with 8 skipped, and `:app:assembleDebug` succeeded.
- Lienzo: `swift test` ran 323 tests. On Android, `:core:test :sync:test :app:testDebugUnitTest` ran 210 tests with 2 skipped, and `:app:assembleDebug` succeeded. `make -C lienzo sync-interop` passed.
- Lecturas: `scripts/review-step.sh core` passed at `0a921fb`. It was run with `status.showUntrackedFiles=no` because the untracked `.claude/` directory holds the agent worktrees. The Lecturas Android composite still configures, with `:android` and `:mochila-sync` included.
- Apps: `make -C libreta app` and `make -C lienzo app` built for macOS. The `LibretaPad` and `LienzoPad` schemes built for `generic/platform=iOS Simulator` in Debug.

Failed: none.

Blocked:

- `make -C libreta sync-interop` and the LIBRETA_CLI cross-check of export bytes. The Libreta sync CLI (`libreta sync serve|connect|export-doc`) and `libreta/mk/sync.mk` are not built yet.
- The same-network simulator harness (`make -C sync e2e`). Its orchestrator and the real SyncController are wave 2.
- Device-only checks, left for Carlos: mDNS on a real LAN and on a hotspot, the local-network prompt, camera QR scanning, NSD between phones, client-isolating networks, real low disk, and the human security review of the SAS construction.

Skipped:

- XCUITest and Android instrumentation runs (`make -C libreta e2e-ui`, `e2e-ipad`, `make -C lienzo e2e-ui`, `e2e-ipad`) and their PNG artifacts. These belong to the integration round with the real controller.
- `scripts/review-step.sh full` for Lecturas.

## 2026-12-16 · Wave 2 integration (two-peer slices, controllers, reviews, review UI, harness; M31 docs)

Merged the seven wave-2 track branches into `feat/sincronizacion-local-0.2.0` with `git merge --no-ff`, in this order:

- `e756d48` Libreta slice (`sync/w2-libreta-slice`): `LibretaSyncAdapter` and `LibretaSyncService` in Swift and Kotlin, `libreta sync enable|identity|pair|grant|approve|serve|connect|status|revoke|forget`, `make sync-test|sync-interop|sync-perf`. When an incoming notebook has a null `folderId`, the local folder is kept, so moves to the library root do not propagate yet (WIRE «Libreta documents»).
- `cc73907` Lienzo slice (`sync/w2-lienzo-slice`): `LienzoSyncService`, scope-wide export, an orphan-aware scope and `lienzo sync identity|trust|propose|revoke|status|serve|connect`. `SyncNWTransport` now cancels refused connections instead of leaving reads pending.
- `b21c46c` Apple wiring (`sync/w2-apple-wiring`): `SyncController`, `SyncControllerDependencies`, `SyncKeychainKeyStorage` and `SyncLocalAddress` in `MochilaSyncNet/Controller`. The real controller runs on macOS and iPad behind consent.
- `36f7a2d` Android wiring (`sync/w2-android-wiring`): the real SyncController in both Android apps, with AndroidKeyStore, NSD, StatFs and the process lifecycle, plus the debug e2e extras.
- `1806a71` review storage (`sync/w2-review-storage`): `SyncAdapter.relink`, `SyncDuplicates`, `SyncMoveGroupCheck`, Libreta and Lienzo review storage and resolution, trash restore and purge, and duplicate relink.
- `9f7de68` review UI (`sync/w2-review-ui`): review, Papelera, update-needed, offline, scope-exit and subtree states on all platforms. Adds `SyncServiceState.detached` and `.synced` and `SyncRoute.review`.
- `8d6377a` harness (`sync/w2-harness`): `sync/e2e` orchestrator, Apple and Android step drivers, `make -C sync e2e|e2e-list|e2e-clean|e2e-selftest` and `make sync-e2e` per app.

Conflict resolutions, kept in the merge commits:

- `sync/CONTRACTS.md`: every track's change-log lines kept.
- `lienzo sync`: the session subcommands and the review subcommands (`reviewSubcommands`) are both registered.
- The Libreta and Lienzo `SyncAppHost` on Apple keep the real controller, the probe and the lifecycle hooks. The review-UI `wireID` mapping and `isSynced` are added on top. The same applies to the Android `SyncServices`: the e2e extras and `start()` are kept, and the fake-folder or fake-board mapping, `wireId` and `isSynced` are added.
- `mk/sync.mk` in both apps: `sync-test`, `sync-interop` and `sync-perf` are kept and `sync-e2e` is added. `CONFORMANCE_EXTRA` keeps `sync-interop`.

Integration fixes, `0856c86`:

- `LibretaSyncAdapter`, in Swift and Kotlin, delegates `storeReviewInput`, `reviewPreview`, `resolve`, `restore`, `purge` and `relink` to `LibretaSyncReviews` and enables its tables. Before, they were stubs. Regression test in both service suites: `testAdapterDelegatesTrashToReviews` and `adapterDelegatesTrashToReviews`.
- Libreta on Apple: `SyncAppHost.makeAdapter` returns the real adapter instead of throwing `SyncNotImplemented`, and `wireID` maps local folders and notebooks through the engine mappings.
- Libreta on Android: `openAdapter` uses `dev.libreta:sync` `LibretaSyncAdapter`. The app-local `LibretaAppSyncAdapter` stand-in was removed, and the device test was updated.
- e2e hook names now match the harness. Apple `SyncE2EHooks` reads `MOCHILA_SYNC_PORT`, `MOCHILA_SYNC_ENDPOINT` and `MOCHILA_SYNC_DIAGNOSTICS`, and still accepts `MOCHILA_SYNC_E2E_*` as aliases. Android `SyncServices` reads the system properties `mochila.sync.e2e`, `.port`, `.endpoint`, `.freeMB` and `.diagnostics` that `SyncE2EDriver` sets, and appends redacted diagnostics to the given file.

M31 documentation, `8af0a51`:

- `libreta/docs/SPEC.md` and `lienzo/docs/SPEC.md` describe what 0.2.0 sync delivers and its limits.
- `docs/README.md` shows the initiative as in integration.
- [MANUAL-DEVICE-TESTS.md](MANUAL-DEVICE-TESTS.md) is the physical-device guide.

Verification on the macOS host (Swift 6.2.3; JVM 17 from the Android Studio JBR; `ANDROID_HOME` = `~/Library/Android/sdk`). Results are at `0856c86` unless noted, all passing:

- `make -C sync test`: 175 Swift tests and 144 Kotlin tests (`:core` 125, `:net` 19).
- `make -C sync conformance`, `make -C sync make-check` and `make -C sync e2e-selftest` (23 orchestrator tests).
- `make -C sync interop`: 32 checks passed, in both directions, including SAS pairing.
- Libreta: `swift test` ran 270 tests with 2 skipped, which are environment-gated: `LIBRETA_INK_PREVIEW` and `LIBRETA_REAL_PDF`. It ran at the merge head. After the fix, `LibretaSyncServiceTests` and `LibretaSyncReviewTests` were rerun: 11 tests. On Android, `:core:test` ran 95 tests with 8 skipped, `:sync:test` ran 30 with 5 skipped (interop without the CLI), and `:app:testDebugUnitTest` ran 69. `:app:assembleDebug` and `:app:compileDebugAndroidTestKotlin` succeeded. `make -C libreta sync-interop`: 5 tests, 0 skipped. `make -C libreta make-check` passed.
- Lienzo: `swift test` ran 335 tests. On Android, `:core:test` ran 123 tests with 2 skipped, `:sync:test` ran 30, and `:app:testDebugUnitTest` ran 84. `:app:assembleDebug` and `:app:compileDebugAndroidTestKotlin` succeeded. `make -C lienzo sync-interop` ran 30 `:sync` tests with 0 skipped. `make -C lienzo make-check` passed.
- Apps: `make -C libreta app-test` ran 146 LibretaTests and `make -C lienzo app-test` ran 150 LienzoTests, so both macOS apps built. `make -C libreta ipad` and `make -C lienzo ipad` built for the iOS Simulator.
- Lecturas: `scripts/review-step.sh core` passed at `0856c86`. As in wave 1, it ran with `status.showUntrackedFiles=no` because of the untracked `.claude/` directory.

Failed: none.

Blocked:

- Same-network simulator runs (`make -C sync e2e APP=libreta|lienzo`) were not attempted here. They take the GUI lock, the simulators and the `libreta_e2e`/`lienzo_e2e` emulators. The drivers were written without a device to run them on, so the first real run will need tuning (sync/e2e/README.md).
- The zero-bytes harness check is blocked until the controllers log `sync session … bytesIn=n bytesOut=n` per session.
- Device-only checks are left for Carlos, following MANUAL-DEVICE-TESTS.md.

Skipped:

- XCUITest, iPad UI and Android instrumentation runs: `e2e-ui`, `e2e-ipad`, `connectedDebugAndroidTest`, including `SyncControllerDeviceTest` and the review-UI tests. They compile but did not run.
- Lecturas `scripts/review-step.sh full`.
- `make -C libreta sync-perf` (opt-in; 200 MB transfer).

Still open after wave 2 (see the track notes in the merge commits):

- The session engine answers divergence with CONFLICT only. It does not yet call WANT_BRANCH, review plans, `SyncMoveGroupCheck.hold` or `SyncDuplicates.suspected`.
- The receiver reads each whole staged object into memory.
- `libreta_sync_objects` has no garbage collection.
- Lienzo has no per-peer projection, and its whole-library selection fails after the first round.
- Code (SAS) pairing is off in the Apple controller.
- `outOfSelection` is never filled by the real controllers.
- `SyncController.kt` is duplicated in the two Android apps.

## 2026-12-17 — Wave fix-1 integration

Six fix-round-1 tracks were merged into `feat/sincronizacion-local-0.2.0` one at a time with `--no-ff`:

- `dd95d5c` engine (`sync/fix1-engine`): plans validated against the advertised HEADS and the receiver's grant, a generation recheck under the write lock before each apply, serialized captures, trash markers and the subtree check for received deletions, streamed staged digests, revoke mid-object, connect timeout and backoff that no longer drops rounds, `admitsNew`, `selectionPeak`, per-peer staging directories, WANT_HISTORY for unheld revisions answered with `ERROR(INVALID_OBJECT)`.
- `feb07fd` security (`sync/fix1-security`): device approval on both screens (`approvingPeer`), pairing deadline, code pairing gated, immediate narrowing, revoke of every live grant, DATA bounded to the planned size, `maxManifestBytes`, bounded read-ahead, commit-time scope recheck, handshake caps and timeouts on both listeners, AndroidKeyStore-signed WIRE certificate.
- `d7f3673` libreta (`sync/fix1-libreta`): folder placement kept across a sync, a remote folder delete trashes only that folder, waiting without placeholder folders, one derived library ID on every device, Android drawer order.
- `63eb22b` lienzo (`sync/fix1-lienzo`): grant scope read in the adapter, one library root ID, `outOfSelection` (`SyncAdapter.referencedOutside`, `SyncOutOfSelection`), deferred apply under a pending agent batch, detach of a child whose ownership card was removed.
- `d3f6fe3` ui (`sync/fix1-ui`): the Android `SyncController` moved to `dev.mochila:sync-net`, controllers fill reviews, trash, synced and scope exits from the ledgers, unreachable and pending instead of «Al día», library root selection, unknown peer free space, Release builds without test substitutes, accessibility and copy.
- `b0ed10c` harness (`sync/fix1-harness`): QR pairing for every pair, per-session byte diagnostics, pause and capacity steps, SIGINT cleanup, GUI-lock owner, Android `waitUpToDate` baseline.

Conflict resolutions, kept in the merge commits:

- WIRE «Session engine»: the engine's rule 8 and the security limits are both kept; security's text is rule 9.
- `SessionEngine.swift` / `Session.kt`: the engine's capture lock, generation recheck, trash ledger and `applyLocked` are kept, and security's commit-time scope check (`OutOfScope` → plan-level `INVALID_OBJECT`) runs inside `applyLocked` after the adapter write. Objects are fetched with security's signature (nothing returned; the manifest is read back from staging). The UI track's duplicate trash-ledger write was dropped in favour of the engine's.
- Lifecycle engines: both pause guards are kept (the policy and the incoming-connection check agree).
- The Android controller: the UI track's rename of the Libreta app controller to `sync/android/net` carried the engine and security changes; the Lienzo-only changes were ported by hand: `outOfSelection` in the snapshot, and `wireId` now goes through the new `SyncController.currentAdapter`. Narrowing keeps the UI track's `save()` (outgoing and incoming) and revokes the wider active grant first, as the security track did (the test store does not supersede active grants). The remote capacity summary uses `selectionPeak`.
- The harness's session-diagnostics change to the deleted Lienzo app controller was already in the shared controller through the rename; the Lienzo app copies stay deleted.
- Swift `SyncController.refresh` fills both the ledgers (UI) and `outOfSelection` (lienzo). The change-poll baseline keeps the UI track's store-cursor seed.
- Test reconciliations, not regenerated outputs: security's H7 test now expects the engine's PLAN-time `UNAUTHORIZED` (WIRE rule 8) instead of a plan-level reject, since a new document outside every agreed root never reaches commit; `stagedBytes()` counts files in the per-peer staging subdirectory instead of the directory entry; the UI track's new controller tests approve the device on both screens; `lowFreeSpaceBlocksApproval` became `lowFreeSpaceDoesNotBlockASelectionWithNothingToDownload`, because `selectionPeak(0) = 0` (conformance capacity vectors) and the fakes report 0-byte roots. Blocking a download that does not fit is now covered only by the vectors.
- `SyncTextTest` (Libreta Android): both tracks' tests kept.

Integration fixes:

- `b0fc1ee` the in-memory LAN test double delivers Found/Lost on its own serial thread. Two lifecycle engines advertising at once deadlocked through it, which hung `:net:test` for 10 minutes.
- `090a2a5` `SyncAdapter.planOrder` (additive, Swift and Kotlin, default unchanged): the engine offers plans in the adapter's order, kept a permutation of the heads. The transcripts are unchanged.
- `5e0af20` Libreta orders plans by folder depth (live folders parents first, notebooks, deleted notebooks, deleted folders deepest first), and its applier writes inside the new `LibretaStore.syncUntracked` SPI (both cores, no schema change). This fixes order-dependent failures after merging: a notebook planned before its folder was refused by the commit-time scope check, and a folder delete applied before its children's deletes made them STALE_BASE through the engine's generation recheck.

Verification at `5e0af20` on the macOS host (Swift 6.2.3; JVM 17 from the Android Studio JBR; `ANDROID_HOME` = `~/Library/Android/sdk`):

- sync: `swift test` 207 tests, 0 failures. Kotlin `:core:test` 148, `:net:test` 19, `:android:testDebugUnitTest` 2, `:peer` compiles. `make -C sync conformance make-check` passed. `make -C sync interop`: 32 passed, 0 failed. `:net:test` was rerun three times after the deadlock fix.
- Libreta: `make -C libreta test` 276 tests, 2 skipped (environment-gated), 1 failure (below). Android `:core:test` 95 (8 skipped, no CLI), `:app:testDebugUnitTest` 64, `:sync:test` 1 failure (below), `:app:assembleDebug` built. `make -C libreta sync-interop`: 5 tests, 0 skipped.
- Lienzo: `swift test` 342 tests, 0 failures (before `090a2a5`; `make -C lienzo sync-test` reran 44 Swift sync tests and `:sync:test` after it). Android `:core:test` 123 (2 skipped), `:sync:test` 36 (6 skipped, no CLI), `:app:testDebugUnitTest` 78, `:app:assembleDebug` built. `make -C lienzo sync-interop` passed.
- Apps: `sync/e2e/build.sh` built Libreta and Lienzo for macOS (`ui-build`) and for the iOS Simulator (`LibretaPad`, `LienzoPad`, build-for-testing).
- Lecturas: `scripts/review-step.sh core` passed at `5e0af20` (with `status.showUntrackedFiles=no` for the untracked `.claude/` and `docs/.../e2e/` screenshots).

Failed:

- `LibretaSyncPlacementTests.testNotebookWaitsForItsFolderWithoutPlaceholder` (Swift) and `LibretaSyncPlacementTest.notebookWaitsForItsFolderWithoutPlaceholder` (Kotlin), at line «adopting the folder is not a new edit»: after the folder is granted and the waiting notebook is adopted, the next round sends one revision of the notebook. While it waited, the receiver's own edit was exported with `folderId` redacted (the folder was outside its scope); after adoption the export names the folder, so it differs from the receiver's head. Before the merge this was hidden by plan order (the owner's re-export arrived in the same round). The content is the owner's; nothing moves. Left for the Libreta fixer: export the awaited parent of a waiting notebook, or accept the extra revision.

Blocked:

- Same-network simulator and emulator runs (`make -C sync e2e`): not attempted. They take the GUI lock, the simulators and the e2e emulators, and the mac pairs need Local Network access granted once for the Debug apps.

Skipped:

- XCUITest, iPad UI and Android instrumentation runs (they compile; they did not run).
- Lecturas `scripts/review-step.sh full`, `make -C libreta sync-perf`.
- A test that a download which does not fit blocks approval with the real controller (see the reconciliation above).

Still open (from the track notes in the merge commits): WANT_BRANCH and review-mode plans (divergence is CONFLICT only), `keep_deleted`, Libreta and Lienzo `admitsNew`, a separate wire code for a deferred apply, Lienzo move groups, `exit` and per-peer projection, the Lienzo descendant-board delete, the duplicates preview in the proposal flow, review edit times, the iPad device name, Mac-to-Mac pairing while code pairing is gated, and the Android Compose sync screens in the e2e driver.

## 2026-12-17 — Wave fix-2 integration

Six fix-round-2 tracks were merged into `feat/sincronizacion-local-0.2.0` one at a time with `--no-ff`:

- `593edb7` engine (`sync/fix2-engine`): only `committed`/`stored` receipts are final (a conflict receipt is decided again); divergence and unknown bases go to review in the same round (PLAN mode=review with `base`, STORED through the review ledger, `SyncSessionEvent.reviewOpened`); CAPACITY no longer gates the session (`ERROR(NO_SPACE, id)` per plan that does not fit, free space rechecked before each WANT); list caps and saturating totals; deleted documents acknowledged by the peer stay in scope; apply side effects are not local edits; a 64-request WANT_HISTORY window; `discoveryQuiet`; `hasKeyChanged`; Lienzo generation offset and `synchronous=FULL`; Libreta exports a waiting parent whatever the visibility.
- `b6f4c1b` security (`sync/fix2-security`): configurable peer caps (`maxPeerEntries`, `maxPeerPlans`), `narrowed` (a peer never widens recursion), pairing challenge spent once, local-only QR hosts, trust replaces pins of the same installation with a key-changed notice, self-pairing message, only active grants widen export visibility, REVIEW.md «Accepted exceptions».
- `e3fff4f` libreta (`sync/fix2-libreta`): the placement test failure from fix-1 fixed, `collectObjects` on enable and after purge, streamed asset hashing, settable `supportedTypes`, hidden `libreta sync serve --without-type`.
- `9831937` lienzo (`sync/fix2-lienzo`): «Both» and «Destination only» board moves converge in one round, untracked apply (`Writer.tracksSyncChanges`), `planOrder`, synced deletions kept in scope, `enable` raises generation 0 to 1, boards missing an asset file are deferred, `synchronous=FULL`.
- `4a3f806` ui (`sync/fix2-ui`): ROOTS entries carry optional `bytes` so the receiver blocks approval for lack of space, remote revoke/decline notices, duplicates listed with a proposal and linked only on «Vincular», status page with offer, scope and documents, «A descargar N MB».
- `b956d6a` harness (`sync/fix2-harness`): Debug `peerEndpoint` hint for NAT pairs, partial `summary.json` after every pair (`complete`), mid-step screenshots, Android driver on the Compose screens, QR field without autocorrection, Libreta `sync-layers`, `review-step.sh check`, `docs/.../e2e/` ignored.

Conflict resolutions, kept in the merge commits:

- Peer list caps (`SessionEngine.swift`, `Session.kt`): security's configurable `config.maxPeerEntries`/`maxPeerPlans` are the live limits; the engine's public `SessionRunner.maxListEntries`/`MAX_LIST_ENTRIES` stay and now equal the configuration default. HEADS counts every received entry (security), the PLAN guard keeps the engine's review rule (apply, or any mode with a `base`). The duplicate `total(_:)` added by both tracks was kept once.
- Scope narrowing: the engine's `covered`/`coveredByName` decides coverage (a recursive root is never judged through this device's own documents); security's `narrowed` still caps the adopted roots' recursion. WIRE: the engine's text is «Session engine» 10, security's is 11, cross-referenced.
- Lienzo change feed: both generation-0 fixes are kept. The adapter cursor is the store generation plus one (engine) and `enable` also raises 0 to 1 (lienzo); the missing-asset deferral was converted to cursor units (`min(current, mark)`). The engine's gen-0 tests now reset the store generation to 0 after `enable` to keep covering a library enabled by an older build.
- Lienzo `planOrder`: both tracks added one with opposite orders for live boards. The lienzo track's order (deleted-in-place first, live parents first, then unheld, then deleted deepest first) was kept with its tests; the engine's deepest-first draft was dropped (its side-effect concern is covered by untracked apply). WIRE rule 10 points to the Lienzo plan-order bullet.
- Libreta and Lienzo WIRE visibility text keeps security's «active grants only»; the libreta and lienzo tracks' new bullets are kept.
- Controllers: Swift handles both `.reviewOpened` (engine) and the remote revoke notice (ui); the Kotlin companion keeps `keyChangedMessage`/`SELF_PAIRING` (security) and `remoteRevoked`/`remoteDeclined` (ui); `paired` keeps security's pin replacement and dials `endpoint ?: env.peerEndpoint()` (harness). Both tracks' controller tests are kept.
- e2e driver and orchestrator: the harness's on-screen helpers (`tick`, `withCapacity`, `capacityOf`, `_capacity`) are kept, with the ui track's «A descargar» wording.
- MANUAL-DEVICE-TESTS.md: both tracks' Lienzo checks; the known gaps now say divergence opens «Revisar versiones» since fix-2.

Integration fix:

- `dadebae` the security merge had taken the apply-only PLAN guard in `Session.kt`, so Kotlin answered PROTOCOL to review plans (4 `:core:test` failures, including transcript `05-divergent.json`). Restored the engine rule next to `maxPeerPlans`, as in Swift.

Verification at `dadebae` on the macOS host (Swift 6.2.3; JVM 17 from the Android Studio JBR):

- sync: `swift test` 237 tests, 0 failures (serial run). Kotlin `:core:test` 168, `:net:test` 52, 0 failures. `make -C sync conformance make-check` passed. `make -C sync interop`: 32 passed, 0 failed.
- Libreta: `swift test` 281 tests; Android `:core:test` 98 (8 skipped, no CLI) and `:sync:test` 43 (7 skipped, no CLI), 0 failures. The fix-1 placement failure (`testNotebookWaitsForItsFolderWithoutPlaceholder`, both languages) now passes. `make -C libreta sync-interop`: 7 tests passed.
- Lienzo: `swift test` 357 tests, 0 failures (the source-only move test is skipped unless `LIENZO_SYNC_SOURCE_ONLY_MOVE=1`). Android `:core:test` 123 (2 skipped), `:sync:test` 49 (6 skipped), 0 failures. `make -C lienzo sync-interop` passed.
- Apps: `sync/e2e/build.sh <app> mac|ipad` built Libreta and Lienzo for macOS and the iOS Simulator; `:app:assembleDebug` and `:app:compileDebugAndroidTestKotlin` built for both Android apps.
- Lecturas: `scripts/review-step.sh core` passed at `dadebae` (with `status.showUntrackedFiles=no` for the untracked `.claude/`).

Failed (load-dependent, passed on rerun; not fixed):

- First parallel `swift test` run of sync, alongside the Libreta and Lienzo suites: `SyncControllerTests.testPairSelectSyncPauseAndForget` («timed out waiting for manual round») and `testStatusShowsTheOfferTheScopeAndARemoteRevocation` («timed out waiting for device approval»). The 17 controller tests passed alone, and the full sync suite passed serially.
- Same parallel run of Libreta: `InkPerformanceTests` thresholds (`test_outlineOf2000PointStroke` 58 ms vs 40, `test_preciseEraserScrubScalesWithThePathNearEachStroke` 636 ms vs 400). All 4 passed alone.

Blocked:

- Same-network simulator and emulator runs (`make -C sync e2e`): not attempted here. They need the GUI lock, the simulators and e2e emulators, and Carlos must grant Local Network to the Debug Libreta and Lienzo apps for the mac pairs.

Skipped:

- XCUITest, iPad UI and Android instrumentation runs (compiled only), Lecturas `scripts/review-step.sh full`, `make -C libreta sync-perf`, and `:android:testDebugUnitTest` of `sync/android`.

Still open (from the track notes in the merge commits): Lienzo source-only move (UNAUTHORIZED), move groups, `exit` and per-peer projection; Lienzo `lienzo_sync_objects` is never collected; a board deferred for a missing asset is not counted as pending; linking a duplicate does not open «Revisar versiones»; no wire NO_SPACE reason in SCOPE; `keyChanged` for a trusted alias presenting a new key outside pairing; Android emulators sharing one identity pin and the iPad pair's QR expiring after injection (harness); offline conflict across a restart, trash/restore and A→B→C e2e steps; a Mac whose first IPv4 is non-private (Tailscale CGNAT) now fails QR display with `networkIsolated`; Kotlin lets the receiver narrow a proposal by declining and proposing back, Swift does not; WIRE.md «pending implementation» for cross-language PDF/board round trips.

## 2026-12-17 — Wave fix-1 integration (round 3: code pairing on)

Carlos's binding decisions of 2026-12-17: make sync work end to end first, and release code (SAS) pairing on Apple and Android without active-interception tests. The channel is TLS 1.3 with mutual authentication and SPKI pinning, the code binds both pins and the transcript, and Carlos explicitly accepts the residual risk. REVIEW.md «Code pairing gate», RFC «Connection lifecycle» 3 and WIRE.md «Pairing» record the decision and the accepted risk.

Six fix-1 tracks were merged into `feat/sincronizacion-local-0.2.0` one at a time with `--no-ff`:

- `6e19953` engine (`sync/fix1-engine`): code pairing enabled on Apple and Android (`SyncControllerDependencies.codePairing`, defaults flipped to true); a scanner connecting no longer expires the QR window; the in-memory discovery LAN delivers events on its own serial queue (`drain()` for tests), which removes a lock-order deadlock between two engines advertising at once.
- `29b5914` security (`sync/fix1-security`): code pairing that interoperates: both screens open a code window, each dials the discovered untrusted services, the lower pin initiates and the higher pin answers; a dial refused because the other screen is not open yet is retried; a rejected or mismatched code ends the pairing on both screens. Kotlin bounds the initiator by the window expiry. The rest of the security issue list was already fixed on the base and re-checked against its regression tests.
- `1a7e4b6` libreta (`sync/fix1-libreta`): a remote Lienzo board delete deletes that board only (descendants survive), Swift and Kotlin. The Libreta issues were already fixed on the base.
- `8249776` lienzo (`sync/fix1-lienzo`): a source-only board move no longer ends the round with UNAUTHORIZED: a document the peer acknowledged but no longer lists in HEADS is not offered (`SessionEngine.planOutgoing`, Kotlin `Session.planOutgoing`).
- `1cd2955` ui (`sync/fix1-ui`): code pairing again (third implementation), with a 1 s retry of a refused dial (`CODE_RETRY_MILLIS`), a search that continues after an attempt drops before any code is shown, and the dialed endpoint remembered for the new peer.
- `00b8353` harness (`sync/fix1-harness`): offline conflict opens «Revisar versiones» on both sides and survives a relaunch (`relaunch`, `reviews` steps).

Conflict resolutions, kept in the merge commits:

- Code pairing came from three tracks. One implementation per language was kept. Swift: fix1-ui's initiator (retry, continued search, endpoint remembered) and its `byCode`/`presented` flags, reading `SyncLifecycleEngine.discoveredServices` (security). fix1-ui's `SyncTeeDiscovery` was dropped, because the asynchronous in-memory LAN (engine) already removes the deadlock and the engine filters services by app and version. Also dropped: the engine's `discoveredEndpoints` and `SyncCodePairingConnector.codePairingConnect`. The protocol method is security's `connectForCodePairing(to:) -> SyncTransport`. `SyncControllerDependencies.codeConnect` is a non-optional closure that defaults to that connector, and `codePairing` stays. Kotlin: fix1-ui's `retryAt`/`CODE_RETRY_MILLIS` and its per-window `presented` replace security's `askedUser`. Security's window-bounded initiator and its responder rule for code windows (`allowsCode || !isChallengeSpent`) stay.
- Tests: the engine's code-pairing controller tests duplicated security's (same scenario, fewer checks) and were dropped. The security tests and fix1-ui's late-second-screen tests are kept in both languages, along with the engine's `codePairingCanStillBeTurnedOffByTheHost`. Docs and Compose comments take security's text. REVIEW.md lists all four pinning tests.

Integration fixes:

- `6334c28` the e2e fake world still refused code pairing on Apple. `code_pairing = True`, and `test_code_pairing_pairs_the_bonjour_sides` replaces `test_code_pairing_is_refused_by_apple_sides`. The README now says code pairing is on and that QR stays the default.
- `1e81164` libreta/docs/SPEC.md, lienzo/docs/SPEC.md and MANUAL-DEVICE-TESTS.md no longer say code pairing is off on Apple. The manual tests now ask for one Mac ↔ Mac and one iPad ↔ Android code pairing.

Verification at `1e81164` on the macOS host (JVM 17 from the Android Studio JBR):

- sync: `make -C sync test`: Swift 240 tests, 0 failures. Kotlin `:core:test` 168 and `:net:test` 54, 0 failures. `make -C sync conformance make-check` passed. `make -C sync interop`: 32 passed, 0 failed (SAS pairing in both directions included). `sync/e2e` orchestrator unit tests: 48 passed.
- Libreta: `swift test` 281 tests (2 skipped), 0 failures. Android `:core:test` 98 (8 skipped, no CLI) and `:sync:test` 43 (7 skipped, no CLI), 0 failures.
- Lienzo: `swift test` 358 tests, 0 failures. Android `:core:test` 123 (2 skipped) and `:sync:test` 51 (6 skipped), 0 failures.
- Apps: `sync/e2e/build.sh <app> mac|ipad` built Libreta and Lienzo for macOS and the iOS Simulator. `:app:assembleDebug` and `:app:compileDebugAndroidTestKotlin` built both Android apps.
- Lecturas: `scripts/review-step.sh core` passed at `1e81164`.

Failed: none in this round.

Blocked:

- Same-network simulator and emulator runs (`make -C sync e2e`), including `--pairing code` on mac-ipad, were not attempted. They need the GUI lock, the simulators and the e2e emulators. The earlier blocker also still applies: Local Network permission for the Debug apps on the Mac pairs.

Skipped:

- XCUITest, iPad UI and Android instrumentation runs (compiled only), including the Compose code-pairing tests. Also skipped: `make -C libreta sync-interop`, `make -C lienzo sync-interop`, Lecturas `scripts/review-step.sh full` and `:android:testDebugUnitTest` of `sync/android`.

Still open (from the track notes in the merge commits):

- Code comparison between two physical devices, especially Mac ↔ Mac, is Carlos's manual check.
- A paused device does not browse, so its code screen can only be dialed.
- The higher pin's probe dial counts as one of the responder window's three failures.
- Lienzo per-peer projection, move groups and `exit` manifests are still missing. After a source-only move, the receiver's edits to the detached child stay local.
- Review edit times show «Hora desconocida» (`SyncReviewPreview` has no time fields).
- The Lienzo Android tab label «Dispositivos» vs «Mis dispositivos».
- The e2e harness does not automate delete → Papelera → restore, A→B→C, or choosing a version in «Revisar versiones».
- From the earlier e2e run, to recheck on a fresh run: Lienzo mac «the QR exposes no payload»; Lienzo board hierarchy on the receiver; iPad→Android edit not delivered while showing «Al día»; Android `lifecycle event=background` after pairing.

## 2026-12-17 — Wave fixA integration (single proposer, e2e identity, delivery)

Carlos's binding decisions of 2026-12-17 still apply: sync must work end to end first, and code (SAS) pairing ships on Apple and Android without active-interception tests, with the residual risk accepted (REVIEW.md «Code pairing gate», RFC «Connection lifecycle» 3, WIRE.md «Pairing»).

Three fixA tracks were merged into `feat/sincronizacion-local-0.2.0` one at a time with `--no-ff`:

- `6992b1c` flow (`sync/fixA-flow`: `e86fd32`, `1bff8ab`, `5160d06`): one proposer after pairing (WIRE.md «Session engine» 3). The device that showed the QR proposes. In code pairing the higher pin, which the lower pin dials, proposes. The scanner (or the lower pin) shows «Esperando a que … elija qué sincronizar» and asks for a round every 5 s until the proposal arrives. A peer's proposal is read-only and approved as a whole, in both languages. «Rechazar» is `cancelSelection`, and the old Kotlin decline-and-propose-back path is gone. An unanswered decision no longer auto-declines after 100 s. The Swift scanner remembers the QR endpoint. Additive contract changes are recorded in sync/CONTRACTS.md: `SyncServiceState.awaitingProposal`, `decisionTimeout`/`awaitingRoundInterval`, `proposesAfterPairing`/`offeredRoots`, the fake scenarios and four SyncAccessibilityIDs.
- `c9f076d` e2e-apple (`sync/fixA-e2e-apple`: `3c7a9b3`, `d7679b7`, `589a7f2`): under `MOCHILA_SYNC_E2E=1` the Debug identity lives in the throwaway library (`sync-e2e-identity/`), not in the login keychain, so an ad-hoc rebuild no longer blocks on the keychain prompt. `make -C sync e2e-local-network [OPEN=1]` shows the Local Network decision of the Debug Mac apps. The harness reads the macOS capacity lines from the static text's value.
- `dae2061` e2e-delivery (`sync/fixA-e2e-delivery`: `a64f976`, `840f74c`, `efbbc7d`, `9c598aa`, `ede12d2`): the `sync session` diagnostics line names the protocol state of a session that did not end done (`state=…`). The harness checks that an Android side stays in the foreground while driven. The listener reopens on its previous port after background. Lienzo keeps the board hierarchy when a grant activates: the scope is persisted in an adapter-private `lienzo_sync_scope` table, Swift and Kotlin. The Apple e2e sides keep their key across the offline-conflict restart (`MOCHILA_SYNC_KEY_DIR`).

Conflict resolutions, kept in the merge commit `dae2061`:

- `SyncE2EHooks.swift` (Libreta and Lienzo): only the doc comment conflicted. Both hooks are kept. `MOCHILA_SYNC_KEY_DIR`, when set, overrides the library-local `sync-e2e-identity` directory.
- `sync/e2e/orchestrator.py` `pair()`: flow's one-proposer check runs first, then delivery's `foreground_check`.
- `SyncControllerTests.swift`: both new tests are kept (flow's waiting/approval tests and delivery's `testSessionLineNamesTheStateOfAFailedSession`).

Integration fix:

- `bd1faf0` the public-repo rule: the fake e2e device's QR endpoint and the diagnostics redaction tests (Swift and Kotlin lifecycle tests, orchestrator tests) now use an RFC 5737 address (192.0.2.20) instead of a private-range example. The pairing URI corpus (`sync/conformance/pairing/uris.json`) and the WIRE.md QR example keep their private-range example, because a QR endpoint must be a private address and an RFC 5737 address would be rejected as public. The Lienzo link-preview tests keep theirs, because they test private-address refusal.

Verification at `bd1faf0` on the macOS host (JVM 17 from the Android Studio JBR):

- sync: `make -C sync test`: Swift 246 tests, 0 failures. Kotlin `:core:test` 169 and `:net:test` 56, 0 failures. `make -C sync conformance make-check` passed. `make -C sync interop`: 32 passed, 0 failed (SAS pairing in both directions included). `sync/e2e` orchestrator unit tests: 49 passed.
- Libreta: `make -C libreta test` 281 tests (2 skipped), 0 failures. Android `:core:test` 98 (8 skipped, no CLI; up to date, core unchanged) and `:sync:test` 43 (7 skipped), 0 failures.
- Lienzo: `make -C lienzo test` 361 tests, 0 failures. Android `:core:test` 123 (2 skipped; up to date) and `:sync:test` 52 (6 skipped), 0 failures.
- Apps: `sync/e2e/build.sh <app> mac|ipad` built Libreta and Lienzo for macOS (build-for-testing) and the iOS Simulator. `:app:assembleDebug` and `:app:compileDebugAndroidTestKotlin` built both Android apps.
- Lecturas: `scripts/review-step.sh core` passed at `bd1faf0`.

Failed: none in this round.

Blocked:

- Same-network simulator and emulator runs (`make -C sync e2e`) were not attempted here. They need the GUI lock, the simulators and the e2e emulators. Libreta mac-ipad and mac-android also need Carlos to allow Local Network for the Debug Libreta app once (System Settings → Privacy & Security → Local Network; `make -C sync e2e-local-network OPEN=1`). The e2e-delivery track also reports host disk space as a blocker for the emulator pairs, which need about 6.5 GB free each.
- New Mac XCUITests `SyncUITests.test_waitForThePeerThenApproveItsProposalAsAWhole` (Libreta, Lienzo) were compiled, not run. They need the GUI lock.

Skipped:

- iPad UI and Android instrumentation runs (compiled only), `make -C libreta sync-interop`, `make -C lienzo sync-interop`, Lecturas `scripts/review-step.sh full` and `:android:testDebugUnitTest` of `sync/android`.

Still open (from the track notes in the merge commits):

- The waiting side's 5 s rounds have no time limit. The wait is not stored, so it ends when the proposal arrives, when the user picks «Elegir desde este dispositivo», or when the app restarts.
- There is no iPad UI test for the waiting/approval screens. The shared MochilaSyncUI screens are covered by the Mac XCUITests and the render-every-scenario test.
- iPad→Android «Al día» without delivery is not reproduced since `9c598aa`, and it is not proven on Carlos's devices. A receiver does not show an incoming plan rejected in the last round. A Lienzo board deferred for a missing asset is left out of `changes()`, which would need a SyncChangeFeed contract change.
- Rerun Libreta ipad-android to prove `ede12d2`, then Lienzo and Libreta android-android.
- Kotlin twins of the Swift-only restart-between-rounds and harness move-out tests.
- Libreta's `markScopeChange` writes dirty rows at generation+1 without bumping `sync_generation`. This was not investigated.
- Manual Debug builds of the Mac apps outside the harness still show the login-keychain prompt after each ad-hoc rebuild. Release and stable signing are unaffected.

## 2026-12-17 — Wave fix1 integration (engine, security, Libreta, Lienzo, harness)

Carlos's binding decisions of 2026-12-17 still apply: sync must work end to end first, and code (SAS) pairing ships on Apple and Android without active-interception tests, with the residual risk accepted (REVIEW.md «Code pairing gate», RFC «Connection lifecycle» 3, WIRE.md «Pairing»).

Five fix1 tracks were merged into `feat/sincronizacion-local-0.2.0` one at a time with `--no-ff`:

- `7b1eb83` engine (`sync/fix1-engine`: `1a2dccd`, `488c97c`, `01866e3`, `6b8ab61`, `296f3ff`, `6e27622`, `140fcaa`). Frames are written through an outbox, so two large libraries never block each other. A local edit is never taken as a side effect of another apply. A fast-forward that supersedes a review closes it and never resolves away the head. A newer incoming connection from the same peer replaces a stale one. Only the grant delta is estimated before approval. A paused device browses during a pairing window, so code pairing can dial. Control lists are paged by encoded size, and ROOTS titles are capped. The fixer was cut off before it reported, so its tests were rerun here (see Verification).
- `6a1faa4` security (`sync/fix1-security`: `e7fe067`, `4c68ed8`, `91eaf2a`, `ff855a9`, `f1544d8`, `1a050c8`, `cad368e`, `06828d3`):
  - A peer cannot relabel local content in its scope proposal.
  - Code pairing discloses names and installations only after both sides confirm.
  - A pairing connection closed before PAIR_HELLO does not count as a failure.
  - Listeners and dials stay on the local network.
  - The macOS identity falls back to the login keychain only when the entitlement is missing.
  - On Apple, a re-pair that replaces a key closes the old key's connections.
  - The URI corpus and the QR example use a private-range placeholder, `10.0.0.20`, instead of `192.168.x.x`.
  - The e2e harness redacts this Mac's device names in steps.log and summaries.
- `e814094` Libreta (`sync/fix1-libreta`: `9f74143`, `e6ccd17`, `f9264c4`, `1bebbf6`, `179f4b6`):
  - A received document is never revived inside a trashed folder.
  - Tied page sort keys are accepted, and a restored page that collides is re-keyed.
  - The Android subtree-deletion warning is resolved through the adapter's mapping.
  - A read-only perf budget is measured again before it fails.
  - The SPEC sync status is updated.
- `ea0c9ba` Lienzo (`sync/fix1-lienzo`: `a5e0a28`, `49363ce`, `264c12b`, `e02c8fe`, `e19d404`, `0a50528`, `6bfb01b`, `fa91b2a`):
  - A shared board that moves under an unselected parent sends a scope exit.
  - Selection roots are listed in their approved state.
  - Android pending changes are counted in boards, as on Apple.
  - The shared fixture covers link and video cards.
  - Board move parts are replayed in every order and interruption.
  - New Swift↔Kotlin round trips cover unsupported types, hidden parents and scope exits.
  - Scope exits are documented, and moves without groups are recorded as an exception.
  - The iPad sidebar's board-map inset stays opaque.
- `7bb29e7` harness (`sync/fix1-harness`: `47003f2`, `f89a135`, `28b510e`, `de07e4b`, `6db796c`, `bfae9e3`, `1e49f5b`, `12d49f8`, `6d32d3f`):
  - Every adb call is bounded.
  - The emulator starts without nohup.
  - Device logs are info-level and gzipped, with retention and a free-space preflight.
  - Apple driver fixes cover scrolling, read-only approval rows, and capacity and notice reads.
  - A blocked offer is cancelled and the selection reduced.
  - The WIRE.md QR example uses an mDNS name.
  - `swift test` runs under `sync/scripts/deadline.sh`, which ends its whole process group.
  - The DevToolsSecurity preflight is fixed.
  - The status docs are updated.

Conflict resolutions, kept in the merge commits:

- `ea0c9ba` `SessionEngine.swift` and `Session.kt`, at the apply's side-effect bookkeeping. Engine had renamed the map to `effects`, which is merged after commit, and excludes documents a local edit already changed (`edited`). Lienzo reads the change feed before the generation, because reading it can mark a re-entering board under a new generation. Both are kept: `implied` is read first, then `after`, and the loop records `implied` minus the plan's document and `edited` into `effects`. In Kotlin the scope check (`OutOfScope`) still runs before anything is recorded.
- `7bb29e7` WIRE.md QR example. Harness's `mac.local:5584` was kept, along with its note that decoders reject RFC 5737 hosts. Security's `10.0.0.20` remains in `sync/conformance/pairing/uris.json`, because the corpus needs an IPv4 local endpoint that decodes.
- `7bb29e7` `sync/e2e/orchestrator.py`, Lienzo move-out. Lienzo's DB check for the stored exit head (`has_scope_exit`) and harness's on-screen notice check (skipped on drivers that do not read notices) are both kept, with one screenshot call.

No integration fixes were needed after the merges.

Verification at `7bb29e7` on the macOS host (JVM 17 from the Android Studio JBR):

- sync: `make -C sync swift-test`: 265 tests, 0 failures in a serial run. `make -C sync kotlin-test`: `:core:test` 179 and `:net:test` 62, 0 failures. `make -C sync conformance`, `make-check` and `e2e-selftest` (61 tests) passed. `make -C sync interop`: 32 passed, 0 failed, including SAS pairing in both directions.
- Libreta: `make -C libreta test`: 284 tests (2 skipped), 0 failures. Android `:core:test` 98 (8 skipped) and `:sync:test` 47 (7 skipped), 0 failures.
- Lienzo: `make -C lienzo test`: 364 tests, 0 failures. Android `:core:test` 123 (2 skipped) and `:sync:test` 61 (9 skipped), 0 failures.
- Apps: `sync/e2e/build.sh <app> mac|ipad` built Libreta and Lienzo for macOS (build-for-testing) and for the iOS Simulator. `:app:assembleDebug` and `:app:compileDebugAndroidTestKotlin` built both Android apps (with `ANDROID_HOME` set).
- Lecturas: `scripts/review-step.sh core` passed at `7bb29e7`.

Failed:

- In the first sync `swift test`, run in parallel with the Libreta suite, `SyncControllerTests.testPairSelectSyncPauseAndForget` timed out («timed out waiting for manual round»). This is the same load flake recorded in wave fix-2. The test passed when rerun alone, all 26 controller tests passed together, and the full suite passed in a serial rerun.

Blocked:

- Same-network simulator and emulator runs (`make -C sync e2e`) were not attempted. They need the GUI lock, the simulators and the e2e emulators. Libreta mac-ipad and mac-android also need Carlos to allow Local Network for the Debug Libreta app once.

Skipped:

- iPad UI tests, Mac XCUITests and Android instrumentation runs (compiled only).
- `make -C libreta sync-interop` and `make -C lienzo sync-interop`. The CLI-backed Kotlin interop tests in `:sync:test` were skipped because no CLI property was set.
- Lecturas `scripts/review-step.sh full`.
- `:android:testDebugUnitTest` of `sync/android`.

Still open:

- Code comparison between two physical devices, and the whole pair → approve → sync both ways → edits return flow on Carlos's Android, iPad and Mac, is his manual check.
- Rerun the e2e pairs to prove the engine outbox and the Lienzo scope-exit changes on simulators and emulators.

## 2026-12-17 — Findings register

Added the [findings register](FINDINGS.md). It consolidates about 350 raw reports from the milestone reviews, the review and test rounds, the simulator harness, the acceptance critic and Carlos's device reports into 207 findings. Each finding has its severity, the round that found it and its resolution, with commits and regression tests. At `a68d699`: 122 resolved, 3 accepted, 1 rejected, 73 open and 8 blocked. The verification round on `7bb29e7` was still running, so its findings are open unless a commit resolves them. Documentation only: no code, schema or behavior changed, and no suites were run.

## 2026-12-17 — Wave fix-1 (findings register) integration

Four track branches, each started from the findings register (`c318a7d`), were merged with `--no-ff`, in this order. None had conflicts, and no integration fixes were needed.

- `1d88217` engine (`sync/fix1-engine`: `b10d940`, `311690a`, `78d504b`, `c34539f`, `a5e182c`, `0c335ce`, `3948630`, `bab9b0e`, `1932e25`):
  - Pending transfers are looked up and dropped by peer, hash and plan with indexed SQL. `SyncStore` gains `pendingTransfers(peer:hash:)` and `removePendingTransfers(peer:plan:hashes:)`, with default implementations.
  - A failed manual round while paused no longer uses up the manual encounter.
  - The `saveReceipt` comment says that a conflict is replaced (F-041).
  - A scope change seen at a WANT sends SCOPE(revoke) and then CANCEL (F-031). After a narrowing while another epoch stays active, no SCOPE(revoke) is sent, as WIRE «Session engine» 6 requires. Only the missing CANCEL was fixed.
  - Whatever an adapter wrote before declining an apply is rolled back (F-033). `SyncFakeAdapter` gains `declineAfterWriting`.
  - A review keeps the remote ancestry it fetched (F-032). `SyncReviewLedger.storeRemoteInput` gains a trailing `history` parameter.
  - The ancestry walk of new documents is bounded per round (F-034), with `newAncestryFactor = 4`.
  - A replacing connection's round starts only after the replaced one ends (F-030).
  - The Kotlin code-pairing test waits up to 20 s for the codes, like its Swift twin (F-199). The root cause of the flake was not reproduced.
- `a5149ed` Lienzo (`sync/fix1-lienzo`: `98cf3d5`, `e06dbb7`, `4271530`, `41a20ab`, `b6d8ba0`, `b9675ab`, `c74df70`, `6f4d819`):
  - When a peer sends a redacted null parent, the owner keeps its board placement.
  - Synced batches (`sync:` actors) stay out of the agent presence pill.
  - Android has «Ampliar selección» on out-of-selection board and ref cards.
  - The «Neither» row of the board-move permutations is covered.
  - New bug and fix: after an interrupted move, the receiver no longer echoes its transient detachment. Both Lienzo adapters absorb the scope change (`absorbScopeChange`).
  - REVIEW.md has the new board-move evidence. The exception still needs Carlos's sign-off.
- `32da870` UI (`sync/fix1-ui`: `a9d5d3c`, `eefc58b`, `b67bd7d`, `6a0f305`, `a479d20`, `3368cbc`, `eb9840a`, `e84367e`, `ee81737`, `aabe6cc`):
  - A document rejected in a plan (UNSUPPORTED_TYPE, NO_SPACE) is named on both sides, instead of the device being reported up to date.
  - Android uses Apple's words for the status detail, the sidebar, pairing, consent and selection.
  - The space deficit names the device, and approval asks the proposer.
  - Each «Revisar versiones» on Apple starts at «Conservar ambas».
  - Android returns to pairing after «Olvidar dispositivo».
  - The status-row actions on macOS are tinted.
  - The verification code, the Papelera and the device rows have accessibility labels.
  - When a paired device is not found, the app says that pending changes are kept.
  - Libreta's pair filter title is «Mis dispositivos».
- `aeaeaa3` harness (`sync/fix1-harness`: `eb4781c`, `9c159c7`, `e5cc780`, `4bc051e`, `98e3b0e`):
  - When a driver times out, only the affected platform is blocked.
  - `simctl` boot is bounded.
  - The Android syncNow step tolerates the automatic round that runs on resume.
  - Lienzo's delete → Papelera → restore is driven.
  - The docs say that `make interop` checks transport, pinning, pairing and codecs, not the session engine.

Verification at `aeaeaa3` on the macOS host (JVM 17 from the Android Studio JBR). Each language ran its suites serially, and the two languages ran in parallel:

- sync: `make -C sync swift-test`: 272 tests, 0 failures. `make -C sync kotlin-test`: `:core:test` 186 and `:net:test` 63, 0 failures. `make -C sync conformance`, `make-check` and `e2e-selftest` (66 tests) passed. `make -C sync interop`: 32 passed, 0 failed.
- Libreta: `make -C libreta test`: 284 tests (2 skipped), 0 failures. Android `:core:test` 98 (8 skipped) and `:sync:test` 47 (7 skipped), 0 failures.
- Lienzo: `make -C lienzo test`: 367 tests, 0 failures. Android `:core:test` 124 (2 skipped) and `:sync:test` 64 (10 skipped), 0 failures.
- Apps: `sync/e2e/build.sh <app> mac|ipad` built Libreta and Lienzo for macOS (build-for-testing) and for the iOS Simulator. `:app:assembleDebug` and `:app:compileDebugAndroidTestKotlin` built both Android apps.
- Lecturas: `scripts/review-step.sh core` passed.

Failed: none.

Blocked:

- Same-network simulator and emulator runs (`make -C sync e2e`) were not run. Libreta mac-ipad and mac-android also need Carlos to allow Local Network for the Debug Libreta app once (`make -C sync e2e-local-network OPEN=1`).
- The Lienzo sign-off items in REVIEW.md (cross-peer logical IDs, board moves without move groups) wait on Carlos.

Skipped:

- Android instrumentation runs (including Lienzo's `SyncTest.outOfSelectionCardsExtendTheSelection`), iPad UI tests and Mac XCUITests. These were compiled only.
- `make -C libreta sync-interop` and `make -C lienzo sync-interop`. The CLI-backed Kotlin interop tests in `:sync:test` were skipped because no CLI property was set.
- Lecturas `scripts/review-step.sh full`, and `:android:testDebugUnitTest` of `sync/android`.

Still open:

- F-156, «Hora desconocida» in «Revisar versiones». It needs per-side edit times in `SyncReviewPreview`, filled by the adapters.
- After an interrupted Lienzo move, the receiver may take the child's own revision one round later.
- The three-device chain, choosing a version in «Revisar versiones», and Libreta delete → Papelera → restore are not yet driven by the harness.
- The layer (b) peers still run `FakeExchange`, not the session engine.
- A Swift controller-test flake, `testOnlyTheQRSideProposesAndTheScannerApprovesTheExactSelection`, was seen once under parallel load and was not investigated.
- FINDINGS.md was not updated, so the rows these merges resolve still read Open.
- Carlos's manual check on his Android, iPad and Mac: pair, approve, sync both ways and see edits return.

## 2026-12-17 — Wave fix-2 (findings round 2) integration

Five track branches were merged with `--no-ff`, in this order.

- `dad5717` engine (`sync/fix2-engine`: `8f5cb63`, `ad7d1a6`, `d11ca20`, `b4e7dbe`, `afb77a3`, `7257ac6`, `5aba49b`, `bdd033a`). No conflicts.
  - A PLAN for a document the receiver holds outside its scope gets ERROR(INVALID_OBJECT, plan) instead of closing the session with UNAUTHORIZED (WIRE.md).
  - A delete or exit of a document never held is COMMITTED as a head and calls no adapter (F-014).
  - A peer with no active grant has its staged objects and pending transfers dropped. A replaced peer key drops its non-final receipts, and `deletePeer` drops that pin's conflict and rejected receipts.
  - A review-mode plan is checked against the receiver's own relation.
  - The controllers enforce the 30-day trash retention (`maintainTrash()`).
  - The narrowing rule moved to `SyncScopeCoverage` and is shared with the controllers (F-148).
  - Libreta scope exits (`bdd033a`); see the conflict note below.
- `baca241` Libreta (`sync/fix2-libreta`: `9929324`, `0ddbfb5`, `73752be`, `00c1e4b`, `942495a`, `fda4bf2`, `a00daad`, `0fdb95a`).
  - When the host sets no scope, the adapter falls back to `grantScope()`, so the apps export `folderId` and `parentId` again.
  - Scope exits are sent and applied as a detach. Received placements outside the sender's pair scope are ignored. Concurrent cycle moves converge (F-095).
  - A «Conservar ambas» copy is placed beside the original.
  - Android asks for the camera permission before «Tomar foto».
  - Staged assets are kept until commit.
  - The synchronized-folder deletion wording is the same everywhere.
  - Swift↔Kotlin hidden-parent and interrupted-move round trips were added (F-193).
  - **Conflict resolved:** the engine and Libreta tracks both added `libreta_sync_exits`, exit export, detach-on-exit and `absorbScopeChange` to `LibretaSyncAdapter`/`LibretaSyncApply` (Swift and Kotlin). The merge kept the Libreta track's version of these four files. It is a superset: it works with `currentScope()`, so it covers apps that set no scope (the engine track's version fired only when `scope` was set). It also keeps an exited folder's contents and scopes received placements. Both test sets pass on it: the engine's `LibretaSyncScopeExitTests` / `LibretaSyncScopeExitTest` (three-device probe) and the Libreta placement tests. The two WIRE.md «Scope exit» bullets were folded into one.
- `c5ef5f2` Lienzo (`sync/fix2-lienzo`: `5475518`, `16c32bc`, `fae6d21`). No conflicts.
  - Received board cards and records stay inside the sending peer's scope (`lienzo_sync_detached`, `pairScope`).
  - A board with sub-boards stays listed on the device page (`SyncRoot.containerDocument` / `listsAsDocument`).
- `bdd6714` UI (`sync/fix2-ui`: `7362903`, `8eb9b69`, `13353a1`, `39745c7`, `258aa37`, `8b5e2e8`, `8756594`).
  - The Android selection is a tree, and ticks propagate as on Apple.
  - The «Guardar sin sincronizar» notice is shown.
  - Android and Apple use the same words and figures.
  - Denied Local Network access is explained on Apple.
  - «Revisar versiones» shows both edit times.
  - A document in review is not called «Cambios pendientes».
  - **Conflict resolved:** in the Kotlin `SyncController` document lines, the Lienzo track's `listsAsDocument` filter was kept together with the UI track's `inReview`. The Swift twin merged cleanly.
- `01994c8` harness (`sync/fix2-harness`: `4f1a167`, `0ffd6bf`, `189d6ff`, `fd13722`, `c139477`, `d7b9035`, `2d59798`, `31467a2`, `b2cfc59`, `079ad53`, `2b33faf`). No conflicts.
  - Android e2e extras are honored only under the instrumentation property.
  - The offline-conflict review is resolved, and convergence is checked.
  - New `libreta mv|rm|restore` commands.
  - The harness checks Libreta folder placement, moves and the Papelera.
  - The Mac side is named «Mac de prueba».
  - New `e2e-low-space` preset.
  - Android restarts are driven from the orchestrator.
  - Opt-in A↔B↔C chain.
  - FINDINGS.md was refreshed.

Integration fixes: none beyond the two conflict resolutions in the merge commits.

Verification at `01994c8` on the macOS host (JVM 17 from the Android Studio JBR):

- sync: `swift test` 284 tests, 0 failures. Gradle `:core:test` 196 and `:net:test` 67, 0 failures. `make -C sync conformance make-check` passed. `make -C sync interop`: 32 passed, 0 failed.
- Libreta: `swift test` 295 tests (2 skipped), 0 failures. Android `:core:test` 98 (8 skipped) and `:sync:test` 50, 0 failures.
- Lienzo: `swift test` 370 tests, 0 failures. Android `:core:test` 124 (2 skipped) and `:sync:test` 67 (10 skipped), 0 failures.
- Apps: `sync/e2e/build.sh <app> mac|ipad` built Libreta and Lienzo for macOS (Debug UI build) and for the iOS Simulator (build-for-testing). `:app:assembleDebug` and `:app:compileDebugAndroidTestKotlin` built both Android apps.
- Lecturas: `scripts/review-step.sh core` passed.

Failed: none in this run.

Blocked:

- The Libreta mac-* e2e pairs and the chain's Mac leg are blocked until Carlos allows Local Network for the Debug Libreta app (`make -C sync e2e-local-network OPEN=1`).
- Sign-off items wait on Carlos: Lienzo board moves without move groups, cross-peer logical IDs, and F-095 converging instead of opening a review.

Skipped:

- `make -C sync e2e` (simulators and emulator) was not run at this head, and neither was `e2e-low-space`. The harness track reports that Libreta's nested-folder scenario fails on ipad-ipad in both directions (A stays «Cambios pendientes», B shows «La sincronización se interrumpió» with only the top folder). This is a product bug that is not in FINDINGS.md yet. The track ran it before the Libreta `grantScope()` and scope-exit fixes were merged, so it must be rerun at this head.
- Not run:
  - Android instrumentation tests;
  - the macOS XCUITest and iPad UI suites (the harness track reports 2/16 Libreta and 2/11 Lienzo `SyncUITests` failures at its head: the empty-selection notice and the scope-exit detached text);
  - `make -C libreta sync-interop` and `make -C lienzo sync-interop`;
  - Lecturas `scripts/review-step.sh full`;
  - the 200 MB `sync-perf` run.

Still open (from the track reports):

- Libreta relink: moving a detached document back into the selection fast-forwards over edits the receiver made while it was detached. These edits are not offered as a review yet.
- Multi-peer scope exit: a document that leaves the A-B scope but stays in the A-C scope sends no exit to B.
- Narrowing «Guardar» has no confirmation dialog.
- Android shows «Este dispositivo» where Apple shows the device name.
- The remote card in Lienzo «Revisar versiones» has no edit time.
- Libreta previews have no content excerpt.
- The interrupted-move interop runs Kotlin → Swift only.
- Carlos's manual check on Android, iPad and Mac: pair, approve, sync both ways and see edits return.

## 2026-12-18 — Wave fix-3 integration

Merged into `feat/sincronizacion-local-0.2.0` with `--no-ff`, in this order:

- `sync/fix3-engine` (e77437e): cancelled rounds end as cancelled and are not retried. Android resolves NSD services one at a time. Other fixes cover review input after CONFLICT, serialized review resolution and trash restore, bounded PAIR_* steps, a changed-key report only on a real pin failure, one-way scope exits, incremental plan fitting, and narrowing agreement and revocation.
- `sync/fix3-libreta` (bc8318d): a received root with a different kind is refused, ROOTS sizing no longer decodes every element, Papelera lists each deletion once, review cards show element counts and an excerpt, and a relink no longer fast-forwards over edits made to a detached notebook. The SPEC sync status is updated.
- `sync/fix3-ui` (a76ef9b, merge a1b6a13): «Qué sincronizar» drafts stay live, and a concurrent new-root mapping is taken. Wording changes: «Aprobado · se aplica al próximo encuentro» and «Revisar versiones con …». «Aplicar decisión» is confirmed only once the review is resolved. The pairing screens are aligned, and Android navigation is cleaned up.
- `sync/fix3-harness` (181ada8, merge 57f1f1e; this track was stopped before it reported, and its commits were kept because they build and pass): sync consent is re-read when the e2e library is bound late, Android drafts are cancelled and polled, `scripts/gradle-lock.sh` serializes Gradle runs, the interrupted-move interop runs in both directions, and the device guide has the Libreta move-out steps. There was one conflict, in MANUAL-DEVICE-TESTS.md. The libreta side was kept because the relink gap it described is fixed in fix3-libreta.

The PRD now has a «Release 0.2.0 — core sync scope» section (C1–C8, agreed 2026-12-18). Everything else is backlog in FINDINGS.md.

Verification at the merge head:

- `swift test` passed in sync (302 tests) and lienzo (371 tests).
- `swift test` in libreta ran 299 tests with 1 failure. `InkPerformanceTests.test_preciseEraserScrubScalesWithThePathNearEachStroke` failed its timing assertion (549 ms against a 400 ms limit) while four builds ran in parallel. It passed when rerun alone.
- Gradle passed:
  - sync/android `:core:test :net:test :android:testDebugUnitTest`;
  - libreta and lienzo `:core:test :sync:test :app:testDebugUnitTest :app:assembleDebug`.
- Xcode Debug builds succeeded for Libreta, Lienzo (macOS), LibretaPad and LienzoPad (iOS Simulator).
- Lecturas `scripts/review-step.sh core` passed.

Failed: none, apart from the load-sensitive performance test above.

Blocked: the Libreta mac-* e2e pairs still need Carlos to allow Local Network for the Debug Libreta app.

Skipped:

- `make -C sync e2e` and `interop`;
- `make -C libreta|lienzo sync-interop`;
- Android instrumentation, the macOS and iPad UI suites, and Lecturas `full`.

Carlos's manual check of C1–C8 on real Android, iPad and Mac is still pending.
