package dev.libreta.core

import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest

// Streaming `.libreta` reading and writing (LibretaCore `ArchiveStream.swift`; the rules are its header comment):
// reading parses the JSON strictly from a stream and base64-decodes the `data` of each object of the root `assets`
// array straight into a temporary file while hashing it, and spools each object of the root `elements` array to a
// temporary file as one line of canonical JSON ([ArchiveElementSpool]), read back one element at a time; writing
// produces exactly the canonical bytes piece by piece, encoding each asset from its file in chunks. Neither direction
// holds the file, its base64 text, every decoded asset or every element in memory.

/** Failure of the streamed JSON grammar (the importer reports it as "no es JSON válido"). */
internal class ArchiveJsonError(detail: String) : Exception(detail)

/** A carried asset's `data`, decoded while reading. */
internal class CarriedAssetData(
    val file: File,
    val textLength: Long,
    val canonical: Boolean,
    val tooLarge: Boolean,
    val byteCount: Long,
    val sha256: String,
)

/** Buffered reader over an [InputStream], with a total byte cap. */
internal class ArchiveInput(private val stream: InputStream, private val maxBytes: Long) {
    val buffer = ByteArray(1 shl 16)
    var pos = 0
    var count = 0
    private var consumedBefore = 0L

    val offset: Long get() = consumedBefore + pos

    /** Refills the buffer when empty; false at the end of the input. */
    fun ensure(): Boolean {
        if (pos < count) return true
        consumedBefore += count
        pos = 0
        count = 0
        val n = try {
            stream.read(buffer, 0, buffer.size)
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede leer el archivo .libreta: ${e.message}")
        }
        if (n <= 0) return false
        count = n
        if (consumedBefore + count > maxBytes) invalid("El archivo .libreta es demasiado grande (máximo 1 GB)")
        return true
    }

    /** The next byte (0–255) or -1 at the end. */
    fun peek(): Int = if (ensure()) buffer[pos].toInt() and 0xFF else -1

    fun advance() { pos++ }
}

/** Incremental strict UTF-8 validation (RFC 3629: no overlongs, no surrogates, ≤ U+10FFFF). */
internal class Utf8Validator {
    private var need = 0
    private var lower = 0x80
    private var upper = 0xBF

    val pending: Boolean get() = need > 0

    fun accept(b: Int): Boolean {
        if (need == 0) {
            when (b) {
                in 0x00..0x7F -> return true
                in 0xC2..0xDF -> need = 1
                0xE0 -> { need = 2; lower = 0xA0 }
                in 0xE1..0xEC, 0xEE, 0xEF -> need = 2
                0xED -> { need = 2; upper = 0x9F }
                0xF0 -> { need = 3; lower = 0x90 }
                in 0xF1..0xF3 -> need = 3
                0xF4 -> { need = 3; upper = 0x8F }
                else -> return false
            }
            return true
        }
        if (b < lower || b > upper) return false
        lower = 0x80
        upper = 0xBF
        need--
        return true
    }
}

/** Base64 → temporary file, with sha256, canonical-form check and UTF-8 validation of the text. */
internal class CarriedAssetSink(val file: File, private val maxTextLength: Long) {
    private val out: OutputStream = try {
        BufferedOutputStream(FileOutputStream(file), 1 shl 16)
    } catch (e: IOException) {
        throw LibretaException(LibretaErrorCode.IO, "No se puede crear un archivo temporal para importar")
    }
    private var open = true
    private val digest = MessageDigest.getInstance("SHA-256")
    private val chunk = ByteArray(1 shl 16)
    private var chunkLen = 0
    var textLength = 0L
        private set
    private var canonical = true
    private var tooLarge = false
    private var padding = 0
    private var quad = 0
    private var quadCount = 0
    private var byteCount = 0L
    private val utf8 = Utf8Validator()

    fun write(bytes: ByteArray, from: Int, length: Int) {
        for (k in from until from + length) {
            val b = bytes[k].toInt() and 0xFF
            if (b >= 0x80 || utf8.pending) {
                if (!utf8.accept(b)) throw ArchiveJsonError("UTF-8 no válido")
            }
            textLength++
            if (!canonical || tooLarge) continue
            if (textLength > maxTextLength) {
                tooLarge = true
                continue
            }
            if (b == '='.code) {
                padding++
                if (padding > 2) canonical = false
                continue
            }
            val v = ALPHABET[b]
            if (padding > 0 || v < 0) { canonical = false; continue }
            quad = (quad shl 6) or v
            quadCount++
            if (quadCount == 4) {
                put(quad ushr 16)
                put(quad ushr 8)
                put(quad)
                quad = 0
                quadCount = 0
            }
        }
    }

