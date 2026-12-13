package dev.libreta.core

/**
 * Internals of the Kotlin core that Lecturas reuses by path (Libreta SPEC «Core additions for Lecturas», A0): the
 * SQLite wrapper and migration runner, the PDF object model, lexer, document and budgets. They are public only so
 * that a composite build can reach them (Kotlin `internal` does not cross builds); callers outside this module must
 * opt in explicitly (`optIn.add("dev.libreta.core.LibretaInternalApi")`). Libreta's own app does not use them.
 */
@RequiresOptIn(
    message = "Internal API of LibretaCore exposed for Lecturas (Libreta SPEC A0); not a stable public API.",
    level = RequiresOptIn.Level.ERROR,
)
@Retention(AnnotationRetention.BINARY)
@Target(
    AnnotationTarget.CLASS, AnnotationTarget.FUNCTION, AnnotationTarget.PROPERTY, AnnotationTarget.CONSTRUCTOR,
    AnnotationTarget.TYPEALIAS,
)
annotation class LibretaInternalApi
