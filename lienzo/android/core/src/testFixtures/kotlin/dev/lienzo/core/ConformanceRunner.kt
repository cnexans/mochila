package dev.lienzo.core

import java.io.File
import java.util.regex.Pattern

/**
 * Runner of the shared conformance corpus (`conformance/`, see conformance/README.md) for the Kotlin port:
 * a step-for-step mirror of `Tests/LienzoCoreTests/ConformanceTests.swift`, so both platforms produce the
 * same normalized outputs, compared against the goldens recorded from LienzoCore (Swift).
 *
 * It lives in :core's test fixtures so the JVM unit tests (`ConformanceTest`) and the on-device
 * instrumented tests of :app run the same code.
 *
 * @param root the corpus directory (pure/, scenarios/, schema.json, archives/, assets/).
 * @param tempDir creates an empty temporary directory (one fresh library per scenario).
 */
class ConformanceCorpus(val root: File, private val tempDir: () -> File) {
    /** Every case as `pure/<file>`, `schema/schema.json` or `scenarios/<file>`, in a stable order. */
    fun cases(): List<String> =
        fixtures("pure").map { "pure/$it" } + listOf("schema/schema.json") + fixtures("scenarios").map { "scenarios/$it" }

    private fun fixtures(dir: String): List<String> =
        (File(root, dir).listFiles() ?: emptyArray()).map { it.name }
            .filter { it.endsWith(".json") && !it.endsWith(".expected.json") }.sorted()

    /** Runs one case; returns its differences from the golden (empty = conforms). */
    fun run(case: String): List<String> {
        val (kind, name) = case.split('/', limit = 2).let { it[0] to it[1] }
        return when (kind) {
            "pure" -> pure(File(File(root, "pure"), name))
            "schema" -> schema()
            "scenarios" -> scenario(File(File(root, "scenarios"), name))
            else -> listOf("unknown case $case")
        }
    }

    private fun load(f: File): JsonValue = Json.parse(f.readBytes())

    private fun pure(file: File): List<String> {
        val input = load(file)
        val cases = input["cases"]?.arrayValue ?: return listOf("${file.name}: no cases")
        val outputs = cases.mapIndexed { index, c ->
            val fn = c["fn"]?.stringValue ?: ""
            val out = try {
                PureFunctions.run(fn, c["in"], root)
            } catch (e: LienzoException) {
                errorJson(e)
            } catch (e: Exception) {
                return listOf("${file.name} case #$index ($fn): unexpected error $e")
            }
            jsonObject("fn" to fn, "out" to out)
        }
        return check(file, jsonObject("results" to outputs))
    }

    private fun schema(): List<String> {
        val home = tempDir()
        try {
            val actual = LienzoStore(home).use { store ->
                store.postsNotifications = false
                ConformanceDump.schema(store)
            }
            // Reopening must not migrate again.
            val reopened = LienzoStore(home).use { it.db.scalarInt("PRAGMA user_version") }
            if (reopened != LienzoVersion.SCHEMA) return listOf("user_version after reopening: $reopened")
            return check(File(root, "schema.json"), actual, expectedOnly = true)
        } finally {
            home.deleteRecursively()
        }
    }

    private fun scenario(file: File): List<String> {
        val input = load(file)
        val home = tempDir()
        try {
            return ScenarioRun(home, root).use { run ->
                val outputs = ArrayList<JsonValue>()
                input["seed"]?.let { run.seed(it) }
                (input["steps"]?.arrayValue ?: emptyList()).forEachIndexed { index, step ->
                    outputs.add(jsonObject("step" to index, "do" to (step["do"] ?: JsonValue.Null), "out" to run.step(step)))
                }
                check(file, jsonObject("steps" to outputs))
            }
        } finally {
            home.deleteRecursively()
        }
    }

    private fun check(file: File, actual: JsonValue, expectedOnly: Boolean = false): List<String> {
        val expectedFile = if (expectedOnly) file else File(file.parentFile, file.name.removeSuffix(".json") + ".expected.json")
        if (!expectedFile.exists()) {
            return listOf("missing ${expectedFile.name}: record it with LIENZO_CONFORMANCE_RECORD=1 swift test --filter ConformanceTests")
        }
        val failures = ArrayList<String>()
        JsonDiff.compare(load(expectedFile), actual, "$", failures)
        return failures
    }
}

/** Prefix of the `invalid` error for archives that are not valid JSON of the right shape. */
private const val UNDECODABLE_ARCHIVE = "not a valid .lienzo file: "

internal fun errorJson(e: LienzoException): JsonValue = jsonObject("error" to (e.jsonObject["error"] ?: JsonValue.Null))

internal object JsonDiff {
    /** Numbers compare with a 1e-6 relative tolerance; everything else exactly. */
    fun compare(e: JsonValue, a: JsonValue, path: String, failures: MutableList<String>) {
        when {
            e is JsonValue.Number && a is JsonValue.Number -> {
                val x = e.value
                val y = a.value
                if (Math.abs(x - y) > 1e-6 * maxOf(1.0, Math.abs(x), Math.abs(y))) failures.add("$path: expected $x, got $y")
            }
            e is JsonValue.Obj && a is JsonValue.Obj -> {
                for (k in (e.fields.keys + a.fields.keys).toSortedSet()) {
                    val xv = e.fields[k]
                    val yv = a.fields[k]
                    if (xv == null) { failures.add("$path.$k: unexpected key (value $yv)"); continue }
                    if (yv == null) { failures.add("$path.$k: missing (expected $xv)"); continue }
                    compare(xv, yv, "$path.$k", failures)
                }
            }
            e is JsonValue.Arr && a is JsonValue.Arr -> {
                if (e.items.size != a.items.size) failures.add("$path: expected ${e.items.size} elements, got ${a.items.size}: $a")
                for (i in 0 until minOf(e.items.size, a.items.size)) compare(e.items[i], a.items[i], "$path[$i]", failures)
            }
            else -> if (e != a) failures.add("$path: expected $e, got $a")
        }
    }
}

// MARK: - Pure functions

