package dev.mochila.sync

/** Every v1 control message type (RFC «Session protocol v1», WIRE.md). Closed: an unknown `type` is rejected. */
enum class SyncMessageType(val wire: String) {
    HELLO("HELLO"),
    ROOTS("ROOTS"),
    SUBSCRIBE("SUBSCRIBE"),
    SCOPE("SCOPE"),
    HEADS("HEADS"),
    HISTORY("HISTORY"),
    WANT_HISTORY("WANT_HISTORY"),
    PLAN("PLAN"),
    OBJECTS("OBJECTS"),
    PLANNED("PLANNED"),
    CAPACITY("CAPACITY"),
    WANT("WANT"),
    DATA("DATA"),
    END("END"),
    COMMITTED("COMMITTED"),
    CONFLICT("CONFLICT"),
    WANT_BRANCH("WANT_BRANCH"),
    STORED("STORED"),
    ERROR("ERROR"),
    CANCEL("CANCEL"),
    DONE("DONE"),
    ;

    /** Fields after `type`, in the order encoders emit them (the RFC signature order). All are required. */
    val fields: List<String>
        get() = when (this) {
            HELLO -> listOf("v", "app", "adapter", "features", "types", "maxBytes")
            ROOTS -> listOf("entries", "last")
            SUBSCRIBE -> listOf("epoch", "roots", "last")
            SCOPE -> listOf("epoch", "state")
            HEADS -> listOf("entries", "last")
            HISTORY -> listOf("doc", "rev", "parents", "digest")
            WANT_HISTORY -> listOf("doc", "rev")
            PLAN -> listOf("id", "doc", "base", "head", "epoch", "manifestHash", "bytes", "requiredTypes", "mode")
            OBJECTS -> listOf("id", "entries", "last")
            PLANNED -> listOf("epoch")
            CAPACITY -> listOf("epoch", "downloadMB", "peakMB", "freeMB", "ready")
            WANT -> listOf("hash", "offset")
            DATA -> listOf("hash", "offset", "length")
            END -> listOf("hash")
            COMMITTED -> listOf("id", "doc", "head", "manifestHash")
            CONFLICT -> listOf("id", "heads")
            WANT_BRANCH -> listOf("doc", "rev")
            STORED -> listOf("id", "doc", "head", "manifestHash")
            ERROR -> listOf("code", "id")
            CANCEL -> listOf("id")
            DONE -> listOf("epoch")
        }

    /** The paginated lists (WIRE «Session and grants»): pages accumulate until `last` is true. */
    val isPaginated: Boolean
        get() = when (this) {
            ROOTS, SUBSCRIBE, HEADS, OBJECTS -> true
            HELLO, SCOPE, HISTORY, WANT_HISTORY, PLAN, PLANNED, CAPACITY, WANT, DATA, END, COMMITTED, CONFLICT,
            WANT_BRANCH, STORED, ERROR, CANCEL, DONE,
            -> false
        }
}

/** A wire enumeration: its values are compared exactly, by code units. */
interface WireEnum {
    val wire: String
}

enum class SyncRootKind(override val wire: String) : WireEnum { LIBRARY("library"), FOLDER("folder"), DOCUMENT("document") }

enum class SyncScopeState(override val wire: String) : WireEnum {
    PROPOSE("propose"), APPROVE("approve"), ACTIVE("active"), REVOKE("revoke")
}

enum class SyncHeadKind(override val wire: String) : WireEnum {
    UPDATE("update"), DELETE("delete"), RESTORE("restore"), MOVE("move"), EXIT("exit")
}

enum class SyncPlanMode(override val wire: String) : WireEnum { APPLY("apply"), REVIEW("review") }

/** ERROR codes (WIRE «Planning and receipts»). Closed in v1. */
enum class SyncErrorCode(override val wire: String) : WireEnum {
    INCOMPATIBLE("INCOMPATIBLE"),
    UNAUTHORIZED("UNAUTHORIZED"),
    UNSUPPORTED_TYPE("UNSUPPORTED_TYPE"),
    NO_SPACE("NO_SPACE"),
    STALE_BASE("STALE_BASE"),
    INVALID_OBJECT("INVALID_OBJECT"),

    /** Malformed frame or message, or an illegal transition. */
    PROTOCOL("PROTOCOL"),
    ;

