@file:OptIn(LibretaSyncApi::class)

package dev.libreta.core

import dev.libreta.core.conformance.Conformance
import dev.libreta.core.conformance.ManualClock
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** Schema v3 change tracking (M10); Swift twin `SyncTrackingTests`. */
class SyncTrackingTest {
    private lateinit var home: File
    private lateinit var store: LibretaStore
    private val clock = ManualClock()
    private var since = 0L

    @Before
    fun setUp() {
        JvmImageCodec.install()
        home = Files.createTempDirectory("libreta-sync-tracking").toFile()
        store = LibretaStore(home, clock.clock)
    }

    @After
    fun tearDown() {
        store.close()
        home.deleteRecursively()
    }

    private fun dirty(s: LibretaStore = store): Set<String> {
        val c = s.syncChanges(since)
        since = c.generation
        return c.documents.map { "${it.kind.raw}:${it.nativeId}" }.toSet()
    }

    private fun nb(id: String) = "notebook:$id"
    private fun fd(id: String) = "folder:$id"

    private fun enable() {
        store.enableSyncTracking()
        dirty()
    }

    private fun stroke() = ElementContent.stroke(
        StrokeStyle(InkTool.BALLPOINT, "#1C1C1EFF", 2.0),
        (0..10).map { StrokePoint(10.0 + it * 10, 10.0, 0.5, time = it * 8.0) },
    )

    private fun count(sql: String) = store.db.scalarInt(sql)

    @Test
    fun schemaVersionIsThree() {
        assertEquals(3, store.schemaVersion)
        assertFalse(store.isSyncTrackingEnabled)
    }

    @Test
    fun disabledTrackingMarksNothing() {
        val f = store.createFolder("Carpeta")
        val n = store.createNotebook("Apuntes", folderId = f.id)
        val p = store.pages(n.id)[0]
        val e = store.addElement(stroke(), p.id)
        store.updateElements(listOf(e.copy(zKey = SortKey.between(e.zKey, null))))
        val p2 = store.addPage(n.id)
        store.deletePages(listOf(p2.id))
        store.removeElements(listOf(e.id))
        store.duplicateNotebook(n.id)
        val archive = store.exportNotebook(n.id)
        store.importNotebook(archive)
        store.openArchive(archive)
        store.trashNotebook(n.id)
        store.trashFolder(f.id)
        store.runMaintenance()
        assertEquals(0, count("SELECT COUNT(*) FROM sync_dirty"))
        assertEquals(0L, store.syncGeneration())
        assertEquals(emptySet<String>(), dirty())
    }

    @Test
    fun enableMarksEveryDocumentAsBaseline() {
        val f = store.createFolder("Carpeta")
        val n = store.createNotebook("Apuntes", folderId = f.id)
        val t = store.createNotebook(title = "Papelera")
        store.trashNotebook(t.id)
        store.enableSyncTracking()
        assertTrue(store.isSyncTrackingEnabled)
        assertEquals(setOf(fd(f.id), nb(n.id), nb(t.id)), dirty())
        assertEquals(1L, store.syncGeneration())
        assertEquals(emptySet<String>(), dirty())
    }

    @Test
    fun folderMutationsMarkTheFolder() {
        enable()
        val f = store.createFolder("A")
        assertEquals(setOf(fd(f.id)), dirty())
        store.renameFolder(f.id, "B")
        assertEquals(setOf(fd(f.id)), dirty())
        val g = store.createFolder("G")
        dirty()
        store.moveFolder(f.id, g.id)
        assertEquals(setOf(fd(f.id)), dirty())
        val n = store.createNotebook("N", folderId = f.id)
        dirty()
        store.trashFolder(g.id)
        assertEquals(setOf(fd(g.id), fd(f.id), nb(n.id)), dirty())
        store.deleteFolderForever(g.id)
        assertEquals(setOf(fd(g.id), fd(f.id), nb(n.id)), dirty())
    }

    @Test
    fun notebookMutationsMarkTheNotebook() {
        enable()
        val n = store.createNotebook(title = "Apuntes")
        assertEquals(setOf(nb(n.id)), dirty())
        store.renameNotebook(n.id, "Otro")
        assertEquals(setOf(nb(n.id)), dirty())
        store.setFavorite(n.id, true)
        assertEquals(setOf(nb(n.id)), dirty())
        val copy = store.duplicateNotebook(n.id)
        assertEquals(setOf(nb(copy.id)), dirty())
        store.trashNotebook(n.id)
        assertEquals(setOf(nb(n.id)), dirty())
        store.restoreNotebook(n.id)
        assertEquals(setOf(nb(n.id)), dirty())
        store.trashNotebook(copy.id)
        dirty()
        store.deleteNotebookForever(copy.id)
        assertEquals(setOf(nb(copy.id)), dirty())
        store.purgeNotebook(n.id)
        assertEquals(setOf(nb(n.id)), dirty())
    }

    @Test
    fun markOpenedMarksNothing() {
        val n = store.createNotebook(title = "Apuntes")
        enable()
        val g = store.syncGeneration()
        store.markOpened(n.id, store.pages(n.id)[0].id)
        assertEquals(emptySet<String>(), dirty())
        assertEquals(g, store.syncGeneration())
    }