internal object PureFunctions {
    fun run(fn: String, input: JsonValue?, root: File? = null): JsonValue {
        val v = input ?: JsonValue.Null
        fun str(): String? = if (v.isNull) null else v.stringValue
        fun s(): String = v.stringValue ?: ""
        return when (fn) {
            "id.alphabet" -> JsonValue.Str(IdGenerator.ALPHABET)
            "id.length" -> JsonValue.Number(IdGenerator.LENGTH.toDouble())
            "id.generated" -> {
                val n = (v.doubleValue ?: 100.0).toInt()
                val ids = (0 until n).map { IdGenerator.make() }
                jsonObject("allValid" to ids.all(IdGenerator::isId), "distinct" to (ids.toSet().size == n))
            }
            "id.isID" -> JsonValue.Bool(IdGenerator.isId(s()))
            "id.isPrefix" -> JsonValue.Bool(IdGenerator.isPrefix(s()))
            "actor.normalize" -> JsonValue.Str(Actor.normalize(str()))
            "actor.isAgent" -> JsonValue.Bool(Actor.isAgent(s()))
            "actor.displayName" -> JsonValue.Str(Actor.displayName(s()))
            "version.schema" -> JsonValue.Number(LienzoVersion.SCHEMA.toDouble())
            "kind.all" -> JsonValue.Arr(ItemKind.entries.map { JsonValue.Str(it.raw) })
            "kind.defaultWidth" -> JsonValue.Number(kind(s()).defaultWidth)
            "color.all" -> JsonValue.Arr(ItemColor.entries.map { JsonValue.Str(it.raw) })
            "color.parse" -> {
                val parsed = ItemColor.parse(str())
                if (!parsed.valid) jsonObject("invalid" to true)
                else JsonValue.Obj(mapOf("color" to (parsed.color?.let { JsonValue.Str(it.raw) } ?: JsonValue.Null)))
            }
            "permission.strictness" -> JsonValue.Number((BoardPermission.from(s()) ?: throw LienzoException.invalid("bad permission")).strictness.toDouble())
            "error.exitCode" -> JsonValue.Number((LienzoErrorCode.from(s()) ?: throw LienzoException.invalid("bad code")).exitCode.toDouble())
            "error.json" -> {
                val candidates = v["candidates"]?.let { c ->
                    (c.arrayValue ?: throw LienzoException.invalid("bad candidates")).map {
                        Candidate(it.requireStr("id"), it.requireStr("entity"), it.requireStr("title"), it.str("path"))
                    }
                }
                LienzoException(
                    LienzoErrorCode.from(v["code"]?.stringValue ?: "") ?: LienzoErrorCode.INVALID, v["message"]?.stringValue ?: "",
                    hint = v["hint"]?.stringValue, candidates = candidates,
                ).jsonObject
            }
            "url.normalize" -> JsonValue.of(URLTools.normalize(s()))
            "url.looksLikeURL" -> JsonValue.Bool(URLTools.looksLikeURL(s()))
            "youtube.videoId" -> JsonValue.of(YouTube.videoId(s()))
            "youtube.isValidId" -> JsonValue.Bool(YouTube.isValidId(s()))
            "youtube.urls" -> jsonObject("watch" to YouTube.watchURL(s()), "embed" to YouTube.embedURL(s()), "thumbnail" to YouTube.thumbnailURL(s()))
            "deeplink.parse" -> {
                val p = DeepLink.parse(s()) ?: return JsonValue.Null
                JsonValue.Obj(mapOf("boardId" to JsonValue.Str(p.boardId), "itemId" to JsonValue.of(p.itemId)))
            }
            "deeplink.format" -> {
                val b = v["boardId"]?.stringValue ?: ""
                val i = v["itemId"]?.stringValue
                JsonValue.Str(if (i != null) DeepLink.item(b, i) else DeepLink.board(b))
            }
            "markdown.wikiLinks" -> JsonValue.Arr(MarkdownText.wikiLinks(s()).map { w ->
                JsonValue.Obj(
                    mapOf(
                        "board" to JsonValue.Str(w.board), "card" to JsonValue.of(w.card), "alias" to JsonValue.of(w.alias),
                        "range" to JsonValue.Arr(listOf(JsonValue.Number(w.start.toDouble()), JsonValue.Number(w.end.toDouble()))),
                    ),
                )
            })
            "markdown.deepLinks" -> JsonValue.Arr(MarkdownText.deepLinks(s()).map {
                JsonValue.Obj(mapOf("boardId" to JsonValue.Str(it.boardId), "itemId" to JsonValue.of(it.itemId)))
            })
            "markdown.firstLineTitle" -> {
                val text = v["text"]?.stringValue ?: ""
                val m = v["maxLength"]?.doubleValue
                JsonValue.of(if (m != null) MarkdownText.firstLineTitle(text, m.toInt()) else MarkdownText.firstLineTitle(text))
            }
            "markdown.strip" -> JsonValue.Str(MarkdownText.strip(s()))
            "markdown.snippet" -> {
                val text = v["text"]?.stringValue ?: ""
                val m = v["maxLength"]?.doubleValue
                JsonValue.Str(if (m != null) MarkdownText.snippet(text, m.toInt()) else MarkdownText.snippet(text))
            }
            "item.intrinsicTitle" -> JsonValue.of(item(v).intrinsicTitle)
            "board.validateTitle" -> JsonValue.Str(validateBoardTitle(s()))
            "board.sanitizeTitle" -> JsonValue.Str(sanitizeBoardTitle(s()))
            "search.ftsQuery" -> JsonValue.of(LienzoStore.ftsQuery(s()))
            "archive.remapDeepLinks" -> {
                val map = (v["map"]?.objectValue ?: emptyMap()).mapNotNull { (k, x) -> x.stringValue?.let { k to it } }.toMap()
                JsonValue.Str(remapDeepLinks(v["text"]?.stringValue ?: "", map))
            }
            "geometry.estimatedHeight" -> JsonValue.Number(item(v).estimatedHeight)
            "geometry.columnHeight" -> JsonValue.Number(Geometry.columnHeight(item(v["column"] ?: JsonValue.Null), items(v["children"])))
            "geometry.columnChildPositions" -> JsonValue.Arr(
                Geometry.columnChildPositions(item(v["column"] ?: JsonValue.Null), items(v["children"])).map {
                    jsonObject("id" to it.id, "x" to it.x, "y" to it.y)
                },
            )
            "geometry.frames" -> JsonValue.Obj(Geometry.frames(items(v)).mapValues { rectJson(it.value) })
            "geometry.findSlot" -> {
                val occupied = (v["occupied"]?.arrayValue ?: emptyList()).map(::rect)
                val near = v["near"]?.let(::rect)
                val dir = PlacementDirection.from(v["direction"]?.stringValue ?: "right") ?: PlacementDirection.RIGHT
                val p = Geometry.findSlot(v["w"]?.doubleValue ?: 0.0, v["h"]?.doubleValue ?: 0.0, occupied, near, dir)
                JsonValue.Arr(listOf(JsonValue.Number(p.x), JsonValue.Number(p.y)))
            }
            "geometry.validateCoordinate" -> {
                Geometry.validateCoordinate(v.doubleValue ?: Double.NaN, "x")
                jsonObject("ok" to true)
            }
            "geometry.validateSize" -> {
                Geometry.validateSize(v.doubleValue ?: Double.NaN, "width")
                jsonObject("ok" to true)
            }
            "element.catalog" -> {
                fun raw(s: String?) = if (s == null) JsonValue.Null else JsonValue.Str(s)
                JsonValue.Obj(
                    mapOf(
                        "groups" to JsonValue.Arr(ElementPreset.groups.map { JsonValue.Arr(listOf(raw(it.first), raw(it.second))) }),
                        "elements" to JsonValue.Arr(
                            ElementPreset.all.map {
                                JsonValue.Arr(listOf(raw(it.id), raw(it.title), raw(it.group), raw(it.look?.raw), raw(it.icon), JsonValue.Number(it.width)))
                            },
                        ),
                    ),
                )
            }
            "element.icon" -> ElementIcon.path(s())?.let {
                JsonValue.Obj(mapOf("path" to pathJson(it), "tint" to (ElementIcon.tint(s())?.let(::pathJson) ?: JsonValue.Null)))
            } ?: JsonValue.Null
            "element.search" -> JsonValue.Arr(ElementPreset.search(s()).map { JsonValue.Str(it.id) })
            "element.paths" -> {
                val look = ElementLook.from(v["look"]?.stringValue) ?: throw LienzoException.invalid("bad look")
                val w = v["w"]?.doubleValue ?: 0.0
                val p = look.paths(w, v["h"]?.doubleValue ?: 0.0, v["scale"]?.doubleValue ?: 1.0)
                JsonValue.Obj(
                    mapOf(
                        "outline" to pathJson(p.outline), "detail" to (p.detail?.let(::pathJson) ?: JsonValue.Null),
                        "minHeight" to JsonValue.Number(look.minHeight(w)), "isShape" to JsonValue.Bool(look.isShape),
                        "textArea" to JsonValue.Arr(listOf(JsonValue.Number(look.textWidth), JsonValue.Number(look.textHeight))),
                    ),
                )
            }
            "text.constants" -> JsonValue.Obj(
                mapOf(
                    "defaultFontSize" to JsonValue.Number(TextScale.DEFAULT_FONT_SIZE), "minFontSize" to JsonValue.Number(TextScale.MIN_FONT_SIZE),
                    "maxFontSize" to JsonValue.Number(TextScale.MAX_FONT_SIZE), "minWidth" to JsonValue.Number(TextScale.MIN_WIDTH),
                    "maxWidth" to JsonValue.Number(TextScale.MAX_WIDTH),
                ),
            )
            "text.validated" -> TextScale.validated(v.doubleValue ?: Double.NaN)?.let { JsonValue.Number(it) } ?: JsonValue.Null
            "text.sanitized" -> TextScale.sanitized(v["fontSize"]?.doubleValue, v["look"]?.stringValue)?.let { JsonValue.Number(it) } ?: JsonValue.Null
            "text.width" -> JsonValue.Number(TextScale.width(v["w"]?.doubleValue ?: 0.0, v["fontSize"]?.doubleValue))
            "text.scaled" -> {
                val r = TextScale.scaled(
                    v["w"]?.doubleValue ?: 0.0, v["h"]?.doubleValue ?: 0.0, v["fontSize"]?.doubleValue,
                    v["toW"]?.doubleValue ?: 0.0, v["toH"]?.doubleValue ?: 0.0,
                )
                JsonValue.Obj(
                    mapOf("w" to JsonValue.Number(r.width), "fontSize" to (r.fontSize?.let { JsonValue.Number(it) } ?: JsonValue.Null), "factor" to JsonValue.Number(r.factor)),
                )
            }
            "connection.route" -> connectionRoute(v)?.let(::routeJson) ?: JsonValue.Null
            "connection.preset" -> {
                val preset = ConnectionPreset.from(v["preset"]?.stringValue) ?: throw LienzoException.invalid("bad preset")
                bendJson(preset.shape, ConnectionRoute.presetPoints(preset, rect(v["from"]!!), rect(v["to"]!!)))
            }
            "connection.drag" -> {
                val handle = v["handle"]!!
                val kind = if (handle["kind"]?.stringValue == "vertex") ConnectionRoute.Handle.Kind.VERTEX else ConnectionRoute.Handle.Kind.STRETCH
                val at = ConnectionPoint.fromJson(v["at"]!!)
                val (shape, points) = connectionRoute(v)!!.dragging(kind, handle["index"]!!.doubleValue!!.toInt(), at.x, at.y, v["snap"]?.doubleValue ?: 0.0)
                bendJson(shape, points)
            }
            "connection.removeVertex" -> connectionRoute(v)!!.removingVertex(v["index"]!!.doubleValue!!.toInt()).let { (s, p) -> bendJson(s, p) }
            "rect.ops" -> {
                val rs = (v.arrayValue ?: emptyList()).map(::rect)
                JsonValue.Obj(
                    mapOf(
                        "intersects" to JsonValue.Bool(rs[0].intersects(rs[1])), "union" to rectJson(rs[0].union(rs[1])),
                        "inset" to rectJson(rs[0].inset(5.0)), "boundingBox" to (Rect.boundingBox(rs)?.let(::rectJson) ?: JsonValue.Null),
                        "maxX" to JsonValue.Number(rs[1].maxX), "maxY" to JsonValue.Number(rs[1].maxY),
                    ),
                )
            }
            "layout.grid" -> {
                val ns = nodes(v["nodes"])
                val w = v["rowWidth"]?.doubleValue
                positionsJson(if (w != null) LayoutEngine.grid(ns, w) else LayoutEngine.grid(ns))
            }
            "layout.tree" -> {
                val edges = (v["edges"]?.arrayValue ?: emptyList()).mapNotNull { e ->
                    val a = e.arrayValue ?: return@mapNotNull null
                    if (a.size != 2) return@mapNotNull null
                    val f = a[0].stringValue ?: return@mapNotNull null
                    val t = a[1].stringValue ?: return@mapNotNull null
                    Pair(f, t)
                }
                positionsJson(LayoutEngine.tree(nodes(v["nodes"]), edges))
            }
            "layout.cluster" -> positionsJson(LayoutEngine.cluster(nodes(v["nodes"])))
            "outline.title" -> JsonValue.of(MarkdownOutline.title(s()))
            "outline.parse" -> JsonValue.Arr(MarkdownOutline.parse(s()).map(::outlineJson))
            "outline.sections" -> JsonValue.Arr(MarkdownOutline.sections(s()).map { JsonValue.Str(it) })
            "asset.mimeType" -> {
                val (data, name) = assetInput(v, root)
                JsonValue.Str(AssetInspector.mimeType(data, name))
            }
            "asset.imageSize" -> AssetInspector.imageSize(assetInput(v, root).first)
                ?.let { jsonObject("width" to it.first.toDouble(), "height" to it.second.toDouble()) } ?: JsonValue.Null
            "metadata.parse" -> {
                val m = LinkMetadata.parse(v["html"]?.stringValue ?: "", v["baseURL"]?.stringValue)
                JsonValue.Obj(
                    linkedMapOf(
                        "url" to JsonValue.Str(m.url), "title" to JsonValue.of(m.title), "summary" to JsonValue.of(m.summary),
                        "imageURL" to JsonValue.of(m.imageURL), "siteName" to JsonValue.of(m.siteName),
                    ),
                )
            }
            "metadata.decodeEntities" -> JsonValue.Str(LinkMetadata.decodeEntities(s()))
            "html.metadata" -> {
                val m = HtmlMetadata.parse(v["html"]?.stringValue ?: "", v["baseURL"]?.stringValue)
                JsonValue.Obj(
                    linkedMapOf(
                        "title" to JsonValue.of(m.title), "summary" to JsonValue.of(m.summary), "siteName" to JsonValue.of(m.siteName),
                        "imageURL" to JsonValue.of(m.imageURL), "imageURLs" to JsonValue.Arr(m.imageURLs.map { JsonValue.Str(it) }),
                        "iconURLs" to JsonValue.Arr(m.iconURLs.map { JsonValue.Str(it) }),
                        "refreshURL" to JsonValue.of(m.refreshURL), "declaredCharset" to JsonValue.of(m.declaredCharset),
                        "citationTitle" to JsonValue.of(m.citationTitle),
                        "citationAuthors" to JsonValue.Arr(m.citationAuthors.map { JsonValue.Str(it) }), "hasOpenGraph" to JsonValue.Bool(m.hasOpenGraph),
                    ),
                )
            }
            "html.collapse" -> JsonValue.Str(HtmlText.collapse(s()))
            "html.clean" -> JsonValue.of(HtmlText.clean(v["text"]?.stringValue, (v["max"]?.doubleValue ?: 300.0).toInt()))
            "html.charsetParameter" -> JsonValue.of(HtmlCharset.charsetParameter(s()))
            "html.canonicalCharset" -> JsonValue.of(HtmlCharset.canonical(s()))
            "html.detectCharset" -> JsonValue.Str(HtmlCharset.detect(assetInput(v, root).first, v["headerCharset"]?.stringValue))
            "html.decode" -> {
                val data = assetInput(v, root).first
                val charset = v["charset"]?.stringValue ?: HtmlCharset.detect(data, v["headerCharset"]?.stringValue)
                JsonValue.Str(HtmlCharset.decode(data, charset))
            }
            "url.resolve" -> JsonValue.of(URLTools.resolve(v["ref"]?.stringValue ?: "", v["base"]?.stringValue))
            "url.origin" -> JsonValue.of(URLTools.origin(s()))
            "url.host" -> JsonValue.of(URLTools.host(s()))
            "url.readableTitle" -> JsonValue.Str(URLTools.readableTitle(s()))
            "url.fileTitle" -> JsonValue.of(URLTools.fileTitle(s()))
            "url.isPrivateHost" -> JsonValue.Bool(NetworkAddress.isPrivateHost(s()))
            "url.isPrivateURL" -> JsonValue.Bool(NetworkAddress.isPrivateURL(s()))
            "pdf.usableTitle" -> JsonValue.of(PreviewImaging.usablePDFTitle(v.stringValue))
            "pdf.usableTitleForURL" -> JsonValue.of(PreviewImaging.usablePDFTitle(v["title"]?.stringValue, v["url"]?.stringValue))
            "pdf.worstCase" -> PdfBudget.worstCase(
                v["length"]?.doubleValue?.toLong(), (v["filters"]?.arrayValue ?: emptyList()).mapNotNull { it.stringValue },
            )?.let { JsonValue.Number(it.toDouble()) } ?: JsonValue.Null
            "pdf.text" -> PreviewImaging.pdf(assetInput(v, root).first)?.let { info ->
                JsonValue.Obj(
                    linkedMapOf(
                        "title" to JsonValue.of(info.title), "firstLine" to JsonValue.of(info.firstLine),
                        "rendered" to JsonValue.Bool(info.image != null), "renderable" to JsonValue.Bool(info.renderable),
                        "width" to JsonValue.Number(info.width.toDouble()),
                        "height" to JsonValue.Number(info.height.toDouble()),
                    ),
                )
            } ?: JsonValue.Null
            "youtube.previewURLs" -> jsonObject(
                "oEmbed" to YouTube.oEmbedURL(s()), "maxres" to YouTube.maxResThumbnailURL(s()), "hq" to YouTube.thumbnailURL(s()),
            )
            "arxiv.paperId" -> JsonValue.of(ArXiv.paperId(s()))
            "arxiv.isPDF" -> JsonValue.Bool(ArXiv.isPDF(s()))
            "arxiv.authorsSummary" -> JsonValue.of(ArXiv.authorsSummary((v.arrayValue ?: emptyList()).mapNotNull { it.stringValue }))
            "preview.fittedSize" -> PreviewImaging.fittedSize((v["width"]?.doubleValue ?: 0.0).toInt(), (v["height"]?.doubleValue ?: 0.0).toInt())
                ?.let { jsonObject("width" to it.first.toDouble(), "height" to it.second.toDouble()) } ?: JsonValue.Null
            "preview.constants" -> {
                val previewer = LinkPreviewer(isEnabled = false, transport = { throw HttpTransportException("offline") })
                jsonObject(
                    "userAgent.browser" to LinkPreviewer.BROWSER_USER_AGENT,
                    "userAgent.default" to LinkPreviewer.USER_AGENT.replace(LienzoVersion.CURRENT, "<version>"),
                    "accept.html" to LinkPreviewer.ACCEPT_HTML, "accept.image" to LinkPreviewer.ACCEPT_IMAGE,
                    "accept.json" to LinkPreviewer.ACCEPT_JSON, "acceptLanguage" to LinkPreviewer.ACCEPT_LANGUAGE,
                    "maxPageBytes" to LinkPreviewer.MAX_PAGE_BYTES.toDouble(), "maxImageBytes" to LinkPreviewer.MAX_IMAGE_BYTES.toDouble(),
                    "maxJSONBytes" to LinkPreviewer.MAX_JSON_BYTES.toDouble(), "maxHTMLParseBytes" to previewer.maxBytes.toDouble(),
                    "maxRedirects" to LinkPreviewer.MAX_REDIRECTS.toDouble(), "maxRefreshes" to LinkPreviewer.MAX_REFRESHES.toDouble(),
                    "maxIconAttempts" to LinkPreviewer.MAX_ICON_ATTEMPTS.toDouble(), "timeout" to previewer.timeout,
                    "maxImageAttempts" to LinkPreviewer.MAX_IMAGE_ATTEMPTS.toDouble(), "totalTimeout" to previewer.totalTimeout,
                    "maxPixelSize" to PreviewImaging.MAX_PIXEL_SIZE.toDouble(), "jpegQuality" to PreviewImaging.JPEG_QUALITY,
                    "maxTitle" to HtmlMetadata.MAX_TITLE.toDouble(), "maxSummary" to HtmlMetadata.MAX_SUMMARY.toDouble(),
                    "botWallMarkers" to LinkPreviewer.BOT_WALL_MARKERS,
                    "pdf.maxToUnicodeBytes" to PdfBudget.MAX_TO_UNICODE_BYTES.toDouble(),
                    "pdf.maxCMapTextBytes" to PdfBudget.MAX_CMAP_TEXT_BYTES.toDouble(),
                    "pdf.maxCMapTotalBytes" to PdfBudget.MAX_CMAP_TOTAL_BYTES.toDouble(),
                    "pdf.maxContentBytes" to PdfBudget.MAX_CONTENT_BYTES.toDouble(),
                    "pdf.maxFontBytes" to PdfBudget.MAX_FONT_BYTES.toDouble(),
                    "pdf.maxImagePixels" to PdfBudget.MAX_IMAGE_PIXELS.toDouble(),
                    "pdf.maxResourceDepth" to PdfBudget.MAX_RESOURCE_DEPTH.toDouble(),
                    "pdf.maxResourceVisits" to PdfBudget.MAX_RESOURCE_VISITS.toDouble(),
                    "pdf.maxCMapEntries" to PdfBudget.MAX_CMAP_ENTRIES.toDouble(),
                    "pdf.maxCMapTotalEntries" to PdfBudget.MAX_CMAP_TOTAL_ENTRIES.toDouble(),
                    "pdf.maxRenderOperators" to PdfBudget.MAX_RENDER_OPERATORS.toDouble(),
                    "pdf.renderOperators" to PdfBudget.RENDER_OPERATORS.sorted(),
                    "maxSourcePixels" to PreviewImaging.MAX_SOURCE_PIXELS.toDouble(),
                    "asset.maxImagePixels" to AssetInspector.MAX_IMAGE_PIXELS.toDouble(),
                    "minPDFTime" to LinkPreviewer.MIN_PDF_TIME,
                    "youtube.derivedTitle" to YouTube.derivedTitle("<id>"),
                )
            }
            else -> throw LienzoException.invalid("unknown conformance function '$fn'")
        }
    }

