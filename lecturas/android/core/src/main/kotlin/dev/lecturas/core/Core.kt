package dev.lecturas.core

import dev.libreta.core.CanonicalJson
import dev.libreta.core.IdGenerator
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaErrorCode
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaVersion
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest
import java.text.Normalizer
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.ChronoUnit

// Core/ of LecturasCore: errors, hashing, versions, text keys, display formats, strict JSON field access, locators and
// the library location. Every rule is the Swift core's (Sources/LecturasCore/Core/*.swift), pinned by conformance/.

/** Lecturas reuses LibretaCore's error type and its JSON shape (`{"error":{code,message,hint?}}`). */
object Errors {
    fun io(message: String, error: Throwable): LibretaException =
        LibretaException(LibretaErrorCode.IO, "$message: ${error.message ?: error.toString()}")

    val cancelled: LibretaException get() = LibretaException(LibretaErrorCode.CONFLICT, "Cancelado")

    fun notFound(message: String, hint: String? = null) = LibretaException(LibretaErrorCode.NOT_FOUND, message, hint)
    fun invalid(message: String, hint: String? = null) = LibretaException(LibretaErrorCode.INVALID, message, hint)
    fun conflict(message: String, hint: String? = null) = LibretaException(LibretaErrorCode.CONFLICT, message, hint)
    fun ioError(message: String, hint: String? = null) = LibretaException(LibretaErrorCode.IO, message, hint)
    fun database(message: String) = LibretaException(LibretaErrorCode.DATABASE, message)
}

/** True for the error a cancelled step throws. */
val LibretaException.isCancellation: Boolean get() = code == LibretaErrorCode.CONFLICT && message == "Cancelado"

/** SHA-256 helpers (lowercase hex everywhere). */
object Hashing {
    fun sha256(data: ByteArray): String = hex(MessageDigest.getInstance("SHA-256").digest(data))

    fun sha256(text: String): String = sha256(text.toByteArray(Charsets.UTF_8))

    fun digest(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)

    fun hex(bytes: ByteArray): String {
        val table = "0123456789abcdef"
        val sb = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            val v = b.toInt() and 0xFF
            sb.append(table[v shr 4]).append(table[v and 0x0F])
        }
        return sb.toString()
    }

    /** Streams a file through SHA-256 in 1 MiB reads; `isCancelled` is checked between reads. */
    fun sha256(file: File, isCancelled: () -> Boolean = { false }): String {
        val md = MessageDigest.getInstance("SHA-256")
        try {
            FileInputStream(file).use { input ->
                val buf = ByteArray(1 shl 20)
                while (true) {
                    if (isCancelled()) throw Errors.cancelled
                    val n = input.read(buf)
                    if (n < 0) break
                    md.update(buf, 0, n)
                }
            }
        } catch (e: java.io.IOException) {
            throw Errors.io("No se puede leer ${file.name}", e)
        }
        return hex(md.digest())
    }
}

/** Versions reported by the CLI and written to libraries and `.lecturas` files. */
object LecturasVersion {
    const val CURRENT = "0.1.0"
    val schema: Int get() = LecturasSchema.migrations.size
    const val EXCHANGE = 1
    val libretaCore: String get() = LibretaVersion.CURRENT
}

/** Text folding and cleaning rules (docs/SPEC.md «Data model» Tags, D6). Works on scalars, like the Swift core. */
object TextKey {
    /** Unicode default full lowercase mapping (locale-independent), then ς → σ. */
    fun lower(s: String): String = s.lowercase(java.util.Locale.ROOT).replace('ς', 'σ')

    /** White_Space scalars and C0/C1 controls. */
    fun isSpaceOrControl(v: Int): Boolean = when (v) {
        in 0x00..0x20, in 0x7F..0xA0, 0x1680, in 0x2000..0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 -> true
        else -> false
    }

    fun nfc(s: String): String = Normalizer.normalize(s, Normalizer.Form.NFC)
    fun nfd(s: String): String = Normalizer.normalize(s, Normalizer.Form.NFD)
    fun nfkd(s: String): String = Normalizer.normalize(s, Normalizer.Form.NFKD)