    @Test
    fun pageMutationsMarkTheNotebook() {
        val n = store.createNotebook(title = "Apuntes")
        enable()
        val p1 = store.pages(n.id)[0]
        val p2 = store.addPage(n.id)
        assertEquals(setOf(nb(n.id)), dirty())
        store.movePages(listOf(p2.id), PagePosition.Start)
        assertEquals(setOf(nb(n.id)), dirty())
        store.deletePages(listOf(p2.id))
        assertEquals(setOf(nb(n.id)), dirty())
        store.restorePages(listOf(p2.id))
        assertEquals(setOf(nb(n.id)), dirty())
        val pdf = File(Conformance.root, "assets/two-pages.pdf").readBytes()
        val asset = store.storeAsset(pdf, "application/pdf", pageCount = 2)
        dirty()
        store.setBackground(PageBackground.Pdf(asset.id, 0), p1.id)
        assertEquals(setOf(nb(n.id)), dirty())
        store.deletePages(listOf(p2.id))
        dirty()
        store.deletePagesForever(listOf(p2.id))
        assertEquals(setOf(nb(n.id)), dirty())
        val p3 = store.addPage(n.id)
        dirty()
        store.purgePages(listOf(p3.id))
        assertEquals(setOf(nb(n.id)), dirty())
    }

    @Test
    fun elementMutationsMarkTheNotebook() {
        val n = store.createNotebook(title = "Apuntes")
        val p = store.pages(n.id)[0]
        enable()
        val e = store.addElement(stroke(), p.id)
        assertEquals(setOf(nb(n.id)), dirty())
        store.updateElements(listOf(e.copy(zKey = SortKey.between(e.zKey, null))))
        assertEquals(setOf(nb(n.id)), dirty())
        store.removeElements(listOf(e.id))
        assertEquals(setOf(nb(n.id)), dirty())
    }

    @Test
    fun maintenancePurgeMarksPurgedDocuments() {
        val n = store.createNotebook(title = "Apuntes")
        val keep = store.createNotebook(title = "Queda")
        val p = store.addPage(keep.id)
        store.deletePages(listOf(p.id))
        store.trashNotebook(n.id)
        enable()
        clock.advanceDays(31)
        store.runMaintenance()
        assertEquals(setOf(nb(n.id), nb(keep.id)), dirty())
    }

    @Test
    fun undoAndRedoMarkTheNotebook() {
        val n = store.createNotebook(title = "Apuntes")
        val p = store.pages(n.id)[0]
        val log = OperationLog(store, n.id)
        log.addElements(listOf(stroke()), p.id)
        enable()
        log.undo()
        assertEquals(setOf(nb(n.id)), dirty())
        log.redo()
        assertEquals(setOf(nb(n.id)), dirty())
    }

    @Test
    fun importAndReceiveMarkOnlyTheResult() {
        val src = store.createNotebook(title = "Fuente")
        val archive = store.exportNotebook(src.id)
        enable()
        val imported = store.importNotebook(archive)
        assertEquals(setOf(nb(imported.notebook.id)), dirty())
        val opened = store.openArchive(archive)
        assertEquals(setOf(nb(opened.notebook.id)), dirty())
    }

    @Test
    fun appendPagesStagingNotebookNetsOut() {
        val src = store.createNotebook(title = "Fuente")
        val target = store.createNotebook(title = "Destino")
        val archive = store.exportNotebook(src.id)
        enable()
        store.appendPages(archive, target.id)
        assertEquals(setOf(nb(target.id)), dirty())
        assertEquals(0, count("SELECT COUNT(*) FROM sync_dirty WHERE born = 1"))
    }

    @Test
    fun oneGenerationPerOuterWriteIncludingSavepoints() {
        enable()
        val g0 = store.syncGeneration()
        val n = store.createNotebook(title = "Apuntes")
        assertEquals(g0 + 1, store.syncGeneration())
        store.write {
            val f = store.createFolder("A")
            store.write {
                store.renameNotebook(n.id, "B")
                store.moveNotebook(n.id, f.id)
            }
            store.addPage(n.id)
        }
        assertEquals(g0 + 2, store.syncGeneration())
        assertEquals(1, store.db.query("SELECT DISTINCT generation FROM sync_dirty WHERE generation > ?", g0 + 1).size)
        try {
            store.write {
                store.renameNotebook(n.id, "C")
                throw LibretaException(LibretaErrorCode.INVALID, "fallo")
            }
            fail("expected failure")
        } catch (_: LibretaException) {
        }
        assertEquals(g0 + 2, store.syncGeneration())
    }

    @Test
    fun rawSqlPathsAreStampedAtTheNextRead() {
        val n = store.createNotebook(title = "Apuntes")
        enable()
        store.db.run("UPDATE notebooks SET title = 'raw' WHERE id = ?", n.id)
        assertEquals(setOf(nb(n.id)), dirty())
    }

    @Test
    fun disableStopsMarking() {
        enable()
        store.disableSyncTracking()
        store.createNotebook(title = "Apuntes")
        assertEquals(emptySet<String>(), dirty())
    }

    @Test
    fun trackingSurvivesReopen() {
        enable()
        val n = store.createNotebook(title = "Apuntes")
        LibretaStore(home, clock.clock).use { reopened ->
            assertTrue(reopened.isSyncTrackingEnabled)
            reopened.renameNotebook(n.id, "X")
            assertEquals(setOf(nb(n.id)), dirty(reopened))
        }
    }
}
