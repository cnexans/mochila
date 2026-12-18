# MochilaSync · Frozen interfaces and wave-1 tracks

Frozen 2026-12-16 so that eight tracks can work in parallel. The design lives in
[docs/2026/12-15-sincronizacion-local](../docs/2026/12-15-sincronizacion-local) (PRD, RFC, WIRE). This file says where
each interface lives, who implements it and how fixtures are named.

## Rules

- The signatures in the files listed under «Interfaces» are frozen. A track that needs a change edits both languages
  in one commit, adds a line to «Change log» below and tells the tracks that consume it. Adding a new type or a
  defaulted parameter is fine; renaming or removing is not.
- Each track writes only the files and directories it owns (table below). Shared build files (`Package.swift`,
  `android/settings.gradle.kts`, `android/gradle/libs.versions.toml`, `Makefile`, app `Package.swift` and Gradle
  settings) take additive lines only: append a target, module, catalog entry or make target; never reorder or rewrite
  other entries.
- Swift and Kotlin stay twins: same names (Kotlin uses `Id`/`Uuid`/`Sha256`/`Qr`/`Sas` capitalization and
  UPPER_SNAKE enum constants), same behavior, same corpus. Known representation differences: Swift `Date` versus Kotlin
  epoch milliseconds (`…Millis`); Swift `Int` versus Kotlin `Long` for counts and bytes; Swift `SyncActivity` option
  set versus Kotlin `Set<SyncActivity>`; Swift `async` versus Kotlin `suspend`; Swift `@Observable` `SyncService.state`
  versus Kotlin `StateFlow<SyncServiceState>`; `SyncSessionSummary.End.transport` carries a `SyncTransportError` in
  Swift and a redacted reason string in Kotlin.
- Compile-only stubs throw `SyncNotImplemented("<name> (<track>)")` (Kotlin: the exception of the same name) or, for
  `SyncSession`, return a PROTOCOL error. The owning track replaces the body and keeps the signature.
- AGENTS.md applies: one local commit per logical step with its tests, never regenerate expected outputs to hide a
  regression, report failed, blocked and skipped checks separately, never touch emulator-5554.

## Module map

| Part | Swift | Kotlin | Links network code |
| --- | --- | --- | --- |
| Codecs, contracts, store, session, lifecycle, fakes | `MochilaSyncCore` (Foundation, CryptoKit, sqlite3, Observation) | `:core` `dev.mochila:sync-core` (androidx.sqlite, kotlinx-coroutines-core) | No |
| TLS 1.3, DER X.509, pinning, transport, pairing | `MochilaSyncNet` (Network.framework) | `:net` `dev.mochila:sync-net` (JSSE) | Yes |
| NSD, AndroidKeyStore, StatFs, ProcessLifecycleOwner | (in the Apple apps) | `:android` `dev.mochila:sync-android` (added by T4 with AGP) | Yes |
| Fake-adapter interop peer | `mochila-sync-peer` | `:peer` | Yes |
| Libreta adapter | `LibretaSync` (LibretaCore + MochilaSyncCore) | `libreta/android/sync` `dev.libreta:sync` | No |
| Lienzo adapter | `LienzoSync` (LienzoCore + MochilaSyncCore) | `lienzo/android/sync` | No |
| App wiring and UI | `App/Shared/Sync` in Libreta, LibretaPad, Lienzo, LienzoPad | `sync` package in each Android `:app` | Yes |

Lecturas depends only on `LibretaCore` / `dev.libreta:core` and never links any row marked «Yes» or the adapters.

## Interfaces

Swift files are in `Sources/MochilaSyncCore/Contracts/`; Kotlin files are in
`android/core/src/main/kotlin/dev/mochila/sync/` (package `dev.mochila.sync`).