    private fun put(b: Int) {
        chunk[chunkLen++] = b.toByte()
        if (chunkLen == chunk.size) flush()
    }

    private fun flush() {
        if (chunkLen == 0) return
        digest.update(chunk, 0, chunkLen)
        byteCount += chunkLen
        try {
            out.write(chunk, 0, chunkLen)
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede escribir un archivo temporal para importar: ${e.message}")
        }
        chunkLen = 0
    }

    fun close() {
        if (open) runCatching { out.close() }
        open = false
    }

    fun finish(): CarriedAssetData {
        if (utf8.pending) throw ArchiveJsonError("UTF-8 no válido")
        if (textLength % 4 != 0L) canonical = false
        if (canonical && !tooLarge) {
            when {
                padding == 2 && quadCount == 2 -> put(quad ushr 4)
                padding == 1 && quadCount == 3 -> { put(quad ushr 10); put(quad ushr 2) }
                padding != 0 || quadCount != 0 -> canonical = false
            }
        }
        if (canonical && !tooLarge) flush()
        try {
            out.close()
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede escribir un archivo temporal para importar: ${e.message}")
        }
        open = false
        val hex = StringBuilder(64)
        for (x in digest.digest()) hex.append("%02x".format(x.toInt() and 0xFF))
        return CarriedAssetData(file, textLength, canonical, tooLarge, if (canonical && !tooLarge) byteCount else 0, hex.toString())
    }

    companion object {
        val ALPHABET = IntArray(256) { -1 }.also { t ->
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".forEachIndexed { i, c -> t[c.code] = i }
        }
    }
}

