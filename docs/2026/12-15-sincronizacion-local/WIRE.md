# Personal sync v1 · Interoperability contract

Companion to the [RFC](RFC.md#session-protocol-v1). The RFC frame limits apply. All fields below are required unless nullable. Field names are case sensitive. Objects use UTF-8 JSON. Reject duplicate or unexpected fields and unknown message types. Extensions require a negotiated version. UUIDs and SHA-256 strings follow the RFC. Arrays of IDs contain no duplicates. Byte counts are nonnegative integers. A digest covers the exact received bytes before decoding. Forward immutable bytes unchanged.

## Session and grants

Use the message signatures in the RFC with the following types. Each list message ROOTS, HEADS, OBJECTS and SUBSCRIBE also carries boolean `last`. Accumulate pages in order until true. Never activate a partial list. Only one scope proposal and one active object stream at a time. Multiple plans may queue.

- HELLO uses integer `v=1`, string `app` (libreta or lienzo), integer `adapter=1`, arrays of strings `features` and `types`, and integer `maxBytes` per object. A wrong app, protocol or adapter ends negotiation with INCOMPATIBLE before metadata. Unknown features are ignored. Required type IDs outside the intersection block only the affected plan.
- ROOTS entries contain `id` (UUID), `kind` (library, folder or document) and `title` (string). SUBSCRIBE carries an epoch UUID and roots of the form `{id,recursive}` with boolean recursion. Library and folder require recursion. Library includes both approved library roots. Effective scope is the deduplicated union. The proposed list is immutable within its epoch.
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
| ROOTS | `entries` of `{id,kind,title}`, `last` |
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

## Byte vectors

Hexadecimal examples include the big-endian length and kind. Both implementations must decode the same bytes. Whitespace and key order in other valid JSON encodings may differ.

| Meaning | Hex |
| --- | --- |
| Binary payload abc | `0000000402616263` |
| Invalid zero length | `00000000` |
| Invalid unknown kind | `0000000103` |
| Minimal HELLO advertising only page support | `00000070017b2274797065223a2248454c4c4f222c2276223a312c22617070223a226c696272657461222c2261646170746572223a312c226665617475726573223a5b5d2c227479706573223a5b226c6962726574612e706167652e7631225d2c226d61784279746573223a313034383537367d` |

Before release, run Swift → Kotlin and Kotlin → Swift round trips with an annotated PDF and a board containing a column, connection and child reference. Compare logical records and original asset hashes. Repeat with an unsupported page version, a hidden parent and an interrupted move. Require no partial publication. These are acceptance requirements, pending implementation.
