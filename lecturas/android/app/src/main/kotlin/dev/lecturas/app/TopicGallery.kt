package dev.lecturas.app

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.lecturas.core.Book
import java.text.Normalizer
import kotlinx.coroutines.launch

private fun String.searchKey() = Normalizer.normalize(lowercase(), Normalizer.Form.NFD)
    .filterNot { it.category == CharCategory.NON_SPACING_MARK }

@Composable
internal fun TopicGallery(
    model: LibraryModel, state: LibraryState, scroll: LazyGridState,
    query: String, onQuery: (String) -> Unit, alphabetical: Boolean, sort: () -> Unit,
) {
    val p = LocalPalette.current
    val types = documentTypes(state.categories).filter { it.books > 0 }
    val close = { model.gallery.value = false }
    BackHandler(onBack = close)
    if (types.isEmpty()) {
        TextButton(onClick = close) { Text("Biblioteca") }
        return
    }
    var id by rememberSaveable {
        mutableStateOf(types.firstOrNull { it.category.id in state.filter.categoryIds }?.category?.id ?: types.first().category.id)
    }
    val type = types.firstOrNull { it.category.id == id } ?: types.first()
    val groups = remember(state.allBooks, state.subjects, id) {
        state.allBooks.filter { it.category.typeId == type.category.id }.groupBy { state.subjects[it.sha256] ?: "Sin categoría" }
    }
    val scope = rememberCoroutineScope()
    val prefs = LocalContext.current.getSharedPreferences("gallery", 0)
    var pins by remember(id) { mutableStateOf(prefs.getStringSet(id, emptySet()).orEmpty()) }
    var selecting by rememberSaveable { mutableStateOf(false) }
    var selection by rememberSaveable(id) { mutableStateOf(arrayListOf<String>()) }
    val q = query.trim().searchKey()
    val names = groups.keys.filter { name ->
        name.searchKey().contains(q) || groups.getValue(name).any { it.title.searchKey().contains(q) }
    }.sortedWith(compareBy<String> { if (alphabetical) 0 else -groups.getValue(it).size }.thenBy { it.searchKey() })
    Column(Modifier.fillMaxSize().background(if (p.dark) p.ground else Color(0xfff7f7fb))) {
        Row(Modifier.fillMaxWidth().background(p.bar).padding(8.dp), horizontalArrangement = Arrangement.Center) {
            LChip("Biblioteca", false, close)
            Spacer(Modifier.width(8.dp))
            LChip("Categorías", true, {})
        }
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 14.dp)) {
            for (item in types) {
                TextButton(onClick = {
                    id = item.category.id
                    selection = arrayListOf()
                    onQuery("")
                    scope.launch { scroll.scrollToItem(0) }
                }, modifier = Modifier.then(if (item == type) Modifier.drawBehind { drawLine(p.accent, Offset(0f, size.height), Offset(size.width, size.height), 5f) } else Modifier)) {
                    Text("${item.category.name}  ${item.books}", color = if (item == type) p.accentText else p.secondary)
                }
            }
        }
        Text("Categorías de " + type.category.name.lowercase(), Modifier.padding(start = 16.dp, top = 10.dp),
            color = p.text, fontFamily = Fonts.StixSemiBold, fontSize = 28.sp)
        Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
            OutlinedTextField(query, { onQuery(it); scope.launch { scroll.scrollToItem(0) } },
                Modifier.weight(1f), singleLine = true, placeholder = { Text("Categoría o título", fontSize = 13.sp) },
                shape = RoundedCornerShape(12.dp))
            TextButton(onClick = sort) { Text(if (alphabetical) "A–Z" else "Más títulos") }
            TextButton(onClick = {
                selecting = !selecting
                selection = arrayListOf()
            }) { Text(if (selecting) "Cancelar" else "Seleccionar") }
        }
        if (state.filter.subjectHashes != null) {
            TextButton(onClick = { model.showTopics(id, emptySet()) }) { Text("Todas las categorías") }
        }
        LazyVerticalGrid(GridCells.Adaptive(144.dp), state = scroll, modifier = Modifier.weight(1f),
            contentPadding = PaddingValues(14.dp), horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            if (names.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) { Text("No hay coincidencias", color = p.secondary) }
            for ((fixed, section) in listOf(true to "Fijadas", false to "Más categorías")) {
                val subset = names.filter { (it in pins) == fixed }
                if (subset.isNotEmpty() && names.any { it in pins }) {
                    item(span = { GridItemSpan(maxLineSpan) }) { Text(section, color = p.text, fontFamily = Fonts.InterSemiBold) }
                }
                items(subset, key = { it }) { name ->
                    val books = groups.getValue(name)
                    Surface(onClick = {
                        if (!selecting) model.showTopics(id, setOf(name))
                        else selection = ArrayList(if (name in selection) selection - name else selection + name)
                    }, shape = RoundedCornerShape(16.dp), color = if (name in selection) p.accentSoft else p.bar,
                        shadowElevation = 2.dp) {
                        Column {
                            Box {
                                TopicFan(name, books)
                                IconButton(onClick = {
                                    pins = if (name in pins) pins - name else pins + name
                                    prefs.edit().putStringSet(id, pins).apply()
                                }, modifier = Modifier.align(Alignment.TopEnd)) {
                                    Icon(Icons.Default.PushPin, (if (name in pins) "Soltar " else "Fijar ") + name,
                                        Modifier.size(30.dp).background(p.bar, CircleShape).padding(7.dp),
                                        tint = if (name in pins) p.accent else p.secondary)
                                }
                            }
                            Text(name, Modifier.padding(horizontal = 12.dp, vertical = 8.dp), minLines = 2, maxLines = 2,
                                overflow = TextOverflow.Ellipsis, color = p.text, fontSize = 15.sp, fontFamily = Fonts.InterSemiBold)
                            Row(Modifier.padding(start = 12.dp, end = 12.dp, bottom = 10.dp)) {
                                Text("${books.size} ${type.category.name.lowercase()}", Modifier.weight(1f), color = p.secondary, fontSize = 12.sp)
                                Text(if (!selecting) "›" else if (name in selection) "✓" else "○", color = p.accentText)
                            }
                        }
                    }
                }
            }
        }
        if (selecting && selection.isNotEmpty()) {
            Button({ model.showTopics(id, selection.toSet()) }, Modifier.align(Alignment.CenterHorizontally).padding(8.dp)) {
                Text("Ver ${selection.sumOf { groups[it].orEmpty().size }} · ${type.category.name}")
            }
        }
    }
}

private val stages = listOf(0xffe4e0f4, 0xffd7e7f2, 0xfff2dece, 0xffd7e9e2, 0xfff2e8c9, 0xfff1dadd, 0xffcedfe6, 0xffe5e6d7)

@Composable
private fun TopicFan(name: String, books: List<Book>) {
    val stage = Color(stages[Math.floorMod(name.hashCode(), stages.size)])
    BoxWithConstraints(Modifier.fillMaxWidth().aspectRatio(1.5625f).background(stage), contentAlignment = Alignment.BottomCenter) {
        Box(Modifier.fillMaxWidth().height(maxWidth * .08f).background(Color.White.copy(alpha = .22f)))
        for (i in books.take(3).indices.reversed()) {
            val side = when (i) { 0 -> 0; 1 -> -1; else -> 1 }
            val w = maxWidth * if (i == 0) .32f else .27f
            CoverImage(books[i], w, Modifier.offset(maxWidth * (.21f * side), -maxWidth * .065f)
                .rotate(11f * side).size(w, w * 1.5f), describe = false)
        }
    }
}