/** Strict streaming JSON parser for `.libreta` files (same grammar and limits as [JsonParser]). */
internal class ArchiveJsonParser(
    private val input: ArchiveInput,
    private val tempDir: File,
    private val maxAssetTextLength: Long,
) {
    private sealed class Ctx {
        object Root : Ctx()
        object Assets : Ctx()
        class Asset(val index: Int) : Ctx()
        object Elements : Ctx()
        object Other : Ctx()
    }

    /** Decoded `data` of `assets[i]` (when it is a string). */
    val carried = HashMap<Int, CarriedAssetData>()

    /**
     * The objects of the root `elements` array (when it is an array; the parsed document then holds an empty array
     * in its place).
     */
    val elements = ArchiveElementSpool(File(tempDir, "elements.jsonl"))

    private fun fail(what: String) = ArchiveJsonError("$what (byte ${input.offset})")

    fun parseDocument(): JsonValue {
        try {
            skipWhitespace()
            val v = value(0, Ctx.Root)
            skipWhitespace()
            if (input.peek() != -1) throw fail("contenido sobrante")
            elements.finishWriting()
            return v
        } catch (t: Throwable) {
            runCatching { elements.finishWriting() }
            throw t
        }
    }

    private fun skipWhitespace() {
        while (true) {
            val b = input.peek()
            if (b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09) input.advance() else return
        }
    }

    private fun expect(b: Int, what: String) {
        if (input.peek() != b) throw fail(what)
        input.advance()
    }

    private fun value(depth: Int, ctx: Ctx): JsonValue {
        if (depth >= JsonParser.MAX_DEPTH) throw fail("anidamiento excesivo")
        return when (input.peek()) {
            -1 -> throw fail("fin inesperado")
            '{'.code -> obj(depth, ctx)
            '['.code -> arr(depth, ctx)
            '"'.code -> JsonValue.Str(string())
            't'.code -> { literal("true"); JsonValue.Bool(true) }
            'f'.code -> { literal("false"); JsonValue.Bool(false) }
            'n'.code -> { literal("null"); JsonValue.Null }
            else -> JsonValue.Num(number())
        }
    }

    private fun literal(word: String) {
        for (c in word) expect(c.code, "literal no válido")
    }

    private fun obj(depth: Int, ctx: Ctx): JsonValue {
        input.advance()
        val out = LinkedHashMap<String, JsonValue>()
        val keys = JsonParser.KeyIdentities()
        skipWhitespace()
        if (input.peek() == '}'.code) { input.advance(); return JsonValue.Obj(out) }
        while (true) {
            skipWhitespace()
            if (input.peek() != '"'.code) throw fail("se esperaba una clave")
            val key = string()
            skipWhitespace()
            expect(':'.code, "se esperaba ':'")
            skipWhitespace()
            val v: JsonValue
            if (ctx is Ctx.Asset && key == "data" && input.peek() == '"'.code) {
                // The asset bytes: decoded into a file, never kept as text.
                val sink = CarriedAssetSink(File(tempDir, "asset-${ctx.index}"), maxAssetTextLength)
                try {
                    input.advance()
                    readStringBody { b, from, len -> sink.write(b, from, len) }
                    carried[ctx.index] = sink.finish()
                } finally {
                    sink.close()
                }
                v = JsonValue.Str("")
            } else {
                val child = when {
                    ctx === Ctx.Root && key == "assets" -> Ctx.Assets
                    ctx === Ctx.Root && key == "elements" -> Ctx.Elements
                    else -> Ctx.Other
                }
                v = value(depth + 1, child)
            }
            if (!keys.add(key)) throw fail("clave repetida \"$key\"")
            out[key] = v
            skipWhitespace()
            val b = input.peek()
            if (b == -1) throw fail("fin inesperado")
            input.advance()
            if (b == ','.code) continue
            if (b == '}'.code) return JsonValue.Obj(out)
            throw fail("se esperaba ',' o '}'")
        }
    }

    private fun arr(depth: Int, ctx: Ctx): JsonValue {
        input.advance()
        val out = ArrayList<JsonValue>()
        skipWhitespace()
        if (input.peek() == ']'.code) { input.advance(); return JsonValue.Arr(out) }
        while (true) {
            skipWhitespace()
            if (ctx === Ctx.Elements) {
                // One element at a time: parsed, spooled, dropped.
                elements.append(value(depth + 1, Ctx.Other))
            } else {
                out.add(value(depth + 1, if (ctx === Ctx.Assets) Ctx.Asset(out.size) else Ctx.Other))
            }
            skipWhitespace()
            val b = input.peek()
            if (b == -1) throw fail("fin inesperado")
            input.advance()
            if (b == ','.code) continue
            if (b == ']'.code) return JsonValue.Arr(out)
            throw fail("se esperaba ',' o ']'")
        }
    }

    private fun string(): String {
        input.advance()
        val buf = java.io.ByteArrayOutputStream()
        readStringBody { b, from, len -> buf.write(b, from, len) }
        return JsonParser.strictUtf8(buf.toByteArray()) ?: throw fail("UTF-8 no válido")
    }

    private fun hex4(): Int {
        var v = 0
        repeat(4) {
            val b = input.peek()
            val d = when (b) {
                -1 -> throw fail("escape \\u incompleto")
                in 0x30..0x39 -> b - 0x30
                in 0x41..0x46 -> b - 0x41 + 10
                in 0x61..0x66 -> b - 0x61 + 10
                else -> throw fail("escape \\u no válido")
            }
            v = v * 16 + d
            input.advance()
        }
        return v
    }

    /** The body of a string after its opening quote, unescaped, in runs (`emit` may be called many times). */
    private fun readStringBody(emit: (ByteArray, Int, Int) -> Unit) {
        while (true) {
            if (!input.ensure()) throw fail("texto sin cerrar")
            val buf = input.buffer
            val start = input.pos
            var k = start
            while (k < input.count) {
                val b = buf[k].toInt() and 0xFF
                if (b == '"'.code || b == '\\'.code || b < 0x20) break
                k++
            }
            if (k > start) {
                emit(buf, start, k - start)
                input.pos = k
                continue
            }
            val b = buf[start].toInt() and 0xFF
            input.advance()
            if (b == '"'.code) return
            if (b < 0x20) throw fail("carácter de control en un texto")
            val e = input.peek()
            if (e == -1) throw fail("escape incompleto")
            input.advance()
            val bytes: ByteArray = when (e) {
                '"'.code -> byteArrayOf(0x22)
                '\\'.code -> byteArrayOf(0x5C)
                '/'.code -> byteArrayOf(0x2F)
                'b'.code -> byteArrayOf(0x08)
                'f'.code -> byteArrayOf(0x0C)
                'n'.code -> byteArrayOf(0x0A)
                'r'.code -> byteArrayOf(0x0D)
                't'.code -> byteArrayOf(0x09)
                'u'.code -> {
                    var scalar = hex4()
                    if (scalar in 0xD800..0xDBFF) {
                        expect('\\'.code, "sustituto UTF-16 suelto")
                        expect('u'.code, "sustituto UTF-16 suelto")
                        val low = hex4()
                        if (low !in 0xDC00..0xDFFF) throw fail("sustituto UTF-16 suelto")
                        scalar = 0x10000 + ((scalar - 0xD800) shl 10) + (low - 0xDC00)
                    } else if (scalar in 0xDC00..0xDFFF) {
                        throw fail("sustituto UTF-16 suelto")
                    }
                    String(Character.toChars(scalar)).toByteArray(Charsets.UTF_8)
                }
                else -> throw fail("escape no válido")
            }
            emit(bytes, 0, bytes.size)
        }
    }

    private fun number(): Double {
        val text = StringBuilder()
        fun digits(): Int {
            var n = 0
            while (true) {
                val b = input.peek()
                if (b !in 0x30..0x39) return n
                text.append(b.toChar())
                input.advance()
                n++
            }
        }
        if (input.peek() == '-'.code) { text.append('-'); input.advance() }
        val first = input.peek()
        if (first == -1) throw fail("número no válido")
        if (first == '0'.code) {
            text.append('0')
            input.advance()
        } else if (first in 0x31..0x39) {
            digits()
        } else {
            throw fail("valor no válido")
        }
        if (input.peek() == '.'.code) {
            text.append('.')
            input.advance()
            if (digits() == 0) throw fail("número no válido")
        }
        val e = input.peek()
        if (e == 'e'.code || e == 'E'.code) {
            text.append(e.toChar())
            input.advance()
            val s = input.peek()
            if (s == '+'.code || s == '-'.code) { text.append(s.toChar()); input.advance() }
            if (digits() == 0) throw fail("número no válido")
        }
        val d = text.toString().toDouble()
        if (!d.isFinite()) throw fail("número fuera de rango")
        return if (d == 0.0) 0.0 else d
    }
}

