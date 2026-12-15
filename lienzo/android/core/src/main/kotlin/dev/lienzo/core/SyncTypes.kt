package dev.lienzo.core

// Keep exhaustive. A new model kind requires an explicit, stable wire identifier.
val ItemKind.syncTypeID: String
    get() = when (this) {
        ItemKind.NOTE -> "lienzo.note.v1"
        ItemKind.LINK -> "lienzo.link.v1"
        ItemKind.VIDEO -> "lienzo.video.v1"
        ItemKind.IMAGE -> "lienzo.image.v1"
        ItemKind.BOARD -> "lienzo.board.v1"
        ItemKind.REF -> "lienzo.ref.v1"
        ItemKind.COLUMN -> "lienzo.column.v1"
    }

fun ItemKind.Companion.fromSyncTypeID(id: String): ItemKind? =
    ItemKind.entries.firstOrNull { it.syncTypeID == id }
