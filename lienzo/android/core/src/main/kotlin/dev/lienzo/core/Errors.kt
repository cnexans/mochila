package dev.lienzo.core

/** Stable, machine-readable error codes (same raw values as LienzoCore). */
enum class LienzoErrorCode(override val raw: String, val exitCode: Int) : RawEnum {
    /** A reference (path, id, prefix, title, deep link) matched nothing. */
    NOT_FOUND("not_found", 3),
    /** A reference matched more than one entity; `candidates` lists them. */
    AMBIGUOUS("ambiguous", 4),
    /** An agent tried to write to a board whose permission is `readonly`. */
    READONLY("readonly", 5),
    /** Reparenting would make a board its own ancestor. */
    CYCLE("cycle", 6),
    /** Invalid input (bad value, wrong kind, malformed plan, illegal state transition). */
    INVALID("invalid", 2),
    /** File system error. */
    IO("io", 1),
    /** SQLite error (including busy timeouts). */
    DATABASE("database", 1),
    /** Network error while fetching link metadata or downloading assets. */
    NETWORK("network", 1),
    /** An optimistic-concurrency check failed (the entity changed since it was read). */
    CONFLICT("conflict", 7);

    companion object {
        fun from(raw: String): LienzoErrorCode? = entries.firstOrNull { it.raw == raw }
    }
}

/** A candidate listed by an `ambiguous` error. */
data class Candidate(val id: String, val entity: String, val title: String, val path: String?) : JsonEncodable {
    override fun toJson() = jsonObject("id" to id, "entity" to entity, "title" to title, "path" to path)

    companion object {
        fun fromJson(v: JsonValue) = Candidate(v.str("id") ?: "", v.str("entity") ?: "", v.str("title") ?: "", v.str("path"))
    }
}

/**
 * The single error type thrown by the Lienzo core. `cause` is the throwable [wrap] turned into this error (the app
 * uses it to tell, e.g., running out of memory or its own errors thrown inside a write from invalid input).
 */
class LienzoException(
    val code: LienzoErrorCode,
    override val message: String,
    val hint: String? = null,
    val candidates: List<Candidate>? = null,
    cause: Throwable? = null,
) : Exception(message, cause) {

    /** `{"error":{"code","message","hint","candidates"}}` */
    val jsonObject: JsonValue
        get() = jsonObject("error" to jsonObject("code" to code.raw, "message" to message, "hint" to hint, "candidates" to candidates))

    override fun toString(): String = "${code.raw}: $message"

    /** Same error with `message` replaced (plan errors are prefixed with the op index). */
    fun withMessage(newMessage: String) = LienzoException(code, newMessage, hint, candidates, cause).also { it.stackTrace = stackTrace }

    companion object {
        fun notFound(what: String, ref: String, hint: String? = null) =
            LienzoException(LienzoErrorCode.NOT_FOUND, "$what not found: $ref", hint)

        fun invalid(message: String, hint: String? = null) = LienzoException(LienzoErrorCode.INVALID, message, hint)

        /** Wraps any throwable into a [LienzoException] (I/O -> `io`, SQLite -> `database`, everything else -> `invalid`). */
        fun wrap(t: Throwable): LienzoException = when (t) {
            is LienzoException -> t
            is java.io.IOException -> LienzoException(LienzoErrorCode.IO, t.message ?: t.toString(), cause = t)
            else -> LienzoException(if (t.isSqliteError()) LienzoErrorCode.DATABASE else LienzoErrorCode.INVALID, t.message ?: t.toString(), cause = t)
        }
    }
}
