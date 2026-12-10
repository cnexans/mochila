package dev.lienzo.core

import java.security.SecureRandom

/** Library version and schema version (`PRAGMA user_version`). */
object LienzoVersion {
    const val CURRENT = "0.1.0"
    const val SCHEMA = 1
}

/** Random short ids: 10 chars from an alphabet without ambiguous glyphs (no l, o, 0, 1). */
object IdGenerator {
    const val ALPHABET = "abcdefghijkmnpqrstuvwxyz23456789"
    const val LENGTH = 10
    private val random = SecureRandom()

    fun make(): String {
        val chars = CharArray(LENGTH)
        synchronized(random) { for (i in 0 until LENGTH) chars[i] = ALPHABET[random.nextInt(ALPHABET.length)] }
        return String(chars)
    }

    /** True when `s` looks like a full id (10 chars of the alphabet). */
    fun isId(s: String): Boolean = s.length == LENGTH && s.all { it in ALPHABET }

    /** True when `s` could be an id prefix (4–10 chars of the alphabet). */
    fun isPrefix(s: String): Boolean = s.length in 4..LENGTH && s.all { it in ALPHABET }
}

/** Actor strings: `user` for the app, `agent:<name>` for agents. */
object Actor {
    const val USER = "user"
    const val DEFAULT_CLI = "agent:cli"

    /** Agents are every actor that is not the human user (`user` or `user:<name>`). */
    fun isAgent(actor: String): Boolean = !(actor == USER || actor.startsWith("user:"))

    /** `claude` -> `agent:claude`, `user` stays `user`, empty -> `agent:cli`. */
    fun normalize(raw: String?): String {
        val s = (raw ?: "").trimSwiftWhitespaceAndNewlines()
        if (s.isEmpty()) return DEFAULT_CLI
        if (s == USER || s.startsWith("user:") || s.startsWith("agent:")) return s
        return "agent:$s"
    }

    /** `agent:claude-code` -> `claude-code`, `user` -> `user`. */
    fun displayName(actor: String): String = when {
        actor.startsWith("agent:") -> actor.substring(6)
        actor.startsWith("user:") -> actor.substring(5)
        else -> actor
    }
}
