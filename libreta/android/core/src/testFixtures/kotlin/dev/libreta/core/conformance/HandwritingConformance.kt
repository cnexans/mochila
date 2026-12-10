package dev.libreta.core.conformance

import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.HandwritingLayout
import dev.libreta.core.InkMath
import dev.libreta.core.InkTool
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import dev.libreta.core.PaperSpec
import dev.libreta.core.Point
import dev.libreta.core.Rect
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.TextMode
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import java.io.File

/**
 * Conformance hook of «Escritura a texto» ([HandwritingLayout]): pure functions named `handwriting.*`, fixtures in
 * `conformance/handwriting/`. The mirror of Tests/LibretaCoreTests/Conformance/HandwritingConformance.swift (input
 * conventions documented there and in conformance/README.md); compared with the ink tolerance.
 */
object HandwritingConformance {
    fun run(fn: String, input: JsonValue, root: File): JsonValue? = when (fn) {
        "handwriting.lines" -> JsonValue.Arr(HandwritingLayout.lines(strokes(input, root)).map(::lineJson))
        "handwriting.metrics" -> {
            val (b, xh) = HandwritingLayout.metrics(StoragePure.points(input["points"]))
            jsonObj("baseline" to r2(b), "xHeight" to r2(xh))
        }
        "handwriting.placement" -> {
            val lines = HandwritingLayout.lines(strokes(input, root))
            val paper = PaperSpec.fromJson(input["paper"])
            val b = input["inkBounds"]
            if (b != null) placementJson(HandwritingLayout.placement(lines, paper, rect(b)))
            else HandwritingLayout.placement(lines, paper)?.let(::placementJson) ?: JsonValue.Null
        }
        "handwriting.fontSize" -> JsonValue.Arr(
            (input["xHeights"]?.arrayValue ?: emptyList()).map { HandwritingLayout.fontSize(it.doubleValue ?: 0.0).json },
        )
        "handwriting.snappedBaseline" -> {
            val paper = PaperSpec.fromJson(input["paper"])
            JsonValue.Arr((input["baselines"]?.arrayValue ?: emptyList()).map { r2(HandwritingLayout.snappedBaseline(it.doubleValue ?: 0.0, paper)) })
        }
        "handwriting.convertedText" -> InkConformance.rounded(
            HandwritingLayout.convertedText(StoragePure.str(input, "text"), placement(input["placement"]), PaperSpec.fromJson(input["paper"])).json,
        )
        "handwriting.textFrame" -> InkConformance.rectJson(
            HandwritingLayout.textFrame(
                placement(input["placement"]), rect(input["inkBounds"]), PaperSpec.fromJson(input["paper"]),
                input["textWidth"]?.doubleValue ?: 0.0, input["firstBaselineOffset"]?.doubleValue ?: 0.0,
                input["keepInk"]?.boolValue ?: false,
            ),
        )
        "handwriting.startsNewRegion" -> {
            val pending = rect(input["pending"])
            val baseline = input["baseline"]?.doubleValue ?: 0.0
            val xHeight = input["xHeight"]?.doubleValue ?: 0.0
            JsonValue.Arr(
                (input["points"]?.arrayValue ?: emptyList()).map {
                    HandwritingLayout.startsNewRegion(pending, baseline, xHeight, InkConformance.point(it)).json
                },
            )
        }
        "handwriting.writePhrase" -> {
            val els = strokes(input, root)
            val out = ArrayList<JsonValue>()
            for (k in 1 until els.size) {
                val pending = els.subList(0, k)
                val last = HandwritingLayout.lines(pending).maxByOrNull { it.baseline }
                val start = HandwritingLayout.inkPoints(els[k])?.firstOrNull()
                if (last == null || start == null) { out.add(JsonValue.Null); continue }
                val b = pending.drop(1).fold(pending[0].bounds) { acc, e -> acc.union(e.bounds) }
                out.add(HandwritingLayout.startsNewRegion(b, last.baseline, last.xHeight, Point(start.x, start.y)).json)
            }
            JsonValue.Arr(out)
        }
        "handwriting.gesture" ->
            if (input["points"] != null) gestureJson(HandwritingLayout.gesture(StoragePure.points(input["points"])))
            else JsonValue.Arr(strokes(input, root).map { gestureJson(HandwritingLayout.gesture(HandwritingLayout.inkPoints(it) ?: emptyList())) })
        "handwriting.reversalSpans" -> JsonValue.Arr(
            HandwritingLayout.reversalSpans(
                (input["values"]?.arrayValue ?: emptyList()).map { it.doubleValue ?: 0.0 }, input["hysteresis"]?.doubleValue ?: 0.0,
            ).map(::r2),
        )
        "handwriting.scratchingOut" -> {
            val text = StoragePure.str(input, "text")
            HandwritingLayout.scratchingOut(rect(input["scratch"]), text, boxes(input, text))?.json ?: JsonValue.Null
        }
        "handwriting.splittingOrJoining" -> {
            val text = StoragePure.str(input, "text")
            HandwritingLayout.splittingOrJoining(
                input["x"]?.doubleValue ?: 0.0, input["minY"]?.doubleValue ?: 0.0, input["maxY"]?.doubleValue ?: 0.0, text, boxes(input, text),
            )?.json ?: JsonValue.Null
        }
        "handwriting.insertionIndex" -> {
            val text = input["text"]?.stringValue ?: ""
            val bs = boxes(input, text)
            JsonValue.Arr(
                (input["points"]?.arrayValue ?: emptyList()).map {
                    HandwritingLayout.insertionIndex(InkConformance.point(it), bs)?.json ?: JsonValue.Null
                },
            )
        }
        "handwriting.inserting" -> {
            val mode = when (input["mode"]?.stringValue ?: "plain") {
                "plain" -> TextMode.PLAIN
                "markdown" -> TextMode.MARKDOWN
                else -> throw LibretaException.invalid("conformance: mode")
            }
            HandwritingLayout.inserting(StoragePure.str(input, "text"), StoragePure.str(input, "source"), mode, input["index"]?.intValue).json
        }
        "handwriting.escapingMarkdown" -> HandwritingLayout.escapingMarkdown(StoragePure.str(input, "text")).json
        "handwriting.characterAccuracy" -> InkConformance.rounded(
            HandwritingLayout.characterAccuracy(StoragePure.str(input, "recognized"), StoragePure.str(input, "expected")).json,
        )
        else -> null
    }

