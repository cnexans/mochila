package dev.lienzo.app

import dev.lienzo.core.Batch
import dev.lienzo.core.BatchActivity
import dev.lienzo.core.BatchStatus
import dev.lienzo.core.Change
import dev.lienzo.core.ChangeOp
import dev.lienzo.core.EntityType
import org.junit.Assert.assertEquals
import org.junit.Test

class FormattingTest {
    @Test
    fun relativeTimesInSpanish() {
        assertEquals("ahora", Formatting.relative(1000.0, 1002.0))
        assertEquals("hace 30 s", Formatting.relative(1000.0, 1030.0))
        assertEquals("hace 5 min", Formatting.relative(1000.0, 1300.0))
        assertEquals("hace 2 h", Formatting.relative(0.0, 7300.0))
        assertEquals("ayer", Formatting.relative(0.0, 90_000.0))
    }

    @Test
    fun actorNames() {
        assertEquals("Tú", Formatting.actor("user"))
        // Local sync applies the user's own edits from another device: not an agent.
        assertEquals("Otro dispositivo", Formatting.actor("sync:0123456789ab"))
        assertEquals("Claude", Formatting.actor("agent:claude-code"))
        assertEquals("Codex", Formatting.actor("agent:codex"))
    }

    @Test
    fun changeSummaryAgreesInGenderAndNumber() {
        fun c(e: EntityType, op: ChangeOp) = Change(1, "b", "x", e, "id", op, "user", null, null, 0.0)
        val a = BatchActivity(
            Batch("b", "user", null, BatchStatus.APPLIED, 0.0),
            listOf(c(EntityType.ITEM, ChangeOp.CREATE), c(EntityType.ITEM, ChangeOp.CREATE), c(EntityType.CONNECTION, ChangeOp.DELETE), c(EntityType.BOARD, ChangeOp.UPDATE)),
            listOf("x"), emptyMap(), 1, 4,
        )
        assertEquals("2 tarjetas creadas · 1 conexión eliminada · 1 tablero editado", Formatting.changeSummary(a))
    }

    @Test
    fun exportFileNames() {
        assertEquals("Lanzamiento Q1.lienzo", Formatting.exportFileName("Lanzamiento Q1"))
        assertEquals("a-b-c.lienzo", Formatting.exportFileName("a/b:c"))
        assertEquals("Lienzo.lienzo", Formatting.exportFileName("..."))
    }
}