    fun kind(raw: String): ItemKind = ItemKind.from(raw) ?: throw LienzoException.invalid("bad kind $raw")

    /** Bytes of an asset input: `{"file": "assets/x.png"}` (under the corpus), `{"base64": …}` or `{"text": …}`, with an optional `name`. */
    fun assetInput(v: JsonValue, root: File?): Pair<ByteArray, String?> {
        val name = v["name"]?.stringValue
        v["file"]?.stringValue?.let { file ->
            val f = File(root ?: throw LienzoException.invalid("no corpus root"), file)
            return f.readBytes() to (name ?: f.name)
        }
        v["base64"]?.stringValue?.let { b64 ->
            val data = try { java.util.Base64.getDecoder().decode(b64) } catch (e: IllegalArgumentException) { throw LienzoException.invalid("bad base64") }
            return data to name
        }
        return (v["text"]?.stringValue ?: "").toByteArray(Charsets.UTF_8) to name
    }

    /** Item from a partial JSON object (missing fields take the model defaults). */
    fun item(v: JsonValue): Item {
        val k = kind(v["kind"]?.stringValue ?: "note")
        val content = ItemContent.fromJson(v["content"] ?: JsonValue.Obj(emptyMap()))
        return Item(
            id = v["id"]?.stringValue ?: "item222222", boardId = v["boardId"]?.stringValue ?: "board22222", kind = k,
            x = v["x"]?.doubleValue ?: 0.0, y = v["y"]?.doubleValue ?: 0.0, w = v["w"]?.doubleValue ?: k.defaultWidth, h = v["h"]?.doubleValue,
            z = (v["z"]?.doubleValue ?: 0.0).toInt(), color = v["color"]?.stringValue?.let { ItemColor.from(it) },
            parentItemId = v["parentItemId"]?.stringValue, sortIndex = v["sortIndex"]?.doubleValue ?: 0.0, content = content,
        )
    }