    // MARK: Inputs

    private val phraseCache = HashMap<String, List<List<List<StrokePoint>>>>()

    fun phrases(root: File): List<List<List<StrokePoint>>> = phraseCache.getOrPut(root.absolutePath) {
        val json = JsonValue.parse(File(root, "handwriting/files/hershey.json").readBytes())
        (json["phrases"]?.arrayValue ?: emptyList()).map { p ->
            (p["strokes"]?.arrayValue ?: emptyList()).map { StoragePure.points(it["points"]) }
        }
    }

    fun strokes(input: JsonValue, root: File): List<Element> {
        val out = ArrayList<Element>()
        input["phrases"]?.arrayValue?.let { specs ->
            val all = phrases(root)
            for (spec in specs) {
                val i = spec["phrase"]?.intValue
                if (i == null || i !in all.indices) throw LibretaException.invalid("conformance: phrase")
                val dx = spec["dx"]?.doubleValue ?: 0.0
                val dy = spec["dy"]?.doubleValue ?: 0.0
                val prefix = spec["prefix"]?.stringValue ?: "p${i}s"
                val tool = InkTool.values().firstOrNull { it.raw == (spec["tool"]?.stringValue ?: "ballpoint") } ?: InkTool.BALLPOINT
                for ((k, pts) in all[i].withIndex()) {
                    val moved = pts.map { it.copy(x = it.x + dx, y = it.y + dy) }
                    val content = ElementContent.stroke(StrokeStyle.of(tool, "#1C1C1EFF", 1.4), moved)
                    val id = prefix + (if (k < 10) "0$k" else "$k")
                    out.add(Element(id, "pg", "a0", content, content.bounds(), 0, 0))
                }
            }
        }
        out.addAll(InkConformance.elements(input["elements"]))
        return out
    }

