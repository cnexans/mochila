package dev.lienzo.app

import android.app.Application
import android.net.Uri
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lienzo.core.Actor
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.NewItem
import dev.lienzo.core.LienzoArchive
import dev.lienzo.core.addItem
import dev.lienzo.core.batches
import dev.lienzo.core.createBoard
import dev.lienzo.core.exportArchive
import dev.lienzo.core.readArchive
import dev.lienzo.core.writeArchive
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files
import kotlin.random.Random

/** Importing a `.lienzo` (the stage-1 way content reaches Android) through the app's view model. */
@RunWith(AndroidJUnit4::class)
class LibraryViewModelTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app = instrumentation.targetContext.applicationContext as Application
    private lateinit var dir: File
    private val owner = ViewModelStore()

    @Before
    fun setUp() {
        dir = Files.createTempDirectory(app.cacheDir.toPath(), "lienzo-vm-").toFile()
    }

    @After
    fun tearDown() {
        instrumentation.runOnMainSync { owner.clear() }
        dir.deleteRecursively()
    }

    private fun viewModel(): LibraryViewModel {
        val factory = viewModelFactory { initializer { LibraryViewModel(app, LibraryLocation(File(dir, "library"))) } }
        lateinit var vm: LibraryViewModel
        instrumentation.runOnMainSync { vm = ViewModelProvider(owner, factory)[LibraryViewModel::class.java] }
        return vm
    }

    private fun asset(name: String): Uri {
        val f = File(dir, name.substringAfterLast('/'))
        instrumentation.context.assets.open(name).use { input -> f.outputStream().use { input.copyTo(it) } }
        return Uri.fromFile(f)
    }

    @Test
    fun importsArchivesFromSwiftAndKotlin() = runBlocking {
        val vm = viewModel()
        // Requested before the library has finished opening: the import waits for it.
        vm.importArchive(asset("archives/swift-cli.lienzo"))
        vm.importArchive(asset("archives/kotlin-core.lienzo"))
        val state = withTimeoutOrNull(20_000) { vm.state.first { s -> s.boards.size == 4 } }
            ?: throw AssertionError("imports did not finish: ${vm.state.value}")
        val titles = state.boards.associate { it.path to it.itemCount }
        assertEquals(setOf("/Exportado desde Swift", "/Exportado desde Swift/Hija Swift", "/Exportado desde Kotlin", "/Exportado desde Kotlin/Hija Kotlin"), titles.keys)
        assertEquals(9, titles["/Exportado desde Kotlin"])
        assertEquals(1, titles["/Exportado desde Kotlin/Hija Kotlin"])
    }

    /**
     * Agent authorship of an import is on disk before the imported rows are visible to anyone: an export made as
     * soon as the boards show up (here, through another connection, as MacFixtureImportTest does) restores it, and
     * a process killed right after the commit keeps it. It used to be recorded after the commit, so such an export
     * came out with every entity by `user` (CA16, about one run in three under load).
     */
    @Test
    fun agentAuthorshipIsRecordedBeforeTheImportIsVisible() = runBlocking {
        val library = LibraryLocation(File(dir, "library"))
        val observer = LienzoStore(library)
        try {
            val fixture = asset("fixtures/mac-export.lienzo")
            val original = LienzoArchive.decode(File(fixture.path!!).readBytes())
            val agent = "agent:claude-code"
            val agentItems = original.items.count { it.updatedBy == agent }
            assertTrue(agentItems >= 2)
            val vm = viewModel()
            vm.importArchive(fixture)
            // The first moment the import's batch is visible to another connection.
            val deadline = System.currentTimeMillis() + 30_000
            var batch: dev.lienzo.core.Batch? = null
            while (batch == null) {
                if (System.currentTimeMillis() > deadline) throw AssertionError("import did not finish: ${vm.state.value.message}")
                batch = observer.batches(limit = 1).firstOrNull()?.takeIf { it.intent?.startsWith("importar") == true }
            }
            val onDisk = Provenance(File(library.root, Provenance.FILE_NAME))
            assertEquals(agentItems, onDisk.forBatch(batch.id).size)

            val root = observer.rootBoards().single()
            val reexported = vm.exportArchive(root.id)
            assertEquals(ArchiveNormalizer.normalize(original), ArchiveNormalizer.normalize(reexported))
            assertEquals(original.boards.count { it.updatedBy == agent }, reexported.boards.count { it.updatedBy == agent })
            assertEquals(original.connections.count { it.updatedBy == agent }, reexported.connections.count { it.updatedBy == agent })
            assertEquals(agentItems, reexported.items.count { it.updatedBy == agent })
        } finally {
            observer.close()
        }
    }

    /**
     * A view model cleared (activity finished, test torn down) while its reads and writes are still running on IO
     * threads: the store used to be closed under them, and the "connection is closed" error thrown in a cancelled
     * coroutine took the whole process down. The store now closes once that work is done.
     */
    @Test
    fun clearingWhileWorkIsRunningDoesNotCrash() = runBlocking {
        val seed = LienzoStore(LibraryLocation(File(dir, "library")))
        val boardId = seed.write(Actor.USER, "seed") { it.createBoard("Tablero").board.id }.value
        seed.close()
        repeat(15) { round ->
            val store = ViewModelStore()
            val factory = viewModelFactory { initializer { LibraryViewModel(app, LibraryLocation(File(dir, "library"))) } }
            lateinit var vm: LibraryViewModel
            instrumentation.runOnMainSync { vm = ViewModelProvider(store, factory)[LibraryViewModel::class.java] }
            if (round % 3 != 0) withTimeoutOrNull(10_000) { vm.state.first { !it.loading } }
            instrumentation.runOnMainSync {
                repeat(20) { i ->
                    vm.openBoard(boardId)
                    vm.addNoteNear("Nota $round-$i", i * 10.0, 0.0)
                }
                store.clear()
            }
        }
        // Whatever was still running has finished on an open store; the process is alive and the library sound.
        Thread.sleep(2_000)
        val check = LienzoStore(LibraryLocation(File(dir, "library")))
        try {
            assertEquals("ok", check.integrityCheck())
        } finally {
            check.close()
        }
    }

    @Test
    fun invalidFilesReportAnError() = runBlocking {
        val vm = viewModel()
        val bad = File(dir, "bad.lienzo").apply { writeText("{\"format\":\"other\"}") }
        vm.importArchive(Uri.fromFile(bad))
        val state = withTimeoutOrNull(20_000) { vm.state.first { it.message != null } }
            ?: throw AssertionError("no error reported: ${vm.state.value}")
        // Spanish, never the core's English message ("unexpected format 'other'").
        assertEquals(app.getString(R.string.import_failed, "no es un archivo .lienzo válido"), state.message)
        assertTrue(state.boards.isEmpty())
    }

    /**
     * A board of 32 photos of 2 MB (an 85 MB `.lienzo`, as the Mac exports one with phone photos) imports and
     * exports on the phone's app heap: the archive is streamed, never held in memory (it used to crash the app
     * with OutOfMemoryError on import and fail on export).
     */
    @Test
    fun archiveWithManyPhotosImportsAndExportsWithoutRunningOutOfMemory() = runBlocking {
        val photos = 32
        val photoSize = 2 * 1024 * 1024
        val source = LienzoStore(File(dir, "source"))
        val ids = LinkedHashSet<String>()
        val rootId = source.write(Actor.USER, "fotos") { w ->
            val board = w.createBoard("Viaje con fotos").board
            val random = Random(16)
            repeat(photos) { k ->
                val png = TestLibrary.png(64, 48)
                val bytes = random.nextBytes(photoSize)
                png.copyInto(bytes, endIndex = 33) // signature + IHDR: an image/png of 64×48
                val a = source.importAsset(bytes, "foto-$k.png")
                ids += a.id
                w.addItem(board.id, NewItem.image(a.id, "Foto $k"))
            }
            board.id
        }.value
        val archive = File(dir, "Viaje con fotos.lienzo")
        archive.outputStream().use { source.writeArchive(source.exportArchive(rootId, includeAssetData = false), it) }
        source.close()
        val heap = Runtime.getRuntime().maxMemory()
        assertTrue("archive ${archive.length()} B", archive.length() > 80L * 1024 * 1024)

        val vm = viewModel()
        vm.importArchive(Uri.fromFile(archive))
        val state = withTimeoutOrNull(180_000) { vm.state.first { s -> s.boards.size == 1 && s.board?.items?.size == photos } }
            ?: throw AssertionError("import did not finish: ${vm.state.value.message}")
        val imported = state.board!!
        assertEquals(ids, imported.items.mapNotNull { it.content.assetId }.toSet())
        for (id in ids) assertEquals(photoSize.toLong(), imported.assetFiles.getValue(id).length())
        assertTrue(File(dir, "library/.staging").list().isNullOrEmpty())

        // Export goes back out the same way (share sheet file in the cache).
        val exported = vm.exportToCache(imported.board.id)
        assertTrue("export ${exported.length()} B, heap $heap B", exported.length() > 80L * 1024 * 1024)
        val check = LienzoStore(File(dir, "check"))
        try {
            exported.inputStream().use { input ->
                check.readArchive(input).use { staged ->
                    assertEquals(photos, staged.archive.assets.size)
                    assertEquals(ids, staged.archive.assets.map { it.staged!!.sha256 }.toSet())
                }
            }
        } finally {
            check.close()
        }
    }
}
