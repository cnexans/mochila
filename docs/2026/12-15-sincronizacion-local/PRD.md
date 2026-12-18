# Sync my devices · Lienzo and Libreta

Proposal · 2026-12-15 · [Protocol](RFC.md) · [History](CHANGES.md)

[Libreta prototype](ui/Libreta.html) · [Lienzo prototype](ui/Lienzo.html) · [Review scenarios](ui/README.md)

## Outcome

A student annotates a PDF on an iPad in class, opens Libreta on a Mac at home and keeps writing. Later the Android tablet catches up through the Mac while the iPad is off. The student never exports a file, signs in or chooses which device is authoritative.

The same experience applies to Lienzo boards. Each device keeps an editable offline copy of its selection. Sync is for one person's devices. Sharing with other people, live coediting, internet relays, cloud backup and continuous background execution are outside scope.

## First use

1. Enable local networking separately in each app. Until consent, sync stays silent. Open «Mis dispositivos → Vincular dispositivo» in the same app on both devices. Connect to the same LAN or phone hotspot. Internet access is optional.
2. Scan a QR or compare the displayed code on both screens. Approve both ends. A remembered device may be recognizable in the other Mochila app where supported. Each app requires its own permission.
3. Choose what this device will keep. Show the incoming and outgoing selections, estimated download and available space before the initial exchange. Start with nothing selected. Both screens approve one selection for this pair. Edits return automatically. Either side can revoke access immediately. Expanding access requires both approvals again.
4. Show «Sincronizando» with progress, then «Al día con Mac» and the last successful encounter. Unreachable devices retain their own last contact time. Never claim every device is current based on a single encounter.

| Selection | Libreta | Lienzo |
| --- | --- | --- |
| Document | One notebook including pages and media | One board with cards, connections and media |
| Folder | Folder and its entire subtree | Parent board and its entire subtree |
| Library | All current and future notebooks and folders | All current and future boards |

A board selected alone may contain a reference to an unselected child. Show «Fuera de la selección» with an option to extend the selection. Never fetch the child silently. Nested selections count once.

## Daily behavior

- **Automatic after opt-in.** While both apps are open, discover trusted devices on launch, foreground entry, network recovery and after saved edits settle. «Sincronizar ahora» always allows a specific peer and retries pending changes. If discovery fails, offer a direct local QR connection. Explain permission denial and network isolation separately.
- **Independent selections.** The Mac may hold everything, the iPad one course and Android two documents. New descendants, renames and moves inside a selected tree propagate automatically. Moving out stops future updates on devices that lose coverage. Keep their local copy detached with a notice. Deselecting never deletes remote data.
- **Two-way edits.** Show pending changes offline. Enable offline comparison only after both versions are saved locally. Merge independent pages or cards only when the result can be verified. For ambiguity show «Revisar versiones» with device, preview and change summary. Offer either version or both. Deferring preserves both and lets unrelated documents sync.
- **Deletion and recovery.** Move synchronized deletions to «Papelera» on each device for 30 days from local receipt. A concurrent edit requires review. Restoring syncs the recovered document. Explain the affected subtree before deleting a container.
- **Control.** «Pausar» stops discovery and automatic sessions. An explicit manual request permits one foreground round and leaves pause enabled. «Olvidar dispositivo» disconnects the peer and clears its local authorization. Previously received content remains available. A lost device cannot be wiped remotely. Revocation on disconnected peers requires local action there.

## Before the first transfer

Show download, peak required space and available storage per device. If either lacks space, identify it, show the deficit and keep the selection editable. Recheck after reducing the selection. Start only when both are ready. On a move outside selection keep the local copy without revealing the private destination.

## Acceptance scenarios

| Scenario | Required result |
| --- | --- |
| Different libraries | Approve one notebook, edit on iPad and see changes return to Mac. Revoke from either end. Further edits stay local |
| Offline conflict | Capture both versions, disconnect, restart, resolve offline and reconnect. Retry creates no extra copy |
| Adapter compatibility | Each platform reads the other’s records. Unsupported structural types block the affected document before commit |
| Consent and pause | Zero sync traffic before consent, in background and while paused except during an explicit foreground round |
| Board move | Replay reordered parts for every visibility combination. No private destination disclosure, duplicate parent or orphan card |
| Temporary storage | With 60 MB free, block a 50 MB download requiring 70 MB peak. Reduce selection and retry |
| Two platforms, internet disconnected | Pair, sync in both directions, reopen editable content offline and repeat with zero document bytes |
| Phone hotspot | Test host to client and client to client. When local traffic is blocked, explain how to switch networks without losing queued work |
| Existing libraries | Preserve unrelated items and same-title documents. Preview possible duplicates before linking |
| A → B → C, then C → A | Converge without a primary device, repeated imports or a sync loop |
| One pen stroke on a 200 MB PDF | Transfer changed records without retransmitting a stored PDF |
| Concurrent edits or edit versus delete | Merge proven independent edits if supported. Otherwise retain both for review |
| Cancellation, low storage or crash | Reopen the previous valid document or the fully committed new one. Retry without duplicates |
| App or scope unauthorized | No document names, previews or assets outside the approved selection |

Board move note (2026-12-17): moves are delivered as separate parts, not as one group transaction. Reordered and interrupted parts converge with no destination disclosure, duplicate parent or orphan card, and a board that leaves the selection arrives as a scope exit. The missing group commit is an accepted exception pending Carlos's sign-off ([REVIEW «Lienzo board moves without move groups»](REVIEW.md#lienzo-board-moves-without-move-groups--fix-round-1-2026-12-17)).

Validate macOS, iPad and Android in every platform pairing and both directions. Automatic discovery, cross-app recognition and safe merging require prototype results. Manual sync, per-app pairing and preserving both versions are the respective fallbacks. A manual button cannot overcome a network that blocks peer traffic.

## Release 0.2.0 — core sync scope

Agreed with Carlos on 2026-12-18. Release 0.2.0 ships when the items below work for Libreta and Lienzo on the macOS app, iPad and Android. They cover every pairing (Mac–iPad, Mac–Android, iPad–iPad, iPad–Android, Android–Android), and in each pairing either device can be the proposer.

| # | Requirement |
| --- | --- |
| C1 | Sync is enabled with consent on both devices |
| C2 | Devices pair by QR and by code (SAS) |
| C3 | The proposer picks what to sync. In Libreta that is a notebook and a folder with a nested folder; in Lienzo, a board with a child board. The other device shows the waiting state and then approves, and sync starts on its own |
| C4 | Content arrives intact. Libreta: pages, strokes and the PDF background. Lienzo: cards, columns, connections, images and the board hierarchy |
| C5 | Edits return: an edit on the receiver reaches the proposer, and an edit on the proposer reaches the receiver |
| C6 | After both apps restart, the devices are still paired and edits still sync |
| C7 | Status is truthful: «Sincronizando», then «Al día con …». The app never shows «Al día» while something failed |
| C8 | Existing app features do not regress, for example Libreta Android camera capture (F-096), manual import and export, backup and the Lecturas suites |

Everything else is post-0.2.0 backlog tracked in [FINDINGS.md](FINDINGS.md). That includes conflict-review edge cases, Papelera details, board moves across selections, multi-hop sync, low disk space, polish and wording.

## Compatibility requirement

Every new Lienzo card or Libreta element must ship with bidirectional sync support on Apple and Android. If a selected document needs an unsupported type, show «Actualizá la app para sincronizar este documento», preserve both local versions and retry after upgrade. Other documents continue normally. Never silently omit, flatten or replace an unknown element.