    fun items(v: JsonValue?): List<Item> = (v?.arrayValue ?: emptyList()).map(::item)

    fun rect(v: JsonValue) = Rect(v["x"]?.doubleValue ?: 0.0, v["y"]?.doubleValue ?: 0.0, v["w"]?.doubleValue ?: 0.0, v["h"]?.doubleValue ?: 0.0)

    fun connectionRoute(v: JsonValue): ConnectionRoute? = ConnectionRoute.between(
        rect(v["from"]!!), rect(v["to"]!!), ConnectionShape.from(v["shape"]?.stringValue) ?: throw LienzoException.invalid("bad shape"),
        v["points"]?.let(ConnectionPoint::listFromJson), v["gap"]?.doubleValue ?: ConnectionRoute.GAP, v["scale"]?.doubleValue ?: 1.0,
        ElementLook.from(v["fromLook"]?.stringValue), ElementLook.from(v["toLook"]?.stringValue),
    )

    fun pathJson(p: ElementPath): JsonValue = JsonValue.Arr(
        p.commands.map { c -> JsonValue.Arr(listOf(JsonValue.Str(c.op.toString())) + c.values.map { JsonValue.Number(it) }) },
    )

    /** The route's bends, ends and measures, plus samples of the line (every 8th point) and its handles. */
    fun routeJson(r: ConnectionRoute): JsonValue = jsonObject(
        "vertices" to r.vertices, "start" to r.start, "end" to r.end, "midpoint" to r.midpoint, "length" to r.length,
        "bounds" to rectJson(r.bounds), "count" to r.line.size, "samples" to r.line.filterIndexed { i, _ -> i % 8 == 0 },
        "trimmedEnd" to r.trimmed(8.0).last(), "distanceToOrigin" to r.distance(0.0, 0.0),
        "handles" to r.handles(minLength = 40.0, avoidsLabel = true).map {
            jsonObject("kind" to it.kind.name.lowercase(), "index" to it.index, "position" to it.position)
        },
    )

    fun bendJson(shape: ConnectionShape, points: List<ConnectionPoint>?): JsonValue = jsonObject("shape" to shape, "points" to points)

    fun rectJson(r: Rect): JsonValue = jsonObject("x" to r.x, "y" to r.y, "w" to r.w, "h" to r.h)

    fun nodes(v: JsonValue?): List<LayoutEngine.Node> = (v?.arrayValue ?: emptyList()).map {
        LayoutEngine.Node(it["id"]?.stringValue ?: "", it["w"]?.doubleValue ?: 0.0, it["h"]?.doubleValue ?: 0.0, it["color"]?.stringValue?.let { c -> ItemColor.from(c) })
    }

    fun positionsJson(p: Map<String, Point>): JsonValue =
        JsonValue.Obj(p.mapValues { JsonValue.Arr(listOf(JsonValue.Number(it.value.x), JsonValue.Number(it.value.y))) })

    fun outlineJson(n: OutlineNode): JsonValue = jsonObject(
        "text" to n.text, "body" to n.body, "isHeading" to n.isHeading, "noteText" to n.noteText, "children" to n.children.map(::outlineJson),
    )
}

// MARK: - Library dumps

internal object ConformanceDump {
    val timestampKeys = setOf("createdAt", "updatedAt", "at", "exportedAt")

    fun schema(store: LienzoStore): JsonValue {
        val db = store.db
        val objects = db.query("SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY name").map { r ->
            JsonValue.Obj(
                mapOf(
                    "type" to JsonValue.Str(r.string("type") ?: ""), "name" to JsonValue.Str(r.string("name") ?: ""),
                    "table" to JsonValue.Str(r.string("tbl_name") ?: ""), "sql" to JsonValue.of(r.string("sql")),
                ),
            )
        }
        val columns = LinkedHashMap<String, JsonValue>()
        for (table in listOf("boards", "items", "connections", "assets", "batches", "changes", "links", "folders")) {
            columns[table] = JsonValue.Arr(db.query("PRAGMA table_info($table)").map { r ->
                JsonValue.Obj(
                    mapOf(
                        "name" to JsonValue.Str(r.string("name") ?: ""), "type" to JsonValue.Str(r.string("type") ?: ""),
                        "notnull" to JsonValue.Number((r.int("notnull") ?: 0).toDouble()), "default" to JsonValue.of(r.string("dflt_value")),
                        "pk" to JsonValue.Number((r.int("pk") ?: 0).toDouble()),
                    ),
                )
            })
        }
        return jsonObject(
            "userVersion" to db.scalarInt("PRAGMA user_version"),
            "schemaVersion" to LienzoVersion.SCHEMA,
            "journalMode" to (db.query("PRAGMA journal_mode").firstOrNull()?.string("journal_mode") ?: ""),
            "migrations" to Schema.migrations,
            "objects" to objects,
            "columns" to columns,
        )
    }

    private fun strip(v: JsonValue): JsonValue = when (v) {
        is JsonValue.Obj -> JsonValue.Obj(v.fields.filterKeys { it !in timestampKeys }.mapValues { strip(it.value) })
        is JsonValue.Arr -> JsonValue.Arr(v.items.map(::strip))
        else -> v
    }

