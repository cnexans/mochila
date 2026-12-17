package dev.libreta.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * CA15 on Android (docs/SPEC.md): the app uses the network for two consented things only, the one-time download of
 * the handwriting model and sync between the user's own devices («Mis dispositivos»). No other source file may use a
 * network API: the download (and the local "is it downloaded?" check) live in Handwriting.kt, and sync lives in the
 * `sync` package (dev.libreta.app.sync), off until the user turns it on. NoNetworkTest checks the same at run time.
 */
class NetworkSourceTest {
    private fun sources(): List<File> {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null && !File(dir, "app/src/main/kotlin").isDirectory && !File(dir, "src/main/kotlin/dev/libreta/app").isDirectory) dir = dir.parentFile
        val root = if (File(dir, "src/main/kotlin/dev/libreta/app").isDirectory) File(dir, "src/main") else File(dir, "app/src/main")
        return root.walkTopDown().filter { it.isFile && (it.extension == "kt" || it.extension == "java" || it.extension == "xml") }.toList()
    }

    private val network = Regex(
        "java\\.net\\.|javax\\.net\\.|HttpURLConnection|HttpsURLConnection|\\bokhttp|\\bSocket\\(|URLConnection|DownloadManager|" +
            "RemoteModelManager|\\.download\\(|loadUrl\\(|\"https?://(?!schemas\\.android\\.com)|android\\.net\\.http|Cronet|Volley|Retrofit",
    )

    private fun inSyncPackage(f: File) = f.invariantSeparatorsPath.contains("/kotlin/dev/libreta/app/sync/")

    /** The sync package exists and is the only one that may import the engine's network module (dev.mochila.sync.net). */
    @Test
    fun syncNetworkStaysInTheSyncPackage() {
        val files = sources()
        assertTrue("the sync package exists", files.any(::inSyncPackage))
        val outside = files.filter { !inSyncPackage(it) && Regex("import dev\\.mochila\\.sync\\.net\\b").containsMatchIn(it.readText()) }.map { it.name }
        assertEquals("dev.mochila.sync.net imported outside the sync package", emptyList<String>(), outside)
    }

    @Test
    fun onlyTheConsentedModelDownloadUsesTheNetwork() {
        val files = sources()
        assertTrue("sources found", files.size > 20)
        val hits = files.flatMap { f ->
            f.readLines().withIndex()
                .filter { (_, line) -> !line.trimStart().startsWith("//") && !line.trimStart().startsWith("*") && network.containsMatchIn(line) }
                .map { (i, line) -> "${f.name}:${i + 1}: ${line.trim()}" to f }
        }.filterNot { (_, f) -> inSyncPackage(f) }.map { it.first }
        val outside = hits.filterNot { it.startsWith("Handwriting.kt:") || it.startsWith("HandwritingUi.kt:") && "HandwritingModel.download" in it }
        assertEquals("network code outside the handwriting model download and the sync package: $outside", emptyList<String>(), outside)
        // The download itself is one call, behind the consent dialog.
        assertEquals(1, hits.count { "RemoteModelManager.getInstance().download(" in it })
        val ui = files.first { it.name == "HandwritingUi.kt" }.readText()
        assertTrue("the download starts from «Descargar» of the consent dialog",
            Regex("TextButton\\(\\{[^}]*HandwritingModel\\.download", RegexOption.DOT_MATCHES_ALL).containsMatchIn(ui))
        assertEquals(1, files.sumOf { f -> Regex("HandwritingModel\\.download\\b").findAll(f.readText()).count() })
    }
}
