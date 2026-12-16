package dev.mochila.sync

/** The negotiated protocol, app and adapter versions a manifest must carry (the HELLO triple). */
data class SyncProtocolId(val v: Long = 1, val app: String, val adapter: Long = 1)

/** A binary asset referenced by a record, by content (WIRE.md «Manifest and records»). Never a file path. */
data class SyncAssetRef(val hash: Sha256Hex, val bytes: Long, val mime: String)

/** One logical record of a revision: its payload is the immutable object [hash] of length [bytes]. */
data class SyncRecordDescriptor(
    val id: WireUuid,
    val type: String,
    val hash: Sha256Hex,
    val bytes: Long,
    /** Records of the same manifest this one requires, ascending. */
    val refs: List<WireUuid>,
    /** Ascending by hash. */
    val assets: List<SyncAssetRef>,
)

/** The move group a revision belongs to (RFC «Lienzo moves across grants»). */
data class SyncMoveGroup(
    val id: WireUuid,
    /** Visible member documents, ascending; includes the manifest's own document. */
    val members: List<WireUuid>,
)

/**
 * An immutable revision manifest (WIRE.md «Manifest and records»). Its canonical bytes are what HEADS and HISTORY
 * digest and what PLAN binds through `manifestHash`.
 */
data class SyncManifest(
    val v: Long = 1,
    val adapter: Long = 1,
    val app: String,
    val doc: WireUuid,
    val rev: WireUuid,
    val author: WireUuid,
    val parents: List<WireUuid>,
    val kind: SyncHeadKind,
    val root: WireUuid?,
    val records: List<SyncRecordDescriptor>,
    val affected: List<WireUuid>,
    val group: SyncMoveGroup?,
) {
    val protocolId: SyncProtocolId get() = SyncProtocolId(v, app, adapter)

    /** The type IDs the records use, deduplicated and ascending by UTF-8 bytes: what PLAN `requiredTypes` must list. */
    val requiredTypes: List<String>
        get() = records.map { it.type }.distinct().sortedWith { a, b ->
            if (a == b) 0 else if (SyncWire.precedes(a, b)) -1 else 1
        }
}

/** Why a manifest was rejected. [path] names fields and indexes only, never values, so it is safe to log. */
class SyncManifestException(val code: Code, val path: String = "") :
    Exception(if (path.isEmpty()) code.id else "${code.id} at $path") {
    enum class Code(val id: String) {
        INVALID_UTF8("invalid_utf8"),
        INVALID_JSON("invalid_json"),
        DUPLICATE_KEY("duplicate_key"),
        NOT_OBJECT("not_object"),
        UNEXPECTED_FIELD("unexpected_field"),
        MISSING_FIELD("missing_field"),
        WRONG_TYPE("wrong_type"),
        INVALID_VALUE("invalid_value"),
        DUPLICATE_ID("duplicate_id"),
        UNSORTED("unsorted"),

        /** A ref or the root names a record missing from the manifest. */
        MISSING_REF("missing_ref"),

        /** One hash is listed with two different lengths. */
        INCONSISTENT_SIZE("inconsistent_size"),

        /** Otherwise valid, but the bytes are not canonical JSON. */
        NOT_CANONICAL("not_canonical"),
    }
}

private typealias ME = SyncManifestException
private typealias MC = SyncManifestException.Code

/**
 * Decodes, validates and encodes manifests. Checks run in a fixed order so Swift and Kotlin report the same first
 * failure: JSON, the member sets, each field in table order, the expected protocol, the cross-field rules and finally
 * canonical form (WIRE.md «Manifest and records»). Must stay in step with Manifest.swift.
 */
object SyncManifestCodec {
    /** Table order of the manifest fields (encoders emit them sorted, as canonical JSON requires). */
    val fields = listOf("v", "adapter", "app", "doc", "rev", "author", "parents", "kind", "root", "records", "affected", "group")
    private val recordFields = listOf("id", "type", "hash", "bytes", "refs", "assets")
    private val assetFields = listOf("hash", "bytes", "mime")
    private val groupFields = listOf("id", "members")

