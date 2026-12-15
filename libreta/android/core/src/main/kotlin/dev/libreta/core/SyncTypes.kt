package dev.libreta.core

// Keep exhaustive. A new model kind requires an explicit, stable wire identifier.
val ElementKind.syncTypeID: String
    get() = when (this) {
        ElementKind.STROKE -> "libreta.stroke.v1"
        ElementKind.TEXT -> "libreta.text.v1"
        ElementKind.IMAGE -> "libreta.image.v1"
    }

fun ElementKind.Companion.fromSyncTypeID(id: String): ElementKind? =
    ElementKind.entries.firstOrNull { it.syncTypeID == id }
