package dev.lienzo.core

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SyncTypesTest {
    @Test
    fun wireTypes() {
        val expected = File(System.getProperty("lienzo.conformance.dir"), "sync-types.txt").readLines()
        assertEquals(expected, ItemKind.entries.map { it.syncTypeID }.sorted())
        for (kind in ItemKind.entries) {
            assertEquals(kind, ItemKind.fromSyncTypeID(kind.syncTypeID))
        }
        for (id in listOf("", "lienzo.unknown.v1", "lienzo.image.v2", "libreta.image.v1")) {
            assertNull(ItemKind.fromSyncTypeID(id))
        }
    }

    @Test
    fun structuralTypes() {
        val expected = File(System.getProperty("lienzo.conformance.dir"), "sync-structural-types.txt").readLines()
        assertEquals(expected, SyncStructuralType.entries.map { it.syncTypeID }.sorted())
        for (t in SyncStructuralType.entries) assertEquals(t, SyncStructuralType.fromSyncTypeID(t.syncTypeID))
        assertEquals(emptySet<String>(), expected.toSet().intersect(ItemKind.entries.map { it.syncTypeID }.toSet()))
        for (id in listOf("lienzo.board.v1", "lienzo.root.v2", "libreta.folder.v1")) assertNull(SyncStructuralType.fromSyncTypeID(id))
    }
}
