package dev.lienzo.app

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.outlined.NorthEast
import androidx.compose.material.icons.outlined.SouthWest
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import dev.lienzo.core.BoardInfo
import dev.lienzo.core.BoardPermission
import dev.lienzo.core.EntityType
import dev.lienzo.core.SearchHit
import kotlinx.coroutines.delay

/** Full-screen search over every board (FTS over cards + board titles). */
@Composable
fun SearchScreen(vm: LibraryViewModel, onOpen: (boardId: String, itemId: String?) -> Unit, onClose: () -> Unit) {
    var query by remember { mutableStateOf("") }
    var hits by remember { mutableStateOf<List<SearchHit>>(emptyList()) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    LaunchedEffect(query) {
        delay(150)
        hits = vm.search(query)
    }
    Surface(Modifier.fillMaxSize().testTag("search"), color = MaterialTheme.colorScheme.surface) {
        Column(Modifier.fillMaxSize().statusBarsPadding().imePadding()) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(4.dp)) {
                IconButton(onClick = onClose, modifier = Modifier.testTag("search.close")) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Cerrar búsqueda") }
                TextField(
                    value = query, onValueChange = { query = it }, singleLine = true,
                    placeholder = { Text("Buscar en todos los tableros") },
                    trailingIcon = { if (query.isNotEmpty()) IconButton(onClick = { query = "" }) { Icon(Icons.Filled.Close, "Borrar") } },
                    colors = TextFieldDefaults.colors(focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent),
                    modifier = Modifier.weight(1f).focusRequester(focus).testTag("search.field"),
                )
            }
            HorizontalDivider()
            LazyColumn(Modifier.fillMaxSize()) {
                if (query.isNotBlank() && hits.isEmpty()) {
                    item { Text("Sin resultados", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(24.dp)) }
                }
                items(hits, key = { it.entity.raw + it.id }) { h ->
                    ListItem(
                        headlineContent = { Text(h.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        supportingContent = {
                            Column {
                                h.snippet?.takeIf { it.isNotBlank() }?.let { Text(highlighted(it), maxLines = 2, overflow = TextOverflow.Ellipsis) }
                                Text(h.boardPath, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                            }
                        },
                        leadingContent = {
                            Icon(Icons.Outlined.Dashboard, null, tint = if (h.entity == EntityType.BOARD) LocalLienzoColors.current.selection else MaterialTheme.colorScheme.onSurfaceVariant)
                        },
                        overlineContent = { Text(if (h.entity == EntityType.BOARD) "Tablero" else h.kind?.let { kindName(it) } ?: "Tarjeta") },
                        modifier = Modifier.clickable {
                            if (h.entity == EntityType.BOARD) onOpen(h.id, null) else onOpen(h.boardId, h.id)
                        }.testTag("search.result.${h.id}"),
                    )
                }
            }
        }
    }
}

/** Snippet with the FTS match markers (⟦…⟧) rendered bold. */
private fun highlighted(snippet: String) = buildAnnotatedString {
    var i = 0
    while (i < snippet.length) {
        val s = snippet.indexOf(SearchHit.MATCH_START, i)
        if (s < 0) { append(snippet.substring(i)); break }
        append(snippet.substring(i, s))
        val e = snippet.indexOf(SearchHit.MATCH_END, s + 1)
        if (e < 0) { append(snippet.substring(s + 1)); break }
        withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(snippet.substring(s + SearchHit.MATCH_START.length, e)) }
        i = e + SearchHit.MATCH_END.length
    }
}

/** "Este tablero": path, id, permission, children, backlinks ("Enlazado desde") and outgoing links ("Enlaza a"). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BoardInfoSheet(
    boardId: String,
    vm: LibraryViewModel,
    refreshKey: Any?,
    onOpen: (boardId: String, itemId: String?) -> Unit,
    onCopy: (String, String) -> Unit,
    onDismiss: () -> Unit,
) {
    var info by remember { mutableStateOf<BoardInfo?>(null) }
    LaunchedEffect(boardId, refreshKey) { info = vm.boardInfo(boardId) }
    ModalBottomSheet(onDismissRequest = onDismiss, modifier = Modifier.testTag("boardInfo")) {
        val i = info
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).navigationBarsPadding().padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text("Este tablero", style = MaterialTheme.typography.titleLarge)
            if (i == null) return@Column
            Text(i.path, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.testTag("boardInfo.path"))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("ID ${i.board.id} · ${Formatting.plural(i.itemCount, "tarjeta", "tarjetas")}", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                IconButton(onClick = { onCopy("Enlace al tablero", i.deepLink) }, modifier = Modifier.testTag("boardInfo.copyLink")) {
                    Icon(Icons.Outlined.ContentCopy, "Copiar enlace al tablero")
                }
            }
            HorizontalDivider()
            Section("Permiso para agentes")
            for ((p, label) in listOf(
                BoardPermission.FREE to "Editar libremente",
                BoardPermission.CONFIRM to "Pedir confirmación por lote",
                BoardPermission.READONLY to "Sólo lectura",
            )) {
                Row(
                    Modifier.fillMaxWidth().clickable { vm.setPermission(i.board.id, p); info = i.copy(board = i.board.copy(permission = p)) }
                        .testTag("boardInfo.permission.${p.raw}"),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    RadioButton(selected = i.board.permission == p, onClick = null)
                    Text(label, modifier = Modifier.padding(start = 8.dp))
                }
            }
            Text(
                "Se aplica a los agentes de la Mac cuando este tablero viaja en un .lienzo.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            HorizontalDivider()
            Section("Hijos (${i.children.size})")
            if (i.children.isEmpty()) Muted("Sin sub-tableros")
            for (c in i.children) LinkRow(c.title, null, Icons.Outlined.Dashboard, "boardInfo.child.${c.id}") { onOpen(c.id, null) }
            Section("Enlazado desde (${i.backlinks.size})")
            if (i.backlinks.isEmpty()) Muted("Ningún otro tablero enlaza aquí")
            for (b in i.backlinks) {
                LinkRow(b.sourceTitle, (b.snippet?.let { "$it · " } ?: "") + b.sourceBoardPath, Icons.Outlined.SouthWest, "boardInfo.backlink.${b.sourceItemId ?: b.sourceBoardId}") {
                    onOpen(b.sourceBoardId, b.sourceItemId)
                }
            }
            Section("Enlaza a (${i.linksTo.size})")
            if (i.linksTo.isEmpty()) Muted("Sin enlaces a otros tableros")
            for (n in i.linksTo) {
                LinkRow(n.title, n.path, Icons.Outlined.NorthEast, "boardInfo.linksTo.${n.id}") {
                    onOpen(n.boardId, if (n.entity == EntityType.ITEM) n.id else null)
                }
            }
        }
    }
}

@Composable
private fun Section(text: String) = Text(text, style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 8.dp))

@Composable
private fun Muted(text: String) = Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)

@Composable
private fun LinkRow(title: String, subtitle: String?, icon: androidx.compose.ui.graphics.vector.ImageVector, tag: String, onClick: () -> Unit) {
    ListItem(
        headlineContent = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        supportingContent = subtitle?.let { { Text(it, maxLines = 2, overflow = TextOverflow.Ellipsis) } },
        leadingContent = { Icon(icon, null, tint = LocalLienzoColors.current.reference) },
        modifier = Modifier.clickable(onClick = onClick).testTag(tag),
    )
}
