package dev.lecturas.app

import android.view.MotionEvent
import dev.lecturas.core.LibretaPackages
import dev.libreta.core.JsonValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Review round 3, the parts without a device: mouse hover, the send wording, the «Ir a la página» keyboard. */
class RoundThreeUnitTest {
    /** Finding 8: only a pen in range holds fingers off the page; a hovering mouse does not. */
    @Test
    fun onlyAPenHovers() {
        assertTrue(PalmPolicy.hoverIsPen(MotionEvent.TOOL_TYPE_STYLUS))
        assertTrue(PalmPolicy.hoverIsPen(MotionEvent.TOOL_TYPE_ERASER))
        assertFalse(PalmPolicy.hoverIsPen(MotionEvent.TOOL_TYPE_MOUSE))
        assertFalse(PalmPolicy.hoverIsPen(MotionEvent.TOOL_TYPE_FINGER))
        assertFalse(PalmPolicy.hoverIsPen(MotionEvent.TOOL_TYPE_UNKNOWN))
    }

    /** Finding 11: the banner says what Libreta adds (the Mac's sentWhat), not the package's page count. */
    @Test
    fun sentWhatSaysWhatLibretaAdds() {
        val changed = LibretaPackages.Scope.Changed
        assertEquals("Libreta agrega lo que le falte", LibretaSend.sentWhat(changed, 3, 0))
        assertEquals("1 hoja nueva", LibretaSend.sentWhat(changed, 3, 1))
        assertEquals("2 hojas nuevas", LibretaSend.sentWhat(changed, 3, 2))
        assertEquals("1 hoja", LibretaSend.sentWhat(LibretaPackages.Scope.Sheets(listOf("a")), 1, 0))
        assertEquals("3 hojas", LibretaSend.sentWhat(LibretaPackages.Scope.All, 3, 3))
        assertEquals("1 hoja", LibretaSend.sentWhat(LibretaPackages.Scope.PdfPage(4), 1, 0))
    }

    /** Finding 9: the number keyboard only when every label is a plain number. */
    @Test
    fun numberKeyboardOnlyForNumericLabels() {
        assertTrue(BookText.labelsAreNumbers(null))
        assertTrue(BookText.labelsAreNumbers(JsonValue.parse("""[{"startIndex":0,"style":"D","first":1}]""")))
        assertFalse(BookText.labelsAreNumbers(JsonValue.parse("""[{"startIndex":0,"style":"r","first":1},{"startIndex":4,"style":"D","first":1}]""")))
        assertFalse(BookText.labelsAreNumbers(JsonValue.parse("""[{"startIndex":0,"style":"D","prefix":"A-","first":1}]""")))
    }
}
