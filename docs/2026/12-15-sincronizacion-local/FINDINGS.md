# Findings register · personal sync 0.2.0

This register consolidates the defects that review and test agents reported on `feat/sincronizacion-local-0.2.0` from 2026-12-16 to 2026-12-17, together with their resolution. Each round ran reviewers for the engine, security, adapters and UI. It also ran the full suites, the same-network simulator harness and a PRD acceptance critic. Fixer agents then resolved findings in commits that were merged into the branch (see [CHANGES.md](CHANGES.md)). Carlos's reports from real devices are included.

About 350 raw reports were deduplicated across rounds and agents. Pure noise was dropped. Blockers and majors are always kept, and minors are kept when they are real defects. Resolutions were checked against the git history, the commit messages, [CHANGES.md](CHANGES.md), [REVIEW.md](REVIEW.md), [WIRE.md](WIRE.md) and the code at `a68d699`. Regression test names are given as they appear in the Swift suites. The Kotlin twin usually has the same name without the `test` prefix.

The verification round R6 on `7bb29e7` was still running when this register was written. Its findings are Open unless a commit already resolves them.

Refreshed on 2026-12-17 (fix round 2) with the merges listed in CHANGES.md «Wave fix-1 (findings register) integration» (`1d88217` engine, `a5149ed` Lienzo, `32da870` UI, `aeaeaa3` harness) and the harness fixes of fix round 2. The summary counts and «Open items» were recomputed from the rows.

Carlos's binding decisions of 2026-12-17 apply throughout. Code (SAS) pairing ships on Apple and Android without active-interception tests. The channel is TLS 1.3 with mutual authentication and SPKI pinning, and the residual risk is accepted (REVIEW.md «Code pairing gate»). Making sync work end to end comes before cosmetic polish.

## Legend

**Found in** names the round and the reviewer:

| Round | When | Fixed in |
| --- | --- | --- |
| M01, M02 | Milestone review and test, 2026-12-16 | — |
| R1 | First full round after the wave-2 integration | Wave fix-1 |
| R2 | Second round | Wave fix-2 |
| R3 | Third round | Wave fix-1, round 3 (code pairing on) |
| R4 | Partial UI and security round after round 3 | — |
| CN | Carlos's reports on real devices (Android ↔ iPad, Mac): single proposer after QR, Mac local network, delivery and lifecycle, Lienzo hierarchy | Wave fixA |
| R5 | Round after fixA | Wave fix1 (merged at `7bb29e7`) |
| R6 | Verification round on `7bb29e7` (still running) | — |
| notes | Fixer or integrator report (merge notes, «still open» lists) | — |

The reviewers are `eng` (engine), `sec` (security), `adp` (adapters), `ui` (UI), `suites` (full suites), `sim` (simulator harness) and `acc` (PRD acceptance).

**Status**:

- **Resolved**: a commit fixes it. Regression tests are named when the commit adds or changes them.
- **Accepted**: a documented decision or accepted exception.
- **Rejected**: the finding was shown to be wrong.
- **Mitigated**: no longer fails in the checks that reported it, but the root cause is not fixed.
- **Open**: still pending. The text says what remains.
- **Blocked**: needs physical devices or an environment change.

## Summary

| Status | Blocker | Major | Minor | Total |
| --- | --- | --- | --- | --- |
| Resolved | 10 | 64 | 65 | 139 |
| Mitigated | 0 | 1 | 0 | 1 |
| Accepted | 0 | 3 | 0 | 3 |
| Rejected | 0 | 0 | 1 | 1 |
| Open | 0 | 9 | 46 | 55 |
| Blocked | 1 | 3 | 4 | 8 |
| **Total** | 11 | 80 | 116 | **207** |

The 207 entries come from about 350 raw reports. Blocked entries wait for physical devices or a one-time environment change.

## Engine and protocol

