package dev.lienzo.core

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import java.io.File

/**
 * A JSON plan: a list of ops applied atomically as one batch (port of LienzoCore's `Plan`). Accepted
 * forms: `[ops…]`, `{"ops": [...], "intent": "...", "board": "..."}` or a JSON string holding either.
 */
data class Plan(val ops: List<JsonValue>, val intent: String? = null, val board: String? = null) {

    /** Fills `title`/`summary`/`imageURL`/`siteName` of link/video `add` ops without a title (network). */
    suspend fun fetchingLinkMetadata(fetcher: LinkMetadataFetcher): Plan {
        val targets = ArrayList<Pair<Int, String>>()
        ops.forEachIndexed { i, op ->
            val o = op as? JsonValue.Obj ?: return@forEachIndexed
            if (o["op"]?.stringValue?.lowercase() != "add") return@forEachIndexed
            val url = o["url"]?.stringValue ?: return@forEachIndexed
            if (o["title"] != null) return@forEachIndexed
            val kind = o["kind"]?.stringValue?.lowercase() ?: "link"
            if (kind == "link" || kind == "video") targets.add(Pair(i, url))
        }
        if (targets.isEmpty() || !fetcher.isEnabled) return this
        val newOps = ops.toMutableList()
        coroutineScope {
            val results = targets.map { (i, url) -> i to async { fetcher.fetch(url) } }
            for ((i, deferred) in results) {
                val meta = deferred.await() ?: continue
                val o = LinkedHashMap((newOps[i] as? JsonValue.Obj)?.fields ?: continue)
                meta.title?.let { o["title"] = JsonValue.Str(it) }
                meta.summary?.let { if (o["summary"] == null) o["summary"] = JsonValue.Str(it) }
                meta.imageURL?.let { if (o["imageURL"] == null) o["imageURL"] = JsonValue.Str(it) }
                meta.siteName?.let { if (o["siteName"] == null) o["siteName"] = JsonValue.Str(it) }
                newOps[i] = JsonValue.Obj(o)
            }
        }
        return copy(ops = newOps)
    }

    companion object {
        fun parse(text: String): Plan {
            val value = try {
                Json.parse(text)
            } catch (e: LienzoException) {
                throw LienzoException.invalid("plan is not valid JSON: ${e.message}")
            }
            return parse(value)
        }

        fun parse(value: JsonValue): Plan = when (value) {
            is JsonValue.Arr -> Plan(value.items)
            is JsonValue.Obj -> {
                val ops = value["ops"]?.arrayValue ?: value["plan"]?.arrayValue
                    ?: throw LienzoException.invalid("plan object needs an \"ops\" array")
                Plan(ops, value["intent"]?.stringValue, value["board"]?.stringValue)
            }
            is JsonValue.Str -> parse(value.value)
            else -> throw LienzoException.invalid("plan must be a JSON array of ops or an object with \"ops\"")
        }
    }
}

/** An entity created by a plan op. */
data class PlanCreated(val op: Int, val ref: String?, val entity: EntityType, val id: String, val kind: ItemKind?) : JsonEncodable {
    override fun toJson() = jsonObject("op" to op, "ref" to ref, "entity" to entity, "id" to id, "kind" to kind)
}

/** Result of applying a plan. */
data class PlanResult(
    val batch: String?,
    val status: BatchStatus?,
    val refs: Map<String, String>,
    val created: List<PlanCreated>,
    val changes: Int,
) : JsonEncodable {
    override fun toJson() = jsonObject("batch" to batch, "status" to status, "refs" to refs, "created" to created, "changes" to changes)
}

/** Applies a plan to a board (`boardRef`, else the plan's `board`) as one batch. */
fun LienzoStore.apply(plan: Plan, boardRef: String?, actor: String, intent: String? = null): PlanResult {
    val ref = boardRef ?: plan.board ?: throw LienzoException.invalid("apply needs a board")
    val board = resolveBoard(ref)
    val result = write(actor, intent ?: plan.intent) { w -> w.apply(plan, board.id) }
    return result.value.copy(batch = result.batch?.id, status = result.batch?.status, changes = result.changeCount)
}

