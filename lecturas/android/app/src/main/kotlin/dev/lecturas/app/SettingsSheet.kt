package dev.lecturas.app

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.lecturas.core.Format
import dev.lecturas.core.TagRules
import dev.lecturas.core.categories
import dev.lecturas.core.createCategory
import dev.lecturas.core.deleteCategory
import dev.lecturas.core.deleteTag
import dev.lecturas.core.deleteUnusedTags
import dev.lecturas.core.renameCategory
import dev.lecturas.core.renameTag
import dev.lecturas.core.tags
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Device settings of the reader (docs/SPEC.md D17 «Lectura»), shared by the library's Ajustes and the reader. */
object ReadingSettings {
    /** D29: one finger uses the active tool (Mano still navigates); two fingers navigate. Off by default. */
    var fingerAnnotates: Boolean
        get() = LecturasApp.prefs().getBoolean("fingerAnnotates", false)
        set(v) { LecturasApp.prefs().edit().putBoolean("fingerAnnotates", v).apply() }

    /** D24: PDF pages drawn inverted with the hue kept, in dark mode only. Off by default. */
    var darkPages: Boolean
        get() = LecturasApp.prefs().getBoolean("darkPages", false)
        set(v) { LecturasApp.prefs().edit().putBoolean("darkPages", v).apply() }
}