/**
 * The elements of an archive being imported (LibretaCore `ArchiveElementSpool`): one canonical JSON object per line
 * of a temporary file (canonical JSON escapes every control character, so a line never holds a raw newline). Reading
 * parses one line at a time, so memory holds one element whatever the size of the archive.
 */
internal class ArchiveElementSpool(val file: File) {
    private var out: BufferedOutputStream? = null
    var count = 0
        private set

    private fun output(): BufferedOutputStream = out ?: try {
        BufferedOutputStream(FileOutputStream(file), 1 shl 20).also { out = it }
    } catch (e: IOException) {
        throw LibretaException(LibretaErrorCode.IO, "No se puede crear un archivo temporal para importar")
    }

    fun append(value: JsonValue) {
        try {
            val o = output()
            o.write(CanonicalJson.bytes(value))
            o.write(0x0A)
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede escribir un archivo temporal para importar: ${e.message}")
        }
        count++
    }

    fun finishWriting() {
        try {
            out?.close()
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede escribir un archivo temporal para importar: ${e.message}")
        }
        out = null
    }

    /** Calls `body` with each element (index, value) in file order. */
    fun forEach(body: (Int, JsonValue) -> Unit) {
        finishWriting()
        if (count == 0) return
        var index = 0
        try {
            java.io.BufferedInputStream(java.io.FileInputStream(file), 1 shl 16).use { input ->
                val line = java.io.ByteArrayOutputStream()
                val chunk = ByteArray(1 shl 16)
                while (true) {
                    val n = input.read(chunk)
                    if (n < 0) break
                    var start = 0
                    for (k in 0 until n) {
                        if (chunk[k].toInt() != 0x0A) continue
                        line.write(chunk, start, k - start)
                        body(index, JsonParser.parse(line.toByteArray()))
                        index++
                        line.reset()
                        start = k + 1
                    }
                    line.write(chunk, start, n - start)
                }
                if (line.size() != 0) throw IOException("partial line")
            }
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "Un archivo temporal de la importación está dañado")
        }
        if (index != count) throw LibretaException(LibretaErrorCode.IO, "Un archivo temporal de la importación está dañado")
    }
}
