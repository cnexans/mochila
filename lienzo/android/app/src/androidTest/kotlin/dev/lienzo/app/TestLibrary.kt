package dev.lienzo.app

import android.os.SystemClock
import androidx.test.platform.app.InstrumentationRegistry
import dev.lienzo.core.Actor
import dev.lienzo.core.Board
import dev.lienzo.core.Connection
import dev.lienzo.core.Item
import dev.lienzo.core.Json
import dev.lienzo.core.JsonValue
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LienzoArchive
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.Writer
import dev.lienzo.core.jsonObject
import org.junit.rules.ExternalResource
import java.io.File
import java.nio.file.Files
import java.util.zip.CRC32
import java.util.zip.Deflater

/**
 * A throwaway library for one test: both activities are pointed at it ([LibraryConfig.overrideRoot]) and link
 * previews are off, so tests never touch the app's real library or the network. `seed` runs before the
 * activity starts, as the user (one batch).
 */
class TestLibrary(private val seed: (Writer) -> Unit = {}) : ExternalResource() {
    lateinit var dir: File
    lateinit var store: LienzoStore
    val location: LibraryLocation get() = LibraryLocation(File(dir, "library"))

    override fun before() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        dir = Files.createTempDirectory(context.cacheDir.toPath(), "lienzo-test-").toFile()
        LibraryConfig.overrideRoot = location.root
        LibraryConfig.networkEnabled = false
        store = LienzoStore(location)
        store.write(Actor.USER, "seed") { seed(it) }
    }

    override fun after() {
        store.close()
        LibraryConfig.overrideRoot = null
        LibraryConfig.networkEnabled = true
        LibraryConfig.previewerOverride = null
        LibraryConfig.activityResultsOverride = null
        dir.deleteRecursively()
    }

    /** Polls `check` (reading through the test's own connection) until it returns non-null. */
    fun <T : Any> eventually(timeoutMs: Long = 15_000, what: String = "condition", check: (LienzoStore) -> T?): T {
        val end = SystemClock.uptimeMillis() + timeoutMs
        var last: Throwable? = null
        while (SystemClock.uptimeMillis() < end) {
            try {
                check(store)?.let { return it }
            } catch (e: Throwable) {
                last = e
            }
            Thread.sleep(100)
        }
        throw AssertionError("timed out waiting for $what", last)
    }

    fun items(boardId: String): List<Item> = store.items(boardId)

    companion object {
        /** A small RGB PNG (gradient) written into the cache, for image cards. */
        fun pngFile(name: String = "foto.png", w: Int = 60, h: Int = 40): File {
            val context = InstrumentationRegistry.getInstrumentation().targetContext
            val f = File(context.cacheDir, name)
            f.writeBytes(png(w, h))
            return f
        }

        fun png(w: Int, h: Int): ByteArray {
            val raw = java.io.ByteArrayOutputStream()
            for (y in 0 until h) {
                raw.write(0)
                for (x in 0 until w) { raw.write(x * 255 / w); raw.write(y * 255 / h); raw.write(180) }
            }
            val deflater = Deflater()
            deflater.setInput(raw.toByteArray())
            deflater.finish()
            val buf = ByteArray(64 * 1024)
            val z = java.io.ByteArrayOutputStream()
            while (!deflater.finished()) z.write(buf, 0, deflater.deflate(buf))
            fun chunk(type: String, data: ByteArray): ByteArray {
                val out = java.io.ByteArrayOutputStream()
                val t = type.toByteArray()
                out.write(java.nio.ByteBuffer.allocate(4).putInt(data.size).array())
                out.write(t); out.write(data)
                val crc = CRC32().apply { update(t); update(data) }
                out.write(java.nio.ByteBuffer.allocate(4).putInt(crc.value.toInt()).array())
                return out.toByteArray()
            }
            val ihdr = java.nio.ByteBuffer.allocate(13).putInt(w).putInt(h).put(8).put(2).put(0).put(0).put(0).array()
            return byteArrayOf(0x89.toByte(), 'P'.code.toByte(), 'N'.code.toByte(), 'G'.code.toByte(), 13, 10, 26, 10) +
                chunk("IHDR", ihdr) + chunk("IDAT", z.toByteArray()) + chunk("IEND", ByteArray(0))
        }
    }
}

/**
 * Canonical form of an archive for "imports identically" checks: ids become tokens assigned in an
 * id-independent order (boards by path; cards by board, kind, position and content; connections by
 * endpoints and label), and per-library bookkeeping (timestamps, versions) is dropped. Authorship of boards,
 * cards and connections (`updatedBy`) is kept unless `withAuthors` is false.
 */
object ArchiveNormalizer {
    fun normalize(a: LienzoArchive, withAuthors: Boolean = true): String {
        val boardsById = a.boards.associateBy { it.id }
        fun path(b: Board): String = generateSequence(b) { it.parentId?.let(boardsById::get) }.toList().reversed().joinToString("/", "/") { it.title }
        val tokens = HashMap<String, String>()
        a.boards.sortedBy { path(it) }.forEachIndexed { i, b -> tokens[b.id] = "B$i" }
        fun stripped(i: Item) = Json.encode(i.content.copy(linkedBoardId = null, linkedItemId = null).toJson())
        val items = a.items.sortedWith(compareBy({ tokens[it.boardId] }, { it.kind.raw }, { it.x }, { it.y }, { stripped(it) }))
        items.forEachIndexed { i, it -> tokens[it.id] = "I$i" }
        val conns = a.connections.sortedWith(compareBy({ tokens[it.fromId] }, { tokens[it.toId] }, { it.label ?: "" }))
        conns.forEachIndexed { i, c -> tokens[c.id] = "C$i" }
        fun t(id: String?) = id?.let { tokens[it] ?: "?$it" }
        fun text(s: String?): String? {
            var out = s ?: return null
            for ((id, tok) in tokens) out = out.replace(id, tok)
            return out
        }
        val result = jsonObject(
            "root" to t(a.root),
            "boards" to a.boards.sortedBy { tokens[it.id] }.map { b ->
                jsonObject(
                    "id" to t(b.id), "title" to b.title, "parent" to t(b.parentId), "permission" to b.permission.raw,
                    "updatedBy" to if (withAuthors) b.updatedBy else null,
                )
            },
            "items" to items.map { i ->
                jsonObject(
                    "id" to t(i.id), "board" to t(i.boardId), "kind" to i.kind.raw, "x" to i.x, "y" to i.y, "w" to i.w, "h" to i.h,
                    "z" to i.z, "color" to i.color?.raw, "column" to t(i.parentItemId), "sortIndex" to i.sortIndex,
                    "content" to i.content.copy(text = text(i.content.text), linkedBoardId = t(i.content.linkedBoardId), linkedItemId = t(i.content.linkedItemId)),
                    "updatedBy" to if (withAuthors) i.updatedBy else null,
                )
            },
            "connections" to conns.map { c: Connection ->
                jsonObject(
                    "from" to t(c.fromId), "to" to t(c.toId), "board" to t(c.boardId), "label" to c.label, "color" to c.color?.raw,
                    "style" to c.style?.raw, "updatedBy" to if (withAuthors) c.updatedBy else null,
                )
            },
            "assets" to a.assets.sortedBy { it.id }.map { jsonObject("id" to it.id, "mime" to it.mime, "data" to it.data) },
        )
        return Json.encode(result as JsonValue, pretty = true)
    }
}
