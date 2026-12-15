# Implementation size estimate · 2026-12-15

Scope follows the [PRD](PRD.md) and [RFC](RFC.md) at f5fe808. Baseline is remote main at 1a4fcfd. Local main at 7f29068 has identical Lienzo and Libreta trees.

## Measured baseline

| App | Swift core | Kotlin core | Exchange subset across both |
| --- | ---: | ---: | ---: |
| Libreta | 17,369 | 17,529 | 2,781 |
| Lienzo | 10,340 | 12,370 | 1,198 |

Count physical lines including comments and blanks from Git blobs under each app's Sources/*Core and android/core/src/main for Swift and Kotlin. The exchange subset includes Swift Exchange directories or Exchange.swift and Kotlin Exchange.kt, ArchiveStream.kt and ArchiveLink.kt. It is already included in the core totals.

These 3,979 exchange lines provide a reference for serialization and validation work. Existing importers, asset stores and database code can be reused. Stable identity across replicas, change tracking and recovery still require new code in both languages.

## Forecast

Estimated added or rewritten physical lines, rounded across both apps and all three platforms. Exclude generated files, vendored dependencies, fixture data, documentation and deleted lines. This is a planning range, not a measured diff.

| Work package | Low | High |
| --- | ---: | ---: |
| Discovery, trust, QR and code pairing, reconnect | 2,000 | 3,500 |
| Shared session engine, revision graph, scopes, incremental transfer and recovery | 3,000 | 5,000 |
| Lienzo adapter, graph mapping, write tracking and trash | 2,000 | 3,000 |
| Libreta adapter, hierarchy, page and asset tracking, restore | 2,000 | 3,000 |
| Device settings, selection, status and conflict review across apps | 3,000 | 5,000 |
| **Production subtotal** | **12,000** | **19,500** |
| Unit, interoperability, fault injection and UI tests | 6,000 | 10,000 |
| **Core delivery** | **18,000** | **29,500** |
| Conditional safe merges including tests | 2,000 | 4,500 |
| Conditional cross-app identity including tests | 1,000 | 2,000 |
| **All proposed features** | **21,000** | **36,000** |

The midpoint of the full range is 28,500 lines. Budget roughly one existing exchange subsystem per language pair for the shared engine and another across both adapters. Allow about half the production volume for tests because each implementation must read the other's output and recover from interrupted writes.

Assume shared Apple code, common modules per language across apps, platform networking libraries, reviewed pairing primitives and foreground operation. The lower bound assumes reusable editor and persistence hooks. The upper bound allows for separate UI paths and additional mutation tracking. Re-estimate after one real notebook and one board sync across Swift and Kotlin, measuring unchanged asset reuse, interrupted commits and permission handling. Custom networking stacks, live collaboration and Lecturas integration are excluded.
