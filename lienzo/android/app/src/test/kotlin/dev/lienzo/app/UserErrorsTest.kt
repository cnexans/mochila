package dev.lienzo.app

import dev.lienzo.core.LienzoArchive
import dev.lienzo.core.LienzoErrorCode
import dev.lienzo.core.LienzoException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.FileNotFoundException
import java.io.IOException

/** Errors reach the user in Spanish: the core's (English, CLI) messages are never shown. */
class UserErrorsTest {
    private fun thrown(block: () -> Unit): Throwable = try {
        block()
        throw AssertionError("expected an exception")
    } catch (e: AssertionError) {
        throw e
    } catch (e: Throwable) {
        e
    }

    @Test
    fun knownCoreErrorsHaveTheirOwnSentence() {
        val cases = mapOf(
            "board titles cannot contain '/' (it separates path components)" to "el título de un tablero no puede contener «/»",
            "board titles must be a single line" to "el título de un tablero debe ser una sola línea",
            "board title cannot be empty" to "el tablero necesita un título",
            "folder titles cannot contain '/' (it separates path components)" to "el título de una carpeta no puede contener «/»",
            "folder titles must be a single line" to "el título de una carpeta debe ser una sola línea",
            "folder title cannot be empty" to "la carpeta necesita un título",
            "a link needs a valid URL (got 'notaurl')" to "la dirección no es válida",
            "a video needs a valid URL (got 'x')" to "la dirección no es válida",
            "invalid URL: notaurl" to "la dirección no es válida",
            "not a valid .lienzo file: unexpected end of input" to "no es un archivo .lienzo válido",
            "unexpected format 'other'" to "no es un archivo .lienzo válido",
            "unsupported .lienzo version 9" to "el archivo .lienzo es de una versión más nueva de Lienzo",
            "batch abcdefghij is already undone" to "ese lote ya estaba deshecho",
            "batch abcdefghij is undone, not pending" to "ese lote ya no está pendiente",
            "foto.txt is not an image (text/plain)" to "no es una imagen",
            "cannot connect a card to itself" to "una tarjeta no puede conectarse consigo misma",
        )
        for ((english, spanish) in cases) assertEquals(english, spanish, UserErrors.describe(LienzoException.invalid(english)))
    }

    @Test
    fun realCoreFailuresAreTranslated() {
        // The same exceptions the core throws for ordinary input.
        val format = thrown { LienzoArchive.decode("""{"format":"other"}""".toByteArray()) }
        assertEquals("no es un archivo .lienzo válido", UserErrors.describe(format))
        val notJson = thrown { LienzoArchive.decode("hola".toByteArray()) }
        assertEquals("no es un archivo .lienzo válido", UserErrors.describe(notJson))
    }

    @Test
    fun otherErrorsFallBackToACodeOrAGenericSentence() {
        assertEquals("ya no existe", UserErrors.describe(LienzoException.notFound("item", "abcd")))
        assertEquals("el tablero es de sólo lectura", UserErrors.describe(LienzoException(LienzoErrorCode.READONLY, "board is readonly")))
        assertEquals("los datos no son válidos", UserErrors.describe(LienzoException.invalid("something new in the core")))
        assertEquals("la biblioteca está ocupada; inténtalo de nuevo",
            UserErrors.describe(LienzoException(LienzoErrorCode.DATABASE, "database is busy (another process holds the write lock)")))
        assertEquals("no hay memoria suficiente", UserErrors.describe(OutOfMemoryError("Failed to allocate a 16777232 byte allocation")))
        assertEquals("no se encontró el archivo", UserErrors.describe(FileNotFoundException("/x: open failed: ENOENT")))
        assertEquals("no se pudo leer o escribir el archivo", UserErrors.describe(IOException("EIO")))
        assertEquals("Lienzo ya no tiene permiso para leer el archivo", UserErrors.describe(SecurityException("Permission Denial")))
        assertEquals(UserErrors.GENERIC, UserErrors.describe(IllegalStateException("boom")))
        assertEquals("«foto.png» está vacío", UserErrors.describe(UserFacingException("«foto.png» está vacío")))
        // Thrown inside a write: the core wraps it, its text survives.
        assertEquals("«nota.png» no es una imagen", UserErrors.describe(LienzoException.wrap(UserFacingException("«nota.png» no es una imagen"))))
        assertEquals("no hay memoria suficiente", UserErrors.describe(LienzoException.wrap(OutOfMemoryError("Failed to allocate"))))
        assertEquals("no se pudo leer o escribir el archivo", UserErrors.describe(LienzoException.wrap(IOException("disk full"))))
        // Every code has a Spanish sentence (none falls through to the English message).
        for (code in LienzoErrorCode.entries) {
            val text = UserErrors.describe(LienzoException(code, "english text"))
            assertFalse(code.raw, text.contains("english"))
        }
    }

    @Test
    fun boardTitlesAreCheckedBeforeReachingTheCore() {
        assertEquals("El título no puede contener «/»", UserErrors.boardTitleProblem("Ideas/2025"))
        assertEquals("El título debe ser una sola línea", UserErrors.boardTitleProblem("Ideas\n2025"))
        assertNull(UserErrors.boardTitleProblem("Ideas 2025"))
        assertTrue(UserErrors.isValidBoardTitle("Ideas 2025"))
        assertFalse(UserErrors.isValidBoardTitle("Ideas/2025"))
        assertFalse(UserErrors.isValidBoardTitle("   "))
    }
}