    /** Decodes [bytes] as a manifest for the session [expecting] (null skips that comparison). */
    fun decode(bytes: ByteArray, expecting: SyncProtocolId?): SyncManifest {
        val json = try {
            StrictJson.parse(bytes)
        } catch (e: StrictJsonException) {
            throw ME(
                when (e.code) {
                    StrictJsonException.Code.INVALID_UTF8 -> MC.INVALID_UTF8
                    StrictJsonException.Code.INVALID_JSON -> MC.INVALID_JSON
                    StrictJsonException.Code.DUPLICATE_KEY -> MC.DUPLICATE_KEY
                },
            )
        }
        if (json !is SyncJson.Obj) throw ME(MC.NOT_OBJECT)
        val manifest = try {
            structure(json)
        } catch (e: SyncMessageException) {
            throw ME(MC.entries.firstOrNull { it.id == e.code.id } ?: MC.INVALID_VALUE, e.path)
        }
        validate(manifest, expecting)
        if (!CanonicalJson.isCanonical(bytes)) throw ME(MC.NOT_CANONICAL, "manifest")
        return manifest
    }

    /** Canonical bytes of a valid manifest. Refuses one that [decode] would reject. */
    fun encode(manifest: SyncManifest): ByteArray {
        val data = CanonicalJson.encode(json(manifest))
        if (decode(data, manifest.protocolId) != manifest) throw ME(MC.INVALID_VALUE, "manifest")
        return data
    }

    private fun structure(json: SyncJson): SyncManifest {
        val f = SyncMessageCodec.Fields(json, "manifest", fields)
        val v = f.positiveCount("v")
        val adapter = f.positiveCount("adapter")
        val app = f.string("app", SyncWire::isAppId)
        val doc = f.uuid("doc")
        val rev = f.uuid("rev")
        val author = f.uuid("author")
        val parents = f.uuids("parents", maxCount = 2)
        val kind = f.enumeration("kind", SyncHeadKind.entries)
        val root = f.nullableUuid("root")
        val records = f.objects("records", recordFields) { r ->
            SyncRecordDescriptor(
                id = r.uuid("id"),
                type = r.string("type", SyncWire::isTypeId),
                hash = r.sha256("hash"),
                bytes = r.count("bytes"),
                refs = ascendingUuids(r, "refs"),
                assets = ascendingAssets(r),
            )
        }
        ascending(records.map { it.id.value }, f.path("records"))
        val affected = ascendingUuids(f, "affected")
        val group = if (f.value("group") == SyncJson.Null) {
            null
        } else {
            val g = SyncMessageCodec.Fields(f.value("group"), f.path("group"), groupFields)
            SyncMoveGroup(g.uuid("id"), ascendingUuids(g, "members"))
        }
        return SyncManifest(v, adapter, app, doc, rev, author, parents, kind, root, records, affected, group)
    }

    private fun ascendingUuids(f: SyncMessageCodec.Fields, name: String): List<WireUuid> {
        val ids = f.uuids(name, maxCount = Int.MAX_VALUE)
        ascending(ids.map { it.value }, f.path(name))
        return ids
    }

    private fun ascendingAssets(r: SyncMessageCodec.Fields): List<SyncAssetRef> {
        val assets = r.objects("assets", assetFields) { a ->
            SyncAssetRef(a.sha256("hash"), a.count("bytes"), a.string("mime", SyncWire::isMime))
        }
        ascending(assets.map { it.hash.value }, r.path("assets"))
        return assets
    }

    /** Duplicates first (`duplicate_id`), then strict ascending UTF-8 order (`unsorted`), at the offending index. */
    private fun ascending(keys: List<String>, path: String) {
        val seen = HashSet<String>()
        keys.forEachIndexed { i, key -> if (!seen.add(key)) throw ME(MC.DUPLICATE_ID, "$path[$i]") }
        for (i in 1 until keys.size) {
            if (!SyncWire.precedes(keys[i - 1], keys[i])) throw ME(MC.UNSORTED, "$path[$i]")
        }
    }

