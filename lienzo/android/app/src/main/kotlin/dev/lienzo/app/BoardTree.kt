package dev.lienzo.app

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.DriveFileRenameOutline
import androidx.compose.material.icons.outlined.IosShare
import androidx.compose.material.icons.outlined.LibraryAdd
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.lienzo.core.BoardListEntry

/** Actions on a board row (long press). */
class BoardTreeActions(
    val onOpen: (String) -> Unit,
    val onNewChild: (BoardListEntry) -> Unit,
    val onRename: (BoardListEntry) -> Unit,
    val onExport: (BoardListEntry) -> Unit,
    val onDelete: (BoardListEntry) -> Unit,
)

/** Board hierarchy with disclosure triangles and counts (drawer, rail panel and the "Tableros" tab). */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun BoardTree(
    boards: List<BoardListEntry>,
    currentBoardId: String?,
    actions: BoardTreeActions,
    modifier: Modifier = Modifier,
    filter: String = "",
    contentPadding: PaddingValues = PaddingValues(0.dp),
) {
    var collapsed by rememberSaveable { mutableStateOf(setOf<String>()) }
    var menuFor by remember { mutableStateOf<String?>(null) }
    val colors = LocalLienzoColors.current
    val visible = remember(boards, collapsed, filter) {
        if (filter.isNotBlank()) {
            val q = filter.trim().lowercase()
            boards.filter { it.board.title.lowercase().contains(q) || it.path.lowercase().contains(q) }
        } else {
            val out = ArrayList<BoardListEntry>()
            var hideBelow: Int? = null
            for (e in boards) {
                val h = hideBelow
                if (h != null && e.depth > h) continue
                hideBelow = null
                out.add(e)
                if (e.board.id in collapsed) hideBelow = e.depth
            }
            out
        }
    }
    LazyColumn(modifier.testTag("boardTree"), contentPadding = contentPadding) {
        items(visible, key = { it.board.id }) { e ->
            val current = e.board.id == currentBoardId
            Box {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 8.dp).clip(RoundedCornerShape(24.dp))
                        .background(if (current) MaterialTheme.colorScheme.secondaryContainer else androidx.compose.ui.graphics.Color.Transparent)
                        .combinedClickable(onClick = { actions.onOpen(e.board.id) }, onLongClick = { menuFor = e.board.id })
                        .height(52.dp).padding(start = (if (filter.isBlank()) e.depth * 16 else 0).dp, end = 12.dp)
                        .testTag("boardTree.${e.board.id}"),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (e.childCount > 0 && filter.isBlank()) {
                        val isCollapsed = e.board.id in collapsed
                        IconButton(
                            onClick = { collapsed = if (isCollapsed) collapsed - e.board.id else collapsed + e.board.id },
                            modifier = Modifier.size(40.dp).testTag("boardTree.${e.board.id}.toggle"),
                        ) {
                            Icon(
                                if (isCollapsed) Icons.AutoMirrored.Filled.KeyboardArrowRight else Icons.Filled.KeyboardArrowDown,
                                if (isCollapsed) "Desplegar" else "Plegar",
                            )
                        }
                    } else {
                        Spacer(Modifier.width(40.dp))
                    }
                    Icon(Icons.Outlined.Dashboard, null, tint = if (current) colors.selection else MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(e.board.title, fontWeight = if (current) FontWeight.SemiBold else FontWeight.Normal, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (filter.isNotBlank()) {
                            Text(e.path, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    Text("${e.itemCount}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                DropdownMenu(expanded = menuFor == e.board.id, onDismissRequest = { menuFor = null }) {
                    DropdownMenuItem(
                        text = { Text("Nuevo sub-tablero") }, leadingIcon = { Icon(Icons.Outlined.LibraryAdd, null) },
                        onClick = { menuFor = null; actions.onNewChild(e) }, modifier = Modifier.testTag("boardMenu.newChild"),
                    )
                    DropdownMenuItem(
                        text = { Text("Renombrar") }, leadingIcon = { Icon(Icons.Outlined.DriveFileRenameOutline, null) },
                        onClick = { menuFor = null; actions.onRename(e) }, modifier = Modifier.testTag("boardMenu.rename"),
                    )
                    DropdownMenuItem(
                        text = { Text("Exportar .lienzo") }, leadingIcon = { Icon(Icons.Outlined.IosShare, null) },
                        onClick = { menuFor = null; actions.onExport(e) }, modifier = Modifier.testTag("boardMenu.export"),
                    )
                    DropdownMenuItem(
                        text = { Text("Eliminar", color = MaterialTheme.colorScheme.error) },
                        leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = MaterialTheme.colorScheme.error) },
                        onClick = { menuFor = null; actions.onDelete(e) }, modifier = Modifier.testTag("boardMenu.delete"),
                    )
                }
            }
        }
    }
}
