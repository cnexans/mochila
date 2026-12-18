@file:OptIn(LibretaSyncApi::class)

package dev.libreta.core

import dev.libreta.core.conformance.Conformance
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import kotlin.random.Random

/**
 * Received sync assets are hashed and parsed from their staging file, never read whole into the heap (fix round 2): a
 * PDF background may be larger than an Android heap, and an OutOfMemoryError must never pass for a sha256 mismatch.
 */
class SyncIncomingAssetTest {
    private lateinit var home: File
    private lateinit var store: LibretaStore

    @Before
    fun setUp() {
        home = Files.createTempDirectory("libreta-sync-assets").toFile()
        store = LibretaStore(home)
    }

    @After
    fun tearDown() {
        store.close()
        home.deleteRecursively()
    }

    private fun staged(bytes: ByteArray): File =
        File(store.syncStagingDir, "in-" + Random.nextLong().toULong()).also { it.parentFile.mkdirs(); it.writeBytes(bytes) }

    @Test
    fun fileHashIsChunkedAndMatchesTheBytes() {
        val bytes = Random(7).nextBytes((5 shl 20) / 2 + 13) // 2.5 MiB + 13: several chunks and a partial one
        assertEquals(AssetInspector.sha256(bytes), AssetInspector.sha256(staged(bytes)))
        assertEquals(AssetInspector.sha256(ByteArray(0)), AssetInspector.sha256(staged(ByteArray(0))))
    }

    @Test
    fun aReceivedPdfIsStoredFromItsFileWithItsPageCount() {
        val bytes = File(Conformance.root, "pdf/files/latin.pdf").readBytes()
        val id = AssetInspector.sha256(bytes)
        val file = staged(bytes)
        store.syncStoreIncomingAssets(listOf(SyncIncomingAsset(id, "application/pdf", file)))
        val asset = store.asset(id) ?: return fail("not stored")
        assertEquals(AssetInspector.pdfPageCount(bytes), asset.pageCount)
        assertEquals(bytes.size.toLong(), asset.byteSize)
        assertTrue("linked into the library", store.assetFile(id).isFile)
        // The staged file stays until the engine's commit removes it, so a rolled-back write can be retried.
        assertTrue("still staged", file.exists())
    }

    @Test
    fun aMismatchIsInvalidAndAnUnreadableFileIsAnIoError() {
        val bytes = File(Conformance.root, "pdf/files/latin.pdf").readBytes()
        val id = AssetInspector.sha256(bytes)
        val tampered = bytes.copyOf().also { it[it.size / 2] = (it[it.size / 2] + 1).toByte() }
        try {
            store.syncStoreIncomingAssets(listOf(SyncIncomingAsset(id, "application/pdf", staged(tampered))))
            fail("expected a mismatch")
        } catch (e: LibretaException) {
            assertEquals(LibretaErrorCode.INVALID, e.code)
        }
        try {
            store.syncStoreIncomingAssets(listOf(SyncIncomingAsset(id, "application/pdf", File(store.syncStagingDir, "missing"))))
            fail("expected an io error")
        } catch (e: LibretaException) {
            assertEquals("a read failure is not a hash mismatch", LibretaErrorCode.IO, e.code)
        }
        assertEquals(null, store.asset(id))
    }
}
