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
