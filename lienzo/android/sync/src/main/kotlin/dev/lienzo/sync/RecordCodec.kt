package dev.lienzo.sync

import dev.lienzo.core.Connection
import dev.lienzo.core.ConnectionPoint
import dev.lienzo.core.ConnectionShape
import dev.lienzo.core.ConnectionStyle
import dev.lienzo.core.Geometry
import dev.lienzo.core.Item
import dev.lienzo.core.ItemColor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.SyncStructuralType
import dev.lienzo.core.ELEMENT_SYNC_TYPE_ID
import dev.lienzo.core.SCALED_TEXT_SYNC_TYPE_ID
import dev.lienzo.core.fromSyncTypeID
import dev.mochila.sync.CanonicalJson
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.StrictJson
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncJson
import dev.mochila.sync.WireUuid
import kotlin.math.abs

/**
 * Lienzo record payloads, byte for byte the same as RecordCodec.swift (WIRE.md «Manifest and records», Lienzo): canonical
 * JSON, reals as the 16 lowercase hex digits of their binary64 bits, logical IDs, the unavailable target for anything the
 * receiver may not see, and no kind, boardId, version, updatedAt, updatedBy, deleted, permission or column-child x/y.
 */
object LienzoSyncCodec {
    val UNAVAILABLE = WireUuid("00000000-0000-0000-0000-000000000000")

    val ROOT_KEYS = listOf("createdAt", "id", "parentId", "title")
    val ITEM_KEYS = listOf("color", "content", "createdAt", "h", "id", "parentItemId", "sortIndex", "w", "x", "y", "z")
    val CONNECTION_KEYS = listOf("color", "createdAt", "fromId", "id", "label", "style", "toId")
    /** Present only when the connection has them: a connection without a shape encodes as it did before shapes existed. */
    val OPTIONAL_CONNECTION_KEYS = listOf("points", "shape")
    val CONTENT_KEYS = listOf(
        "assetId", "channel", "contentType", "fontSize", "icon", "iconAssetId", "imageAssetId", "imageURL", "linkedBoardId", "linkedItemId",
        "look", "siteName", "summary", "text", "title", "titleEdited", "url", "videoId",
    )
    val ASSET_CONTENT_KEYS = listOf("assetId", "iconAssetId", "imageAssetId")

    fun hex(d: Double): String {
        val v = if (d == 0.0 || !d.isFinite()) 0.0 else d
        return java.lang.Long.toHexString(v.toRawBits()).padStart(16, '0')
    }

    fun real(s: String): Double? {
        if (s.length != 16 || !s.all { it in '0'..'9' || it in 'a'..'f' }) return null
        val d = Double.fromBits(java.lang.Long.parseUnsignedLong(s, 16))
        if (!d.isFinite() || (d == 0.0 && 1.0 / d < 0)) return null
        return d
    }

    private fun obj(vararg members: Pair<String, SyncJson>) = SyncJson.Obj(members.toList())
    private fun str(s: String?): SyncJson = s?.let { SyncJson.Str(it) } ?: SyncJson.Null

    fun rootPayload(id: WireUuid, title: String, parentId: WireUuid?, createdAt: Double): ByteArray = CanonicalJson.encode(
        obj("createdAt" to SyncJson.Str(hex(createdAt)), "id" to SyncJson.Str(id.value), "parentId" to str(parentId?.value), "title" to SyncJson.Str(title)),
    )

    fun itemPayload(id: WireUuid, item: Item, parentItemId: WireUuid?, content: List<Pair<String, SyncJson>>): ByteArray {
        val inColumn = parentItemId != null
        return CanonicalJson.encode(
            obj(
                "color" to str(item.color?.raw),
                "content" to SyncJson.Obj(content),
                "createdAt" to SyncJson.Str(hex(item.createdAt)),
                "h" to str(item.h?.let(::hex)),
                "id" to SyncJson.Str(id.value),
                "parentItemId" to str(parentItemId?.value),
                "sortIndex" to SyncJson.Str(hex(item.sortIndex)),
                "w" to SyncJson.Str(hex(item.w)),
                "x" to if (inColumn) SyncJson.Null else SyncJson.Str(hex(item.x)),
                "y" to if (inColumn) SyncJson.Null else SyncJson.Str(hex(item.y)),
                "z" to SyncJson.Integer(item.z.toLong()),
            ),
        )
    }