    private fun validate(m: SyncManifest, expecting: SyncProtocolId?) {
        if (expecting != null) {
            if (m.v != expecting.v) throw ME(MC.INVALID_VALUE, "manifest.v")
            if (m.adapter != expecting.adapter) throw ME(MC.INVALID_VALUE, "manifest.adapter")
            if (m.app != expecting.app) throw ME(MC.INVALID_VALUE, "manifest.app")
        }
        val self = m.parents.indexOf(m.rev)
        if (self >= 0) throw ME(MC.INVALID_VALUE, "manifest.parents[$self]")
        val ids = m.records.map { it.id }.toSet()
        when (m.kind) {
            SyncHeadKind.DELETE, SyncHeadKind.EXIT -> {
                if (m.root != null) throw ME(MC.INVALID_VALUE, "manifest.root")
                if (m.records.isNotEmpty()) throw ME(MC.INVALID_VALUE, "manifest.records")
                if (m.affected.isEmpty()) throw ME(MC.INVALID_VALUE, "manifest.affected")
            }
            SyncHeadKind.UPDATE, SyncHeadKind.RESTORE, SyncHeadKind.MOVE -> {
                val root = m.root ?: throw ME(MC.INVALID_VALUE, "manifest.root")
                if (root !in ids) throw ME(MC.MISSING_REF, "manifest.root")
                if (m.affected.isNotEmpty()) throw ME(MC.INVALID_VALUE, "manifest.affected")
            }
        }
        m.records.forEachIndexed { i, record ->
            record.refs.forEachIndexed { j, ref ->
                val path = "manifest.records[$i].refs[$j]"
                if (ref == record.id) throw ME(MC.INVALID_VALUE, path)
                if (ref !in ids) throw ME(MC.MISSING_REF, path)
            }
        }
        when (m.kind) {
            SyncHeadKind.MOVE -> if (m.group == null) throw ME(MC.INVALID_VALUE, "manifest.group")
            SyncHeadKind.DELETE, SyncHeadKind.RESTORE -> if (m.group != null) throw ME(MC.INVALID_VALUE, "manifest.group")
            SyncHeadKind.UPDATE, SyncHeadKind.EXIT -> Unit
        }
        if (m.group != null && m.doc !in m.group.members) throw ME(MC.INVALID_VALUE, "manifest.group.members")
        // Content addressing: every listing of one hash, payload or asset, must give the same length.
        val sizes = HashMap<Sha256Hex, Long>()
        fun note(hash: Sha256Hex, bytes: Long, path: String) {
            val known = sizes.put(hash, bytes)
            if (known != null && known != bytes) throw ME(MC.INCONSISTENT_SIZE, path)
        }
        m.records.forEachIndexed { i, record ->
            note(record.hash, record.bytes, "manifest.records[$i].bytes")
            record.assets.forEachIndexed { j, asset -> note(asset.hash, asset.bytes, "manifest.records[$i].assets[$j].bytes") }
        }
    }

    internal fun json(m: SyncManifest): SyncJson {
        fun uuid(v: WireUuid) = SyncJson.Str(v.value)
        fun uuids(v: List<WireUuid>) = SyncJson.Arr(v.map(::uuid))
        val records = m.records.map { r ->
            SyncJson.Obj(
                listOf(
                    "id" to uuid(r.id),
                    "type" to SyncJson.Str(r.type),
                    "hash" to SyncJson.Str(r.hash.value),
                    "bytes" to SyncJson.Integer(r.bytes),
                    "refs" to uuids(r.refs),
                    "assets" to SyncJson.Arr(
                        r.assets.map { a ->
                            SyncJson.Obj(
                                listOf(
                                    "hash" to SyncJson.Str(a.hash.value),
                                    "bytes" to SyncJson.Integer(a.bytes),
                                    "mime" to SyncJson.Str(a.mime),
                                ),
                            )
                        },
                    ),
                ),
            )
        }
        val group = m.group?.let { SyncJson.Obj(listOf("id" to uuid(it.id), "members" to uuids(it.members))) } ?: SyncJson.Null
        val values = listOf(
            SyncJson.Integer(m.v), SyncJson.Integer(m.adapter), SyncJson.Str(m.app), uuid(m.doc), uuid(m.rev),
            uuid(m.author), uuids(m.parents), SyncJson.Str(m.kind.wire), m.root?.let(::uuid) ?: SyncJson.Null,
            SyncJson.Arr(records), uuids(m.affected), group,
        )
        return SyncJson.Obj(fields.zip(values))
    }
}
