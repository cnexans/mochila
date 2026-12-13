package dev.lecturas.app

import androidx.compose.ui.graphics.asImageBitmap

import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.produceState
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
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
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.lecturas.core.Book
import dev.lecturas.core.BookCover
import dev.lecturas.core.BookEdit
import dev.lecturas.core.CoverChange
import dev.lecturas.core.CoverPalette
import dev.lecturas.core.Format
import dev.lecturas.core.TagRules
import dev.lecturas.core.YearChange
import dev.lecturas.core.book
import dev.lecturas.core.categories
import dev.lecturas.core.edit
import dev.lecturas.core.setCover
import dev.lecturas.core.setCoverFromImage
import dev.lecturas.core.setCoverFromPage
import dev.lecturas.core.tagSuggestions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * The ficha (docs/SPEC.md «Ficha»): cover, metadata directly editable (saved on «Guardar»), category, tags (spaces
 * allowed inside a tag; Enter or «,» adds it), cover options (Generada / Del libro, palette color, «Mostrar autor»,
 * a PDF page or an image as cover), read, exports and delete.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class, androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
fun FichaSheet(model: LibraryModel, bookId: String, onDismiss: () -> Unit, onRead: () -> Unit, startEditing: Boolean = false) {
    val p = LocalPalette.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val version by LecturasApp.changes.collectAsState()
    var book by remember { mutableStateOf<Book?>(null) }
    LaunchedEffect(bookId, version) { book = withContext(Dispatchers.IO) { runCatching { model.library.book(bookId) }.getOrNull() } }
    val b = book ?: return
    if (b.deletedAt != null) { onDismiss(); return }

    var title by remember(b.id) { mutableStateOf(b.title) }
    var author by remember(b.id) { mutableStateOf(b.author) }
    var year by remember(b.id) { mutableStateOf(b.year?.toString() ?: "") }
    var publisher by remember(b.id) { mutableStateOf(b.publisher) }
    var isbn by remember(b.id) { mutableStateOf(b.isbn) }
    var language by remember(b.id) { mutableStateOf(b.language) }
    var tagInput by remember(b.id) { mutableStateOf("") }
    var confirmDelete by remember { mutableStateOf(false) }
    var categoryOpen by remember { mutableStateOf(false) }
    var pageInput by remember { mutableStateOf<String?>(null) }
    // From the library the ficha opens in view mode with «Editar»; right after loading a book it is directly editable.
    var editing by rememberSaveable(b.id) { mutableStateOf(startEditing) }
    var exportOpen by remember { mutableStateOf(false) }
    val openInLibreta = rememberOpenInLibreta { model.say(it) }
    val counts by produceState<String?>(null, b.id, version) {
        value = withContext(Dispatchers.IO) { runCatching { BookText.annotationCounts(model.library, b.id) }.getOrNull() }
    }
    val dirty = title != b.title || author != b.author || year != (b.year?.toString() ?: "") || publisher != b.publisher || isbn != b.isbn || language != b.language

    fun run(block: suspend () -> Unit) = scope.launch {
        try { withContext(Dispatchers.IO) { block() } } catch (e: Throwable) { model.say(e) }
        LecturasApp.changed()
    }

    fun save() = run {
        val r = model.library.edit(b.id, BookEdit(
            title = title.takeIf { it != b.title }, author = author.takeIf { it != b.author },
            year = if (year != (b.year?.toString() ?: "")) YearChange(year.toIntOrNull()) else null,
            publisher = publisher.takeIf { it != b.publisher }, isbn = isbn.takeIf { it != b.isbn }, language = language.takeIf { it != b.language },
        ))
        r.warnings.firstOrNull()?.let { model.say(it) }
    }

    fun addTag(raw: String) {
        val clean = TagRules.clean(raw)
        if (clean.isEmpty()) return
        tagInput = ""
        run { model.library.edit(b.id, BookEdit(addTags = listOf(clean))) }
    }

    val imagePicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) run {
            val tmp = File(context.cacheDir, "cover-${b.id}")
            context.contentResolver.openInputStream(uri)?.use { i -> tmp.outputStream().use { i.copyTo(it) } }
            try { model.library.setCoverFromImage(b.id, tmp, AndroidImages) } finally { tmp.delete() }
            CoverBitmaps.evictAll()
        }
    }

    // Below the status bar when expanded (review round 3: the drag handle sat on the clock row).
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = p.bar,
        modifier = Modifier.statusBarsPadding()) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp).testTag("ficha")) {
            Row(verticalAlignment = Alignment.Top) {
                CoverImage(b, 112.dp, Modifier.size(112.dp, 168.dp))
                Column(Modifier.padding(start = 16.dp).weight(1f)) {
                    Text(b.title, fontFamily = Fonts.StixSemiBold, fontSize = 22.sp, color = p.text, maxLines = 3, overflow = TextOverflow.Ellipsis)
                    if (b.author.isNotBlank()) Text(b.author, color = p.secondary, fontSize = 15.sp, fontFamily = Fonts.Inter)
                    Text(
                        listOfNotNull(b.category.singularName, BookText.pagesAndLength(b), b.format.raw.uppercase()).joinToString(" · "),
                        color = p.secondary, fontSize = 13.sp, fontFamily = Fonts.Inter, modifier = Modifier.padding(top = 6.dp),
                    )
                    Text(BookText.readState(b), color = p.secondary, fontSize = 13.sp, fontFamily = Fonts.Inter)
                    Button(onClick = onRead, modifier = Modifier.padding(top = 10.dp).testTag("ficha-leer")) { Text(BookText.readButton(b)) }
                }
            }

            // Facts and counts (docs/SPEC.md «Ficha»): «864 páginas · Índice: 18 capítulos · Texto: listo»,
            // «6 hojas · 12 resaltados · 3 notas adhesivas · 4 marcadores».
            Text(BookText.facts(b), color = p.secondary, fontSize = 13.sp, fontFamily = Fonts.Inter, modifier = Modifier.padding(top = 14.dp).testTag("ficha-facts"))
            counts?.let { Text(it, color = p.text, fontSize = 13.sp, fontFamily = Fonts.InterMedium, modifier = Modifier.padding(top = 4.dp).testTag("ficha-counts")) }

            // Actions: Abrir en Libreta (PDF only), Editar, Exportar ▾, Eliminar.
            Row(Modifier.padding(top = 12.dp).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                OutlinedButton(onClick = { openInLibreta(b) }, enabled = b.isPdf, modifier = Modifier.testTag("abrir-en-libreta")) { Text("Abrir en Libreta") }
                if (!editing) OutlinedButton(onClick = { editing = true }, modifier = Modifier.testTag("ficha-editar")) { Text("Editar") }
                Box {
                    OutlinedButton(onClick = { exportOpen = true }, modifier = Modifier.testTag("ficha-exportar")) { Text("Exportar ▾") }
                    DropdownMenu(exportOpen, { exportOpen = false }) {
                        DropdownMenuItem(text = { Text("Archivo .lecturas") }, onClick = { exportOpen = false; Exports.shareLecturas(context, b) { model.say(it) } })
                        if (b.isPdf) DropdownMenuItem(text = { Text("PDF con anotaciones") }, onClick = { exportOpen = false; Exports.shareAnnotatedPdf(context, b) { model.say(it) } })
                        DropdownMenuItem(text = { Text("Notas .libreta") }, onClick = { exportOpen = false; Exports.shareNotesPackage(context, b) { model.say(it) } },
                            modifier = Modifier.testTag("exportar-notas-libreta"))
                        DropdownMenuItem(text = { Text("Archivo original") }, onClick = { exportOpen = false; Exports.shareOriginal(context, b) { model.say(it) } })
                    }
                }
            }
            if (!b.isPdf) Text("Libreta abre PDF, no EPUB", color = p.secondary, fontSize = 12.sp, fontFamily = Fonts.Inter, modifier = Modifier.padding(top = 4.dp))

            if (!editing) {
                SectionCaption("Datos", Modifier.padding(top = 20.dp, bottom = 6.dp))
                InfoRow("Título", b.title)
                InfoRow("Autor", b.author)
                InfoRow("Año", b.year?.toString() ?: "")
                InfoRow("Editorial", b.publisher)
                InfoRow("ISBN", b.isbn)
                InfoRow("Idioma", b.language)
                InfoRow(if (b.isPdf) "Páginas" else "Capítulos", if (b.isPdf) Format.number(b.pageCount) else BookText.pages(b))
                InfoRow("Categoría", b.category.singularName)
                if (b.tags.isNotEmpty()) {
                    SectionCaption("Etiquetas", Modifier.padding(top = 12.dp, bottom = 6.dp))
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        for (t in b.tags) Surface(shape = RoundedCornerShape(14.dp), color = p.chip) {
                            Text(t, fontSize = 13.sp, color = p.text, fontFamily = Fonts.Inter, modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp))
                        }
                    }
                }
                Text(
                    "Cargado el ${Format.date(b.addedAt, java.time.ZoneId.systemDefault())} · Archivo original: ${b.originalName} · ${humanBytes(b.byteSize)}",
                    color = p.secondary, fontSize = 12.sp, fontFamily = Fonts.Inter, modifier = Modifier.padding(top = 12.dp),
                )
            } else {
                SectionCaption("Datos", Modifier.padding(top = 20.dp, bottom = 6.dp))
                Field("Título", title) { title = it }
                Field("Autor", author) { author = it }
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Field("Año", year, Modifier.weight(1f), KeyboardType.Number) { year = it.filter(Char::isDigit).take(4) }
                    Field("ISBN", isbn, Modifier.weight(2f)) { isbn = it }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Field("Editorial", publisher, Modifier.weight(2f)) { publisher = it }
                    // The language was only in view mode (review round 2): editable like the other data («es», «en»…).
                    Field("Idioma", language, Modifier.weight(1f)) { language = it.trim().take(16) }
                }
                if (dirty) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                    TextButton(onClick = { title = b.title; author = b.author; year = b.year?.toString() ?: ""; publisher = b.publisher; isbn = b.isbn; language = b.language }) { Text("Descartar") }
                    Button(onClick = { save() }) { Text("Guardar") }
                }

                SectionCaption("Categoría", Modifier.padding(top = 16.dp, bottom = 6.dp))
                Box {
                    OutlinedButton(onClick = { categoryOpen = true }) { Text(b.category.name + " ▾") }
                    val cats = remember(version) { runCatching { model.library.categories() }.getOrDefault(emptyList()) }
                    DropdownMenu(categoryOpen, { categoryOpen = false }) {
                        for (c in cats) DropdownMenuItem(
                            text = { Text((if (c.category.id == b.category.id) "✓ " else "") + c.category.name) },
                            onClick = { categoryOpen = false; run { model.library.edit(b.id, BookEdit(category = c.category.id)) } },
                        )
                    }
                }

                SectionCaption("Etiquetas", Modifier.padding(top = 16.dp, bottom = 6.dp))
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    for (t in b.tags) {
                        Surface(shape = RoundedCornerShape(14.dp), color = p.chip) {
                            Row(Modifier.padding(start = 10.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(t, fontSize = 13.sp, color = p.text, fontFamily = Fonts.Inter)
                                Box(
                                    Modifier.size(32.dp).clickable { run { model.library.edit(b.id, BookEdit(removeTags = listOf(t))) } }
                                        .semantics { contentDescription = "Quitar la etiqueta $t" },
                                    contentAlignment = Alignment.Center,
                                ) { Icon(Icons.Default.Close, null, Modifier.size(16.dp), tint = p.secondary) }
                            }
                        }
                    }
                }
                val suggestions = remember(tagInput, version) {
                    if (tagInput.isBlank()) emptyList() else runCatching { model.library.tagSuggestions(tagInput, 6) }.getOrDefault(emptyList())
                        .filter { s -> b.tags.none { TagRules.key(it) == TagRules.key(s.tag.name) } }
                }
                OutlinedTextField(
                    tagInput,
                    { v -> if (v.endsWith(",")) addTag(v.dropLast(1)) else tagInput = v },
                    placeholder = { Text("Agregar etiqueta (Enter o «,»)") }, singleLine = true,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { addTag(tagInput) }),
                    modifier = Modifier.fillMaxWidth().padding(top = 8.dp).testTag("tag-input"),
                )
                // Suggestions, then «Crear «…»» when the typed tag is new (review round 2: Enter was the only way).
                val typed = TagRules.clean(tagInput)
                val isNew = typed.isNotEmpty() && suggestions.none { TagRules.key(it.tag.name) == TagRules.key(typed) } &&
                    b.tags.none { TagRules.key(it) == TagRules.key(typed) }
                // The row is scrolled into view above the keyboard as it appears and changes (review round 3: it stayed
                // under the keyboard until scrolled by hand).
                val suggestionsView = remember { androidx.compose.foundation.relocation.BringIntoViewRequester() }
                val showSuggestions = suggestions.isNotEmpty() || isNew
                LaunchedEffect(showSuggestions, suggestions.size, isNew) {
                    if (showSuggestions) { kotlinx.coroutines.delay(60); runCatching { suggestionsView.bringIntoView() } }
                }
                if (showSuggestions) Row(
                    Modifier.bringIntoViewRequester(suggestionsView).horizontalScroll(rememberScrollState()).padding(top = 6.dp).testTag("tag-suggestions"),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    for (s in suggestions) LChip("${s.tag.name} · ${s.books}", false, { addTag(s.tag.name) })
                    if (isNew) LChip("Crear «$typed»", false, { addTag(typed) }, description = "Crear la etiqueta $typed")
                }

                SectionCaption("Portada", Modifier.padding(top = 20.dp, bottom = 6.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LChip("Generada", b.cover.mode == BookCover.Mode.GENERATED, { run { model.library.setCover(b.id, CoverChange(generated = true), AndroidImages) } })
                    if (b.cover.source != null) LChip("Del libro", b.cover.mode == BookCover.Mode.BOOK, {
                        run { model.library.setCover(b.id, CoverChange(generated = false), AndroidImages) }
                    })
                }
                if (b.cover.mode == BookCover.Mode.GENERATED) {
                    Row(Modifier.horizontalScroll(rememberScrollState()).padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        val auto = b.cover.color == null
                        Box(
                            Modifier.size(36.dp).border(if (auto) 2.dp else 1.dp, if (auto) p.accent else p.border, CircleShape)
                                .clickable { run { model.library.setCover(b.id, CoverChange(color = "auto"), AndroidImages) } }
                                .semantics { contentDescription = "Color automático" },
                            contentAlignment = Alignment.Center,
                        ) { Text("A", fontSize = 13.sp, color = p.text) }
                        for (e in CoverPalette.entries) {
                            val on = b.cover.color == e.id
                            Box(
                                Modifier.size(36.dp).background(hexColor(e.background), CircleShape)
                                    .border(if (on) 3.dp else 0.dp, if (on) p.accent else Color.Transparent, CircleShape)
                                    .clickable { run { model.library.setCover(b.id, CoverChange(color = e.id), AndroidImages) } }
                                    .semantics { contentDescription = "Color ${e.name}" },
                            )
                        }
                    }
                    Row(Modifier.padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("Mostrar autor", color = p.text, fontSize = 15.sp, modifier = Modifier.weight(1f), fontFamily = Fonts.Inter)
                        Switch(b.cover.showAuthor, { v -> run { model.library.setCover(b.id, CoverChange(showAuthor = v), AndroidImages) } })
                    }
                }
                if (b.isPdf) {
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        for (page in 1..minOf(6, b.pageCount)) {
                            val image by androidx.compose.runtime.produceState<android.graphics.Bitmap?>(null, b.id, page) {
                                value = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                                    AndroidImages.render(model.library.location.bookFile(b.fileName), page - 1, 220)?.let {
                                        android.graphics.BitmapFactory.decodeByteArray(it, 0, it.size)
                                    }
                                }
                            }
                            image?.let { bitmap ->
                                androidx.compose.foundation.Image(bitmap.asImageBitmap(), "Usar página $page como portada",
                                    Modifier.size(66.dp, 86.dp).clickable {
                                        run { model.library.setCoverFromPage(b.id, page, AndroidImages, AndroidImages); CoverBitmaps.evictAll() }
                                    })
                            }
                        }
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (b.isPdf) TextButton(onClick = { pageInput = (b.progress?.page ?: 1).toString() }) { Text("Usar una página…") }
                    TextButton(onClick = { imagePicker.launch("image/*") }) { Text("Elegir imagen…") }
                }
                Row(Modifier.fillMaxWidth().padding(top = 12.dp), horizontalArrangement = Arrangement.End) {
                    Button(onClick = { if (dirty) save(); editing = false }, modifier = Modifier.testTag("ficha-listo")) { Text("Listo") }
                }
            }

            HorizontalDivider(color = p.border, modifier = Modifier.padding(vertical = 12.dp))
            TextButton(onClick = { confirmDelete = true }, modifier = Modifier.padding(top = 12.dp)) {
                Text("Eliminar de la biblioteca", color = Color(0xFFB3261E))
            }
        }
    }

    if (confirmDelete) AlertDialog(
        onDismissRequest = { confirmDelete = false },
        title = { Text("¿Eliminar «${b.title}»?") },
        text = { Text("Se borran el libro, sus anotaciones y sus notas. El archivo original no se toca.") },
        confirmButton = { TextButton(onClick = { confirmDelete = false; onDismiss(); model.delete(b) }) { Text("Eliminar", color = Color(0xFFB3261E)) } },
        dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("Cancelar") } },
    )
    pageInput?.let { v ->
        AlertDialog(
            onDismissRequest = { pageInput = null },
            title = { Text("Usar una página como portada") },
            text = {
                OutlinedTextField(v, { pageInput = it.filter(Char::isDigit).take(6) }, label = { Text("Página (1–${b.pageCount})") }, singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
            },
            confirmButton = {
                TextButton(onClick = {
                    val n = v.toIntOrNull()
                    pageInput = null
                    if (n != null) run { model.library.setCoverFromPage(b.id, n, AndroidImages, AndroidImages); CoverBitmaps.evictAll() }
                }) { Text("Usar") }
            },
            dismissButton = { TextButton(onClick = { pageInput = null }) { Text("Cancelar") } },
        )
    }
}

@Composable
private fun InfoRow(label: String, value: String) {
    val p = LocalPalette.current
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
        Text(label, color = p.secondary, fontSize = 14.sp, fontFamily = Fonts.Inter, modifier = Modifier.width(96.dp))
        Text(value.ifBlank { "—" }, color = if (value.isBlank()) p.secondary else p.text, fontSize = 14.sp, fontFamily = Fonts.Inter, modifier = Modifier.weight(1f))
    }
}

@Composable
private fun Field(label: String, value: String, modifier: Modifier = Modifier.fillMaxWidth(), type: KeyboardType = KeyboardType.Text, onChange: (String) -> Unit) {
    OutlinedTextField(
        value, onChange, label = { Text(label) }, singleLine = true, modifier = modifier.padding(vertical = 3.dp),
        keyboardOptions = KeyboardOptions(keyboardType = type, imeAction = ImeAction.Next),
    )
}