    /** NFC, every run of `isSpaceOrControl` scalars → one space, trimmed. */
    fun collapse(s: String): String = collapseRaw(nfc(s))

    /** Runs of `isSpaceOrControl` → one space, trimmed (no normalization). */
    fun collapseRaw(s: String): String {
        val out = StringBuilder(s.length)
        var pending = false
        var i = 0
        while (i < s.length) {
            val cp = s.codePointAt(i)
            i += Character.charCount(cp)
            if (isSpaceOrControl(cp)) { pending = out.isNotEmpty(); continue }
            if (pending) { out.append(' '); pending = false }
            out.appendCodePoint(cp)
        }
        return out.toString()
    }

    fun isNonspacingMark(cp: Int): Boolean = Character.getType(cp) == Character.NON_SPACING_MARK.toInt()

    /** NFD → Mn removed (except U+0303 after n/N) → NFC → `lower`. */
    fun key(s: String): String {
        val d = nfd(s)
        val out = StringBuilder(d.length)
        var base = -1
        var i = 0
        while (i < d.length) {
            val cp = d.codePointAt(i)
            i += Character.charCount(cp)
            if (isNonspacingMark(cp)) {
                if (cp == 0x0303 && (base == 'n'.code || base == 'N'.code)) out.appendCodePoint(cp)
                continue
            }
            base = cp
            out.appendCodePoint(cp)
        }
        return lower(nfc(out.toString()))
    }

    /** NFKD → Mn removed → `lower` → whitespace runs → one space → trimmed; «sin titulo» when empty. */
    fun coverTitleKey(title: String): String {
        val d = nfkd(title)
        val stripped = StringBuilder(d.length)
        var i = 0
        while (i < d.length) {
            val cp = d.codePointAt(i)
            i += Character.charCount(cp)
            if (!isNonspacingMark(cp)) stripped.appendCodePoint(cp)
        }
        val out = collapseRaw(lower(stripped.toString()))
        return out.ifEmpty { "sin titulo" }
    }

    /** `lower(NFC(name))` (D4 `files.name_key`). */
    fun fileNameKey(name: String): String = lower(nfc(name))

    fun scalarCount(s: String): Int = s.codePointCount(0, s.length)

    fun prefix(s: String, scalars: Int): String {
        if (scalars <= 0) return ""
        val n = scalarCount(s)
        if (n <= scalars) return s
        return s.substring(0, s.offsetByCodePoints(0, scalars))
    }

    /** Ordering by UTF-16 code units (Kotlin's `String.compareTo`). */
    fun precedes(a: String, b: String): Boolean = a < b

    /** The scalars of `s`. */
    fun scalars(s: String): IntArray = s.codePoints().toArray()

    fun fromScalars(cps: IntArray, from: Int = 0, to: Int = cps.size): String {
        val sb = StringBuilder()
        for (i in from until to) sb.appendCodePoint(cps[i])
        return sb.toString()
    }
}

/** Display strings computed in the core (pinned by `pure/format.json`). */
object Format {
    /** «412», «1 012»: four or more digits group thousands with U+00A0. */
    fun number(n: Int): String = number(n.toLong())

    fun number(n: Long): String {
        val digits = if (n == Long.MIN_VALUE) "9223372036854775808" else Math.abs(n).toString()
        if (digits.length < 4) return if (n < 0) "-$digits" else digits
        val out = StringBuilder()
        for ((i, c) in digits.withIndex()) {
            if (i > 0 && (digits.length - i) % 3 == 0) out.append(' ')
            out.append(c)
        }
        return if (n < 0) "-$out" else out.toString()
    }

    val monthAbbreviations = listOf("ene.", "feb.", "mar.", "abr.", "may.", "jun.", "jul.", "ago.", "sept.", "oct.", "nov.", "dic.")
    val weekdays = listOf("domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado")

