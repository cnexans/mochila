# Implementation readiness review · 2026-12-16

Independent static review of commit `0757564`. All six recommendations were accepted on 2026-12-16. Design changes are tracked below. Runtime validation remains pending. Line references refer to that commit.

**Ready for prototyping.** Start isolated discovery and pairing experiments, inventory every write path, extend shared type tests and prepare two sample documents, a notebook with a PDF and a board with references. Keep the [estimate](ESTIMATE.md) provisional until a two-way transfer survives interruption and recovery.

## P0 · Resolve before the affected work

### 1. Who can send edits back?

[PRD](PRD.md) 17, 31–32 · [RFC](RFC.md) 25–27, 36 · [UI](ui/ui.js) 80–89, 193–197

The prototype uses one selection for both directions. The protocol intersects independent grants and subscriptions. If the iPad subscribes to a Mac notebook, what allows edits to return?

**Suggested decision.** Have both peers approve a bidirectional link for that selection. Define who can revoke it and how local copies survive. Test with different starting libraries, edit on iPad, sync back to Mac, revoke and verify further edits stay local.

### 2. How does conflict review work offline?

[RFC](RFC.md) 38–40, 63, 74–79

A conflict message identifies heads. The remote content may disappear when its owner disconnects.

**Suggested decision.** Define how to request, validate, persist and acknowledge a pending branch separately from the active document. Disconnect after receipt, restart and resolve offline. Verify both inputs remain recoverable.

### 3. What bytes must both platforms understand?

[RFC](RFC.md) 31–43, 53–61 · [Swift mapping](../../../libreta/Sources/LibretaCore/SyncTypes.swift) · [Kotlin mapping](../../../lienzo/android/core/src/main/kotlin/dev/lienzo/core/SyncTypes.kt)

Current mappings cover card and element IDs. Two teams could still encode incompatible manifests, dependencies, pages, PDFs or connections.

**Suggested decision.** Freeze versioned message and record schemas, including adapter compatibility. Exchange shared binary examples in both directions and reject unknown dependencies before writing. Canonical merge serialization can follow later.

### 4. When may Libreta use the local network?

[Libreta specification](../../../libreta/docs/SPEC.md) 12, 149–150, 281–283, 317, 737–739 · [RFC](RFC.md) 90

Existing network restrictions conflict with LAN discovery. Resolve them together before enabling it.

**Suggested decision.** Specify consent and foreground limits. Verify zero sync advertisements and traffic before consent, in the background and during pause. Test an explicit foreground manual request separately while paused.

## P1 · Resolve before validating the complete experience

### 5. How does a board move across selection boundaries?

[Lienzo specification](../../../lienzo/docs/SPEC.md) 48, 54, 62–63 · [RFC](RFC.md) 27, 85, 89

A move affects the parent and cards in different documents. Define how to stage dependent changes and represent a private destination. Replay out-of-order updates with only the source, only the destination and both selected. Assert one parent, no orphaned cards and no private destination metadata.

### 6. Can both devices complete the initial transfer?

[PRD](PRD.md) 17 · [UI](ui/ui.js) 82–89

The sidebar shows local capacity only. Show available space and estimated peak temporary storage per receiving device alongside transfer bytes. Simulate enough free space for the download but insufficient staging space. Verify the user can reduce the selection before starting.

## Verification scope

This review compared documents, prototype source and type mappings. The proposed acceptance checks above have not been run.

## Disposition · 2026-12-16

