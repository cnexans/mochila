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

/**
 * Structural sync records that are not cards (WIRE.md «Manifest and records»): the board row of a board document and
 * its connections. `lienzo.board.v1` is the child-board CARD, distinct from the root. Keep exhaustive.
 */
enum class SyncStructuralType {
    ROOT,
    CONNECTION,
    ;

    val syncTypeID: String
        get() = when (this) {
            ROOT -> "lienzo.root.v1"
            CONNECTION -> "lienzo.connection.v1"
        }

    companion object {
        fun fromSyncTypeID(id: String): SyncStructuralType? = entries.firstOrNull { it.syncTypeID == id }
    }
}
