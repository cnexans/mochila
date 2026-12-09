package dev.libreta.core

/**
 * Stable, machine-readable error codes (LibretaCore `LibretaErrorCode`). `raw` is what conformance and the CLI print.
 */
enum class LibretaErrorCode(val raw: String, val exitCode: Int) {
    /** A reference (id, title, page number) matched nothing. */
    NOT_FOUND("not_found", 3),
    /** Invalid input: bad value, malformed file, illegal state transition. */
    INVALID("invalid", 4),
    /** File system error. */
    IO("io", 5),
    /** SQLite error and other internal failures. */
    DATABASE("database", 1),
    /** Nothing to do (undo with an empty stack…). */
    CONFLICT("conflict", 6),
}

/** The single error type thrown by the core. `message` is Spanish and meant for users; `code` is for programs. */
class LibretaException(
    val code: LibretaErrorCode,
    override val message: String,
    val hint: String? = null,
    cause: Throwable? = null,
) : RuntimeException(message, cause) {
    /** `{"error":{"code","message","hint"?}}`. */
    val jsonObject: JsonValue
        get() {
            val inner = linkedMapOf<String, JsonValue>("code" to JsonValue.Str(code.raw), "message" to JsonValue.Str(message))
            hint?.let { inner["hint"] = JsonValue.Str(it) }
            return JsonValue.Obj(mapOf("error" to JsonValue.Obj(inner)))
        }

    override fun toString(): String = "${code.raw}: $message"

    companion object {
        /** Any throwable as a `LibretaException` (I/O errors become `io`, others `invalid`). */
        fun wrap(t: Throwable): LibretaException = when (t) {
            is LibretaException -> t
            is java.io.IOException -> LibretaException(LibretaErrorCode.IO, t.message ?: t.toString(), cause = t)
            else -> LibretaException(LibretaErrorCode.INVALID, t.message ?: t.toString(), cause = t)
        }

        fun notFound(what: String, ref: String) = LibretaException(LibretaErrorCode.NOT_FOUND, "No se encontró $what: $ref")

        fun invalid(message: String, hint: String? = null) = LibretaException(LibretaErrorCode.INVALID, message, hint)
    }
}

internal fun invalid(message: String, hint: String? = null): Nothing = throw LibretaException.invalid(message, hint)
