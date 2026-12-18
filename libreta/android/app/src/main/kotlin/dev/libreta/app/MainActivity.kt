package dev.libreta.app

import androidx.core.content.ContextCompat
import android.content.pm.PackageManager
import android.Manifest
import android.content.ClipData
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import java.io.File

/**
 * The single activity: edge-to-edge Compose UI (library ⇄ editor), system pickers (documents, photos, camera,
 * «Guardar en Archivos»), the share sheet, and documents shared or opened from other apps (`.libreta`, PDF, images).
 */
class MainActivity : ComponentActivity() {
    /**
     * The pen's orientation is read here, as the window received it: on its way down the view tree (Android 15) the
     * event loses it, and the canvas would read 0 (review round 4). [PenOrientation] hands it to the canvas.
     */
    override fun dispatchTouchEvent(ev: android.view.MotionEvent): Boolean {
        PenOrientation.record(ev)
        try {
            return super.dispatchTouchEvent(ev)
        } finally {
            PenOrientation.clear(ev)
        }
    }

    val vm: AppViewModel by viewModels()

    private var onImage: ((Uri) -> Unit)? = null
    private var onPhoto: ((Uri) -> Unit)? = null
    private var onPdf: ((Uri) -> Unit)? = null
    private var pendingPhoto: Uri? = null
    private var saveNotebook: String? = null

    private lateinit var openDocument: ActivityResultLauncher<Array<String>>
    private lateinit var openPdf: ActivityResultLauncher<Array<String>>
    private lateinit var pickMedia: ActivityResultLauncher<PickVisualMediaRequest>
    private lateinit var takePicture: ActivityResultLauncher<Uri>
    private lateinit var requestCamera: ActivityResultLauncher<String>
    private var onCameraPermission: ((Boolean) -> Unit)? = null
    private lateinit var createDocument: ActivityResultLauncher<String>

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        // Debug builds: start «Mis dispositivos» on a FakeSyncService scenario (UI tests, screenshots).
        dev.libreta.app.sync.SyncServices.applyDebugExtras(this, intent)
        val registry = LibraryConfig.activityResultsOverride ?: activityResultRegistry
        openDocument = registerForActivityResult(ActivityResultContracts.OpenDocument(), registry) { uri -> uri?.let { vm.importDocument(it) } }
        openPdf = registerForActivityResult(ActivityResultContracts.OpenDocument(), registry) { uri -> uri?.let { u -> onPdf?.invoke(u) }; onPdf = null }
        pickMedia = registerForActivityResult(ActivityResultContracts.PickVisualMedia(), registry) { uri -> uri?.let { u -> onImage?.invoke(u) }; onImage = null }
        takePicture = registerForActivityResult(ActivityResultContracts.TakePicture(), registry) { ok ->
            val uri = pendingPhoto
            if (ok && uri != null) onPhoto?.invoke(uri)
            onPhoto = null
            pendingPhoto = null
        }
        requestCamera = registerForActivityResult(ActivityResultContracts.RequestPermission(), registry) { ok ->
            onCameraPermission?.invoke(ok)
            onCameraPermission = null
        }
        createDocument = registerForActivityResult(ActivityResultContracts.CreateDocument(Exports.LIBRETA_MIME), registry) { uri ->
            val id = saveNotebook
            if (uri != null && id != null) vm.exportLibretaTo(id, uri)
            saveNotebook = null
        }

        val host = AppHost(
            importPdf = { openDocument.launch(arrayOf("application/pdf")) },
            importLibreta = { openDocument.launch(arrayOf(Exports.LIBRETA_MIME, "application/octet-stream", "application/json")) },
            pickImage = { cb -> onImage = cb; pickMedia.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
            takePhoto = { cb ->
                PhotoCapture.start(
                    granted = ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED,
                    request = { result -> onCameraPermission = result; requestCamera.launch(Manifest.permission.CAMERA) },
                    launch = {
                        runCatching {
                            val dir = File(cacheDir, "camera").apply { mkdirs() }
                            val f = File(dir, "foto-${System.currentTimeMillis()}.jpg")
                            val uri = FileProvider.getUriForFile(this, "$packageName.files", f)
                            pendingPhoto = uri
                            onPhoto = cb
                            takePicture.launch(uri)
                        }.onFailure { vm.message("No hay una cámara disponible") }
                    },
                    denied = { vm.message(PhotoCapture.DENIED_MESSAGE) },
                )
            },
            pickPdf = { cb -> onPdf = cb; openPdf.launch(arrayOf("application/pdf")) },
            share = ::share,
            saveLibreta = { id, title ->
                saveNotebook = id
                createDocument.launch(Formatting.fileName(title, "libreta"))
            },
            copyImage = ::copyImage,
        )

        setContent {
            LibretaTheme {
                val snackbar = remember { SnackbarHostState() }
                val screen by vm.screen.collectAsState()
                val editor by vm.editor.collectAsState()
                LaunchedEffect(Unit) { vm.messages.collect { snackbar.showSnackbar(it) } }
                val model = editor
                // Keyed on the editor instance: reopening the notebook that is on screen (a package from Lecturas
                // arriving while it is open) composes a fresh editor and canvas that open at the page `openNotebook`
                // chose, like a cold open (the AndroidView kept the first canvas, so the old page stayed on screen).
                if (screen is Screen.Editor && model != null) key(model) { EditorScreen(vm, model, host, snackbar) }
                else LibraryScreen(vm, host, snackbar)
                ShareTargetDialog(vm)
            }
        }
        if (savedInstanceState == null) handleIntent(intent)
    }

