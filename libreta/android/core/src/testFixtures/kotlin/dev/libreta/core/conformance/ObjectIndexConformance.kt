package dev.libreta.core.conformance

import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.PdfObject
import dev.libreta.core.PdfObjectIndex
import dev.libreta.core.PdfObjectWriter
import dev.libreta.core.PdfSource
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import java.io.File

/**
 * Conformance of A10 (docs/SPEC.md «Core additions for Lecturas»; Swift `ObjectIndexConformance.swift`):
 * `pdf.objindex` ([PdfObjectIndex.read] through [PdfSource.file], so the random-access path of A9 is what is pinned;
 * the trailer, page dictionaries and annotations as [PdfObjectWriter] text), `pdf.objwriter` (an object parsed by the
 * index's lexer and written back), `pdf.objnumber` and `pdf.objindirect`. Null for any other function.
 */
@OptIn(LibretaInternalApi::class)
internal object ObjectIndexConformance {
    fun json(i: PdfObjectIndex): JsonValue = jsonObj(
        "trailer" to PdfObjectWriter.string(PdfObject.Dict(i.trailer)).json,
        "size" to i.size.json,
        "startxref" to i.startxref.json,
        "lastSection" to i.lastSection.raw.json,
        "verified" to i.verified.json,
        "problems" to JsonValue.Arr(i.problems.map { it.json }),
        "hasEncryption" to i.hasEncryption.json,
        "pages" to JsonValue.Arr(
            i.pages.map { p ->
                jsonObj(
                    "number" to p.number.json, "generation" to p.generation.json,
                    "dictionary" to PdfObjectWriter.string(PdfObject.Dict(p.dictionary)).json,
                    "annots" to PdfObjectWriter.string(PdfObject.Arr(p.annots)).json,
                    "mediaBox" to JsonValue.Arr(p.mediaBox.map { it.json }), "cropBox" to JsonValue.Arr(p.cropBox.map { it.json }),
                    "rotate" to p.rotate.json,
                )
            },
        ),
    )

    private fun parse(text: String): PdfObject = PdfObjectIndex.parseObject(text.toByteArray(Charsets.UTF_8))

    fun run(fn: String, input: JsonValue, root: File): JsonValue? = when (fn) {
        "pdf.objindex" -> PdfSource.file(File(root, input["file"]?.stringValue ?: "")).use { json(PdfObjectIndex.read(it)) }
        "pdf.objwriter" -> PdfObjectWriter.string(parse(input["pdf"]?.stringValue ?: "")).json
        "pdf.objnumber" -> PdfObjectWriter.number(input["n"]?.doubleValue ?: 0.0).json
        "pdf.objindirect" -> {
            val data = PdfObjectWriter.indirectObject(
                input["number"]?.longValue ?: 0, input["generation"]?.longValue ?: 0, parse(input["pdf"]?.stringValue ?: ""),
                input["stream"]?.stringValue?.toByteArray(Charsets.UTF_8),
            )
            String(data, Charsets.UTF_8).json
        }
        else -> null
    }
}