    /** Relative time of «Seguir leyendo» (D47) in `zone`. */
    fun relativeTime(now: Long, then: Long, zone: ZoneId): String {
        val diff = now - then
        if (diff < 60_000) return "ahora"
        if (diff < 3_600_000) return "hace ${diff / 60_000} min"
        val nowDay = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
        val thenZ = Instant.ofEpochMilli(then).atZone(zone)
        val thenDay = thenZ.toLocalDate()
        val days = ChronoUnit.DAYS.between(thenDay, nowDay)
        if (days == 0L) return "hace ${diff / 3_600_000} h"
        if (days == 1L) return "ayer"
        if (days < 7) return "el " + weekdays[thenZ.dayOfWeek.value % 7]
        return date(then, zone, reference = now)
    }

    /** «11 dic. 2026», or without the year when `reference` is in the same year. */
    fun date(ms: Long, zone: ZoneId, reference: Long? = null): String {
        val d: LocalDate = Instant.ofEpochMilli(ms).atZone(zone).toLocalDate()
        val base = "${d.dayOfMonth} ${monthAbbreviations[d.monthValue - 1]}"
        if (reference != null) {
            val ry = Instant.ofEpochMilli(reference).atZone(zone).year
            if (ry == d.year) return base
        }
        return "$base ${d.year}"
    }

    /** Singular display name of a built-in category (D12). */
    fun categorySingular(builtin: String?, name: String): String =
        builtin?.let { b -> Category.builtins.firstOrNull { it.slug == b }?.singular } ?: name

    /** «412 p. · Largo» (EPUB: «≈ 230 p. · Medio»). */
    fun lengthChip(pages: Int, estimated: Boolean): String =
        (if (estimated) "≈ " else "") + "${number(pages)} p. · ${LengthBucket.of(pages).label}"

    /**
     * «n archivos · c cargados · o omitidos · f fallaron», plus «· r rechazados» when some file was rejected (not a PDF
     * or EPUB): rejected files are their own count, never «falló» (review round 2).
     */
    fun batchHeader(files: Int, added: Int, skipped: Int, failed: Int, rejected: Int = 0): String =
        "$files ${if (files == 1) "archivo" else "archivos"} · $added ${if (added == 1) "cargado" else "cargados"} · " +
            "$skipped ${if (skipped == 1) "omitido" else "omitidos"} · $failed ${if (failed == 1) "falló" else "fallaron"}" +
            (if (rejected > 0) " · $rejected ${if (rejected == 1) "rechazado" else "rechazados"}" else "")
}

/** Strict typed access to a JSON object with Spanish `invalid` errors. Unknown keys are ignored. */
class JsonFields(value: JsonValue?, val context: String) {
    val obj: Map<String, JsonValue> =
        value?.objectValue ?: throw Errors.invalid("$context: se esperaba un objeto JSON")

    fun fail(key: String, what: String) = Errors.invalid("$context: $key $what")

    fun has(key: String): Boolean = obj[key]?.let { !it.isNull } ?: false

    fun value(key: String): JsonValue? = obj[key]

    fun string(key: String): String = obj[key]?.stringValue ?: throw fail(key, "debe ser un texto")

    fun optionalString(key: String): String? = if (!has(key)) null else string(key)

    fun double(key: String, range: ClosedFloatingPointRange<Double>? = null): Double {
        val d = obj[key]?.doubleValue
        if (d == null || !d.isFinite()) throw fail(key, "debe ser un número")
        if (range != null && d !in range) throw fail(key, "está fuera de rango")
        return d
    }

    fun optionalDouble(key: String, range: ClosedFloatingPointRange<Double>? = null): Double? =
        if (!has(key)) null else double(key, range)

    fun long(key: String, range: LongRange? = null): Long {
        val d = obj[key]?.doubleValue
        if (d == null || !d.isFinite() || d != Math.rint(d) || Math.abs(d) >= 9.0e15) throw fail(key, "debe ser un número entero")
        val i = d.toLong()
        if (range != null && i !in range) throw fail(key, "está fuera de rango")
        return i
    }

