package dev.lienzo.app

import android.annotation.SuppressLint
import android.webkit.WebChromeClient
import android.webkit.WebView
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import coil.compose.AsyncImage
import dev.lienzo.core.BoardListEntry
import dev.lienzo.core.Connection
import dev.lienzo.core.ConnectionPreset
import dev.lienzo.core.Item
import dev.lienzo.core.URLTools
import dev.lienzo.core.YouTube
import java.io.File

/** One-field prompt ("Nuevo tablero", "Renombrar", "Enlace"…). */
@Composable
fun TextPromptDialog(
    title: String,
    label: String,
    initial: String = "",
    confirm: String = "Aceptar",
    keyboardType: KeyboardType = KeyboardType.Text,
    validate: (String) -> Boolean = { it.isNotBlank() },
    /** Why the text cannot be accepted, shown under the field (the button is disabled when `validate` fails). */
    problem: (String) -> String? = { null },
    onDismiss: () -> Unit,
    onConfirm: (String) -> Unit,
) {
    var text by remember { mutableStateOf(initial) }
    val error = problem(text)
    val focus = remember { FocusRequester() }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            OutlinedTextField(
                value = text, onValueChange = { text = it }, label = { Text(label) }, singleLine = true,
                isError = error != null,
                supportingText = error?.let { { Text(it, modifier = Modifier.testTag("prompt.error")) } },
                keyboardOptions = KeyboardOptions(keyboardType = keyboardType, imeAction = ImeAction.Done),
                keyboardActions = androidx.compose.foundation.text.KeyboardActions(onDone = { if (validate(text)) onConfirm(text) }),
                modifier = Modifier.fillMaxWidth().focusRequester(focus).testTag("prompt.field"),
            )
            // The dialog has its own window and composition: request focus once the field is attached there.
            LaunchedEffect(Unit) { focus.requestFocus() }
        },
        confirmButton = {
            TextButton(onClick = { onConfirm(text) }, enabled = validate(text), modifier = Modifier.testTag("prompt.confirm")) { Text(confirm) }
        },
        dismissButton = { TextButton(onClick = onDismiss, modifier = Modifier.testTag("prompt.cancel")) { Text("Cancelar") } },
        modifier = Modifier.testTag("prompt"),
    )
}

/** Title + URL of a link card. */
@Composable
fun EditLinkDialog(item: Item, onDismiss: () -> Unit, onSave: (title: String, url: String) -> Unit) {
    var title by remember { mutableStateOf(item.content.title ?: "") }
    var url by remember { mutableStateOf(item.content.url ?: "") }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Editar enlace") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(title, { title = it }, label = { Text("Título") }, singleLine = true, modifier = Modifier.fillMaxWidth().testTag("prompt.field"))
                val badUrl = url.isNotBlank() && URLTools.normalize(url.trim()) == null
                OutlinedTextField(
                    url, { url = it }, label = { Text("URL") }, singleLine = true,
                    isError = badUrl, supportingText = if (badUrl) ({ Text("La dirección no es válida") }) else null,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri), modifier = Modifier.fillMaxWidth().testTag("prompt.url"),
                )
            }
        },
        confirmButton = {
            TextButton(onClick = { onSave(title, url) }, enabled = URLTools.normalize(url.trim()) != null, modifier = Modifier.testTag("prompt.confirm")) { Text("Guardar") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancelar") } },
    )
}

/** A connection: edit its label, choose its form, bend it by hand or delete it. */
@Composable
fun ConnectionDialog(
    connection: Connection, fromTitle: String, toTitle: String, onDismiss: () -> Unit, onSave: (String) -> Unit, onDelete: () -> Unit,
    /** Both also keep the typed label. */
    onForm: (ConnectionPreset, String) -> Unit, onBend: (String) -> Unit,
) {
    var label by remember { mutableStateOf(connection.label ?: "") }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Conexión") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("$fromTitle → $toTitle", style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                OutlinedTextField(label, { label = it }, label = { Text("Etiqueta") }, singleLine = true, modifier = Modifier.fillMaxWidth().testTag("connection.label"))
                Text("Forma", style = MaterialTheme.typography.labelLarge)
                ConnectionFormRow(
                    connection.shape, tint = MaterialTheme.colorScheme.onSurfaceVariant, selected = MaterialTheme.colorScheme.primary,
                    onPick = { onForm(it, label) },
                )
                TextButton(onClick = { onBend(label) }, modifier = Modifier.testTag("connection.bend")) { Text("Doblar a mano") }
            }
        },
        confirmButton = { TextButton(onClick = { onSave(label) }, modifier = Modifier.testTag("connection.save")) { Text("Guardar") } },
        dismissButton = {
            TextButton(onClick = onDelete, modifier = Modifier.testTag("connection.delete")) { Text("Eliminar conexión", color = MaterialTheme.colorScheme.error) }
        },
    )
}