/** Applies a plan inside this write; errors are prefixed with `op #<index> (<name>)`. */
fun Writer.apply(plan: Plan, boardId: String): PlanResult {
    val ctx = PlanContext(this, boardId)
    plan.ops.forEachIndexed { index, op ->
        try {
            ctx.run(op, index)
        } catch (e: LienzoException) {
            val name = op["op"]?.stringValue ?: "?"
            throw e.withMessage("op #$index ($name): ${e.message}")
        } catch (e: Exception) {
            throw LienzoException.invalid("op #$index: $e")
        }
    }
    return PlanResult(batchId, null, ctx.refs, ctx.created, recordedChangeCount)
}

private class PlanContext(val writer: Writer, val boardId: String) {
    val refs = LinkedHashMap<String, String>()
    val created = ArrayList<PlanCreated>()
    val store get() = writer.store

    // MARK: field access

    fun str(o: Map<String, JsonValue>, key: String): String? {
        val v = o[key] ?: return null
        if (v.isNull) return null
        return v.stringValue
    }

    fun num(o: Map<String, JsonValue>, key: String): Double? {
        val v = o[key] ?: return null
        if (v.isNull) return null
        val d = v.doubleValue
        if (d == null || !d.isFinite()) throw LienzoException.invalid("'$key' must be a number")
        return d
    }

    fun int(o: Map<String, JsonValue>, key: String): Int? {
        val d = num(o, key) ?: return null
        if (swiftRound(d) != d) throw LienzoException.invalid("'$key' must be an integer")
        if (Math.abs(d) > Geometry.MAX_INTEGER_FIELD) throw LienzoException.invalid("'$key' is out of range")
        return d.toInt()
    }

    fun pair(o: Map<String, JsonValue>, key: String): Pair<Double, Double>? {
        val v = o[key] ?: return null
        if (v.isNull) return null
        val a = v.arrayValue
        if (a != null && a.size == 2) {
            val x = a[0].doubleValue
            val y = a[1].doubleValue
            if (x != null && y != null) return Pair(x, y)
        }
        val obj = v.objectValue
        if (obj != null) {
            val x = obj["x"]?.doubleValue ?: obj["dx"]?.doubleValue
            val y = obj["y"]?.doubleValue ?: obj["dy"]?.doubleValue
            if (x != null && y != null) return Pair(x, y)
        }
        v.stringValue?.let { s ->
            val parts = s.split(',').map { swiftParseDouble(it.trimSwiftWhitespace()) }
            if (parts.size == 2 && parts[0] != null && parts[1] != null) return Pair(parts[0]!!, parts[1]!!)
        }
        throw LienzoException.invalid("'$key' must be [x, y]")
    }

    fun refName(o: Map<String, JsonValue>): String? {
        var r = str(o, "ref") ?: str(o, "as") ?: str(o, "\$ref") ?: str(o, "name") ?: return null
        if (r.isEmpty()) return null
        if (r.startsWith("$")) r = r.substring(1)
        return r
    }

    /** null = key absent; `Some(null)` = clear. */
    fun color(o: Map<String, JsonValue>): Some<ItemColor?>? {
        if (!o.containsKey("color")) return null
        val v = o.getValue("color")
        val raw = if (v.isNull) null else v.stringValue
        val parsed = ItemColor.parse(raw)
        if (!parsed.valid) {
            throw LienzoException.invalid("unknown color '${raw ?: ""}'", hint = "use white, yellow, green, blue, red, purple or default")
        }
        return Some(parsed.color)
    }

    fun refId(value: String): String? {
        if (!value.startsWith("$")) return null
        val name = value.substring(1)
        return refs[name] ?: throw LienzoException.invalid("unknown plan reference '$value'", hint = "define it earlier with \"ref\": \"$name\"")
    }

    fun item(value: String): Item {
        refId(value)?.let { return store.requireItem(it) }
        return store.resolveItem(value, contextBoardId = boardId)
    }

    fun board(value: String): Board {
        refId(value)?.let { id ->
            store.board(id)?.let { return it }
            store.item(id)?.content?.linkedBoardId?.let { lb -> store.board(lb)?.let { return it } }
            throw LienzoException.notFound("board", value)
        }
        return store.resolveBoard(value)
    }

