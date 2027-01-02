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

    /** The type of this record when it carries [paper]. */
    fun syncTypeID(paper: PaperTemplate): String = when {
        !paper.isSecondGeneration -> syncTypeID
        this == NOTEBOOK -> NEW_PAPER_NOTEBOOK_SYNC_TYPE_ID
        this == PAGE -> NEW_PAPER_PAGE_SYNC_TYPE_ID
        else -> syncTypeID
    }

    companion object {
        /**
         * Notebooks (default paper) and pages whose paper is a second-generation template: versions that cannot draw it
         * refuse the document and ask for an update.
         */
        const val NEW_PAPER_NOTEBOOK_SYNC_TYPE_ID = "libreta.notebook.v2"
        const val NEW_PAPER_PAGE_SYNC_TYPE_ID = "libreta.page.v2"

        val allSyncTypeIDs: List<String>
            get() = entries.map { it.syncTypeID } + NEW_PAPER_NOTEBOOK_SYNC_TYPE_ID + NEW_PAPER_PAGE_SYNC_TYPE_ID

        fun fromSyncTypeID(id: String): SyncStructure? = when (id) {
            NEW_PAPER_NOTEBOOK_SYNC_TYPE_ID -> NOTEBOOK
            NEW_PAPER_PAGE_SYNC_TYPE_ID -> PAGE
            else -> entries.firstOrNull { it.syncTypeID == id }
        }
    }
}
