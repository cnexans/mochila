package dev.libreta.app

import dev.libreta.core.LibretaException
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId

class FormattingTest {
    private val zone = ZoneId.of("America/Argentina/Buenos_Aires")
    private fun ms(y: Int, mo: Int, d: Int, h: Int = 10, mi: Int = 42) = LocalDateTime.of(y, mo, d, h, mi).atZone(zone).toInstant().toEpochMilli()
    private val now = ms(2026, 12, 9, 18, 0)

    @Test
    fun datesLikeTheMockups() {
        assertEquals("Hoy, 10:42", Formatting.date(ms(2026, 12, 9), now, zone))
        assertEquals("Ayer", Formatting.date(ms(2026, 12, 8), now, zone))
        assertEquals("Vie", Formatting.date(ms(2026, 12, 4), now, zone).take(3))
        assertEquals("2 nov", Formatting.date(ms(2026, 11, 2), now, zone))
        assertEquals("5 mar 2025", Formatting.date(ms(2025, 3, 5), now, zone))
    }

    @Test
    fun countsAndUnits() {
        assertEquals("1 pág.", Formatting.pages(1))
        assertEquals("24 pág.", Formatting.pages(24))
        assertEquals("2 pt", Formatting.points(2.0))
        assertEquals("0,8 pt", Formatting.points(0.8))
        assertEquals("250 %", Formatting.percent(2.5))
    }

    @Test
    fun fileNamesDropForbiddenCharacters() {
        assertEquals("Física 1 2.pdf", Formatting.fileName("Física 1/2", "pdf"))
        assertEquals("Libreta.libreta", Formatting.fileName("  ..  ", "libreta"))
    }

    @Test
    fun errorsUseTheCoreMessages() {
        assertEquals("Importar: No se encontró la libreta: x", Formatting.error(LibretaException.notFound("la libreta", "x"), "Importar"))
        assertEquals("No se pudo leer o escribir el archivo", Formatting.error(java.io.IOException("boom")))
    }
}