    /** Session-wide codes close the connection; the others stop only the identified plan or move group. */
    val closesSession: Boolean
        get() = when (this) {
            INCOMPATIBLE, UNAUTHORIZED, PROTOCOL -> true
            UNSUPPORTED_TYPE, NO_SPACE, STALE_BASE, INVALID_OBJECT -> false
        }
}

/** A v1 control message. Sealed: a `when` without `else` fails to compile until a new type is handled. */
sealed interface SyncMessage {
    val type: SyncMessageType

    data class Hello(
        val v: Long,
        val app: String,
        val adapter: Long,
        val features: List<String>,
        val types: List<String>,
        val maxBytes: Long,
    ) : SyncMessage {
        override val type get() = SyncMessageType.HELLO
    }

    /**
     * [bytes] is optional: the exact bytes this device would send for the root, so the approving device can check its
     * space before approving (PRD «Before the first transfer»). Null when unknown.
     */
    data class RootEntry(val id: WireUuid, val kind: SyncRootKind, val title: String, val bytes: Long? = null)

    data class Roots(val entries: List<RootEntry>, val last: Boolean) : SyncMessage {
        override val type get() = SyncMessageType.ROOTS
    }

    data class SubscribeRoot(val id: WireUuid, val recursive: Boolean)

    data class Subscribe(val epoch: WireUuid, val roots: List<SubscribeRoot>, val last: Boolean) : SyncMessage {
        override val type get() = SyncMessageType.SUBSCRIBE
    }

    data class Scope(val epoch: WireUuid, val state: SyncScopeState) : SyncMessage {
        override val type get() = SyncMessageType.SCOPE
    }

    data class HeadEntry(val doc: WireUuid, val rev: WireUuid, val kind: SyncHeadKind, val digest: Sha256Hex)

    data class Heads(val entries: List<HeadEntry>, val last: Boolean) : SyncMessage {
        override val type get() = SyncMessageType.HEADS
    }

    /** [parents]: zero (root revision) to two (merge). */
    data class History(val doc: WireUuid, val rev: WireUuid, val parents: List<WireUuid>, val digest: Sha256Hex) :
        SyncMessage {
        override val type get() = SyncMessageType.HISTORY
    }

    data class WantHistory(val doc: WireUuid, val rev: WireUuid) : SyncMessage {
        override val type get() = SyncMessageType.WANT_HISTORY
    }

    /**
     * [base] is the expected destination head, null for content new to the receiver. [bytes] is the manifest length.
     * [requiredTypes] lists every type the resulting document requires, sorted by UTF-8 bytes, without duplicates.
     */
    data class Plan(
        val id: WireUuid,
        val doc: WireUuid,
        val base: WireUuid?,
        val head: WireUuid,
        val epoch: WireUuid,
        val manifestHash: Sha256Hex,
        val bytes: Long,
        val requiredTypes: List<String>,
        val mode: SyncPlanMode,
    ) : SyncMessage {
        override val type get() = SyncMessageType.PLAN
    }

    data class ObjectEntry(val hash: Sha256Hex, val bytes: Long)

    /** [id] is the PLAN this inventory belongs to. */
    data class Objects(val id: WireUuid, val entries: List<ObjectEntry>, val last: Boolean) : SyncMessage {
        override val type get() = SyncMessageType.OBJECTS
    }

    data class Planned(val epoch: WireUuid) : SyncMessage {
        override val type get() = SyncMessageType.PLANNED
    }

    /** Decimal megabytes (10^6 bytes), costs rounded up and free space rounded down. */
    data class Capacity(
        val epoch: WireUuid,
        val downloadMB: Long,
        val peakMB: Long,
        val freeMB: Long,
        val ready: Boolean,
    ) : SyncMessage {
        override val type get() = SyncMessageType.CAPACITY
    }

    data class Want(val hash: Sha256Hex, val offset: Long) : SyncMessage {
        override val type get() = SyncMessageType.WANT
    }

    /** DATA: the exact remaining length that the following binary frames carry before END. */
    data class DataHeader(val hash: Sha256Hex, val offset: Long, val length: Long) : SyncMessage {
        override val type get() = SyncMessageType.DATA
    }

    data class End(val hash: Sha256Hex) : SyncMessage {
        override val type get() = SyncMessageType.END
    }

    data class Committed(val id: WireUuid, val doc: WireUuid, val head: WireUuid, val manifestHash: Sha256Hex) :
        SyncMessage {
        override val type get() = SyncMessageType.COMMITTED
    }