    fun ids(o: Map<String, JsonValue>): List<String> {
        val raw = ArrayList<String>()
        o["ids"]?.arrayValue?.let { a -> a.mapNotNullTo(raw) { it.stringValue } }
        str(o, "id")?.let { raw.add(it) }
        if (raw.isEmpty()) throw LienzoException.invalid("needs \"id\" or \"ids\"")
        return raw
    }

    fun placement(o: Map<String, JsonValue>, board: String): Placement {
        pair(o, "at")?.let { return Placement.At(it.first, it.second) }
        val x = num(o, "x")
        if (x != null) {
            val y = num(o, "y")
            if (y != null) return Placement.At(x, y)
        }
        val near = str(o, "near")
        if (near != null) {
            val anchor = item(near)
            val dir = PlacementDirection.from(str(o, "dir") ?: "right") ?: throw LienzoException.invalid("dir must be right or below")
            if (anchor.boardId != board) throw LienzoException.invalid("near card ${anchor.id} is on another board")
            return Placement.Near(anchor.id, dir)
        }
        return Placement.Auto
    }

    fun remember(o: Map<String, JsonValue>, index: Int, entity: EntityType, id: String, kind: ItemKind?) {
        val name = refName(o)
        if (name != null) refs[name] = id
        created.add(PlanCreated(index, name, entity, id, kind))
    }

    // MARK: ops

    fun run(op: JsonValue, index: Int) {
        val o = op.objectValue ?: throw LienzoException.invalid("op must be an object")
        val name = str(o, "op")?.lowercase() ?: throw LienzoException.invalid("missing \"op\"")
        when (name) {
            "add" -> add(o, index)
            "edit", "update" -> edit(o)
            "move" -> move(o)
            "connect" -> connect(o, index)
            "disconnect" -> disconnect(o)
            "rm", "delete", "remove" -> remove(o)
            "link" -> link(o, index)
            "board_new", "new_board", "create_board" -> boardNew(o, index)
            "rename_board" -> renameBoard(o)
            "layout" -> layout(o)
            else -> throw LienzoException.invalid(
                "unknown op '$name'", hint = "ops: add, edit, move, connect, disconnect, rm, link, board_new, rename_board, layout",
            )
        }
    }

    fun add(o: Map<String, JsonValue>, index: Int) {
        val dest = str(o, "board")?.let { board(it).id } ?: boardId
        val kindRaw = (str(o, "kind") ?: "note").lowercase()
        val kind = ItemKind.from(kindRaw) ?: throw LienzoException.invalid("unknown kind '$kindRaw'", hint = "note, link, video, image, column, board, ref")
        val placement = placement(o, dest)
        val colorValue = color(o)?.value
        // A size alone makes free text.
        val element = (str(o, "element") ?: (if (o["fontSize"]?.isNull == false) ElementLook.TEXT.raw else null))?.let(ElementPreset::required)
        if (element != null && kind != ItemKind.NOTE) throw LienzoException.invalid("\"element\" only applies to notes (kind is ${kind.raw})")
        if (kind == ItemKind.BOARD) {
            val title = str(o, "title") ?: str(o, "text") ?: throw LienzoException.invalid("board needs a title")
            val creation = writer.createBoard(title, dest, placement, cardColor = colorValue)
            remember(o, index, EntityType.BOARD, creation.board.id, null)
            val n = refName(o)
            if (creation.card != null && n != null) refs["$n.card"] = creation.card.id
            return
        }
        var content = ItemContent()
        when (kind) {
            ItemKind.NOTE -> content = content.copy(
                text = str(o, "text") ?: str(o, "title") ?: "", look = element?.look?.raw, icon = element?.icon,
                fontSize = num(o, "fontSize"),
            )
            ItemKind.COLUMN -> content = content.copy(title = str(o, "title") ?: str(o, "text"))
            ItemKind.LINK, ItemKind.VIDEO -> content = content.copy(
                url = str(o, "url"), title = str(o, "title"), summary = str(o, "summary"), imageURL = str(o, "imageURL"),
                siteName = str(o, "siteName"),
            )
            ItemKind.IMAGE -> {
                content = content.copy(title = str(o, "title"))
                val a = str(o, "assetId")
                val p = str(o, "path")
                content = when {
                    a != null -> content.copy(assetId = a)
                    p != null -> {
                        val path = if (p.startsWith("~/")) System.getProperty("user.home") + p.substring(1) else p
                        content.copy(assetId = store.importAsset(File(path), requireImage = true).id)
                    }
                    else -> throw LienzoException.invalid("image needs \"path\" (local file) or \"assetId\"")
                }
            }
            ItemKind.REF -> {
                val to = str(o, "to") ?: str(o, "target") ?: throw LienzoException.invalid("ref needs \"to\"")
                val t = resolveTarget(to)
                content = content.copy(linkedBoardId = t.first, linkedItemId = t.second)
            }
            ItemKind.BOARD -> {}
        }
        val width = num(o, "w") ?: element?.let { TextScale.width(it.width, if (it.look == ElementLook.TEXT) content.fontSize else null) }
        var spec = NewItem(kind, content, colorValue, width, num(o, "h"), placement)
        val col = str(o, "in") ?: str(o, "column")
        if (col != null) spec = spec.copy(columnId = item(col).id, columnIndex = int(o, "index"))
        val created = writer.addItem(dest, spec)
        remember(o, index, EntityType.ITEM, created.id, created.kind)
    }