@Composable
fun ConfirmDialog(title: String, text: String, confirm: String, destructive: Boolean = true, onDismiss: () -> Unit, onConfirm: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(text) },
        confirmButton = {
            TextButton(onClick = onConfirm, modifier = Modifier.testTag("confirm.ok")) {
                Text(confirm, color = if (destructive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary)
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancelar") } },
    )
}

/** Inline YouTube player (IFrame embed from youtube-nocookie in a WebView), with "Abrir en YouTube". */
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun VideoPlayerDialog(item: Item, onOpenExternal: () -> Unit, onDismiss: () -> Unit) {
    val videoId = item.content.videoId ?: item.content.url?.let { YouTube.videoId(it) }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(shape = RoundedCornerShape(16.dp), color = Color.Black, modifier = Modifier.fillMaxWidth(0.96f).testTag("video.player")) {
            Column {
                Box(Modifier.fillMaxWidth().aspectRatio(16f / 9f)) {
                    if (videoId != null) {
                        val html = """
                            <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
                            <style>html,body{margin:0;height:100%;background:#000}iframe{border:0;width:100%;height:100%}</style></head>
                            <body><iframe src="${YouTube.embedURL(videoId)}?autoplay=1&playsinline=1&rel=0&modestbranding=1&origin=$PLAYER_ORIGIN"
                            allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen referrerpolicy="strict-origin-when-cross-origin"></iframe></body></html>
                        """.trimIndent()
                        AndroidView(
                            factory = { ctx ->
                                WebView(ctx).apply {
                                    settings.javaScriptEnabled = true
                                    settings.domStorageEnabled = true
                                    settings.mediaPlaybackRequiresUserGesture = false
                                    webChromeClient = WebChromeClient()
                                    setBackgroundColor(android.graphics.Color.BLACK)
                                    loadDataWithBaseURL(PLAYER_ORIGIN, html, "text/html", "utf-8", null)
                                }
                            },
                            onRelease = { it.destroy() },
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
                Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(item.content.title ?: "YouTube", color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(start = 8.dp))
                    TextButton(onClick = onOpenExternal, modifier = Modifier.testTag("video.openExternal")) {
                        Text("Abrir en YouTube", color = Color.White)
                        Icon(Icons.AutoMirrored.Filled.OpenInNew, null, tint = Color.White, modifier = Modifier.padding(start = 4.dp).size(16.dp))
                    }
                    IconButton(onClick = onDismiss, modifier = Modifier.testTag("video.close")) { Icon(Icons.Filled.Close, "Cerrar", tint = Color.White) }
                }
            }
        }
    }
}

private const val PLAYER_ORIGIN = "https://lienzo.app"

/** Full-screen image (pinch to zoom). */
@Composable
fun ImageViewerDialog(file: File?, title: String?, onDismiss: () -> Unit) {
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black).testTag("image.viewer")) {
            AsyncImage(
                model = file, contentDescription = title ?: "Imagen", contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxSize()
                    .pointerInput(Unit) {
                        detectTransformGestures { _, pan, zoom, _ ->
                            scale = (scale * zoom).coerceIn(1f, 8f)
                            offset = if (scale == 1f) Offset.Zero else offset + pan
                        }
                    }
                    .graphicsLayer { scaleX = scale; scaleY = scale; translationX = offset.x; translationY = offset.y },
            )
            IconButton(onClick = onDismiss, modifier = Modifier.align(Alignment.TopStart).padding(16.dp).testTag("image.close")) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, "Cerrar", tint = Color.White)
            }
        }
    }
}

