package dev.lienzo.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.lienzo.core.BatchStatus
import dev.lienzo.core.Change
import dev.lienzo.core.ChangeOp
import dev.lienzo.core.EntityType
import dev.lienzo.core.JsonValue

/** Change history grouped by batch: who (you or an agent), intent, what changed; undo, accept, discard. */
@Composable
fun ActivityScreen(
    entries: List<ActivityEntry>,
    currentBoardId: String?,
    vm: LibraryViewModel,
    onOpenChange: (boardId: String, itemId: String?) -> Unit,
    modifier: Modifier = Modifier,
    contentPadding: PaddingValues = PaddingValues(0.dp),
) {
    var onlyThisBoard by rememberSaveable { mutableStateOf(false) }
    val shown = if (onlyThisBoard && currentBoardId != null) entries.filter { currentBoardId in it.activity.boardIds } else entries
    LazyColumn(
        modifier.fillMaxSize().testTag("activity"),
        contentPadding = PaddingValues(
            start = 16.dp, end = 16.dp, top = contentPadding.calculateTopPadding() + 8.dp, bottom = contentPadding.calculateBottomPadding() + 24.dp,
        ),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(selected = !onlyThisBoard, onClick = { onlyThisBoard = false }, label = { Text("Todo") }, modifier = Modifier.testTag("activity.all"))
                FilterChip(selected = onlyThisBoard, onClick = { onlyThisBoard = true }, label = { Text("Este tablero") }, modifier = Modifier.testTag("activity.thisBoard"))
            }
        }
        if (shown.isEmpty()) {
            item {
                Text(
                    "Todavía no hay actividad. Los cambios que hagas, y los de Claude que importes desde la Mac, aparecen aquí.",
                    textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.fillMaxWidth().padding(32.dp).testTag("activity.empty"),
                )
            }
        }
        items(shown, key = { it.activity.batch.id }) { e -> ActivityCard(e, vm, onOpenChange) }
    }
}

@Composable
private fun ActivityCard(e: ActivityEntry, vm: LibraryViewModel, onOpenChange: (String, String?) -> Unit) {
    val colors = LocalLienzoColors.current
    val batch = e.activity.batch
    val agent = e.agentActor != null
    var expanded by remember { mutableStateOf(false) }
    Surface(
        shape = RoundedCornerShape(16.dp), color = colors.card, tonalElevation = 1.dp,
        modifier = Modifier.fillMaxWidth()
            .then(if (agent) Modifier.border(1.5.dp, colors.agent.copy(alpha = 0.6f), RoundedCornerShape(16.dp)) else Modifier)
            .testTag("activity.batch.${batch.id}"),
    ) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier.size(28.dp).clip(CircleShape).background(if (Actorish.isAgent(batch.actor)) colors.agent else Color(0xFF5B8DEF)),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(if (Actorish.isAgent(batch.actor)) Icons.Outlined.AutoAwesome else Icons.Outlined.Person, null, tint = Color.White, modifier = Modifier.size(16.dp))
                }
                Spacer(Modifier.width(10.dp))
                Column(Modifier.weight(1f)) {
                    Text(Formatting.actor(batch.actor), fontWeight = FontWeight.SemiBold, color = if (Actorish.isAgent(batch.actor)) colors.agentText else MaterialTheme.colorScheme.onSurface)
                    Text(
                        Formatting.relative(batch.createdAt) + (e.boardTitles.takeIf { it.isNotEmpty() }?.joinToString(", ", prefix = " · ") ?: ""),
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                StatusChip(batch.status)
            }
            batch.intent?.takeIf { it.isNotBlank() }?.let { Text(it.replaceFirstChar { c -> c.uppercase() }, style = MaterialTheme.typography.bodyLarge) }
            Text(Formatting.changeSummary(e.activity), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (e.agentCards > 0 && e.agentActor != null) {
                Text(
                    "Incluye " + Formatting.plural(e.agentCards, "tarjeta", "tarjetas") + " de ${Formatting.actor(e.agentActor)} (escritas en la Mac)" +
                        if (e.activeAgentCards < e.agentCards) " · ${e.activeAgentCards} sin editar" else "",
                    style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.Medium, color = colors.agentText,
                    modifier = Modifier.clip(RoundedCornerShape(8.dp)).background(colors.agent.copy(alpha = 0.12f)).padding(horizontal = 8.dp, vertical = 4.dp)
                        .testTag("activity.agentCards.${batch.id}"),
                )
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                when (batch.status) {
                    BatchStatus.PENDING -> {
                        Button(onClick = { vm.acceptBatch(batch.id) }, modifier = Modifier.testTag("activity.accept.${batch.id}")) { Text("Aceptar") }
                        OutlinedButton(onClick = { vm.discardBatch(batch.id) }, modifier = Modifier.testTag("activity.discard.${batch.id}")) { Text("Descartar") }
                    }
                    BatchStatus.APPLIED -> OutlinedButton(onClick = { vm.undoBatch(batch.id) }, modifier = Modifier.testTag("activity.undoBatch.${batch.id}")) { Text("Deshacer lote") }
                    else -> Unit
                }
                if (e.activeAgentCards > 0 && batch.status == BatchStatus.APPLIED) {
                    Button(
                        onClick = { vm.removeAgentCards(batch.id) },
                        colors = ButtonDefaults.buttonColors(containerColor = colors.agent),
                        modifier = Modifier.testTag("activity.removeAgent.${batch.id}"),
                    ) { Text("Quitar las de ${Formatting.actor(e.agentActor ?: "")}", maxLines = 1) }
                }
                Spacer(Modifier.weight(1f))
                Row(
                    Modifier.clip(RoundedCornerShape(12.dp)).clickable { expanded = !expanded }.padding(4.dp).testTag("activity.expand.${batch.id}"),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("${e.activity.changes.size}", style = MaterialTheme.typography.labelMedium)
                    Icon(if (expanded) Icons.Filled.KeyboardArrowUp else Icons.Filled.KeyboardArrowDown, if (expanded) "Ocultar cambios" else "Ver cambios")
                }
            }
            if (expanded) {
                for (c in e.activity.changes.take(100)) ChangeRow(c, onOpenChange)
            }
        }
    }
}