    fun resolveTarget(value: String): Pair<String, String?> {
        refId(value)?.let { id ->
            store.board(id)?.let { return Pair(it.id, null) }
            val i = store.requireItem(id)
            return Pair(i.boardId, i.id)
        }
        return when (val r = store.resolve(value)) {
            is ResolvedRef.BoardRef -> Pair(r.board.id, null)
            is ResolvedRef.ItemRef -> Pair(r.item.boardId, r.item.id)
            else -> throw LienzoException.invalid("'$value' is not a board or card")
        }
    }

    fun edit(o: Map<String, JsonValue>) {
        for (raw in ids(o)) {
            val it = item(raw)
            var h: Some<Double?>? = null
            val text = str(o, "text")
            val title = str(o, "title")
            val url = str(o, "url")
            val summary = str(o, "summary")
            val element = str(o, "element")?.let(ElementPreset::required)
            val fontSize: Some<Double?>? = o["fontSize"]?.let { v ->
                if (v.isNull || v.stringValue?.lowercase() == "default") Some(null) else Some(num(o, "fontSize"))
            }
            val color = color(o)
            val x = num(o, "x")
            val y = num(o, "y")
            val w = num(o, "w")
            if (o.containsKey("h")) {
                val v = o.getValue("h")
                h = if (v.isNull || v.stringValue?.lowercase() == "auto") Some(null) else Some(num(o, "h"))
            }
            val z = int(o, "z")
            val patch = ItemPatch(
                text = text, title = title, url = url, summary = summary, color = color, x = x, y = y, w = w, h = h, z = z, element = element,
                fontSize = fontSize,
            )
            val col = str(o, "in") ?: str(o, "column")
            if (col != null) {
                writer.editItem(it.id, patch)
                writer.moveItems(listOf(it.id), MoveTarget.IntoColumn(item(col).id, int(o, "index")))
                continue
            }
            if (patch.isEmpty) throw LienzoException.invalid("edit needs at least one field")
            writer.editItem(it.id, patch)
        }
    }

    fun move(o: Map<String, JsonValue>) {
        val items = ids(o).map { item(it).id }
        val target: MoveTarget = run {
            pair(o, "to")?.let { return@run MoveTarget.To(it.first, it.second) }
            val x = num(o, "x")
            if (x != null) {
                val y = num(o, "y")
                if (y != null) return@run MoveTarget.To(x, y)
            }
            pair(o, "by")?.let { return@run MoveTarget.By(it.first, it.second) }
            str(o, "near")?.let { near ->
                val dir = PlacementDirection.from(str(o, "dir") ?: "right") ?: throw LienzoException.invalid("dir must be right or below")
                return@run MoveTarget.Near(item(near).id, dir)
            }
            (str(o, "in") ?: str(o, "column"))?.let { col -> return@run MoveTarget.IntoColumn(item(col).id, int(o, "index")) }
            if (o["out"]?.boolValue == true) return@run MoveTarget.OutOfColumn
            str(o, "board")?.let { b -> return@run MoveTarget.ToBoard(board(b).id, Placement.Auto) }
            throw LienzoException.invalid("move needs to, by, near, in, out or board")
        }
        writer.moveItems(items, target)
    }

