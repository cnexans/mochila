package dev.libreta.app

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

/**
 * The consent dialog of «Escritura a texto» (docs/SPEC.md, verbatim): «Descargar» starts the one-time model download —
 * the only network access of the app; «Ahora no» leaves everything as it is (the tool then explains how to get it).
 */
@Composable
fun HandwritingConsentDialog(model: EditorModel, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Escritura a texto") },
        text = { Text(HandwritingModel.CONSENT) },
        confirmButton = {
            TextButton({
                onDismiss()
                HandwritingModel.download { ok ->
                    model.message(if (ok) "Modelo de escritura listo: ya funciona sin conexión" else "No se pudo descargar el modelo de escritura")
                }
            }, Modifier.testTag("handwriting.download")) { Text("Descargar") }
        },
        dismissButton = { TextButton(onDismiss, Modifier.testTag("handwriting.notNow")) { Text("Ahora no") } },
    )
}

/**
 * The contextual row of «Escritura a texto»: how it works, or how to get the model. The hint wraps (up to three lines)
 * beside the button, so «Descargar modelo» is always on screen, also on a phone.
 */
private val compactButton = androidx.compose.foundation.layout.PaddingValues(horizontal = 8.dp, vertical = 8.dp)

@Composable
fun HandwritingRow(onDialog: (EditorDialog) -> Unit, modifier: Modifier = Modifier) {
    val state by HandwritingModel.state.collectAsState()
    val style = MaterialTheme.typography.bodySmall
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = modifier.testTag("handwriting.row")) {
        when {
            HandwritingModel.ready -> Text("Escribí con el lápiz: tras una pausa, la escritura se convierte en texto.", style = style,
                maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(horizontal = 8.dp))
            state == HandwritingModel.State.DOWNLOADING -> {
                CircularProgressIndicator(Modifier.padding(start = 8.dp).size(18.dp), strokeWidth = 2.dp)
                Text("Descargando el modelo de escritura…", style = style, maxLines = 3, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).testTag("handwriting.downloading"))
                TextButton(HandwritingModel::cancel, Modifier.testTag("handwriting.cancel")) { Text("Cancelar") }
            }
            // Offline or failed: why, and what to do; the ink stays ink meanwhile.
            state == HandwritingModel.State.OFFLINE || state == HandwritingModel.State.FAILED -> {
                Text(
                    if (state == HandwritingModel.State.OFFLINE) HandwritingModel.OFFLINE_MESSAGE else HandwritingModel.FAILED_MESSAGE,
                    style = style, maxLines = 3, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).padding(start = 8.dp).testTag("handwriting.problem"),
                )
                TextButton(HandwritingModel::retry, Modifier.testTag("handwriting.retry"), contentPadding = compactButton) { Text("Reintentar") }
                TextButton(HandwritingModel::cancel, Modifier.testTag("handwriting.cancel"), contentPadding = compactButton) { Text("Cancelar") }
            }
            else -> {
                Text("Hace falta el modelo de escritura en español (20 MB, una sola vez); mientras tanto, la escritura queda como tinta.",
                    style = style, maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(start = 8.dp).testTag("handwriting.hint"))
                TextButton({ onDialog(EditorDialog.HandwritingConsent) }, Modifier.testTag("handwriting.getModel")) { Text("Descargar modelo") }
            }
        }
    }
}

/**
 * Lasso → «Convertir a texto» (the Apple apps' conversion sheet): what was recognized, editable, then «Convertir»
 * replaces the ink — or keeps it and adds the text under it.
 */
@Composable
fun ConvertDialog(model: EditorModel, pageId: String, strokeIds: List<String>, onDismiss: () -> Unit) {
    var recognizing by remember { mutableStateOf(true) }
    var text by remember { mutableStateOf("") }
    var keepInk by remember { mutableStateOf(false) }
    LaunchedEffect(pageId, strokeIds) {
        val strokes = model.loadedElements(pageId).filter { it.id in strokeIds }
        val r = runCatching { HandwritingModel.recognize(strokes) }.getOrNull()
        if (text.isEmpty()) text = r?.text ?: ""
        if (r == null) model.message("No se pudo reconocer la escritura")
        recognizing = false
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Convertir a texto") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (recognizing) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                        Text("Reconociendo la escritura…")
                    }
                } else {
                    OutlinedTextField(
                        text, { text = it }, label = { Text("Texto reconocido") },
                        modifier = Modifier.fillMaxWidth().heightIn(min = 120.dp).testTag("convert.text"),
                    )
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(keepInk, { keepInk = it }, Modifier.testTag("convert.keepInk"))
                        Text("Mantener la tinta y añadir el texto debajo")
                    }
                }
            }
        },
        confirmButton = {
            TextButton({
                model.replaceInkWithText(pageId, strokeIds, text, keepInk)
                if (!keepInk) model.clearSelection()
                onDismiss()
            }, Modifier.testTag("convert.apply"), enabled = !recognizing && text.isNotBlank()) { Text("Convertir") }
        },
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}
