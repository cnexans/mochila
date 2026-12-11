package dev.libreta.app

import dev.libreta.core.EraserMode
import dev.libreta.core.EraserSize
import dev.libreta.core.InkTool
import dev.libreta.core.JsonValue
import dev.libreta.core.LassoFilter
import dev.libreta.core.PaperColor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ToolSettingsTest {
    @Test
    fun roundTripsThroughJson() {
        val s = ToolSettings(
            tool = EditorTool.HIGHLIGHTER, previousTool = EditorTool.PENCIL,
            widths = mapOf("ballpoint" to 2.0), colors = mapOf("marker" to "#C8352E"),
            favoriteColors = listOf("#2B59C3"), recentColors = listOf("#7A4BC8"),
            favoritePens = listOf(PenPreset(EditorTool.FOUNTAIN, "#1F2A44", 1.2)),
            eraserMode = EraserMode.PRECISE, eraserSize = EraserSize.L, lassoMode = LassoMode.RECTANGLE,
            lassoFilter = LassoFilter.of(listOf("strokes", "text")), highlighterStraight = true, fingerDrawing = false, stylusSeen = true,
            snapTextToRules = false,
        )
        val back = ToolSettings.fromJson(JsonValue.parse(s.json.toString().toByteArray()))
        assertEquals(s.copy(lassoFilter = back.lassoFilter), back)
        assertEquals(s.lassoFilter.names, back.lassoFilter.names)
    }

    /** «Mano» is a tool like the others: first in the bar, remembered, and a previous tool (docs/SPEC.md "UI", **Mano**). */
    @Test
    fun handIsAToolThatIsRemembered() {
        assertEquals(EditorTool.HAND, EditorTool.values().first())
        assertEquals("Mano", EditorTool.HAND.displayName)
        assertEquals("Mano: desplazar y ampliar", EditorTool.HAND.accessibilityLabel)
        assertNull("«Mano» draws nothing", EditorTool.HAND.inkTool)
        for (s in listOf(ToolSettings(tool = EditorTool.HAND, previousTool = EditorTool.FOUNTAIN), ToolSettings(tool = EditorTool.MARKER, previousTool = EditorTool.HAND))) {
            assertEquals(s, ToolSettings.fromJson(JsonValue.parse(s.json.toString().toByteArray())))
        }
        assertEquals(EditorTool.HAND, ToolSettings.fromJson(JsonValue.parse("{\"tool\":\"hand\"}".toByteArray())).tool)
    }

    @Test
    fun garbageGivesTheDefaults() {
        assertEquals(ToolSettings(), ToolSettings.fromJson(JsonValue.parse("[1,2]".toByteArray())))
        // Settings saved before «Ajustar a los renglones» existed snap (on by default).
        assertTrue(ToolSettings.fromJson(JsonValue.parse("{\"tool\":\"text\"}".toByteArray())).snapTextToRules)
    }

    @Test
    fun automaticColorFollowsThePaperAndFingerDrawingTheStylus() {
        val s = ToolSettings()
        assertEquals("#1C1C1E", s.color(InkTool.BALLPOINT, PaperColor.WHITE))
        assertTrue(s.color(InkTool.BALLPOINT, PaperColor.BLACK) != "#1C1C1E")
        assertTrue(s.fingerDraws)
        assertFalse(s.copy(stylusSeen = true).fingerDraws)
        assertTrue(s.copy(stylusSeen = true, fingerDrawing = true).fingerDraws)
    }

    @Test
    fun paletteNamesAndNormalization() {
        assertEquals(12, InkPalette.colors.size)
        assertEquals("Azul", InkPalette.name("#2b59c3"))
        assertEquals("#2B59C3", InkPalette.normalized("2b59c3"))
        assertNull(InkPalette.normalized("zz"))
        assertEquals(listOf("#1C1C1E", "#1F2A44", "#2B59C3", "#C8352E", "#2E7D4F", "#F4C842"), InkPalette.defaultFavorites)
    }
}
