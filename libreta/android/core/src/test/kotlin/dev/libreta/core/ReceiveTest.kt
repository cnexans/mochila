package dev.libreta.core

import dev.libreta.core.conformance.Conformance
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors

/**
 * docs/SPEC.md «Receiving notes from Lecturas» on the Kotlin core (Swift `ReceiveTests`): row images of existing
 * content, nothing written on skips and errors, two connections receiving at once, a pre-migration library, and the
 * packages Lecturas' own writer produces. The scenario itself is pinned by `conformance/scenarios/receive.json`.
 */
class ReceiveTest {
    private val temps = ArrayList<File>()
    private fun temp(prefix: String): File = Files.createTempDirectory(prefix).toFile().also { temps.add(it) }

    @After
    fun cleanup() {
        temps.forEach { it.deleteRecursively() }
    }

    private val root: File get() = Conformance.root
    private fun archive(name: String) = File(root, "archives/$name")

    /** Every row of the library's tables plus the asset files. */
    private fun image(store: LibretaStore, home: File): List<String> {
        val out = ArrayList<String>()
        for (t in listOf("folders", "notebooks", "pages", "elements", "assets", "search_docs", "notebook_links", "received_items")) {
            for (r in store.db.query("SELECT * FROM $t ORDER BY rowid")) {
                out += t + ":" + describe(r)
            }
        }
        val assets = File(home, "assets")
        out += assets.walkTopDown().filter { it.isFile }.map { "file:" + it.relativeTo(assets).path }.sorted()
        return out
    }

    private fun pageRows(store: LibretaStore, notebookId: String): Map<String, String> = store.db.query(
        """
        SELECT p.*, (SELECT group_concat(e.id || '|' || e.z_key || '|' || e.data_json || '|' || hex(IFNULL(e.stroke_blob, ''))
                                         || '|' || e.updated_at, ';') FROM elements e WHERE e.page_id = p.id) AS els
        FROM pages p WHERE p.notebook_id = ? ORDER BY p.id
        """.trimIndent(),
        notebookId,
    ).associate { r -> r.string("id")!! to describe(r) }

    private fun describe(r: SqlRow): String = r.columns.entries.sortedBy { it.value }.joinToString(",") { (k, i) ->
        when (val v = r.values[i]) {
            is SqlValue.BlobV -> "$k=blob:${v.v.joinToString("") { b -> "%02x".format(b) }}"
            SqlValue.Null -> "$k=null"
            else -> "$k=$v"
        }
    }

    private fun png(w: Int, h: Int): ByteArray {
        val img = java.awt.image.BufferedImage(w, h, java.awt.image.BufferedImage.TYPE_INT_RGB)
        for (y in 0 until h) for (x in 0 until w) img.setRGB(x, y, (x * 31 + y) and 0xFFFFFF)
        val out = java.io.ByteArrayOutputStream()
        assertTrue(javax.imageio.ImageIO.write(img, "png", out))
        return out.toByteArray()
    }

    /** A re-send whose already-received item now carries another image leaves no unreferenced asset (Swift twin). */
    @Test
    fun skippedItemsLeaveNoOrphanAssets() {
        LibretaStore(temp("libreta-sender-")).use { sender ->
            LibretaStore(temp("libreta-receive-")).use { store ->
                val n = sender.createNotebook("Origen")
                val p1 = sender.pages(n.id)[0]
                val a1 = sender.importImage(png(40, 30))
                val e = sender.addElements(listOf(ElementContent.Image(ImageData(Rect(10.0, 10.0, 40.0, 30.0), assetId = a1.id))), p1.id)
                fun append(items: List<Pair<String, String>>) =
                    ArchiveAppend("prueba:libro", "Notas — Libro", "Prueba", items.map { ArchiveAppend.Item(it.first, it.second) })
                store.receiveArchive(sender.exportPages(n.id, listOf(p1.id), append(listOf(p1.id to "k1"))))
                val a2 = sender.importImage(png(60, 20))
                sender.replaceElements(e.map { it.id }, listOf(ElementContent.Image(ImageData(Rect(10.0, 10.0, 60.0, 20.0), assetId = a2.id))), p1.id)
                val p2 = sender.addPage(n.id)
                sender.addElements(listOf(ElementContent.Text(TextData(Rect(50.0, 50.0, 200.0, 60.0), "nueva"))), p2.id)
                val r = store.receiveArchive(sender.exportPages(n.id, listOf(p1.id, p2.id), append(listOf(p1.id to "k1", p2.id to "k2"))))
                assertEquals(1, r.skippedCount)
                assertEquals(1, r.appendedPageIds.size)
                val rows = store.db.query("SELECT id FROM assets").mapNotNull { it.string("id") }.toSet()
                assertEquals(store.referencedAssetIds(), rows)
                assertEquals(1, rows.size)
            }
        }
    }

