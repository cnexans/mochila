package dev.libreta.core.conformance

import dev.libreta.core.AffineTransform
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.ElementKind
import dev.libreta.core.Eraser
import dev.libreta.core.EraserMode
import dev.libreta.core.GrainTexture
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkMath
import dev.libreta.core.InkOutline
import dev.libreta.core.InkSmoothing
import dev.libreta.core.InkStabilizer
import dev.libreta.core.InkTool
import dev.libreta.core.JsonValue
import dev.libreta.core.Lasso
import dev.libreta.core.LassoFilter
import dev.libreta.core.LibretaException
import dev.libreta.core.PathCommand
import dev.libreta.core.Point
import dev.libreta.core.RGBAColor
import dev.libreta.core.Rect
import dev.libreta.core.ShapeFitter
import dev.libreta.core.ShapeKind
import dev.libreta.core.ShapeThresholds
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeShape
import dev.libreta.core.StrokeStyle
import dev.libreta.core.VectorPath
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import java.io.File
import kotlin.math.abs
import kotlin.math.floor

/**
 * Conformance of the Ink part (Swift `InkConformance`): `ink.*`, `eraser.*`, `lasso.*`, `shape.*`. Outputs are
 * rounded (geometry 0.01, pressure/opacity/alpha 0.0001) and compared with [Conformance.INK_TOLERANCE].
 */