    fun library(store: LienzoStore): JsonValue {
        val db = store.db
        val dump = jsonObject(
            "boards" to db.query("SELECT $BOARD_COLUMNS FROM boards ORDER BY rowid").map { strip(boardFromRow(it).toJson()) },
            "items" to db.query("SELECT $ITEM_COLUMNS FROM items ORDER BY rowid").map { strip(itemFromRow(it).toJson()) },
            "connections" to db.query("SELECT $CONNECTION_COLUMNS FROM connections ORDER BY rowid").map { strip(connectionFromRow(it).toJson()) },
            "assets" to db.query("SELECT * FROM assets ORDER BY id").map { strip(assetFromRow(it).toJson()) },
            "batches" to db.query("SELECT * FROM batches ORDER BY rowid").map { strip(batchFromRow(it).toJson()) },
            "changes" to db.query("SELECT * FROM changes ORDER BY seq").map { strip(changeFromRow(it).toJson()) },
            "links" to db.query("SELECT * FROM links").map { linkFromRow(it).toJson() },
            "itemsFts" to db.query("SELECT item_id, board_id, kind, title, body FROM items_fts").map { r ->
                jsonObject(
                    "itemId" to (r.string("item_id") ?: ""), "boardId" to (r.string("board_id") ?: ""), "kind" to (r.string("kind") ?: ""),
                    "title" to (r.string("title") ?: ""), "body" to (r.string("body") ?: ""),
                )
            },
            "boardsFts" to db.query("SELECT board_id, title FROM boards_fts").map { r ->
                jsonObject("boardId" to (r.string("board_id") ?: ""), "title" to (r.string("title") ?: ""))
            },
        )
        // Only libraries that ever had a folder list them, so older goldens stay as they were.
        val folders = db.query("SELECT $FOLDER_COLUMNS FROM folders ORDER BY rowid").map { strip(folderFromRow(it).toJson()) }
        if (folders.isEmpty()) return dump
        return JsonValue.Obj(LinkedHashMap(dump.fields).apply { put("folders", JsonValue.Arr(folders)) })
    }
}

// MARK: - Scenarios

/** One scenario: a fresh library, optional seed with fixed ids, then steps (see conformance/README.md). */
internal class ScenarioRun(home: File, private val root: File) : AutoCloseable {
    val store = LienzoStore(home).also { it.postsNotifications = false }

    /** id -> stable name (`@label`, `@B1`, … or the id itself for seeded entities). */
    private val names = HashMap<String, String>()

    /** label -> id (labels are written `@label` in step inputs). */
    private val labels = HashMap<String, String>()
    private val counters = HashMap<String, Int>()
    private val archives = HashMap<String, LienzoArchive>()

    /**
     * sha256 of re-encoded preview images (downscaled, rendered PDF pages) -> `@R1`, `@R2`…: their bytes differ between
     * platforms, so outputs name them instead (see conformance/README.md "Link previews").
     */
    private val reencoded = HashMap<String, String>()
    private var lastSeq = 0
    private var lastBatchRow = 0

    override fun close() = store.close()

    fun seed(seed: JsonValue) {
        val actor = seed["actor"]?.stringValue ?: Actor.USER
        val seeded = ArrayList<String>()
        store.write(actor, "seed") { w ->
            for (b in seed["boards"]?.arrayValue ?: emptyList()) {
                val board = Board(
                    id = fixedId(b), title = b["title"]?.stringValue ?: "", parentId = b["parentId"]?.stringValue,
                    permission = BoardPermission.from(b["permission"]?.stringValue ?: "free") ?: BoardPermission.FREE,
                )
                w.commit(board, null)
                seeded.add(board.id)
            }
            for (i in seed["items"]?.arrayValue ?: emptyList()) {
                fixedId(i)
                if (i["boardId"]?.stringValue == null) throw LienzoException.invalid("seed item needs boardId")
                w.commit(PureFunctions.item(i), null)
                seeded.add(i["id"]!!.stringValue!!)
            }
            for (c in seed["connections"]?.arrayValue ?: emptyList()) {
                val conn = Connection(
                    id = fixedId(c), boardId = c["boardId"]?.stringValue ?: "", fromId = c["fromId"]?.stringValue ?: "",
                    toId = c["toId"]?.stringValue ?: "", label = c["label"]?.stringValue,
                    color = c["color"]?.stringValue?.let { ItemColor.from(it) }, style = c["style"]?.stringValue?.let { ConnectionStyle.from(it) },
                )
                w.commit(conn, null)
                seeded.add(conn.id)
            }
        }
        for (id in seeded) { names[id] = id; labels[id] = id }
        assignNames(emptyMap(), "seed")
    }

    private fun fixedId(v: JsonValue): String {
        val id = v["id"]?.stringValue
        if (id == null || !IdGenerator.isId(id)) throw LienzoException.invalid("seed ids must be 10 chars of the id alphabet: ${v["id"] ?: JsonValue.Null}")
        return id
    }

    fun step(raw: JsonValue): JsonValue {
        val s = substitute(raw)
        val stepLabels = HashMap<String, String>()
        val result = try {
            execute(s, stepLabels)
        } catch (e: LienzoException) {
            errorJson(e)
        } catch (e: Exception) {
            jsonObject("error" to jsonObject("code" to "unexpected", "message" to e.toString()))
        }
        runCatching { assignNames(stepLabels, s["nameBatch"]?.stringValue) }
        val normalized = normalize(result)
        return if (s["do"]?.stringValue == "snapshot") sortIndexes(normalized) else normalized
    }

    /** Index tables have no meaningful order: sort them by their (normalized) keys. */
    private fun sortIndexes(v: JsonValue): JsonValue {
        if (v !is JsonValue.Obj) return v
        val o = LinkedHashMap(v.fields)
        fun key(e: JsonValue, fields: List<String>) = fields.joinToString("\u0001") { e[it]?.stringValue ?: "" }
        fun sorted(name: String, fields: List<String>) {
            val a = o[name]?.arrayValue ?: return
            o[name] = JsonValue.Arr(a.sortedWith { x, y -> key(x, fields).compareTo(key(y, fields)) })
        }
        sorted("links", listOf("sourceBoardId", "sourceItemId", "targetBoardId", "targetItemId", "kind"))
        sorted("itemsFts", listOf("itemId"))
        sorted("boardsFts", listOf("boardId"))
        return JsonValue.Obj(o)
    }

    private fun actor(s: JsonValue) = s["actor"]?.stringValue ?: Actor.USER

    /** A trash entry without its random id and timestamps. */
    private fun trashJson(e: TrashEntry): JsonValue = JsonValue.Obj(
        mapOf(
            "entity" to JsonValue.Str(e.entity.raw), "entityId" to JsonValue.Str(e.entityId), "boardId" to JsonValue.Str(e.boardId),
            "parentId" to JsonValue.of(e.parentId), "cardId" to JsonValue.of(e.cardId), "title" to JsonValue.Str(e.title),
            "batchId" to JsonValue.Str(e.batchId), "actor" to JsonValue.Str(e.actor), "restored" to JsonValue.Bool(e.restoredAt != null),
        ),
    )

    private fun str(s: JsonValue, key: String): String? {
        val v = s[key] ?: return null
        if (v.isNull) return null
        return v.stringValue
    }

    private fun req(s: JsonValue, key: String): String = str(s, key) ?: throw LienzoException.invalid("step needs '$key'")

    private fun ids(s: JsonValue, key: String = "ids"): List<String> =
        (s[key]?.arrayValue ?: emptyList()).map { v -> resolveId(v.stringValue ?: throw LienzoException.invalid("bad id")) }

    private fun resolveId(ref: String): String = store.resolve(ref).id ?: throw LienzoException.invalid("'/' is not an entity")

    private fun batchId(s: JsonValue): String = store.resolveBatch(req(s, "batch")).id

