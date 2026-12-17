package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncIds
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncSelectionItem
import dev.mochila.sync.SyncSqlConnection
import dev.mochila.sync.SyncStoredRevision
import dev.mochila.sync.digest
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Swift twin: `CapacityDeltaTests`. */
class CapacityDeltaTest {
    @Test
    fun expandingAGrantCountsOnlyTheNewDocuments() {
        val root = Files.createTempDirectory("delta").toFile()
        try {
            val store = SqlSyncStore(SyncSqlConnection.open(root.resolve("s.sqlite").path)).apply { enable(SyncIds.label("installation:x")) }
            val peer = Sha256Hex.digest("peer".toByteArray())
            val library = SyncIds.label("library")
            val pdf = SyncIds.label("pdf")
            val notebook = SyncIds.label("notebook")
            val stale = SyncIds.label("stale")
            val digest = Sha256Hex.digest("m".toByteArray())
            for ((doc, rev, ack) in listOf(Triple(pdf, "r1", "r1"), Triple(stale, "r2", "r1"))) {
                store.saveRevision(SyncStoredRevision(doc, SyncIds.label(rev), emptyList(), digest, SyncHeadKind.UPDATE, SyncIds.label("a")))
                store.setHead(doc, SyncIds.label(rev))
                store.setAcknowledgedHead(peer, doc, SyncIds.label(ack))
            }
            val inSync = SyncController.inSync(store, peer)
            assertTrue(inSync(pdf))
            assertFalse(inSync(stale))
            assertFalse(inSync(notebook))
            val tree = listOf(
                SyncSelectionItem(library, SyncRootKind.LIBRARY, "Biblioteca", null, 0, true),
                SyncSelectionItem(pdf, SyncRootKind.DOCUMENT, "PDF", library, 20_000_000, true),
                SyncSelectionItem(stale, SyncRootKind.DOCUMENT, "Editado", library, 3_000_000, true),
                SyncSelectionItem(notebook, SyncRootKind.DOCUMENT, "E2E Conflicto", library, 1_000_000, true),
            )
            assertEquals(24_000_000L, SyncController.coveredBytes(tree))
            assertEquals(4_000_000L, SyncController.coveredBytes(tree, inSync))
            val offer = listOf(
                SyncSelectionItem(pdf, SyncRootKind.DOCUMENT, "PDF", null, 20_000_000, true),
                SyncSelectionItem(notebook, SyncRootKind.DOCUMENT, "E2E Conflicto", null, 1_000_000, true),
                SyncSelectionItem(SyncIds.label("folder"), SyncRootKind.FOLDER, "Carpeta", null, 5_000_000, true),
            )
            assertEquals(6_000_000L, SyncController.coveredBytes(offer, inSync))
        } finally {
            root.deleteRecursively()
        }
    }
}
