package dev.libreta.core

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SyncTypesTest {
    @Test
    fun wireTypes() {
        val expected = File(System.getProperty("libreta.conformance.dir"), "sync-types.txt").readLines()
        assertEquals(expected, ElementKind.entries.map { it.syncTypeID }.sorted())
        for (kind in ElementKind.entries) {
            assertEquals(kind, ElementKind.fromSyncTypeID(kind.syncTypeID))
        }
        for (id in listOf("", "libreta.unknown.v1", "libreta.image.v2", "lienzo.image.v1")) {
            assertNull(ElementKind.fromSyncTypeID(id))
        }
    }

    @Test
    fun structuralTypes() {
        val expected = File(System.getProperty("libreta.conformance.dir"), "sync-structural-types.txt").readLines()
        assertEquals(expected, SyncStructure.allSyncTypeIDs.sorted())
        for (s in SyncStructure.entries) {
            assertEquals(s, SyncStructure.fromSyncTypeID(s.syncTypeID))
            assertNull(ElementKind.fromSyncTypeID(s.syncTypeID))
        }
        for (id in listOf("", "libreta.stroke.v1", "libreta.page.v3", "libreta.folder.v2", "lienzo.root.v1")) {
            assertNull(SyncStructure.fromSyncTypeID(id))
        }
        for (t in PaperTemplate.entries) {
            assertEquals(if (t.isSecondGeneration) "libreta.page.v2" else "libreta.page.v1", SyncStructure.PAGE.syncTypeID(t))
            assertEquals(if (t.isSecondGeneration) "libreta.notebook.v2" else "libreta.notebook.v1", SyncStructure.NOTEBOOK.syncTypeID(t))
        }
        assertEquals(SyncStructure.PAGE, SyncStructure.fromSyncTypeID("libreta.page.v2"))
        assertEquals(SyncStructure.NOTEBOOK, SyncStructure.fromSyncTypeID("libreta.notebook.v2"))
        assertEquals(6, PaperTemplate.entries.count { it.isSecondGeneration })
    }

    @Test
    fun pickerGroupsHoldEveryTemplateOnce() {
        assertEquals(PaperTemplate.entries.sorted(), PaperGroup.entries.flatMap { it.templates }.sorted())
    }
}