| Interface | Swift | Kotlin | Implemented by |
| --- | --- | --- | --- |
| Shared values: peers, grants, revisions, receipts, pending transfers, reviews, trash markers | `SyncModel.swift` | `SyncModel.kt` | — |
| `SyncTrustStore`, `SyncStore` (grants and epochs, peers and pins, heads, receipts, mappings, pending transfers, reviews, trash markers, consent and pause) | `SyncStore.swift` | `SyncStore.kt` | T1 |
| `SyncTransport`, `SyncConnector`, `SyncEndpoint`, `SyncRole`, `SyncMemoryTransport` (working in-memory pair) | `SyncTransport.swift` | `SyncTransport.kt` | T4 (memory pair done) |
| `SyncLocalIdentity`, `SyncIdentityProvider` | `SyncIdentity.swift` | `SyncIdentity.kt` | T3 (file/test), T7/T8 (Keychain, AndroidKeyStore) |
| `SyncPairingPayload`, `SyncPairingURI` (stub), `SyncPairingMethod`, `SyncSASCode`, `SyncPairingDelegate`, `SyncPairing` | `SyncIdentity.swift` | `SyncIdentity.kt` | T3 |
| `SyncDiscovery`, `SyncDiscoveredService`, `SyncDiscoveryEvent` | `SyncLifecycle.swift` | `SyncLifecycle.kt` | T4 |
| `SyncLifecycleState`, `SyncLifecyclePolicy` (done), `SyncLifecycleEvent`, `SyncLifecycleController` | `SyncLifecycle.swift` | `SyncLifecycle.kt` | T2 (controller) |
| `SyncApplyCost`, `SyncPlanCost`, `SyncCapacityEstimate` (rounding done), `SyncFreeSpaceProvider`, `SyncCapacityEstimator` | `SyncCapacity.swift` | `SyncCapacity.kt` | T1 (estimator), T4/T7/T8 (free space) |
| `SyncAdapter`, `SyncRoot`, `SyncChangeFeed`, `SyncVisibility`, `SyncExportedRevision`, `SyncStaging`, `SyncStagedRevision`, `SyncApplyOutcome`, `SyncAdapterError` | `SyncAdapter.swift` | `SyncAdapter.kt` | T5, T6 (adapters), T2 (staging) |
| `SyncSessionEngine`, `SyncSession` (stub), `SyncSessionContext`, `SyncSessionConfiguration`, `SyncSessionHooks`, `SyncSessionEvent`, `SyncScopeProposal`, `SyncSessionSummary` | `SyncSession.swift` | `SyncSession.kt` | T2 |
| `SyncService`, `SyncServiceState`, `SyncServiceAction`, `SyncUserError` (Spanish reasons), devices, pairing, proposals, reviews, trash | `SyncService.swift` | `SyncService.kt` | T7/T8 (SyncController), wave 2 wiring |
| `FakeSyncService`, `SyncFakeScenario` | `FakeSyncService.swift` | `FakeSyncService.kt` | done; UI tracks may add scenarios |
| Reconciliation: `SyncReconciler`, `SyncReconcileAction`, `SyncSubtreeCheck`, `SyncReceiptCheck`, `SyncDerivedID`, `SyncReviewLedger`, `SyncTrashLedger` (T2 calls them per document; built on `SyncStore` and `SyncAdapter` only) | `Reconcile/*.swift` | `Reconcile.kt`, `ReviewLedger.kt`, `TrashLedger.kt` | wave-1 reconcile track (done) |
| Network stubs `SyncNWConnector`, `SyncBonjourDiscovery`, `SyncCertificate` | `Sources/MochilaSyncNet/SyncNet.swift` | `android/net/.../net/SyncNet.kt` (`SyncTlsConnector`, `SyncCertificate`) | T3, T4 |

`ContractTests.swift` and `ContractTest.kt` pin the behavior that ships with the contracts (lifecycle policy, MB
rounding, SAS parsing, memory transport, Spanish defaults and the fake scenarios, including the PRD 60/50/70 MB case).

## Wave-1 tracks