| Comment | Decision | Verification still required |
| --- | --- | --- |
| 1 | [Bilateral grants](RFC.md#bilateral-grants) | Return edits and revoke offline |
| 2 | [Durable review](RFC.md#durable-review) | Restart with the remote device unavailable |
| 3 | [Wire contract](WIRE.md) | Cross-language payload tests for all codecs |
| 4 | [Consent lifecycle](RFC.md#consent-and-lifecycle) | Physical device traffic checks |
| 5 | [Move visibility](RFC.md#lienzo-moves-across-grants) | Interrupted and reordered group application (parts replayed per language; group commit is an accepted exception, below) |
| 6 | [Space reservation](RFC.md#space-reservation) | Low disk during staging and commit |

## Accepted exceptions

### Cross-peer logical IDs in shared revisions · security review round 2, 2026-12-17

- Exception to [RFC](RFC.md) «Only disclose the proposed IDs, titles and kinds to the authenticated peer» and «Never include a hidden parent ID». The engine captures one revision per local change and sends the same manifest to every peer. Export visibility is therefore the union of this device's **active** grants with all peers. A Libreta notebook shared with peer B whose folder is granted only to peer C carries that folder's logical UUID as `folderId` in the revision that B receives. A Lienzo card linking to a board shared only with C keeps that target's logical UUID for B.
- Bound: only random logical UUIDs leave the device, never a title, kind, path, record or byte of content. B cannot request the hidden document: a WANT for it is UNAUTHORIZED, and a PLAN for it is refused. Proposed and locally approved grants disclose nothing until both sides activate them. Before round 2 they widened the union too, which this review fixed.
- Pinned by `testAFolderProposedToAnotherPeerIsNotDisclosed` (Libreta, Swift and Kotlin) and `OnlyActiveGrantsWidenExportVisibility` (Lienzo, Swift and Kotlin). Per-peer projection, with a distinct revision per projected manifest as the RFC requires for moves across grants, removes the exception. It is follow-up work.
- **Pending:** sign-off by Carlos.

### Lienzo board moves without move groups · fix round 1, 2026-12-17

- Exception to [RFC](RFC.md) «Lienzo moves across grants» («Capture child, old and new parent heads and ownership cards together», «publishing in one transaction», «Acknowledge only after group commit») and to the PRD «Board move» acceptance as a group transaction. A move travels as separate revisions of the child, the old parent and the new parent with `group` null, and each commits in its own transaction. No `move` manifest or move group is produced; `SyncMoveGroupCheck` exists in the engine but no adapter uses it.
- What holds: a child that leaves every grant («Source only») is sent as an `exit` manifest without destination metadata, and the peer keeps its copy detached at the root with a notice (PRD «Moving out»). Edits made afterwards on either side stay local, as the PRD asks of a detached copy. Every delivery order of the parts, in one round or interrupted at every point and then replayed, ends in the same tree with single ownership, no orphan card and no hidden destination title or ID, for rows «Both», «Source only» and «Destination only» (`MovePermutationTests`, `MovePermutationTest`; sessions in `TreeChangeTests`/`TreeChangeTest`; Swift → Kotlin exit in `SyncInteropTest`). Between parts a receiver may briefly show the child at its root or under its old parent.
- Removed by per-peer projection with grouped move manifests (follow-up work, with the exception above).
- Evidence added in lienzo fix round 1: the fourth visibility row («Neither») in `MovePermutationTests` / `MovePermutationTest`, and a cross-language interrupted move (`SyncInteropTest.interruptedMoveSwiftToKotlinConvergesOnReconnect`). That test found and fixed a receiver that echoed the transient detachment as its own scope exit (WIRE «Byte vectors»).
- **Pending:** sign-off by Carlos.

## Code pairing gate

RFC «Connection lifecycle» 3 gates code pairing on a reviewed protocol and active interception tests. The decision is recorded 2026-12-16, and the [WIRE «Pairing»](WIRE.md#pairing) section specifies the protocol.

- Construction: commit-reveal numeric comparison, as in SAS-MCA and Bluetooth numeric comparison. It is bound to both SPKI pins and to a hash of the PAIR_* transcript, with six digits and three attempts per two-minute window. No TLS exporter is needed, because JBR 21 lacks it.
- Automated evidence in Swift and Kotlin: shared vectors (`sync/conformance/sas`), honest Swift↔Kotlin pairs with equal codes (`make -C sync interop`), and an in-process relay holding its own key. Over 10,000 seeded runs per language the relay's codes match at most once, against an expectation of 0.01. A reveal that breaks its commitment aborts. Replayed or reordered messages abort. A transcript change alters the code. The window locks after three failures.
- **Decision 2026-12-17 (Carlos):** code pairing is enabled in the product on Apple and Android, without active interception tests. The session channel is TLS 1.3 with mutual authentication and SPKI pinning. Carlos accepts the residual risk that an active relay during code comparison was not tested beyond the in-process relay above. Code comparison between two physical devices is part of his manual testing.
- Flow in the apps: both screens choose «Comparar código de verificación». Each opens a code-capable window, advertises and listens. Each dials the discovered services whose key it does not trust. The lower pin initiates and the higher pin closes its dial and answers as responder. A dial refused because the other window is not open yet is retried. Both users compare the six digits, and pairing succeeds only if both confirm. A rejected or mismatched code ends the pairing on both screens. A connection that fails before either user was asked (the other screen's closed dial) leaves the window open, and since security round 1 a connection that closes before sending any frame does not count toward the three failures either. Pinned by `testCodePairingShowsTheSameCodeOnBothScreensAndPairsOnlyWhenBothConfirm` and `testCodePairingPairsTwoDevicesWithoutACamera` (Swift; the second opens one screen 1.5 s late), `codePairingShowsTheSameCodeAndPairsOnlyWhenBothConfirm` and `codePairingPairsTwoDevicesWithoutACamera` (Kotlin).
- A host may still turn it off (`SyncControllerDependencies.codePairing`, `SyncUIConfig.codePairing`, `SyncController.Environment.codePairing`, `LocalSyncCodePairing`). QR pairing is unaffected either way. The `libreta sync pair` CLI opens QR-only windows.