| ID | Sev. | Finding | Found in | Resolution | Status |
| --- | --- | --- | --- | --- | --- |
| F-001 | blocker | A relay holding only part of a document's history answered WANT_HISTORY with PROTOCOL and closed the session, so multi-hop sync failed permanently. | R1 eng | `2f00e1b`; `testMultiHopThroughARelayWithPartialHistoryConverges`, `testAnAncestorTheRelayDoesNotHoldIsAnUnknownBaseNotAProtocolError` | Resolved |
| F-002 | blocker | Divergence and held deletions were answered only with CONFLICT. No WANT_BRANCH, review-mode PLAN or STORED was sent, so «Revisar versiones» was never filled by a real round. | R1 acc, R2 acc, notes | `644a735`; `testDivergentEditsOpenAReadyReviewOnBothSidesAndKeepBothHeads`, `testADivergentRoundOpensReviewsOnBothDevices` | Resolved |
| F-003 | major | `captureLocalChanges` was not atomic. Concurrent rounds with two peers forked the head. | R1 eng | `5a662e8`; `testConcurrentRoundsWithTwoPeersCaptureOneRevisionPerEdit` | Resolved |
| F-004 | major | WIRE deletion rules were not wired: received deletes left no trash marker or retention and skipped the subtree check. | R1 eng | `f854719`; `testAReceivedDeletionRecordsATrashMarkerByTheReceiversClockDespiteSkew` | Resolved |
| F-005 | major | An adapter error during apply escaped the plan. It ended the session without ERROR(code, id), and the plan was retried every round. | R1 eng | `0a745e0`; `testAnAdapterFailureRejectsOnlyThatPlan` | Resolved |
| F-006 | major | PLAN head and manifest hash were not checked against the advertised HEADS entry, so an unrelated revision could fast-forward the local head. | R1 eng | `0a745e0`; `testAPlanForARevisionOtherThanTheAdvertisedHeadIsRejected`. The suggested «parents contain base» check was not adopted: it would refuse valid multi-revision fast-forwards. | Resolved |
| F-007 | major | No destination-generation recheck under the write lock, so an edit committed during a transfer was overwritten. | R1 adp | `0a745e0`; `testAnEditCommittedDuringTheTransferBecomesALocalRevisionAndThePlanIsStale` | Resolved |
| F-008 | major | The receiver read each whole staged object into memory, about 440 MB of RSS for a 200 MB PDF, with an OOM risk on Android. | R1 suites, R1 acc, notes | `6032968`, `047c801`; `stagedObjectsAreHashedStreamingAndHugeOnesAreNeverReadWhole`. Only manifests are read whole now. | Resolved |
| F-009 | major | A CONFLICT receipt was final and was replayed without a recheck, so a deletion held for subtree review stayed stuck. | R2 eng | `74772ff`; `testAHeldSubtreeDeletionAppliesInALaterRoundOnceTheChildIsReconciled` | Resolved |
| F-010 | major | Capacity was all-or-nothing: one plan that did not fit skipped the whole transfer phase. | R2 eng | `644a735`; `testAPlanTooLargeForTheReceiverIsDeferredAndTheOthersStillSync` | Resolved |
| F-011 | major | The session deadlocked when both peers sent more than the 8-frame read-ahead before reading. | R2 eng, R5 eng | `1a2dccd` (outbox); `testBothSidesWithLongPlanListsStillConverge`, `testTwoLargeLibrariesPlanBothWaysOverTLS`, `testAStalledWriteTimesOutAndPostingNeverBlocks`. The Swift test is too slow, see F-198. | Resolved |
| F-012 | major | A review stayed open when the peer's resolution arrived as a fast-forward. Resolving moved the head sideways, and reviews were not recomputed after local edits. | R3 eng, R5 eng | `01866e3`; `testAFastForwardToThePeersResolutionClosesTheReview`, `testResolvingAfterALocalEditKeepsTheCurrentHeadAsParent` | Resolved |
| F-013 | major | An unanswered scope proposal counted as a decline after 100 s and revoked the earlier approval. | R3 eng | `e86fd32`; `testALateAnswerToAProposalIsKeptForTheNextRound` | Resolved |
| F-014 | major | A deletion of a document the receiver never held is applied and listed in the Papelera, against WIRE «Reconciliation» 1. | R3 eng | No resolving commit found. | Open |
| F-015 | major | `onlySideEffects` could take a concurrent local edit for a side effect of another apply and overwrite it. Swift and Kotlin also recorded side effects at different points. | R3 eng, R5 eng | `488c97c`, merge `ea0c9ba`; `testALocalEditUnderASideEffectIsNotOverwritten` | Resolved |
| F-016 | major | The duplicate-connection rule dropped a fresh incoming session while a stale one from the same peer was still registered. | R5 acc | `6b8ab61`; `testANewerIncomingConnectionReplacesAStaleOne` | Resolved |
| F-017 | major | Dials had no connect timeout, and backoff dropped pending triggers, so rounds were lost. | R1 sim, R1 acc | `63af462`; `testAConnectThatNeverCompletesTimesOut`, `testARetryTimerFiringEarlyStillRunsTheRoundAndAWriteDuringBackoffIsNotLost` | Resolved |
| F-018 | major | Edits from iPad to Android were not delivered while the UI showed «Al día», on simulators and on Carlos's devices. | R1 sim, CN | `63af462`, `afe1983`, `9c598aa`. Not reproduced since `9c598aa`. | Blocked (confirm on devices) |
| F-019 | major | Android logged a lifecycle background event soon after pairing, closed its listener and never came back. | R1 sim, CN | `efbbc7d` (`testTheListenerReopensOnItsPortAfterBackground`), `840f74c` (harness foreground check). Seen since only at instrumentation teardown. | Blocked (fresh emulator run, devices) |
| F-020 | major | The pre-approval capacity counted the whole selection, including documents the receiver already held. | R5 sim | `296f3ff`; `testExpandingAGrantCountsOnlyTheNewDocuments` | Resolved |
| F-021 | minor | Control lists were paged by count only, so long ROOTS titles overflowed the 64 KiB frame. | R5 eng | `140fcaa`; `testAProposalWithLongTitlesIsPagedBySize` | Resolved |
| F-022 | minor | Neither the sender nor the receiver honored a revoke in the middle of an object. | R1 suites, R2 eng | `0185101`, `2ee4232`; `testASenderRevokeMidObjectStopsTheStreamAndTheReceiverRevokes`, `testAReceiverRevokeMidObjectSendsScopeRevokeThenCancel` | Resolved |
| F-023 | minor | The proposer adopted roots the peer never saw, and narrowing arbitration depended on each device's local content. | R2 eng | `2ee4232`; `testTheProposerAdoptsExactlyTheRootsItSent`, `testANarrowingNeverWidensARootToRecursive` | Resolved |
| F-024 | minor | On the resume path, where the peer reports SCOPE active for an epoch held here as proposed, the engine still adopts the stored roots, not the roots it sent. | R3 eng | — | Open |
| F-025 | minor | Staged files of rejected or superseded plans leaked, because resume was keyed by plan. | R1 eng | `6032968`; `testPendingRowsOfASupersededPlanAreDroppedAfterTheNextRound` | Resolved |
| F-026 | minor | The peer's HELLO maxBytes was ignored, and STORED/CONFLICT receipts were matched by plan ID only. | R1 eng | `0a745e0`; `objectsAboveThePeersMaxBytesAreNotOffered` (Kotlin), `testAConflictThatDoesNotNameThePlannedHeadIsAProtocolError` | Resolved |
| F-027 | minor | The capacity peak differed by platform (Swift down × 2, Kotlin down). | R1 ui | `75c7a94`; `testSelectionPeakVectors` | Resolved |
| F-028 | minor | The Android lifecycle started a full session on every NSD «found» event. | R2 sim | `2ee4232`; `testRepeatedDiscoveryOfARecentlyReachedPeerStartsNoNewRound` | Resolved |
| F-029 | minor | The RFC regression list items «clock skew» and «overlapping roots» had no tests. | R1 acc, R2 acc | `f854719`, `a894c68`; `testOverlappingRootsSendEachDocumentOnce` | Resolved |
| F-030 | minor | A replacing duplicate connection starts a second round while the old one may still be applying. Both share the per-peer staging directory, so a verified object can be truncated. | R6 eng | `bab9b0e` (merged at `1d88217`): the replacing connection's round starts only after the replaced one ends | Resolved |
| F-031 | minor | A local scope change detected at a WANT, before DATA, sends neither SCOPE(revoke) nor CANCEL (WIRE «Session engine» 6). | R6 eng | `c34539f` (merged at `1d88217`): a scope change seen at a WANT sends SCOPE(revoke) and then CANCEL. After a narrowing while another epoch stays active no SCOPE(revoke) is sent, as WIRE «Session engine» 6 requires | Resolved |
| F-032 | minor | A review-mode plan drops the ancestry fetched with WANT_HISTORY, so the device cannot serve it later as a relay. | R6 eng | `0c335ce` (merged at `1d88217`): `SyncReviewLedger.storeRemoteInput` keeps the fetched ancestry (trailing `history` parameter) | Resolved |
| F-033 | minor | Latent: if an adapter writes and then returns a non-applied outcome, its writes are committed. | R6 eng | `a5e182c` (merged at `1d88217`): writes before a declined apply are rolled back; `SyncFakeAdapter.declineAfterWriting` | Resolved |
| F-034 | minor | History learned in one round is not capped. It can reach historyBudget revisions for every unheld document a peer advertises. | R3 eng, R6 eng | `3948630` (merged at `1d88217`): the ancestry walk of new documents is bounded per round (`newAncestryFactor = 4`) | Resolved |
| F-035 | minor | Performance: a fast-forward costs one round trip per missing revision, each with a full reclassification. The pending row is upserted with fsync after every 256 KiB frame. | R3 eng, R6 eng | — | Open |
| F-036 | minor | There is no wire code for a deferred apply, which is sent as STALE_BASE, and `keep_deleted` for expired markers is not offered back. | notes (fix-1, round 3) | Documented in WIRE «Session engine» | Open |
| F-037 | minor | Layer (b) interop (`make -C sync interop`) runs a hand-written fake exchange, not the session engines. Engine-over-TLS interop comes only from the app `sync-interop` suites. | notes (wave 1), R6 suites | — | Open |
| F-038 | minor | Codec edge cases: the Swift frame reader traps on an oversized chunk (`precondition`). Empty non-final pages are accepted with no page limit. ERROR accepts any combination of code and ID. The Kotlin writer throws `CharacterCodingException` on a lone surrogate. | M01 review | — | Open |
| F-039 | minor | The revision graph misses a cycle that runs through the target head. | M02 test | — | Open |
| F-040 | minor | Manifest decoding had no size or count cap. | M02 review | `047c801`; `testAManifestOverTheManifestCapIsRejectedWithoutFetching` | Resolved |
| F-041 | minor | The `SQLSyncStore.saveReceipt` doc comment says a conflict outcome is kept, but the code replaces it, as WIRE requires. | R6 eng | `78d504b` (merged at `1d88217`) | Resolved |

## Security and pairing

