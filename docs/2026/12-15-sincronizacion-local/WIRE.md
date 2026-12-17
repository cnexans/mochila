# Personal sync v1 · Interoperability contract

Companion to the [RFC](RFC.md#session-protocol-v1). The RFC frame limits apply. All fields below are required unless nullable. Field names are case sensitive. Objects use UTF-8 JSON. Reject duplicate or unexpected fields and unknown message types. Extensions require a negotiated version. UUIDs and SHA-256 strings follow the RFC. Arrays of IDs contain no duplicates. Byte counts are nonnegative integers. A digest covers the exact received bytes before decoding. Forward immutable bytes unchanged.

## Session and grants

Use the message signatures in the RFC with the following types. Each list message ROOTS, HEADS, OBJECTS and SUBSCRIBE also carries boolean `last`. Accumulate pages in order until true. Never activate a partial list. Only one scope proposal and one active object stream at a time. Multiple plans may queue.

- HELLO uses integer `v=1`, string `app` (libreta or lienzo), integer `adapter=1`, arrays of strings `features` and `types`, and integer `maxBytes` per object. A wrong app, protocol or adapter ends negotiation with INCOMPATIBLE before metadata. Unknown features are ignored. Required type IDs outside the intersection block only the affected plan.
- ROOTS entries contain `id` (UUID), `kind` (library, folder or document) and `title` (string), plus an optional `bytes` count: the exact bytes the sender would transfer for that root (a folder or library counts everything under it once). Senders omit it when unknown or zero, and receivers treat a missing value as zero. The approving device adds the sizes of the roots it would receive to estimate its peak before approving, and shows «Sin espacio» with approval disabled when that peak exceeds its free space (PRD «Before the first transfer»). CAPACITY inside the round remains the binding check. Decided 2026-12-17. SUBSCRIBE carries an epoch UUID and roots of the form `{id,recursive}` with boolean recursion. Library and folder require recursion. Library includes both approved library roots. Effective scope is the deduplicated union. The proposed list is immutable within its epoch. A proposed root whose ID also names a root on the receiving device (the fixed library ID, or a folder or document ID learned earlier) must declare that root's local kind; otherwise the receiver ends the session with PROTOCOL before showing anything. Approving such a root shares the receiver's own content under that ID as well, so the approval screen never shows the peer's title for it: it shows the local title marked «también en este dispositivo: se sincroniza en ambos sentidos», and the library always reads «Toda la biblioteca» (security round 1, 2026-12-17; tests `HostileSessionTests`/`HostileSessionTest` and `SyncControllerTests.testAPeerCannotRelabelLocalContentInItsProposal`/`SyncControllerTest.aPeerCannotRelabelLocalContentInItsProposal`).
- SCOPE states are propose, approve, active and revoke. The coordinator sends propose after the full SUBSCRIBE. Both send approve for that epoch before either sends active. Both must see active before inventory. Resume by exchanging active for the persisted epoch. A mismatch requires renegotiation. Revoke interrupts any phase.
- HEADS entries carry doc and rev UUIDs, kind (update, delete, restore, move or exit) and digest of the manifest. HISTORY uses the same identifiers with zero to two parent revision UUIDs and manifest digest. WANT_HISTORY identifies doc and rev. Reject history outside scope.

## Manifest and records

A revision manifest is a JSON object with these fields.

| Field | Encoded value |
| --- | --- |
| v, adapter, app | Same as HELLO |
| doc, rev, author | Logical document, revision and author UUIDs |
| parents | Ordered array of parent revision UUIDs |
| kind | Same as HEADS |
| root | UUID of the root record, null for delete or exit |
| records | Array of record descriptors sorted by ID |
| affected | Sorted visible UUIDs for deletion or exit, empty otherwise |
| group | Null for ordinary plans. Moves carry an object with UUID id and sorted visible member document UUIDs in members |

Each descriptor has `id` (logical UUID), `type` (wire ID), `hash` (SHA-256), `bytes` (payload length), `refs` (sorted required record UUIDs within this manifest) and `assets` (sorted objects with hash, bytes and MIME string `mime`). No file paths. Payloads are version 1 native exchange JSON rows with IDs translated to logical UUIDs. Preserve native field names, nullability, ordering fields and encoding of stroke data. Replace asset identifiers with SHA-256 references and transport the original binary bytes separately. Verify required references against the decoded row. External board references may retain an authorized logical target outside the manifest. Redact private target identifiers and present an unavailable reference locally. Reject missing required dependencies, repeated IDs or mismatched hashes.

| Adapter | Structural IDs in addition to the element allowlist | Required graph |
| --- | --- | --- |
| Libreta | libreta.folder.v1, libreta.notebook.v1, libreta.page.v1, libreta.pdf.v1 | Folder metadata contains id, title and nullable parentId. Notebook owns ordered pages. Page owns elements and references any PDF background. PDF record contains id and assetHash referencing an application/pdf asset |
| Lienzo | lienzo.root.v1, lienzo.connection.v1 | Root is the board row. Its cards and connections belong to it. Connection endpoints and column parents must exist locally in the manifest. lienzo.board.v1 is a child card, distinct from the root |

Advertise structural IDs in HELLO alongside [Libreta](../../../libreta/conformance/sync-types.txt) or [Lienzo](../../../lienzo/conformance/sync-types.txt) element IDs. Do not advertise an unimplemented codec. Changes incompatible with the native row mapping require a new type version. A change to the manifest itself requires a new adapter version. Never downgrade by omitting fields.

## Planning and receipts

1. PLAN binds UUIDs id, doc, head, epoch and nullable base to manifestHash, manifest length in bytes, sorted requiredTypes and mode (apply or review). Before payloads send OBJECTS(id,entries,last) listing authorized hashes and lengths as `{hash,bytes}` including the manifest. Queue initial plans in both directions before sending any data. End each queue with PLANNED(epoch). Both sides then send CAPACITY(epoch,downloadMB,peakMB,freeMB,ready). Round decimal MB up for costs and down for available space. Boolean ready uses exact local bytes. A false result blocks the initial batch. Replan after scope changes.
2. Process queued plans serially in offer order, initiator first. Use WANT, DATA and END as specified in the RFC. Offsets and lengths count bytes. DATA announces the exact remaining length followed by binary frames and END. Only request the planned manifest first, then objects in its validated closure. Recheck capacity on any inventory mismatch and reject the inconsistent plan. A move group commits only when every visible member validates. Send each member receipt after the single group transaction.
3. CONFLICT(id,heads) carries the plan UUID and two divergent revision UUIDs. WANT_BRANCH(doc,rev) requests a review plan for a visible revision. Queue it in the next planning phase, which may start immediately on the same connection. STORED(id,doc,head,manifestHash) acknowledges durable review storage. COMMITTED has the same fields and acknowledges application only. Match all fields to the outstanding plan. On replay return the stored outcome without repeating writes.
4. ERROR(code,id) uses a nullable operation UUID for session failures. INCOMPATIBLE, UNAUTHORIZED and PROTOCOL close the session. UNSUPPORTED_TYPE, NO_SPACE, STALE_BASE and INVALID_OBJECT stop the affected plan or whole move group. CANCEL(id) stops uncommitted work. DONE(epoch) closes a direction only after all plans have outcomes. Never use DONE as evidence of a document commit.

## Message fields and encoding

Decided 2026-12-16 with the first codecs. The [shared corpus](../../../sync/conformance) pins every rule below in Swift and Kotlin.

Frames carry a body of at least one byte. The length field counts the kind byte, so its largest value is 262145. A receiver rejects a zero length, a length above 262145, an unknown kind, an empty body and a JSON body above 65536 bytes after reading only the length and kind. It never reserves space for a rejected body.

A JSON body must be valid UTF-8 without overlong forms or encoded surrogates. Numbers are integer literals only. Fractions, exponents, `-0` and values outside the signed 64-bit range are syntax errors. Keys are compared by code point after unescaping. Nesting is limited to 32 levels. Senders write compact JSON with `type` first and the other fields in the order of the tables below. Receivers accept any member order and JSON whitespace.

| Message | Fields after `type`, in encoding order |
| --- | --- |
| HELLO | `v`, `app`, `adapter`, `features`, `types`, `maxBytes` |
| ROOTS | `entries` of `{id,kind,title[,bytes]}`, `last` |
| SUBSCRIBE | `epoch`, `roots` of `{id,recursive}`, `last` |
| SCOPE | `epoch`, `state` |
| HEADS | `entries` of `{doc,rev,kind,digest}`, `last` |
| HISTORY | `doc`, `rev`, `parents`, `digest` |
| WANT_HISTORY, WANT_BRANCH | `doc`, `rev` |
| PLAN | `id`, `doc`, `base`, `head`, `epoch`, `manifestHash`, `bytes`, `requiredTypes`, `mode` |
| OBJECTS | `id` of the PLAN, `entries` of `{hash,bytes}`, `last` |
| PLANNED, DONE | `epoch` |
| CAPACITY | `epoch`, `downloadMB`, `peakMB`, `freeMB`, `ready` |
| WANT | `hash`, `offset` |
| DATA | `hash`, `offset`, `length` |
| END | `hash` |
| COMMITTED, STORED | `id`, `doc`, `head`, `manifestHash` |
| CONFLICT | `id`, `heads` |
| ERROR | `code`, `id` |
| CANCEL | `id` |

Value rules:

- Every field is required, including the nullable PLAN `base` and ERROR `id`. Only these two fields accept null. Booleans are JSON booleans.
- UUIDs are 36 lowercase characters in the hyphenated 8-4-4-4-12 form. The version is not checked. Digests are 64 lowercase hex digits.
- Counts are `bytes`, `offset`, `length` and the three MB fields. They range from 0 to 2^53−1. HELLO `v`, `adapter` and `maxBytes` range from 1 to 2^53−1. MB means 10^6 bytes.
- `app` matches `[a-z][a-z0-9]*` and has at most 32 bytes.
- Features match `[a-z][a-z0-9._-]*` and have at most 64 bytes.
- Type IDs take the form `app.name.vN`. `app` matches `[a-z][a-z0-9]*` and `name` matches `[a-z][a-z0-9_]*`. N is a positive integer without leading zeros. An ID has at most 64 bytes.
- The six HELLO fields are frozen for every protocol version. A peer can therefore always decode HELLO and answer INCOMPATIBLE. Comparing `v`, `app` and `adapter` is a negotiation step, not a decoding rule.
- These lists have no duplicates: HELLO `features` and `types`, ROOTS and SUBSCRIBE IDs, HEADS `(doc,rev)` pairs, OBJECTS hashes and HISTORY parents. HEADS may list the same document twice with divergent revisions.
- PLAN `requiredTypes` is strictly ascending by UTF-8 bytes and may be empty for a deletion or exit. HISTORY has zero to two parents. CONFLICT has exactly two distinct heads.
- DATA `length` may be zero. The END for that object then follows immediately.
- `kind`, `state`, `mode` and `code` are closed enumerations. ERROR codes are INCOMPATIBLE, UNAUTHORIZED, PROTOCOL, UNSUPPORTED_TYPE, NO_SPACE, STALE_BASE and INVALID_OBJECT. PROTOCOL reports a malformed frame or message or an illegal transition.

Pagination: ROOTS, SUBSCRIBE, HEADS and OBJECTS carry a required boolean `last`. Each page must fit in one JSON frame. A receiver appends pages in order and acts on the list only after the page with `last` true. An empty list is one page with `last` true. Each OBJECTS sequence belongs to one plan `id`.

Decoders check the body in a fixed order and report the first failure under a stable code, which is useful in tests and diagnostics:

1. UTF-8 (`invalid_utf8`)
2. JSON syntax (`invalid_json`) and duplicate keys (`duplicate_key`)
3. A top-level object (`not_object`)
4. `type` (`missing_type`, `wrong_type` or `unknown_type`)
5. Unexpected members (`unexpected_field`), then missing members (`missing_field`)
6. Each field in table order (`wrong_type`, `invalid_value`, `duplicate_id` or `unsorted`)

Error paths name fields and indexes only, never values. Encoders refuse a message that their own decoder would reject or that exceeds one frame.

## Canonical JSON

Decided 2026-12-16 with the manifest codec. The [shared corpus](../../../sync/conformance/canonical) pins these rules.

Manifests use canonical JSON. Object members are sorted by the UTF-8 bytes of their keys, not by UTF-16 code units. There is no whitespace. Numbers are integer literals within the signed 64-bit range. Strings use the frame escapes: `\"`, `\\`, `\b`, `\f`, `\n`, `\r` and `\t`, and lowercase `\u00xx` for other control characters. All other characters, including `/`, DEL and non-ASCII, are written as raw UTF-8. Keys and strings are never Unicode-normalized, so NFC and NFD spellings are different keys. Duplicate keys have no canonical form. The digest is the SHA-256 of these exact bytes.

## Manifest validation

Decided 2026-12-16. The [manifest fixtures](../../../sync/conformance/manifests) pin every rule below in Swift and Kotlin.

A receiver decodes the planned manifest before requesting any other object. It rejects the manifest with INVALID_OBJECT on the first failure, checked in this order:

1. UTF-8, JSON syntax and duplicate keys (`invalid_utf8`, `invalid_json`, `duplicate_key`), then a top-level object (`not_object`).
2. Unexpected members, then missing members (`unexpected_field`, `missing_field`), at every level.
3. Each field in table order (`wrong_type`, `invalid_value`, `duplicate_id`, `unsorted`):
   - `v` and `adapter` range from 1 to 2^53−1, and `app` follows the HELLO rule.
   - `parents` has zero to two distinct UUIDs.
   - Each record is checked field by field: `id`, a syntactically valid `type`, `hash`, a `bytes` count, then `refs` (distinct and strictly ascending). Asset `mime` is lowercase `type/subtype` without parameters and at most 127 bytes. Each part starts with `[a-z0-9]` and continues with `[a-z0-9!#$&^_.+-]`. Assets are distinct and strictly ascending by hash.
   - Record IDs, `affected` and group `members` are distinct and strictly ascending by UTF-8 bytes.
4. `v`, `adapter` and `app` equal the negotiated values (`invalid_value`).
5. Cross-field rules:
   - No parent equals `rev`.
   - For delete and exit, `root` is null, `records` is empty and `affected` is not empty.
   - For update, restore and move, `root` names a record (`missing_ref`) and `affected` is empty.
   - A ref never names its own record and always names a record of the manifest (`missing_ref`).
   - Move requires a group. Delete and restore forbid one. Update and exit may belong to a move group. A group always lists its own document among `members`.
   - Every listing of one hash, whether payload or asset, gives the same `bytes` (`inconsistent_size`).
6. The bytes are canonical (`not_canonical`).

Error paths start with `manifest` and name fields and indexes only. A type ID from another app does not make the manifest invalid. Type admission rejects it instead.

## Type admission

Decided 2026-12-16. The [admission fixtures](../../../sync/conformance/admission/cases.json) pin these rules.

A HELLO whose `types` contain an ID outside its own `app` namespace ends negotiation with INCOMPATIBLE. The namespace is the whole label before the first dot. Each plan is then judged on its own and reported as `ERROR(UNSUPPORTED_TYPE, id)` on the first failure:

1. Before requesting objects, each declared `requiredTypes` entry, in order, must belong to the session app (`cross_app`), must have been advertised by the sender (`unadvertised`, a false capability claim) and must be advertised by the receiver (`unsupported`, which covers unknown and future versions).
2. After validating the manifest, the set recomputed from its records must equal the declared set. A record type missing from the declaration (`undeclared`) is reported before a declared type that no record uses (`overdeclared`). Deletions and exits declare an empty set.

A rejected plan writes nothing and sends no acknowledgment. Other plans continue. The same plan is admitted once both peers advertise the type.

## Revision graph

Decided 2026-12-16. The [graph scenarios](../../../sync/conformance/graph/scenarios.json) pin this procedure. Every peer applies it independently to the records it holds for one document. Records come from its store and from HISTORY.

1. The same revision listed with two digests or two parent lists aborts the document. So does a head whose digest differs from its record (`digest_mismatch`). Equal head revisions are `same` when their digests match and a mismatch otherwise.
2. Two breadth-first searches alternate one expansion at a time, the remote search first. One looks for the local head among the remote ancestors and the other for the remote head among the local ancestors. Parents are visited in manifest order. The first hit decides `ancestor` (the local replica advances) or `descendant` (the peer advances). A revision without a known record is noted as missing and not expanded.
3. Both heads count against the per-round bound from the start. Each newly discovered revision is added to that shared count. Reaching 4097 distinct revisions stops the traversal with an unknown base, which requires review. A fast-forward therefore stays cheap however long the history is.
4. After the traversal, a cycle among the expanded records aborts the document (`cycle`). This check takes precedence over every other outcome.
5. Without a hit, missing revisions are requested with WANT_HISTORY in ascending order and the classification is repeated. With both ancestries complete, the merge bases are the common revisions that are not a parent of another common revision. One base gives `divergent` with that verified base. No common revision (`disjoint`) or several bases (`multiple_bases`) gives an unknown base and requires review.
6. Decided 2026-12-17 (multi-hop relays). A side asked with WANT_HISTORY for a revision of an in-scope document that it does not hold answers `ERROR(INVALID_OBJECT, rev)`, with the requested revision UUID as the ERROR `id`, instead of closing the session. The asker notes that revision as unavailable and does not request it again this round. When every missing revision is unavailable, the document is classified as an unknown base (reported, not applied) and the round continues with the other documents.
7. Decided 2026-12-17. Before receiving a document it does not hold, a side fetches that document's ancestry with WANT_HISTORY, starting at the peer's head and walking parents breadth-first in manifest order, up to the per-round bound. It stores those records with the revision when the plan commits, so it can later answer as a relay. The HISTORY record for the planned head must match the manifest's parents and digest, or the plan is rejected with INVALID_OBJECT.

## Session engine

Decided 2026-12-16. The [session transcripts](../../../sync/conformance/sessions) pin these rules. Both engines replay every transcript in both roles.

1. Each side opens with its scope statement: `[SCOPE(approve)] [ROOTS* SUBSCRIBE* SCOPE(propose)] (SUBSCRIBE* SCOPE(active) | SCOPE(revoke))`. Approve names an epoch it approved and still holds pending. Propose follows the full ROOTS and SUBSCRIBE of that epoch. The statement then ends with the active epoch and its effective roots, or with revoke. Revoke carries the last revoked epoch, or the all-zero UUID when the side holds no agreement. A partial list is never activated.
2. Equal active epochs proceed. A side adopts the peer's active epoch when it holds that epoch pending. A side keeps its own active epoch when the peer lists it as approve or propose. Otherwise the active lists are compared. A list is covered when each of its roots is listed by the other side or lies inside the other side's expansion. The covered list wins. When both are covered, the lower epoch wins. When neither is, both revoke. A round with mismatched epochs only realigns and transfers nothing. When the peer revokes, a side revokes its own active epoch unless the peer holds it pending.
3. When both sides propose at once, the proposal from the lower pin is handled. The other waits for a later round. The receiver of a proposal answers approve or revoke. After approve, the proposer sends approve then active, and the receiver answers active. Each side persists active only after it sees the peer's active. An approval already given is reused on retry without asking the person again.
   - Single proposer after pairing (decided 2026-12-17, after the Android ↔ iPad device test where both screens offered an editable selection). The pairing responder proposes the first selection: the device that showed the QR, or in code pairing the higher pin, which the lower pin dials. Both apps use the same rule (`proposesAfterPairing`). The pairing initiator (the scanner, or the lower pin) shows «Esperando a que <dispositivo> elija qué sincronizar» and asks for a round every 5 s while it waits, so the proposal arrives even when the proposer cannot discover it. It then shows the proposal read-only with its items, sizes and space, and «Aprobar» or «Rechazar» applies to the whole proposal. It never edits the peer's proposal; «Elegir desde este dispositivo» ends the wait and lets it propose instead, and the lower-pin rule above serializes the two proposals. After both approvals the same round activates the epoch and transfers. If the user has not answered after 100 s, which is under the 120 s idle timer, the receiver closes the round without revoking, so the proposer keeps its proposal and retries. The proposal stays on screen. A later «Aprobar» is stored as approve for that epoch and the next round reuses it without asking again. A later «Rechazar» answers revoke when the peer next proposes that epoch.
4. The plan ID is the label UUID of `plan:<author>:<doc>:<base or ->:<head>:<mode>`, so a retried plan keeps its ID and replays its receipt. A replayed ID with different peer, doc, head or manifest hash is rejected with ERROR(INVALID_OBJECT, id). A local export whose content equals the head manifest is not a new revision, which prevents echoes between three or more devices.
5. A WANT for a hash outside the plan's manifest closure, or for a closure hash before its manifest, closes the session with UNAUTHORIZED. So does any request from a peer without a pairing. A diverged receiver answers CONFLICT at once without fetching. In this release that is a report only.
6. A fetch resumes from the recorded prefix of the pending row when the staged file is at least that long. If the whole-object hash then fails, the fetch restarts once from offset 0. A second failure rejects the plan with INVALID_OBJECT. A side that revokes during a transfer sends SCOPE(revoke) before CANCEL.
7. CAPACITY counts the apply journal as the sum of the object bytes. The reserve is the estimator's; the default estimator keeps 5 MB («Capacity estimate»). Each state accepts only the control messages listed by `SyncSessionState`. Anything else, including a binary frame outside DATA, is ERROR(PROTOCOL) and closes the session. Between DATA and END, the receiver accepts END, ERROR, CANCEL for the plan, and SCOPE(revoke) for the session epoch. On SCOPE(revoke) it revokes its own grant and the round ends cancelled. A sender rechecks its grant before each binary frame after the first, and a revocation stops the object mid-stream.
8. Decided 2026-12-17 (review round 1). A receiver checks each incoming plan against what the peer advertised and what it agreed:
   - PLAN `head` and `manifestHash` must equal the peer's HEADS entry for that document, and a known record of that head must carry the manifest's parents and digest. Otherwise the plan gets ERROR(INVALID_OBJECT, id).
   - A PLAN for a document the receiver does not hold is accepted only when its own agreed roots could contain it: the document is listed as a root, or a recursive root could cover it and the adapter admits the validated manifest (`admitsNew`). Otherwise the session closes with UNAUTHORIZED.
   - DATA `length` must equal the object size minus the offset. Anything else is PROTOCOL, before any byte is staged.
   - STORED must match `id`, `doc`, `head` and `manifestHash`, and CONFLICT must name the planned head among its two heads. Otherwise PROTOCOL.
   - A sender never plans an object larger than the peer's HELLO `maxBytes`. It reports that plan locally as rejected with INVALID_OBJECT.
   - Under the write lock, just before the adapter applies a plan, the receiver rechecks the destination generation. A local edit committed since the round's capture is saved as a local revision first, and the plan answers STALE_BASE. The next round then finds the divergence.
   - An adapter error raised inside the apply transaction rolls back and rejects only that plan, with the adapter's code.
   - Captures of local changes are serialized per process, so concurrent rounds with different peers never export sibling revisions of one edit.
   - A received `delete` that fast-forwards records a trash marker in the same transaction. Its 30-day retention counts from local receipt by the receiver's own clock, and a replay keeps the first receipt time. Before applying, the receiver runs the subtree check over the held documents in `affected`. Each one must itself fast-forward to a deletion the peer advertised. Concurrent work below the deleted root, or a held document the peer never listed, holds the whole deletion as CONFLICT, and nothing is applied. In this release, an expired local marker against a concurrent remote edit is still reported as CONFLICT, which already prevents resurrection. `keep_deleted` is not yet offered back as a plan.
   - Staging is local and keyed by hash in one directory per peer. A fetch resumes from the verified prefix of the same hash and size, whichever plan recorded it. After a full transfer phase, pending rows and staged files whose hash no plan of that round names are removed. Objects are hashed from disk in 1 MiB chunks, and only the manifest is read into memory.
9. Limits and authorization at commit (security review, 2026-12-17). A DATA header must announce exactly `size - offset` of the planned object, or the receiver answers ERROR(PROTOCOL) before staging anything. A manifest larger than 16 MiB (`maxManifestBytes`) is rejected with INVALID_OBJECT without being fetched; payloads and assets are hashed while streaming. Each side reads at most 8 frames ahead of its engine. Inside the apply transaction, a content revision (update, restore, move) must leave its document inside the session epoch's effective roots, as a granted root or under one. Otherwise the transaction rolls back and the plan gets ERROR(INVALID_OBJECT, id), a plan-level code: a legitimate document whose container has not arrived yet (a Libreta placeholder folder at the root) commits in a later round, and a peer can never create documents outside the approved selection. Where this overlaps rule 8 (DATA length, streamed hashing), both describe the same check.
10. Decided 2026-12-17 (review round 2). Later rounds, reviews and side effects:
   - Only `committed` and `stored` receipts are final and replayed. A `conflict` (or `rejected`) receipt is decided again against the current heads when its plan ID comes back, and the new outcome replaces it. A deletion held for concurrent work below it therefore applies in the first round after that work is reconciled.
   - Divergence and unknown bases go to review in the same round without WANT_BRANCH: each side offers its own head as a `review` PLAN (with `base` = the peer's advertised head). The receiver checks it as an apply plan, stores it through the review ledger and answers STORED; heads do not move and the review opens as `ready`. A later round replays STORED and moves nothing until the user resolves. WANT_BRANCH stays valid on the wire for a side that lacks the peer's branch; this release never needs to send it. CONFLICT remains the answer to an `apply` plan the receiver cannot fast-forward and to a held subtree deletion (report only).
   - A document whose local head is a deletion stays in the session scope for a peer that acknowledged one of its revisions, on both sides, even when the adapter no longer lists it under the roots. Its deletion is compared and sent instead of being refused as outside the scope (UNAUTHORIZED).
   - Changes that an apply of this round made to other documents (a Lienzo parent losing the card of a child deleted here) are not local edits: a later plan of the same round for such a document applies instead of being STALE_BASE. A local change whose exported content already equals the incoming revision is not captured either.
   - Lienzo orders its plans through `planOrder` (see «Lienzo records», plan order; the fix-lienzo order replaced the engine fixer's deepest-first draft at integration).
   - CAPACITY never gates the whole session. Each side fits the peer's plans in offer order (`SyncCapacityFit`, «Capacity estimate» 4) and answers each plan that does not fit with ERROR(NO_SPACE, id); the rest transfer. Before each WANT the receiver rechecks free space for what is left of that object.
   - Every list the peer sends is capped (rule 11), or PROTOCOL. Announced byte totals add with saturation.
   - The proposer of a scope statement adopts exactly the roots it sent. When a narrowing is arbitrated, a root is covered only by the same root ID in the other list, recursive there whenever it is recursive here, or as a non-recursive document inside the other list's expansion. A recursive root is never judged through this device's own documents, so a peer cannot widen a root through the reconciliation.
   - The receiver rechecks its own grant on every binary chunk, not only before WANT: a local revoke mid-object sends SCOPE(revoke) then CANCEL (rule 6).
   - At most 64 WANT_HISTORY requests are outstanding; replies are read between windows, so a large first sync cannot block both sides on send.
   - The lifecycle engine starts no discovery-triggered round with a peer reached successfully in the last 60 s. Edits, incoming rounds, retries and «Sincronizar ahora» are unaffected.
   - Lienzo switches the sync connection to `synchronous=FULL`, so COMMITTED and STORED follow a durable commit. Libreta already opens with FULL.
   - A Libreta document waiting for a folder that has not arrived always exports that folder's ID, which came from the peer's own revision. Adopting the folder later is therefore not a new edit.
11. Peer limits and scope narrowing (security review round 2, 2026-12-17; integrated with rule 10 in wave fix-2).
   - Limits before allocation: a side accepts at most 100,000 entries in each list the peer pages (ROOTS, SUBSCRIBE, HEADS across their pages, and OBJECTS of one plan) and at most 10,000 PLANs per round (`maxPeerEntries`, `maxPeerPlans`). Beyond either cap it answers ERROR(PROTOCOL) and closes.
   - Byte totals over a plan's OBJECTS (the planned event and the CAPACITY journal) saturate at the largest integer instead of overflowing. A saturated total is never ready, so the batch is deferred.
   - Within one plan, a sender streams each hash once. The only second WANT it serves for the same hash is the receiver's one restart from offset 0 after a resumed fetch (first WANT at offset > 0) failed verification (rule 6). Any other repeated WANT is ERROR(PROTOCOL).
   - Coverage in rule 2 never widens recursion (the arbitration bullet of rule 10 decides coverage). When a side adopts the peer's covered list, each root also keeps the side's own recursive flag for the same ID (`narrowed`). A peer can therefore never turn a root selected as a document into a recursive one.
12. Engine fixes, round 1 (2026-12-17).
   - Outbound writer: each engine queues its frames and one writer writes them in order (`SyncOutbox`), so the engine keeps reading while its own pages are in flight. Two devices that both hold large libraries post every ROOTS, SUBSCRIBE, HEADS, PLAN and OBJECTS page and then drain the peer's, instead of both blocking in send once the read-ahead (8 frames) and the socket buffers fill. Only binary frames wait for their write, so an object streams from disk only as fast as the peer reads it. A write with no progress for the idle timeout (120 s) ends the round as timed out. The receive idle timer does not expire while this side's own queued frames are still being written.
   - Side effects (rule 10) are recorded only for documents that no local edit changed since the capture, and only after the apply commits. A document the user edited after the capture and that another apply of the round also touched is still a local edit: its plan captures it and answers STALE_BASE, so the next round reviews it instead of overwriting it. Both engines record side effects the same way; a rolled-back apply leaves none.
   - Obsolete reviews close. When an applied revision has both inputs of an open review of that document in its ancestry (the peer resolved it and this device fast-forwarded), the review is marked resolved in the apply transaction and maps to that head; it no longer pins the document. Resolving never drops the current head: if the head moved past the review's local input (a later local edit), the resolution's local parent is the current head; if the head already contains both inputs, the review closes without a new revision; if it moved sideways, resolution waits for the next round to reopen the review against the new head.
   - Paged lists (ROOTS, SUBSCRIBE, HEADS, OBJECTS) close a page at 200 entries or before its JSON message would exceed the 64 KiB frame limit, whichever comes first. ROOTS titles are display-only and carry at most 512 UTF-8 bytes, cut at a code point, so a long title or many individually selected documents never make a proposal unsendable.

## Identity and TLS

Decided 2026-12-16. The [certificate vectors](../../../sync/conformance/certs/vectors.json) pin the encoding in Swift and Kotlin.

- Each installation holds one P-256 key per app. Apple has no Ed25519 `SecKey`, so every platform uses P-256 with ECDSA-SHA256. The pin is the lowercase hex SHA-256 of the DER SubjectPublicKeyInfo (91 bytes for an uncompressed point).
- The certificate is a hand-written DER X.509 v3 without extensions. Its signature algorithm is ecdsa-with-SHA256. Subject and issuer are both `CN=mochila-sync` as a UTF8String. Validity runs from UTCTime `260101000000Z` to GeneralizedTime `99991231235959Z`. The serial is the first 16 bytes of SHA-256(SPKI) with the top two bits set to `01`. The TBS therefore depends on the key alone and carries nothing personal. Peers ignore every field except the key.
- TLS 1.3 only. Tickets, resumption, early data and false start are off. Each JSSE connection uses a fresh SSLContext on both sides, so no session cache or ticket key outlives it. Both sides must present a certificate. The verifier accepts the peer only if its key hashes to the expected pin. A client expects the pin it was given. A listener expects a trusted pin, or any key while a pairing window is open.
- A peer counts as authenticated only after its first application frame arrives, never when the connection reports ready. A TLS 1.3 client finishes its handshake before the server checks the client certificate. A read or write that fails before the peer's first frame is therefore reported as an untrusted peer. A wrong, unknown or changed key surfaces as UNAUTHORIZED and is never retried with another key. When an endpoint known to belong to a trusted peer (its verified alias or remembered endpoint) fails key verification, the device shows «La identidad del dispositivo cambió» (`keyChanged`) until a round with it succeeds.
- The TLS exporter is not used, because JBR 21 lacks it. Code pairing binds the keys through the SAS instead.

## Pairing

Decided 2026-12-16. The [QR URIs](../../../sync/conformance/pairing/uris.json), [PAIR_* messages](../../../sync/conformance/pairing/messages.json) and [SAS vectors](../../../sync/conformance/sas/vectors.json) pin this section in Swift and Kotlin.

QR text, one canonical form with exactly these five parameters in this order and no percent-encoding:

```
mochila-sync:1?app=libreta&ep=mac.local:5584&fp=<64 hex pin>&ch=<43 base64url characters>&exp=<unix seconds>
```

The endpoint above is illustrative. A real QR carries the device's own private, link-local or unique-local address, or its `.local` mDNS name. Decoders reject any other host, including the RFC 5737 documentation range 192.0.2.0/24, so the docs use an mDNS name instead.

- `ep` lists one to four `host:port` endpoints separated by commas. A host is a lowercase DNS name or an IPv4 address, or an IPv6 address in brackets without a zone. Ports run from 1 to 65535 without leading zeros.
- `ch` is the 32-byte challenge in unpadded base64url, and only the canonical encoding is accepted. In memory it is held as 64 hex digits.
- Decoding checks the scheme and then the version. A version other than 1 is `unsupported_version`. Then come the parameter names and order, the app syntax and the app match (`wrong_app`), then the fields. Every other failure is `malformed`.

PAIR_* messages are JSON frames, `type` first and the other fields in table order. They are decoded strictly, like session messages. They are the only traffic allowed on a connection whose peer key is not trusted yet.

| Message | Fields after `type` |
| --- | --- |
| PAIR_HELLO | `v` (1), `app`, `method` (`qr` or `code`), `challenge` (64 hex for `qr`, null for `code`) |
| PAIR_PEER | `installation` (UUID), `name` (1–64 bytes of UTF-8 display alias), `platform` (mac, ipad, iphone, android or other) |
| PAIR_COMMIT | `commitment` (64 hex) |
| PAIR_NONCE, PAIR_REVEAL | `nonce` (64 hex, 32 random bytes) |
| PAIR_CONFIRM | `accepted` (boolean) |
| PAIR_ERROR | `code`: EXPIRED, RATE_LIMITED, CHALLENGE_MISMATCH, CODE_MISMATCH, REJECTED, INCOMPATIBLE or PROTOCOL |

The listener shows the QR and opens a window for two minutes. Its TLS verifier accepts a key it does not trust only while that window is open. The window closes at expiry, after a successful pairing, after three failures or on cancel. Failures are wrong or spent challenges, broken commitments, codes the user rejects, rejections and protocol violations.

QR flow. The TLS client is the initiator.

1. The scanner refuses an expired QR. It connects expecting the `fp` pin. TLS fails on any other key, so the challenge never reaches an impostor. It sends `PAIR_HELLO(qr, challenge)`.
2. The listener spends the challenge on this first attempt, whatever happens next. It answers PAIR_ERROR on a closed window, a wrong or spent challenge, or another app or version. It sends no other metadata in that case.
3. PAIR_PEER goes from listener to scanner, then from scanner to listener. Each screen asks its user to approve the other device. Each side sends PAIR_CONFIRM with its user's answer and reads the other's. Pairing succeeds only if both approved. Only then does each side store the other's pin, installation, alias and platform. A rejection stores nothing.

Code flow (feature `pair.sas.v1`). This is commit-reveal numeric comparison, the construction of SAS-MCA and Bluetooth numeric comparison. The initiator connects without a pin, and the SAS then binds both keys.

1. `PAIR_HELLO(code, null)`, then PAIR_PEER both ways as above, but anonymous: a fresh random `installation` for this attempt and the platform's generic `name` (Mac, iPad, iPhone, Android or Dispositivo). The code window admits any key, so nothing that identifies the device or the user travels before both users confirm (security round 1, 2026-12-17). These anonymous frames are part of the transcript.
2. The initiator sends `PAIR_COMMIT(SHA-256("mochila-sas-commit-v1" ‖ nA ‖ fpI))`. The responder answers `PAIR_NONCE(nB)`. The initiator then sends `PAIR_REVEAL(nA)`. The responder aborts with CODE_MISMATCH if the reveal does not match the commitment. `fpI` and `fpR` are the raw 32-byte pins the two sides observed in TLS.
3. The transcript hash is SHA-256 over the wire bytes (length, kind and body) of every frame from PAIR_HELLO through PAIR_NONCE, in protocol order.
4. Both sides compute SHA-256("mochila-sas-v1" ‖ len(app) as one byte ‖ app ‖ fpI ‖ fpR ‖ nA ‖ nB ‖ transcript hash). They take the first four bytes as a big-endian integer modulo 10^6 and show it as six digits. Each user confirms that the codes match, and that answer is the approval. PAIR_CONFIRM is exchanged as above.
5. Only after both PAIR_CONFIRM(true) does each side send its real PAIR_PEER (stable installation, device alias, platform) and read the other's, over the TLS channel the confirmed code just authenticated. Each side stores that real PAIR_PEER. The comparison screen shows the generic platform name. Tests `testCodePairingDisclosesNamesAndInstallationsOnlyAfterBothConfirmations` / `codePairingDisclosesNamesAndInstallationsOnlyAfterBothConfirmations`; the SAS vectors are unchanged, since they cover the frames as sent.

Rationale: the initiator commits to nA before it sees nB, and the responder fixes nB before it sees nA. A relay that re-terminates TLS with its own key changes fpI on one side and fpR on the other. It must also commit towards the responder before it learns nA. It cannot steer both codes, so each attempt succeeds with probability about 10^-6. Three failures close the window. The `len(app)` byte and the two domain labels are additions to the original sketch: they separate the inputs and the commitment from the code. The TLS exporter is not needed. Every other message out of order, replayed or malformed aborts with PROTOCOL.

The QR method always works on an open window. A host advertises `pair.sas.v1` in HELLO and opens code-capable windows only if it enables code pairing. The Apple and Android apps enable it (decision 2026-12-17, accepted residual risk recorded in the [review](REVIEW.md#code-pairing-gate)). In the apps, both screens open a code window and dial each other's discovered unknown services. The lower pin initiates and the higher pin answers.

Security review round 2 (2026-12-17):

- Every `ep` host must be local: private or loopback IPv4 (10/8, 172.16/12, 192.168/16, 169.254/16, 127/8), link-local, unique-local or loopback IPv6 (fe80::/10, fc00::/7, ::1), or an mDNS name ending in `.local`. Anything else is `malformed` on decode and on encode, so scanning a QR never connects to an internet host. The emulator harness's 10.0.2.2 and adb-forwarded 127.0.0.1 are local. Hosts drop non-local interface addresses before they encode the QR.
- A device never pairs with its own key. A scanner whose QR `fp` equals its own pin fails before it connects, with «Este código es de este mismo dispositivo». A pairing session whose TLS peer pin equals the local pin fails with REJECTED.
- On the listener, an attempt that fails before it presents the QR challenge (wrong or spent challenge, another app or version, or a protocol error before PAIR_HELLO is admitted) closes only that connection and counts as one failure. A connection that closes without sending any frame presented nothing and does not count (security round 1, 2026-12-17): the higher pin's code probe and a second resolved endpoint of the same device would otherwise use up the user's attempts. The handshake cap and the 10 s timeout bound such connections (tests `testAConnectionClosedBeforeHelloDoesNotCountAsAFailure` / `aConnectionClosedBeforeHelloDoesNotCountAsAFailure`). The QR stays on screen until the window closes (three failures, expiry, cancel or success). A failure after the challenge was spent still ends the pairing. Leaving the foreground cancels the window on both platforms.
- Pairing an installation that is already trusted under another key replaces that key. In the same transaction the old pin, its grants, pending transfers and acknowledgements are forgotten. The host then shows `keyChanged` («La identidad de «nombre» cambió. Se reemplazó la vinculación anterior y sus selecciones.»). This round does not yet detect a trusted alias or endpoint that starts presenting another key outside pairing. It still appears as an untrusted service.

Local network only (RFC «Connection lifecycle» 5; security round 1, 2026-12-17). Apple listeners and dials prohibit cellular interfaces. Both platforms accept an inbound connection, before any TLS byte, and keep an outbound one only when the remote address is private, loopback or link-local IPv4 (IPv4-mapped IPv6 counts as its IPv4), loopback, link-local or unique-local IPv6, or a global IPv6 address that shares the local end's /64 prefix (hosts of one LAN share it; an internet host reaching a cellular address never does). An Apple dial by name whose resolved address is not reported is kept, since cellular is already excluded. Tests `testOnlyLocalNetworkPathsAreAdmitted` / `onlyLocalNetworkPathsAreAdmitted`.

Forgetting a device closes its open connections and drops its pin and grants. Content already received stays. The listener then refuses that key until a new pairing.

## Discovery

Decided 2026-12-16. Each device advertises the DNS-SD service `_mochila._tcp` in `local.`. The instance name is `mochila-` followed by 12 random lowercase hex digits. A new name is drawn every time advertising starts. The TXT record holds exactly two keys: `v` with the protocol major version (`1`) and `app` with the app ID. Browsers ignore services whose `app` differs or whose `v` is not `1`, and they ignore their own name. A discovered service never identifies a peer. The initiator learns which peer it reached only from the TLS pin. A connection that fails pinning means another device, and it does not count as a failed round.

Only the lifecycle engine starts browsing, advertising, listening or connecting, and only while the consent policy allows it. While paused, an open pairing window allows browsing, advertising and listening (code pairing has the lower pin dial a discovered service) but never exchange with trusted peers. For simultaneous connections between one pair, each side keeps the connection initiated by the lower pin, compared as lowercase hex. Two incoming connections from the same peer are not simultaneous: the peer only redials once its side of the older one is gone, so the newer one replaces the older (engine fixes round 1). Failed rounds wait between half and all of min(cap, base·2^(n−1)) before retrying, with the default base 2 s and cap 300 s. A manual request ignores this delay.

## Capacity estimate

Decided 2026-12-16. The [capacity vectors](../../../sync/conformance/capacity/vectors.json) pin the receiver's local estimate behind CAPACITY. Only the rounded MB values and `ready` go on the wire.

1. Download counts each missing hash once across every plan in the batch. The largest announced length wins, minus the verified local length.
2. Peak adds the download, the largest scratch of any single plan, every extra final copy, every journal growth and a 5 MB safety reserve. Plans apply serially, so scratch takes the maximum and is not summed. An empty batch has peak 0.
3. Any unknown apply bound makes the estimate unmeasured. An unmeasured estimate is not ready and reports no deficit.
4. `ready` compares exact peak bytes with exact free bytes. When the whole batch does not fit, plans are admitted in offer order while the running estimate stays ready, and the rest are deferred to a later round.
5. The estimate shown before approval (from ROOTS sizes, not CAPACITY) counts only the grant's delta: a document both devices already hold at the same head (the peer's acknowledged head equals the local head) counts 0, so expanding a grant by a small document never asks for the space of what is already synced. A container the peer disclosed keeps its whole size (engine fixes round 1).

## Reconciliation, review and deletion

Decided 2026-12-16. The [reconciliation corpus](../../../sync/conformance/reconcile) pins these rules. Both engines implement them in `SyncReconciler`, `SyncSubtreeCheck`, `SyncReviewLedger` and `SyncTrashLedger`.

1. **Actions.** Each document is decided from its graph relation and the kinds of both heads.
   - `same` acknowledges.
   - `ancestor` pulls, or moves the document to trash when the remote head is a deletion.
   - `descendant` pushes. It keeps the deletion when the local head is a deletion.
   - `needs_history` asks for history and `abort` stops the document.
   - With no local head, the device pulls new content. A deletion of a document it never held changes nothing.
   - `divergent` and unknown bases go to review with the reason `divergent`, `unknown_base` or `edit_versus_delete`. A divergent case where exactly one side deleted is `edit_versus_delete`.
   - One exception for `divergent` and unknown bases: if the local head is a deletion whose payload has expired, the marker wins (`keep_deleted`). The long-offline peer still sees its own edit against the deletion and keeps it in its own review.
2. **Derived IDs.** Some IDs must stay stable on retry without extra state. Each is built from the first 16 bytes of SHA-256(label), with the version nibble set to 8 and the RFC 4122 variant. The labels are:
   - `review:<doc>:<lo>:<hi>`. The two heads are in UTF-8 order, so both peers derive the same review ID.
   - `resolution:<installation>:<review>`, `fork:<installation>:<review>` and `fork-rev:<installation>:<review>`.
   - `restore:<installation>:<deletion>`.
   Including the installation keeps two devices that resolve the same review from producing one revision ID with different digests.
3. **Durable review.**
   - A review opens in `waiting`. When this device's work advances, the review keeps its ID and its durable remote input and is recomputed against the latest head. When the peer's branch advances, the review returns to `waiting`.
   - A review-mode plan is checked as an apply plan. One transaction then stores the remote snapshot (adapter), the manifest, the revision, the review (`ready`) and a `stored` receipt. Heads and the acknowledged cursor do not move.
   - A replay with identical metadata returns the stored receipt. A plan ID reused with different metadata is INVALID_OBJECT.
   - Resolution is refused while the review is `waiting`. Resolving commits the adapter choice, the `sync.fork` mapping and the two-parent revision (parents in ascending order) together.
   - «Conservar ambas» also creates the forked document with a first revision that has no parents. It propagates only if an active grant's outgoing roots cover it.
4. **Deletion.**
   - Only `delete` manifests delete. The affected documents are the deleted document plus the `affected` IDs this device holds.
   - Before a subtree deletion is applied, each held document in the subtree is decided against the peer's head. If any document needs history, history is requested first. Any other action besides `trash`, `acknowledge` or `keep_deleted` holds the whole subtree for review, and so does a held document the deleting peer did not advertise.
   - Retention runs 30 days from local receipt, and a replayed deletion keeps the original receipt time.
   - Maintenance purges only expired payloads that no pending review pins. It keeps the compact marker.
   - Restore is allowed only within retention. It exports a `restore` manifest whose single parent is the deletion.

## Libreta documents

Decided 2026-12-16 with the Libreta adapter (M11). The [Libreta sync fixtures](../../../libreta/conformance/sync) pin these payloads in Swift and Kotlin, and [sync-structural-types.txt](../../../libreta/conformance/sync-structural-types.txt) lists the structural IDs.

- Documents are folders and notebooks. Each folder is its own document whose root record is `libreta.folder.v1` `{id, title, parentId}`. A folder document never lists its children: a notebook names its folder.
- A notebook document has the root `libreta.notebook.v1`, which is the `.libreta` v1 notebook object (`id`, `title`, `cover`, `defaultPaper`, `createdAt`, `updatedAt`) plus `sortKey` and nullable `folderId`. Favorite, opened time, last page and trash state stay local.
- Its live pages are `libreta.page.v1`: the page row snapshot (`id`, `notebookId`, `sortKey`, `paper`, `background`, `bookmarked`, `createdAt`, `updatedAt`) without `deletedAt`. Trashed pages are omitted, so a remote page removal trashes the local page. Page sort keys need not be unique in an image (a key freed by a purge on one device is reused while the peer still holds that page in its Papelera): the receiver accepts ties and orders by (sort key, page id), and a local restore re-keys a page whose key a live page of its notebook now holds to just after it.
- Elements use the element allowlist with the row snapshot (`id`, `pageId`, `kind`, `zKey`, `data`, `stroke`, `createdAt`, `updatedAt`). Stroke data stays LBS1 base64, byte for byte. A pencil stroke without `grain` is exported with its seed made explicit, so its grain survives a new native ID.
- Each PDF background asset of the notebook gets one `libreta.pdf.v1` record `{id, assetHash}`. Its ID is derived, not mapped: the first 32 hex digits of SHA-256(`libreta.pdf:` + notebook UUID + `:` + hash), formatted 8-4-4-4-12. A page with a PDF background refs that record.
- Native IDs are replaced with logical UUIDs: `id`, `parentId`, `folderId`, `notebookId` and `pageId`. A folder outside the receiver's visibility becomes null. Asset IDs are already SHA-256 hashes and stay as they are. Images (cover, image background and image elements) are listed in the `assets` of the record that uses them, and the PDF in its `libreta.pdf.v1` record.
- Refs: a page refs its notebook record and its PDF record. An element refs its page. Payloads are LibretaCore canonical JSON with sorted keys, no whitespace and the shared number format, identical in Swift and Kotlin.
- A folder or notebook that is trashed or gone exports `delete` with `affected` = [doc]. Paths, `openedAt`, `lastPageId`, `favorite` and `deletedAt` never appear in payloads.
- Placement (fix round 1, 2026-12-17; replaces the M13 two-peer slice note). The library's logical ID is the same on every device: the first 32 hex digits of SHA-256(`libreta.library`), formatted 8-4-4-4-12 (`0db8ab28-937f-a048-2911-937a863776c4`). A library grant on one device therefore names the other device's library too («Library scope unions both libraries»). Export widens the engine's per-document visibility with the union of the device's active grants with any peer (security review round 2: a proposed or locally approved grant discloses nothing; the round that activates a grant captures again before heads are compared), so a `parentId`/`folderId` travels whenever its folder is in some grant, and the library ID travels as the parent of a root-level folder or notebook whenever a grant covers the whole library. Null still means «parent redacted». When that union changes, every document in the old or new union is captured again, so a notebook captured before its folder was granted gains its `folderId`. Unchanged exports are skipped. One consequence: a peer may receive the ID of a folder it is not granted (accepted exception, REVIEW.md «Accepted exceptions»).
- On apply, null keeps the local placement of an existing document, and a new one lands at the root. The library ID means the root, so a move to the root propagates inside a library grant. A known live folder is used as is. A folder that has not arrived, or that this device is not granted, is never created as a placeholder: the document keeps its placement and waits in `libreta_sync_pending_parents` (created on enable and again, if missing, by each apply; never at migration). When that folder's revision arrives, waiting documents move under it. Notebooks are re-homed by their `folder_id` only, keeping the received sort key and `updatedAt`, so adoption is not captured as a local edit. While a document waits, its export names the awaited folder rather than its temporary placement, even when that folder is outside every grant of this device (fix round 2): the ID came from the received revision, so nothing local is revealed, and an edit made while waiting exports the same `folderId` before and after adoption, so adoption is never captured as a new revision. A grant on that folder already covers what waits for it. A received live document never stays in a folder that is missing or in the local trash, where the trash purge of that folder would hard-delete it: like a local restore, it goes to the root and waits in `libreta_sync_pending_parents` for that folder (the named one, or the trashed local one when the parent is null), so a revision that revives the folder adopts it. The stores refuse a trashed parent.
- Grants keep covering trashed documents that were already synced, so their deletes reach the peer, and the peer's revisions for them are compared instead of refused. A remote folder `delete` trashes that folder only. Its live child folders and notebooks first move to its parent, or to the root, without touching their sort keys. Each child the sender also deleted arrives as its own `delete` and is checked against the local head: a child with concurrent local edits becomes a review instead of being trashed, and a child the sender never had stays live. `affected` stays [doc].
- Lecturas handoffs (RFC «Exclude partial Lecturas handoffs»). A receive from Lecturas, including its staging, is one store write and one generation, so a capture exports the whole target notebook or nothing. `notebook_links` and `received_items` are not synced: they stay on the device that received the handoff. A Lecturas send for the same book on another device therefore creates a separate «Notas — <Título>» notebook there, and the two sync as independent documents. Tests: `LibretaSyncLecturasHandoffTests` and Kotlin `LibretaSyncHandoffTest`.
- The adapter keeps every record payload it exports or applies in `libreta_sync_objects` (hash → payload, created on enable). `holds` answers from it and from the asset files, so a later revision fetches only changed records (one stroke on a 20 MB PDF moves about 2 KB: manifest, page and element), and a relay serves revisions it received. On enable and after each purge (fix round 2), payloads that no current head manifest, queued plan or open review references are deleted, so a notebook purged after the retention leaves no text or strokes behind; review inputs keep their own copy, and a payload collected too early is only fetched again. Lienzo's `lienzo_sync_objects` is not collected yet.
- A scope proposal is approved on the receiving device only by an explicit user action before the session (`LibretaSyncService.approve(peer:)`, `libreta sync approve`), consumed by the next proposal from that peer; without it the proposal is declined.
- The `libreta` CLI identity is a P-256 key in a 0600 file, `<library>/sync-identity/libreta.p256`. It is for the CLI and tests only; the apps keep theirs in the Keychain or the AndroidKeyStore.

## Lienzo records

Decided 2026-12-16 with the Lienzo adapter (M19). The [board fixture](../../../lienzo/conformance/sync/board.json) and its [expected records](../../../lienzo/conformance/sync/board.expected.json) pin these rules in Swift and Kotlin.

- A board is a document. Its manifest holds one `lienzo.root.v1` record (the board row, ID = the document ID), one record per live card typed by its kind (`lienzo.note.v1`, `lienzo.column.v1`, `lienzo.board.v1` for a child-board card, …) and one `lienzo.connection.v1` per live connection whose endpoints are live cards of the board. Structural IDs live in [sync-structural-types.txt](../../../lienzo/conformance/sync-structural-types.txt).
- Payloads are canonical JSON. Root: `createdAt`, `id`, `parentId`, `title`. Card: `color`, `content`, `createdAt`, `h`, `id`, `parentItemId`, `sortIndex`, `w`, `x`, `y`, `z`. Connection: `color`, `createdAt`, `fromId`, `id`, `label`, `style`, `toId`. Every key is present; absent values are null. `content` holds only the set fields of the native card content.
- Reals (coordinates, sizes, `sortIndex`, `createdAt` in seconds since 1970) are strings of the 16 lowercase hex digits of their IEEE-754 binary64 bits, because canonical JSON carries integers only. -0 is written as 0. Non-finite values are invalid.
- Excluded: `kind` (the type carries it), `boardId` (the root owns every record), `deleted` (deletion is a delete revision), the links index, `items_fts`, `boards_fts` and the x/y of a card inside a column, which are null because the column derives them. `version`, `updatedAt`, `updatedBy` and `permission` stay local (recommended), so agent authorship and permissions never travel.
- Refs: a card in a column refs its column; a connection refs both endpoints.
- IDs are logical UUIDs from a per-library map. A board the receiver may not see is replaced by the unavailable target `00000000-0000-0000-0000-000000000000` in `linkedBoardId` and in `lienzo://b/<id>` deep links, and the card part (`linkedItemId`, `#<id>`) is dropped. A hidden parent board becomes a null `parentId`. No hidden ID, title or path appears in the records.
- Assets keep their SHA-256 (the native asset ID) in `assetId`, `imageAssetId` and `iconAssetId`, and the record lists them with size and MIME.
- Pending agent batches never leave the device: each entity a pending batch touched is exported as the `before` of its first pending change, and the change feed defers the whole board until the batch is accepted or discarded.
- Apply (M20) validates every record before writing: supported type, exact canonical payload, digest and size, `refs` equal to the column parent or both endpoints, a column parent that is a column record of the same manifest, connection endpoints that are card records of the manifest, `content` asset keys equal to the descriptor assets, and every asset staged or already local. One unsupported type (`UNSUPPORTED_TYPE`) or invalid record (`INVALID_OBJECT`) blocks that board only.
- The board is written in one batch under actor `sync:<first 12 hex of the peer fingerprint>`, skipping permission checks, with coordinates and sizes clamped as for imports and kinds never converted. Unknown logical IDs get new local IDs. The unavailable target stays as a dangling `linkedBoardId`, which the app shows as unavailable. A missing parent board leaves the board at the root until a `lienzo.board.v1` card for it arrives. Columns are laid out and the links index rebuilt after the write. Payloads become held objects so a repeat transfers nothing; a repeat with identical content changes nothing and spends no generation.
- A delete revision soft-deletes that board only, through the normal delete path (recoverable). Its live child boards are first detached to the root, like Libreta folders: each child the sender also deleted arrives as its own `delete` and is checked against the local head, so a child with concurrent local edits becomes a review instead of being deleted, and a child the sender never had stays live. `affected` stays [doc]. Scope exit detaches the board to the root and never deletes it. An open editor with unsaved changes on the board makes apply return `deferred`.
- A target this device received as a logical ID but does not hold yet (a child board that has not arrived) keeps its mapped logical ID on export, subject to the receiver's visibility, so forwarding a board never cuts a link. Only a local target with no mapping and no row is exported as unavailable.
- Visibility on export (M20 slice): the engine captures one revision per local change for every peer and passes only the document itself as visible, so the Lienzo adapter widens it to the union of the documents in this device's active grants with any peer (security review round 2: proposed or locally approved grants disclose nothing). When that union changes, the next capture exports every board in the old or new union again. A card or deep link naming another shared board keeps its target; a board outside every grant stays unavailable. Per-peer projection (RFC «Lienzo moves across grants») is not implemented yet: with two peers holding different scopes, a logical board UUID inside one peer's scope may appear in a revision the other peer receives, never its title or content.
- Board moves (M20 slice; no move groups, an accepted exception in REVIEW.md «Lienzo board moves without move groups»): the exporter captures a move as separate revisions of the child, the old parent and the new parent with `group` null, so the parts apply in separate transactions. Apply keeps the tree consistent meanwhile: an update that drops a board's ownership card detaches that child to the receiver's root (unless it already hangs under another board there) and forgets its declared parent, so a child is never left under a parent with no card for it and the old parent is never echoed back. Fix round 2: rows «Both» and «Destination only» converge in one round (tests `TreeChangeTests`/`TreeChangeTest`). Row «Source only» converges too: the receiver used to plan the child back (base null) while it still sat in its recursive scope, and the source, holding it outside its scope, answered `UNAUTHORIZED` and closed the round. The session engine now never offers a document the peer has acknowledged (an applied-cursor row exists) but does not advertise in HEADS: the peer holds it outside its scope and would refuse it. The parent's update then detaches the child on the receiver, so the next round is clean (`testMoveOutOfTheSharedSubtreeDetachesTheChildOnThePeer`, `moveOutOfTheSharedSubtreeDetachesTheChildOnThePeer`). Scope exit (fix round 1, 2026-12-17): a board that leaves every active grant while still held here (moved under an unselected parent, or deselected) exports as an `exit` manifest (root null, no records, `affected` [doc], no destination) until it is back in scope; the adapter records it in `lienzo_sync_exits` when the change feed sees the scope shrink. The engine compares and sends an `exit` head the peer acknowledged, like a deletion, so the receiver applies it (the board stays, detached at its root) and stores the exit head behind the «… salió de la selección» notice. Later edits on either side stay local: the sender keeps exporting the same exit, and the receiver's copy is outside its scope. A board moved back into the selection exports an `update` after the exit, and the receiver places it under its parent again (`testMoveBackIntoTheSharedSubtreeAfterAScopeExit`). Every delivery order of the parts, in one round or interrupted at any point, converges to the same tree with single ownership and no hidden destination title or ID (`MovePermutationTests` / `MovePermutationTest`).
- Apply is untracked (fix round 2): the applier's write sets `Writer.tracksSyncChanges = false`, so the received revision and what it implies (adopting or releasing a child, the parent ownership card a received deletion removes) mark no board dirty; marks already present stay. A tracked implied write became a local revision at the engine's pre-apply generation recheck and held the next plan of the round as `STALE_BASE` (a move left in conflict for good).
- Plan order (`planOrder`, fix round 2): trashed boards whose parent is live first (deleted in place, so their parent's update never releases them out of a recursive scope), then live boards parents first, then boards not held, then other trashed boards deepest first.
- Scope keeps synced deletions (fix round 2): the library root and recursive roots include trashed boards that have a logical ID, so a peer that still advertises a deleted board finds it in scope and receives the delete instead of `UNAUTHORIZED`.
- Change feed (fix round 2): the adapter's cursor is the store's `sync_generation` plus one (cursor 0 means «never captured»), and `enable` also moves `sync_generation` from 0 to 1, so the engine cursor leaves 0 after the first capture and a library synced without edits reaches «Al día». A board with a card whose asset row or file is missing here is deferred (the exporter refuses it with `INVALID_OBJECT`, never dropping the asset field) and the feed's generation stays below its dirty mark, so it is retried once the file is back.
- Durability (fix round 2): the library connection switches to `synchronous=FULL` when sync tracking is enabled and before any sync transaction, so COMMITTED/STORED follow a durable commit.
- The library root («Todo Lienzo») has the same logical ID on every device, `6c69656e-7a6f-4000-8000-6c6962726172`, so a receiver recognizes a library selection it does not own and expands it over its own boards («Library scope unions both libraries»). It is never a board or a document. Builds before this fix mapped a random per-device ID to the local key `library`; that mapping still expands to the whole library locally.
- Scope of a recursive root on the receiver (M20 slice): the root itself counts before it arrives (or while it is in trash); besides live descendants, a received board that declared the root (or one of its descendants) as parent and is still detached waiting for its ownership card counts, and so does the target of a `lienzo.board.v1` card of an in-scope board that has not arrived yet. The adapter keeps the declared parent of each received board in `lienzo_sync_parents` (created by `enable`, never by a migration) and exports it as `parentId` while the board is detached, so an interrupted or blocked round never echoes a detachment or a redaction back, and later rounds never see the waiting board as out of scope (`UNAUTHORIZED`).
- CLI (M20 slice, Swift only, for interop and tests): `lienzo sync identity|trust|propose|revoke|status|serve|connect` run real sessions with the key in `<library>/.sync/identity`; `serve` prints `{listening, port, pin}` and then one line per session `{end, sent, received, bytesIn, bytesOut, errors, peer}` with receipts by document. `trust --pin` stands in for pairing in tests; the apps pair with a QR or code.
- Trash (M28): every user deletion, local or synced, records one trash entry per deleted board subtree (with its ownership card) or per deleted card (with its connections), in schema v2 `trash` and `trash_members`. Undo and discard of pending work are not trash. Restore brings the members back; a board returns under its old parent with its card (re-created when missing) when that parent is live, else at the root. Purge ends restorability and keeps the soft-deleted rows as markers. The adapter's `restore(doc:)` and `purge(doc:)` act on the board's latest entry.

## Review storage, existing libraries and move groups

Decided 2026-12-16 with M26 (and the app side of M25 and M27). `SyncDuplicates`, `SyncMoveGroupCheck`, `LienzoSyncReviews` and `LibretaSyncReviews` implement these rules in Swift and Kotlin.

1. **Review inputs.** `storeReviewInput` keeps the received canonical manifest and every record payload (Lienzo in its held objects and `lienzo_sync_reviews`; Libreta in `libreta_sync_reviews` and `libreta_sync_review_objects`), stores the received assets in the library and pins the asset hashes of both inputs (`lienzo_sync_pins`; Libreta `libreta_sync_pins` with reason `review:<id>`, which `collectGarbage` respects). The document itself does not change. Tables are created on enable or first use, never by a migration.
2. **Resolution.** «Conservar esta versión» writes nothing. «Usar la versión recibida» applies the stored input like a sync apply; a received deletion trashes the document. «Conservar ambas» writes the received branch as a new document under the fork ID: Lienzo creates a board beside the original (same parent, with a new ownership card) whose cards and connections get IDs derived as `fork-item:<fork>:<id>` and `fork-connection:<fork>:<id>`, and turns child-board cards into reference cards so no board gains a second owner; Libreta creates a notebook in the same folder whose pages and elements get `fork-page:` and `fork-element:` IDs and whose PDF records are recomputed for the new notebook. «Conservar ambas» is refused (INVALID_OBJECT `review.choice`) when the received side is a deletion. Resolving unpins the review's assets; the stored inputs stay as the archive.
3. **Existing libraries.** After library-scope activation and before the first transfer, `SyncDuplicates.suspected` lists each local and remote folder or document with the same kind and normalized title (NFC, whitespace collapsed and trimmed, lowercased) and different logical IDs. Library roots and IDs that either side already shares are never candidates. By default nothing changes: both documents keep independent lineages. A confirmed link gives the local document the remote ID (`SyncAdapter.relink`) under a parentless revision `link:<installation>:<remote>` and records `sync.link`. The next comparison sees disjoint histories, so it is an unknown base and goes to review. It is refused when this device already holds the remote document.
4. **Move groups.** A group commits only when every member's local head equals its plan base. Otherwise `SyncMoveGroupCheck.hold` applies nothing and opens a review for each stale member that has a local head; heads do not move.
5. **Trash (app side).** Libreta `restore(doc:)` restores a trashed folder (with its subtree) or notebook and fails when the document is gone; `purge(doc:)` deletes a trashed document for good and ignores live or missing ones.

## Byte vectors

Hexadecimal examples include the big-endian length and kind. Both implementations must decode the same bytes. Whitespace and key order in other valid JSON encodings may differ.

| Meaning | Hex |
| --- | --- |
| Binary payload abc | `0000000402616263` |
| Invalid zero length | `00000000` |
| Invalid unknown kind | `0000000103` |
| Minimal HELLO advertising only page support | `00000070017b2274797065223a2248454c4c4f222c2276223a312c22617070223a226c696272657461222c2261646170746572223a312c226665617475726573223a5b5d2c227479706573223a5b226c6962726574612e706167652e7631225d2c226d61784279746573223a313034383537367d` |

Before release, run Swift → Kotlin and Kotlin → Swift round trips with an annotated PDF and a board containing a column, connection and child reference. Compare logical records and original asset hashes. Repeat with an unsupported page version, a hidden parent and an interrupted move. Require no partial publication. Status (fix round 1, 2026-12-17): the annotated PDF and the board with a column, connection, child board, ref, image, link and video card run in both directions (`SyncInteropTest` in each app). For Libreta, the unsupported-type case runs in both directions (`SyncInteropTest.unsupportedType*`, fix round 2) by narrowing the receiver's HELLO types to model an older build: the Kotlin receiver through its adapter, the Swift receiver through the hidden test flag `libreta sync serve --without-type <id>` (a test-environment substitute, never product behavior). A page version cannot be produced by the current builds, so an element type (`libreta.text.v1`) stands in; the engine path is the same. For Lienzo, the unsupported-type case runs in both directions with `lienzo.video.v1` (`SyncInteropTest.unsupportedType*`), the Swift receiver through `lienzo sync serve --without-type <id>` (the same test-environment substitute); the Kotlin → Swift case places both boards under an unshared parent, so it is also the hidden-parent round trip (Swift → Kotlin: the fixture board's hidden parent «Privado»). A Swift move out of the selection reaches Kotlin as a scope exit (`moveOutOfTheSelectionSwiftToKotlinSendsAScopeExit`). For Lienzo, the interrupted move runs Swift → Kotlin (`SyncInteropTest.interruptedMoveSwiftToKotlinConvergesOnReconnect`): the Swift CLI moves a child between two shared boards, the TLS connection drops right after Kotlin commits the first part, and Kotlin reconnects; it ends with single ownership, no orphan card, no review and digests equal to the sender's. It exposed a receiver bug, now fixed in both adapters: the transient detachment that an applied parent causes (its card for the child removed before the new parent's card arrives) was recorded as a local scope exit, so the receiver sent an `exit` for the child and re-exported the old parent with the child's deep links redacted, which opened a review and erased the sender's links. An apply now records in the stored scope every scope change it causes (`absorbScopeChange`); a received `exit` keeps its earlier rule. The child's own revision may arrive one round later, once the new parent's card brings it back into the receiver's scope; its content already matches. The reordered move (all four visibility rows) is covered within each language by `MovePermutationTests` / `MovePermutationTest`, and the interruption also by `HierarchyTests` / `HierarchyTest`. Remaining: a cross-language hidden-parent test for Libreta.
