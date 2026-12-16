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
4. ERROR(code,id) uses a nullable operation UUID for session failures. INCOMPATIBLE and UNAUTHORIZED close the session. UNSUPPORTED_TYPE, NO_SPACE, STALE_BASE and INVALID_OBJECT stop the affected plan or whole move group. CANCEL(id) stops uncommitted work. DONE(epoch) closes a direction only after all plans have outcomes. Never use DONE as evidence of a document commit.

## Byte vectors

Hexadecimal examples include the big-endian length and kind. Both implementations must decode the same bytes. Whitespace and key order in other valid JSON encodings may differ.

| Meaning | Hex |
| --- | --- |
| Binary payload abc | `0000000402616263` |
| Invalid zero length | `00000000` |
| Invalid unknown kind | `0000000103` |
| Minimal HELLO advertising only page support | `00000070017b2274797065223a2248454c4c4f222c2276223a312c22617070223a226c696272657461222c2261646170746572223a312c226665617475726573223a5b5d2c227479706573223a5b226c6962726574612e706167652e7631225d2c226d61784279746573223a313034383537367d` |

Before release, run Swift → Kotlin and Kotlin → Swift round trips with an annotated PDF and a board containing a column, connection and child reference. Compare logical records and original asset hashes. Repeat with an unsupported page version, a hidden parent and an interrupted move. Require no partial publication. These are acceptance requirements, pending implementation.