| ID | Sev. | Finding | Found in | Resolution | Status |
| --- | --- | --- | --- | --- | --- |
| F-042 | major | Pairing was approved automatically on both screens. | R1 sec | `aa60bf1`, `046d579`; `testRejectingTheDeviceOnOneScreenPairsNobody` | Resolved |
| F-043 | major | «Dejar de sincronizar todo» on Apple could leave the active grant active behind a pending proposal. | R1 sec | `aa60bf1`; `testRevokeAllRevokesTheActiveGrantEvenWithAPendingProposal` | Resolved |
| F-044 | major | An open pairing window lifted the pause for every trusted peer. | R1 sec | `704f92c`, `6290aa3`; `testPausedWithAPairingWindowRunsNoRoundWithTrustedPeers`, `testOpeningPairingWhilePausedNeverSyncsTrustedPeers` | Resolved |
| F-045 | major | The receiver accepted new documents outside its approved grant, and Libreta created placeholder folders for them. | R1 sec, R1 eng, R1 suites | `0a745e0`, `3b1a137`, `eecd38f`; `testAPeerCannotPushANewDocumentOutsideTheReceiversGrant`, `testANewDocumentOutsideTheApprovedRootsIsNeverWritten`, `testANewDocumentUnderAGrantedRecursiveRootCommits` | Resolved |
| F-046 | major | Narrowing on Android waited for the peer's approval, and an empty selection did not revoke. | R1 sec, R1 ui | `f3fbc65`, `046d579`; `narrowingTakesEffectAtOnceAndAnEmptySelectionRevokes`, `narrowingTheSelectionIsImmediate` | Resolved |
| F-047 | major | The DATA length was not checked against the planned size (disk-fill), manifests were uncapped, and read-ahead was unbounded. | R1 eng, R1 suites | `047c801`, `0a745e0`; `testADataHeaderLongerThanThePlannedSizeIsRefusedBeforeStaging`, `testADataLengthBeyondTheObjectIsAProtocolError`, `testTheMailboxReadsAheadAtMostItsCapacity` | Resolved |
| F-048 | major | Code (SAS) pairing was released without the human protocol review or active-interception tests. | R1 sec, R1 ui | Carlos's decision of 2026-12-17: enabled on Apple and Android, residual risk accepted (REVIEW.md «Code pairing gate», RFC «Connection lifecycle» 3, WIRE.md «Pairing»). | Accepted |
| F-049 | major | Apple refused code pairing. «Comparar código de verificación» was a dead end, Mac ↔ Mac pairing was impossible, and Android ↔ Apple code pairing stalled. | R1 ui, R1 sim | `43a1be2`, `d119b14`, `f37e9ef`; `testCodePairingShowsTheSameCodeOnBothScreensAndPairsOnlyWhenBothConfirm`, `testCodePairingPairsTwoDevicesWithoutACamera` | Resolved |
| F-050 | major | A peer could turn a non-recursive root recursive and so widen the scope. | R2 sec | `8220c26`, `2ee4232`; `testANarrowingPeerCannotTurnANonRecursiveRootRecursive`, `testNarrowedRootsNeverGainRecursion` | Resolved |
| F-051 | major | An authenticated peer could crash the Swift app through integer overflow in the OBJECTS byte totals. | R2 eng | `644a735`, `8220c26`; `testAHostileObjectsTotalSaturatesInsteadOfTrapping`, `testObjectTotalsAtTheCountLimitSaturateInsteadOfOverflowing` | Resolved |
| F-052 | major | Export visibility leaked hidden folder and board logical IDs to other peers. It was the union of all grants, proposed ones included, and Lienzo has no per-peer projection. | R1 acc, R2 acc, R2 sec | `e80ea61` restricts it to active grants (`testAFolderProposedToAnotherPeerIsNotDisclosed`, `testOnlyActiveGrantsWidenExportVisibility`). The remaining ID-only exposure is REVIEW.md «Accepted exceptions: Cross-peer logical IDs». | Accepted (sign-off pending) |
| F-053 | major | A peer could relabel local content in its proposal (fake title or kind, or the library ID) to regain access to it. | R3 sec, R4 sec, R5 sec | `e7fe067`; `testAPeerCannotRelabelLocalContentInItsProposal`, `testAProposalThatRelabelsTheLocalLibraryIsAProtocolError` | Resolved |
| F-054 | major | QR pairing race: when a scanner connected, the QR side expired its own window. | R3 sim | `bb258b3` | Resolved |
| F-055 | major | Kotlin code pairing can run an initiator and a responder session at once, and the user's answer can go to either. Swift serializes both. | R4 sec, R6 sec | — | Open |
| F-056 | minor | The pairing session had no deadline after TLS. | R1 sec | `aa60bf1`. No automated test of the Apple deadline. | Resolved |
| F-057 | minor | The Kotlin listener started an unbounded thread per handshake. | R1 sec | `849e735`; `testStalledInboundHandshakesTimeOutAndAreCapped` | Resolved |
| F-058 | minor | The Kotlin handshake timeout applies per read, not to the whole handshake. With the global cap of 8 pending handshakes, a slow-drip LAN host can lock out inbound sync and pairing. | R3 sec, R4 sec, R6 sec | — | Open |
| F-059 | minor | A stalled unauthenticated connection holds the single pairing responder slot for the whole window. | R3 sec, R6 sec | — | Open |
| F-060 | minor | Kotlin pairing deadlines cannot interrupt a blocking read from a stalled peer. | R4 sec | — | Open |
| F-061 | minor | The Kotlin SAS code is formatted with the default locale. Non-ASCII digits make parsing fail with a crash. | R4 sec | — (`SyncPairingWindow.kt` still uses `"%06d".format`) | Open |
| F-062 | minor | Any LAN prober learns the stable SPKI pin, which undercuts the rotating Bonjour alias. | R4 sec, R6 sec | Not recorded as an accepted limitation in REVIEW.md. | Open |
| F-063 | minor | The Android identity certificate was not the WIRE hand-written DER. | R1 sec | `3bba58d` | Resolved |
| F-064 | minor | Test switches and the fake service could be reached in Release builds. | R1 sec, R1 ui | `cf6aaf8`; `testSwitchesOutsideDebug` | Resolved |
| F-065 | minor | Changed keys were never surfaced. | R2 sec | `2f69d52`, `f0bea44`; `testAKnownEndpointPresentingAnotherKeyIsReportedAsAKeyChange`, `testTrustingANewKeyForAKnownInstallationReplacesTheOldPin`. A reinstall with a new alias still shows as not found (WIRE «Pairing»). | Resolved |
| F-066 | minor | Any LAN host could end the user's QR pairing with one bad connection, and pairing with this device's own pin was accepted. | R2 sec, R2 sim | `70627ef`; `testAWrongChallengeKeepsTheQRWindowOpen`, `testScanningThisDevicesOwnQRFailsWithoutConnecting` | Resolved |
| F-067 | minor | On Android, «Dejar de sincronizar todo» lifted the pause, and pairing stayed open in the background. | R2 sec | `af1ca1c`; `revokingWhilePausedOpensNoListenerOrConnection`, `backgroundClosesThePairingWindow` | Resolved |
| F-068 | minor | QR endpoints were not restricted to local addresses. | R2 sec | `70627ef` | Resolved |
| F-069 | minor | The default QR endpoint takes the first IPv4 address without filtering. A Mac whose first address belongs to a VPN or a carrier-grade NAT fails to show the QR (`networkIsolated`). | R3 acc, notes (fix-2) | — | Open |
| F-070 | minor | Repeated WANTs re-streamed the object, and peer lists were unbounded in memory. | R2 suites, R2 eng | `8220c26`; `testARepeatedWantIsAProtocolErrorInsteadOfAReStream`, `testMoreHeadsThanTheCapIsAProtocolError`, `testMoreObjectsThanTheCapIsAProtocolError` | Resolved |
| F-071 | minor | PAIR_PEER disclosed the device name and installation before both users confirmed. | R5 sec | `4c68ed8`; `testCodePairingDisclosesNamesAndInstallationsOnlyAfterBothConfirmations` | Resolved |
| F-072 | minor | A paused device could not dial in code pairing, and the higher pin's probe counted as one of three failures. | R5 sec, notes | `6e27622`, `91eaf2a`; `testAConnectionClosedBeforeHelloDoesNotCountAsAFailure` | Resolved |
| F-073 | minor | The listener bound every interface, including cellular, VPN and global IPv6. | R5 sec | `ff855a9`; `testOnlyLocalNetworkPathsAreAdmitted`. Not verified on devices. | Resolved |
| F-074 | minor | The macOS identity fell back to the login keychain in Release builds, so a planted item could be adopted. | R5 sec | `f1544d8`; `testOnlyAMissingEntitlementFallsBackToTheLoginKeychain` | Resolved |
| F-075 | minor | The Mac apps are ad-hoc signed, so the identity always lives in the login keychain and every rebuild or update raises a keychain prompt (Debug builds outside the harness too). | R6 sec, notes (fixA) | `3c7a9b3` covers the e2e harness only. | Open |
| F-076 | minor | A Swift re-pair under a new key left the old key's connections open. | R3 sec, R5 sec | `1a050c8`; `testARePairThatReplacesAKeyClosesTheOldKeysConnections` | Resolved |
| F-077 | minor | A dial or handshake already in progress can complete after the app goes to the background or pauses. | R5 sec | — | Open |
| F-078 | minor | Private-range LAN addresses appeared in public examples and corpora, against the public-repo rule. | R5 ui, R5 sec, R5 acc | `bd1faf0`, `cad368e`, `bfae9e3`. One user-facing example remains in `lienzo/README.md`. | Open |
| F-079 | minor | The e2e `steps.log` kept this Mac's device name. | R5 sim | `06828d3`; `test_redact_hides_registered_device_names` | Resolved |
| F-080 | minor | A QR whose pin does not match the key at the endpoint is reported as «No se encontró el dispositivo», which hides a possible impersonation. | R3 sim | — | Open |
| F-081 | minor | Swift `SyncFileKeyStorage.load` treats any read error as «no key» and overwrites the identity. This affects the CLI and Debug e2e only. | R6 sec | — | Open |
| F-082 | minor | A stale `SyncPairingWindow.codeFeature` comment still says the review is pending. | R6 sec | — | Open |
| F-083 | minor | Lienzo did not apply the decoded-size limit to received images. | R2 adp | `aa665d2`; `testAReceivedImageBombIsRejectedBeforeItIsStored` | Resolved |