| Track | Scope | Owns |
| --- | --- | --- |
| T1 Store | `SyncStore` over `SyncSQL` (`mochila_sync_*` tables created by `enable()`), default `SyncCapacityEstimator`, redacting diagnostics logger | `Sources/MochilaSyncCore/Store/`, Kotlin `SqlSyncStore*.kt`, `SyncCapacityEstimator*.kt`, `SyncDiagnostics*.kt`; `conformance/schema-sync.sql`, `conformance/schema-sync.golden.txt`, `conformance/capacity/`; tests `Store*Tests`, `Capacity*Tests`, `Diagnostics*Tests` |
| T2 Session | Session state machine, negotiation (INCOMPATIBLE), scope epochs, compare/history, plans, capacity exchange, WANT/DATA/END, apply/review/delete flows, file staging, lifecycle controller and round scheduling | `Sources/MochilaSyncCore/Session/`, the `SyncSession` class body, Kotlin `Session*.kt`, `SyncFileStaging*.kt`, `SyncRound*.kt`; `conformance/sessions/`; tests `Session*Tests` |
| T3 Identity and pairing | DER self-signed X.509 for P-256, SPKI pin, QR URI, PAIR_* messages, SAS commit-reveal bound to both pins and the transcript, file identity provider | `Sources/MochilaSyncNet/Identity/`, `Sources/MochilaSyncNet/Pairing/`, `SyncPairingURI` body, Kotlin `android/net/.../net/{identity,pairing}/`; `conformance/certs/`, `conformance/pairing/`, `conformance/sas/`; WIRE.md «Pairing» |
| T4 Transport, discovery and peers | NWConnection/NWListener TLS 1.3 transport, Bonjour, JSSE transport, `:android` (NSD, AndroidKeyStore, StatFs, lifecycle), both peers, `make interop` | `Sources/MochilaSyncNet/Transport/`, `Sources/MochilaSyncNet/Discovery/`, `Sources/mochila-sync-peer/`, `android/net/.../net/transport/`, `android/android/`, `android/peer/`; Makefile `interop` |
| T5 Libreta adapter | v3 migration (Swift `Schema.swift`, Kotlin `Schema.kt`), `LibretaSync`, `dev.libreta:sync`, `libreta sync serve|connect`, `make sync-interop` | `libreta/Sources/LibretaSync/`, `libreta/android/sync/`, libreta schema v3 lines, `libreta/mk/sync.mk`, `libreta/conformance/sync-structural-types.txt`, `libreta/conformance/sync/` |
| T6 Lienzo adapter | Schema v2, dirty log in `Writer.finish`/`setStatus`, `applySynced`, recoverable trash, `LienzoSync`, `lienzo/android/sync`, `lienzo sync …` | `lienzo/Sources/LienzoSync/`, `lienzo/android/sync/`, lienzo schema v2 lines, `lienzo/mk/sync.mk`, `lienzo/conformance/sync-structural-types.txt`, `lienzo/conformance/sync/` |
| T7 Libreta apps | «Mis dispositivos», pairing, selection with capacity, reviews, trash, pause; Info.plist keys and Android permissions; built against `FakeSyncService` | `libreta/App/Shared/Sync/` (Libreta, LibretaPad targets only), the Android `:app` `sync` package, their UI tests |
| T8 Lienzo apps | Same for Lienzo and LienzoPad | `lienzo/App/Shared/Sync/`, the Android `:app` `sync` package, their UI tests |

Wave 2 (after these land): the real `SyncController` behind `SyncService` in each app, `sync/e2e` and
`make -C sync e2e`, multi-hop and conflict acceptance runs.

Dependencies between tracks go through the frozen interfaces only. Until a dependency lands, a track tests against
`SyncMemoryTransport`, `FakeSyncService` or a test-local fake (for example an in-memory `SyncStore` in the session
tests); it never imports another track's unfinished code.

## Fixture and test naming

- Engine corpus: `conformance/<area>/`, lowercase kebab-case file names, one `expected.json` (or `cases.json`,
  `vectors.json`, `scenarios.json`) per area that names every input and its outcome. New areas: `sessions/`,
  `certs/`, `pairing/`, `sas/`, `capacity/`, plus `schema-sync.sql` and its golden `schema-sync.golden.txt`.
- Session transcripts: `conformance/sessions/<nn>-<slug>.json`, `nn` two digits in reading order, with the sides
  `initiator` and `responder`, each a list of frames sent and expected; each engine must reproduce either side.
- Deterministic IDs in fixtures: labels hashed as in `graph/` (`rev:` + label for revisions, `manifest:` + label for
  digests), `doc:`, `plan:`, `epoch:` and `peer:` the same way. `FakeSyncService` uses `00000000-0000-4000-8000-%012d`
  UUIDs and two-digit repeated pins.
- App fixtures: `<app>/conformance/sync/<area>/`, element allowlist `<app>/conformance/sync-types.txt`, structural
  allowlist `<app>/conformance/sync-structural-types.txt`.
- Swift suites are `<Area>Tests` (classes `<Area>Tests`), Kotlin `<Area>Test`. Every corpus-driven Swift suite is added
  to the `conformance-swift` filter in the Makefile and every required corpus file to `make-check`.
- Generators are throwaway scripts in the scratchpad; the committed fixtures are the source of truth.

## Change log

- 2026-12-17 (fix1 harness): `make interop` (layer b) is documented as transport, pinning, pairing and codec interop
  only. The peers' fake exchange is not `SyncSession` and does not answer malformed input with `ERROR(PROTOCOL)`.
  Engine-over-TLS interop across languages is the app `sync-interop` suites (layer c). See README «What each interop
  layer proves».
- 2026-12-16: interfaces frozen; `MochilaSyncNet`, `mochila-sync-peer`, `:net` and `:peer` skeletons added;
  kotlinx-coroutines-core 1.9.0 (same as the app cores) is an `api` dependency of `:core`.
- 2026-12-16 (T1 Store): `SyncStore` gains `grants(peer:)`, `generationCursor()`, `setGenerationCursor(_:)` and
  `saveHistory(doc:records:)`, all with defaults, so the engine can read every epoch of a peer, resume the change feed
  and keep HISTORY learned during a round. The schema is `conformance/schema-sync.sql`, pinned by
  `schema-sync.golden.txt`.