    fun connectionPayload(id: WireUuid, c: Connection, from: WireUuid, to: WireUuid): ByteArray = CanonicalJson.encode(
        obj(
            *listOfNotNull(
                c.shape?.let { "shape" to SyncJson.Str(it.raw) },
                c.points?.takeIf { it.isNotEmpty() }?.let { p -> "points" to SyncJson.Arr(p.flatMap { listOf(SyncJson.Str(hex(it.x)), SyncJson.Str(hex(it.y))) }) },
            ).toTypedArray(),
            "color" to str(c.color?.raw),
            "createdAt" to SyncJson.Str(hex(c.createdAt)),
            "fromId" to SyncJson.Str(from.value),
            "id" to SyncJson.Str(id.value),
            "label" to str(c.label),
            "style" to str(c.style?.raw),
            "toId" to SyncJson.Str(to.value),
        ),
    )

    private fun isIdChar(c: Char) = c in 'a'..'z' || c in '0'..'9' || c == '-'

    /** Rewrites `lienzo://b/<board>[#<item>]` links with [map]. IDs are runs of `[0-9a-z-]`. */
    fun rewriteDeepLinks(text: String, map: (board: String, item: String?) -> Pair<String, String?>): String {
        val marker = "lienzo://b/"
        if (!text.contains(marker)) return text
        val out = StringBuilder()
        var i = 0
        while (true) {
            val at = text.indexOf(marker, i)
            if (at < 0) break
            out.append(text, i, at + marker.length)
            var j = at + marker.length
            val boardStart = j
            while (j < text.length && isIdChar(text[j])) j++
            val board = text.substring(boardStart, j)
            var item: String? = null
            if (j < text.length && text[j] == '#') {
                var k = j + 1
                while (k < text.length && isIdChar(text[k])) k++
                if (k > j + 1) {
                    item = text.substring(j + 1, k)
                    j = k
                }
            }
            if (board.isEmpty()) {
                if (item != null) out.append('#').append(item)
            } else {
                val (b, it) = map(board, item)
                out.append(b)
                if (it != null) out.append('#').append(it)
            }
            i = j
        }
        out.append(text, i, text.length)
        return out.toString()
    }

    sealed interface Record
    data class Root(val id: WireUuid, val title: String, val parentId: WireUuid?, val createdAt: Double) : Record
    data class ItemRecord(
        val id: WireUuid,
        val kind: ItemKind,
        val x: Double?,
        val y: Double?,
        val w: Double,
        val h: Double?,
        val z: Int,
        val color: ItemColor?,
        val parentItemId: WireUuid?,
        val sortIndex: Double,
        val createdAt: Double,
        /** Logical content: strings (IDs logical) and `titleEdited`. */
        val content: Map<String, SyncJson>,
    ) : Record
    data class ConnectionRecord(
        val id: WireUuid,
        val fromId: WireUuid,
        val toId: WireUuid,
        val label: String?,
        val color: ItemColor?,
        val style: ConnectionStyle?,
        val shape: ConnectionShape?,
        val points: List<ConnectionPoint>?,
        val createdAt: Double,
    ) : Record

