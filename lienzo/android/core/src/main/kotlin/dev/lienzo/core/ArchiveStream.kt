package dev.lienzo.core

import java.io.BufferedOutputStream
import java.io.Closeable
import java.io.File
import java.io.FilterOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.security.DigestOutputStream
import java.security.MessageDigest
import java.util.Base64

/**
 * Bytes read from an asset store when its header is all that is needed (mime sniffing, image size): ordinary
 * photos are read whole, so the result matches `importAsset(bytes)` exactly.
 */
internal const val STAGED_HEADER_LIMIT = 16 * 1024 * 1024

/** An archive asset's bytes, decoded into `file` by [LienzoArchiveReader] (`sha256` hex and `size` computed while writing). */
class StagedAssetData(val file: File, val sha256: String, val size: Long)

/** A streamed archive: its assets' bytes wait in a staging directory, deleted on [close] if not imported. */
class StagedArchive(val archive: LienzoArchive, private val dir: File) : Closeable {
    override fun close() {
        dir.deleteRecursively()
    }
}

/**
 * Streaming `.lienzo` reader. [LienzoArchive.decode] needs the whole file in memory several times over
 * (bytes, text, base64 strings, decoded bytes), which a phone cannot afford for an archive with photos. This
 * reader keeps only the metadata (boards, cards, connections) in memory: each asset's base64 text is decoded
 * as it is read into its own file, hashed on the way. The result is the same archive as [LienzoArchive.decode]
 * (same validation and errors) with each asset's `data` replaced by [ArchiveAsset.staged].
 */
object LienzoArchiveReader {
    /** Characters of base64 decoded at a time (a multiple of 4). */
    private const val CHUNK = 64 * 1024

    /** Reads `input` (not closed) into a new directory under `stagingParent`. */
    fun read(input: InputStream, stagingParent: File): StagedArchive {
        if (!(stagingParent.isDirectory || stagingParent.mkdirs())) {
            throw LienzoException(LienzoErrorCode.IO, "cannot create ${stagingParent.path}")
        }
        val dir = try {
            Files.createTempDirectory(stagingParent.toPath(), "import-").toFile()
        } catch (e: IOException) {
            throw LienzoException(LienzoErrorCode.IO, "cannot stage the archive: ${e.message}")
        }
        try {
            val archive = parse(input, dir)
            return StagedArchive(archive, dir)
        } catch (e: Throwable) {
            dir.deleteRecursively()
            throw e
        }
    }

    private fun parse(input: InputStream, dir: File): LienzoArchive {
        val fields = LinkedHashMap<String, JsonValue>()
        var assets: List<ArchiveAsset>? = null
        try {
            // Same text decoding as LienzoArchive.decode: encoding detected (BOM / null bytes), strict.
            val p = JsonParser(ReaderJsonSource(JsonText.reader(input)))
            if (p.peekToken() != '{'.code) {
                // Not an object: nothing worth streaming; report it as decode() does.
                val v = p.parseValue()
                p.expectEnd()
                return LienzoArchive.build(v, null)
            }
            p.beginObject()
            while (true) {
                val key = p.nextKey() ?: break
                // A repeated key keeps its first value (Foundation's JSONDecoder): later ones are parsed and dropped.
                val seen = key in fields || (key == "assets" && assets != null)
                if (!seen && key == "assets" && p.peekToken() == '['.code) {
                    assets = readAssets(p, dir)
                } else {
                    val v = p.parseValue()
                    if (!seen) fields[key] = v
                }
            }
            p.expectEnd()
        } catch (e: LienzoException) {
            if (e.code == LienzoErrorCode.IO) throw e
            throw LienzoException.invalid("not a valid .lienzo file: ${e.message}")
        }
        return LienzoArchive.build(JsonValue.Obj(fields), assets)
    }

    private fun readAssets(p: JsonParser, dir: File): List<ArchiveAsset> {
        val out = ArrayList<ArchiveAsset>()
        p.beginArray()
        while (p.hasNextElement()) {
            if (p.peekToken() != '{'.code) {
                out.add(ArchiveAsset.fromJson(p.parseValue()))
                continue
            }
            val fields = LinkedHashMap<String, JsonValue>()
            var staged: StagedAssetData? = null
            p.beginObject()
            while (true) {
                val key = p.nextKey() ?: break
                // First value of a repeated key wins, as in [readArchive]'s top level.
                val seen = key in fields || (key == "data" && staged != null)
                if (!seen && key == "data" && p.peekToken() == '"'.code) {
                    staged = stage(p, File(dir, "asset-${out.size}"), out.size)
                } else {
                    val v = p.parseValue()
                    if (!seen) fields[key] = v
                }
            }
            out.add(ArchiveAsset.fromJson(JsonValue.Obj(fields)).copy(staged = staged))
        }
        return out
    }

