package dev.libreta.core

/**
 * Core entry points for the personal-device sync adapter (`dev.libreta:sync`, docs/2026/12-15-sincronizacion-local):
 * change tracking, native snapshots and validated apply. Swift twin: `@_spi(Sync)`. Lecturas never opts in.
 */
@RequiresOptIn(
    message = "Sync adapter API of LibretaCore; only dev.libreta:sync uses it.",
    level = RequiresOptIn.Level.ERROR,
)
@Retention(AnnotationRetention.BINARY)
@Target(
    AnnotationTarget.CLASS, AnnotationTarget.FUNCTION, AnnotationTarget.PROPERTY, AnnotationTarget.CONSTRUCTOR,
    AnnotationTarget.TYPEALIAS,
)
annotation class LibretaSyncApi
