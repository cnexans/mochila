package dev.lienzo.app

import android.net.Uri
import android.util.Log
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lienzo.core.Actor
import dev.lienzo.core.ItemColor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.LienzoArchive
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * CA16, Android → Mac: content made through the app (notes, video, image from a picked file, column,
 * sub-board, ref, connection) is exported as the share sheet would send it. The archive is written to the
 * test's additional output (pulled by Gradle); `make e2e-android` then imports it with the Swift CLI into
 * a temp library and checks that the CLI's own re-export is identical (android/app/scripts/check-android-export.py).
 */
@RunWith(AndroidJUnit4::class)
class AndroidExportTest {
    @get:Rule(order = 0)
    val lib = TestLibrary()

    @get:Rule(order = 1)
    val compose = createAndroidComposeRule<MainActivity>()

    @Test
    fun exportMadeOnAndroidIsAValidCompleteArchive() {
        val vm = compose.activity.library
        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("empty")).fetchSemanticsNodes().isNotEmpty() }
        vm.createBoard("Hecho en Android")
        val root = lib.eventually(what = "board") { s -> s.rootBoards().firstOrNull() }
        compose.waitUntil(10_000) { vm.state.value.board?.board?.id == root.id }

        vm.addNoteNear("# Plan\n- [ ] probar en la Mac\nVer [[Detalles]]", 0.0, 0.0)
        vm.addLink("https://www.youtube.com/watch?v=dQw4w9WgXcQ", 400.0, 0.0, "Demo")
        vm.addImages(listOf(Uri.fromFile(TestLibrary.pngFile("export.png", 120, 60))), 0.0, 400.0)
        vm.addColumn("Pendientes", 800.0, 0.0)
        vm.addChildBoard("Detalles", 800.0, 400.0)
        val note = lib.eventually(what = "cards") { s ->
            val items = s.items(root.id)
            if (items.size == 5) items.first { it.kind == ItemKind.NOTE } else null
        }
        val video = lib.items(root.id).first { it.kind == ItemKind.VIDEO }
        val column = lib.items(root.id).first { it.kind == ItemKind.COLUMN }
        val child = lib.eventually(what = "child board") { s -> s.children(root.id).firstOrNull() }
        vm.connect(note.id, video.id, "ver")
        vm.setColor(listOf(note.id), ItemColor.YELLOW)
        vm.moveIntoColumn(video.id, column.id, null)
        vm.openBoard(child.id)
        compose.waitUntil(10_000) { vm.state.value.board?.board?.id == child.id }
        vm.addNoteNear("Dentro del sub-tablero", 0.0, 0.0)
        vm.addRef(root.id, note.id, 300.0, 0.0)
        lib.eventually(what = "child cards") { s -> s.items(child.id).takeIf { it.size == 2 } }
        lib.eventually(what = "connection") { s -> s.connections(root.id).firstOrNull() }
        lib.eventually(what = "column") { s -> s.item(video.id)?.takeIf { it.parentItemId == column.id } }

        val file = runBlocking { vm.exportToCache(root.id) }
        assertEquals("Hecho en Android.lienzo", file.name)
        val archive = LienzoArchive.decode(file.readBytes())
        assertEquals(2, archive.boards.size)
        assertEquals(7, archive.items.size)
        assertEquals(1, archive.connections.size)
        assertEquals(1, archive.assets.size)
        assertTrue(archive.assets.single().data!!.isNotEmpty())
        assertTrue(archive.items.all { it.updatedBy == Actor.USER })

        val out = InstrumentationRegistry.getArguments().getString("additionalTestOutputDir")
        if (out != null) {
            val dir = File(out).apply { mkdirs() }
            file.copyTo(File(dir, "android-export.lienzo"), overwrite = true)
            Log.i("AndroidExportTest", "wrote ${File(dir, "android-export.lienzo")}")
        }
    }
}