    /** Decodes the base64 string at the parser's position into `file`. */
    private fun stage(p: JsonParser, file: File, index: Int): StagedAssetData {
        val digest = MessageDigest.getInstance("SHA-256")
        val decoder = Base64.getDecoder()
        var size = 0L
        val pending = ByteArray(CHUNK)
        var n = 0
        var total = 0L
        var padding = 0
        fun invalid(): Nothing = throw LienzoException.invalid("asset #${index + 1} has invalid base64 data")
        try {
            DigestOutputStream(BufferedOutputStream(file.outputStream(), CHUNK), digest).use { out ->
                fun flush(all: Boolean) {
                    val usable = if (all) n else n - n % 4
                    if (usable == 0) return
                    val bytes = try {
                        decoder.decode(pending.copyOf(usable))
                    } catch (e: IllegalArgumentException) {
                        invalid()
                    }
                    out.write(bytes)
                    size += bytes.size
                    System.arraycopy(pending, usable, pending, 0, n - usable)
                    n -= usable
                }
                p.streamString(CHUNK) { chars, count ->
                    for (k in 0 until count) {
                        val c = chars[k]
                        // Canonical base64 only (Base64Text): padding only at the very end, at most two '='.
                        if (c == '=') {
                            if (++padding > 2) invalid()
                        } else if (padding > 0 || !Base64Text.isAlphabet(c)) {
                            invalid()
                        }
                        pending[n++] = c.code.toByte()
                        total++
                        if (n >= CHUNK) flush(all = false)
                    }
                }
                if (total % 4 != 0L) invalid()
                flush(all = true)
            }
        } catch (e: IOException) {
            throw LienzoException(LienzoErrorCode.IO, "cannot stage asset: ${e.message}")
        }
        val sha = digest.digest().joinToString("") { String.format("%02x", it.toInt() and 0xFF) }
        return StagedAssetData(file, sha, size)
    }
}

/** Reads a `.lienzo` from `input` without holding it in memory (see [LienzoArchiveReader]); close the result after importing it. */
fun LienzoStore.readArchive(input: InputStream): StagedArchive {
    // Staging left behind by an interrupted import (the process was killed) is no longer in use.
    val cutoff = System.currentTimeMillis() - 60 * 60 * 1000L
    location.stagingDir.listFiles()?.forEach { if (it.lastModified() < cutoff) it.deleteRecursively() }
    return LienzoArchiveReader.read(input, location.stagingDir)
}

/**
 * Writes `archive` as `.lienzo` JSON to `out` (not closed): the same bytes as `archive.encoded()`, but each asset
 * whose `data` is absent (an archive from `exportArchive(…, includeAssetData = false)`) is streamed from the
 * asset store as base64, so only the metadata is ever in memory. Assets whose bytes are missing are written
 * without data (as `exportArchive` does).
 */
fun LienzoStore.writeArchive(archive: LienzoArchive, out: OutputStream) {
    // Never closed: `out` belongs to the caller.
    val sink = BufferedOutputStream(out, 64 * 1024)
    fun text(s: String) = sink.write(s.toByteArray(Charsets.UTF_8))
    // Keys are written sorted (as Json.encode does): "assets" first; inside an asset, "data" first.
    text("{\"assets\":[")
    archive.assets.forEachIndexed { k, a ->
        if (k > 0) text(",")
        val meta = Json.encode(a.copy(data = null, staged = null).toJson())
        val file = if (a.data == null) assetFile(a.id).takeIf { it.isFile } else null
        when {
            a.data != null -> text("{\"data\":" + Json.encode(JsonValue.Str(a.data)) + "," + meta.substring(1))
            file != null -> {
                text("{\"data\":\"")
                val encoder = Base64.getEncoder().wrap(object : FilterOutputStream(sink) {
                    override fun write(b: ByteArray, off: Int, len: Int) = sink.write(b, off, len)
                    override fun close() = Unit
                })
                try {
                    file.inputStream().use { it.copyTo(encoder, 64 * 1024) }
                } catch (e: IOException) {
                    throw LienzoException(LienzoErrorCode.IO, "cannot read asset ${a.id}: ${e.message}")
                }
                encoder.close()
                text("\"," + meta.substring(1))
            }
            else -> text(meta)
        }
    }
    text("],")
    val rest = Json.encode(archive.toJson().let { JsonValue.Obj(it.objectValue!!.filterKeys { k -> k != "assets" }) })
    text(rest.substring(1))
    sink.flush()
}
