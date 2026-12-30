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
import androidx.compose.material.icons.automirrored.outlined.DriveFileMove
import androidx.compose.material.icons.outlined.CreateNewFolder
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.outlined.Folder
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
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.lienzo.core.BoardListEntry
import dev.lienzo.core.FolderListEntry

/** Actions on a board or folder row (long press). */
class BoardTreeActions(
    val onOpen: (String) -> Unit,
    val onNewChild: (BoardListEntry) -> Unit,
    val onRename: (BoardListEntry) -> Unit,
    val onExport: (BoardListEntry) -> Unit,
    val onDelete: (BoardListEntry) -> Unit,
    /** «Mover a…» of a board. */
    val onMoveBoard: (BoardListEntry) -> Unit,
    /** «Nueva carpeta» inside a folder. */
    val onNewFolder: (FolderListEntry) -> Unit,
    /** «Nuevo tablero» inside a folder. */
    val onNewBoardInFolder: (FolderListEntry) -> Unit,
    val onRenameFolder: (FolderListEntry) -> Unit,
    /** «Mover a…» of a folder. */
    val onMoveFolder: (FolderListEntry) -> Unit,
    /** «Eliminar carpeta…» (asks first). */
    val onDeleteFolder: (FolderListEntry) -> Unit,
)

/**
 * Folders and boards with disclosure triangles and counts (drawer, rail panel and the "Tableros" tab). Folders come
 * first in each container; tapping a folder opens or closes it (docs/SPEC.md «Folders»).
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun BoardTree(
    boards: List<BoardListEntry>,
    folders: List<FolderListEntry>,
    currentBoardId: String?,
    actions: BoardTreeActions,
    modifier: Modifier = Modifier,
    filter: String = "",
    contentPadding: PaddingValues = PaddingValues(0.dp),
) {
    var collapsed by rememberSaveable { mutableStateOf(setOf<String>()) }
    var menuFor by remember { mutableStateOf<String?>(null) }
    val rows = remember(boards, folders) { LibraryTree.rows(boards, folders) }
    val visible = remember(rows, collapsed, filter) {
        if (filter.isNotBlank()) LibraryTree.filter(rows, filter) else LibraryTree.visible(rows, collapsed)
    }
    LazyColumn(modifier.testTag("boardTree"), contentPadding = contentPadding) {
        items(visible, key = { it.key }) { row ->
            val isCollapsed = row.key in collapsed
            val toggle = { collapsed = if (isCollapsed) collapsed - row.key else collapsed + row.key }
            Box {
                when (row) {
                    is TreeRow.FolderRow -> FolderRowContent(row, isCollapsed, filter, onToggle = toggle, onMenu = { menuFor = row.key })
                    is TreeRow.BoardRow -> BoardRowContent(row, row.id == currentBoardId, isCollapsed, filter, actions, onToggle = toggle, onMenu = { menuFor = row.key })
                }
                when (row) {
                    is TreeRow.FolderRow -> FolderMenu(menuFor == row.key, row.entry, actions, onDismiss = { menuFor = null })
                    is TreeRow.BoardRow -> BoardMenu(menuFor == row.key, row.entry, actions, onDismiss = { menuFor = null })
                }
            }
        }
    }
}

@Composable
private fun Disclosure(show: Boolean, isCollapsed: Boolean, tag: String, onToggle: () -> Unit) {
    if (show) {
        IconButton(onClick = onToggle, modifier = Modifier.size(40.dp).testTag(tag)) {
            Icon(
                if (isCollapsed) Icons.AutoMirrored.Filled.KeyboardArrowRight else Icons.Filled.KeyboardArrowDown,
                if (isCollapsed) "Desplegar" else "Plegar",
            )
        }
    } else {
        Spacer(Modifier.width(40.dp))
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FolderRowContent(row: TreeRow.FolderRow, isCollapsed: Boolean, filter: String, onToggle: () -> Unit, onMenu: () -> Unit) {
    val f = row.entry
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 8.dp).clip(RoundedCornerShape(24.dp))
            .combinedClickable(onClick = onToggle, onLongClick = onMenu)
            .height(52.dp).padding(start = (if (filter.isBlank()) row.depth * 16 else 0).dp, end = 12.dp)
            .semantics { contentDescription = "Carpeta ${f.folder.title}" }
            .testTag("boardTree.folder.${f.folder.id}"),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Disclosure(row.hasChildren && filter.isBlank(), isCollapsed, "boardTree.folder.${f.folder.id}.toggle", onToggle)
        Icon(Icons.Outlined.Folder, null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(f.folder.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (filter.isNotBlank()) {
                Text(f.path, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Text("${f.folderCount + f.boardCount}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun BoardRowContent(
    row: TreeRow.BoardRow,
    current: Boolean,
    isCollapsed: Boolean,
    filter: String,
    actions: BoardTreeActions,
    onToggle: () -> Unit,
    onMenu: () -> Unit,
) {
    val e = row.entry
    val colors = LocalLienzoColors.current
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 8.dp).clip(RoundedCornerShape(24.dp))
            .background(if (current) MaterialTheme.colorScheme.secondaryContainer else androidx.compose.ui.graphics.Color.Transparent)
            .combinedClickable(onClick = { actions.onOpen(e.board.id) }, onLongClick = onMenu)
            .height(52.dp).padding(start = (if (filter.isBlank()) row.depth * 16 else 0).dp, end = 12.dp)
            .testTag("boardTree.${e.board.id}"),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Disclosure(row.hasChildren && filter.isBlank(), isCollapsed, "boardTree.${e.board.id}.toggle", onToggle)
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
}

@Composable
private fun BoardMenu(expanded: Boolean, e: BoardListEntry, actions: BoardTreeActions, onDismiss: () -> Unit) {
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss) {
        DropdownMenuItem(
            text = { Text("Nuevo sub-tablero") }, leadingIcon = { Icon(Icons.Outlined.LibraryAdd, null) },
            onClick = { onDismiss(); actions.onNewChild(e) }, modifier = Modifier.testTag("boardMenu.newChild"),
        )
        DropdownMenuItem(
            text = { Text("Renombrar") }, leadingIcon = { Icon(Icons.Outlined.DriveFileRenameOutline, null) },
            onClick = { onDismiss(); actions.onRename(e) }, modifier = Modifier.testTag("boardMenu.rename"),
        )
        DropdownMenuItem(
            text = { Text("Mover a…") }, leadingIcon = { Icon(Icons.AutoMirrored.Outlined.DriveFileMove, null) },
            onClick = { onDismiss(); actions.onMoveBoard(e) }, modifier = Modifier.testTag("boardMenu.moveTo"),
        )
        DropdownMenuItem(
            text = { Text("Exportar .lienzo") }, leadingIcon = { Icon(Icons.Outlined.IosShare, null) },
            onClick = { onDismiss(); actions.onExport(e) }, modifier = Modifier.testTag("boardMenu.export"),
        )
        DropdownMenuItem(
            text = { Text("Eliminar", color = MaterialTheme.colorScheme.error) },
            leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = MaterialTheme.colorScheme.error) },
            onClick = { onDismiss(); actions.onDelete(e) }, modifier = Modifier.testTag("boardMenu.delete"),
        )
    }
}

@Composable
private fun FolderMenu(expanded: Boolean, f: FolderListEntry, actions: BoardTreeActions, onDismiss: () -> Unit) {
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss) {
        DropdownMenuItem(
            text = { Text("Nuevo tablero") }, leadingIcon = { Icon(Icons.Outlined.LibraryAdd, null) },
            onClick = { onDismiss(); actions.onNewBoardInFolder(f) }, modifier = Modifier.testTag("folderMenu.newBoard"),
        )
        DropdownMenuItem(
            text = { Text("Nueva carpeta") }, leadingIcon = { Icon(Icons.Outlined.CreateNewFolder, null) },
            onClick = { onDismiss(); actions.onNewFolder(f) }, modifier = Modifier.testTag("folderMenu.newFolder"),
        )
        DropdownMenuItem(
            text = { Text("Renombrar") }, leadingIcon = { Icon(Icons.Outlined.DriveFileRenameOutline, null) },
            onClick = { onDismiss(); actions.onRenameFolder(f) }, modifier = Modifier.testTag("folderMenu.rename"),
        )
        DropdownMenuItem(
            text = { Text("Mover a…") }, leadingIcon = { Icon(Icons.AutoMirrored.Outlined.DriveFileMove, null) },
            onClick = { onDismiss(); actions.onMoveFolder(f) }, modifier = Modifier.testTag("folderMenu.moveTo"),
        )
        DropdownMenuItem(
            text = { Text("Eliminar carpeta…", color = MaterialTheme.colorScheme.error) },
            leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = MaterialTheme.colorScheme.error) },
            onClick = { onDismiss(); actions.onDeleteFolder(f) }, modifier = Modifier.testTag("folderMenu.delete"),
        )
    }
}
