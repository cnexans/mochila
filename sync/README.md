# MochilaSync

Shared engine for serverless personal-device sync between instances of the same app (Libreta ↔ Libreta,
Lienzo ↔ Lienzo) over a LAN or hotspot. The design lives in
[docs/2026/12-15-sincronizacion-local](../docs/2026/12-15-sincronizacion-local): the [RFC](../docs/2026/12-15-sincronizacion-local/RFC.md)
describes the architecture and the [wire contract](../docs/2026/12-15-sincronizacion-local/WIRE.md) the exact bytes.

The engine is written twice, once per platform, and both copies must behave identically:

| Part | Swift (Package.swift) | Kotlin (android/) |
| --- | --- | --- |
| Codecs, messages and engine state, no sockets | `MochilaSyncCore` | `:core` (`dev.mochila:sync-core`) |
| TLS transport, discovery, identity and pairing | `MochilaSyncNet` | `:net` (`dev.mochila:sync-net`) |
| Fake-adapter interop peer | `mochila-sync-peer` | `:peer` |

[CONTRACTS.md](CONTRACTS.md) lists the frozen interfaces (store, transport, identity and pairing, discovery,
lifecycle, capacity, adapter, session engine and the `SyncService` facade with its fake), the module map and which
track owns which files.

Libreta and Lienzo consume the package by path, the way Lecturas consumes Libreta. Network code is kept out of the
core so that hosts which only need the codecs never link it.

## Layout

- `Sources/MochilaSyncCore`: frame codec (`Frame.swift`), strict JSON reader and compact writer (`StrictJSON.swift`),
  UUID, digest, count and type ID rules (`WireValues.swift`), the exhaustive v1 message set (`Messages.swift`) and
  canonical JSON with SHA-256 digests over exact bytes (`Canonical.swift`) and revision manifests with their record
  descriptors (`Manifest.swift`), per-plan type admission (`TypeAdmission.swift`) and the bounded classification of
  two document heads over their revision history (`RevisionGraph.swift`), the `SyncSQL` bridge (`SyncSQL.swift`) and
  the frozen interfaces in `Contracts/`.
- `android/core/src/main/kotlin/dev/mochila/sync`: the Kotlin twins, file for file.
- `conformance/`: the shared corpus run by both test suites. Swift finds it through `#filePath`, Kotlin through the
  system property `mochila.sync.conformance.dir` set by Gradle.
  - `frames.json`: the WIRE byte vectors verbatim, the size boundaries of both frame kinds and malformed headers.
  - `json/strict.json`: strict JSON acceptance, rejection codes and exact writer output.
  - `messages/{valid,invalid}`: one control message body per file. `messages/expected.json` gives the type of each
    valid file (and whether the encoder must reproduce it byte for byte) and the rejection code of each invalid one.
  - `canonical/vectors.json`: canonical JSON inputs with their exact canonical text and SHA-256, inputs without a
    canonical form and valid but non-canonical spellings.
  - `manifests/{valid,invalid}`: exact manifest bytes. `manifests/expected.json` gives the session app, recomputed
    `requiredTypes`, SHA-256 and length of each valid file and the rejection code and path of each invalid one.
  - `admission/cases.json`: sessions built from two HELLO type lists and the admission outcome of each plan, judged
    from its `requiredTypes` and then from the records of a manifest in `manifests/valid`.
  - `graph/scenarios.json`: pairs of heads over labeled revision records (including generated chains past the
    4096-revision bound) and the expected relation.

Fixtures are inputs to both implementations. Never regenerate an expected value to make a failing implementation pass.

## Commands

```
make test          # swift test, then gradle :core:test
make conformance   # only the corpus-driven suites
make make-check    # self-check of the Makefile, wrapper and corpus layout
```

Gradle always runs with Android Studio's JBR (`JAVA_HOME` overrides it). Kotlin is pinned to 2.1.0 and the wrapper to
Gradle 8.11.1, as in the app builds.