    /** [heads]: exactly two distinct divergent revisions. */
    data class Conflict(val id: WireUuid, val heads: List<WireUuid>) : SyncMessage {
        override val type get() = SyncMessageType.CONFLICT
    }

    data class WantBranch(val doc: WireUuid, val rev: WireUuid) : SyncMessage {
        override val type get() = SyncMessageType.WANT_BRANCH
    }

    data class Stored(val id: WireUuid, val doc: WireUuid, val head: WireUuid, val manifestHash: Sha256Hex) :
        SyncMessage {
        override val type get() = SyncMessageType.STORED
    }

    /** [id] is the affected operation (plan or move group), null for session failures. */
    data class ErrorReport(val code: SyncErrorCode, val id: WireUuid?) : SyncMessage {
        override val type get() = SyncMessageType.ERROR
    }

    data class Cancel(val id: WireUuid) : SyncMessage {
        override val type get() = SyncMessageType.CANCEL
    }

    data class Done(val epoch: WireUuid) : SyncMessage {
        override val type get() = SyncMessageType.DONE
    }
}

/** Why a control message was rejected. [path] names fields and indexes only, never values, so it is safe to log. */
class SyncMessageException(val code: Code, val path: String = "") :
    Exception(if (path.isEmpty()) code.id else "${code.id} at $path") {
    enum class Code(val id: String) {
        INVALID_UTF8("invalid_utf8"),
        INVALID_JSON("invalid_json"),
        DUPLICATE_KEY("duplicate_key"),
        NOT_OBJECT("not_object"),
        MISSING_TYPE("missing_type"),
        UNKNOWN_TYPE("unknown_type"),
        UNEXPECTED_FIELD("unexpected_field"),
        MISSING_FIELD("missing_field"),
        WRONG_TYPE("wrong_type"),
        INVALID_VALUE("invalid_value"),
        DUPLICATE_ID("duplicate_id"),
        UNSORTED("unsorted"),

        /** Encoding only: the message does not fit one JSON frame. */
        TOO_LARGE("too_large"),
    }
}

private typealias E = SyncMessageException
private typealias C = SyncMessageException.Code

/**
 * Decodes and encodes control messages. Decoding checks, in order: UTF-8, JSON syntax and duplicate keys, a top-level
 * object, `type`, unexpected fields, missing fields, then each field in signature order. Must stay in step with
 * Messages.swift so both reject the same input with the same code.
 */