## Libreta adapter

| ID | Sev. | Finding | Found in | Resolution | Status |
| --- | --- | --- | --- | --- | --- |
| F-084 | blocker | Moving a notebook out of a recursively shared folder stopped all sync for the pair: every round ended UNAUTHORIZED. | R3 adp, R3 suites | `66973b0`: a shared engine rule no longer offers a document that the peer acknowledged but no longer advertises. Its regression tests are Lienzo's, and there is no Libreta test. | Resolved |
| F-085 | major | The folder hierarchy never synced: `folderId` and `parentId` were always exported as null. | R1 adp | `f08831d`; `testRecursiveFolderGrantKeepsPlacement` | Resolved |
| F-086 | major | A remote folder delete trashed the whole local subtree without checking for concurrent work. | R1 adp | `f08831d`; `testRemoteFolderDeleteSparesConcurrentWork`. For the Lienzo half see F-122. | Resolved |
| F-087 | major | The library logical ID was random on each device, so a library-wide selection did not survive later rounds. | R1 acc, notes (fix-1) | `f08831d` derives one library ID on every device. | Resolved |
| F-088 | major | After the fix-1 merge the placement test failed in both languages: adopting the awaited folder produced a new revision. | R2 acc, R2 suites, R2 adp, notes | `203c402`, `c710060`; `testNotebookWaitsForItsFolderWithoutPlaceholder` | Resolved |
| F-089 | major | The applier's `pendingReady` cache survived a transaction rollback. | R2 adp | `1725234`; `testARolledBackFirstApplyDoesNotBreakLaterApplies` | Resolved |
| F-090 | major | Latent: `storeReviewInput` passed the raw staged revision, which failed with INVALID_OBJECT. | R2 adp | `3eaf8ae`; `testReviewInputWithoutRecordsThisDeviceHoldsIsStoredAndResolves` | Resolved |
| F-091 | major | Android read received assets whole into the heap. | R2 adp | `58f95bf`; `fileHashIsChunkedAndMatchesTheBytes`, `aReceivedPdfIsStoredFromItsFileWithItsPageCount` | Resolved |
| F-092 | major | A sync apply could revive a document inside a trashed folder, and the folder's purge then deleted it. | R5 adp | `9f74143`; `testReceivedDocumentsNeverLandInATrashedFolder`, `testRestoreFromPeerOutOfATrashedFolderSurvivesThePurge` | Resolved |
| F-093 | major | A notebook whose pages shared a sort key could never sync again. | R5 adp | `e6ccd17`; `testRestoredPageWhoseKeyWasReusedKeepsSyncing` | Resolved |
| F-094 | major | On Android the subtree-deletion warning never appeared, because the wire ID mapping was missing. | R5 ui | `f9264c4`; `grantedFolderMapsToASynchronizedDocument`. Checked at adapter level only, with no instrumented check. | Resolved |
| F-095 | major | Concurrent folder moves that would form a cycle are rejected with INVALID_OBJECT every round, and no review opens. | R3 adp | — | Open |
| F-096 | major | The CAMERA permission that the scanner added breaks Libreta Android photo capture. ACTION_IMAGE_CAPTURE throws without the grant, and the app says «No hay una cámara disponible». | R4 ui | — (no permission request before `takePicture.launch`) | Open |
| F-097 | minor | A placeholder folder was created for a folder that had not arrived yet. | R1 adp | `f08831d`; `testNotebookWaitsForItsFolderWithoutPlaceholder` | Resolved |
| F-098 | minor | The RFC obligation to exclude partial Lecturas handoffs was neither documented nor tested. | R1 adp | `62ee6e3`; `testReceiveIsCapturedWholeAndLinksStayLocal` | Resolved |
| F-099 | minor | A move to the library root did not propagate. | R1 acc | `f08831d`; `testMoveToRootPropagatesInLibraryGrant` | Resolved |
| F-100 | minor | Synced record payloads were never collected, so purged content survived. | R2 adp, notes | `1dec6d6`; `testPurgeCollectsTheDocumentsRecordPayloads`. For Lienzo see F-127. | Resolved |
| F-101 | minor | There were no unsupported-type tests at adapter, service or interop level. | R1 acc, R2 acc | `8a2d9b7`; `testUnsupportedElementTypeBlocksOnlyThatNotebookUntilUpgrade`, `unsupportedTypeSwiftToKotlinWaitsForTheUpgrade` | Resolved |
| F-102 | minor | Latent: apply treats a scope `exit` like a delete and trashes the document. | R3 adp | — | Open |
| F-103 | minor | Review inputs are never deleted after resolution. | R3 adp | — | Open |
| F-104 | minor | `roots()` loads every page and stroke to collect asset IDs, on every statement and selection refresh. | R3 adp | — | Open |
| F-105 | minor | When a third peer holds a library-wide grant, a notebook shared alone can move to the library root on the device that owns it. | R6 adp | — | Open |
| F-106 | minor | `markScopeChange` writes dirty rows at generation + 1 without bumping `sync_generation`. A fixer noted it and did not investigate. | notes (fixA) | — | Open |
| F-107 | minor | Android drawer: «Mis dispositivos» was listed after Papelera without devices or free space, and the library did not refresh after external writes. | R1 ui, R1 sim | `86d2c4e` (`drawerCopyMatchesApple`), `5fed0b2` | Resolved |
| F-108 | minor | The Android drawer hides paired devices unless consent is on. Its free space ignores the e2e override and never refreshes. | R4 ui, R5 ui | — | Open |
| F-109 | minor | The Android Papelera heading «Eliminado en otros dispositivos» contradicts rows that say «Eliminado en este dispositivo». | R4 ui | — | Open |
| F-110 | minor | The Apple Papelera can be blank after sync is turned off: the synced section is hidden, but its items still suppress «La Papelera está vacía». | R3 ui | — | Open |
| F-111 | minor | A stale LibretaPad `project.yml` comment says the target makes no network requests. | R6 ui | — | Open |