@Composable
private fun StatusChip(status: BatchStatus) {
    val (text, color) = when (status) {
        BatchStatus.APPLIED -> return
        BatchStatus.PENDING -> "Pendiente" to LocalLienzoColors.current.agent
        BatchStatus.UNDONE -> "Deshecho" to MaterialTheme.colorScheme.onSurfaceVariant
        BatchStatus.DISCARDED -> "Descartado" to MaterialTheme.colorScheme.onSurfaceVariant
    }
    Text(
        text, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = color,
        modifier = Modifier.border(1.dp, color, RoundedCornerShape(10.dp)).padding(horizontal = 8.dp, vertical = 2.dp),
    )
}

@Composable
private fun ChangeRow(c: Change, onOpen: (String, String?) -> Unit) {
    val row = c.after ?: c.before
    val verb = when (c.op) {
        ChangeOp.CREATE -> "Creó"
        ChangeOp.UPDATE -> "Editó"
        ChangeOp.DELETE -> "Eliminó"
    }
    val noun = when (c.entity) {
        EntityType.BOARD -> "tablero"
        EntityType.CONNECTION -> "conexión"
        EntityType.FOLDER -> "carpeta"
        EntityType.ITEM -> row?.get("kind")?.stringValue?.let { k -> dev.lienzo.core.ItemKind.from(k)?.let { kindName(it).lowercase() } } ?: "tarjeta"
    }
    val title = changeTitle(row)
    val target = c.boardId ?: (if (c.entity == EntityType.BOARD) c.entityId else null)
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp))
            .then(if (target != null && c.op != ChangeOp.DELETE) Modifier.clickable { onOpen(target, if (c.entity == EntityType.ITEM) c.entityId else null) } else Modifier)
            .padding(vertical = 4.dp, horizontal = 4.dp),
    ) {
        Text("$verb $noun" + (title?.let { " «$it»" } ?: ""), style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

private fun changeTitle(row: JsonValue?): String? {
    if (row == null) return null
    row["title"]?.stringValue?.let { return it }
    row["label"]?.stringValue?.let { return it }
    val content = row["content"] ?: return null
    content["title"]?.stringValue?.takeIf { it.isNotBlank() }?.let { return it }
    content["text"]?.stringValue?.let { t -> return dev.lienzo.core.MarkdownText.firstLineTitle(t, 50) }
    content["url"]?.stringValue?.let { return it }
    return null
}

/** Actor helpers for the UI. */
object Actorish {
    fun isAgent(actor: String) = dev.lienzo.core.Actor.isAgent(actor)
}