object SyncMessageCodec {
    fun decode(body: ByteArray): SyncMessage {
        val json = try {
            StrictJson.parse(body)
        } catch (e: StrictJsonException) {
            throw E(
                when (e.code) {
                    StrictJsonException.Code.INVALID_UTF8 -> C.INVALID_UTF8
                    StrictJsonException.Code.INVALID_JSON -> C.INVALID_JSON
                    StrictJsonException.Code.DUPLICATE_KEY -> C.DUPLICATE_KEY
                },
            )
        }
        if (json !is SyncJson.Obj) throw E(C.NOT_OBJECT)
        val typeValue = json.members.firstOrNull { it.first == "type" }?.second ?: throw E(C.MISSING_TYPE)
        if (typeValue !is SyncJson.Str) throw E(C.WRONG_TYPE, "type")
        val type = SyncMessageType.entries.firstOrNull { it.wire == typeValue.value } ?: throw E(C.UNKNOWN_TYPE)
        val f = Fields(json, type.wire, type.fields, alsoAllowed = listOf("type"))
        return when (type) {
            SyncMessageType.HELLO -> SyncMessage.Hello(
                v = f.positiveCount("v"),
                app = f.string("app", SyncWire::isAppId),
                adapter = f.positiveCount("adapter"),
                features = f.strings("features", valid = SyncWire::isFeature),
                types = f.strings("types", valid = SyncWire::isTypeId),
                maxBytes = f.positiveCount("maxBytes"),
            )
            SyncMessageType.ROOTS -> {
                val entries = f.objects("entries", listOf("id", "kind", "title"), optional = listOf("bytes")) {
                    SyncMessage.RootEntry(
                        it.uuid("id"), it.enumeration("kind", SyncRootKind.entries), it.string("title"),
                        if (it.has("bytes")) it.count("bytes") else null,
                    )
                }
                unique(entries.map { it.id }, f.path("entries"))
                SyncMessage.Roots(entries, f.bool("last"))
            }
            SyncMessageType.SUBSCRIBE -> {
                val epoch = f.uuid("epoch")
                val roots = f.objects("roots", listOf("id", "recursive")) {
                    SyncMessage.SubscribeRoot(it.uuid("id"), it.bool("recursive"))
                }
                unique(roots.map { it.id }, f.path("roots"))
                SyncMessage.Subscribe(epoch, roots, f.bool("last"))
            }
            SyncMessageType.SCOPE -> SyncMessage.Scope(f.uuid("epoch"), f.enumeration("state", SyncScopeState.entries))
            SyncMessageType.HEADS -> {
                val entries = f.objects("entries", listOf("doc", "rev", "kind", "digest")) {
                    SyncMessage.HeadEntry(
                        it.uuid("doc"), it.uuid("rev"), it.enumeration("kind", SyncHeadKind.entries), it.sha256("digest"),
                    )
                }
                unique(entries.map { "${it.doc}/${it.rev}" }, f.path("entries"))
                SyncMessage.Heads(entries, f.bool("last"))
            }
            SyncMessageType.HISTORY -> {
                val doc = f.uuid("doc")
                val rev = f.uuid("rev")
                val parents = f.uuids("parents", maxCount = 2)
                SyncMessage.History(doc, rev, parents, f.sha256("digest"))
            }
            SyncMessageType.WANT_HISTORY -> SyncMessage.WantHistory(f.uuid("doc"), f.uuid("rev"))
            SyncMessageType.PLAN -> SyncMessage.Plan(
                id = f.uuid("id"),
                doc = f.uuid("doc"),
                base = f.nullableUuid("base"),
                head = f.uuid("head"),
                epoch = f.uuid("epoch"),
                manifestHash = f.sha256("manifestHash"),
                bytes = f.count("bytes"),
                requiredTypes = f.strings("requiredTypes", sorted = true, valid = SyncWire::isTypeId),
                mode = f.enumeration("mode", SyncPlanMode.entries),
            )
            SyncMessageType.OBJECTS -> {
                val id = f.uuid("id")
                val entries = f.objects("entries", listOf("hash", "bytes")) {
                    SyncMessage.ObjectEntry(it.sha256("hash"), it.count("bytes"))
                }
                unique(entries.map { it.hash }, f.path("entries"))
                SyncMessage.Objects(id, entries, f.bool("last"))
            }
            SyncMessageType.PLANNED -> SyncMessage.Planned(f.uuid("epoch"))
            SyncMessageType.CAPACITY -> SyncMessage.Capacity(
                epoch = f.uuid("epoch"),
                downloadMB = f.count("downloadMB"),
                peakMB = f.count("peakMB"),
                freeMB = f.count("freeMB"),
                ready = f.bool("ready"),
            )
            SyncMessageType.WANT -> SyncMessage.Want(f.sha256("hash"), f.count("offset"))
            SyncMessageType.DATA -> SyncMessage.DataHeader(f.sha256("hash"), f.count("offset"), f.count("length"))
            SyncMessageType.END -> SyncMessage.End(f.sha256("hash"))
            SyncMessageType.COMMITTED ->
                SyncMessage.Committed(f.uuid("id"), f.uuid("doc"), f.uuid("head"), f.sha256("manifestHash"))
            SyncMessageType.CONFLICT -> {
                val id = f.uuid("id")
                SyncMessage.Conflict(id, f.uuids("heads", minCount = 2, maxCount = 2))
            }
            SyncMessageType.WANT_BRANCH -> SyncMessage.WantBranch(f.uuid("doc"), f.uuid("rev"))
            SyncMessageType.STORED ->
                SyncMessage.Stored(f.uuid("id"), f.uuid("doc"), f.uuid("head"), f.sha256("manifestHash"))
            SyncMessageType.ERROR -> SyncMessage.ErrorReport(
                f.enumeration("code", SyncErrorCode.entries), f.nullableUuid("id"),
            )
            SyncMessageType.CANCEL -> SyncMessage.Cancel(f.uuid("id"))
            SyncMessageType.DONE -> SyncMessage.Done(f.uuid("epoch"))
        }
    }

    /**
     * Compact JSON with `type` first and the other fields in signature order. Refuses a message that does not fit a
     * JSON frame or that this codec would itself reject, so nothing invalid is ever sent.
     */
    fun encode(message: SyncMessage): ByteArray {
        val data = SyncJsonWriter.encode(json(message))
        if (data.size > SyncFrameLimits.MAX_JSON_BODY) throw E(C.TOO_LARGE, message.type.wire)
        if (decode(data) != message) throw E(C.INVALID_VALUE, message.type.wire)
        return data
    }