## Lienzo adapter

| ID | Sev. | Finding | Found in | Resolution | Status |
| --- | --- | --- | --- | --- | --- |
| F-112 | blocker | Deleting a board inside a shared scope broke sync with that peer for good. | R2 adp | `36a3aa4`, `74772ff`; `testDeletesUnderALibraryGrantReachThePeerAndStayClean`, `testDeleteUnderARecursiveBoardGrantReachesThePeerAndStaysClean`, `testADeletionStillReachesThePeerWhenTheAdapterNoLongerListsTheDocument` | Resolved |
| F-113 | blocker | After a source-only board move (out of the shared subtree), every later session ended UNAUTHORIZED in both directions. | R3 adp, R3 sim, R3 acc, R3 suites | `66973b0`; `testMoveOutOfTheSharedSubtreeDetachesTheChildOnThePeer` (no longer skipped in Swift, new in Kotlin) | Resolved |
| F-114 | major | An incoming apply deleted or overwrote unapproved agent work on the receiver. | R1 adp | `c582d56`; `testPendingAgentBatchOnTheReceiverDefersTheApplyAndSurvivesAcceptance`. «Keep remote» in a review does not check pending batches, see F-133. | Resolved |
| F-115 | major | Board moves across grants have no move manifests or move groups, and each part commits in its own transaction. | R1 adp, R1 acc, R2 acc, R5 adp, R5 acc | `36a3aa4` (rows Both and Destination only converge), `66973b0` and `a5e0a28` (Source only, `exit`), `e19d404` (`testEveryOrderAndInterruptionConverges`). The group commit is REVIEW.md «Accepted exceptions: Lienzo board moves without move groups». | Accepted (sign-off pending) |
| F-116 | major | A whole-library selection failed after the first round. | R1 acc | `f1c6a73`; `testWholeLibrarySelectionSurvivesRoundsBothWays` | Resolved |
| F-117 | major | A selected parent board arrived without its hierarchy (`parent=null`) on Swift and Kotlin receivers. Carlos saw the same on devices. | R1 sim, CN | `22decac` (`testSelectedParentArrivesWithItsSubtreeChildFirst`, `testSelectedParentArrivesWithItsSubtreeParentFirst`), `9c598aa` (`testChildKeepsItsParentWhenTheGrantActivatesAfterARestart`, `testChildKeepsItsParentWhenTheStatusScreenReadsTheFeedBeforeTheCapture`) | Resolved |
| F-118 | major | Sync writes appeared as an AI agent, with a raw pin prefix and «Deshacer todo». | R1 sim | `8b0cae3`; `testSyncedEditsAreNotAgentWritesOnRestrictedBoards` | Resolved |
| F-119 | major | A board move between two visible parents left the child in CONFLICT for good. | R2 adp | `36a3aa4`; `testMoveBetweenVisibleParentsOnTheReceiverCommits`, `testMoveBetweenVisibleParentsOnTheSenderCommits` | Resolved |
| F-120 | major | After sync was enabled on an existing library, the status never reached «Al día» (generation 0). | R2 sim | `f9e4640`, `87ab0bd`; `testFirstSyncWithoutEditsIsUpToDate`, `testALibraryAtGenerationZeroHasNoPendingChangesAfterItsFirstCapture` | Resolved |
| F-121 | major | Moving a child into an unselected parent produced no `exit` manifest and no «salió de la selección» notice. | R5 sim | `a5e0a28`; `testMoveBackIntoTheSharedSubtreeAfterAScopeExit`, plus the harness scope-exit check | Resolved |
| F-122 | major | A remote board delete trashed every local descendant, including concurrent work. | R1 adp, R3 adp | `c476d34`; `testRemoteParentDeleteSparesAChildWithConcurrentWork` | Resolved |
| F-123 | major | Link and video cards were missing from the shared sync fixture. | R5 acc | `e02c8fe` | Resolved |
| F-124 | major | In a child-only grant, the peer's redacted null parent detaches the board on the device that owns it, while the old parent keeps its ownership card. | R6 adp | `98cf3d5` (merged at `a5149ed`): the owner keeps its placement when a peer sends a redacted null parent | Resolved |
| F-125 | minor | An acknowledgment could precede a durable commit (`synchronous=NORMAL`). | R2 eng | `d0af392`, `b5496e8`; `testSyncMakesCommitsDurable`, `testTheSyncConnectionIsDurableBeforeAcknowledging` | Resolved |
| F-126 | minor | `readObject` loaded the whole asset for every 256 KiB chunk. | R2 adp | `d74cbba` | Resolved |
| F-127 | minor | `lienzo_sync_objects` is never collected. | notes (fix-2) | — | Open |
| F-128 | minor | The exporter dropped image fields when the asset file was missing. | R2 adp | `ece5d14`; `testBoardWithAMissingAssetFileWaitsInsteadOfDroppingTheImage` | Resolved |
| F-129 | minor | A board deferred for a missing asset is left out of `changes()`, so the status can read «Al día». | notes (fix-2, fixA) | Needs a `SyncChangeFeed` contract change. | Open |
| F-130 | minor | Unapproved agent renames reached the peer in ROOTS titles. | R5 adp | `49363ce`; `testRootsNeverDiscloseAPendingAgentBatch` | Resolved |
| F-131 | minor | Kotlin twins were missing for the source-only move, the restart activation, the harness move-out and the agent-write tests. | R3 suites, R5 acc | `66973b0`, `a5e0a28`, `e02c8fe` | Resolved |
| F-132 | minor | The «Neither» visibility row of a board move is untested. | R6 acc | `b6d8ba0` (merged at `a5149ed`) | Resolved |
| F-133 | minor | Resolving a review with «keep remote» does not check for a pending agent batch. | notes (fix-1) | — | Open |
| F-134 | minor | On Android, «Fuera de la selección» was never filled. | R1 ui, R1 acc | `06cc4ea`; `testReferencedBoardOutsideTheSelectionIsOutOfSelection` | Resolved |
| F-135 | minor | The Android «Fuera de la selección» card has no «Ampliar selección» action. | R3 ui, R6 ui | `41a20ab` (merged at `a5149ed`): «Ampliar selección» on out-of-selection board and ref cards | Resolved |
| F-136 | minor | Lienzo Android counted «documentos» instead of «tableros». | R3 ui, R5 ui | `264c12b` | Resolved |
| F-137 | minor | Lienzo Android: the tab says «Dispositivos» where every other surface says «Mis dispositivos». There is no «Este dispositivo» row with free space, and the `SyncServices` KDoc is stale. | R1 ui, R3 ui, R6 ui | `4271530` (merged at `a5149ed`) fixed the stale `SyncServices` KDoc. The tab label and the «Este dispositivo» row remain. | Open |
| F-138 | minor | The iPad sidebar overlapped with the keyboard up or a long board list. | R2 sim, R5 sim | `fa91b2a`. Not checked visually. | Resolved |

## UI