    fun rect(v: JsonValue?): Rect {
        val x = v?.get("x")?.doubleValue
        val y = v?.get("y")?.doubleValue
        val w = v?.get("w")?.doubleValue
        val h = v?.get("h")?.doubleValue
        if (x == null || y == null || w == null || h == null) throw LibretaException.invalid("conformance: rect")
        return Rect(x, y, w, h)
    }

    fun placement(v: JsonValue?): HandwritingLayout.Placement {
        val x = v?.get("x")?.doubleValue
        val b = v?.get("baseline")?.doubleValue
        val s = v?.get("size")?.doubleValue
        if (x == null || b == null || s == null) throw LibretaException.invalid("conformance: placement")
        return HandwritingLayout.Placement(x, b, s)
    }

    fun boxes(input: JsonValue, text: String): List<HandwritingLayout.CharBox> {
        val g = input["grid"]
        if (g != null) {
            val advance = g["advance"]?.doubleValue ?: 6.0
            val height = g["height"]?.doubleValue ?: 12.0
            val x0 = g["x"]?.doubleValue ?: 0.0
            val y0 = g["y"]?.doubleValue ?: 0.0
            val out = ArrayList<HandwritingLayout.CharBox>()
            var row = 0
            var col = 0
            for ((i, u) in text.withIndex()) {
                if (u == '\n') { row++; col = 0; continue }
                out.add(HandwritingLayout.CharBox(i, i + 1, Rect(x0 + col * advance, y0 + row * height, advance, height), u == ' '))
                col++
            }
            return out
        }
        return (input["boxes"]?.arrayValue ?: emptyList()).map { b ->
            val a = b.arrayValue
            if (a == null || a.size != 7) throw LibretaException.invalid("conformance: box")
            val s = a[0].intValue
            val e = a[1].intValue
            val x = a[2].doubleValue
            val y = a[3].doubleValue
            val w = a[4].doubleValue
            val h = a[5].doubleValue
            val sp = a[6].boolValue
            if (s == null || e == null || x == null || y == null || w == null || h == null || sp == null) {
                throw LibretaException.invalid("conformance: box")
            }
            HandwritingLayout.CharBox(s, e, Rect(x, y, w, h), sp)
        }
    }

    // MARK: Outputs

    private fun r2(v: Double): JsonValue = InkMath.round2(v).json

    fun lineJson(l: HandwritingLayout.Line): JsonValue = jsonObj(
        "strokeIds" to JsonValue.Arr(l.strokeIds.map { it.json }),
        "words" to JsonValue.Arr(l.words.map { w -> JsonValue.Arr(w.map { it.json }) }),
        "bounds" to InkConformance.rectJson(l.bounds), "baseline" to r2(l.baseline), "xHeight" to r2(l.xHeight),
    )

    fun placementJson(p: HandwritingLayout.Placement): JsonValue = jsonObj("x" to r2(p.x), "baseline" to r2(p.baseline), "size" to r2(p.size))

    fun gestureJson(g: HandwritingLayout.Gesture?): JsonValue = when (g) {
        null -> JsonValue.Null
        is HandwritingLayout.Gesture.ScratchOut -> jsonObj("kind" to "scratchOut".json, "rect" to InkConformance.rectJson(g.rect))
        is HandwritingLayout.Gesture.VerticalBar -> jsonObj("kind" to "verticalBar".json, "x" to r2(g.x), "minY" to r2(g.minY), "maxY" to r2(g.maxY))
    }
}