    fun int(key: String, range: IntRange? = null): Int {
        val l = long(key)
        if (range != null && l !in range.first.toLong()..range.last.toLong()) throw fail(key, "está fuera de rango")
        return l.toInt()
    }

    fun optionalInt(key: String, range: IntRange? = null): Int? = if (!has(key)) null else int(key, range)

    fun optionalLong(key: String): Long? = if (!has(key)) null else long(key)

    fun bool(key: String): Boolean = (obj[key] as? JsonValue.Bool)?.value ?: throw fail(key, "debe ser verdadero o falso")

    fun bool(key: String, default: Boolean): Boolean = if (has(key)) bool(key) else default

    fun array(key: String): List<JsonValue> = obj[key]?.arrayValue ?: throw fail(key, "debe ser una lista")

    fun intArray(key: String, range: IntRange, maxCount: Int): List<Int> {
        val a = array(key)
        if (a.size > maxCount) throw fail(key, "es demasiado larga")
        return a.map { v ->
            val d = v.doubleValue
            if (d == null || d != Math.rint(d) || d < range.first.toDouble() || d > range.last.toDouble()) {
                throw fail(key, "debe tener números enteros en rango")
            }
            d.toInt()
        }
    }
}

fun jsonOptString(s: String?): JsonValue = if (s == null) JsonValue.Null else JsonValue.Str(s)
fun jsonOptInt(i: Int?): JsonValue = if (i == null) JsonValue.Null else JsonValue.Num(i.toDouble())
fun jsonOptLong(i: Long?): JsonValue = if (i == null) JsonValue.Null else JsonValue.Num(i.toDouble())
fun jsonOptNum(d: Double?): JsonValue = if (d == null) JsonValue.Null else JsonValue.Num(d)

/** `{…}` with keys in insertion order (canonical output sorts them). */
fun obj(vararg pairs: Pair<String, JsonValue>): JsonValue.Obj = JsonValue.Obj(linkedMapOf(*pairs))
fun arr(items: List<JsonValue>): JsonValue.Arr = JsonValue.Arr(items)
val JsonValue.canonical: String get() = CanonicalJson.string(this)

/** Rounds half away from zero to 0.01 (`-0` → 0). */
fun round2(v: Double): Double {
    val r = roundHalfAway(v * 100) / 100
    return if (r == 0.0) 0.0 else r
}

/**
 * Swift's `rounded(.toNearestOrAwayFromZero)`: halves go away from zero (exactly, without the `x + 0.5` error for
 * values just below a half).
 */
fun roundHalfAway(x: Double): Double {
    if (!x.isFinite()) return x
    val t = if (x >= 0) Math.floor(x) else Math.ceil(x)
    val frac = Math.abs(x - t)
    return if (frac >= 0.5) t + Math.signum(x) else t
}

/** A reading position (docs/SPEC.md «Data model» Locators). */
sealed class Locator {
    data class Pdf(val page: Int, val y: Double?) : Locator()
    data class Epub(val spine: Int, val path: List<Int>, val offset: Int, val progression: Double) : Locator()

    val json: JsonValue
        get() = when (this) {
            is Pdf -> {
                val o = linkedMapOf<String, JsonValue>("kind" to JsonValue.Str("pdf"), "page" to JsonValue.Num(page.toDouble()))
                if (y != null) o["y"] = JsonValue.Num(y)
                JsonValue.Obj(o)
            }
            is Epub -> obj(
                "kind" to JsonValue.Str("epub"), "spine" to JsonValue.Num(spine.toDouble()),
                "path" to JsonValue.Arr(path.map { JsonValue.Num(it.toDouble()) }), "offset" to JsonValue.Num(offset.toDouble()),
                "progression" to JsonValue.Num(progression),
            )
        }

    val jsonText: String get() = CanonicalJson.string(json)

    /** Ordering inside a book: the page (PDF) or progression × 1e6 (EPUB). */
    val position: Double
        get() = when (this) {
            is Pdf -> page.toDouble()
            is Epub -> progression * 1_000_000
        }

    val pdfPage: Int? get() = (this as? Pdf)?.page
    val isPdf: Boolean get() = this is Pdf

