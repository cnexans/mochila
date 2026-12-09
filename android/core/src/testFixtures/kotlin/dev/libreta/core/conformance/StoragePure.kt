package dev.libreta.core.conformance

import dev.libreta.core.Base64Text
import dev.libreta.core.CanonicalJson
import dev.libreta.core.CoverSpec
import dev.libreta.core.ElementContent
import dev.libreta.core.ElementKind
import dev.libreta.core.IdGenerator
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import dev.libreta.core.MarkdownPlain
import dev.libreta.core.Page
import dev.libreta.core.PageBackground
import dev.libreta.core.PaperChange
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperOrientation
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import dev.libreta.core.RGBAColor
import dev.libreta.core.SearchQuery
import dev.libreta.core.SortKey
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.Titles
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import java.io.File
import java.util.Base64

/** Pure functions of the storage half of the core (conformance/README.md "Pure functions"; Swift `StoragePure`). */
object StoragePure {
    fun run(fn: String, input: JsonValue, root: File): JsonValue? = when (fn) {
        "json.canonical" -> CanonicalJson.string(JsonValue.parse(str(input, "text"))).json
        "json.number" -> {
            val n = JsonValue.parse(str(input, "text")).doubleValue ?: throw LibretaException.invalid("not a number")
            CanonicalJson.number(n).json
        }
        "sortkey.between" -> SortKey.between(input["a"]?.stringValue, input["b"]?.stringValue).json
        "sortkey.betweenN" -> JsonValue.Arr(
            SortKey.between(input["a"]?.stringValue, input["b"]?.stringValue, input["n"]?.intValue ?: 0).map { it.json },
        )
        "sortkey.valid" -> SortKey.isValid(str(input, "key")).json
        "id.isValid" -> IdGenerator.isId(str(input, "id")).json
        "stroke.encode" -> {
            val blob = StrokeBlob.encode(points(input["points"]))
            jsonObj("base64" to Base64.getEncoder().encodeToString(blob).json, "size" to blob.size.json)
        }
        "stroke.decode" -> {
            val d = base64(str(input, "base64"))
            val decoded = StrokeBlob.decode(d)
            jsonObj("pressureAbsent" to decoded.pressureAbsent.json, "points" to JsonValue.Arr(decoded.points.map(::pointJson)))
        }
        "stroke.quantize" -> JsonValue.Arr(StrokeBlob.quantized(points(input["points"])).map(::pointJson))
        "stroke.bounds" -> ElementContent.stroke(StrokeStyle.fromJson(input["style"]), points(input["points"])).bounds().json
        "element.validate" -> {
            val kind = ElementKind.of(str(input, "kind")) ?: throw LibretaException.invalid("kind")
            val blob = input["stroke"]?.stringValue?.let { base64(it) }
            val c = ElementContent.of(kind, input["data"], blob)
            jsonObj("data" to c.dataJson, "bounds" to c.bounds().json)
        }
        "markdown.plain" -> MarkdownPlain.plainText(str(input, "text")).json
        "title.sanitize" -> JsonValue.str(Titles.sanitize(str(input, "text")))
        "title.collationKey" -> Titles.collationKey(str(input, "text")).json
        "title.sortByName" -> {
            val items = (input["titles"]?.arrayValue ?: emptyList()).mapIndexed { i, t ->
                Titles.NameKey(t.stringValue ?: "", 0, "id%02d".format(i))
            }
            JsonValue.Arr(items.sortedWith(Titles.nameOrder).map { it.title.json })
        }
        "paper.normalize" -> PaperSpec.fromJson(input).json
        "paper.change" -> {
            val page = Page(
                id = "p", notebookId = "n", sortKey = "a0", paper = PaperSpec.fromJson(input["paper"]),
                background = PageBackground.fromJson(input["background"]), createdAt = 0, updatedAt = 0,
            )
            paperChange(input["change"]).appliedTo(page).json
        }
        "cover.normalize" -> CoverSpec.fromJson(input).json
        "background.normalize" -> PageBackground.fromJson(input).json
        "color.parse" -> RGBAColor.parse(str(input, "hex"))?.hex?.json ?: JsonValue.Null
        "search.ftsQuery" -> JsonValue.str(SearchQuery.ftsQuery(str(input, "text")))
        "base64.isCanonical" -> Base64Text.isCanonical(str(input, "text")).json
        else -> null
    }

    fun paperChange(c: JsonValue?): PaperChange = PaperChange(
        template = c?.get("template")?.stringValue?.let { PaperTemplate.of(it) },
        color = c?.get("color")?.stringValue?.let { PaperColor.of(it) },
        size = c?.get("size")?.stringValue?.let { PaperSize.of(it) },
        orientation = c?.get("orientation")?.stringValue?.let { PaperOrientation.of(it) },
        margin = c?.get("margin")?.boolValue,
    )

    private fun base64(s: String): ByteArray = try {
        Base64.getDecoder().decode(s)
    } catch (e: IllegalArgumentException) {
        throw LibretaException.invalid("base64")
    }

    fun str(v: JsonValue, key: String): String = v[key]?.stringValue ?: throw LibretaException.invalid("conformance: missing $key")

    /** Points as `[x, y, pressure|null, tilt, azimuth, time]` arrays or objects. */
    fun points(v: JsonValue?): List<StrokePoint> = (v?.arrayValue ?: emptyList()).map { p ->
        val a = p.arrayValue
        if (a != null) {
            fun d(i: Int): Double? = if (i < a.size) a[i].doubleValue else null
            val x = d(0) ?: throw LibretaException.invalid("conformance: bad point")
            val y = d(1) ?: throw LibretaException.invalid("conformance: bad point")
            StrokePoint(x, y, d(2), d(3) ?: 0.0, d(4) ?: 0.0, d(5) ?: 0.0)
        } else {
            val x = p["x"]?.doubleValue ?: throw LibretaException.invalid("conformance: bad point")
            val y = p["y"]?.doubleValue ?: throw LibretaException.invalid("conformance: bad point")
            StrokePoint(
                x, y, p["pressure"]?.doubleValue, p["tilt"]?.doubleValue ?: 0.0, p["azimuth"]?.doubleValue ?: 0.0,
                p["time"]?.doubleValue ?: 0.0,
            )
        }
    }

    fun pointJson(p: StrokePoint): JsonValue = JsonValue.Arr(
        listOf(p.x.json, p.y.json, JsonValue.num(p.pressure), p.tilt.json, p.azimuth.json, p.time.json),
    )
}
