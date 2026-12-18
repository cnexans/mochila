package dev.libreta.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Wording (review finding 18): the Android app says things with the Mac/iPad apps' words, and always with vos
 * (rioplatense: «Tocá», «Escribí», «Creá»), never mixing in tú forms.
 */
class WordingTest {
    private val files: List<File> by lazy {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null && !File(dir, "src/main/kotlin/dev/libreta/app").isDirectory && !File(dir, "app/src/main/kotlin/dev/libreta/app").isDirectory) dir = dir.parentFile
        val root = if (File(dir, "src/main/kotlin/dev/libreta/app").isDirectory) File(dir, "src/main/kotlin") else File(dir, "app/src/main/kotlin")
        root.walkTopDown().filter { it.isFile && it.extension == "kt" }.toList()
    }
    private val text: String by lazy { files.joinToString("\n") { it.readText() } }

    /** User-facing string literals. */
    private val strings: List<String> by lazy { literals(text) }

    private fun literals(source: String) = Regex("\"((?:[^\"\\\\]|\\\\.)*)\"").findAll(source).map { it.groupValues[1] }.toList()

    /**
     * Outside «Mis dispositivos»: the Apple sync screens say «Guardar» for a selection that only narrows the grant
     * (SelectionView), so the sync package uses that word while the editor keeps «Aplicar».
     */
    private val nonSyncStrings: List<String> by lazy {
        literals(files.filter { it.parentFile.name != "sync" }.joinToString("\n") { it.readText() })
    }

    @Test
    fun theAppleGlossary() {
        val glossary = listOf(
            "Añadir marcador", "Quitar marcador", "Nuevo texto aquí", "Aplicar", "Vaciar Papelera", "La Papelera está vacía",
            "Mover a…", "Mover a la Papelera", "Ajustar al trazo", "Convertir a texto", "Escritura a texto", "Restaurar",
            "Seleccionar todo", "Pegar", "Captura", "Duplicar", "Eliminar",
        )
        val missing = glossary.filter { it !in strings }
        assertEquals("labels of the Mac/iPad apps missing on Android", emptyList<String>(), missing)
        val old = listOf("Marcar página", "Texto aquí", "Vaciar", "La papelera está vacía", "Mover", "Guardar")
        val stale = old.filter { it in nonSyncStrings }
        assertEquals("labels that say it differently from the Mac/iPad apps", emptyList<String>(), stale)
    }

    @Test
    fun alwaysVos() {
        val tu = Regex("\\b(Toca|Escribe|Crea|Abre|Selecciona|Elige|Pulsa|Usa|Importa|Arrastra|Mantén|Intenta|Prueba|Descarga|puedes|tienes|quieres|deseas|Estás)\\b")
        val hits = strings.filter { tu.containsMatchIn(it) }
        assertEquals("tú forms: $hits", emptyList<String>(), hits)
        assertTrue(strings.any { "Tocá" in it } && strings.any { "Escribí" in it })
    }
}