/** Picks a board, then optionally one of its cards, for a reference card. */
@Composable
fun RefPickerDialog(
    boards: List<BoardListEntry>,
    excludeBoardId: String?,
    loadCards: suspend (String) -> List<Pair<Item, String>>,
    onDismiss: () -> Unit,
    onPick: (boardId: String, itemId: String?) -> Unit,
) {
    var board by remember { mutableStateOf<BoardListEntry?>(null) }
    var cards by remember { mutableStateOf<List<Pair<Item, String>>?>(null) }
    LaunchedEffect(board) { cards = board?.let { loadCards(it.board.id) } }
    Dialog(onDismissRequest = onDismiss) {
        Surface(shape = RoundedCornerShape(24.dp), tonalElevation = 6.dp, modifier = Modifier.fillMaxWidth().heightIn(max = 560.dp).testTag("refPicker")) {
            Column(Modifier.padding(vertical = 16.dp)) {
                Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (board != null) IconButton(onClick = { board = null }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Atrás") }
                    Text(if (board == null) "Referencia a…" else board!!.board.title, style = MaterialTheme.typography.titleLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                HorizontalDivider(Modifier.padding(top = 8.dp))
                val b = board
                LazyColumn(Modifier.weight(1f, fill = false)) {
                    if (b == null) {
                        items(boards.filter { it.board.id != excludeBoardId }, key = { it.board.id }) { e ->
                            ListItem(
                                headlineContent = { Text(e.board.title) },
                                supportingContent = { Text(e.path, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                                leadingContent = { Icon(Icons.Outlined.Dashboard, null) },
                                modifier = Modifier.clickable { board = e }.testTag("refPicker.board.${e.board.id}"),
                            )
                        }
                    } else {
                        item {
                            ListItem(
                                headlineContent = { Text("Todo el tablero") },
                                modifier = Modifier.clickable { onPick(b.board.id, null) }.testTag("refPicker.wholeBoard"),
                            )
                        }
                        items(cards.orEmpty(), key = { it.first.id }) { (item, title) ->
                            ListItem(
                                headlineContent = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                                supportingContent = { Text(kindName(item.kind)) },
                                modifier = Modifier.clickable { onPick(b.board.id, item.id) }.testTag("refPicker.card.${item.id}"),
                            )
                        }
                    }
                }
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.End) {
                    TextButton(onClick = onDismiss) { Text("Cancelar") }
                }
            }
        }
    }
}

/**
 * «Mover a…» (docs/SPEC.md «Folders»): «Biblioteca (raíz)», the folders and the boards as an indented tree. The item
 * itself and what is inside it are disabled, and so are boards when moving a folder ([LibraryTree.destinations]).
 */
@Composable
fun MoveToDialog(subject: MoveSubject, destinations: List<MoveDestination>, onDismiss: () -> Unit, onPick: (MoveDestination) -> Unit) {
    Dialog(onDismissRequest = onDismiss) {
        Surface(shape = RoundedCornerShape(24.dp), tonalElevation = 6.dp, modifier = Modifier.fillMaxWidth().heightIn(max = 560.dp).testTag("moveTo.sheet")) {
            Column(Modifier.padding(vertical = 16.dp)) {
                Text(
                    "Mover «${subject.title}» a…", style = MaterialTheme.typography.titleLarge, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(horizontal = 24.dp),
                )
                HorizontalDivider(Modifier.padding(top = 12.dp))
                LazyColumn(Modifier.weight(1f, fill = false)) {
                    items(destinations, key = { "${it.kind}:${it.id}" }) { d ->
                        val icon = when (d.kind) {
                            MoveDestination.Kind.ROOT -> Icons.Outlined.Home
                            MoveDestination.Kind.FOLDER -> Icons.Outlined.Folder
                            MoveDestination.Kind.BOARD -> Icons.Outlined.Dashboard
                        }
                        Row(
                            Modifier.fillMaxWidth().clickable(enabled = d.enabled) { onPick(d) }
                                .alpha(if (d.enabled) 1f else 0.38f)
                                .padding(start = (24 + d.depth * 16).dp, end = 24.dp, top = 12.dp, bottom = 12.dp)
                                .testTag(if (d.id == null) "moveTo.destination.root" else "moveTo.destination.${d.id}"),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(icon, null, modifier = Modifier.size(20.dp))
                            Spacer(Modifier.width(12.dp))
                            Text(d.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.End) {
                    TextButton(onClick = onDismiss, modifier = Modifier.testTag("moveTo.cancel")) { Text("Cancelar") }
                }
            }
        }
    }
}
