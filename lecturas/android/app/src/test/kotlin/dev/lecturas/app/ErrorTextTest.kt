package dev.lecturas.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Platform errors reach the user in Spanish (review round 2). */
class ErrorTextTest {
    @Test
    fun permissionErrorsAreSpanish() {
        val m = LibraryModel.spanish(java.io.FileNotFoundException("/sdcard/Download/x.pdf: open failed: EACCES (Permission denied)"))
        assertTrue(m, m.startsWith("Lecturas no tiene permiso"))
        assertTrue(LibraryModel.spanish(SecurityException("Permission Denial: opening provider")).startsWith("Lecturas no tiene permiso"))
        assertEquals("No se encontró el archivo.", LibraryModel.spanish(java.io.FileNotFoundException("x: open failed: ENOENT (No such file or directory)")))
        assertEquals("Error inesperado", LibraryModel.spanish(RuntimeException()))
        assertEquals("El ISBN no parece válido", LibraryModel.spanish(IllegalStateException("El ISBN no parece válido")))
    }
}

class ScrubberLabelTest {
    @Test
    fun firstPageLabelPrefixesOnlyNumbers() {
        assertEquals("p. 1", BookText.scrubberStart("1"))
        assertEquals("p. iii", BookText.scrubberStart("iii"))
        assertEquals("Cover", BookText.scrubberStart("Cover"))
        assertEquals("p. 1", BookText.scrubberStart(""))
    }
}
