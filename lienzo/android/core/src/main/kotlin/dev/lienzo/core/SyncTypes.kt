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

/**
 * Notes with a look (sticky, shapes…): versions that cannot draw them refuse the document («Actualización necesaria»)
 * instead of receiving it as plain notes and sending it back without its look.
 */
const val ELEMENT_SYNC_TYPE_ID = "lienzo.note.v2"

/** Every card type this version understands, unordered. */
val ItemKind.Companion.allSyncTypeIDs: List<String> get() = ItemKind.entries.map { it.syncTypeID } + ELEMENT_SYNC_TYPE_ID

fun ItemKind.Companion.fromSyncTypeID(id: String): ItemKind? =
    if (id == ELEMENT_SYNC_TYPE_ID) ItemKind.NOTE else ItemKind.entries.firstOrNull { it.syncTypeID == id }

val Item.syncTypeID: String get() = if (kind == ItemKind.NOTE && content.look != null) ELEMENT_SYNC_TYPE_ID else kind.syncTypeID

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
