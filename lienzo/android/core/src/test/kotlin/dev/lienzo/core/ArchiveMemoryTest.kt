package dev.lienzo.core

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import kotlin.random.Random

/**
 * A `.lienzo` larger than the whole heap exports and imports (streamed, not decoded in memory). Runs in its
 * own JVM with a small heap (`:core:boundedHeapTest`, part of `:core:test`), like a phone's app heap.
 */
class ArchiveMemoryTest {
    private lateinit var home: File

    @Before
    fun open() {
        home = Files.createTempDirectory("lienzo-memory-test-").toFile()
    }

    @After
    fun close() {
        home.deleteRecursively()
    }

    @Test
    fun archiveLargerThanTheHeapRoundTrips() {
        val heap = Runtime.getRuntime().maxMemory()
        val photos = 24
        val photoSize = 4 * 1024 * 1024
        val source = LienzoStore(File(home, "source"))
        val ids = ArrayList<String>()
        val root = source.write(Actor.USER) { w ->
            val board = w.createBoard("Fotos").board
            val random = Random(7)
            repeat(photos) { k ->
                val bytes = random.nextBytes(photoSize)
                // A real PNG header, so the asset is an image with a size.
                TINY_PNG.copyInto(bytes)
                val a = source.importAsset(bytes, "foto-$k.png")
                ids += a.id
                w.addItem(board.id, NewItem.image(a.id, "Foto $k"))
            }
            board.id
        }.value
        val file = File(home, "fotos.lienzo")
        file.outputStream().use { source.writeArchive(source.exportArchive(root, includeAssetData = false), it) }
        source.close()
        assertTrue("archive ${file.length()} B must exceed the heap ($heap B)", file.length() > heap)

        val target = LienzoStore(File(home, "target"))
        try {
            val result = file.inputStream().use { input ->
                target.readArchive(input).use { staged -> target.write(Actor.USER) { it.importArchive(staged.archive, null) }.value }
            }
            assertEquals(photos, result.assetCount)
            val images = target.items(result.rootBoardId).filter { it.kind == ItemKind.IMAGE }
            assertEquals(photos, images.size)
            assertEquals(ids.toSet(), images.mapNotNull { it.content.assetId }.toSet())
            for (id in ids) {
                val a = target.asset(id)!!
                assertEquals(photoSize, a.size)
                assertEquals("image/png", a.mime)
                assertEquals(photoSize.toLong(), target.assetFile(id).length())
            }
            assertTrue(target.location.stagingDir.list().isNullOrEmpty())
        } finally {
            target.close()
        }
    }

    private companion object {
        /** PNG signature + IHDR of a 1200×800 image. */
        val TINY_PNG = byteArrayOf(
            0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52,
            0, 0, 0x04, 0xB0.toByte(), 0, 0, 0x03, 0x20, 8, 2, 0, 0, 0,
        )
    }
}
