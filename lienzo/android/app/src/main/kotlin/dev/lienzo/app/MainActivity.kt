package dev.lienzo.app

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.runtime.getValue
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import dev.lienzo.core.Item
import dev.lienzo.core.YouTube
import kotlinx.coroutines.launch

/**
 * The app: board canvas, board tree and activity (see [LienzoApp]). Also opens `.lienzo` files and
 * `lienzo://` deep links handed over by other apps (`ACTION_VIEW`, and `ACTION_SEND` for files).
 */
class MainActivity : ComponentActivity() {
    val library: LibraryViewModel by viewModels()

    /*
     * What the open system picker is for. The process may be killed while the picker is in front (Samsung does so
     * readily), and its result then reaches a new activity: both are kept in the saved instance state.
     */
    /** World point where picked images go (the visible canvas centre when the picker opened). */
    private var imageTarget: Pair<Double, Double> = 0.0 to 0.0
    /** Board that "Guardar .lienzo en Archivos" is saving. */
    private var exportBoardId: String? = null

    private val results: ActivityResultRegistry get() = LibraryConfig.activityResultsOverride ?: activityResultRegistry

    // Files from other apps rarely carry the .lienzo MIME type: accept any file, the decoder validates it.
    private val importPicker = registerForActivityResult(ActivityResultContracts.OpenDocument(), results) { uri ->
        if (uri != null) library.importArchive(uri)
    }
    private val imagePicker = registerForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(MAX_PICKED_IMAGES), results) { uris ->
        if (uris.isNotEmpty()) library.addImages(uris, imageTarget.first, imageTarget.second)
    }
    private val savePicker = registerForActivityResult(ActivityResultContracts.CreateDocument(LIENZO_MIME), results) { uri ->
        if (uri == null) return@registerForActivityResult
        val board = exportBoardId
        exportBoardId = null
        // The picker has already created the (empty) document: never leave it behind without its content.
        if (board == null) library.exportLost(uri) else library.exportToUri(board, uri)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // Sync between the user's devices: builds the controller and its lifecycle hooks once; idle until consent.
        dev.lienzo.app.sync.SyncServices.start(this)
        // Debug builds: start «Dispositivos» on a FakeSyncService scenario (UI tests, screenshots), or the e2e hooks.
        dev.lienzo.app.sync.SyncServices.applyDebugExtras(this, intent)
        savedInstanceState?.let { state ->
            exportBoardId = state.getString(STATE_EXPORT_BOARD)
            state.getDoubleArray(STATE_IMAGE_TARGET)?.takeIf { it.size == 2 }?.let { imageTarget = it[0] to it[1] }
        }
        if (savedInstanceState == null) handle(intent)
        val host = AppHost(
            importArchive = { importPicker.launch(arrayOf(LIENZO_MIME, "application/octet-stream", "application/json", "*/*")) },
            pickImages = { cx, cy ->
                imageTarget = cx to cy
                imagePicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
            },
            shareExport = ::shareExport,
            saveExport = { boardId, title ->
                exportBoardId = boardId
                savePicker.launch(Formatting.exportFileName(title))
            },
            openUrl = ::openUrl,
            openYouTube = ::openYouTube,
            copy = ::copy,
            clipboard = ::readClipboard,
        )
        // Follow the library's change log only while visible (no polling in the background).
        lifecycleScope.launch { repeatOnLifecycle(Lifecycle.State.STARTED) { library.observeChanges() } }
        setContent {
            LienzoTheme {
                val state by library.state.collectAsStateWithLifecycle()
                LienzoApp(state, library, host)
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        exportBoardId?.let { outState.putString(STATE_EXPORT_BOARD, it) }
        outState.putDoubleArray(STATE_IMAGE_TARGET, doubleArrayOf(imageTarget.first, imageTarget.second))
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // Debug e2e hooks also arrive on a running activity (`am start` with extras, singleTop).
        dev.lienzo.app.sync.SyncServices.applyDebugExtras(this, intent)
        handle(intent)
    }

    /**
     * `ACTION_VIEW` of a `.lienzo` (imported as a new root board tree) or of a `lienzo://` deep link, and
     * `ACTION_SEND` of a `.lienzo` ("Compartir" → "Importar en Lienzo").
     */
    private fun handle(intent: Intent?) {
        when (val target = incoming(intent)) {
            is Incoming.DeepLink -> library.openDeepLink(target.url)
            is Incoming.Archive -> library.importArchive(target.uri)
            null -> Unit
        }
    }

    private fun shareExport(boardId: String) {
        lifecycleScope.launch {
            runCatching { library.exportToCache(boardId) }
                .onSuccess { file ->
                    val uri = FileProvider.getUriForFile(this@MainActivity, "$packageName.files", file)
                    val send = Intent(Intent.ACTION_SEND)
                        .setType(LIENZO_MIME)
                        .putExtra(Intent.EXTRA_STREAM, uri)
                        .putExtra(Intent.EXTRA_TITLE, file.name)
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    send.clipData = ClipData.newRawUri(file.name, uri)
                    // Lienzo accepts .lienzo shares itself ("Importar en Lienzo"): not a useful target for its own export.
                    val chooser = Intent.createChooser(send, "Compartir «${file.nameWithoutExtension}»")
                        .putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, arrayOf(ComponentName(this@MainActivity, MainActivity::class.java)))
                    startActivity(chooser)
                }
                .onFailure(library::exportFailed)
        }
    }

    private fun openUrl(url: String) {
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))
        } catch (e: ActivityNotFoundException) {
            library.notify("No hay ninguna app para abrir $url")
        }
    }

    /** The YouTube app when installed, else the browser. */
    private fun openYouTube(item: Item) {
        val id = item.content.videoId ?: item.content.url?.let { YouTube.videoId(it) }
        if (id != null) {
            try {
                startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("vnd.youtube:$id")))
                return
            } catch (_: ActivityNotFoundException) {
            }
        }
        openUrl(item.content.url ?: id?.let { YouTube.watchURL(it) } ?: return)
    }

    /**
     * What "Pegar" finds on the clipboard: its text, or the images copied in another app ("Copiar imagen" in
     * Chrome, a copied screenshot), which are content URIs that `coerceToText` turns into "".
     */
    private fun readClipboard(): ClipboardContent? {
        val clip = getSystemService(ClipboardManager::class.java)?.primaryClip ?: return null
        val texts = ArrayList<String>()
        val images = ArrayList<String>()
        for (i in 0 until clip.itemCount) {
            val item = clip.getItemAt(i)
            val uri = item.uri
            if (item.text.isNullOrEmpty() && item.htmlText.isNullOrEmpty() && uri != null && isImage(uri, clip.description)) {
                images += uri.toString()
            } else {
                item.coerceToText(this)?.toString()?.let { texts += it }
            }
        }
        return PasteContent.fromClipboard(texts, images)
    }

    /** An image URI on the clipboard: its provider says so, or (provider silent) the clip's description does. */
    private fun isImage(uri: Uri, description: ClipDescription): Boolean {
        val type = runCatching { contentResolver.getType(uri) }.getOrNull()
        return type?.startsWith("image/") ?: description.hasMimeType("image/*")
    }

    private fun copy(label: String, text: String) {
        getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText(label, text))
        // Android 13+ confirms clipboard writes itself.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) library.notify("$label copiado")
    }

    /** What an intent from another app asks MainActivity to open. */
    sealed interface Incoming {
        data class DeepLink(val url: String) : Incoming
        data class Archive(val uri: Uri) : Incoming
    }

    companion object {
        /** MIME type of `.lienzo` archives (docs/SPEC-MOBILE.md). */
        const val LIENZO_MIME = "application/vnd.lienzo+json"
        private const val MAX_PICKED_IMAGES = 20
        private const val STATE_EXPORT_BOARD = "lienzo.exportBoard"
        private const val STATE_IMAGE_TARGET = "lienzo.imageTarget"

        /** `lienzo://` deep link or `.lienzo` file carried by `intent` (`ACTION_VIEW` data, `ACTION_SEND` stream), if any. */
        fun incoming(intent: Intent?): Incoming? = when (intent?.action) {
            Intent.ACTION_VIEW -> intent.data?.let { data ->
                if (data.scheme == "lienzo") Incoming.DeepLink(data.toString()) else Incoming.Archive(data)
            }
            Intent.ACTION_SEND -> (intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                ?: intent.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri)?.let { Incoming.Archive(it) }
            else -> null
        }
    }
}
