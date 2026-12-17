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

/** Structural records of a synced Libreta document (WIRE.md «Libreta documents»); LibretaCore `SyncStructure`. */
enum class SyncStructure {
    FOLDER, NOTEBOOK, PAGE, PDF;

    // Keep exhaustive: conformance/sync-structural-types.txt lists the same IDs.
    val syncTypeID: String
        get() = when (this) {
            FOLDER -> "libreta.folder.v1"
            NOTEBOOK -> "libreta.notebook.v1"
            PAGE -> "libreta.page.v1"
            PDF -> "libreta.pdf.v1"
        }

    companion object {
        fun fromSyncTypeID(id: String): SyncStructure? = entries.firstOrNull { it.syncTypeID == id }
    }
}
