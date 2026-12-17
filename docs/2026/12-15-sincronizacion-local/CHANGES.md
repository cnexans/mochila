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