    fun frame(message: SyncMessage) = SyncFrame(SyncFrameKind.JSON, encode(message))

    internal fun json(message: SyncMessage): SyncJson {
        fun uuid(v: WireUuid) = SyncJson.Str(v.value)
        fun sha(v: Sha256Hex) = SyncJson.Str(v.value)
        fun int(v: Long) = SyncJson.Integer(v)
        fun str(v: String) = SyncJson.Str(v)
        fun strings(v: List<String>) = SyncJson.Arr(v.map(::str))
        fun obj(vararg members: Pair<String, SyncJson>) = SyncJson.Obj(members.toList())
        val values: List<SyncJson> = when (message) {
            is SyncMessage.Hello -> listOf(
                int(message.v), str(message.app), int(message.adapter), strings(message.features),
                strings(message.types), int(message.maxBytes),
            )
            is SyncMessage.Roots -> listOf(
                SyncJson.Arr(
                    message.entries.map { e ->
                        val members = listOf("id" to uuid(e.id), "kind" to str(e.kind.wire), "title" to str(e.title)) +
                            listOfNotNull(e.bytes?.let { "bytes" to SyncJson.Integer(it) })
                        obj(*members.toTypedArray())
                    },
                ),
                SyncJson.Bool(message.last),
            )
            is SyncMessage.Subscribe -> listOf(
                uuid(message.epoch),
                SyncJson.Arr(message.roots.map { obj("id" to uuid(it.id), "recursive" to SyncJson.Bool(it.recursive)) }),
                SyncJson.Bool(message.last),
            )
            is SyncMessage.Scope -> listOf(uuid(message.epoch), str(message.state.wire))
            is SyncMessage.Heads -> listOf(
                SyncJson.Arr(
                    message.entries.map {
                        obj("doc" to uuid(it.doc), "rev" to uuid(it.rev), "kind" to str(it.kind.wire), "digest" to sha(it.digest))
                    },
                ),
                SyncJson.Bool(message.last),
            )
            is SyncMessage.History ->
                listOf(uuid(message.doc), uuid(message.rev), SyncJson.Arr(message.parents.map(::uuid)), sha(message.digest))
            is SyncMessage.WantHistory -> listOf(uuid(message.doc), uuid(message.rev))
            is SyncMessage.Plan -> listOf(
                uuid(message.id), uuid(message.doc), message.base?.let(::uuid) ?: SyncJson.Null, uuid(message.head),
                uuid(message.epoch), sha(message.manifestHash), int(message.bytes), strings(message.requiredTypes),
                str(message.mode.wire),
            )
            is SyncMessage.Objects -> listOf(
                uuid(message.id),
                SyncJson.Arr(message.entries.map { obj("hash" to sha(it.hash), "bytes" to int(it.bytes)) }),
                SyncJson.Bool(message.last),
            )
            is SyncMessage.Planned -> listOf(uuid(message.epoch))
            is SyncMessage.Capacity -> listOf(
                uuid(message.epoch), int(message.downloadMB), int(message.peakMB), int(message.freeMB),
                SyncJson.Bool(message.ready),
            )
            is SyncMessage.Want -> listOf(sha(message.hash), int(message.offset))
            is SyncMessage.DataHeader -> listOf(sha(message.hash), int(message.offset), int(message.length))
            is SyncMessage.End -> listOf(sha(message.hash))
            is SyncMessage.Committed ->
                listOf(uuid(message.id), uuid(message.doc), uuid(message.head), sha(message.manifestHash))
            is SyncMessage.Conflict -> listOf(uuid(message.id), SyncJson.Arr(message.heads.map(::uuid)))
            is SyncMessage.WantBranch -> listOf(uuid(message.doc), uuid(message.rev))
            is SyncMessage.Stored ->
                listOf(uuid(message.id), uuid(message.doc), uuid(message.head), sha(message.manifestHash))
            is SyncMessage.ErrorReport -> listOf(str(message.code.wire), message.id?.let(::uuid) ?: SyncJson.Null)
            is SyncMessage.Cancel -> listOf(uuid(message.id))
            is SyncMessage.Done -> listOf(uuid(message.epoch))
        }
        val type = message.type
        check(values.size == type.fields.size) { "field table out of step for ${type.wire}" }
        return SyncJson.Obj(listOf("type" to str(type.wire)) + type.fields.zip(values))
    }

