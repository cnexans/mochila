package dev.libreta.app

import android.graphics.Bitmap
import android.net.Uri
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.shape.RoundedCornerShape
import dev.libreta.core.CoverSpec
import dev.libreta.core.Folder
import dev.libreta.core.Page
import dev.libreta.core.PaperSpec
import java.io.File

/** What screens ask of the activity: system pickers, share sheet, clipboard. */
class AppHost(
    val importPdf: () -> Unit = {},
    val importLibreta: () -> Unit = {},
    val pickImage: ((Uri) -> Unit) -> Unit = {},
    val takePhoto: ((Uri) -> Unit) -> Unit = {},
    val pickPdf: ((Uri) -> Unit) -> Unit = {},
    val share: (File, String) -> Unit = { _, _ -> },
    val saveLibreta: (notebookId: String, title: String) -> Unit = { _, _ -> },
    val copyImage: (Bitmap) -> Unit = {},
)

/** A cover rendered by the core (CoverRenderer) off the main thread. */
@Composable
fun CoverImage(
    render: RenderService, cover: CoverSpec, title: String, paper: PaperSpec, widthPx: Int, firstPage: Page?,
    modifier: Modifier = Modifier, description: String? = null,
) {
    val bitmap by produceState<Bitmap?>(null, cover, title, paper, widthPx, firstPage?.id, firstPage?.updatedAt) {
        value = runCatching { render.coverAsync(cover, title, paper, widthPx, firstPage) }.getOrNull()
    }
    Box(modifier.clip(RoundedCornerShape(6.dp))) {
        bitmap?.let { Image(it.asImageBitmap(), description, Modifier.fillMaxWidth(), contentScale = ContentScale.FillWidth) }
    }
}

/** A page thumbnail (`versionKey` changes when the page's content changes). */
@Composable
fun PageThumbnail(render: RenderService, page: Page, widthPx: Int, versionKey: String, modifier: Modifier = Modifier, description: String? = null) {
    val bitmap by produceState<Bitmap?>(null, page, widthPx, versionKey) {
        value = runCatching { render.thumbnailAsync(page, widthPx, versionKey = versionKey) }.getOrNull()
    }
    // The page's shape is reserved before the bitmap arrives, so whatever holds the thumbnail measures its final size
    // at once (review round 4: the pages sheet of a 1–3 page notebook opened at the empty thumbnails' height and the
    // drawn ones ran off the screen).
    val ratio = (page.paper.width / page.paper.height).toFloat().takeIf { it.isFinite() && it > 0f } ?: (1f / 1.414f)
    Box(modifier.aspectRatio(ratio).background(androidx.compose.ui.graphics.Color(dev.libreta.core.PaperPalette.colors(page.paper.color).paper.argb))) {
        bitmap?.let { Image(it.asImageBitmap(), description, Modifier.fillMaxSize(), contentScale = ContentScale.Fit) }
    }
}

@Composable
fun TextInputDialog(
    title: String, initial: String, confirm: String, label: String = "Nombre",
    onDismiss: () -> Unit, onConfirm: (String) -> Unit,
) {
    var value by remember { mutableStateOf(TextFieldValue(initial, TextRange(0, initial.length))) }
    val focus = remember { FocusRequester() }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            OutlinedTextField(
                value, { value = it }, label = { Text(label) }, singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { if (value.text.isNotBlank()) onConfirm(value.text) }),
                modifier = Modifier.focusRequester(focus).testTag("dialog.input"),
            )
            LaunchedEffect(Unit) { focus.requestFocus() }
        },
        confirmButton = { TextButton({ onConfirm(value.text) }, enabled = value.text.isNotBlank(), modifier = Modifier.testTag("dialog.confirm")) { Text(confirm) } },
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

