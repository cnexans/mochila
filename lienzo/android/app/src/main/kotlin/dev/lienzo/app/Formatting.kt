package dev.lienzo.app

import dev.lienzo.core.Actor
import dev.lienzo.core.BatchActivity
import dev.lienzo.core.ChangeOp
import dev.lienzo.core.EntityType
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Spanish UI formatting shared by the screens (pure: unit-tested on the JVM). */
object Formatting {
    private val spanish = Locale.forLanguageTag("es")

    /** "hace 5 s", "hace 3 min", "hace 2 h", "ayer", else "12 mar 2026". */
    fun relative(atSeconds: Double, nowSeconds: Double = System.currentTimeMillis() / 1000.0): String {
        val d = (nowSeconds - atSeconds).coerceAtLeast(0.0)
        return when {
            d < 5 -> "ahora"
            d < 60 -> "hace ${d.toInt()} s"
            d < 3600 -> "hace ${(d / 60).toInt()} min"
            d < 86_400 -> "hace ${(d / 3600).toInt()} h"
            d < 2 * 86_400 -> "ayer"
            else -> SimpleDateFormat("d MMM yyyy", spanish).format(Date((atSeconds * 1000).toLong()))
        }
    }

    /** "Tú" for the user; "Otro dispositivo" for a synced change; "Claude" for any `agent:claude…`; else the agent's name. */
    fun actor(actor: String): String {
        if (Actor.isSync(actor)) return "Otro dispositivo"
        if (!Actor.isAgent(actor)) return "Tú"
        val name = Actor.displayName(actor).ifEmpty { "agente" }
        return if (name.lowercase().startsWith("claude")) "Claude" else name.replaceFirstChar { it.titlecase(spanish) }
    }

    fun plural(n: Int, one: String, many: String) = if (n == 1) "1 $one" else "$n $many"

    /** "2 tarjetas creadas · 1 conexión eliminada" summary of a batch's changes. */
    fun changeSummary(activity: BatchActivity): String {
        val counts = LinkedHashMap<Pair<EntityType, ChangeOp>, Int>()
        for (c in activity.changes) counts.merge(c.entity to c.op, 1, Int::plus)
        if (counts.isEmpty()) return "Sin cambios"
        return counts.entries.joinToString(" · ") { (k, n) ->
            val (entity, op) = k
            val noun = when (entity) {
                EntityType.BOARD -> if (n == 1) "tablero" else "tableros"
                EntityType.ITEM -> if (n == 1) "tarjeta" else "tarjetas"
                EntityType.CONNECTION -> if (n == 1) "conexión" else "conexiones"
                EntityType.FOLDER -> if (n == 1) "carpeta" else "carpetas"
            }
            val feminine = entity != EntityType.BOARD
            val verb = when (op) {
                ChangeOp.CREATE -> if (feminine) "creada" else "creado"
                ChangeOp.UPDATE -> if (feminine) "editada" else "editado"
                ChangeOp.DELETE -> if (feminine) "eliminada" else "eliminado"
            } + if (n == 1) "" else "s"
            "$n $noun $verb"
        }
    }

    /**
     * Confirmation of «Eliminar carpeta…»: «Se eliminarán 2 carpetas, 3 tableros y 12 tarjetas» (zero counts left out,
     * the folder itself always counted).
     */
    fun folderDeletion(contents: FolderContents): String {
        val parts = listOfNotNull(
            plural(maxOf(1, contents.folders), "carpeta", "carpetas"),
            contents.boards.takeIf { it > 0 }?.let { plural(it, "tablero", "tableros") },
            contents.cards.takeIf { it > 0 }?.let { plural(it, "tarjeta", "tarjetas") },
        )
        val list = if (parts.size == 1) parts[0] else parts.dropLast(1).joinToString(", ") + " y " + parts.last()
        val singular = parts.size == 1 && contents.folders <= 1
        return (if (singular) "Se eliminará " else "Se eliminarán ") + list
    }

    /** File name for an exported board: its title without characters file systems reject. */
    fun exportFileName(title: String): String {
        val clean = title.replace(Regex("""[\\/:*?"<>|\u0000-\u001F]"""), "-").trim().trim('.').take(80)
        return (clean.ifEmpty { "Lienzo" }) + ".lienzo"
    }
}