| ID | Sev. | Finding | Found in | Resolution | Status |
| --- | --- | --- | --- | --- | --- |
| F-139 | blocker | The Apple controller never filled reviews, trash, synced documents, «Fuera de la selección» or detached copies, and resolve and restore did nothing. | R1 ui | `44d0907`; `testTrashReviewsAndSyncedComeFromTheLedgers` | Resolved |
| F-140 | major | After QR pairing on real Android and iPad devices, both sides could propose a selection. The flow needs a single proposer. | CN | `e86fd32`, `1bff8ab`, `5160d06`; `testOnlyTheQRSideProposesAndTheScannerApprovesTheExactSelection`, `testCodePairingTheDialedScreenProposes`, `aPeersProposalIsApprovedAsAWhole` | Resolved |
| F-141 | major | Android had no «Editar» or «Elegir contenido» on the device page. | R1 ui | `fee8bd7`, `45f1678`; `aPairWithNothingGrantedChoosesContentAndAGrantCanBeEdited` | Resolved |
| F-142 | major | Neither controller reported unreachable or pending devices, so offline peers read «Al día». | R1 ui, R1 acc | `afe1983`; `testStatusIsPendingOrUnreachableUnlessARoundConfirmedIt` | Resolved |
| F-143 | major | The capacity disclosure made up the peer's free space. | R1 ui, R1 sim | `f3fbc65`; `testLibraryRootIsSelectableAndPeerSpaceStaysUnknown` | Resolved |
| F-144 | major | The whole-library selection was not offered for content this device sends. | R1 ui | `f3fbc65`; `libraryRootsReadAsTheWholeLibraryAndTheQrShowsItsDeadline` | Resolved |
| F-145 | major | No app showed the duplicates preview before linking. | R1 acc, R2 acc | `dec6e6d`; `testPossibleDuplicatesArePreviewedAndLinkedOnlyWhenChosen`. Follow-up in F-165. | Resolved |
| F-146 | major | The receiver could not block a download that does not fit, because ROOTS carried no sizes. A low-space run ended without «Sin espacio». | R2 acc, R2 sim | `ee08171`; `testADownloadThatDoesNotFitCannotBeApprovedUntilTheSelectionShrinks` | Resolved |
| F-147 | major | Approving a peer's expanded proposal on an already synced pair did not open the confirmation, and the proposal stayed. | R3 sim, R3 acc | Superseded by the read-only approval (`e86fd32`, `1bff8ab`). `test_waitForThePeerThenApproveItsProposalAsAWhole` compiles but has not run. | Resolved (not rerun on simulators) |
| F-148 | major | Narrowing a folder grant to some of its documents shows «Guardar» with no confirmation. The controllers decide narrowing by root-ID subset, so it does not take effect at once. | R3 ui | — | Open |
| F-149 | major | Android «Qué sincronizar» does not apply the tree rules. Rows are drawn in list order, so children can appear under the wrong parent, and a toggle flips only one item. | R3 sim, R4 ui | — | Open |
| F-150 | major | Unsupported-type and per-plan NO_SPACE rejections never reach the UI, so a device can show «Al día» while a document is blocked. | R3 acc, R6 acc | `a9d5d3c` (merged at `32da870`): a document rejected per plan is named on both sides instead of «Al día» | Resolved |
| F-151 | minor | A denied permission hid the device list and «Desactivar sincronización», on the main screen and in the sidebars. | R1 ui, R2 ui | `853ae24`, `fe0ef20`; `testPermissionDeniedKeepsTheScreensAndCodePairingIsOffForRealControllers`. For the Android drawer see F-108. | Resolved |
| F-152 | minor | The Android QR analyzer stopped after a foreign QR. A device without a camera showed a blank preview, and «Restaurar» announced success before the restore. | R1 ui, R2 ui | `fee8bd7`, `ecd7968` | Resolved |
| F-153 | minor | The status page named no scope and listed no documents. After an offer the sender read «Sin acceso a documentos», and the review baseline came from the draft, not the grant. | R2 ui, R2 sim | `fe0ef20`, `860a732`; `testStatusNamesTheScopeAndTheCompletion`, `testStatusShowsTheOfferTheScopeAndARemoteRevocation`, `testAPeerProposalAndADraftBeyondTheGrantAreReviewed` | Resolved |
| F-154 | minor | The checkboxes of a peer's proposal on Apple looked interactive but did nothing, and the receiver saw only a passive notice. | R1 sim, R3 ui, R4 ui | `1bff8ab` (read-only approval) | Resolved |
| F-155 | minor | The iPad advertises the fixed name «iPad», so two iPads cannot be told apart. | R1 sim, R2 ui, R6 ui | `860a732` matches reviews by pin and numbers repeated names (`testRepeatedNamesAreNumberedInPairingOrder`). The fixed name remains. | Open |
| F-156 | minor | «Revisar versiones» shows «Hora desconocida», and Android trash items never name the device that deleted them. | R1 ui, R5 sim | Needs time fields in `SyncReviewPreview`, a contract change. | Open |
| F-157 | minor | «Reintentar» reads the status before the retry round runs, on Apple and Android. | R4 ui | — | Open |
| F-158 | minor | Apple and Android word the same states differently (pending detail, selection headers, consent and pairing labels, the deficit line, the footer), against ui/README «Textos comunes». | R1 ui, R2 ui, R3 ui, R4 ui, R5 ui, R6 ui | `4d3c8d6`, `fee8bd7`, then `eefc58b`, `b67bd7d`, `6a0f305` (merged at `32da870`): Android uses Apple's words for the status detail, sidebar, pairing, consent, selection and the deficit line, pinned in `SyncTextTest` | Resolved |
| F-159 | minor | Accessibility: TalkBack reads the Android SAS code as numbers, and headings and button roles are missing. The Apple SAS font does not scale. | R1 ui, R2 ui, R4 ui, R6 ui | `853ae24`, `fee8bd7`, then `e84367e` (merged at `32da870`): the Apple SAS code scales with Dynamic Type, TalkBack reads it digit by digit (`SyncText.spokenCode`), «Papelera» is a heading and device rows have `Role.Button` | Resolved |
| F-160 | minor | Apple «Revisar versiones» keeps the previous review's choice when another review opens. | R6 ui | `a479d20` (merged at `32da870`): each review starts at «Conservar ambas» | Resolved |
| F-161 | minor | Android «Olvidar dispositivo» returns to the device list, where Apple and ui/README return to pairing. | R6 ui | `3368cbc` (merged at `32da870`): Android returns to pairing after «Olvidar dispositivo», like Apple and ui/README | Resolved |
| F-162 | minor | The Android status action row overflows on phones, and the library top bar stays on the sync screens. | R3 sim, R5 sim | — | Open |
| F-163 | minor | The Lienzo status page hides a board that has child boards. | R3 sim | — | Open |
| F-164 | minor | In «Editar», «Recibir de» items show 0 bytes. A device short of space can only reject a read-only proposal. | R5 sim | — | Open |
| F-165 | minor | Linking a previewed duplicate does not open «Revisar versiones» on the next round. | notes (fix-2), R3 acc, R5 acc | — | Open |
| F-166 | minor | An already paired peer that cannot be reached always reads «notFound». No text explains network isolation or says that pending changes are kept (PRD «Phone hotspot»). | R1 acc, R5 acc, R6 acc | `ee81737` (merged at `32da870`) says that pending changes are kept when a paired device is not found. No text explains network isolation yet. | Open |
| F-167 | minor | The waiting side's 5 s rounds have no time limit, and a decline carries no wire NO_SPACE reason. | notes (fixA, fix-2) | — | Open |
| F-168 | minor | The iPad scanner does not ask for camera access before first use, and it starts scanning before the view is in a window. | R1 ui, R3 ui, R5 ui | Needs a physical iPad. | Blocked |
| F-169 | minor | `SyncController.kt` was duplicated in both Android apps. | R1 acc | `e0c3ae9` | Resolved |

## Simulator harness and environment

