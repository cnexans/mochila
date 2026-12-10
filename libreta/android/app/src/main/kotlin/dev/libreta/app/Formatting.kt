package dev.libreta.app

import dev.libreta.core.LibretaException
import dev.libreta.core.MathError
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.Locale

/** Spanish wording shared by the screens (dates like the mockups: «Hoy, 10:42», «Ayer», «Lun», «2 dic»). */
object Formatting {
    private val es = Locale.forLanguageTag("es")
    private val time = DateTimeFormatter.ofPattern("HH:mm", es)
    private val dayMonth = DateTimeFormatter.ofPattern("d MMM", es)
    private val dayMonthYear = DateTimeFormatter.ofPattern("d MMM yyyy", es)
    private val weekday = DateTimeFormatter.ofPattern("EEE", es)

    fun date(ms: Long, now: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()): String {
        val at = Instant.ofEpochMilli(ms).atZone(zone)
        val today = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
        val day = at.toLocalDate()
        val days = ChronoUnit.DAYS.between(day, today)
        return when {
            days == 0L -> "Hoy, " + time.format(at)
            days == 1L -> "Ayer"
            days in 2..6 -> weekday.format(at).trimEnd('.').replaceFirstChar { it.titlecase(es) }
            day.year == today.year -> dayMonth.format(at).trimEnd('.').replace(".", "")
            else -> dayMonthYear.format(at).replace(".", "")
        }
    }

    fun pages(n: Int) = if (n == 1) "1 pág." else "$n pág."

    /** A notebook card's subtitle, as on Mac and iPad: date · pages, plus « · PDF» when it starts with a PDF page. */
    fun notebookSubtitle(updatedAt: Long, pageCount: Int, pdf: Boolean, now: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()) =
        date(updatedAt, now, zone) + " · " + pages(pageCount) + if (pdf) " · PDF" else ""

    /** «0,8 pt» */
    fun points(v: Double): String {
        val s = if (v == Math.floor(v)) v.toLong().toString() else String.format(es, "%.1f", v)
        return "$s pt"
    }

    fun percent(zoom: Double) = "${Math.round(zoom * 100)} %"

    /** A file name for exports: the title without characters file systems refuse. */
    fun fileName(title: String, extension: String): String {
        val base = title.replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), " ").trim().trim('.').ifEmpty { "Libreta" }.take(120)
        return "$base.$extension"
    }

    /** A user-facing message for an error (the core's Spanish messages as they are). */
    fun error(e: Throwable, context: String? = null): String {
        val msg = when (e) {
            is LibretaException -> e.message + (e.hint?.let { ". $it" } ?: "")
            is MathError -> e.message
            is OutOfMemoryError -> "No hay memoria suficiente"
            is java.io.IOException -> "No se pudo leer o escribir el archivo"
            is SecurityException -> "Libreta no tiene permiso para abrir ese archivo"
            else -> e.message?.takeIf { it.isNotBlank() } ?: "Ocurrió un error inesperado"
        }
        return if (context != null) "$context: $msg" else msg
    }

    fun today(): LocalDate = LocalDate.now()
}
