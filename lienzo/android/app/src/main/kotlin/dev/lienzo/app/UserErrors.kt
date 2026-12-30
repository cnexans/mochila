package dev.lienzo.app

import dev.lienzo.core.LienzoErrorCode
import dev.lienzo.core.LienzoException
import java.io.FileNotFoundException
import java.io.IOException

/** An app-side error whose message is already Spanish UI text (shown as is). */
class UserFacingException(message: String) : Exception(message)

/**
 * Spanish text for errors shown to the user (snackbars, the share sheet). The core's messages are English (they
 * are the CLI's), so they are never shown: known cases get their own sentence, the rest a sentence per
 * [LienzoErrorCode], and anything else a generic one.
 */
object UserErrors {
    const val GENERIC = "error inesperado"

    /** Lower-case sentence fragment, meant to follow "No se pudo …: ". */
    fun describe(e: Throwable): String = when (e) {
        is UserFacingException -> e.message ?: GENERIC
        is LienzoException -> describe(e)
        is OutOfMemoryError -> "no hay memoria suficiente"
        is FileNotFoundException -> "no se encontró el archivo"
        is SecurityException -> "Lienzo ya no tiene permiso para leer el archivo"
        is IOException -> "no se pudo leer o escribir el archivo"
        else -> GENERIC
    }

    private val invalidUrl = Regex("^an? (link|video) needs a valid URL|^invalid URL: ")
    private val alreadyFinished = Regex("^batch \\S+ is already (\\w+)")
    private val notPending = Regex("^batch \\S+ is \\w+, not pending")
    private val notLienzo = listOf(
        "not a valid .lienzo file", "unexpected format", "archive root board missing", "nothing to import",
        "malformed JSON", "has invalid base64 data",
    )

    private fun describe(e: LienzoException): String {
        // The core wraps whatever a write throws: the app's own errors and running out of memory keep their text.
        when (val cause = e.cause) {
            is UserFacingException, is OutOfMemoryError, is SecurityException -> return describe(cause)
        }
        val m = e.message
        return when {
            m.startsWith("board titles cannot contain '/'") -> "el título de un tablero no puede contener «/»"
            m.startsWith("board titles must be a single line") -> "el título de un tablero debe ser una sola línea"
            m.startsWith("board title cannot be empty") || m.startsWith("board needs a title") -> "el tablero necesita un título"
            m.startsWith("folder titles cannot contain '/'") -> "el título de una carpeta no puede contener «/»"
            m.startsWith("folder titles must be a single line") -> "el título de una carpeta debe ser una sola línea"
            m.startsWith("folder title cannot be empty") -> "la carpeta necesita un título"
            m.startsWith("a board inside another board cannot be in a folder") -> "un sub-tablero no puede estar en una carpeta"
            m.startsWith("a column needs a title") -> "la columna necesita un título"
            invalidUrl.containsMatchIn(m) -> "la dirección no es válida"
            m.startsWith("not a YouTube URL") -> "no es un enlace de YouTube válido"
            m.startsWith("unsupported .lienzo version") -> "el archivo .lienzo es de una versión más nueva de Lienzo"
            notLienzo.any { m.startsWith(it) || m.contains(it) } -> "no es un archivo .lienzo válido"
            alreadyFinished.containsMatchIn(m) -> "ese lote ya estaba deshecho"
            notPending.containsMatchIn(m) -> "ese lote ya no está pendiente"
            m.startsWith("a batch cannot undo itself") -> "un lote no puede deshacerse a sí mismo"
            m.contains("is not an image") -> "no es una imagen"
            m.startsWith("empty file") -> "el archivo está vacío"
            m.contains("too large") -> "el archivo es demasiado grande"
            m.startsWith("cannot connect a card to itself") -> "una tarjeta no puede conectarse consigo misma"
            m.startsWith("connections must join cards of the same board") -> "solo se pueden conectar tarjetas del mismo tablero"
            m.startsWith("columns cannot be nested") || m.startsWith("cannot put a column inside itself") -> "una columna no puede ir dentro de otra"
            m.startsWith("database is busy") -> "la biblioteca está ocupada; inténtalo de nuevo"
            else -> when (e.code) {
                LienzoErrorCode.NOT_FOUND -> "ya no existe"
                LienzoErrorCode.AMBIGUOUS -> "hay varias coincidencias"
                LienzoErrorCode.READONLY -> "el tablero es de sólo lectura"
                LienzoErrorCode.CYCLE -> "un tablero no puede quedar dentro de sí mismo"
                LienzoErrorCode.INVALID -> "los datos no son válidos"
                LienzoErrorCode.IO -> "no se pudo leer o escribir el archivo"
                LienzoErrorCode.DATABASE -> "error de la base de datos"
                LienzoErrorCode.NETWORK -> "no hay conexión"
                LienzoErrorCode.CONFLICT -> "cambió mientras tanto; inténtalo de nuevo"
            }
        }
    }

    /**
     * Why `title` cannot be a board title (the core's rules: not empty, no '/', one line), as a sentence for the
     * prompt dialog; null when it is fine. Blank titles only disable the button (no message).
     */
    fun boardTitleProblem(title: String): String? = when {
        title.contains('/') -> "El título no puede contener «/»"
        title.contains('\n') || title.contains('\r') -> "El título debe ser una sola línea"
        else -> null
    }

    fun isValidBoardTitle(title: String): Boolean = title.isNotBlank() && boardTitleProblem(title) == null
}
