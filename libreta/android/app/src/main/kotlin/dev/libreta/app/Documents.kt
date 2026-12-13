package dev.libreta.app

import android.content.Context
import android.net.Uri
import dev.libreta.core.LibretaErrorCode
import dev.libreta.core.LibretaException
import java.io.BufferedInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream

/**
 * Documents handed to the app (system pickers, «Abrir con», «Compartir») read without holding them whole in memory:
 * a `.libreta` streams straight into the core (`openArchive(input)`: parsed incrementally, assets decoded into
 * temporary files, docs/SPEC.md ".libreta streaming"; received into its linked notebook when it carries `append`,
 * imported as a new notebook otherwise, «Receiving notes from Lecturas»); a PDF is copied to a temporary file first, so the core can
 * refuse one too large for this device's heap before reading it (`importPdf(file)`, `MemoryBudget`).
 */
object Documents {
    /** How much of a document is looked at to tell a PDF from a `.libreta`. */
    const val HEAD_BYTES = 1024
    private const val TEMP_DIR = "imports"

    /** A PDF by content: `%PDF-` within the first KiB (as the CLI and the Apple apps tell them apart). */
    fun isPdf(head: ByteArray): Boolean = String(head, Charsets.ISO_8859_1).contains("%PDF-")

    /** The first [HEAD_BYTES] of `input` (fewer when it is shorter); `input` is rewound to where it was. */
    fun peek(input: BufferedInputStream, n: Int = HEAD_BYTES): ByteArray {
        input.mark(n)
        val head = input.readNBytes(n)
        input.reset()
        return head
    }

    /** Opens a document for reading, buffered (so it can be [peek]ed). */
    fun open(context: Context, uri: Uri): BufferedInputStream {
        val input = context.contentResolver.openInputStream(uri) ?: throw LibretaException(LibretaErrorCode.IO, "No se pudo abrir el archivo")
        return BufferedInputStream(input, 1 shl 16)
    }

    /**
     * Copies `input` to `file` in chunks, refusing more than `limit` bytes with `tooLarge` (`invalid`); nothing is left
     * behind on failure.
     */
    fun copy(input: InputStream, file: File, limit: Long, tooLarge: String) {
        try {
            file.outputStream().use { out ->
                val buf = ByteArray(1 shl 16)
                var total = 0L
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > limit) throw LibretaException(LibretaErrorCode.INVALID, tooLarge)
                    out.write(buf, 0, n)
                }
            }
        } catch (t: Throwable) {
            file.delete()
            if (t is IOException) throw LibretaException(LibretaErrorCode.IO, "No se pudo leer el archivo", cause = t)
            throw t
        }
    }

    /** A new temporary file for an import (in the app's cache; [cleanUp] removes forgotten ones). */
    fun tempFile(context: Context, extension: String): File {
        val dir = File(context.cacheDir, TEMP_DIR).apply { mkdirs() }
        return File.createTempFile("import-", ".$extension", dir)
    }

    /** Removes temporary import files older than a day (left by a process that died mid-import). */
    fun cleanUp(context: Context, now: Long = System.currentTimeMillis()) {
        File(context.cacheDir, TEMP_DIR).listFiles()?.forEach { if (now - it.lastModified() > 24L * 3600 * 1000) it.delete() }
    }

    /** Runs `body` on a copy of the document in a temporary file (deleted afterwards). */
    fun <T> withTempCopy(context: Context, input: InputStream, extension: String, limit: Long, tooLarge: String, body: (File) -> T): T {
        val file = tempFile(context, extension)
        try {
            copy(input, file, limit, tooLarge)
            return body(file)
        } finally {
            file.delete()
        }
    }
}
