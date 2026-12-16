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