    companion object {
        const val MAX_PATH_DEPTH = 256

        fun fromJson(json: JsonValue?): Locator {
            val f = JsonFields(json, "localizador")
            return when (f.string("kind")) {
                "pdf" -> Pdf(f.int("page", 1..10_000), f.optionalDouble("y", 0.0..1.0))
                "epub" -> Epub(
                    f.int("spine", 0..100_000), f.intArray("path", 0..1_000_000, MAX_PATH_DEPTH),
                    f.int("offset", 0..Int.MAX_VALUE), f.double("progression", 0.0..1.0),
                )
                else -> throw f.fail("kind", "debe ser «pdf» o «epub»")
            }
        }

        fun fromJsonText(text: String): Locator = fromJson(JsonValue.parse(text))
    }
}

/** Where a Lecturas library lives: `lecturas.db`, `books/`, `covers/`, `notes/`, `tmp/` (`tmp/outbox/`). */
class LecturasLocation(root: File) {
    val root: File = root.absoluteFile.normalize()

    val databaseFile: File get() = File(root, "lecturas.db")
    val booksDir: File get() = File(root, "books")
    val coversDir: File get() = File(root, "covers")
    val notesDir: File get() = File(root, "notes")
    val tmpDir: File get() = File(root, "tmp")
    val outboxDir: File get() = File(tmpDir, "outbox")
    val path: String get() = root.path

    fun bookFile(fileName: String): File = File(booksDir, fileName)
    fun coverFile(bookId: String): File = File(coversDir, "$bookId.jpg")

    fun ensureExists() {
        for (d in listOf(root, booksDir, coversDir, notesDir, tmpDir)) {
            if (!d.isDirectory && !d.mkdirs() && !d.isDirectory) {
                throw Errors.ioError("No se puede crear la biblioteca en ${root.path}")
            }
        }
    }

    fun makeTemporaryDir(prefix: String): File {
        val d = File(tmpDir, "$prefix-${IdGenerator.make()}")
        if (!d.mkdirs()) throw Errors.ioError("No se puede crear un directorio temporal en la biblioteca")
        return d
    }

    override fun equals(other: Any?) = other is LecturasLocation && other.root == root
    override fun hashCode() = root.hashCode()

    companion object {
        /** `$LECTURAS_HOME` when set, else `default` (Android: `filesDir/lecturas`). */
        fun resolve(default: File, environment: Map<String, String> = System.getenv()): LecturasLocation {
            val home = environment["LECTURAS_HOME"]
            if (!home.isNullOrEmpty()) {
                val expanded = if (home.startsWith("~/")) System.getProperty("user.home") + home.substring(1) else home
                return LecturasLocation(File(expanded))
            }
            return LecturasLocation(default)
        }
    }
}

/**
 * Spanish text for errors that come from the JVM's file APIs (their messages are English: «x (No such file or
 * directory)»), so a message never mixes languages (review round 2; Swift's `SystemErrorText`).
 */
object SystemErrorText {
    fun spanish(e: Throwable): String {
        if (e is LibretaException) return e.message
        val m = e.message ?: ""
        return when {
            e is java.nio.file.NoSuchFileException || m.contains("No such file") -> "el archivo no existe"
            e is java.nio.file.AccessDeniedException || m.contains("Permission denied") || m.contains("Operation not permitted") -> "no hay permiso para usarlo"
            e is java.nio.file.FileAlreadyExistsException || m.contains("File exists") -> "ya existe un archivo con ese nombre"
            m.contains("No space left") -> "no hay espacio suficiente"
            m.contains("Read-only file system") -> "el disco es de solo lectura"
            m.contains("Is a directory") -> "es una carpeta, no un archivo"
            m.contains("Not a directory") -> "una parte de la ruta no es una carpeta"
            m.contains("File name too long") -> "el nombre es demasiado largo"
            m.contains("Too many open files") -> "hay demasiados archivos abiertos"
            e is java.io.FileNotFoundException -> "el archivo no existe"
            else -> "error de lectura o escritura"
        }
    }
}