    private fun execute(s: JsonValue, stepLabels: MutableMap<String, String>): JsonValue {
        val op = s["do"]?.stringValue ?: ""
        val actor = actor(s)
        val intent = str(s, "intent")
        fun write(body: (Writer) -> Any?): JsonValue = toJsonValue(store.write(actor, intent, body).value) ?: JsonValue.Null
        fun boardOrNull(key: String) = str(s, key)?.let { store.resolveBoard(it).id }
        return when (op) {
            // Writes
            "apply" -> {
                val plan = Plan.parse(s["plan"] ?: JsonValue.Null)
                val r = store.apply(plan, str(s, "board"), actor, intent)
                for ((k, v) in r.refs) stepLabels[k.replace(".", "_")] = v
                r.toJson()
            }
            "createBoard" -> {
                val parent = store.resolveParent(str(s, "parent"))
                val folder = str(s, "folder")?.let { store.resolveFolder(it) }
                val permission = BoardPermission.from(str(s, "permission") ?: "free") ?: BoardPermission.FREE
                val r = store.write(actor, intent) {
                    it.createBoard(req(s, "title"), parent?.id, permission = permission, folderId = folder?.id)
                }.value
                str(s, "as")?.let { label ->
                    stepLabels[label] = r.board.id
                    r.card?.let { stepLabels[label + "_card"] = it.id }
                }
                r.toJson()
            }
            "renameBoard" -> {
                val b = store.resolveBoard(req(s, "board"))
                write { it.renameBoard(b.id, req(s, "title")) }
            }
            "setPermission" -> {
                val b = store.resolveBoard(req(s, "board"))
                val p = BoardPermission.from(req(s, "permission")) ?: throw LienzoException.invalid("bad permission")
                write { it.setPermission(b.id, p) }
            }
            "deleteBoard" -> {
                val b = store.resolveBoard(req(s, "board"))
                write { it.deleteBoard(b.id) }
            }
            "moveBoard" -> {
                val b = store.resolveBoard(req(s, "board"))
                // `folder` (a folder reference) or `root: true` use moveBoard with a destination; otherwise `parent`.
                val f = str(s, "folder")
                if (f != null) {
                    val folder = store.resolveFolder(f)
                    write { it.moveBoard(b.id, BoardDestination.InFolder(folder.id)) }
                } else if (s["root"]?.boolValue == true) {
                    write { it.moveBoard(b.id, BoardDestination.Root) }
                } else {
                    val parent = store.resolveParent(str(s, "parent"))
                    write { it.moveBoard(b.id, parent?.id) }
                }
            }
            "createFolder" -> {
                val parent = store.resolveFolderParent(str(s, "parent"))
                val f = store.write(actor, intent) { it.createFolder(req(s, "title"), parent?.id) }.value
                str(s, "as")?.let { stepLabels[it] = f.id }
                f.toJson()
            }
            "renameFolder" -> {
                val f = store.resolveFolder(req(s, "folder"))
                write { it.renameFolder(f.id, req(s, "title")) }
            }
            "moveFolder" -> {
                val f = store.resolveFolder(req(s, "folder"))
                val parent = store.resolveFolderParent(str(s, "parent"))
                write { it.moveFolder(f.id, parent?.id) }
            }
            "deleteFolder" -> {
                val f = store.resolveFolder(req(s, "folder"))
                write { it.deleteFolder(f.id) }
            }
            "trashList" -> JsonValue.Arr(store.trashList().map(::trashJson))
            "restoreTrash" -> {
                val id = req(s, "entity")
                val entry = store.trashEntryForEntity(id) ?: throw LienzoException.notFound("trash entry", id)
                trashJson(store.write(actor, intent) { it.restoreTrash(entry.id) }.value)
            }
            "edit" -> {
                val id = resolveId(req(s, "item"))
                val patch = itemPatch(s["patch"] ?: JsonValue.Obj(emptyMap()))
                write { it.editItem(id, patch) }
            }
            "move" -> {
                val items = ids(s)
                val target = moveTarget(s["target"] ?: JsonValue.Null)
                write { it.moveItems(items, target) }
            }
            "duplicate" -> {
                val items = ids(s)
                write { it.duplicateItems(items, s["dx"]?.doubleValue ?: 30.0, s["dy"]?.doubleValue ?: 30.0) }
            }
            "delete" -> {
                val items = ids(s)
                write { it.delete(items, s["withBoards"]?.boolValue ?: false) }
            }
            "connect" -> {
                val from = resolveId(req(s, "from"))
                val to = resolveId(req(s, "to"))
                val color = colorValue(s)?.value
                val style = str(s, "style")?.let { ConnectionStyle.from(it) ?: throw LienzoException.invalid("bad style") }
                val shape = str(s, "shape")?.let { ConnectionShape.from(it) ?: throw LienzoException.invalid("bad shape") }
                write { it.connect(from, to, str(s, "label"), color, style, shape) }
            }
            "updateConnection" -> {
                val id = resolveId(req(s, "id"))
                val label = s["label"]?.let { Some(if (it.isNull) null else it.stringValue) }
                val color = colorValue(s)
                val style = s["style"]?.let { st -> Some(if (st.isNull) null else st.stringValue?.let { ConnectionStyle.from(it) }) }
                val shape = s["shape"]?.let { v -> Some(if (v.isNull) null else ConnectionShape.from(v.stringValue)) }
                val points = s["points"]?.let { v -> Some(if (v.isNull) null else ConnectionPoint.listFromJson(v)) }
                write { it.updateConnection(id, ConnectionPatch(label, color, style, shape, points)) }
            }
            "disconnect" -> {
                val id = str(s, "id")
                if (id != null) {
                    val cid = resolveId(id)
                    write { it.disconnect(cid) }
                } else {
                    val from = resolveId(req(s, "from"))
                    val to = resolveId(req(s, "to"))
                    write { it.disconnect(from, to) }
                }
            }
            "layout" -> {
                val b = store.resolveBoard(req(s, "board"))
                val mode = LayoutMode.from(req(s, "mode")) ?: throw LienzoException.invalid("bad mode")
                val items = if (s["items"] == null) null else ids(s, "items")
                write { it.autoLayout(b.id, mode, items) }
            }
            "undo" -> {
                val id = batchId(s)
                write { it.undoBatch(id) }
            }
            "accept" -> {
                val id = batchId(s)
                write { it.acceptBatch(id) }
            }
            "discard" -> {
                val id = batchId(s)
                write { it.discardBatch(id) }
            }
            "importMarkdown" -> {
                val board = boardOrNull("board")
                val parent = store.resolveParent(str(s, "parent"))
                val mode = MarkdownImportMode.from(str(s, "mode") ?: "mindmap") ?: throw LienzoException.invalid("bad mode")
                val r = store.write(actor, intent) { it.importMarkdown(req(s, "markdown"), board, str(s, "title"), parent?.id, mode) }.value
                str(s, "as")?.let { stepLabels[it] = r.boardId }
                r.toJson()
            }
            "importAsset" -> {
                val f = File(root, req(s, "file"))
                store.importAsset(f.readBytes(), originalName = str(s, "name") ?: f.name, requireImage = s["requireImage"]?.boolValue ?: false).toJson()
            }
            "exportArchive" -> {
                val b = store.resolveBoard(req(s, "board"))
                val a = store.exportArchive(b.id, s["withChildren"]?.boolValue ?: false, s["includeAssetData"]?.boolValue ?: true)
                // Round trip through the file encoding, as a real export/import does.
                val decoded = LienzoArchive.decode(a.encoded())
                archives[req(s, "as")] = decoded
                val out = decoded.toJson()
                if (s["dataSummary"]?.boolValue == true) {
                    // Asset bytes are pinned by `assets`; here only whether they travel.
                    val assets = out.fields["assets"]?.arrayValue?.map { a ->
                        if (a !is JsonValue.Obj) return@map a
                        val ao = LinkedHashMap(a.fields)
                        ao["hasData"] = JsonValue.Bool(ao["data"].let { it != null && !it.isNull })
                        ao.remove("data")
                        if (reencoded.containsKey(ao["id"]?.stringValue ?: "")) ao.remove("size")
                        JsonValue.Obj(ao)
                    }
                    if (assets != null) JsonValue.Obj(out.fields + ("assets" to JsonValue.Arr(assets))) else out
                } else out
            }
            "importArchive" -> {
                val label = str(s, "archive")
                val archive = if (label != null) {
                    archives[label] ?: throw LienzoException.invalid("unknown archive $label")
                } else {
                    LienzoArchive.decode(File(root, req(s, "file")).readBytes())
                }
                val parent = store.resolveParent(str(s, "parent"))
                val linkFrom = boardOrNull("linkFrom")
                val r = store.write(actor, intent) { it.importArchive(archive, parent?.id, linkFrom) }.value
                str(s, "as")?.let { stepLabels[it] = r.rootBoardId }
                // Ids generated for entities the import skipped never reach the library: mark them.
                val out = r.toJson() as JsonValue.Obj
                val m = r.idMap.mapValues { (_, id) ->
                    val exists = store.board(id, includeDeleted = true) != null || store.item(id, includeDeleted = true) != null ||
                        store.connection(id, includeDeleted = true) != null
                    if (exists) JsonValue.Str(id) else JsonValue.Str("(unused)")
                }
                JsonValue.Obj(out.fields + ("idMap" to JsonValue.Obj(m)))
            }
            "decodeArchive" -> {
                val text = str(s, "text")
                val data = text?.toByteArray(Charsets.UTF_8) ?: File(root, req(s, "file")).readBytes()
                // The detail after "not a valid .lienzo file: " is the JSON library's own wording (JSONDecoder on
                // Swift): only the outcome is pinned.
                val a = try {
                    LienzoArchive.decode(data)
                } catch (e: LienzoException) {
                    if (!e.message.startsWith(UNDECODABLE_ARCHIVE)) throw e
                    throw LienzoException(e.code, UNDECODABLE_ARCHIVE.removeSuffix(": "))
                }
                jsonObject("root" to a.root, "boards" to a.boards.size, "items" to a.items.size, "connections" to a.connections.size, "assets" to a.assets.size)
            }
            // Link previews (recorded HTTP fixtures under conformance/http/<case>/)
            "previewLink" -> {
                val transport = fixtures(s)
                val preview = LinkPreviewer(transport = transport).previewBlocking(req(s, "url"))
                noteReencoded(preview)
                jsonObject("preview" to previewJson(preview), "requests" to requestsJson(transport.requests))
            }
            "addLink" -> {
                val b = store.resolveBoard(req(s, "board"))
                var placement: Placement = Placement.Auto
                val x = s["x"]?.doubleValue
                val y = s["y"]?.doubleValue
                if (x != null && y != null) placement = Placement.At(x, y)
                str(s, "near")?.let { near ->
                    placement = Placement.Near(resolveId(near), PlacementDirection.from(str(s, "dir") ?: "right") ?: PlacementDirection.RIGHT)
                }
                val created = store.write(actor, intent) { it.addLink(b.id, req(s, "url"), str(s, "title"), placement = placement) }
                str(s, "as")?.let { stepLabels[it] = created.value.id }
                val out = LinkedHashMap<String, JsonValue>()
                out["placeholder"] = created.value.toJson()
                if (str(s, "http") != null) {
                    val outcome = fill(s, created.value.id, actor, created.batch?.id, null, LinkPreviewMode.FILL)
                    out.putAll(outcome)
                    out["sameBatch"] = JsonValue.Bool(outcome["batchId"]?.stringValue == created.batch?.id)
                }
                out["batchId"] = JsonValue.of(created.batch?.id)
                JsonValue.Obj(out)
            }
            "fillLink", "refreshLink" -> {
                val id = resolveId(req(s, "item"))
                val continuing = str(s, "continuing")?.let { store.resolveBatch(it).id }
                JsonValue.Obj(fill(s, id, actor, continuing, intent, if (op == "refreshLink") LinkPreviewMode.REFRESH else LinkPreviewMode.FILL))
            }
            "fillLinks", "refreshLinks" -> {
                // Ids verbatim (cards may be deleted: they do not resolve), other references resolved.
                val items = (s["items"]?.arrayValue ?: emptyList()).map { v ->
                    val ref = v.stringValue ?: ""
                    if (IdGenerator.isId(ref)) ref else resolveId(ref)
                }
                val continuing = str(s, "continuing")?.let { store.resolveBatch(it).id }
                val transport = fixtures(s)
                val previewer = LinkPreviewer(transport = transport)
                val mode = if (op == "refreshLinks") LinkPreviewMode.REFRESH else LinkPreviewMode.FILL
                // One preview at a time: the order of the writes (and of the change log) is then fixed.
                val outcomes = kotlinx.coroutines.runBlocking {
                    store.fillLinkPreviews(items, actor, continuing, intent, mode, previewer, maxConcurrent = 1)
                }
                outcomes.forEach { noteReencoded(it.preview) }
                jsonObject(
                    "outcomes" to JsonValue.Arr(outcomes.map { o ->
                        JsonValue.Obj(linkedMapOf(
                            "item" to (o.item?.toJson() ?: JsonValue.Null), "changes" to JsonValue.Number(o.changeCount.toDouble()),
                            "skipped" to JsonValue.of(o.skipped), "batchId" to JsonValue.of(o.batch?.id),
                            "batchStatus" to JsonValue.of(o.batch?.status?.raw), "source" to JsonValue.of(o.preview?.source?.raw),
                        ))
                    }),
                    "requests" to requestsJson(transport.requests),
                )
            }
            "assets" -> JsonValue.Arr(
                store.assets().sortedWith(compareBy<Asset>({ it.originalName ?: "" }, { it.id })).map(::assetJson),
            )
            // Reads
            "resolve" -> {
                val context = boardOrNull("context")
                resolvedJson(store.resolve(req(s, "ref"), context))
            }
            "resolveBoard" -> {
                val b = store.resolveBoard(req(s, "ref"))
                jsonObject("id" to b.id, "title" to b.title)
            }
            "resolveParent" -> store.resolveParent(str(s, "ref"))?.let { jsonObject("id" to it.id, "title" to it.title) } ?: JsonValue.Null
            "resolveItem" -> {
                val context = boardOrNull("context")
                val i = store.resolveItem(req(s, "ref"), context)
                jsonObject("id" to i.id, "title" to store.displayTitle(i))
            }
            "findCard" -> {
                val b = store.resolveBoard(req(s, "board"))
                val i = store.findCard(req(s, "ref"), b.id)
                jsonObject("id" to i.id, "title" to store.displayTitle(i))
            }
            "displayTitle" -> JsonValue.Str(store.displayTitle(store.requireItem(resolveId(req(s, "item")))))
            "resolveWikiTarget" -> when (val r = store.resolveWikiTarget(req(s, "target"), boardOrNull("from"))) {
                is WikiLinkResolution.Resolved -> JsonValue.Obj(
                    mapOf("resolved" to JsonValue.Obj(mapOf("boardId" to JsonValue.Str(r.boardId), "itemId" to JsonValue.of(r.itemId)))),
                )
                WikiLinkResolution.Unresolved -> JsonValue.Obj(mapOf("unresolved" to JsonValue.Bool(true)))
                is WikiLinkResolution.Ambiguous -> JsonValue.Obj(mapOf("ambiguous" to toJsonValue(r.candidates)!!))
            }
            "wikiLinkIssues" -> {
                val item = str(s, "item")
                if (item != null) toJsonValue(store.wikiLinkIssues(store.requireItem(resolveId(item))))!!
                else toJsonValue(store.wikiLinkIssuesInBoard(store.resolveBoard(req(s, "board")).id))!!
            }
            "previewItems" -> toJsonValue(store.previewItems(store.resolveBoard(req(s, "board")).id, (s["limit"]?.doubleValue ?: 10.0).toInt()))!!
            "children" -> JsonValue.Arr(store.children(store.resolveBoard(req(s, "board")).id).map { jsonObject("id" to it.id, "title" to it.title) })
            "folderList" -> toJsonValue(store.folderList())!!
            "resolveFolder" -> store.resolveFolder(req(s, "ref")).toJson()
            "rootBoards" -> JsonValue.Arr(store.rootBoards().map { jsonObject("id" to it.id, "title" to it.title) })
            "snapshot" -> ConformanceDump.library(store)
            "boardSnapshot" -> store.snapshot(store.resolveBoard(req(s, "board")).id).toJson()
            "markdown" -> {
                val b = store.resolveBoard(req(s, "board"))
                JsonValue.Str(store.renderMarkdown(b.id, (s["depth"]?.doubleValue ?: 0.0).toInt()))
            }
            "search" -> {
                val board = boardOrNull("board")
                val kind = str(s, "kind")?.let { PureFunctions.kind(it) }
                val hits = store.search(req(s, "query"), board, kind, (s["limit"]?.doubleValue ?: 50.0).toInt())
                JsonValue.Arr(hits.map { h -> JsonValue.Obj((h.toJson() as JsonValue.Obj).fields - "rank") })
            }
            "tree" -> toJsonValue(store.tree(boardOrNull("board"), s["depth"]?.doubleValue?.toInt()))!!
            "boardList" -> toJsonValue(store.boardList())!!
            "list" -> toJsonValue(store.list(store.resolveBoard(req(s, "board")).id))!!
            "detail" -> store.detail(resolveId(req(s, "item"))).toJson()
            "neighbors" -> {
                val ref = store.resolve(req(s, "ref"))
                val dir = TraversalDirection.from(str(s, "dir") ?: "both") ?: TraversalDirection.BOTH
                toJsonValue(store.neighbors(ref, (s["depth"]?.doubleValue ?: 1.0).toInt(), dir))!!
            }
            "backlinks" -> toJsonValue(store.backlinks(store.resolve(req(s, "ref"))))!!
            "path" -> {
                val from = store.resolve(req(s, "from"))
                val to = store.resolve(req(s, "to"))
                toJsonValue(store.shortestPath(from, to, s["directed"]?.boolValue ?: false))!!
            }
            "boardInfo" -> store.boardInfo(store.resolveBoard(req(s, "board")).id).toJson()
            "batches" -> {
                val status = str(s, "status")?.let { BatchStatus.from(it) }
                toJsonValue(store.batches(status, str(s, "actorFilter"), boardOrNull("board")))!!
            }
            "activity" -> toJsonValue(
                store.activity(boardOrNull("board"), (s["since"]?.doubleValue ?: 0.0).toInt(), (s["limit"]?.doubleValue ?: 20.0).toInt()),
            )!!
            "changes" -> toJsonValue(store.changes((s["since"]?.doubleValue ?: 0.0).toInt(), boardOrNull("board")))!!
            else -> throw LienzoException.invalid("unknown step '$op'")
        }
    }

