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
}