    private fun <T> unique(values: List<T>, path: String) {
        val seen = HashSet<T>()
        values.forEachIndexed { i, v -> if (!seen.add(v)) throw E(C.DUPLICATE_ID, "$path[$i]") }
    }

    /** Typed access to the members of one JSON object, after checking the member set. */
    internal class Fields(value: SyncJson, val prefix: String, expected: List<String>, alsoAllowed: List<String> = emptyList()) {
        val members: List<Pair<String, SyncJson>>

        init {
            if (value !is SyncJson.Obj) throw E(C.WRONG_TYPE, prefix)
            val allowed = expected + alsoAllowed
            for ((key, _) in value.members) if (key !in allowed) throw E(C.UNEXPECTED_FIELD, prefix)
            for (name in expected) if (value.members.none { it.first == name }) throw E(C.MISSING_FIELD, "$prefix.$name")
            members = value.members
        }

        fun path(name: String) = "$prefix.$name"

        fun value(name: String): SyncJson = members.first { it.first == name }.second

        fun string(name: String, valid: (String) -> Boolean = { true }): String = string(value(name), path(name), valid)

        fun bool(name: String): Boolean = (value(name) as? SyncJson.Bool)?.value ?: throw E(C.WRONG_TYPE, path(name))

        fun count(name: String): Long {
            val v = (value(name) as? SyncJson.Integer)?.value ?: throw E(C.WRONG_TYPE, path(name))
            if (!SyncWire.isCount(v)) throw E(C.INVALID_VALUE, path(name))
            return v
        }

        fun positiveCount(name: String): Long {
            val v = count(name)
            if (v <= 0) throw E(C.INVALID_VALUE, path(name))
            return v
        }

        fun uuid(name: String): WireUuid = uuid(value(name), path(name))

        fun nullableUuid(name: String): WireUuid? = if (value(name) == SyncJson.Null) null else uuid(name)

        fun sha256(name: String): Sha256Hex = Sha256Hex.parse(string(name)) ?: throw E(C.INVALID_VALUE, path(name))

        fun <T : WireEnum> enumeration(name: String, cases: List<T>): T {
            val s = string(name)
            return cases.firstOrNull { it.wire == s } ?: throw E(C.INVALID_VALUE, path(name))
        }

        /** Array of strings: element types and values, then duplicates, then (optionally) ascending UTF-8 order. */
        fun strings(name: String, sorted: Boolean = false, valid: (String) -> Boolean): List<String> {
            val values = array(name).mapIndexed { i, item -> string(item, "${path(name)}[$i]", valid) }
            unique(values, path(name))
            if (sorted) {
                for (i in 1 until values.size) {
                    if (!SyncWire.precedes(values[i - 1], values[i])) throw E(C.UNSORTED, "${path(name)}[$i]")
                }
            }
            return values
        }

        /** Array of UUIDs: element types and values, then the length bounds, then duplicates. */
        fun uuids(name: String, minCount: Int = 0, maxCount: Int): List<WireUuid> {
            val values = array(name).mapIndexed { i, item -> uuid(item, "${path(name)}[$i]") }
            if (values.size < minCount || values.size > maxCount) throw E(C.INVALID_VALUE, path(name))
            unique(values, path(name))
            return values
        }

        fun <T> objects(name: String, fields: List<String>, optional: List<String> = emptyList(), decode: (Fields) -> T): List<T> =
            array(name).mapIndexed { i, item -> decode(Fields(item, "${path(name)}[$i]", fields, optional)) }

        /** Whether an optional member is present. */
        fun has(name: String): Boolean = members.any { it.first == name }

        private fun array(name: String): List<SyncJson> =
            (value(name) as? SyncJson.Arr)?.items ?: throw E(C.WRONG_TYPE, path(name))

        private fun string(value: SyncJson, path: String, valid: (String) -> Boolean): String {
            val s = (value as? SyncJson.Str)?.value ?: throw E(C.WRONG_TYPE, path)
            if (!valid(s)) throw E(C.INVALID_VALUE, path)
            return s
        }

        private fun uuid(value: SyncJson, path: String): WireUuid {
            val s = (value as? SyncJson.Str)?.value ?: throw E(C.WRONG_TYPE, path)
            return WireUuid.parse(s) ?: throw E(C.INVALID_VALUE, path)
        }
    }
}
