# RFC · Serverless synchronization of personal Mochila devices

Proposal · 2026-12-15 · [Product requirements](PRD.md) · [History](CHANGES.md)

## Architecture

Each installation owns its SQLite library. Two authorized instances of the same app exchange committed revisions directly over a LAN, including a phone hotspot when peers can reach each other. A temporary listener runs inside the app. No account, registration, hosted discovery, relay, central clock or elected primary is required. Devices need overlapping availability for each hop. A device can forward only data it holds and is permitted to exchange.

The shared module owns discovery, pairing, sessions, revision comparison, selection and blob transfer. Implement once in Swift for Apple targets and once in Kotlin for Android. Both run the same conformance fixtures. App adapters enumerate roots, capture immutable changes, resolve references, validate merges and commit local transactions. This proposal leaves native file formats and manual exchange intact. Lecturas may adopt an adapter later.

## Connection lifecycle

1. While pairing or automatic sync is active in the foreground, advertise a rotating random alias and temporary TCP port with [DNS-SD](https://www.rfc-editor.org/rfc/rfc6763) over [multicast DNS](https://www.rfc-editor.org/rfc/rfc6762). Provisional service `_mochila._tcp` exposes only major version and app. Other LAN users can infer app presence. Stop on pause or background entry. Unknown peers may pair only during an explicit two-minute window.
2. Use [TLS 1.3](https://www.rfc-editor.org/rfc/rfc8446) with mutual proof of key possession, early data disabled and installation keys in platform secure storage. Pin the peer key per app. Until verified, exchange only pairing data. Never accept a changed key silently.
3. QR pairing conveys a local endpoint, listener key fingerprint and random single-use challenge. Check the pin before returning the challenge over TLS. Require approval on both screens. For devices without cameras, use a reviewed short authentication string protocol bound to both keys and the session transcript. Confirm matching codes on both devices, rate-limit failures and expire the session. Selection of a vetted implementation and active interception tests gate code pairing. Decision 2026-12-17 (Carlos): code pairing ships enabled on Apple and Android without active interception tests. The session channel is TLS 1.3 with mutual authentication and SPKI pinning, and the residual risk of an untested active relay during code comparison is accepted ([review](REVIEW.md#code-pairing-gate)).
4. Keep private keys app-specific. Where platform support permits, a shared device identity can attest a second app key after local approval. Never inherit document grants. Otherwise repeat pairing per app. Revoke locally by closing sessions and dropping pins and grants. Every direct pair must authorize independently.
5. Trigger a round on foreground entry, discovery, reconnection, manual request or a short debounce after durable writes. Serialize rounds per pair and app. For simultaneous connections keep the one initiated by the lower fingerprint. Retry with bounded exponential backoff and jitter. Manual sync bypasses the delay. A QR with a local endpoint can bypass multicast failure. Never fall back to an internet path.

## Identity, scope and persistence

Use random UUIDs for installation, document, entity, operation and revision IDs. Persist wire-to-local mappings independent of native IDs. A revision stores parents, author, change kind and a digest of the immutable manifest. Local timestamps are for display only. Keep ancestry even after retiring old payloads. Do not infer ancestry from names, native IDs or hashes alone.

Persist per-peer app grants, inbound selection roots, last acknowledged heads, pending transfers and durable receipts. Track changes transactionally across UI, CLI, MCP, undo, restore and import. Ignore derived search indexes and cache writes. Assign a local generation on mutation. Export a consistent read at that generation. Receiving a revision preserves its ID, allowing onward propagation without creating an echo.

### Bilateral grants

Pairing authenticates a device. Each app starts with zero content access. Either peer may offer local roots. Only disclose the proposed IDs, titles and kinds to the authenticated peer. Both screens confirm the exact selection for this pair. One grant authorizes reading, editing, restoring and deleting those roots in both directions. Edits return without another subscription. Library scope unions both libraries after preview. Independent pairs A–B and B–C can cover different subsets. Onward transfer requires another approved grant.

Bind approvals to one immutable proposal and fresh UUID epoch. The lower fingerprint serializes concurrent proposals. Activate after both confirmations. Compare epochs before inventory on reconnect. A mismatch suspends transfer until reconciled. Expansion always requires both approvals. Either side may narrow or revoke immediately, invalidate the epoch, cancel affected work and notify the peer at the next authenticated encounter. Never wait for the other device to stop access. Cancelled proposals preserve the previous agreement except for revoked access. Forgotten peers must pair again.

 Expand library and recursive roots over current descendants, union explicit selections and deduplicate by logical ID. New children inherit recursive coverage. Explicit document selections follow moves within grants. Recheck authorization at commit and before every blob request.

A move carries old and new parent IDs only where visible. Send a scope exit without revealing a private destination when coverage ends. Preserve detached local content and require review of divergent edits on relink. A missing item in inventory never means deletion. First pairing of existing libraries keeps independent lineages separate. Require confirmation to link suspected duplicates and preserve both when no common base exists.

### Consent and lifecycle

Default off per app. Require consent before browsing, advertising, listening or exchanging data. Stop all four on pause, permission loss or background entry. Cancel retries and close connections. Preserve durable receipts and verified partial objects subject to grants. Recheck permission on foreground entry. A manual request while paused allows one foreground encounter with the specified trusted device and leaves pause enabled. If the other device is paused it must also start a manual encounter locally.

## Session protocol v1

The [wire contract](WIRE.md) specifies fields, version boundaries and test vectors.

Frames use a four-byte unsigned big-endian length including one kind byte. Kind 1 is UTF-8 JSON up to 64 KiB. Kind 2 is 1–262144 bytes of raw data for the current requested object. Stream one object at a time. Reject invalid lengths before allocation, duplicate keys, illegal transitions and unsupported major versions. Use lowercase UUIDs and hex SHA-256 digests. Counts are nonnegative integers up to 2^53−1. Every control message has a `type`. The TLS initiator sends its inventory first. Exchange both inventories and capacity decisions before streaming payloads in initiator-first order.

| Phase | Messages and required fields | Effect |
| --- | --- | --- |
| Negotiate | `HELLO(v,app,adapter,features,types,maxBytes)` | Require matching app and compatible adapter. Use only common features |
| Select | `ROOTS(entries)`, `SUBSCRIBE(epoch,roots)`, `SCOPE(epoch,state)` | Bind the round to the approved selection generation |
| Compare | `HEADS(entries)`, `HISTORY(doc,rev,parents,digest)` | Compare document heads and request missing ancestry via `WANT_HISTORY(doc,rev)` |
| Plan | `PLAN(id,doc,base,head,epoch,manifestHash,bytes,requiredTypes,mode)` | Bind operation to expected destination head, nullable for new content |
| Transfer | `WANT(hash,offset)`, `DATA(hash,offset,length)`, binary frames, `END(hash)` | Fetch manifest first, then missing authorized objects |
| Apply | `COMMITTED(id,doc,head,manifestHash)` or `CONFLICT(id,heads)` | Advance only acknowledged entries. Continue with independent documents |
| Finish | `DONE(epoch)` | Release snapshot and record peer status after both directions finish |

Paginate lists with a final boolean `last`. Head entries carry document ID, revision, kind and manifest digest. Stop if scope changes. Bound history traversal to 4096 records per document per round. Incomplete ancestry requires review. Abort on cycles or inconsistent revision digests. `ERROR(code,id)` reports incompatible schema, revoked access, stale base, insufficient space or validation failure. `CANCEL(id)` discards uncommitted work. Expire idle sessions after 120 seconds and retry from persisted state.

Example head advertisement for an edited notebook

```json
{"type":"HEADS","entries":[{"doc":"52adee8b-36dc-42f3-8b26-7602921dc9a4","rev":"25acdc99-4d91-425c-bf9b-417336160b21","kind":"update","digest":"35d7a97dfcc7e21e17ec3edbb0288296e26b69f92259c92fb7706fb7b9ac70de"}],"last":true}
```

## Mandatory type allowlist

Each adapter has a closed set of versioned wire IDs. The app namespace distinguishes `lienzo.image.v1` from `libreta.image.v1`. Never derive IDs from enum names or reuse retired IDs. Swift and Kotlin must map each native kind exhaustively without a default branch. Both test suites compare against the same per-app `conformance/sync-types.txt` and verify inverse lookup. A new type requires a reviewed entry, both codecs, dependency validation and bidirectional payload fixtures before release. Identifier registration alone cannot authorize a codec.

HELLO advertises only IDs with working encoders, decoders and validators. PLAN lists every type required by the resulting document, including unchanged records. Require the entire set to be supported by both peers before requesting objects. Recompute the set from validated records before applying any snapshot, delta, restore or merge. Reject missing, unknown, misdeclared or incompatible types with `ERROR(UNSUPPORTED_TYPE,id)`. Preserve the prior document and pending heads without acknowledgment. Continue independent plans and retry after capability changes. Apply peer grants and selection checks independently of type admission.

Test a new native enum case without a mapping (compilation must fail), duplicate IDs, cross-app IDs, future versions, false capability claims and a mixed document with one unsupported record. Assert no partial writes or acknowledgment and successful retry after upgrade.

## Space reservation

Before initial payload transfer, inventory authorized objects and deduplicate missing hashes per receiver across plans. Display download separately from peak additional local space. Peak equals missing staging bytes plus maximum concurrent scratch, extra final copies, journal growth and safety reserve. Count same-volume renames once. Existing files already reduce free space. Include archive costs. Unknown bounds block transfer until measured. Compare exact bytes locally and disclose only rounded totals and readiness to the approved peer.

Both receivers must be ready. Reserve locally and recheck before writing and committing. On NO_SPACE release reservations, preserve current content, offer smaller selections or retry and recompute estimates on both ends. Later rounds may defer individual plans. Never undo other durable commits.

## Incremental transfer and recovery

A manifest describes the root, schema version, parent revisions and a sorted list of logical entity IDs, kinds, sizes, hashes and dependencies. Hash exact immutable bytes. Forward those bytes unchanged. Define canonical serialization and golden vectors shared by Swift and Kotlin before enabling independently generated merge revisions. Separate binary assets from records. A pen stroke changes an element and its containing metadata. The existing PDF remains addressable by its digest.

Request only missing objects referenced by the authorized manifest. Never expose a general hash lookup. Resume a partial object only for the same digest and verified local prefix length. Verify the entire object before use. Enforce disk, decoded size, schema and reference limits. Stage assets privately, then recheck the destination generation, dirty editor state and grant epoch under the write lock. Defer if unsaved edits exist. Commit document data, mappings, history and receipt in one SQLite transaction after assets are durable. Remove orphaned staging files on startup.

A lost acknowledgment triggers a retry with the same operation ID. Return the stored receipt for an identical plan without reapplying it. Reject changed metadata under a reused ID. Compare current heads again after replay. Equal heads transfer no document payload. After admission, a failed document never prevents progress on independent ones.

## Reconciliation

| Relationship | Action |
| --- | --- |
| Same revision | Acknowledge locally |
| One ancestor of the other | Advance the older replica to the descendant |
| Divergent with verified base | Attempt the conservative merge below if supported |
| Unknown base, unsafe merge or edit versus deletion | Retain both branches and open review |
| Explicit deletion descending from local head | Move the affected content to recoverable trash |

Compare changes since the common base. Initially allow independent Libreta pages or distinct Lienzo cards only when neither side changed shared ordering, ownership, connections or referenced dependencies. Validate the combined graph and all assets. Never guess at text, stroke or layout merges. One coordinator per pair, chosen by fingerprint, proposes a two-parent revision. Recheck both heads before acceptance. Concurrent equivalent proposals from different pairs can be joined by identical manifest and common lineage. Otherwise defer to review.

### Durable review

On CONFLICT each peer requests the missing head with WANT_BRANCH. Respond with PLAN in review mode and the standard authenticated object flow. Validate types, scope, hashes, asset closure and capacity as for apply. Persist the remote snapshot, pin the local input and assets and save a comparison keyed by document and unordered head pair in one transaction. Leave the active head unchanged. Send STORED only after durability. Replay returns the same receipt. STORED never advances the applied cursor or substitutes for COMMITTED.

Until both inputs are durable show «Esperando la otra versión» and disable resolution. Resume interrupted copies at the next authorized encounter. Once captured allow offline review across restart. Exempt pending inputs from trash cleanup. If local work advances, retain both inputs and recompute against the latest head. Revocation stops propagation while retaining saved local versions.

For manual resolution archive both inputs locally before advancing. Choosing one creates a revision with both parents. Keeping both additionally forks one branch under a fresh document ID. Commit resolution, fork mapping and outgoing change together. Replicate on reconnect with the same fork ID on retry. A fork outside recursive scope stays local until explicitly included. A later unseen edit remains a conflict. Pending branches stay accessible until resolution.

Example — A and B share r1. A writes r2 on page 1 and B writes r3 on page 4. A verified merge yields r4 with parents r2 and r3. C receives r4 through B. When C meets A, both advertise r4 and send no objects. If C independently deleted r1, the deletion and r4 require review.

### Deletion and restore

Record deletion as a revision with an explicit affected-ID set. Check every affected descendant for concurrent work before applying a subtree deletion. If any diverged, hold the subtree for review. Removing a reference alone never deletes its target. Retain restorable payloads for 30 days after local receipt. Keep compact deletion markers beyond expiry to prevent resurrection by long-offline devices. Restore creates a descendant of the deletion and supplies missing objects. Defer marker compaction until a safe rebootstrap policy exists.

### Lienzo moves across grants

Capture child, old and new parent heads and ownership cards together. References never confer ownership. Project each move per peer before encoding. Assign a distinct revision UUID to each different projected manifest, persist its mapping to the source change and reuse it on retry. Never advertise different digests for one revision. When visibility expands reconcile the projected lineage against the full tree before updating. Never include a hidden parent ID, title, hash or path in records, history or dependency requests.

| Visible parents | Apply together |
| --- | --- |
| Both | Remove old ownership card, update child parent, install destination card and rebuild links |
| Source only | Remove old ownership and detach the retained child to the local root. Send a scope exit without destination metadata |
| Destination only | Install authorized child and destination card together. Reuse existing child identity. Omit source metadata |
| Neither | Send nothing unless the child has its own grant. Represent it as a local root |

Stage out-of-order parts privately. Validate all visible generations, single ownership, acyclicity and card references before publishing in one transaction. Acknowledge only after group commit. Retry by stable group ID. A stale base holds the group for review with the prior graph intact. Never interpret a projected move as a child deletion.

## Adapter obligations

- [Lienzo](../../../lienzo/docs/SPEC.md) uses a board as a document and its hierarchy for folders. Normal import remaps IDs. Sync preserves mappings across boards, cards, columns, assets and connections. Represent out-of-scope targets as unavailable references. Exclude unapproved agent batches and defer dependent edits. Add recoverable trash over soft deletion.
- [Libreta](../../../libreta/docs/SPEC.md) maps folders, notebooks, pages, elements, strokes and assets. Preserve page ordering, PDF backgrounds and the live-page invariant. Respect existing replacement confirmation for manual imports. Exclude partial Lecturas handoffs. Keep Drive backup separate and amend the network privacy specification before enabling LAN access.
- Existing archives remain useful for offline export and test round trips. Sending an entire archive per edit would retransmit unchanged attachments. A hosted relay would add infrastructure. Live operation streaming would introduce concurrent editor semantics outside the product scope.

## Delivery and validation

1. Prototype discovery, QR and code verification, suspend/resume and hotspot reachability on real devices. Review authentication and permission prompts before rollout.
2. Build shared fixtures and a manual two-peer vertical slice per app. Verify first sync, repeat, interrupted receipt and offline reopen with real archives.
3. Add recursive selection, automatic rounds, deletion, restore, multi-hop replication and conflict review. Run the [acceptance scenarios](PRD.md#acceptance-scenarios) across Apple and Android.
4. Gate automatic merging and shared recognition separately on successful platform tests. Measure wire bytes, peak memory and elapsed time locally. Keep diagnostics free of titles, contents, keys and persistent identifiers.

Regression coverage includes malformed frames, unauthorized hashes, revoked grants mid-transfer, stale local edits, low disk, crashes before and after commit, silent duplicate imports, clock skew, offline peers beyond 30 days, overlapping roots and cycles. Preserve manual import/export, backup, undo and existing conformance outputs.
