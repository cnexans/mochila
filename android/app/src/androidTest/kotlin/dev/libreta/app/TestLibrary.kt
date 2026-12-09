package dev.libreta.app

import android.os.SystemClock
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.LibretaStore
import org.junit.rules.ExternalResource
import java.io.File
import java.nio.file.Files
import java.util.zip.CRC32
import java.util.zip.Deflater

/**
 * A throwaway library for one test (the Android counterpart of `LIBRETA_HOME=$(mktemp -d)`): the app is pointed at
 * it ([LibraryConfig.overrideRoot]) before the activity starts, tool settings stay in memory, and `seed` runs first.
 * The test reads and writes through the app's own store (one connection per process).
 */
class TestLibrary(private val seed: (LibretaStore) -> Unit = {}) : ExternalResource() {
    lateinit var dir: File
    val store: LibretaStore get() = Libraries.store(InstrumentationRegistry.getInstrumentation().targetContext)

    override fun before() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        dir = Files.createTempDirectory(context.cacheDir.toPath(), "libreta-test-").toFile()
        Libraries.closeForTests()
        LibraryConfig.overrideRoot = File(dir, "library")
        LibraryConfig.ephemeralSettings = true
        Tools.reset()
        ElementClipboard.data = null
        LibraryConfig.shareOverride = { _, _ -> }
        seed(store)
    }

    override fun after() {
        Libraries.closeForTests()
        LibraryConfig.overrideRoot = null
        LibraryConfig.activityResultsOverride = null
        LibraryConfig.shareOverride = null
        Tools.reset()
        dir.deleteRecursively()
    }

    companion object {
        /** Polls `check` until it returns non-null. */
        fun <T : Any> eventually(timeoutMs: Long = 15_000, what: String = "condition", check: () -> T?): T {
            val end = SystemClock.uptimeMillis() + timeoutMs
            var last: Throwable? = null
            while (SystemClock.uptimeMillis() < end) {
                try {
                    check()?.let { return it }
                } catch (e: Throwable) {
                    last = e
                }
                Thread.sleep(50)
            }
            throw AssertionError("timed out waiting for $what", last)
        }

        /** A small RGB PNG (gradient). */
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