    /** Strictly decodes one payload of [type] (exact key set, types, IDs). Errors name the field, never values. */
    fun decode(data: ByteArray, type: String, path: String): Record {
        fun fail(field: String) = SyncAdapterException(SyncErrorCode.INVALID_OBJECT, if (field.isEmpty()) path else "$path.$field")
        if (!CanonicalJson.isCanonical(data)) throw fail("")
        val parsed = runCatching { StrictJson.parse(data) }.getOrNull() as? SyncJson.Obj ?: throw fail("")
        val m = parsed.members.toMap()
        fun keys(expected: List<String>) {
            if (m.keys != expected.toSet()) throw fail("keys")
        }
        fun uuid(k: String): WireUuid = ((m[k] as? SyncJson.Str)?.value?.let { WireUuid.parse(it) }) ?: throw fail(k)
        fun optUuid(k: String): WireUuid? = if (m[k] == SyncJson.Null) null else uuid(k)
        fun real(k: String): Double = ((m[k] as? SyncJson.Str)?.value?.let { this@LienzoSyncCodec.real(it) }) ?: throw fail(k)
        fun optReal(k: String): Double? = if (m[k] == SyncJson.Null) null else real(k)
        fun string(k: String): String = (m[k] as? SyncJson.Str)?.value ?: throw fail(k)
        fun optString(k: String): String? = if (m[k] == SyncJson.Null) null else string(k)
        fun color(k: String): ItemColor? = optString(k)?.let { ItemColor.from(it) ?: throw fail(k) }

        /** Bend points as x, y, x, y… reals; null when absent, never empty. */
        fun points(k: String): List<ConnectionPoint>? {
            val a = (m[k] ?: return null) as? SyncJson.Arr ?: throw fail(k)
            if (a.items.isEmpty() || a.items.size % 2 != 0 || a.items.size > 2 * ConnectionPoint.MAX_COUNT) throw fail(k)
            val reals = a.items.map { v ->
                (v as? SyncJson.Str)?.value?.let { this@LienzoSyncCodec.real(it) }?.takeIf { abs(it) <= Geometry.MAX_COORDINATE } ?: throw fail(k)
            }
            return reals.chunked(2) { ConnectionPoint(it[0], it[1]) }
        }

        when (SyncStructuralType.fromSyncTypeID(type)) {
            SyncStructuralType.ROOT -> {
                keys(ROOT_KEYS)
                return Root(uuid("id"), string("title"), optUuid("parentId"), real("createdAt"))
            }
            SyncStructuralType.CONNECTION -> {
                keys(CONNECTION_KEYS + OPTIONAL_CONNECTION_KEYS.filter { it in m })
                val style = optString("style")?.let { ConnectionStyle.from(it) ?: throw fail("style") }
                val shape = if ("shape" in m) ConnectionShape.from(string("shape")) ?: throw fail("shape") else null
                return ConnectionRecord(uuid("id"), uuid("fromId"), uuid("toId"), optString("label"), color("color"), style, shape, points("points"), real("createdAt"))
            }
            null -> {}
        }
        val kind = ItemKind.fromSyncTypeID(type) ?: throw SyncAdapterException(SyncErrorCode.UNSUPPORTED_TYPE, "$path.type")
        keys(ITEM_KEYS)
        val contentObj = m["content"] as? SyncJson.Obj ?: throw fail("content")
        val content = LinkedHashMap<String, SyncJson>()
        for ((k, v) in contentObj.members) {
            if (k !in CONTENT_KEYS) throw fail("content")
            when {
                k == "titleEdited" -> if (v !is SyncJson.Bool) throw fail("content.titleEdited")
                v !is SyncJson.Str -> throw fail("content.$k")
                k == "linkedBoardId" || k == "linkedItemId" -> if (WireUuid.parse(v.value) == null) throw fail("content.$k")
                k in ASSET_CONTENT_KEYS -> if (Sha256Hex.parse(v.value) == null) throw fail("content.$k")
                // A real, as the coordinates are.
                k == "fontSize" -> if ((this@LienzoSyncCodec.real(v.value) ?: 0.0) <= 0.0) throw fail("content.fontSize")
            }
            content[k] = v
        }
        // Only `lienzo.note.v2` and `v3` carry a look, and always one; only `v3` carries a font size, and always one.
        if (("look" in content) != (type == ELEMENT_SYNC_TYPE_ID || type == SCALED_TEXT_SYNC_TYPE_ID)) throw fail("content.look")
        if (("fontSize" in content) != (type == SCALED_TEXT_SYNC_TYPE_ID)) throw fail("content.fontSize")
        if ("icon" in content && "look" !in content) throw fail("content.icon")
        val z = (m["z"] as? SyncJson.Integer)?.value ?: throw fail("z")
        if (z < Int.MIN_VALUE || z > Int.MAX_VALUE) throw fail("z")
        val parent = optUuid("parentItemId")
        val x = optReal("x")
        val y = optReal("y")
        if ((parent == null) != (x != null) || (x == null) != (y == null)) throw fail("x")
        return ItemRecord(uuid("id"), kind, x, y, real("w"), optReal("h"), z.toInt(), color("color"), parent, real("sortIndex"), real("createdAt"), content)
    }
}