@Composable
fun ConfirmDialog(
    title: String, text: String, confirm: String, onDismiss: () -> Unit, destructive: Boolean = false, onConfirm: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(text) },
        confirmButton = {
            TextButton(
                onConfirm, modifier = Modifier.testTag("dialog.confirm"),
                colors = if (destructive) androidx.compose.material3.ButtonDefaults.textButtonColors(contentColor = androidx.compose.material3.MaterialTheme.colorScheme.error)
                else androidx.compose.material3.ButtonDefaults.textButtonColors(),
            ) { Text(confirm) }
        },
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

/** «Mover a…»: the library root or any folder (except `excluded` and its subtree). */
@Composable
fun FolderPickerDialog(title: String, folders: List<Folder>, excluded: String?, onDismiss: () -> Unit, onPick: (String?) -> Unit) {
    val blocked = HashSet<String>()
    if (excluded != null) {
        blocked += excluded
        var changed = true
        while (changed) {
            changed = false
            for (f in folders) if (f.parentId in blocked && blocked.add(f.id)) changed = true
        }
    }
    fun depth(f: Folder): Int {
        var d = 0
        var p = f.parentId
        while (p != null && d < 20) { d++; p = folders.firstOrNull { it.id == p }?.parentId }
        return d
    }
    val ordered = ArrayList<Folder>()
    fun add(parent: String?) {
        for (f in folders.filter { it.parentId == parent }.sortedBy { it.sortKey }) { ordered += f; add(f.id) }
    }
    add(null)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            LazyColumn(Modifier.heightIn(max = 360.dp)) {
                item {
                    Row(Modifier.fillMaxWidth().clickable { onPick(null) }.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Outlined.Home, null)
                        Text("Biblioteca", Modifier.padding(start = 12.dp))
                    }
                }
                items(ordered.filter { it.id !in blocked }) { f ->
                    Row(
                        Modifier.fillMaxWidth().clickable { onPick(f.id) }.testTag("pick:" + f.title).padding(start = (12 + 16 * depth(f)).dp, top = 12.dp, bottom = 12.dp, end = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.Outlined.Folder, null)
                        Text(f.title, Modifier.padding(start = 12.dp))
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

/** Search snippets mark matches with « »: shown in bold. */
@Composable
fun Snippet(text: String, modifier: Modifier = Modifier) {
    val annotated = androidx.compose.ui.text.buildAnnotatedString {
        var i = 0
        while (i < text.length) {
            val open = text.indexOf('«', i)
            if (open < 0) { append(text.substring(i)); break }
            append(text.substring(i, open))
            val close = text.indexOf('»', open + 1)
            if (close < 0) { append(text.substring(open)); break }
            pushStyle(androidx.compose.ui.text.SpanStyle(fontWeight = androidx.compose.ui.text.font.FontWeight.Bold))
            append(text.substring(open + 1, close))
            pop()
            i = close + 1
        }
    }
    Text(annotated, modifier, style = MaterialTheme.typography.bodySmall, maxLines = 2)
}


/** An export in progress (PDF pages done of total), with «Cancelar». Nothing when no export runs. */
@Composable
fun ExportProgressBar(vm: AppViewModel, modifier: Modifier = Modifier) {
    val progress by vm.export.collectAsState()
    val p = progress ?: return
    androidx.compose.material3.Surface(
        color = MaterialTheme.colorScheme.surfaceContainerHigh, shape = RoundedCornerShape(12.dp),
        shadowElevation = 4.dp, modifier = modifier.testTag("export.progress"),
    ) {
        Row(Modifier.padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                val text = if (p.total > 0) "Exportando ${p.label}… ${p.done} de ${p.total}" else "Exportando ${p.label}…"
                Text(text, style = MaterialTheme.typography.bodySmall)
                if (p.total > 0) {
                    androidx.compose.material3.LinearProgressIndicator(
                        progress = { p.done.toFloat() / p.total }, modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
                    )
                } else {
                    androidx.compose.material3.LinearProgressIndicator(Modifier.fillMaxWidth().padding(top = 4.dp))
                }
            }
            TextButton(vm::cancelExport, Modifier.testTag("export.cancel")) { Text("Cancelar") }
        }
    }
}