    private fun resolvedJson(r: ResolvedRef): JsonValue {
        val kind = when (r) {
            ResolvedRef.Root -> "root"
            is ResolvedRef.BoardRef -> "board"
            is ResolvedRef.ItemRef -> "item"
            is ResolvedRef.ConnectionRef -> "connection"
        }
        return JsonValue.Obj(mapOf("kind" to JsonValue.Str(kind), "id" to JsonValue.of(r.id), "boardId" to JsonValue.of(r.boardId)))
    }

    private fun colorValue(s: JsonValue): Some<ItemColor?>? {
        val v = s["color"] ?: return null
        val parsed = ItemColor.parse(if (v.isNull) null else v.stringValue)
        if (!parsed.valid) throw LienzoException.invalid("bad color")
        return Some(parsed.color)
    }

    private fun itemPatch(p: JsonValue): ItemPatch {
        val color = colorValue(p)
        val h = p["h"]?.let { Some(if (it.isNull) null else it.doubleValue) }
        val linkedBoardId = str(p, "linkedBoardId")?.let { store.resolveBoard(it).id }
        val linkedItemId = p["linkedItemId"]?.let { i -> Some(i.stringValue?.let { resolveId(it) }) }
        return ItemPatch(
            text = str(p, "text"), title = str(p, "title"), url = str(p, "url"), summary = str(p, "summary"), imageURL = str(p, "imageURL"),
            siteName = str(p, "siteName"), color = color, x = p["x"]?.doubleValue, y = p["y"]?.doubleValue, w = p["w"]?.doubleValue,
            h = h, z = p["z"]?.doubleValue?.toInt(), linkedBoardId = linkedBoardId, linkedItemId = linkedItemId,
        )
    }

