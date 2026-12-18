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
        assertEquals(expected, SyncStructure.entries.map { it.syncTypeID }.sorted())
        for (s in SyncStructure.entries) {
            assertEquals(s, SyncStructure.fromSyncTypeID(s.syncTypeID))
            assertNull(ElementKind.fromSyncTypeID(s.syncTypeID))
        }
        for (id in listOf("", "libreta.stroke.v1", "libreta.page.v2", "lienzo.root.v1")) {
            assertNull(SyncStructure.fromSyncTypeID(id))
        }
    }
}