| ID | Sev. | Finding | Found in | Resolution | Status |
| --- | --- | --- | --- | --- | --- |
| F-170 | blocker | Emulator boot failed under the macOS bash 3.2, and a second emulator could not start next to a writable one. | R1 sim | `eff5b15`, `3973460`; `test_writable_boot_with_an_empty_extra_array`, `test_two_emulators_both_boot_read_only` | Resolved |
| F-171 | blocker | One platform's preparation failure blocked every platform, and a run in which nothing ran exited 0. | R1 sim | `3973460`; `test_an_android_failure_blocks_android_only`, `test_every_check_blocked_exits_non_zero` | Resolved |
| F-172 | blocker | Mac and simulator pairs used code pairing, which Apple refused. | R1 sim, R1 acc | `3ea8fb4` (QR for every pair), then `6334c28` (`test_code_pairing_pairs_the_bonjour_sides`) | Resolved |
| F-173 | blocker | The Apple confirm and accept steps waited for controls that the QR flow never shows. | R1 sim | `672538f`, `b658838`; `test_accept_reads_capacity_screenshots_and_waits_for_an_active_grant` | Resolved |
| F-174 | blocker | The Debug Mac apps need Local Network permission, so unattended mac-* pairs cannot run. Carlos hit the same on his Mac. | R1 sim, R2 sim, R3 sim, R6 acc, CN | `04205a3` (preflight with instructions), `d7679b7` (`make -C sync e2e-local-network`) | Blocked (Carlos grants Local Network once) |
| F-175 | major | The macOS QR side exposed no payload to the harness. | R1 sim | `672538f` (Debug-only payload element). No Mac pair has passed since. | Resolved |
| F-176 | major | The zero-document-bytes check was always blocked: no session logged its byte counts. | R1 sim, R1 acc | `9223ca4` | Resolved |
| F-177 | major | The harness drove Android through `SyncService`, never through the Compose screens. | R1 sim, R2 sim | `7d3c46a` | Resolved |
| F-178 | major | The harness lacks PRD scenarios. | R1 sim, R2 sim, R3 sim, R3 acc, R5 sim, R6 acc | `7627d5d`, `c51c9b0`, `8177c48`, then fix round 2 (harness): `189d6ff` chooses a version in «Revisar versiones» and checks both libraries and a restart, `c139477` drives Libreta folders, placement and delete → Papelera → restore, `31467a2` restarts Android sides from the orchestrator, `b2cfc59` adds the opt-in chain `chain-ipad-ipad-mac` (A → B → C then C → A). Covered by the fake-world selftest; not yet run on simulators (F-179) | Resolved |
| F-179 | major | There is no complete simulator and emulator run at the current code, and no Mac pair has ever passed. | R2 acc, R3 acc, R5 acc, R6 acc | A rerun at `7bb29e7` is pending. On 2026-12-17 (fix round 2) the Debug Libreta Mac app's Local Network decision still read «denied» (`make -C sync e2e-local-network`), so Libreta mac-ipad and mac-android stay blocked until Carlos allows it. | Open |
| F-180 | major | Cloned emulators shared one sync identity. | R2 sim | `12f825a`; `test_install_uninstalls_first_so_clones_get_their_own_identity` | Resolved |
| F-181 | major | The Apple accept step reported success when approval was blocked or produced an empty grant. Autocorrection could mangle the injected QR. | R2 sim | `b658838`; `test_a_blocked_approval_on_b_is_reported_not_passed`, `test_qr_hook_field_has_no_autocorrection_or_smart_punctuation` | Resolved |
| F-182 | major | The Apple driver did not scroll to off-screen controls (iPad revoke). It did not read Mac read-only approval rows as selected, and it misread capacity readiness. | R5 sim | `de07e4b`; `testCapacityLineReadinessIsReadFromItsText`. Not rerun. | Resolved |
| F-183 | major | A blocked big-PDF offer left a stale draft for the next offer. | R5 sim | `6db796c`; `test_a_blocked_big_pdf_is_reduced_and_the_direction_goes_on` | Resolved |
| F-184 | major | adb calls had no timeout. Debug-level device logs filled the disk, and nohup failed without a console. | R5 sim | `47003f2`, `28b510e`, `f89a135`; `test_run_as_exec_out_and_forward_are_bounded`, `test_prune_keeps_the_newest_runs_and_never_the_current_one`, `test_boot_starts_the_emulator_without_a_console` | Resolved |
| F-185 | minor | Several harness defects: an unconditional sync after a revoke, a failed check that aborted the scenario, a stale Android «Al día» wait, orphans and a stale lock after SIGINT, and an endpoint hook that replaced the device's own endpoints. | R1 sim, R2 sim | `8155348`, `0858c06`, `8c1f61a`, `ead82b7`; `test_a_failed_verification_does_not_stop_the_later_checks`, `test_an_interrupted_run_reports_and_exits_130`, `test_each_side_advertises_how_the_other_reaches_it` | Resolved |
| F-186 | minor | The Apple driver's `saveSelection` waits 10 s for a missing confirmation sheet and then continues silently. | R3 sim | — | Open |
| F-187 | minor | Orphaned `xctest` processes kept running, because `swift test` had no deadline. | R5 suites | `1e49f5b`; `test_a_hung_command_and_its_children_end_at_the_deadline` | Resolved |
| F-188 | minor | Untracked e2e screenshots blocked `review-step.sh`, and the Libreta conformance order hid the interop layer. | R2 acc, R2 suites | `cdcfd1a`, `2d975c1`, `de2227e` | Resolved |
| F-189 | minor | In Libreta `sync-layers`, the second `:sync:test` run overwrites the interop report with skipped tests. | R3 suites | `0ffd6bf` (fix round 2, harness): CLI-less `:sync:test` runs leave `SyncInteropTest` out, and `sync-interop` keeps its checked report in `android/sync/build/sync-interop`; `make-check` guards both | Resolved |
| F-190 | minor | XCUITests, iPad UI tests and Android instrumentation compile but did not run in the review rounds, because the GUI lock and the emulators were taken. | R2 ui, R3 acc, R6 ui | — | Blocked |
| F-191 | minor | Host resources: an out-of-memory dialog covered Mac screenshots, and each emulator pair needs about 6.5 GB free. | R5 sim, notes (fixA) | `28b510e` adds a free-space preflight. | Blocked |

## Acceptance and PRD coverage

| ID | Sev. | Finding | Found in | Resolution | Status |
| --- | --- | --- | --- | --- | --- |
| F-192 | major | No automated test runs a real app adapter through concurrent edits, a durable review, a restart and a resolution. | R3 acc | Partly covered by `LibretaSyncReviewTests.testOfflineReviewAcrossRestartAndKeepBoth`, Lienzo `testOfflineReviewSurvivesRestartAndKeepBothGivesValidSeparateBoards` and the e2e step in `8177c48` (Apple). Choosing a version end to end and an Android restart are missing. | Open |
| F-193 | minor | The WIRE pre-release cross-language round trips are incomplete. | R1 acc, R3 acc, R5 acc, R6 acc | `0a50528` (Lienzo unsupported type, hidden parent, scope exit), `8a2d9b7` (Libreta unsupported type). Still missing: a Libreta hidden parent and an interrupted move, Swift ↔ Kotlin. | Open |
| F-194 | minor | The two accepted exceptions in REVIEW.md still await Carlos's sign-off. | R6 acc | — | Open |
| F-195 | minor | Docs went stale after the fix rounds (SPECs, manual guide, docs/README.md, e2e README). | R1 acc, R2 acc, R3 acc, R5 acc, R6 acc | `0514d4b`, `8516241`, `1e81164`, `179f4b6`, `6d32d3f`; `aabe6cc` (merged at `32da870`) fixed scenario 9 of MANUAL-DEVICE-TESTS.md. «Known gaps» still says staged objects are read whole, although only manifests are since `6032968`. | Open |
| F-196 | major | Physical-device checks: phone hotspot, a network without internet, real low disk, camera QR, mDNS and NSD between devices, client-isolating networks, the local-network prompt, and code comparison between two devices, especially Mac ↔ Mac. | notes (every wave), R6 acc | [MANUAL-DEVICE-TESTS.md](MANUAL-DEVICE-TESTS.md) | Blocked |