    fun connect(o: Map<String, JsonValue>, index: Int) {
        val f = str(o, "from")
        val t = str(o, "to")
        if (f == null || t == null) throw LienzoException.invalid("connect needs from and to")
        var style: ConnectionStyle? = null
        str(o, "style")?.let { s ->
            style = ConnectionStyle.from(s.lowercase()) ?: throw LienzoException.invalid("style must be solid, dashed or dotted")
        }
        var shape: ConnectionShape? = null
        str(o, "shape")?.let { s ->
            shape = ConnectionShape.from(s.lowercase()) ?: throw LienzoException.invalid("shape must be straight, curved or elbow")
        }
        val fromId = item(f).id
        val toId = item(t).id
        val c = writer.connect(fromId, toId, str(o, "label"), color(o)?.value, style, shape)
        remember(o, index, EntityType.CONNECTION, c.id, null)
    }

    fun disconnect(o: Map<String, JsonValue>) {
        val id = str(o, "id")
        if (id != null) {
            val rid = refId(id)
            if (rid != null) { writer.disconnect(rid); return }
            writer.disconnect(store.resolveConnection(id).id)
            return
        }
        val f = str(o, "from")
        val t = str(o, "to")
        if (f == null || t == null) throw LienzoException.invalid("disconnect needs id or from+to")
        writer.disconnect(item(f).id, item(t).id)
    }

    fun remove(o: Map<String, JsonValue>) {
        val withBoards = o["withBoard"]?.boolValue ?: o["withBoards"]?.boolValue ?: o["with_board"]?.boolValue ?: false
        val resolved = ArrayList<String>()
        for (raw in ids(o)) {
            val id = refId(raw)
            if (id != null) {
                // A board created earlier in the plan (`board_new`) can be removed by its ref.
                if (store.board(id) != null) { writer.deleteBoard(id); continue }
                resolved.add(id)
                continue
            }
            when (val r = store.resolve(raw, contextBoardId = boardId)) {
                is ResolvedRef.ItemRef -> resolved.add(r.item.id)
                is ResolvedRef.ConnectionRef -> resolved.add(r.connection.id)
                is ResolvedRef.BoardRef -> throw LienzoException.invalid("'$raw' is a board (${r.board.id})", hint = "delete boards with `board rm`")
                ResolvedRef.Root -> throw LienzoException.invalid("cannot delete '/'")
            }
        }
        writer.delete(resolved, withBoards)
    }

    fun link(o: Map<String, JsonValue>, index: Int) {
        val to = str(o, "to") ?: str(o, "target") ?: throw LienzoException.invalid("link needs \"to\"")
        val source = str(o, "board")?.let { board(it).id } ?: boardId
        val t = resolveTarget(to)
        val color = color(o)?.value
        val card = writer.addRef(source, t.first, t.second, color, placement(o, source))
        remember(o, index, EntityType.ITEM, card.id, ItemKind.REF)
    }

    fun boardNew(o: Map<String, JsonValue>, index: Int) {
        val title = str(o, "title") ?: throw LienzoException.invalid("board_new needs a title")
        var parent: String? = boardId
        if (o.containsKey("parent")) {
            val p = str(o, "parent")
            parent = if (p != null && p != "/") board(p).id else null
        }
        val where = parent?.let { placement(o, it) } ?: Placement.Auto
        val creation = writer.createBoard(title, parent, where, cardColor = color(o)?.value)
        remember(o, index, EntityType.BOARD, creation.board.id, null)
        val n = refName(o)
        if (creation.card != null && n != null) refs["$n.card"] = creation.card.id
    }

    fun renameBoard(o: Map<String, JsonValue>) {
        val title = str(o, "title") ?: throw LienzoException.invalid("rename_board needs a title")
        val b = str(o, "board")?.let { board(it) } ?: store.requireBoard(boardId)
        writer.renameBoard(b.id, title)
    }

    fun layout(o: Map<String, JsonValue>) {
        val mode = LayoutMode.from((str(o, "mode") ?: "grid").lowercase()) ?: throw LienzoException.invalid("mode must be grid, tree or cluster")
        val b = str(o, "board")?.let { board(it).id } ?: boardId
        val items = o["items"]?.arrayValue?.mapNotNull { it.stringValue }?.map { item(it).id }
        writer.autoLayout(b, mode, items)
    }
}
