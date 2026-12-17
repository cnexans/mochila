package dev.libreta.app.sync

import android.Manifest
import android.content.pm.PackageManager
import android.graphics.Bitmap
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.EncodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.BitMatrix
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import java.util.concurrent.Executors

/**
 * The pairing QR (RFC «Connection lifecycle» 3): drawn with ZXing core and read from the camera with CameraX plus
 * ZXing (dependency decision in THIRD_PARTY_NOTICES.md). Both stay on the device: no Play Services, no network.
 */
object SyncQrCodec {
    /** The QR modules for [text]: true is dark. Medium error correction and a 2-module quiet zone. */
    fun encode(text: String): BitMatrix = QRCodeWriter().encode(
        text, BarcodeFormat.QR_CODE, 0, 0,
        mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M, EncodeHintType.MARGIN to 2, EncodeHintType.CHARACTER_SET to "UTF-8"),
    )

    /** Reads a QR from a luminance plane (the Y plane of a camera frame), or null. */
    fun decode(luminance: ByteArray, width: Int, height: Int, rowStride: Int = width): String? = runCatching {
        val source = PlanarYUVLuminanceSource(luminance, rowStride, height, 0, 0, width, height, false)
        QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source)), mapOf(DecodeHintType.TRY_HARDER to true)).text
    }.getOrNull()

    fun bitmap(matrix: BitMatrix): Bitmap {
        val pixels = IntArray(matrix.width * matrix.height) { i -> if (matrix[i % matrix.width, i / matrix.width]) 0xFF000000.toInt() else 0xFFFFFFFF.toInt() }
        return Bitmap.createBitmap(pixels, matrix.width, matrix.height, Bitmap.Config.ARGB_8888)
    }
}

/** The QR for [text], black on white whatever the theme (scanners need the contrast), scaled without smoothing. */
@Composable
fun QrImage(text: String, modifier: Modifier = Modifier) {
    val bitmap = remember(text) { SyncQrCodec.bitmap(SyncQrCodec.encode(text)).asImageBitmap() }
    Image(bitmap, "Código QR para vincular", modifier, filterQuality = FilterQuality.None)
}

/** Camera preview that reports the first QR it reads. Asks for the camera permission only now. */
@Composable
fun QrScanner(onText: (String) -> Unit, onCancel: () -> Unit) {
    val context = LocalContext.current
    var granted by remember {
        mutableStateOf(ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
    }
    var denied by remember { mutableStateOf(false) }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted = it; denied = !it }
    // camera.any is not required by the manifest: a device without a usable camera, or one that fails to bind, says
    // so instead of a blank preview.
    var unavailable by remember { mutableStateOf(!context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) }
    if (unavailable) {
        ScannerUnavailable(onCancel)
        return
    }
    LaunchedEffect(Unit) { if (!granted) ask.launch(Manifest.permission.CAMERA) }
    Column {
        if (granted) CameraPreview(onText) { unavailable = true }
        if (denied) Text(
            "Sin acceso a la cámara. Permití la cámara en Ajustes o mostrá el código QR en este dispositivo.",
            Modifier.testTag("sync.cameraDenied"),
        )
        OutlinedButton(onCancel, Modifier.testTag("sync.scan.cancel")) { Text("Cancelar") }
    }
}

@Composable
private fun CameraPreview(onText: (String) -> Unit, onUnavailable: () -> Unit) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    val executor = remember { Executors.newSingleThreadExecutor() }
    val done = remember { java.util.concurrent.atomic.AtomicBoolean(false) }
    DisposableEffect(Unit) { onDispose { executor.shutdown() } }
    AndroidView(
        factory = { ctx ->
            val view = PreviewView(ctx)
            val future = ProcessCameraProvider.getInstance(ctx)
            future.addListener({
                val provider = future.get()
                val preview = Preview.Builder().build().also { it.surfaceProvider = view.surfaceProvider }
                val analysis = ImageAnalysis.Builder().setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build()
                analysis.setAnalyzer(executor) { image: ImageProxy ->
                    val text = image.use {
                        val plane = it.planes[0]
                        val bytes = ByteArray(plane.buffer.remaining()).also { b -> plane.buffer.get(b) }
                        SyncQrCodec.decode(bytes, it.width, it.height, plane.rowStride)
                    }
                    if (text != null && done.compareAndSet(false, true)) {
                        ContextCompat.getMainExecutor(context).execute { onText(text) }
                        // A code that is not for pairing («Ese código no es para vincular…») keeps the scanner open:
                        // read again shortly. An accepted one closes this view, which shuts the analyzer down.
                        view.postDelayed({ done.set(false) }, RESCAN_DELAY_MILLIS)
                    }
                }
                runCatching {
                    provider.unbindAll()
                    // The back camera when there is one, else any (camera.any: some tablets have only a front one).
                    val selector = listOf(CameraSelector.DEFAULT_BACK_CAMERA, CameraSelector.DEFAULT_FRONT_CAMERA)
                        .firstOrNull { runCatching { provider.hasCamera(it) }.getOrDefault(false) } ?: error("no camera")
                    provider.bindToLifecycle(owner, selector, preview, analysis)
                }.onFailure { onUnavailable() }
            }, ContextCompat.getMainExecutor(ctx))
            view
        },
        modifier = Modifier.fillMaxWidth().height(320.dp).testTag("sync.camera"),
        onRelease = { runCatching { ProcessCameraProvider.getInstance(context).get().unbindAll() } },
    )
}

/** How long the camera scanner waits before reading again after a code it handed over. */
private const val RESCAN_DELAY_MILLIS = 1_500L