- 2026-12-16 (T2 Session): `SyncSessionConfiguration` gains a defaulted `localPin` (needed to break ties between
  concurrent proposals). The `SyncSession` stub became the engine (Swift `Session/SessionEngine.swift`, Kotlin
  `Session.kt`); its initializer gains defaulted `clock` and `ids`. The session rules are recorded in WIRE.md
  «Session engine».
- 2026-12-16 (transport track): `SyncPairingPayload` gains defaulted `alternateEndpoints` and `expires` (Kotlin
  `expiresMillis`) for the QR `ep` list and `exp`; `SyncPairingURI`/`SyncPairingUri` are implemented. Additive only.
- 2026-12-16 (lifecycle track, reconciled at the wave-1 merge): new public types `SyncLifecycleEngine`, `SyncRoundRunner`,
  `SyncRoundTrigger`, `SyncLifecycleSettings` (store and memory variants), `SyncLifecycleConfiguration`, `SyncRandom`,
  `SyncSeededRandom`, `SyncBackoff`, `SyncDiagnostics`, `SyncMemoryDiscovery`, the capacity types and the `:android`
  module. The lifecycle's monotonic scheduler was renamed `SyncScheduler` / `SyncManualScheduler` /
  `SyncDispatchScheduler` (Kotlin `SyncSystemScheduler`) so it does not collide with the session's `SyncClock`.
  `SyncDefaultCapacityEstimator` is the capacity track's (5 MB reserve); the engine's duplicate was removed.
- 2026-12-16 (apple-ui, M16/M22): additive. `SyncServiceState.outOfSelection` (doc → offering peer, default empty)
  for «Fuera de la selección»; `SyncServiceAction.editSelection(peer:)` («Editar», «Ampliar selección») and
  `.cancelSync(peer:)` («Cancelar» while «Sincronizando…»); fake scenario `outOfSelection` / `OUT_OF_SELECTION`.
  Consumers that switch exhaustively over `SyncServiceAction` must add the two cases.
- 2026-12-16 (apple-wiring, M15/M22): additive, new files only. `MochilaSyncNet/Controller/` adds `SyncController`
  (the real `@Observable` `SyncService` the Apple apps install: consent, lifecycle, QR pairing, bilateral selection,
  rounds through `SyncLifecycleEngine` and `SyncSession`), `SyncControllerDependencies`, `SyncKeychainKeyStorage`
  (+ `SyncKeychainError`) and `SyncLocalAddress`. Code (SAS) pairing stays off in the controller until the REVIEW.md
  protocol review; QR covers every pair. Reviews and «Papelera» actions are no-ops until M28/M30 fill them in.
- 2026-12-16 (review-storage, M26): additive. `SyncAdapter.relink(doc:to:)` (Kotlin `relink(doc, remote)`), defaulted
  to throw `SyncNotImplemented`, gives a local document the remote logical ID after a confirmed duplicate link. New
  types in `Reconcile/Duplicates.swift` / `Duplicates.kt`: `SyncDuplicateCandidate`, `SyncDuplicates` (`suspected`,
  `normalizedTitle`, `link`, `linkedRemote`, mapping `sync.link`) and `SyncMoveGroupCheck` (a stale move group opens
  reviews and applies nothing).
- 2026-12-16 (review-ui, M29/M30): additive. `SyncReviewItem` gains defaulted `localEditedAt`/`remoteEditedAt`
  (Kotlin `…Millis`) for the previews; `SyncUserError` gains defaulted `document` and `pendingType` («Pendiente ·
  imagen v2»); new `SyncDetachedItem` and `SyncServiceState.detached` (scope exits, dismissed with
  `dismissError(id:)`) and `SyncServiceState.synced` (wire IDs inside an approved selection, for the subtree
  explanation before deleting); fake scenario `scopeExit` / `SCOPE_EXIT`; `upToDate` fills `synced` with items 10–13.
- 2026-12-17 (fix «flow», single proposer): additive. `SyncServiceState.awaitingProposal` (Kotlin
  `awaitingProposal: Set<Sha256Hex>`, default empty) lists the peers this device waits for after pairing: the pairing
  responder proposes and the initiator waits (WIRE.md «Session engine» 3). `SyncControllerDependencies.decisionTimeout` /
  `awaitingRoundInterval` and Kotlin `Environment.awaitingRoundMillis` are defaulted. A peer's proposal is read-only in
  both controllers: `toggleSelection` changes only this device's drafts. «Rechazar» is `cancelSelection`.