    @Test
    fun appendKeepsExistingRowsAndGoesLast() {
        LibretaStore(temp("libreta-receive-")).use { store ->
            val first = store.receiveArchive(archive("lecturas-a.libreta"))
            assertTrue(first.created)
            assertEquals("Notas — Física universitaria, vol. 2", first.notebook.title)
            val nb = first.notebook.id
            val mine = store.addPage(nb, PagePosition.End)
            store.addElements(listOf(ElementContent.Text(TextData(Rect(50.0, 50.0, 200.0, 60.0), "mía"))), mine.id)
            val trashed = store.addPage(nb, PagePosition.End)
            store.deletePages(listOf(trashed.id))
            val before = pageRows(store, nb)
            val second = store.receiveArchive(archive("lecturas-b.libreta"))
            assertEquals(nb, second.notebook.id)
            assertEquals(1, second.skippedCount)
            assertEquals(2, second.appendedPageIds.size)
            val after = pageRows(store, nb)
            assertEquals(before, after.filterKeys { it !in second.appendedPageIds })
            assertEquals(before.size + 2, after.size)
            assertEquals(first.appendedPageIds + mine.id + second.appendedPageIds, store.pages(nb).map { it.id })
            store.restorePages(listOf(trashed.id))
            assertEquals(first.appendedPageIds + listOf(mine.id, trashed.id) + second.appendedPageIds, store.pages(nb).map { it.id })
            assertEquals("ok", store.integrityCheck())
        }
    }

    @Test
    fun resendAndMalformedWriteNothing() {
        val home = temp("libreta-receive-")
        LibretaStore(home).use { store ->
            val first = store.receiveArchive(archive("lecturas-a.libreta"))
            store.collectGarbage()
            val image = image(store, home)
            val again = store.receiveArchive(archive("lecturas-a.libreta"))
            assertEquals(emptyList<String>(), again.appendedPageIds)
            assertEquals(2, again.skippedCount)
            assertFalse(again.created)
            assertEquals(first.notebook.id, again.notebook.id)
            assertEquals("Ya estaban en «Notas — Física universitaria, vol. 2»: 2 páginas de Lecturas", again.message)
            assertEquals(image, image(store, home))
            // A malformed append (the package also carries a PDF): refused before anything is stored.
            val root = JsonValue.parse(archive("lecturas-page.libreta").readBytes()).objectValue!!
            val append = root.getValue("append").objectValue!! + ("notebookKey" to "clave con espacios".json)
            val bad = CanonicalJson.bytes(JsonValue.Obj(root + ("append" to JsonValue.Obj(append))))
            try {
                store.receiveArchive(bad)
                fail("malformed append accepted")
            } catch (e: LibretaException) {
                assertEquals("El archivo .libreta no es válido: append.notebookKey no es válido", e.message)
            }
            assertEquals(image, image(store, home))
        }
    }

    @Test
    fun dispatch() {
        LibretaStore(temp("libreta-receive-")).use { store ->
            val plain = store.openArchive(archive("basic.libreta"))
            assertTrue(plain is ArchiveOpenResult.Imported)
            assertNull(plain.receive)
            try {
                store.receiveArchive(archive("basic.libreta"))
                fail("a file without append was received")
            } catch (e: LibretaException) {
                assertEquals("El archivo .libreta no es válido: falta append", e.message)
            }
            val asNew = store.importNotebook(archive("lecturas-a.libreta"))
            assertEquals(emptyList<NotebookLink>(), store.notebookLinks())
            val received = store.openArchive(archive("lecturas-a.libreta"))
            assertEquals(true, received.receive?.created)
            assertNotEquals(asNew.notebook.id, received.notebook.id)
            assertNull(JsonValue.parse(store.exportNotebook(received.notebook.id))["append"])
        }
    }