## Test flakiness

| ID | Sev. | Finding | Found in | Resolution | Status |
| --- | --- | --- | --- | --- | --- |
| F-197 | major | Under load, `SyncControllerTests.testPairSelectSyncPauseAndForget` times out, or fails on the last session line, which is a later zero-byte round. | R1 eng, R1 acc, notes (fix-2, fix1), R6 adp | `5a2cf45` removed one deadlock (`testMemoryDiscoveryNeverDeliversOnTheCallersStack`). It still fails under load. | Open |
| F-198 | major | `OutboxTests.testBothSidesWithLongPlanListsStillConverge` runs about 56 s against a 60 s watchdog, so `make -C sync test` fails. Moving 4,800 small objects through the Swift engine takes about a minute. | R6 eng, R6 sec | No code change. In the fix-1 verification at `aeaeaa3` the test took about 22 s under load against its 60 s watchdog, and `make -C sync swift-test` passed. The Swift engine is still slow on 4,800 small objects | Mitigated |
| F-199 | minor | Kotlin `SyncControllerTest.codePairingShowsTheSameCodeAndPairsOnlyWhenBothConfirm` times out under load: `Thread.sleep` blocks inside `runBlocking`. | R6 eng | `1932e25` (merged at `1d88217`): the Kotlin test waits up to 20 s like its Swift twin. The root cause was not reproduced | Resolved |
| F-200 | minor | Kotlin `SyncControllerTest.qrPairingTrustsBothPinsAndOffersAnEmptySelection` and `LifecycleTest.manualSyncWhilePausedRunsExactlyOneRoundWithTheNamedPeerAndStaysPaused` failed under load. | notes (fix-2), R3 eng | — | Open |
| F-201 | minor | `SyncControllerTests.testStatusShowsTheOfferTheScopeAndARemoteRevocation` and `testADivergentRoundOpensReviewsOnBothDevices` timed out under load. | notes (fix-2), R5 acc | `bb258b3` (QR window race), `6b8ab61` (duplicate connection) | Resolved |
| F-202 | minor | Kotlin `PairingTest.pairOverTlsThenSessionWithoutPromptsAndForgetRequiresNewPairing` was flaky. | R1 sec | `4a0939b` accepts either form of the refusal after forget. | Resolved |
| F-203 | minor | Lienzo `ImageURLPasteTests.test_unreachableHostIsAskedOnceForTheWholePaste` was flaky. | R1 suites, R1 acc | `5432e84` | Resolved |
| F-204 | minor | Under load, Libreta `PerformanceTests.test_2000StrokePage_loadsAndDecodesFast` and the `InkPerformanceTests` thresholds failed. | notes (fix-2), R3 adp, R5 suites | `1bebbf6` measures `PerformanceTests` again before failing. `InkPerformanceTests` is unchanged. | Open |
| F-205 | minor | `:net:test` hung for 10 minutes: two engines advertising at once deadlocked through the in-memory LAN. | notes (fix-1) | `b0fc1ee`, `5a2cf45` | Resolved |
| F-206 | minor | `FrameTests.test_wireVectorsAreVerbatim` and `AdmissionTests.test_appAllowlistsAdmitThemselves` failed in reviewers' scratch copies. | R5 acc, R6 sec | The copies left out `docs/` and `libreta/conformance`. The tests pass in the repository. | Rejected |
| F-207 | minor | Libreta Swift `AssetExchangeTests` (HEIC encode precondition) and Kotlin `CoreTest.otherFormatsAndLargeImagesAreReencoded` (JVM abort) fail in the fixer's environment, and also at the base commit. | notes (fix1) | Check on Carlos's machine. | Blocked |

## Open items

Grouped by severity. Each row above says what remains. Blocked entries (F-018, F-019, F-168, F-174, F-190, F-191, F-196, F-207) are not repeated here.

Major:

- F-014: a deletion of a document the receiver never held is still applied and listed in the Papelera.
- F-055: Kotlin code pairing does not serialize the initiator and responder sessions.
- F-095: Libreta concurrent folder moves that form a cycle fail every round and open no review.
- F-096: Libreta Android photo capture fails because CAMERA is declared but never requested.
- F-148: narrowing a folder grant to some of its documents is neither confirmed nor immediate.
- F-149: Android «Qué sincronizar» does not apply the tree rules.
- F-179: no complete e2e run at the current code, and no Mac pair has ever passed.
- F-192: no real-adapter test runs a review across a restart through to its resolution.
- F-197: `testPairSelectSyncPauseAndForget` is still flaky under load.

Minor, engine and protocol: F-024 (the resume path adopts the stored roots), F-035 (round trips and fsync per frame), F-036 (deferred-apply code and `keep_deleted`), F-037 (interop peers run a fake exchange), F-038 (codec edge cases), F-039 (a cycle through the target head is missed).

Minor, security and pairing: F-058 (Kotlin handshake deadline and the global lockout), F-059 (responder slot held by a stalled connection), F-060 (Kotlin blocking reads ignore pairing deadlines), F-061 (SAS code depends on the locale), F-062 (SPKI pin disclosed to probers), F-069 (QR endpoint not filtered to local addresses), F-075 (ad-hoc signed Mac apps and keychain prompts), F-077 (a dial completes after pause), F-078 (a private-range address remains in `lienzo/README.md`), F-080 (a pin mismatch reads as «not found»), F-081 (`SyncFileKeyStorage` read errors), F-082 (stale `codeFeature` comment).

Minor, Libreta: F-102 (`exit` handled as delete), F-103 (review inputs kept), F-104 (expensive `roots()`), F-105 (a third peer's library grant moves a notebook to the root), F-106 (`markScopeChange` generation), F-108 (Android drawer devices and free space), F-109 (Papelera heading), F-110 (blank Apple Papelera), F-111 (stale `project.yml` comment).

Minor, Lienzo: F-127 (`lienzo_sync_objects` never collected), F-129 (a deferred board missing from `changes()`), F-133 (keep remote ignores pending agent batches), F-137 (Android tab label, «Este dispositivo» row, KDoc).

Minor, UI: F-155 (fixed iPad name), F-156 (review edit times), F-157 («Reintentar» checks too early), F-162 (Android action row and top bar), F-163 (Lienzo status hides boards with children), F-164 (zero sizes in «Editar», reject-only when short of space), F-165 (linking a duplicate opens no review), F-166 (no network-isolation explanation for paired peers), F-167 (no limit on waiting rounds, no NO_SPACE reason).

Minor, harness, acceptance and tests: F-186 (`saveSelection` ignores a missing sheet), F-193 (Libreta hidden-parent and interrupted-move round trips), F-194 (sign-off on the accepted exceptions), F-195 (stale MANUAL-DEVICE-TESTS lines), F-200 (Kotlin tests flaky under load), F-204 (`InkPerformanceTests` thresholds).

## Physical-device checks for Carlos

Device-only checks are in [MANUAL-DEVICE-TESTS.md](MANUAL-DEVICE-TESTS.md). Physical devices also unblock F-018, F-019, F-168 and F-196, and Carlos's Local Network grant unblocks F-174. Report the results under «Manual device runs» in [CHANGES.md](CHANGES.md), as the guide describes.