    /**
     * The activity is not recreated for a theme change (`uiMode` in `configChanges`), so the system bars' icons are set
     * again for the new theme: dark icons on the light bars, light icons on the dark ones (review round 4: they kept the
     * old theme's and became unreadable until the next launch).
     */
    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        enableEdgeToEdge()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // Debug e2e hooks also arrive on a running activity (`am start` with extras, singleTop).
        dev.libreta.app.sync.SyncServices.applyDebugExtras(this, intent)
        handleIntent(intent)
    }

    /** VIEW (open a `.libreta` / PDF) and SEND (images → a notebook; documents → import). */
    private fun handleIntent(intent: Intent?) {
        intent ?: return
        when (intent.action) {
            Intent.ACTION_VIEW -> intent.data?.let { vm.importDocument(it) }
            Intent.ACTION_SEND -> {
                val uri = streamOf(intent) ?: return
                if (intent.type?.startsWith("image/") == true) vm.offerShare(listOf(uri)) else vm.importDocument(uri)
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val uris = streamsOf(intent)
                if (intent.type?.startsWith("image/") == true) vm.offerShare(uris) else uris.forEach { vm.importDocument(it, open = false) }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun streamOf(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java) else intent.getParcelableExtra(Intent.EXTRA_STREAM)

    @Suppress("DEPRECATION")
    private fun streamsOf(intent: Intent): List<Uri> =
        (if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java) else intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM))
            ?: emptyList()

    /** The system share sheet for an exported file. */
    fun share(file: File, mime: String) {
        lastShared = file
        LibraryConfig.shareOverride?.let { it(file, mime); return }
        val uri = FileProvider.getUriForFile(this, "$packageName.files", file)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            clipData = ClipData.newRawUri(file.name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        runCatching { startActivity(Intent.createChooser(send, file.name)) }.onFailure { vm.message("No hay apps para compartir") }
    }

    /** Copies an image (Captura / copied selection) to the system clipboard as a PNG. */
    private fun copyImage(bitmap: Bitmap) {
        runCatching {
            val dir = File(cacheDir, "clipboard").apply { mkdirs() }
            dir.listFiles()?.forEach { it.delete() }
            val f = File(dir, "captura-${System.currentTimeMillis()}.png")
            f.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            val uri = FileProvider.getUriForFile(this, "$packageName.files", f)
            val cm = getSystemService(android.content.ClipboardManager::class.java)
            cm?.setPrimaryClip(ClipData.newUri(contentResolver, "Captura", uri))
        }
    }

    companion object {
        /** The last file handed to the share sheet (instrumented tests read it instead of driving the chooser). */
        @Volatile
        var lastShared: File? = null
    }
}

/** Images shared to Libreta: which notebook gets them (new page at the end). */
@Composable
private fun ShareTargetDialog(vm: AppViewModel) {
    val share by vm.share.collectAsState()
    val library by vm.library.collectAsState()
    if (share == null) return
    AlertDialog(
        onDismissRequest = vm::dismissShare,
        title = { Text("Añadir a una libreta") },
        text = {
            Column {
                TextButton({ vm.addSharedImages(null) }, Modifier.testTag("share.new")) { Text("Nueva libreta") }
                LazyColumn(Modifier.heightIn(max = 360.dp)) {
                    items(library.notebooks) { s ->
                        Text(
                            s.notebook.title,
                            Modifier.fillMaxWidth().clickable { vm.addSharedImages(s.notebook.id) }.padding(12.dp),
                        )
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(vm::dismissShare) { Text("Cancelar") } },
    )
}