    /** Two connections receive the same new key at once: one creates, the other appends nothing. */
    @Test
    fun concurrentReceivesOfOneKey() {
        val home = temp("libreta-receive-")
        LibretaStore(home).use { a ->
            LibretaStore(home).use { b ->
                val start = CountDownLatch(1)
                val pool = Executors.newFixedThreadPool(2)
                val futures = listOf(a, b).map { s -> pool.submit<ArchiveReceiveResult> { start.await(); s.receiveArchive(archive("lecturas-a.libreta")) } }
                start.countDown()
                val results = futures.map { it.get() }
                pool.shutdown()
                assertEquals(1, results.count { it.created })
                assertEquals(1, results.map { it.notebook.id }.toSet().size)
                assertEquals(listOf(0, 2), results.map { it.appendedPageIds.size }.sorted())
                assertEquals(1, a.notebooks().size)
                assertEquals(2, a.receivedItems().size)
                assertEquals("ok", a.integrityCheck())
            }
        }
    }

    /** A library written before the migration (committed v1 database) opens, migrates and receives. */
    @Test
    fun migratesV1Library() {
        val home = temp("libreta-v1-")
        archive("library-v1.sqlite").copyTo(File(home, "libreta.sqlite"))
        LibretaStore(home).use { store ->
            assertEquals(Schema.migrations.size, store.schemaVersion)
            assertEquals(listOf("Cuaderno viejo"), store.notebooks().map { it.notebook.title })
            assertEquals(1, store.search("migración").size)
            assertEquals(emptyList<NotebookLink>(), store.notebookLinks())
            assertTrue(store.receiveArchive(archive("lecturas-a.libreta")).created)
            assertEquals("ok", store.integrityCheck())
            assertEquals(emptyList<String>(), store.foreignKeyCheck())
        }
    }

    @Test
    fun messages() {
        LibretaStore(temp("libreta-receive-")).use { store ->
            val n = store.createNotebook("Notas — X")
            fun m(created: Boolean, appended: Int, skipped: Int, source: String = "Lecturas") =
                ArchiveReceiveResult(n, created, List(appended) { "p" }, skipped, source).message
            assertEquals("Se creó «Notas — X» con 1 página de Lecturas", m(true, 1, 0))
            assertEquals("Se creó «Notas — X» con 3 páginas de Lecturas", m(true, 3, 0))
            assertEquals("Se agregó 1 página de Lecturas a «Notas — X»", m(false, 1, 2))
            assertEquals("Se agregaron 2 páginas de Lecturas a «Notas — X»", m(false, 2, 0))
            assertEquals("Ya estaban en «Notas — X»: 1 página de Lecturas", m(false, 0, 1))
            assertEquals("Ya estaban en «Notas — X»: 4 páginas de otra app", m(false, 0, 4, " \n "))
        }
    }

    /** Packages written by Lecturas' own writer (`../lecturas/conformance/notes/libreta`), when that checkout is there. */
    @Test
    fun lecturasWriterPackages() {
        val dir = File(root.parentFile.parentFile, "lecturas/conformance/notes/libreta")
        val sheets = File(dir, "sheets.libreta")
        val copy = File(dir, "copy.libreta")
        assumeTrue("Lecturas' package fixtures are not in this checkout", sheets.isFile && copy.isFile)
        LibretaStore(temp("libreta-receive-")).use { store ->
            val first = store.openArchive(sheets).receive!!
            assertTrue(first.created)
            assertEquals("Lecturas", first.source)
            val count = first.appendedPageIds.size
            assertTrue(count > 0)
            assertEquals(count, store.openArchive(sheets).receive!!.skippedCount)
            val forced = store.openArchive(copy).receive!!
            assertEquals(first.notebook.id, forced.notebook.id)
            assertEquals(1, forced.appendedPageIds.size)
            assertEquals(count + 1, store.pages(first.notebook.id).size)
        }
    }
}