object InkConformance {
    fun run(fn: String, input: JsonValue, root: File): JsonValue? = when (fn) {
        "ink.outline" -> {
            val style = StrokeStyle.fromJson(input["style"])
            val outline = InkGeometry.outline(StoragePure.points(input["points"]), style, seed(input["seed"]))
            val probes = input["probes"]?.arrayValue
            if (probes == null) {
                outlineJson(outline)
            } else {
                // Grain alpha (pencil: with the local pressure) at page points.
                val o = LinkedHashMap((outlineJson(outline) as JsonValue.Obj).fields)
                val texture = outline.paint.grain ?: GrainTexture(0, 1.0, 0.0)
                o["alpha"] = JsonValue.Arr(probes.map { val p = point(it); round4(InkGeometry.grainAlpha(p.x, p.y, texture)).json })
                JsonValue.Obj(o)
            }
        }
        "ink.budget" -> {
            // The render budget (review round 4): the whole stroke's cost and the step it is drawn with.
            val style = StrokeStyle.fromJson(input["style"])
            val pts = StoragePure.points(input["points"])
            val tapered = InkGeometry.taperedPressures(pts, style)
            val whole = InkGeometry.outline(pts, style)
            val (_, builder, step) = InkGeometry.budgetedOutline(tapered, style)
            val full = InkGeometry.fullOutlineForTests(tapered, style)
            jsonObj(
                "step" to step.json, "wholeCommands" to full.commands.size.json, "commands" to builder.commands.size.json,
                "cost" to kotlin.math.floor(InkGeometry.outlineCost(full.commands, full.bounds.rect) + 0.5).json,
                "budgetedCost" to kotlin.math.floor(InkGeometry.outlineCost(builder.commands, builder.bounds.rect) + 0.5).json,
                "outlineCommands" to whole.paths.sumOf { it.commands.size }.json,
            )
        }
        "ink.profile" -> {
            val tool = tool(input)
            val p = InkGeometry.profile(tool)
            jsonObj(
                "thinning" to p.thinning.json, "smoothing" to p.smoothing.json, "streamline" to p.streamline.json,
                "taperStart" to p.taperStart.json, "taperEnd" to p.taperEnd.json, "roundCaps" to p.roundCaps.json,
                "minWidthFactor" to p.minWidthFactor.json, "maxWidthFactor" to p.maxWidthFactor.json,
                "widthPresets" to JsonValue.Arr(InkGeometry.widthPresets(tool).map { it.json }),
                "smoothingPasses" to InkSmoothing.passes(tool).json,
            )
        }
        "ink.storedColor" -> {
            val c = RGBAColor.parse(StoragePure.str(input, "color")) ?: throw LibretaException.invalid("color")
            InkGeometry.storedColor(c, tool(input)).json
        }
        "ink.smooth" -> pointsJson(InkSmoothing.smooth(StoragePure.points(input["points"]), tool(input)))
        "ink.straightLine" -> pointsJson(InkSmoothing.straightLine(StoragePure.points(input["points"])))
        "ink.stabilize" -> {
            val st = InkStabilizer(tool(input), input["strength"]?.doubleValue ?: 0.5)
            val changed = ArrayList<JsonValue>()
            val live = ArrayList<JsonValue>()
            for (p in StoragePure.points(input["points"])) {
                changed.add(st.add(p).json)
                live.add(st.points.size.json)
            }
            val wet = st.points.toList()
            val final = st.finish()
            jsonObj(
                "changed" to JsonValue.Arr(changed), "counts" to JsonValue.Arr(live), "wet" to pointsJson(wet),
                "final" to pointsJson(final),
            )
        }
        "ink.grain" -> {
            val t = input["texture"] ?: JsonValue.Null
            val texture = GrainTexture(seed(t["seed"]), t["scale"]?.doubleValue ?: 1.0, t["strength"]?.doubleValue ?: 0.0)
            JsonValue.Arr(
                (input["samples"]?.arrayValue ?: emptyList()).map { s ->
                    val a = s.arrayValue
                    val x = a?.getOrNull(0)?.doubleValue
                    val y = a?.getOrNull(1)?.doubleValue
                    if (a == null || a.size != 2 || x == null || y == null) throw LibretaException.invalid("conformance: bad sample")
                    round4(InkGeometry.grainAlpha(x, y, texture)).json
                },
            )
        }
        "ink.hitTest" -> {
            val e = element(input["element"])
            val tol = input["tolerance"]?.doubleValue ?: 0.0
            JsonValue.Arr((input["points"]?.arrayValue ?: emptyList()).map { InkGeometry.hitTest(e, point(it), tol).json })
        }
        "ink.seed" -> hex(InkGeometry.seed(StoragePure.str(input, "id"))).json
        "ink.grainSeed" -> hex(InkGeometry.grainSeed(element(input["element"]))).json
        "eraser.erase" -> {
            val mode = EraserMode.of(StoragePure.str(input, "mode")) ?: throw LibretaException.invalid("conformance: mode")
            val r = Eraser.erase(pointList(input["path"]), input["radius"]?.doubleValue ?: 0.0, mode, elements(input["elements"]))
            jsonObj(
                "removedIds" to JsonValue.Arr(r.removedIds.map { it.json }),
                "splits" to JsonValue.Arr(
                    r.splits.map { s ->
                        jsonObj(
                            "id" to s.id.json,
                            "pieces" to JsonValue.Arr(s.pieces.map { pointsJson(it.strokePoints() ?: emptyList()) }),
                        )
                    },
                ),
                "pieceCount" to r.pieces.size.json,
                "pieceGrains" to JsonValue.Arr(
                    r.pieces.map { p -> ((p as? ElementContent.Stroke)?.style?.grain)?.let { hex(it).json } ?: JsonValue.Null },
                ),
            )
        }
        "eraser.split" -> JsonValue.Arr(
            Eraser.split(
                StoragePure.points(input["points"]), StrokeStyle.fromJson(input["style"]), pointList(input["path"]),
                input["radius"]?.doubleValue ?: 0.0,
            ).map(::pointsJson),
        )
        "eraser.pieceAlpha" -> {
            val style = StrokeStyle.fromJson(input["style"])
            val pts = StoragePure.points(input["points"])
            val pieces = Eraser.split(pts, style, pointList(input["path"]), input["radius"]?.doubleValue ?: 0.0)
            fun alpha(o: InkOutline, p: Point): Double =
                o.paint.opacity * (o.paint.grain?.let { InkGeometry.grainAlpha(p.x, p.y, it) } ?: 1.0)
            val whole = InkGeometry.outline(pts, style, 0L)
            val outlines = pieces.map { InkGeometry.outline(it, style, 0L) }
            JsonValue.Arr(
                (input["probes"]?.arrayValue ?: emptyList()).map { v ->
                    val p = point(v)
                    var best = -1
                    var bestD = Double.POSITIVE_INFINITY
                    for ((i, piece) in pieces.withIndex()) {
                        for (q in piece) {
                            val d = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)
                            if (d < bestD) { bestD = d; best = i }
                        }
                    }
                    jsonObj(
                        "whole" to round4(alpha(whole, p)).json, "piece" to best.json,
                        "pieceAlpha" to if (best >= 0) round4(alpha(outlines[best], p)).json else JsonValue.Null,
                    )
                },
            )
        }
        "lasso.select" -> {
            val filter = input["filter"]?.arrayValue?.let { a -> LassoFilter.of(a.mapNotNull { it.stringValue }) } ?: LassoFilter.ALL
            JsonValue.Arr(Lasso.select(pointList(input["polygon"]), elements(input["elements"]), filter).map { it.json })
        }
        "lasso.tap" -> JsonValue.str(
            Lasso.tapTarget(
                point(input["point"] ?: JsonValue.Null), elements(input["elements"]), input["tolerance"]?.doubleValue ?: 0.0,
                input["includeStrokes"]?.boolValue ?: false,
            ),
        )
        "lasso.selectionBounds" -> Lasso.selectionBounds(elements(input["elements"]))?.let(::rectJson) ?: JsonValue.Null
        "lasso.transform" -> {
            val g = input["gesture"]
            val t = if (g != null) {
                Lasso.gestureTransform(
                    point(g["pivot"] ?: JsonValue.Null), g["sx"]?.doubleValue ?: 1.0, g["sy"]?.doubleValue ?: 1.0,
                    g["degrees"]?.doubleValue ?: 0.0, g["dx"]?.doubleValue ?: 0.0, g["dy"]?.doubleValue ?: 0.0,
                )
            } else {
                transform(input["transform"])
            }
            JsonValue.Arr(
                Lasso.transform(elements(input["elements"]), t, input["scaleWidths"]?.boolValue ?: true).map(::elementJson),
            )
        }
        "lasso.recolor" -> JsonValue.Arr(
            Lasso.recolor(elements(input["elements"]), StoragePure.str(input, "color")).map(::elementJson),
        )
        "lasso.rewidth" -> JsonValue.Arr(
            Lasso.rewidth(elements(input["elements"]), input["width"]?.doubleValue ?: 1.0).map(::elementJson),
        )
        "lasso.duplicate" -> JsonValue.Arr(
            Lasso.duplicate(elements(input["elements"]), input["dx"]?.doubleValue ?: 0.0, input["dy"]?.doubleValue ?: 0.0)
                .map(::contentJson),
        )
        "lasso.pasteboard" -> {
            val text = input["text"]?.stringValue
            if (text != null) {
                JsonValue.Arr(Lasso.contentsFromPasteboard(text.toByteArray(Charsets.UTF_8)).map(::contentJson))
            } else {
                val data = Lasso.pasteboardData(elements(input["elements"]))
                val back = Lasso.contentsFromPasteboard(data)
                jsonObj("text" to String(data, Charsets.UTF_8).json, "roundTrip" to JsonValue.Arr(back.map(::contentJson)))
            }
        }
        "shape.fit" -> {
            var th = ShapeThresholds.default
            input["thresholds"]?.let { t ->
                th = ShapeThresholds(
                    holdMs = t["holdMs"]?.doubleValue ?: th.holdMs,
                    maxRelativeError = t["maxRelativeError"]?.doubleValue ?: th.maxRelativeError,
                    closeGap = t["closeGap"]?.doubleValue ?: th.closeGap,
                    holdRadius = t["holdRadius"]?.doubleValue ?: th.holdRadius,
                    minSize = t["minSize"]?.doubleValue ?: th.minSize,
                )
            }
            val fit = ShapeFitter.fit(StoragePure.points(input["points"]), th)
            if (fit == null) {
                JsonValue.Null
            } else {
                jsonObj("kind" to fit.kind.raw.json, "params" to rounded(fit.params), "points" to pointsJson(fit.points))
            }
        }
        "shape.points" -> {
            val kind = ShapeKind.of(StoragePure.str(input, "kind")) ?: throw LibretaException.invalid("kind")
            pointsJson(ShapeFitter.points(kind, input["params"] ?: JsonValue.Null))
        }
        "shape.hold" -> ShapeFitter.holdDetected(StoragePure.points(input["points"]), input["now"]?.doubleValue ?: 0.0).json
        "shape.transform" -> {
            val shape = StrokeShape(StoragePure.str(input, "kind"), input["params"] ?: JsonValue.Null)
            val out = ShapeFitter.transformed(shape, transform(input["transform"]))
            if (out == null) JsonValue.Null else jsonObj("kind" to out.kind.json, "params" to rounded(out.params))
        }
        else -> null
    }

    // MARK: Input helpers

    fun tool(input: JsonValue): InkTool =
        InkTool.of(StoragePure.str(input, "tool")) ?: throw LibretaException.invalid("conformance: tool")

    /** Seeds are written as 16 hex digits; numbers are accepted for small ones. */
    fun seed(v: JsonValue?): Long {
        v?.stringValue?.let { s ->
            return try {
                java.lang.Long.parseUnsignedLong(s, 16)
            } catch (e: NumberFormatException) {
                throw LibretaException.invalid("conformance: seed")
            }
        }
        return (v?.intValue ?: 0).toLong()
    }

    fun hex(v: Long): String = java.lang.Long.toHexString(v).padStart(16, '0')

    fun point(v: JsonValue): Point {
        val a = v.arrayValue
        val x = a?.getOrNull(0)?.doubleValue
        val y = a?.getOrNull(1)?.doubleValue
        if (x == null || y == null) throw LibretaException.invalid("conformance: bad point")
        return Point(x, y)
    }

    fun pointList(v: JsonValue?): List<Point> = (v?.arrayValue ?: emptyList()).map(::point)

    fun transform(v: JsonValue?): AffineTransform {
        if (v == null) throw LibretaException.invalid("conformance: transform")
        fun n(k: String, d: Double) = v[k]?.doubleValue ?: d
        return AffineTransform(n("a", 1.0), n("b", 0.0), n("c", 0.0), n("d", 1.0), n("tx", 0.0), n("ty", 0.0))
    }

    /** An element `{id, kind, data, points?}` (strokes from points, encoded to LBS1), on page `pg`. */
    fun element(v: JsonValue?): Element {
        val id = v?.get("id")?.stringValue
        val kind = v?.get("kind")?.stringValue?.let { ElementKind.of(it) }
        if (v == null || id == null || kind == null) throw LibretaException.invalid("conformance: element")
        val blob = if (kind == ElementKind.STROKE) StrokeBlob.encode(StoragePure.points(v["points"])) else null
        val content = ElementContent.of(kind, v["data"], blob)
        return Element(id, "pg", "a0", content, content.bounds(), 0, 0)
    }

    fun elements(v: JsonValue?): List<Element> = (v?.arrayValue ?: emptyList()).map { element(it) }

    // MARK: Output helpers (rounded)

    fun round4(v: Double): Double {
        if (!v.isFinite()) return v
        val r = floor(abs(v) * 10000 + 0.5) / 10000
        return if (v < 0) -r else r
    }

    private fun r2(v: Double): JsonValue = InkMath.round2(v).json

    fun rectJson(r: Rect): JsonValue = jsonObj("x" to r2(r.x), "y" to r2(r.y), "w" to r2(r.w), "h" to r2(r.h))

    fun pointsJson(pts: List<StrokePoint>): JsonValue = JsonValue.Arr(
        pts.map { p ->
            JsonValue.Arr(
                listOf(r2(p.x), r2(p.y), p.pressure?.let { round4(it).json } ?: JsonValue.Null, r2(p.tilt), r2(p.azimuth), r2(p.time)),
            )
        },
    )

    /** Every number of a JSON value rounded to 0.01. */
    fun rounded(v: JsonValue): JsonValue = when (v) {
        is JsonValue.Num -> r2(v.value)
        is JsonValue.Arr -> JsonValue.Arr(v.items.map(::rounded))
        is JsonValue.Obj -> JsonValue.Obj(v.fields.mapValues { rounded(it.value) })
        else -> v
    }

    fun outlineJson(o: InkOutline): JsonValue {
        val paint = linkedMapOf(
            "color" to o.paint.color.hex.json, "opacity" to round4(o.paint.opacity).json, "blend" to o.paint.blend.raw.json,
        )
        o.paint.grain?.let { g ->
            val grain = linkedMapOf("seed" to hex(g.seed).json, "scale" to round4(g.scale).json, "strength" to round4(g.strength).json)
            g.pressure?.let { grain["pressureSamples"] = it.xs.size.json }
            paint["grain"] = JsonValue.Obj(grain)
        }
        return jsonObj(
            "layer" to o.layer.raw.json, "paint" to JsonValue.Obj(paint), "bounds" to rectJson(o.bounds),
            "paths" to JsonValue.Arr(o.paths.map(::pathJson)),
        )
    }

    fun pathJson(p: VectorPath): JsonValue = jsonObj(
        "fill" to p.fillRule.raw.json,
        "cmds" to JsonValue.Arr(
            p.commands.map { c ->
                when (c) {
                    is PathCommand.Move -> JsonValue.Arr(listOf("M".json, r2(c.p.x), r2(c.p.y)))
                    is PathCommand.Line -> JsonValue.Arr(listOf("L".json, r2(c.p.x), r2(c.p.y)))
                    is PathCommand.Quad -> JsonValue.Arr(listOf("Q".json, r2(c.control.x), r2(c.control.y), r2(c.to.x), r2(c.to.y)))
                    is PathCommand.Cubic -> JsonValue.Arr(
                        listOf(
                            "C".json, r2(c.control1.x), r2(c.control1.y), r2(c.control2.x), r2(c.control2.y), r2(c.to.x), r2(c.to.y),
                        ),
                    )
                    PathCommand.Close -> JsonValue.Arr(listOf("Z".json))
                }
            },
        ),
    )

    fun contentJson(c: ElementContent): JsonValue {
        val o = linkedMapOf("kind" to c.kind.raw.json, "data" to rounded(c.dataJson))
        c.strokePoints()?.let { o["points"] = pointsJson(it) }
        o["bounds"] = rectJson(c.bounds())
        return JsonValue.Obj(o)
    }

    fun elementJson(e: Element): JsonValue {
        val o = LinkedHashMap((contentJson(e.content) as JsonValue.Obj).fields)
        o["id"] = e.id.json
        o["bounds"] = rectJson(e.bounds)
        return JsonValue.Obj(o)
    }
}