/**
 * Ajustes (docs/SPEC.md D17; Android: «⋯» → Ajustes): Lectura, Categorías, Etiquetas, Datos («Exportar toda la
 * biblioteca…», «Importar .lecturas…», «Importar una carpeta…», «Revisar biblioteca», space used) and Acerca de.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsSheet(model: LibraryModel, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val version by LecturasApp.changes.collectAsState()
    val exporting by model.exportAll.collectAsState()
    val prefs = LecturasApp.prefs(context)

    var continuous by remember { mutableStateOf(prefs.getBoolean("continuous", false)) }
    var finger by remember { mutableStateOf(ReadingSettings.fingerAnnotates) }
    var dark by remember { mutableStateOf(ReadingSettings.darkPages) }
    var calco by remember { mutableStateOf(prefs.getBoolean("calco", false)) }

    var categories by remember { mutableStateOf<List<dev.lecturas.core.CategoryCount>>(emptyList()) }
    var tags by remember { mutableStateOf<List<dev.lecturas.core.TagCount>>(emptyList()) }
    var space by remember { mutableStateOf<Triple<Long, Long, Long>?>(null) }
    LaunchedEffect(version) {
        withContext(Dispatchers.IO) {
            categories = runCatching { model.library.categories() }.getOrDefault(emptyList())
            tags = runCatching { model.library.tags() }.getOrDefault(emptyList())
        }
        space = model.spaceUsed()
    }
    var rename by remember { mutableStateOf<Triple<String, String, Boolean>?>(null) } // id, name, isTag
    var confirmDelete by remember { mutableStateOf<Triple<String, String, Boolean>?>(null) }
    var newCategory by remember { mutableStateOf<String?>(null) }
    var tagQuery by remember { mutableStateOf("") }
    var checking by remember { mutableStateOf<String?>(null) }
    var licenses by remember { mutableStateOf<String?>(null) }

    fun run(block: () -> Unit) = scope.launch {
        try { withContext(Dispatchers.IO) { block() } } catch (e: Throwable) { model.say(e) }
        LecturasApp.changed()
    }

    val exportTree = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri -> if (uri != null) model.exportAll(uri) }
    val importFiles = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris -> if (uris.isNotEmpty()) { onDismiss(); model.import(uris) } }
    val importTree = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri -> if (uri != null) { onDismiss(); model.importFolder(uri) } }

    // Below the status bar when expanded (review round 3: the drag handle sat on the clock row).
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = p.bar,
        modifier = Modifier.statusBarsPadding()) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp).testTag("ajustes")) {
            Text("Ajustes", fontFamily = Fonts.StixSemiBold, fontSize = 24.sp, color = p.text, modifier = Modifier.semantics { heading() })

            Section("Lectura")
            SwitchRow("Scroll continuo", "Los PDF se leen como una tira, sin pasar páginas.", continuous) {
                continuous = it; prefs.edit().putBoolean("continuous", it).apply()
            }
            SwitchRow("Anotar con el dedo", "Un dedo usa la herramienta elegida (Mano sigue navegando); con dos dedos se navega.", finger) {
                finger = it; ReadingSettings.fingerAnnotates = it
            }
            SwitchRow("Páginas PDF oscuras en modo oscuro", "Las páginas se invierten conservando los colores; las imágenes también.", dark) {
                dark = it; ReadingSettings.darkPages = it
            }
            Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Notas: abrir como", color = p.text, fontSize = 15.sp, fontFamily = Fonts.Inter, modifier = Modifier.weight(1f))
                LChip("Panel", !calco, { calco = false; prefs.edit().putBoolean("calco", false).apply() })
                Spacer(Modifier.width(6.dp))
                LChip("Calco", calco, { calco = true; prefs.edit().putBoolean("calco", true).apply() })
            }

            Section("Categorías")
            for (c in categories) {
                Row(Modifier.fillMaxWidth().heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(c.category.name, color = p.text, fontSize = 15.sp, fontFamily = Fonts.Inter, modifier = Modifier.weight(1f))
                    Text(Format.number(c.books), color = p.secondary, fontSize = 13.sp, fontFamily = Fonts.Inter)
                    if (c.category.builtin == null) {
                        TextButton(onClick = { rename = Triple(c.category.id, c.category.name, false) }) { Text("Renombrar") }
                        TextButton(onClick = { confirmDelete = Triple(c.category.id, c.category.name, false) }) { Text("Borrar", color = Color(0xFFB3261E)) }
                    }
                }
            }
            Caption("Las categorías de fábrica no se cambian.")
            TextButton(onClick = { newCategory = "" }) { Text("+ Nueva categoría") }

            Section("Etiquetas")
            if (tags.isEmpty()) Caption("Todavía no hay etiquetas.") else {
                Row(
                    Modifier.fillMaxWidth().padding(vertical = 6.dp).height(44.dp).background(p.chip, RoundedCornerShape(12.dp)).padding(horizontal = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(Icons.Default.Search, null, tint = p.secondary, modifier = Modifier.size(20.dp))
                    Box(Modifier.weight(1f).padding(start = 8.dp)) {
                        if (tagQuery.isEmpty()) Text("Buscar etiquetas", color = p.secondary, fontSize = 15.sp, fontFamily = Fonts.Inter)
                        BasicTextField(tagQuery, { tagQuery = it }, singleLine = true, textStyle = TextStyle(color = p.text, fontSize = 15.sp, fontFamily = Fonts.Inter),
                            cursorBrush = androidx.compose.ui.graphics.SolidColor(p.accent), modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Buscar etiquetas" })
                    }
                }
                val key = TagRules.key(tagQuery)
                val shown = tags.filter { key.isEmpty() || TagRules.key(it.tag.name).contains(key) }.sortedByDescending { it.books }
                for (t in shown.take(40)) {
                    Row(Modifier.fillMaxWidth().heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(t.tag.name, color = p.text, fontSize = 15.sp, fontFamily = Fonts.Inter, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(Format.number(t.books), color = p.secondary, fontSize = 13.sp, fontFamily = Fonts.Inter)
                        TextButton(onClick = { rename = Triple(t.tag.id, t.tag.name, true) }) { Text("Renombrar") }
                        TextButton(onClick = { confirmDelete = Triple(t.tag.id, t.tag.name, true) }) { Text("Borrar", color = Color(0xFFB3261E)) }
                    }
                }
                if (shown.size > 40) Caption("y ${Format.number(shown.size - 40)} más: buscá para encontrarlas.")
                val unused = tags.count { it.books == 0 }
                if (unused > 0) TextButton(onClick = { run { model.library.deleteUnusedTags() } }) { Text("Borrar las etiquetas sin libros ($unused)") }
            }

            Section("Datos")
            val exp = exporting
            if (exp != null) {
                Text("Exportando ${Format.number(exp.first)} de ${Format.number(exp.second)} libros…", color = p.text, fontSize = 15.sp, fontFamily = Fonts.Inter)
                LinearProgressIndicator(progress = { exp.first.toFloat() / exp.second.coerceAtLeast(1) }, color = p.accent,
                    modifier = Modifier.fillMaxWidth().padding(vertical = 8.dp))
                TextButton(onClick = model::cancelExportAll) { Text("Cancelar") }
            } else {
                OutlinedButton(onClick = { exportTree.launch(null) }, modifier = Modifier.fillMaxWidth().testTag("exportar-toda")) { Text("Exportar toda la biblioteca…") }
                Caption("Un archivo .lecturas por libro (el libro, sus anotaciones y sus notas) en la carpeta que elijas. Así se pasa la biblioteca a otro dispositivo.")
            }
            OutlinedButton(onClick = { importFiles.launch(arrayOf("application/vnd.lecturas+zip", "application/octet-stream", "application/zip")) },
                modifier = Modifier.fillMaxWidth().padding(top = 8.dp)) { Text("Importar .lecturas…") }
            OutlinedButton(onClick = { importTree.launch(null) }, modifier = Modifier.fillMaxWidth().padding(top = 8.dp)) { Text("Importar una carpeta…") }
            OutlinedButton(onClick = { scope.launch { checking = "Revisando…"; checking = model.checkLibrary() } },
                modifier = Modifier.fillMaxWidth().padding(top = 8.dp)) { Text("Revisar biblioteca") }
            space?.let { (b, c, n) ->
                Caption("En este dispositivo: libros ${humanBytes(b)} · portadas ${humanBytes(c)} · notas ${humanBytes(n)}")
            }

            Section("Acerca de")
            Text("Lecturas ${BuildConfig.VERSION_NAME}", color = p.text, fontSize = 15.sp, fontFamily = Fonts.InterMedium)
            Caption("Usa LibretaCore, el núcleo de Libreta, para la tinta, las hojas y los PDF.")
            Caption("Lecturas no se conecta a internet: tus libros y notas quedan en este dispositivo.")
            TextButton(onClick = {
                licenses = runCatching {
                    listOf("about/LICENSE", "about/THIRD_PARTY_NOTICES.md").joinToString("\n\n―――\n\n") { f ->
                        context.assets.open(f).use { it.readBytes().toString(Charsets.UTF_8) }
                    }
                }.getOrDefault("Las licencias no están en esta compilación.")
            }) { Text("Licencias") }
        }
    }

    rename?.let { (id, name, isTag) ->
        var v by remember(id) { mutableStateOf(name) }
        AlertDialog(
            onDismissRequest = { rename = null },
            title = { Text(if (isTag) "Renombrar etiqueta" else "Renombrar categoría") },
            text = { OutlinedTextField(v, { v = it }, singleLine = true) },
            confirmButton = {
                TextButton(onClick = {
                    rename = null
                    run {
                        if (!isTag) model.library.renameCategory(id, v)
                        else {
                            // An existing name merges the two tags (the prompt of D17 is this dialog's text).
                            val exists = model.library.tags().any { it.tag.id != id && TagRules.key(it.tag.name) == TagRules.key(v) }
                            model.library.renameTag(id, v, merge = exists)
                        }
                    }
                }) { Text("Guardar") }
            },
            dismissButton = { TextButton(onClick = { rename = null }) { Text("Cancelar") } },
        )
    }
    confirmDelete?.let { (id, name, isTag) ->
        val n = if (isTag) tags.firstOrNull { it.tag.id == id }?.books ?: 0 else categories.firstOrNull { it.category.id == id }?.books ?: 0
        AlertDialog(
            onDismissRequest = { confirmDelete = null },
            title = { Text("¿Borrar «$name»?") },
            text = {
                Text(
                    if (isTag) "Se quita de ${Format.number(n)} ${if (n == 1) "libro" else "libros"}."
                    else "Sus ${Format.number(n)} libros pasan a Libros.",
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmDelete = null
                    run { if (isTag) model.library.deleteTag(id) else model.library.deleteCategory(id) }
                }) { Text("Borrar", color = Color(0xFFB3261E)) }
            },
            dismissButton = { TextButton(onClick = { confirmDelete = null }) { Text("Cancelar") } },
        )
    }
    newCategory?.let { v ->
        AlertDialog(
            onDismissRequest = { newCategory = null },
            title = { Text("Nueva categoría") },
            text = { OutlinedTextField(v, { newCategory = it }, singleLine = true, placeholder = { Text("Nombre") }) },
            confirmButton = { TextButton(onClick = { val name = v; newCategory = null; run { model.library.createCategory(name) } }) { Text("Crear") } },
            dismissButton = { TextButton(onClick = { newCategory = null }) { Text("Cancelar") } },
        )
    }
    checking?.let { text ->
        AlertDialog(
            onDismissRequest = { checking = null }, title = { Text("Revisar biblioteca") },
            text = { Text(text, modifier = Modifier.testTag("check-result")) },
            confirmButton = { TextButton(onClick = { checking = null }) { Text("Listo") } },
        )
    }
    licenses?.let { text ->
        AlertDialog(
            onDismissRequest = { licenses = null }, title = { Text("Licencias") },
            text = { Text(text, fontSize = 12.sp, fontFamily = Fonts.Inter, modifier = Modifier.heightIn(max = 480.dp).verticalScroll(rememberScrollState())) },
            confirmButton = { TextButton(onClick = { licenses = null }) { Text("Cerrar") } },
        )
    }
}

@Composable
private fun Section(title: String) {
    HorizontalDivider(color = LocalPalette.current.border, modifier = Modifier.padding(top = 18.dp, bottom = 10.dp))
    SectionCaption(title, Modifier.padding(bottom = 4.dp).semantics { heading() })
}

@Composable
private fun Caption(text: String) =
    Text(text, color = LocalPalette.current.secondary, fontSize = 12.sp, fontFamily = Fonts.Inter, modifier = Modifier.padding(vertical = 4.dp))

@Composable
private fun SwitchRow(title: String, detail: String, value: Boolean, onChange: (Boolean) -> Unit) {
    val p = LocalPalette.current
    Row(Modifier.fillMaxWidth().clickable { onChange(!value) }.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, color = p.text, fontSize = 15.sp, fontFamily = Fonts.Inter)
            Text(detail, color = p.secondary, fontSize = 12.sp, fontFamily = Fonts.Inter)
        }
        Switch(value, onChange)
    }
}

/** «812 KB», «37,3 MB», «1,2 GB» (Spanish decimal comma). */
fun humanBytes(n: Long): String = when {
    n < 1024 * 1024 -> "${Format.number((n + 1023) / 1024)} KB"
    n < 1024L * 1024 * 1024 -> String.format(java.util.Locale.ROOT, "%.1f MB", n / 1048576.0).replace('.', ',')
    else -> String.format(java.util.Locale.ROOT, "%.1f GB", n / 1073741824.0).replace('.', ',')
}