    private fun moveTarget(t: JsonValue): MoveTarget {
        t["to"]?.arrayValue?.takeIf { it.size == 2 }?.let { return MoveTarget.To(it[0].doubleValue ?: 0.0, it[1].doubleValue ?: 0.0) }
        t["by"]?.arrayValue?.takeIf { it.size == 2 }?.let { return MoveTarget.By(it[0].doubleValue ?: 0.0, it[1].doubleValue ?: 0.0) }
        str(t, "near")?.let { near ->
            return MoveTarget.Near(resolveId(near), PlacementDirection.from(str(t, "dir") ?: "right") ?: PlacementDirection.RIGHT)
        }
        str(t, "column")?.let { col -> return MoveTarget.IntoColumn(resolveId(col), t["index"]?.doubleValue?.toInt()) }
        if (t["out"]?.boolValue == true) return MoveTarget.OutOfColumn
        str(t, "board")?.let { b -> return MoveTarget.ToBoard(store.resolveBoard(b).id, Placement.Auto) }
        throw LienzoException.invalid("bad move target")
    }

    // MARK: Names

    /** Names new ids: step labels first (sorted), then everything else in change-log / batch order. */
    private fun assignNames(stepLabels: Map<String, String>, batchLabel: String?) {
        for ((label, id) in stepLabels.toSortedMap()) {
            labels[label] = id
            if (id !in names) names[id] = "@$label"
        }
        for (row in store.db.query("SELECT seq, entity, entity_id FROM changes WHERE seq > ? ORDER BY seq", lastSeq)) {
            lastSeq = maxOf(lastSeq, row.int("seq") ?: 0)
            val id = row.string("entity_id") ?: continue
            if (id in names) continue
            val prefix = mapOf("board" to "B", "item" to "I", "connection" to "C", "folder" to "F")[row.string("entity") ?: ""] ?: "X"
            name(id, prefix)
        }
        for (row in store.db.query("SELECT rowid AS r, id FROM batches WHERE rowid > ? ORDER BY rowid", lastBatchRow)) {
            lastBatchRow = maxOf(lastBatchRow, row.int("r") ?: 0)
            val id = row.string("id") ?: continue
            if (id in names) continue
            if (batchLabel != null && batchLabel !in labels) {
                names[id] = "@$batchLabel"
                labels[batchLabel] = id
            } else {
                name(id, "W")
            }
        }
    }

    private fun name(id: String, prefix: String) {
        val n = (counters[prefix] ?: 0) + 1
        counters[prefix] = n
        names[id] = "@$prefix$n"
        labels["$prefix$n"] = id
    }

    // MARK: Substitution / normalization

    private val labelRegex = Pattern.compile("@([A-Za-z_][A-Za-z0-9_]*)")
    private val idRegex = Pattern.compile("(?<![A-Za-z0-9])[a-km-np-z2-9]{10}(?![A-Za-z0-9])")

    private fun substitute(v: JsonValue): JsonValue = when (v) {
        is JsonValue.Str -> JsonValue.Str(replaceLabels(v.value))
        is JsonValue.Arr -> JsonValue.Arr(v.items.map(::substitute))
        is JsonValue.Obj -> JsonValue.Obj(v.fields.mapValues { substitute(it.value) })
        else -> v
    }

    private fun replaceLabels(s: String): String {
        if (!s.contains('@')) return s
        val m = labelRegex.matcher(s)
        val out = StringBuilder()
        var last = 0
        while (m.find()) {
            val id = labels[m.group(1)] ?: continue
            out.append(s, last, m.start()).append(id)
            last = m.end()
        }
        return out.append(s, last, s.length).toString()
    }

    // MARK: Link previews

    private fun fixtures(s: JsonValue): FixtureTransport = FixtureTransport(File(File(root, "http"), req(s, "http")))

    /** [fillLinkPreview] with the step's fixtures: the card, the outcome and the requests made. */
    private fun fill(s: JsonValue, itemId: String, actor: String, continuing: String?, intent: String?, mode: LinkPreviewMode): Map<String, JsonValue> {
        val transport = fixtures(s)
        val previewer = LinkPreviewer(transport = transport)
        val outcome = kotlinx.coroutines.runBlocking { store.fillLinkPreview(itemId, actor, continuing, intent, mode, previewer) }
        noteReencoded(outcome.preview)
        val assets = LinkedHashMap<String, JsonValue>()
        for ((key, id) in listOf("image" to outcome.item?.content?.imageAssetId, "icon" to outcome.item?.content?.iconAssetId)) {
            id?.let { store.asset(it) }?.let { assets[key] = assetJson(it) }
        }
        return linkedMapOf(
            "item" to (outcome.item?.toJson() ?: JsonValue.Null), "changes" to JsonValue.Number(outcome.changeCount.toDouble()),
            "skipped" to JsonValue.of(outcome.skipped), "batchId" to JsonValue.of(outcome.batch?.id),
            "batchStatus" to JsonValue.of(outcome.batch?.status?.raw),
            "source" to JsonValue.of(outcome.preview?.source?.raw), "finalURL" to JsonValue.of(outcome.preview?.finalURL),
            "assets" to JsonValue.Obj(assets), "requests" to requestsJson(transport.requests),
        )
    }

    private fun noteReencoded(p: LinkPreview?) {
        for (image in listOfNotNull(p?.image, p?.icon)) {
            if (!image.reencoded) continue
            val sha = AssetInspector.sha256(image.data)
            if (sha !in reencoded) reencoded[sha] = "@R${reencoded.size + 1}"
        }
    }

    private fun requestsJson(requests: List<HttpRequest>): JsonValue =
        JsonValue.Arr(requests.map { JsonValue.Str("GET ${it.url}" + if (it.userAgent == UserAgentKind.BROWSER) " (browser)" else "") })

    /** Preview image: mime, pixel size, source; the sha256 and byte count only for bytes kept as downloaded. */
    private fun imageJson(i: PreviewImage?): JsonValue {
        if (i == null) return JsonValue.Null
        val o = linkedMapOf(
            "mime" to JsonValue.Str(i.mime), "width" to JsonValue.Number(i.width.toDouble()), "height" to JsonValue.Number(i.height.toDouble()),
            "sourceURL" to JsonValue.Str(i.sourceURL), "originalName" to JsonValue.of(i.originalName), "reencoded" to JsonValue.Bool(i.reencoded),
        )
        if (!i.reencoded) {
            o["sha256"] = JsonValue.Str(AssetInspector.sha256(i.data))
            o["bytes"] = JsonValue.Number(i.data.size.toDouble())
        }
        return JsonValue.Obj(o)
    }

    private fun previewJson(p: LinkPreview?): JsonValue {
        if (p == null) return JsonValue.Null
        return JsonValue.Obj(
            linkedMapOf(
                "url" to JsonValue.Str(p.url), "finalURL" to JsonValue.of(p.finalURL), "kind" to JsonValue.Str(p.kind.raw),
                "source" to JsonValue.Str(p.source.raw), "title" to JsonValue.of(p.title), "summary" to JsonValue.of(p.summary),
                "siteName" to JsonValue.of(p.siteName), "imageURL" to JsonValue.of(p.imageURL),
                "declaredImageURL" to JsonValue.of(p.declaredImageURL), "contentType" to JsonValue.of(p.contentType),
                "channel" to JsonValue.of(p.channel), "videoId" to JsonValue.of(p.videoId), "image" to imageJson(p.image),
                "icon" to imageJson(p.icon),
            ),
        )
    }

    /** Asset row; re-encoded assets drop `size` (platform-specific bytes) and are named `@R…` by [normalize]. */
    private fun assetJson(a: Asset): JsonValue {
        val o = linkedMapOf(
            "id" to JsonValue.Str(a.id), "mime" to JsonValue.Str(a.mime), "originalName" to JsonValue.of(a.originalName),
            "width" to JsonValue.of(a.width), "height" to JsonValue.of(a.height),
        )
        if (a.id !in reencoded) o["size"] = JsonValue.Number(a.size.toDouble())
        return JsonValue.Obj(o)
    }

    private fun normalize(v: JsonValue): JsonValue = when (v) {
        is JsonValue.Str -> JsonValue.Str(replaceIds(v.value))
        is JsonValue.Arr -> JsonValue.Arr(v.items.map(::normalize))
        is JsonValue.Obj -> {
            val r = LinkedHashMap<String, JsonValue>()
            for ((k, value) in v.fields) if (k !in ConformanceDump.timestampKeys) r[replaceIds(k)] = normalize(value)
            // Sets serialized as arrays sorted by raw id: compare them sorted by name.
            r["boardIds"]?.arrayValue?.let { ids -> r["boardIds"] = JsonValue.Arr(ids.sortedBy { it.stringValue ?: "" }) }
            JsonValue.Obj(r)
        }
        else -> v
    }

    private fun replaceIds(s: String): String {
        if (s.length == 64) reencoded[s]?.let { return it }
        if (s.length < 10) return s
        val m = idRegex.matcher(s)
        val out = StringBuilder()
        var last = 0
        while (m.find()) {
            val name = names[m.group()] ?: continue
            out.append(s, last, m.start()).append(name)
            last = m.end()
        }
        return out.append(s, last, s.length).toString()
    }
}
