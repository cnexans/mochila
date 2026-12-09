package dev.libreta.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Review finding 16: the Android toolbar draws the mockups' icons, the same drawings as the Mac/iPad apps — every
 * path of `App/Shared/Views/Icons.swift` is in `AppIcons.kt`, and every tool has its own icon (no Material icons).
 */
class IconsParityTest {
    private fun find(rel: String): File {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null && !File(dir, rel).isFile) dir = dir.parentFile
        return File(dir!!, rel)
    }

    @Test
    fun sameDrawingsAsTheAppleApps() {
        val swift = find("App/Shared/Views/Icons.swift").readText()
        val kotlin = find("android/app/src/main/kotlin/dev/libreta/app/AppIcons.kt").readText()
        val paths = Regex("\\.path\\(\"([^\"]+)\"\\)").findAll(swift).map { it.groupValues[1] }.toList()
        assertTrue("Apple icon paths found", paths.size >= 20)
        val missing = paths.filter { "\"$it\"" !in kotlin }
        assertEquals("Apple icon paths missing on Android", emptyList<String>(), missing)
        // Every tool maps to its drawing.
        for (t in EditorTool.values()) assertTrue("${t.raw} has an icon", Regex("EditorTool\\.${t.name} -> \\w+").containsMatchIn(kotlin))
        val editor = find("android/app/src/main/kotlin/dev/libreta/app/EditorScreen.kt").readText()
        assertTrue("tool buttons use AppIcons", "AppIcons.tool(t)" in editor)
        for (icon in listOf("Icons.Outlined.GridView", "Icons.Outlined.IosShare", "Icons.Outlined.MoreVert", "Icons.Outlined.HistoryEdu")) {
            assertTrue("$icon replaced by the mockup's icon", icon !in editor)
        }
    }
}
